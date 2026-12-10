import Foundation
import Observation

/// The single per-plan agent (#117). Exactly ONE `PlanAgent` exists per
/// `runKey` (owned by the shared `TaskRunner`), and every action a plan can
/// drive — an execute/elaborate/review/complete run, a discuss turn, an applying
/// discuss turn — passes through its one exclusive gate. A plan therefore has at
/// most one thing working on it at a time, so (since #114) a write-capable
/// `--apply` discuss turn can never collide with a live execute/elaborate run.
///
/// The agent has three parts:
/// - **An exclusive gate** (`state`): `idle` accepts a launch; `working(mode)`
///   and `needsInput` refuse every launch. `canStart` / `busyReason` are pure so
///   the gate and its tooltip copy are unit-testable.
/// - **A unified transcript** of `AgentSegment`s: each run is a `.run(TaskRun)`
///   segment, each discuss turn a `.turn(DiscussionTurn)` segment, in arrival
///   order. Starting a NEW action refreshes the run view: prior FINISHED `.run`
///   segments are pruned so the transcript shows only the active/most-recent run
///   (this keeps the dock from accumulating stacked run logs that overflow its
///   height cap, #121). Discuss `.turn` segments are orthogonal — they persist
///   until "New conversation" clears them — so a capture → elaborate → execute →
///   review → discuss sequence keeps the conversation while showing one run.
/// - **Session lineage** (`lastSession`): the last run/turn's resumable session
///   plus the directory it ran in, generalising `resumableReviewSession`. The
///   composer resumes that session when it would run in the SAME directory, else
///   it starts a fresh discuss turn carrying the prior segment's summary as
///   context.
///
/// Turn bookkeeping (begin/apply/complete/cancel, session carry-over, review
/// context framing) is DELEGATED to an owned `DiscussionThread` rather than
/// re-implemented here — the smallest diff that keeps the already-tested turn
/// reducer in one place. The agent mirrors the thread's turns into `.turn`
/// segments so the dock renders one list.
@MainActor
@Observable
final class PlanAgent {
    /// The exclusive gate. A new agent is `idle`.
    enum AgentState: Equatable {
        /// Nothing is working this plan; a launch is accepted and the composer
        /// is enabled.
        case idle
        /// A run or discuss turn of `RunMode` is in flight; every launch is
        /// refused. `RunMode.activityVerb` names the activity for tooltip copy.
        case working(RunMode)
        /// An interactive run (guided review / complete) is parked on an
        /// `AskUserQuestion`; every launch is refused until the user answers.
        case needsInput
    }

    /// The current gate state. Observable so the dock's status pill updates.
    private(set) var state: AgentState = .idle

    /// The unified transcript, in arrival order. Each run appends a `.run`
    /// segment, each discuss turn a `.turn` segment that mirrors the owned
    /// thread's live turn.
    private(set) var transcript: [AgentSegment] = []

    /// The owned conversation model. The agent delegates all turn bookkeeping
    /// here (begin/apply/complete/cancel, session carry-over, review-context
    /// framing) and mirrors its turns into `.turn` segments.
    let thread = DiscussionThread()

    /// The most recent NON-discuss run segment (execute/elaborate/review/
    /// complete/capture), live or finished-but-not-dismissed. This is what the
    /// `TaskRunner.runs`-style accessors (`run(for:in:)`, snapshots) resolve.
    /// A discuss turn's `TaskRun` is held on `thread.activeRun`, never here, so
    /// it never reads as a task run. `nil` until the first run segment begins.
    private(set) var currentRun: TaskRun?

    /// The last resumable session and the directory it ran in (lineage). `nil`
    /// until a run/turn reports a session. Generalises `resumableReviewSession`:
    /// the composer resumes when it would run in the same directory, else it
    /// starts fresh with `summary` as context.
    private(set) var lastSession: LastSession?

    /// A resumable session paired with the directory it ran in and the segment's
    /// clean summary, so a composer in a DIFFERENT directory can carry the
    /// summary as context instead of resuming a session the CLI can't find there.
    struct LastSession: Equatable {
        let id: String?
        let cwd: String
        let summary: String?
        /// The mode of the run that produced this session (`nil` when unknown),
        /// so a fresh turn's framing can name it (#128).
        var mode: RunMode? = nil
        /// True when that run was interrupted (stopped / abandoned while parked).
        var interrupted: Bool = false
    }

