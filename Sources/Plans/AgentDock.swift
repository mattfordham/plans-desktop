import SwiftUI
import AppKit

/// The persistent per-plan agent dock (#117): an always-present bottom panel in
/// the plan-detail column that REPLACES the former top progress drawer, the
/// review / finished-review panels, and the stand-alone Discuss composer with
/// ONE surface driven by the plan's single `PlanAgent`.
///
/// Three bands, top to bottom:
/// - **Header** — no buttons: the collapse chevron and a status pill (Idle /
///   `activityVerb`… / Needs your answer / "Interrupted · conversation held"
///   while the agent HOLDS an interrupted run's conversation, #128). The whole
///   row toggles collapse.
/// - **Transcript** — the agent's unified `[AgentSegment]` list in arrival order:
///   a run segment as a collapsible `RunLogContents` (edge-to-edge), a discuss
///   turn via the shared `AgentTurnView`, and a finished guided review's
///   follow-up actions (Complete…) on its own segment. A message queued behind
///   an interrupt shows as a pending bubble until its turn begins.
/// - **Footer** — chosen by the pure `dockFooterMode(state:canDiscuss:)`. The
///   composer is ALWAYS present when the plan can be discussed — idle, working
///   and parked. Sending while the agent works interrupts it first and then
///   discusses in the same context (`TaskRunner.send`). When parked, the
///   `ParkedQuestionForm` sits above the composer (typing abandons the
///   question). Every conversation button sits in ONE row directly above the
///   field (`conversationButtons`): Stop while working/parked; Continue + the
///   skill chips + Close conversation when idle and held; New conversation when
///   idle with a conversation to clear.
///
/// #129 (live sessions): resumable actions and plan discuss turns run as a
/// persistent `--session` process. Stop interrupts its turn (the process stays
/// as the held conversation), messages and Continue go into it over stdin, a
/// discuss turn can park on `AskUserQuestion` (the question form resolves its
/// run through `PlanAgent.pendingQuestionRun`), and Close conversation closes
/// the process.
///
/// No measured sizes (#096): the dock fills whatever height its
/// `ResizableAgentDock` container gives it, and the question card uses
/// `ViewThatFits`. Nothing here measures its own size.
struct AgentDock: View {
    /// The row whose agent this dock surfaces, or `nil` for a synthetic capture
    /// placeholder (no backing plan yet).
    let row: TaskRow?

    /// The capture run backing a "Capturing…" placeholder dock, when `row` is
    /// `nil` — so the placeholder can host its log and a Dismiss for an errored
    /// capture. `nil` for a real plan.
    var captureRun: TaskRun? = nil

    /// Whether the dock is collapsed to a header-only strip. Bound from
    /// `ResizableAgentDock`'s per-project collapsed state so the leading header
    /// chevron can toggle it (#120); the container persists the open flag per
    /// project on each transition (#125).
    @Binding var collapsed: Bool

    /// Routes a held conversation's Continue / skill chip (#128) to the plan
    /// detail's EXISTING modal or confirmation for that action, so the dock
    /// never duplicates launch logic. `nil` (capture placeholder) hides the chips.
    var onAction: ((ActionRoute) -> Void)? = nil

    @Environment(PlansStore.self) private var store
    @Environment(TaskRunner.self) private var runner

    /// The live text of the discussion composer. Cleared once a turn is asked.
    @State private var discussText = ""

    /// Which transcript run segments are collapsed, by segment id. A run segment
    /// is expanded by default; the user can collapse it. Keyed by the stable
    /// `AgentSegment.id` so collapse state survives re-renders.
    @State private var collapsedRuns: Set<String> = []

    // MARK: - Footer mode (pure)

    /// The footer presentations of the dock. The conversation-buttons row
    /// (`conversationButtons`) heads every one that has a composer or buttons.
    enum DockFooterMode: Equatable {
        /// The buttons row plus the composer (ask / apply). Idle or working —
        /// sending while working interrupts first.
        case composer
        /// The `ParkedQuestionForm` for a needs-input run, then the buttons row,
        /// then the composer when `composer` (the plan can be discussed).
        case question(composer: Bool)
        /// Only the buttons row (Stop): a working agent on a plan that can't be
        /// discussed, or a capture placeholder.
        case buttonsOnly
        /// Nothing (an idle plan that can't be discussed — blocked / backlogged).
        case none
    }

