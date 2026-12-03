import SwiftUI
import OSLog

private let executePendingLog = Logger(subsystem: "com.plans.desktop", category: "ExecutePendingModal")

/// The "direct Execute" capture sheet (#088) — the dialog a PENDING
/// (un-elaborated) plan's direct-Execute action opens. It hands the plan
/// straight to `plan-execute`, which auto-elaborates it inline (optionally with
/// the Deep reasoning pass and this sheet's guidance) and THEN executes, giving
/// pending plans the one-click Execute that elaborated plans already have (#078)
/// without the separate Elaborate → wait → Execute round trip.
///
/// It is cloned from `ElaborateModal`: single-purpose (the target project + task
/// are FIXED via `init(taskID:projectPath:)`, so there is no project picker and
/// NO draft persistence), an OPTIONAL `PlanTextEditor` guidance box (an empty box
/// submits a bare direct-execute), and image paste/drop staging (#085) — thumbnails
/// shown in a strip and, at submit, written under Application Support and appended
/// to the guidance as markdown references. It adds the "Keep" toggle lifted from
/// `ExecuteModal` so the execution worktree can be preserved for review in place.
/// Both toggles are always enabled: this whole sheet IS an execute run, so there
/// is no gating Execute toggle (exactly as Deep is always on inside `ElaborateModal`
/// and Keep inside `ExecuteModal`).
///
/// On submit it hands the (image-flattened) guidance — or `nil` when blank — plus
/// the Deep and Keep flags to `TaskRunner.run(... mode: .execute)`, whose spawned
/// process is the SOLE writer of `.plans/` (§2 read-only); this view never touches
/// the filesystem itself except to stage images under Application Support.
///
/// It reuses `NewPlanModal`'s `PlanTextEditor` and editor styling and matches the
/// sibling run sheets' frame so the modals feel like one family.
///
/// It also serves a REVIEW-state plan's Execute (#091) via `forReview`: the box
/// then collects additional context for another execution pass, and the Deep
/// toggle is hidden — the plan is already elaborated, so there is no inline
/// elaboration pass for Deep to deepen.
struct ExecutePendingModal: View {
    /// The task being executed; fixed for this sheet's lifetime.
    let taskID: String

    /// The owning project's path; fixed for this sheet's lifetime. Handed to the
    /// runner so the execute run targets the right project's `.plans/`.
    let projectPath: String

    /// Whether this sheet executes a plan in `review` / `in-review` (#091) rather
    /// than a pending one. Fixed for the sheet's lifetime; drives the placeholder
    /// copy and whether the Deep toggle is offered.
    var forReview: Bool = false

    /// The "Work this task" runner whose `.execute` run drives plan-execute (the
    /// sole `.plans/` writer, §2).
    @Environment(TaskRunner.self) private var runner

    /// Dismisses the sheet (Cancel and post-submit).
    @Environment(\.dismiss) private var dismiss

    /// The in-flight guidance text. OPTIONAL — an empty box is a valid submit
    /// (a bare direct-execute). Not persisted; this sheet keeps no draft.
    @State private var text = ""

    /// Whether the "Elaborate first" toggle is on (#133): auto-elaborate a PENDING
    /// plan inline before executing (the always-on #088 behaviour). Defaults ON so
    /// the common path is byte-for-byte today's auto-elaborating execute; turning it
    /// off is the new opt-out that skips the inline elaboration pass and executes the
    /// pending plan as-is (threaded to `run-task.ts`'s `--no-elaborate`). Pending-only
    /// (gated by `offersDeep(forReview:)`): a review plan is already elaborated, so
    /// there is nothing to gate. Not persisted — this sheet keeps no draft — so it
    /// starts ON on every open.
    @State private var elaborateFirst = true

    /// Whether the "Deep" toggle is on (#065): auto-elaborate the plan via a
    /// reasoning sub-agent (plans-cc `deep` mode) before executing. Only meaningful
    /// when `elaborateFirst` is on (the Deep toggle is disabled otherwise, #133) —
    /// it tunes the inline elaboration pass, so with no pass there is nothing to
    /// deepen.
    @State private var deep = false

    /// Whether the "Keep" toggle is on (#078): preserve the execution git
    /// worktree past finish so `/plan-review` can review the plan in place. Always
    /// enabled here; not persisted, so Keep starts off on every open and is an
    /// explicit opt-in.
    @State private var keep = false

    /// Whether the project's plans-cc config (`execution.keep`) keeps every
    /// execution worktree anyway. Read on appear; when set, Keep shows on and
    /// locked, since unticking it would not stop plans-cc keeping the worktree.
    @State private var keepForced = false