    /// The held conversation (#128): the session of a run the user INTERRUPTED
    /// (stopped, or abandoned while parked on a question) and that can be
    /// resumed from the project root. While set, action launches resume it
    /// (`--resume`) so the user can discuss and then carry on or switch skill in
    /// the same context. `nil` means every launch starts clean (today's
    /// behaviour). In-memory only — never persisted (plan files are public).
    private(set) var hold: SessionHold?

    /// A held, resumable session: its id, the directory it ran in, the mode
    /// that was interrupted (so "Continue" can re-launch it), and a short
    /// summary of where it got to.
    struct SessionHold: Equatable {
        let id: String
        let cwd: String
        let mode: RunMode
        let summary: String?
    }

    /// The facts about a finished run that decide the next hold. A value type so
    /// `nextHold` stays pure and testable without a live process.
    struct EndedRun: Equatable {
        let mode: RunMode
        /// The run's reported session id, if any.
        let sessionID: String?
        /// The directory the run's SESSION lives in, or `nil` when it is not
        /// known to be the project root (a kept review runs in its worktree).
        let cwd: String?
        let wasStopped: Bool
        let endedWhileParked: Bool
        let failed: Bool
        /// The session this run was launched resuming (`--resume`), if any.
        let resumedFrom: String?
        let summary: String?
    }

    /// The plan's live `--session` process (#129), adopted by `TaskRunner` when
    /// the session launches and kept until the process exits, is handed off, or
    /// the conversation is closed. Between turns (e.g. after a Stop interrupted
    /// it) it idles as the held conversation; follow-up messages and Continue go
    /// into it over stdin instead of spawning `--resume`. `nil` when no session
    /// process is alive. The agent only tracks it; `TaskRunner` owns writing
    /// `close` / stopping.
    private(set) var liveSession: TaskRun?

    /// The facts about a finished `--session` TURN (#129) that decide the next
    /// hold. A value type so `holdAfterSessionTurn` stays pure.
    struct SessionTurnEnd: Equatable {
        /// The mode the session process was launched in.
        let mode: RunMode
        /// The posture of the turn that ended.
        let posture: SessionPosture
        let sessionID: String?
        /// The directory the session lives in, or `nil` when it is not known to
        /// be the project root (a kept review runs in its worktree).
        let cwd: String?
        let interrupted: Bool
        let failed: Bool
        /// The session the process was launched resuming (`--resume`), if any.
        let resumedFrom: String?
        let summary: String?
    }

    init() {}

    // MARK: - Pure gate

    /// Whether a launch is accepted in `state`: only when `idle`. Pure so the
    /// gate is unit-testable without a live agent.
    static func canStart(state: AgentState) -> Bool {
        state == .idle
    }

    /// The tooltip copy for a disabled launch in `state`, or `nil` when idle
    /// (nothing to explain). Built from `RunMode.activityVerb` while working so
    /// the reason names the activity ("Agent is Executing — send a message or
    /// Stop to interrupt": the dock's composer stays live and sending interrupts).
    static func busyReason(state: AgentState) -> String? {
        switch state {
        case .idle:
            return nil
        case let .working(mode):
            return "Agent is \(mode.activityVerb) — send a message or Stop to interrupt"
        case .needsInput:
            return "Agent is waiting for your answer"
        }
    }

    /// Instance convenience over `canStart(state:)`.
    var canStartNow: Bool { Self.canStart(state: state) }

    /// Instance convenience over `busyReason(state:)`.
    var busyReason: String? { Self.busyReason(state: state) }

    /// True while the agent is doing anything (working or waiting on an answer),
    /// so callers (quit guard, snapshots, `hasRunningRun`) count the agent as
    /// busy for every mode including discuss.
    var isBusy: Bool { state != .idle }

    // MARK: - Send-to-interrupt (#128 review)

    /// What sending a composer message does in the agent's current state.
    enum SendDisposition: Equatable {
        /// Idle: launch the discuss turn now.
        case launchNow
        /// A non-discuss run is live (working or parked on a question): stop it,
        /// then launch the turn from the run's finish path, once the stop has
        /// set the hold.
        case interruptRunThenLaunch
        /// A discuss turn is live: cancel it, then send the new turn in the same
        /// thread.
        case cancelTurnThenLaunch
        /// Busy with nothing live to interrupt, or a send is already queued
        /// behind an interrupt: refuse (the composer keeps the text).
        case refused
        /// #129: a live session process is idle: write the message into it
        /// (`TaskRun.send`) instead of launching a discuss turn.
        case deliverToSession
        /// #129: a live session's turn is in flight (working or parked):
        /// `interrupt` it and queue the message (`queuedSend`); the interrupted
        /// turn's `onTurnEnd` delivers it into the same session.
        case interruptSessionThenDeliver
    }