    /// The footer the dock shows for the agent `state` and whether the plan can
    /// be discussed. Pure so the swap is unit-testable without the view:
    /// - `needsInput` → `.question` (with the composer when discussable);
    /// - `working(_)` → `.composer` when discussable, else `.buttonsOnly`;
    /// - `idle` → `.composer` when discussable, else `.none`.
    static func dockFooterMode(state: PlanAgent.AgentState, canDiscuss: Bool) -> DockFooterMode {
        switch state {
        case .needsInput:
            return .question(composer: canDiscuss)
        case .working:
            return canDiscuss ? .composer : .buttonsOnly
        case .idle:
            return canDiscuss ? .composer : .none
        }
    }

    // MARK: - Held conversation (pure, #128)

    /// One button in the conversation row directly above the composer: Stop
    /// (interrupt without typing), Continue (re-launch the interrupted mode,
    /// resuming the held session), a skill chip, or Close / New conversation.
    enum ConversationButton: Equatable {
        case stop
        case continueRun(RunMode)
        case elaborate
        case execute
        case review
        case complete
        case closeConversation
        case newConversation

        var title: String {
            switch self {
            case .stop: return "Stop"
            case .continueRun: return "Continue"
            case .elaborate: return "Elaborate"
            case .execute: return "Execute"
            case .review: return "Review"
            case .complete: return "Complete…"
            case .closeConversation: return "Close conversation"
            case .newConversation: return "New conversation"
            }
        }

        var systemImage: String {
            switch self {
            case .stop: return "stop.fill"
            case .continueRun: return "arrow.clockwise"
            case .elaborate: return "sparkles"
            case .execute: return "play.fill"
            case .review: return "checklist"
            case .complete: return "checkmark.seal"
            case .closeConversation: return "xmark.circle"
            case .newConversation: return "square.and.pencil"
            }
        }
    }

    /// The existing plan-detail entry point a chip / Continue opens: one of the
    /// action bar's modals, or the Complete confirmation. Each launches through
    /// `TaskRunner`, which resumes the held session itself.
    enum ActionRoute: Equatable {
        case elaborate
        case reElaborate
        case reviewReElaborate
        case executePending
        case execute
        case review
        case complete
    }

    /// The conversation row above the composer, in display order. Pure (#096:
    /// no measurement) so the layout is unit-testable:
    /// - working or parked → `[.stop]`;
    /// - idle and held → Continue (it resumes the interrupted run whatever the
    ///   plan's status), the skill chips — gated by the SAME `PlanDetailView`
    ///   predicates as the action bar, so a chip shows exactly when its
    ///   action-bar button would — then Close conversation;
    /// - idle, not held → New conversation when `hasConversation` (there is a
    ///   discussion or lineage to clear), else nothing.
    static func conversationButtons(hold: PlanAgent.SessionHold?,
                                    state: PlanAgent.AgentState,
                                    status: TaskStatus?, branch: String?,
                                    isBlocked: Bool,
                                    isBacklogged: Bool,
                                    hasConversation: Bool) -> [ConversationButton] {
        guard state == .idle else { return [.stop] }
        guard let hold else { return hasConversation ? [.newConversation] : [] }
        var result: [ConversationButton] = [.continueRun(hold.mode)]
        if PlanDetailView.canElaborate(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged)
            || PlanDetailView.canReElaborate(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged)
            || PlanDetailView.canReElaborateReview(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged) {
            result.append(.elaborate)
        }
        if PlanDetailView.canExecutePending(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged)
            || PlanDetailView.canWork(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged)
            || PlanDetailView.canExecuteReview(status: status, isBlocked: isBlocked, isBacklogged: isBacklogged) {
            result.append(.execute)
        }
        // Idle agent ⇒ no live run, so `hasLiveRun` is false here.
        if PlanDetailView.canReview(status: status, branch: branch, isBlocked: isBlocked,
                                    isBacklogged: isBacklogged, hasLiveRun: false) {
            result.append(.review)
        }
        if PlanDetailView.canComplete(status: status, branch: branch, isBlocked: isBlocked,
                                      isBacklogged: isBacklogged, hasLiveRun: false) {
            result.append(.complete)
        }
        result.append(.closeConversation)
        return result
    }