    /// Whether the project's plans-cc config (`execution.review: "pinned"`)
    /// removes every execution worktree anyway. Read on appear; when set, Keep
    /// shows off and locked, since plans-cc ignores the `keep` keyword there.
    @State private var keepForcedOff = false

    /// The PNG bytes of the images pasted/dropped into the guidance editor
    /// (#085), in staging order — empty when none are staged. NOT persisted;
    /// written to disk under Application Support and appended to the guidance as
    /// markdown references only at submit time.
    @State private var imageDatas: [Data] = []

    /// The minimum editor height (one comfortable multi-line box) before it
    /// stretches to fill the remaining sheet space. Matches `NewPlanModal`.
    private static let editorMinHeight: CGFloat = 160

    /// The guidance editor's font — the same prompt-box-sized hero
    /// `NewPlanModal` uses, shared by the real text and the placeholder.
    private static let editorFont = NSFont.preferredFont(forTextStyle: .title2)

    /// The editor's `textContainerInset`. The placeholder is positioned against
    /// this exact value (plus the text container's line-fragment padding) so it
    /// lands precisely on the caret — same approach as `NewPlanModal`.
    private static let editorInset = CGSize(width: 12, height: 10)

    /// The trimmed guidance. Empty is allowed — it simply means "no guidance",
    /// and submit stays enabled (see `submit`).
    /// The editor placeholder: optional guidance for a pending plan's inline
    /// elaboration, or optional context for another pass on a review plan.
    static func placeholder(taskID: String, forReview: Bool) -> String {
        forReview
            ? "Add optional context for another pass on plan #\(taskID)…"
            : "Add optional guidance for executing plan #\(taskID)…"
    }