    /// The pure send decision. `hasLiveRun` is a running non-discuss run
    /// segment; `hasLiveDiscussTurn` a discuss turn's run in flight;
    /// `hasQueuedSend` a message already waiting on an interrupt.
    ///
    /// #129: `hasLiveSession` is a live `--session` process for this plan
    /// (the running session-mode run or the adopted `liveSession`), and
    /// `sessionTurnActive` its `TaskRun.turnActive`. A live session takes
    /// precedence over the fire-and-forget paths; with no session (the
    /// defaults) the decision is exactly the #128 one.
    static func sendDisposition(state: AgentState, hasLiveRun: Bool,
                                hasLiveDiscussTurn: Bool,
                                hasQueuedSend: Bool,
                                hasLiveSession: Bool = false,
                                sessionTurnActive: Bool = false) -> SendDisposition {
        if hasLiveSession {
            if hasQueuedSend { return .refused }
            return sessionTurnActive ? .interruptSessionThenDeliver : .deliverToSession
        }
        switch state {
        case .idle:
            return .launchNow
        case _ where hasQueuedSend:
            return .refused
        case .working(.discuss):
            return hasLiveDiscussTurn ? .cancelTurnThenLaunch : .refused
        case .working, .needsInput:
            return hasLiveRun ? .interruptRunThenLaunch : .refused
        }
    }

    /// A composer message waiting for the run it interrupts to finish. The
    /// runner launches it from that run's finish path (after `nextHold` has
    /// held the stopped run's session), so it can't be lost and needs no
    /// polling. `apply` keeps the per-turn `--apply` posture.
    struct QueuedSend {
        let id = UUID()
        let question: String
        let apply: Bool
        let projectPath: String
        let taskID: String
        var onApplied: (() -> Void)? = nil
    }

    /// The message queued behind an interrupt, if any. Observable so the dock
    /// can show it as a pending bubble until its turn begins.
    private(set) var queuedSend: QueuedSend?

    /// Queues `send` to launch when the interrupted run finishes.
    func queueSend(_ send: QueuedSend) {
        queuedSend = send
    }

    /// Removes and returns the queued send (the run's finish path drains it).
    func takeQueuedSend() -> QueuedSend? {
        defer { queuedSend = nil }
        return queuedSend
    }

    // MARK: - Run segments

    /// Appends `run` as a `.run` segment and enters `working(run.mode)`, unless
    /// the gate refuses (not idle). Returns whether it was accepted. The caller
    /// starts the process after a `true`.
    ///
    /// Before appending, prior FINISHED `.run` segments are pruned (#121) so the
    /// transcript renders only the active/most-recent run instead of a growing
    /// stack of logs that overflows the dock's height cap. Discuss `.turn`
    /// segments are left untouched — they persist until "New conversation". A
    /// still-live run cannot be here (the gate would have refused), so this never
    /// drops an in-flight run.
    ///
    /// #129: an idle `--session` run's segment is pruned too (its process is
    /// alive between turns but not working — the gate is idle). Continue
    /// re-begins the live session's OWN run, which therefore moves to the end
    /// of the transcript instead of appearing twice.
    @discardableResult
    func beginRunSegment(_ run: TaskRun) -> Bool {
        guard canStartNow else { return false }
        transcript.removeAll {
            if case let .run(existing) = $0 {
                return !existing.isRunning || existing.session || existing === run
            }
            return false
        }
        transcript.append(.run(run))
        currentRun = run
        state = .working(run.mode)
        return true
    }

    /// Re-reads `run`'s live state to keep the gate in sync while it is in
    /// flight: an interactive run that parked on an `AskUserQuestion` moves the
    /// agent to `needsInput`; once answered it returns to `working(mode)`. No-op
    /// once the agent is idle (the run finished).
    ///
    /// #129: a discuss/apply-posture turn inside a `--session` run reads as
    /// `working(.discuss)` whatever mode launched the session.
    func syncStateFromRun(_ run: TaskRun) {
        guard isBusy else { return }
        if run.pendingQuestion != nil {
            state = .needsInput
        } else {
            state = .working(Self.isDiscussionTurn(run) ? .discuss : run.mode)
        }
    }