    /// The modal/confirmation `button` opens for a plan in `status` — the same
    /// one the action bar's button for that status opens. Continue maps the
    /// interrupted mode onto its family's modal for the CURRENT status (an
    /// interrupted execute leaves the plan in-progress → the plain Execute
    /// modal). `nil` for Stop / Close / New conversation, which act on the agent
    /// directly.
    static func route(for button: ConversationButton, status: TaskStatus?) -> ActionRoute? {
        let inReview = status == .review || status == .inReview
        func elaborateRoute(fallback: ActionRoute) -> ActionRoute {
            switch status {
            case .pending: return .elaborate
            case .elaborated: return .reElaborate
            case .review, .inReview: return .reviewReElaborate
            default: return fallback
            }
        }
        func executeRoute() -> ActionRoute {
            (status == .pending || inReview) ? .executePending : .execute
        }
        switch button {
        case .stop, .closeConversation, .newConversation: return nil
        case .elaborate: return elaborateRoute(fallback: .elaborate)
        case .execute: return executeRoute()
        case .review: return .review
        case .complete: return .complete
        case let .continueRun(mode):
            switch mode {
            case .elaborate: return elaborateRoute(fallback: .elaborate)
            case .reElaborate: return elaborateRoute(fallback: .reElaborate)
            case .reElaborateReview: return elaborateRoute(fallback: .reviewReElaborate)
            case .review: return .review
            case .complete: return .complete
            default: return executeRoute()
            }
        }
    }

    /// The status pill's text: "Interrupted · conversation held" when idle and
    /// holding an interrupted run's session, else Idle / `activityVerb`… /
    /// Needs your answer.
    static func statusPillLabel(state: PlanAgent.AgentState, isHeld: Bool) -> String {
        switch state {
        case .idle: return isHeld ? "Interrupted · conversation held" : "Idle"
        case let .working(mode): return "\(mode.activityVerb)…"
        case .needsInput: return "Needs your answer"
        }
    }

    // MARK: - Collapse (pure)

    /// Whether the collapsed dock should auto-expand for the agent `state`:
    /// true for any live activity (`.working`/`.needsInput`), false when `.idle`.
    /// Pure so the auto-expand rule is unit-testable without the view (#120).
    static func shouldAutoExpand(for state: PlanAgent.AgentState) -> Bool {
        state != .idle
    }

    /// The dock body's `maxHeight`: fill the offered height when expanded (the
    /// container caps it at `agentDockHeight`), but `nil` — intrinsic, header-only
    /// height — when collapsed. The collapsed container drops its cap and has
    /// `layoutPriority(1)`, so an infinite frame there would swallow the column.
    static func bodyMaxHeight(collapsed: Bool) -> CGFloat? {
        collapsed ? nil : .infinity
    }

    /// Collapsing hides only the transcript (#120).
    static func showsTranscript(collapsed: Bool) -> Bool { !collapsed }

    /// The footer — the conversation buttons, the always-present composer and
    /// any parked question — stays visible whether or not the dock is collapsed.
    static func showsFooter(collapsed: Bool) -> Bool { true }

    // MARK: - Per-project dock-open persistence (#125)

    /// The `UserDefaults` key for whether the user has ever OPENED (expanded) the
    /// agent dock for `projectPath`. Namespaced and per-project so each project
    /// keeps its own collapsed-by-default state, mirroring `ReviewModal`'s
    /// per-project idiom. `nonisolated` so it (and the helpers below) are callable
    /// from a plain test without hopping the main actor.
    ///
    /// NOTE: these helpers are landed and unit-tested here (#125); the NEXT
    /// segment wires them into `ResizableAgentDock`/`AgentDock` view state.
    nonisolated static func dockOpenedKey(projectPath: String) -> String {
        "agentDockOpened:" + projectPath
    }