    /// Whether the Deep toggle is offered. Deep only affects the inline
    /// elaboration of a pending plan, so a review plan (already elaborated) hides it.
    static func offersDeep(forReview: Bool) -> Bool {
        !forReview
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Execute #\(taskID)")
                .font(.headline)

            editor

            imagePreview

            HStack(spacing: 16) {
                // This sheet's only action is an execute run, so unlike
                // `NewPlanModal` there is no gating Execute toggle — Keep is always
                // enabled here. Deep, however, IS gated (by "Elaborate first", below)
                // because it only tunes the inline elaboration pass. They sit together
                // in one row like `ElaborateModal`'s toggle row.
                // "Elaborate first" (#133) surfaces #088's always-on inline
                // auto-elaboration as an explicit, defaulted-ON opt-out, and gates
                // the Deep toggle (which only tunes that pass). It reads left-to-right
                // as the parent of Deep, so it sits BEFORE it. Pending-only, hidden
                // for a review plan via the same predicate Deep uses — a review plan
                // is already elaborated, so there is nothing to gate.
                if Self.offersDeep(forReview: forReview) {
                    Toggle("Elaborate first", isOn: $elaborateFirst)
                        .toggleStyle(.checkbox)
                        .help("Auto-elaborate this pending plan inline before executing; turn off to execute it as-is")
                }
                if Self.offersDeep(forReview: forReview) {
                    // Deep only tunes the inline elaboration pass, so it reads best
                    // right after "Elaborate first" and is enabled only while that is
                    // on (#133) — mirroring how `NewPlanModal` disables Deep unless
                    // Elaborate is on.
                    Toggle("Deep", isOn: $deep)
                        .toggleStyle(.checkbox)
                        .help("Auto-elaborate the plan via a reasoning sub-agent (plans-cc `deep` mode) before executing")
                        .disabled(!elaborateFirst)
                }
                Toggle("Keep", isOn: $keep)
                    .toggleStyle(.checkbox)
                    .help(keepForcedOff
                          ? "This project reviews in its pinned worktree, so execution worktrees are always removed"
                          : keepForced
                          ? "This project's plans config keeps every execution worktree"
                          : "Keep the execution worktree after finishing, so the plan can be reviewed in place")
                    .disabled(keepForced || keepForcedOff)
                    .onAppear {
                        let config = PlansGitHelper.executionConfig(root: projectPath)
                        keepForced = config.keepIsForced
                        keepForcedOff = config.keepIsForcedOff
                        if keepForced { keep = true }
                        if keepForcedOff { keep = false }
                    }
                Spacer()
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // ⌘↩ submits (a bare Return inserts a newline in the multi-line
                // editor, so the submit shortcut is the Command-modified Return).
                // Never disabled — the guidance is optional.
                Button("Execute") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(16)
        .frame(minWidth: 460, minHeight: 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Editor (auto-growing guidance box)

    /// The guidance editor with the placeholder + rounded-border styling lifted
    /// from `NewPlanModal.editor` (reusing its `PlanTextEditor`). It stretches to
    /// fill the remaining vertical space in the sheet (floored at
    /// `editorMinHeight`); the editor scrolls internally once the content
    /// exceeds the visible box. Image paste/drop IS wired here (#085):
    /// `onImagePasted` stages the PNG bytes into `imageDatas`, which the
    /// `imagePreview` strip renders and `submit` flattens into the guidance.
    private var editor: some View {
        ZStack(alignment: .topLeading) {
            PlanTextEditor(
                text: $text,
                font: Self.editorFont,
                inset: Self.editorInset,
                onImagePasted: { imageDatas.append($0) }
            )
                .frame(minHeight: Self.editorMinHeight, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                )

            if text.isEmpty {
                // The placeholder shares the editor's exact text origin (the
                // `editorInset` plus the text container's ~5pt leading line
                // fragment padding), so it sits precisely on the caret at any
                // font — same alignment trick as `NewPlanModal.editor`. The
                // wording flags that the field is optional, since submitting an
                // empty box is a first-class path here.
                Text(Self.placeholder(taskID: taskID, forReview: forReview))
                    .font(Font(Self.editorFont))
                    .foregroundStyle(.secondary)
                    .padding(.leading, Self.editorInset.width + 5)
                    .padding(.top, Self.editorInset.height)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Image preview (#085)

    /// A horizontally-scrolling row of thumbnails — one per staged pasted/dropped
    /// image — each with its OWN Remove control, shown only while at least one
    /// image is staged. When `imageDatas` is empty NOTHING is rendered, so the
    /// editor/placeholder layout is unchanged for the common no-image case.
    ///
    /// Each Remove drops JUST that staged blob (`imageDatas.remove(at:)`, bounds-
    /// guarded); the on-disk write + guidance flattening happen only at submit,
    /// never here. Ported from `NewPlanModal.imagePreview` minus the `persistDraft`
    /// call — this sheet keeps no draft. The row scrolls horizontally so many
    /// staged images can't blow out the modal width.
    ///
    /// Iterating `imageDatas.indices` is safe here: each Remove is a discrete user
    /// action that mutates state and forces a re-render before the next removal, so
    /// no stale index is ever used across two removals in one pass.
    @ViewBuilder
    private var imagePreview: some View {
        if !imageDatas.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(imageDatas.indices, id: \.self) { index in
                        if let nsImage = NSImage(data: imageDatas[index]) {
                            VStack(spacing: 4) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                                    )

                                Button {
                                    guard imageDatas.indices.contains(index) else { return }
                                    imageDatas.remove(at: index)
                                } label: {
                                    Label("Remove", systemImage: "xmark.circle")
                                        .labelStyle(.iconOnly)
                                }
                                .buttonStyle(.borderless)
                                .help("Remove this staged image")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Submit

    /// Hands the guidance, the Deep flag, and the Keep flag to `TaskRunner.run`
    /// in `.execute` mode (the spawned process is the sole `.plans/` writer, §2)
    /// and dismisses.
    ///
    /// When images are staged (#085), each is saved under Application Support and
    /// its markdown reference appended to the guidance via
    /// `CaptureImageStore.saveAndFlatten` — so an image-only submit (empty typed
    /// box, staged image) still sends a non-nil `description` carrying just the
    /// `![pasted image](file://…)` references. With NO images staged an
    /// empty/whitespace-only box passes `nil` (a bare direct-execute), a non-empty
    /// box passes the trimmed text.
    private func submit() {
        let trimmed = trimmedText
        let description: String?
        if imageDatas.isEmpty {
            description = trimmed.isEmpty ? nil : trimmed
        } else {
            description = CaptureImageStore().saveAndFlatten(
                description: trimmed,
                imageDatas: imageDatas
            )
        }
        executePendingLog.notice("modal direct-Execute submitted: task=\(self.taskID, privacy: .public) elaborateFirst=\(self.elaborateFirst) deep=\(self.deep) keep=\(self.keep) hasGuidance=\(description != nil) forReview=\(self.forReview)")
        // When "Elaborate first" is OFF there is no inline elaboration pass, so Deep
        // (which only tunes that pass) must not ride along even if it was toggled on
        // before the checkbox was cleared (#133). Pass `deep: false` in that case
        // rather than the stored value. With the checkbox ON (the default),
        // `noElaborate` is false and `deep` is passed as-is — byte-for-byte today's
        // behaviour.
        runner.run(
            projectPath: projectPath,
            taskID: taskID,
            mode: .execute,
            description: description,
            deep: elaborateFirst ? deep : false,
            keep: keep,
            noElaborate: !elaborateFirst
        )
        dismiss()
    }
}