    /// True when `run`'s current (or, once idle, last) turn is a discuss or
    /// apply turn: a discuss-mode run, or a `--session` turn whose posture is
    /// `discuss` / `apply` (#129). Pure over the run's state.
    static func isDiscussionTurn(_ run: TaskRun) -> Bool {
        guard run.session else { return run.mode == .discuss }
        let posture = run.turnPosture ?? TaskRun.initialPosture(mode: run.mode, apply: run.apply)
        return posture != .action
    }

    /// Finalises a run segment: records its session/summary into lineage and
    /// returns the agent to `idle`. The segment stays in the transcript.
    ///
    /// A `.review` run records only a RESUMABLE review session
    /// (`resumableReviewSession`): a `kept` review ran with the kept worktree as
    /// its cwd, so the CLI can't resume its session from the project root —
    /// recording a nil session makes the composer naturally carry the summary as
    /// context instead of resuming a session the CLI can't find.
    ///
    /// #128: also advances the session `hold` via `nextHold`, against
    /// `projectRoot` (the path the run was launched for; defaults to the run's
    /// own project path).
    func completeRunSegment(_ run: TaskRun, projectRoot: String? = nil) {
        let sessionID = run.mode == .review
            ? TaskRunner.resumableReviewSession(sessionID: run.sessionID,
                                                location: run.reviewLocation)
            : run.sessionID
        let ended = EndedRun(run)
        let interrupted = run.wasStopped || run.endedWhileParked
        let root = projectRoot ?? run.runProjectPath ?? ""
        recordLineage(sessionID: sessionID,
                      cwd: run.runProjectPath ?? "",
                      // An interrupted run rarely has a clean reply; fall back
                      // to its last streamed text so a fresh turn has context.
                      summary: interrupted ? ended.summary : run.reply,
                      mode: run.mode,
                      interrupted: interrupted)
        if run.session, !interrupted, !(run.sessionID ?? "").isEmpty {
            // #129: a session process that exits on its own ended on a turn
            // (typically a finished action, e.g. a Continue of the held
            // session, which wasn't launched with `--resume` of it), so the
            // per-turn rule decides. A SIGTERM stop / abandoned question, or a
            // session that never reported an id, still goes through `nextHold`.
            hold = Self.holdAfterSessionTurn(current: hold, turn: SessionTurnEnd(run),
                                             projectRoot: root)
        } else {
            hold = Self.nextHold(current: hold, endedRun: ended, projectRoot: root)
        }
        state = .idle
    }

    // MARK: - Session hold (#128)

    /// The pure hold transition for a run that just ended.
    ///
    /// - Discuss turns and capture modes never touch the hold.
    /// - A run whose session doesn't live in `projectRoot` (a kept review) never
    ///   sets it and leaves any existing hold intact.
    /// - An INTERRUPTED run (stopped, or abandoned while parked) with a session
    ///   sets the hold to that session (re-pointing it when a held run is
    ///   stopped again). Interrupted before any session arrived: unchanged.
    /// - A failed run keeps the current hold.
    /// - A clean finish of a run launched FROM the hold clears it; any other
    ///   clean finish leaves it as it was (so a clean run with no hold stays nil).
    static func nextHold(current: SessionHold?, endedRun: EndedRun,
                         projectRoot: String) -> SessionHold? {
        guard endedRun.mode != .discuss, endedRun.mode.usesTaskID else { return current }
        guard let cwd = endedRun.cwd, cwd == projectRoot else { return current }
        if endedRun.wasStopped || endedRun.endedWhileParked {
            guard let id = endedRun.sessionID, !id.isEmpty else { return current }
            return SessionHold(id: id, cwd: cwd, mode: endedRun.mode,
                               summary: endedRun.summary)
        }
        if endedRun.failed { return current }
        if let current, endedRun.resumedFrom == current.id { return nil }
        return current
    }