    /// Whether the user has opened the dock for `projectPath` before. `false`
    /// (collapsed by default) when the key is unset.
    nonisolated static func dockWasOpened(projectPath: String,
                                          defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: dockOpenedKey(projectPath: projectPath))
    }

    /// Records whether the dock is open for `projectPath`. Setting `opened` true
    /// persists the flag; setting it false REMOVES the key, returning the project
    /// to the collapsed-by-default state rather than storing a sticky `false`
    /// (a manually-collapsed project is indistinguishable from a never-opened one).
    nonisolated static func setDockOpened(_ opened: Bool, projectPath: String,
                                          defaults: UserDefaults = .standard) {
        let key = dockOpenedKey(projectPath: projectPath)
        if opened {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// The dock's initial collapsed state for `projectPath`: collapsed (`true`)
    /// unless the user has opened it before. Pure derivation so the
    /// collapsed-by-default rule is unit-testable without the view.
    nonisolated static func initialCollapsed(projectPath: String,
                                             defaults: UserDefaults = .standard) -> Bool {
        !dockWasOpened(projectPath: projectPath, defaults: defaults)
    }

    // MARK: - Vertical sizing (pure)

    /// The smallest height the dock can be dragged to. Keeps the header,
    /// a sliver of transcript and the footer usable.
    static let minHeight: CGFloat = 140

    /// The dock height used until the user drags the resize handle.
    static let defaultHeight: CGFloat = 320

    /// The dock height after dragging its top-edge handle by `dragTranslation`
    /// points from a drag that began at height `start`. Dragging up (negative
    /// translation) grows the dock. Clamped to `minHeight...maxHeight`; the
    /// minimum wins when `maxHeight` is smaller than it.
    static func resizedHeight(start: CGFloat, dragTranslation: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let proposed = start - dragTranslation
        return max(minHeight, min(proposed, maxHeight))
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            header
            if Self.showsTranscript(collapsed: collapsed) {
                Divider()
                transcript
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            if Self.showsFooter(collapsed: collapsed) {
                // #121: the footer is the protected band — it holds the composer,
                // the conversation buttons and any parked question the user must
                // always reach.
                // Giving it a higher layout priority than the transcript (which
                // keeps the default priority and its `minHeight: 0, maxHeight:
                // .infinity`) means even a single tall run plus a tall footer makes
                // the TRANSCRIPT yield its height, never clipping the footer. Pure
                // priority — no size measurement during layout (#096).
                footer
                    .layoutPriority(1)
            }
        }
        .frame(maxHeight: Self.bodyMaxHeight(collapsed: collapsed))
        .background(.bar)
        // #120: any agent action (execute/refine/review/discuss/capture/…) flips
        // the agent state; auto-expand the collapsed dock so the user sees it.
        .onChange(of: agentState) {
            if Self.shouldAutoExpand(for: agentState) {
                withAnimation(.snappy(duration: 0.2)) { collapsed = false }
            }
        }
    }

    /// The agent backing this dock: a real plan's agent, or the capture's agent
    /// for a placeholder. `nil` only transiently before either exists.
    private var agent: PlanAgent? {
        if let row {
            return runner.agent(for: row.task.id, in: row.projectPath)
        }
        if let captureRun {
            return runner.agent(for: captureRun.taskID, in: captureRun.runProjectPath ?? "")
        }
        return nil
    }

    private var agentState: PlanAgent.AgentState {
        agent?.state ?? .idle
    }

    private var canDiscuss: Bool {
        guard let row else { return false }
        return PlanDetailView.canDiscuss(status: row.task.status,
                                         isBlocked: row.task.isBlocked,
                                         isBacklogged: row.task.isBacklogged)
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
            statusPill
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // #120: the whole header row toggles collapse — not just the chevron.
        // The header carries no buttons; conversation controls sit above the
        // composer (#128 review).
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.2)) { collapsed.toggle() }
        }
        .help(collapsed ? "Expand the agent panel" : "Collapse the agent panel")
        .accessibilityAddTraits(.isButton)
    }

    /// Whether the plan's agent holds an interrupted run's conversation (#128).
    private var isHeld: Bool { agent?.hold != nil }

    /// Idle / Interrupted · conversation held / `activityVerb`… / Needs your
    /// answer (`statusPillLabel`), tinted by state.
    private var statusPill: some View {
        let label = Self.statusPillLabel(state: agentState, isHeld: isHeld)
        let (color, spinner): (Color, Bool) = {
            switch agentState {
            case .idle:
                return (isHeld ? .orange : .secondary, false)
            case .working:
                return (TaskStatus.inProgress.glanceColor, true)
            case .needsInput:
                return (.orange, false)
            }
        }()
        return HStack(spacing: 6) {
            if spinner {
                ProgressView().controlSize(.small)
            }
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(color)
        }
    }

    private var rowProjectPath: String { row?.projectPath ?? captureRun?.runProjectPath ?? "" }
    private var rowTaskID: String { row?.task.id ?? captureRun?.taskID ?? "" }

    /// Whether the plan has a live `--session` process (#129), working or idle
    /// as the held conversation.
    private var hasLiveSession: Bool { agent?.liveSession?.isRunning ?? false }

    /// Stops whatever the agent is doing (`TaskRunner.stopAgent`): a turn of the
    /// live session is interrupted (the process stays, held); a non-session run
    /// is terminated; a non-session discuss turn is cancelled.
    private func stopAgent() {
        runner.stopAgent(projectPath: rowProjectPath, taskID: rowTaskID)
    }

    // MARK: - Transcript

    /// A value that changes both when a segment is added/removed AND when the
    /// last run segment streams new lines (#121). The outer transcript scroll
    /// auto-follows on `.onChange(of:)` this key, so a single live `.run` segment
    /// whose `segments.count` is invariant still scrolls to the bottom as its
    /// log grows. Pure (no size measurement, #096), mirroring
    /// `RunLogContents.scrollTarget(for:)`.
    static func transcriptScrollKey(for segments: [AgentSegment]) -> Int {
        var hasher = Hasher()
        hasher.combine(segments.count)
        if case let .run(run)? = segments.last {
            hasher.combine(run.lines.count)
        }
        return hasher.finalize()
    }

    @ViewBuilder
    private var transcript: some View {
        let segments = agent?.transcript ?? []
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(segments) { segment in
                        segmentView(segment)
                            .id(segment.id)
                    }
                    if let queued = agent?.queuedSend {
                        // A message sent while the agent worked waits here for the
                        // interrupted run to finish, then becomes a real turn.
                        AgentTurnView(turn: DiscussionTurn(id: queued.id,
                                                           question: queued.question,
                                                           activity: "Interrupting…",
                                                           isPending: true,
                                                           isResumed: false))
                            .padding(.horizontal, 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            }
            .textSelection(.enabled)
            // #121: key on content length, not just `segments.count`, so a live
            // run whose single segment streams new lines keeps scrolling to the
            // bottom (the count is invariant while one run runs).
            .onChange(of: Self.transcriptScrollKey(for: segments)) {
                if let last = segments.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: AgentSegment) -> some View {
        switch segment {
        case let .run(run):
            runSegment(segment.id, run: run)
        case let .turn(turn):
            AgentTurnView(turn: turn)
                .padding(.horizontal, 16)
        }
    }

    /// A run segment: a tappable disclosure header (mode-aware title + spinner)
    /// over the edge-to-edge `RunLogContents`, plus — once a guided review has
    /// finished cleanly — its follow-up actions.
    @ViewBuilder
    private func runSegment(_ id: String, run: TaskRun) -> some View {
        let collapsed = collapsedRuns.contains(id)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if collapsed { collapsedRuns.remove(id) } else { collapsedRuns.insert(id) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                    Text(PlanDetailView.progressDrawerTitle(mode: run.mode, taskID: runTaskID(run)))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    // #129: a live session's process outlives its turns; its log
                    // spins only while it is the agent's working run, not while
                    // it idles as the held conversation or runs a discuss turn.
                    if run.isRunning, !run.session || agent?.currentRun === run {
                        ProgressView().controlSize(.small)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !collapsed {
                // #125: host the run log INLINE (non-scrolling) and drop the old
                // `maxHeight: 360` cap. The dock's OUTER transcript `ScrollView`
                // (see `transcript`) is the single scroll container and owns
                // auto-scroll-to-bottom via `transcriptScrollKey`, so a nested
                // inner scroll with a 360pt cap only clipped content mid-line and
                // left a blank band when the dock was dragged taller.
                RunLogContents(run: run, edgeToEdge: true,
                               horizontalPadding: 16, topPadding: 8, inline: true)
                    .frame(maxWidth: .infinity)
            }

            if let row, PlanDetailView.finishedReviewRun(run) != nil {
                finishedReviewActions(row, run: run)
            }
        }
    }

    /// A run segment's task id for the title, suppressing the synthetic capture
    /// identity (so a capture shows just its verb).
    private func runTaskID(_ run: TaskRun) -> String? {
        TaskRunner.isSyntheticCaptureID(run.taskID) ? nil : run.taskID
    }

    /// The follow-up actions on a finished guided review (#083, now in the dock):
    /// Complete… (behind the explicit confirmation). The former "Discuss with
    /// Reviewer" button was removed in #118 — the dock's composer already
    /// continues the reviewer's conversation via the agent's session lineage,
    /// so a dedicated hand-off button is redundant and emptied the transcript.
    @ViewBuilder
    private func finishedReviewActions(_ row: TaskRow, run: TaskRun) -> some View {
        let canCompleteNow = PlanDetailView.canComplete(status: row.task.status,
                                                        branch: row.task.branch,
                                                        isBlocked: row.task.isBlocked,
                                                        isBacklogged: row.task.isBacklogged,
                                                        hasLiveRun: run.isRunning)
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if canCompleteNow, let branch = row.task.branch {
                Button {
                    if PlanDetailView.confirmComplete(taskID: row.task.id, title: row.title,
                                                      branch: branch) {
                        runner.complete(projectPath: row.projectPath, taskID: row.task.id)
                    }
                } label: {
                    Label("Complete…", systemImage: "checkmark.seal")
                }
                .buttonStyle(.borderedProminent)
                .help("Merge the branch and archive this plan")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        let mode = Self.dockFooterMode(state: agentState, canDiscuss: canDiscuss)
        switch mode {
        case .composer:
            Divider()
            composer
        case let .question(withComposer):
            // #129: the parked run may be the action run, the live session, or
            // a discuss turn — the agent resolves whichever is waiting.
            if let run = agent?.pendingQuestionRun ?? runner.run(for: rowTaskID, in: rowProjectPath),
               let pending = run.pendingQuestion {
                Divider()
                ViewThatFits(in: .vertical) {
                    questionForm(run: run, pending: pending)
                    ScrollView {
                        questionForm(run: run, pending: pending)
                    }
                }
                .layoutPriority(1)
                if withComposer {
                    composer
                } else {
                    buttonsOnlyFooter
                }
            } else if captureRun != nil {
                // A placeholder capture that errored: offer Dismiss.
                Divider()
                captureDismissFooter
            }
        case .buttonsOnly:
            Divider()
            buttonsOnlyFooter
        case .none:
            if captureRun != nil {
                Divider()
                captureDismissFooter
            }
        }
    }

    private func questionForm(run: TaskRun, pending: TaskRun.PendingReviewQuestion) -> some View {
        ParkedQuestionForm(pending: pending) { answers in
            runner.answer(run, toolUseId: pending.toolUseId, answers: answers)
        }
        .id(pending.toolUseId)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The conversation buttons for this dock. A capture placeholder (no row)
    /// only ever offers Stop; the skill chips need `onAction` to route.
    private var currentConversationButtons: [ConversationButton] {
        let hasConversation = agent.map { !$0.thread.turns.isEmpty || $0.lastSession != nil } ?? false
        let buttons = Self.conversationButtons(
            hold: agent?.hold, state: agentState, status: row?.task.status,
            branch: row?.task.branch, isBlocked: row?.task.isBlocked ?? false,
            isBacklogged: row?.task.isBacklogged ?? false,
            hasConversation: hasConversation)
        guard row != nil else { return buttons.filter { $0 == .stop } }
        if onAction == nil {
            return buttons.filter { Self.route(for: $0, status: row?.task.status) == nil }
        }
        return buttons
    }

    /// The buttons row alone (Stop for a working, non-discussable plan or a
    /// capture placeholder), with the same bottom inset as the composer.
    @ViewBuilder
    private var buttonsOnlyFooter: some View {
        let buttons = currentConversationButtons
        if !buttons.isEmpty {
            conversationRow(buttons)
                .padding(.bottom, 12)
        }
    }

    /// Dismiss for an errored capture placeholder dock.
    private var captureDismissFooter: some View {
        HStack(spacing: 8) {
            if let captureRun, !captureRun.isRunning, captureRun.error != nil {
                Text(captureRun.error ?? "Capture failed")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Dismiss") {
                if let captureRun {
                    runner.dismiss(taskID: captureRun.taskID,
                                   in: captureRun.runProjectPath ?? "")
                    store.reload()
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Composer (ask / apply)

    private var composer: some View {
        guard let row else { return AnyView(EmptyView()) }
        let canSend = PlanDetailView.canSendDiscussion(discussText, isBusy: false)
        let canApply = PlanDetailView.canApplyViaDiscussion(status: row.task.status,
                                                           isBlocked: row.task.isBlocked,
                                                           isBacklogged: row.task.isBacklogged)
        let buttons = currentConversationButtons
        return AnyView(
            VStack(alignment: .leading, spacing: 0) {
                if !buttons.isEmpty {
                    conversationRow(buttons)
                }
                composerField(row, canSend: canSend, canApply: canApply)
            }
        )
    }

    /// Every conversation control, in one row directly above the composer
    /// (#128 review): Stop while the agent works or is parked; Continue + the
    /// skill chips + Close conversation while held; New conversation when idle
    /// with something to clear. Chips open the action bar's existing modal /
    /// confirmation via `onAction`; the runner resumes the held session.
    private func conversationRow(_ buttons: [ConversationButton]) -> some View {
        HStack(spacing: 8) {
            ForEach(buttons, id: \.title) { button in
                conversationButton(button)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func conversationButton(_ button: ConversationButton) -> some View {
        let label = Label(button.title, systemImage: button.systemImage)
        switch button {
        case .stop:
            Button(role: .destructive) { stopAgent() } label: { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(Self.buttonHelp(button, hasLiveSession: hasLiveSession))
        case .closeConversation:
            Button {
                runner.closeConversation(projectPath: rowProjectPath, taskID: rowTaskID)
            } label: { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(Self.buttonHelp(button, hasLiveSession: hasLiveSession))
        case .newConversation:
            Button {
                runner.resetDiscussion(projectPath: rowProjectPath, taskID: rowTaskID)
            } label: { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Clear the conversation with this plan's agent")
        case .continueRun:
            Button {
                // #129: carry on inside the live held session when there is
                // one; otherwise open the action's modal, which relaunches with
                // `--resume` of the held session.
                if !runner.continueHeld(projectPath: rowProjectPath, taskID: rowTaskID) {
                    routeAction(button)
                }
            } label: { label }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help(Self.buttonHelp(button, hasLiveSession: hasLiveSession))
        case .elaborate, .execute, .review, .complete:
            Button { routeAction(button) } label: { label }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(Self.buttonHelp(button, hasLiveSession: hasLiveSession))
        }
    }

    private func routeAction(_ button: ConversationButton) {
        guard let route = Self.route(for: button, status: row?.task.status) else { return }
        onAction?(route)
    }

    /// The tooltip for `button`. Pure so it is testable. With a live session
    /// (#129) Stop interrupts rather than kills, Continue carries on in that
    /// process, and Close conversation also ends it.
    static func buttonHelp(_ button: ConversationButton, hasLiveSession: Bool) -> String {
        switch button {
        case .stop:
            return hasLiveSession
                ? "Interrupt the agent — the conversation stays open"
                : "Stop the agent"
        case let .continueRun(mode):
            return hasLiveSession
                ? "Carry on the interrupted \(mode.actionName) run in its live session"
                : "Carry on the interrupted \(mode.actionName) run in the same conversation"
        case .closeConversation:
            return hasLiveSession
                ? "End the held conversation and close its agent — the next action starts clean"
                : "End the interrupted run's conversation — the next action starts clean"
        case .newConversation:
            return "Clear the conversation with this plan's agent"
        case .elaborate, .execute, .review, .complete:
            return "Run \(button.title.replacingOccurrences(of: "…", with: "")) in the held conversation"
        }
    }

    /// The composer placeholder: sending interrupts while the agent is busy.
    static func composerPlaceholder(state: PlanAgent.AgentState, isHeld: Bool) -> String {
        switch state {
        case .working, .needsInput: return "Send to interrupt and discuss…"
        case .idle: return isHeld ? "Discuss the interrupted run…" : "Ask about this plan…"
        }
    }

    private func composerField(_ row: TaskRow, canSend: Bool,
                               canApply: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(Self.composerPlaceholder(state: agentState, isHeld: isHeld),
                      text: $discussText, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onSubmit { submit(row) }

            if canApply {
                Button {
                    submitApply(row)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
                .help("Apply changes to this plan")
            }

            Button {
                submit(row)
            } label: {
                Image(systemName: "return")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .opacity(canSend ? 1 : 0.4)
            .help("Send")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Sends the composer text. While the agent works (or is parked on a
    /// question) `TaskRunner.send` interrupts first, then discusses; the text
    /// is only cleared once the send was accepted.
    private func submit(_ row: TaskRow, apply: Bool = false) {
        guard PlanDetailView.canDiscuss(status: row.task.status,
                                        isBlocked: row.task.isBlocked,
                                        isBacklogged: row.task.isBacklogged) else { return }
        if apply {
            guard PlanDetailView.canApplyViaDiscussion(status: row.task.status,
                                                       isBlocked: row.task.isBlocked,
                                                       isBacklogged: row.task.isBacklogged) else { return }
        }
        guard PlanDetailView.canSendDiscussion(discussText, isBusy: false),
              let text = PlanDetailView.discussSubmission(discussText) else { return }
        let accepted = runner.send(projectPath: row.projectPath, taskID: row.task.id,
                                   question: text, apply: apply,
                                   onApplied: apply ? { [store] in store.reload() } : nil)
        if accepted { discussText = "" }
    }

    private func submitApply(_ row: TaskRow) {
        submit(row, apply: true)
    }
}

/// One discuss turn rendered in the dock transcript: the question as a
/// right-aligned bubble, the reply as compact markdown, a "Thinking…" row while
/// pending, a "Cancelled" note, and any error. Extracted from the former
/// `PlanDetailView.discussionTurnView` so the dock and detail share one layout.
struct AgentTurnView: View {
    let turn: DiscussionTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer(minLength: 60)
                Text(turn.question)
                    .font(.system(size: MarkdownStyle.compact.bodySize))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.primary.opacity(0.12))
                    )
            }

            if let reply = turn.reply {
                MarkdownBlockView(body: reply, style: .compact)
            }

            if turn.isCancelled {
                Text("Cancelled")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if turn.isPending {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                        .foregroundStyle(.secondary)
                    if let activity = turn.activity {
                        Text(activity)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.callout)
            }

            if let error = turn.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.red.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Resizable dock container

/// Hosts the agent dock under a draggable top-edge handle so it can be resized
/// vertically. The height is stored in points (persisted across launches) and
/// applied as the dock's `maxHeight`, with the dock taking layout priority so
/// a window shorter than the stored height simply shrinks it — the window, not
/// the view, decides the final size.
///
/// No measured sizes feed back into layout (#096): the window's content height
/// is read only when a drag begins, to start the drag from the dock's real
/// on-screen height and to cap how far it can grow. Nothing is read during layout.
struct ResizableAgentDock<Dock: View>: View {
    /// Builds the hosted dock, given a binding to its collapsed state so the
    /// dock's header chevron can toggle it (#120).
    @ViewBuilder let dock: (Binding<Bool>) -> Dock

    /// The project this dock belongs to, so its collapsed state is remembered
    /// PER-PROJECT (#125). Drives the initial collapsed derivation and the
    /// `.onChange` persistence below.
    let projectPath: String

    /// How much of the content above the dock must stay visible.
    static var reservedAboveDock: CGFloat { 120 }

    /// The persisted dock height, shared by every plan.
    @AppStorage("agentDockHeight") private var height: Double = Double(AgentDock.defaultHeight)

    /// Whether the dock is collapsed to a header-only strip. Initialized PER
    /// PROJECT from `AgentDock.initialCollapsed(projectPath:)` — collapsed unless
    /// the user has opened the dock for this project before (#125). The detail
    /// column is `.id(selectedRowID)`-keyed, so this view is re-created on every
    /// project switch and the `@State` re-derives from the new project. Kept
    /// orthogonal to `agentDockHeight` (which stays GLOBAL) so expanding restores
    /// the stored drag height (#120).
    @State private var collapsed: Bool

    /// The drag's starting height and maximum, captured when it begins.
    @State private var drag: (start: CGFloat, max: CGFloat)?

    init(projectPath: String, @ViewBuilder dock: @escaping (Binding<Bool>) -> Dock) {
        self.projectPath = projectPath
        self.dock = dock
        _collapsed = State(initialValue: AgentDock.initialCollapsed(projectPath: projectPath))
    }

    var body: some View {
        VStack(spacing: 0) {
            if collapsed {
                // #120: a header-only strip. No drag handle and no `maxHeight`
                // frame, so the dock takes its intrinsic header height. Never
                // computed from a measurement (#096).
                dock($collapsed)
            } else {
                handle
                dock($collapsed)
                    .frame(minHeight: AgentDock.minHeight, maxHeight: CGFloat(height))
            }
        }
        .layoutPriority(1)
        // #125: persist the per-project open flag on EVERY collapsed transition.
        // Both the manual header-chevron toggle AND the auto-expand-on-activity in
        // `AgentDock` flow through the shared `$collapsed` binding, so this single
        // observer records opened=true on expand and clears the flag (collapsed by
        // default) on manual collapse.
        .onChange(of: collapsed) {
            AgentDock.setDockOpened(!collapsed, projectPath: projectPath)
        }
    }

    private var handle: some View {
        Divider()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .pointerStyle(.rowResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let current = drag ?? beginDrag(atGlobalY: value.startLocation.y)
                        drag = current
                        height = Double(AgentDock.resizedHeight(
                            start: current.start,
                            dragTranslation: value.translation.height,
                            maxHeight: current.max))
                    }
                    .onEnded { _ in drag = nil }
            )
            .onTapGesture(count: 2) { height = Double(AgentDock.defaultHeight) }
            .help("Drag to resize the agent panel · double-click to reset")
    }

    /// The drag's starting height and maximum, from the window's content height
    /// at the moment the drag begins. Falls back to the stored height when no
    /// window is available.
    private func beginDrag(atGlobalY y: CGFloat) -> (start: CGFloat, max: CGFloat) {
        guard let contentHeight = NSApp.keyWindow?.contentView?.bounds.height else {
            return (CGFloat(height), .greatestFiniteMagnitude)
        }
        let onScreen = max(AgentDock.minHeight, contentHeight - y)
        return (min(CGFloat(height), onScreen), contentHeight - Self.reservedAboveDock)
    }
}