    /// The pure hold transition for a `--session` turn that just ended (#129),
    /// beside `nextHold` (which still governs a session PROCESS's finish and
    /// every fire-and-forget run).
    ///
    /// - A session whose cwd isn't `projectRoot`, or with no session id, leaves
    ///   the hold as it was.
    /// - An INTERRUPTED turn holds the session. A turn of the held session
    ///   (same id, or a process resumed from it) keeps the hold's interrupted
    ///   mode and re-points its id; otherwise the session's launch mode is held,
    ///   except discuss/capture launches, which (as in `nextHold`) never hold.
    /// - A clean `action` turn of the held session clears the hold (a finished
    ///   action closes its session); a failed one keeps it.
    /// - Clean `discuss` / `apply` turns leave the hold unchanged.
    static func holdAfterSessionTurn(current: SessionHold?, turn: SessionTurnEnd,
                                     projectRoot: String) -> SessionHold? {
        guard let cwd = turn.cwd, cwd == projectRoot,
              let id = turn.sessionID, !id.isEmpty else { return current }
        let continuesHold = current.map { $0.id == id || $0.id == turn.resumedFrom } ?? false
        if turn.interrupted {
            if continuesHold, let current {
                return SessionHold(id: id, cwd: current.cwd, mode: current.mode,
                                   summary: turn.summary ?? current.summary)
            }
            guard turn.mode != .discuss, turn.mode.usesTaskID else { return current }
            return SessionHold(id: id, cwd: cwd, mode: turn.mode, summary: turn.summary)
        }
        if turn.posture == .action, !turn.failed, continuesHold { return nil }
        // A clean follow-up (discuss/apply) turn of a session LAUNCHED as a
        // resumable action, with nothing yet held, establishes that action's
        // mode hold (#140). This recovers the case where the action turn was
        // interrupted before its session id arrived (so `endSessionTurn` set no
        // hold): the delivered follow-up carries the id, and the plan must still
        // be able to Continue / resume the action rather than strand read-only.
        // A session launched purely to discuss (`mode == .discuss`) still never
        // holds, mirroring `nextHold`.
        if current == nil, turn.mode != .discuss, turn.mode.usesTaskID, !turn.failed {
            return SessionHold(id: id, cwd: cwd, mode: turn.mode, summary: turn.summary)
        }
        return current
    }

    /// Applies a finished session turn (#129): advances the hold via
    /// `holdAfterSessionTurn`, records lineage, and returns the gate to `idle`.
    /// The session process stays alive; callers adopt it as `liveSession` and
    /// drain any `queuedSend`.
    func endSessionTurn(_ run: TaskRun, projectRoot: String) {
        let turn = SessionTurnEnd(run)
        hold = Self.holdAfterSessionTurn(current: hold, turn: turn, projectRoot: projectRoot)
        recordLineage(sessionID: run.sessionID,
                      cwd: run.runProjectPath ?? "",
                      summary: turn.interrupted ? turn.summary : run.reply,
                      mode: run.mode,
                      interrupted: turn.interrupted)
        state = .idle
    }

    /// Adopts `run` as the plan's live session process (#129).
    func adoptLiveSession(_ run: TaskRun) {
        liveSession = run
    }

    /// Releases a session run whose turn just ended with the process alive
    /// (#129): it stops being the plan's `currentRun` (so it no longer reads as
    /// a running task run) or the thread's `activeRun`. Its `.run` segment stays
    /// in the transcript; `liveSession` still tracks the process.
    func releaseSessionTurn(_ run: TaskRun) {
        if currentRun === run { currentRun = nil }
        if thread.activeRun === run { thread.activeRun = nil }
    }

    /// Ends a discuss/apply turn that ran inside a live session (#129): the
    /// thread's turn completes (or, `interrupted`, reads as cancelled), the hold
    /// follows `holdAfterSessionTurn` (and, on a clean turn, the discuss re-point
    /// rule), lineage records the session, the run is released and the gate
    /// returns to `idle`. The process stays alive.
    func endSessionDiscussTurn(_ run: TaskRun, projectRoot: String, interrupted: Bool) {
        if interrupted {
            thread.markLastTurnInterrupted()
        } else if let turnID = thread.turns.last?.id {
            thread.completeTurn(id: turnID, error: run.error)
        }
        mirrorLastTurn()
        // The turn is a discussion whatever the snapshot reads (a run whose
        // turn events were never seen would report its launch posture).
        let snapshot = SessionTurnEnd(run)
        let turn = SessionTurnEnd(mode: snapshot.mode,
                                  posture: snapshot.posture == .action ? .discuss : snapshot.posture,
                                  sessionID: snapshot.sessionID, cwd: snapshot.cwd,
                                  interrupted: interrupted, failed: snapshot.failed,
                                  resumedFrom: snapshot.resumedFrom, summary: snapshot.summary)
        hold = Self.holdAfterSessionTurn(current: hold, turn: turn, projectRoot: projectRoot)
        if !interrupted {
            let failed = run.error != nil || thread.turns.last?.error != nil
            hold = Self.holdAfterDiscussTurn(current: hold, resumedFrom: run.resume,
                                             sessionID: run.sessionID, failed: failed)
        }
        recordLineage(sessionID: run.sessionID ?? thread.sessionID,
                      cwd: projectRoot,
                      summary: thread.turns.last?.reply,
                      mode: .discuss)
        releaseSessionTurn(run)
        state = .idle
    }

    /// Forgets the live session (it closed, exited, or was handed off) and
    /// returns it so the caller can `close()` it. `nil` when none.
    @discardableResult
    func dropLiveSession() -> TaskRun? {
        defer { liveSession = nil }
        return liveSession
    }

    /// The run whose `AskUserQuestion` the dock should show (#129): the first
    /// of the current run, the live session, or the active discuss run that is
    /// parked on a question; `nil` when none is.
    var pendingQuestionRun: TaskRun? {
        [currentRun, liveSession, activeDiscussRun]
            .compactMap { $0 }
            .first { $0.pendingQuestion != nil }
    }

    /// The held session an action launched in `cwd` should resume, or `nil`
    /// when nothing is held or the hold lives in another directory.
    func heldResume(forCwd cwd: String) -> String? {
        guard let hold, hold.cwd == cwd else { return nil }
        return hold.id
    }

    /// The pure hold rule for a finished DISCUSS turn (#128): a turn that
    /// resumed the hold and reported a session re-points the hold at that
    /// session (keeping the interrupted mode), so a later Continue carries the
    /// discussion even if the CLI forked a new session id. A failed turn, a turn
    /// that didn't resume the hold, or one with no session keeps it unchanged.
    static func holdAfterDiscussTurn(current: SessionHold?, resumedFrom: String?,
                                     sessionID: String?, failed: Bool) -> SessionHold? {
        guard let current, !failed, resumedFrom == current.id,
              let sessionID, !sessionID.isEmpty else { return current }
        return SessionHold(id: sessionID, cwd: current.cwd, mode: current.mode,
                           summary: current.summary)
    }

    /// The session a discuss turn in `cwd` resumes (#128): the held session
    /// when one lives here, else the #118 lineage session.
    func discussResume(forCwd cwd: String) -> String? {
        heldResume(forCwd: cwd) ?? resumeSession(forCwd: cwd)
    }

    /// The summary and its framing source a FRESH discuss turn in `cwd` should
    /// carry, or `nil` when the turn resumes a session (held or lineage) in
    /// `cwd`, or there is nothing to carry. A hold living elsewhere frames its
    /// summary as the interrupted run; otherwise lineage decides (an interrupted
    /// run, a finished non-review run, or — as before — a review).
    func freshTurnContext(cwd: String) -> (summary: String, source: DiscussionThread.ContextSource)? {
        if heldResume(forCwd: cwd) != nil { return nil }
        if let hold, let summary = hold.summary, !summary.isEmpty {
            return (summary, .interruptedRun(hold.mode))
        }
        guard let summary = contextForFreshTurn(cwd: cwd), !summary.isEmpty,
              let last = lastSession else { return nil }
        switch last.mode {
        case let mode? where last.interrupted:
            return (summary, .interruptedRun(mode))
        case let mode? where mode != .review && mode != .discuss:
            return (summary, .finishedRun(mode))
        default:
            return (summary, .review)
        }
    }

    /// "Close conversation" (#128): a full idle-only reset — transcript,
    /// thread, lineage AND the hold — so the next action starts clean. Returns
    /// whether it ran (refused while the agent is busy). The live session
    /// process (#129) is closed by `TaskRunner.closeConversation`.
    @discardableResult
    func closeConversation() -> Bool {
        guard reset() else { return false }
        hold = nil
        return true
    }

    // MARK: - Discuss turns (delegated to the owned thread)

    /// Begins a discuss turn for `question` through the gate: appends a pending
    /// turn to the owned thread, mirrors it as a `.turn` segment, and enters
    /// `working(.discuss)`. Returns the session id the turn should resume (`nil`
    /// for a fresh conversation), or `nil` when the gate REFUSES — callers must
    /// distinguish refusal from "fresh turn" via the gate, so they check
    /// `canStartNow` first or observe the unchanged state. `apply` is accepted by
    /// the gate identically to a read-only turn; it only affects the launched
    /// `TaskRun`.
    @discardableResult
    func beginDiscussTurn(question: String, apply: Bool) -> String? {
        guard canStartNow else { return nil }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resume = thread.beginTurn(question: trimmed)
        mirrorLastTurn()
        state = .working(.discuss)
        return resume
    }

    /// Folds one runner event into the owned thread's pending turn and re-mirrors
    /// it into the transcript. No-op once idle.
    ///
    /// #129: a session discuss turn can park on `AskUserQuestion`; `.question`
    /// moves the gate to `needsInput`. Once answered, `syncStateFromRun` on the
    /// discuss run returns it to `working(.discuss)`.
    func applyDiscussEvent(_ event: RunEvent) {
        guard isBusy else { return }
        thread.apply(event)
        mirrorLastTurn()
        if case .question = event {
            state = .needsInput
        }
    }

    /// Finalises the pending discuss turn (any path): completes it on the thread,
    /// re-mirrors it, records lineage from the thread's session, and returns to
    /// `idle`.
    ///
    /// `cwd` is the directory the turn actually ran in (the project path the
    /// discuss run started in), so chained discuss turns keep the lineage cwd
    /// correct — using `lastSession?.cwd` would carry over a prior review's
    /// worktree directory and make the next composer wrongly resume/reframe.
    ///
    /// `resumedFrom` (#128) is the session the turn resumed; when that was the
    /// held session the hold follows the turn's session (`holdAfterDiscussTurn`).
    func completeDiscussTurn(error: String?, cwd: String = "", resumedFrom: String? = nil) {
        guard let turnID = thread.turns.last?.id else {
            state = .idle
            return
        }
        thread.completeTurn(id: turnID, error: error)
        mirrorLastTurn()
        let failed = error != nil || thread.turns.last?.error != nil
        hold = Self.holdAfterDiscussTurn(current: hold, resumedFrom: resumedFrom,
                                         sessionID: thread.sessionID, failed: failed)
        recordLineage(sessionID: thread.sessionID,
                      cwd: cwd,
                      summary: thread.turns.last?.reply,
                      mode: .discuss)
        state = .idle
    }

    /// Cancels the pending discuss turn, keeping history and the session, and
    /// returns to `idle`. Mirrors the updated turn.
    func cancelDiscussTurn() {
        thread.cancelPendingTurn()
        mirrorLastTurn()
        state = .idle
    }

    /// Clears the agent's discuss history ("New conversation" for a thread whose
    /// turn was just terminated): drops every `.turn` segment, forgets lineage,
    /// and returns the agent to `idle`. The owned thread is reset by the caller.
    /// Run segments (execute/review logs) are kept — only the conversation is
    /// cleared, mirroring the pre-#117 `resetDiscussion` contract.
    func transcriptReset() {
        transcript.removeAll {
            if case .turn = $0 { return true }
            return false
        }
        lastSession = nil
        state = .idle
    }

    /// Mirrors the thread's last turn into the matching `.turn` segment (or
    /// appends a new one), so the transcript reflects the live turn. Turns carry
    /// stable UUIDs, so an existing segment is updated in place.
    private func mirrorLastTurn() {
        guard let turn = thread.turns.last else { return }
        if let index = transcript.lastIndex(where: {
            if case let .turn(existing) = $0 { return existing.id == turn.id }
            return false
        }) {
            transcript[index] = .turn(turn)
        } else {
            transcript.append(.turn(turn))
        }
    }

    // MARK: - Lineage

    /// Records the last run/turn's session, the directory it ran in, and its
    /// clean summary for the composer's resume-or-reframe decision. An empty
    /// session id is treated as none.
    func recordLineage(sessionID: String?, cwd: String, summary: String?,
                       mode: RunMode? = nil, interrupted: Bool = false) {
        let id = (sessionID?.isEmpty ?? true) ? nil : sessionID
        lastSession = LastSession(id: id, cwd: cwd, summary: summary,
                                  mode: mode, interrupted: interrupted)
    }

    /// The session a composer running in `cwd` may resume: the lineage session
    /// when it ran in the SAME directory, else `nil`. Mirrors
    /// `resumableReviewSession`'s per-directory rule.
    func resumeSession(forCwd cwd: String) -> String? {
        guard let last = lastSession, last.cwd == cwd else { return nil }
        return last.id
    }

    /// The context a FRESH turn in `cwd` should carry when the lineage session
    /// can't be resumed there (different directory, or no session): the prior
    /// segment's summary. `nil` when the session resumes in `cwd` (no extra
    /// context needed) or there is no summary.
    func contextForFreshTurn(cwd: String) -> String? {
        guard let last = lastSession else { return nil }
        if last.id != nil, last.cwd == cwd { return nil }
        return last.summary
    }

    // MARK: - Reset ("New conversation")

    /// Clears the transcript and lineage so the next turn starts a fresh
    /// conversation. Allowed ONLY while idle; returns whether it ran.
    @discardableResult
    func reset() -> Bool {
        guard canStartNow else { return false }
        transcript = []
        thread.reset()
        currentRun = nil
        lastSession = nil
        return true
    }

    /// Drops the finished run segment (e.g. the user dismissed its log / an
    /// errored capture's placeholder). No-op while the run is still in flight.
    /// Removes it from the transcript too so the dock doesn't keep rendering it.
    func dismissCurrentRun() {
        guard let run = currentRun, !run.isRunning else { return }
        transcript.removeAll {
            if case let .run(existing) = $0 { return existing === run }
            return false
        }
        currentRun = nil
    }

    /// The live discuss turn's run, if any (held on the owned thread). Exposed so
    /// the runner's stop/cancel paths can reach it uniformly through the agent.
    var activeDiscussRun: TaskRun? { thread.activeRun }

    #if DEBUG
    /// Test seam: forces the gate into `working(mode)` without launching a
    /// process, so the gate matrix is testable. DEBUG-only.
    func enterWorkingForTesting(_ mode: RunMode) {
        state = .working(mode)
    }

    /// Test seam: forces the gate into `needsInput` without a live run.
    /// DEBUG-only.
    func enterNeedsInputForTesting() {
        state = .needsInput
    }

    /// Test seam: installs a session hold directly. DEBUG-only.
    func setHoldForTesting(_ hold: SessionHold?) {
        self.hold = hold
    }

    /// Test seam: adopts a pre-built `TaskRun` as this agent's current run
    /// segment WITHOUT going through the gate (mirrors the old
    /// `TaskRunner.ingestRunForTesting`, which inserted straight into `runs`).
    /// The gate reflects the run's live state: `working(mode)` while running,
    /// else `idle`. DEBUG-only.
    func adoptRunForTesting(_ run: TaskRun) {
        transcript.append(.run(run))
        currentRun = run
        state = run.isRunning ? .working(run.mode) : .idle
    }
    #endif
}

/// One entry in a `PlanAgent`'s unified transcript: either a `TaskRun`
/// (execute/elaborate/review/complete/capture) rendered as a collapsible run
/// log, or a `DiscussionTurn` rendered inline. Identifiable so the dock's list
/// has stable identity: a run segment keys on the run's object identity, a turn
/// segment on the turn's UUID.
enum AgentSegment: Identifiable {
    case run(TaskRun)
    case turn(DiscussionTurn)

    var id: String {
        switch self {
        case let .run(run):
            return "run:" + ObjectIdentifier(run).debugDescription
        case let .turn(turn):
            return "turn:" + turn.id.uuidString
        }
    }
}

extension PlanAgent.SessionTurnEnd {
    /// Snapshots a session run's LAST turn (#129). A kept review's session
    /// lives under its worktree, so `cwd` is `nil`. The posture falls back to
    /// the launch posture before any turn has started; the summary prefers the
    /// turn's clean reply, else the last streamed text chunk.
    @MainActor
    init(_ run: TaskRun) {
        let keptReview = run.mode == .review && run.reviewLocation == .kept
        let lastText = run.lines.reversed().lazy.compactMap { logged -> String? in
            if case let .text(chunk) = logged.event { return chunk }
            return nil
        }.first
        self.init(mode: run.mode,
                  posture: run.turnPosture ?? TaskRun.initialPosture(mode: run.mode, apply: run.apply),
                  sessionID: run.sessionID,
                  cwd: keptReview ? nil : run.runProjectPath,
                  interrupted: run.lastTurnInterrupted,
                  failed: run.error != nil,
                  resumedFrom: run.resume,
                  summary: run.reply ?? lastText)
    }
}

extension PlanAgent.EndedRun {
    /// Snapshots a finished `TaskRun`. A kept review's session lives under the
    /// kept worktree, so its `cwd` is `nil` (never the project root). The
    /// summary prefers the clean reply, else the last streamed text chunk (a
    /// stopped run rarely has a reply).
    @MainActor
    init(_ run: TaskRun) {
        let keptReview = run.mode == .review && run.reviewLocation == .kept
        let lastText = run.lines.reversed().lazy.compactMap { logged -> String? in
            if case let .text(chunk) = logged.event { return chunk }
            return nil
        }.first
        self.init(mode: run.mode,
                  sessionID: run.sessionID,
                  cwd: keptReview ? nil : run.runProjectPath,
                  wasStopped: run.wasStopped,
                  endedWhileParked: run.endedWhileParked,
                  failed: run.error != nil,
                  resumedFrom: run.resume,
                  summary: run.reply ?? lastText)
    }
}
