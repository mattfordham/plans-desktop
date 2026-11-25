import Foundation
import Observation
import OSLog

/// Subsystem logger for the task runner. View with:
///   log stream --predicate 'subsystem == "com.plans.desktop"' --level debug
/// or in Console.app filtered to subsystem `com.plans.desktop`.
private let runnerLog = Logger(subsystem: "com.plans.desktop", category: "TaskRunner")

/// A single decoded line of the bundled Node script's NDJSON progress stream.
///
/// This is the Swift mirror of the segment-1 Node contract (`run-task.js`,
/// Data Contract / step 2). The script writes exactly one JSON object per line
/// to stdout, discriminated by a `kind` field:
///
/// - `{"kind":"activity","tool":"Edit","detail":"…"}`
/// - `{"kind":"text","chunk":"…"}`
/// - `{"kind":"denied","tool":"mcp__sentry__…"}`
/// - `{"kind":"session","sessionId":"…"}`
/// - `{"kind":"reply","text":"…","sessionId":"…"}`
/// - `{"kind":"done","costUsd":<number>,"turns":<number>,"stopReason":"…"}`
///   (`"interrupted":true` is added only for a `--session` turn ended by an
///   `interrupt`, #129)
/// - `{"kind":"error","message":"…"}`
/// - `{"kind":"captured","taskId":"…"}` (#100)
/// - `{"kind":"question","toolUseId":"…","questions":[…]}` (#083; answered with
///   an `answer` line on stdin)
/// - `{"kind":"turn","state":"running"|"idle"}` (#129, `--session` only):
///   `running` when a turn starts, `idle` right after that turn's `done`. The
///   process stays alive between turns; `done.costUsd` is cumulative across
///   the session, `turns` per turn.
///
/// A `--session` run (#129) is driven by control lines on its stdin
/// (`TaskRun.userLine` / `interruptLine` / `closeLine` / `answerLine`):
/// `{"kind":"user","text","posture":"discuss"|"apply"|"action"}`,
/// `{"kind":"interrupt"}`, `{"kind":"answer","toolUseId","answers"}` and
/// `{"kind":"close"}` (EOF also closes). `close` is graceful (a running turn
/// finishes); `interrupt` then `close` stops fast. Only a cleanly finished
/// `action` turn makes the process exit on its own.
///
/// As long as this enum decodes those shapes, the UI never needs to know
/// the SDK changed — the NDJSON contract is the only coupling point.
///
/// This is a pure value enum (no stored identity — Swift enums can't carry
/// stored properties). The log list iterates `LoggedEvent` wrappers instead,
/// which attach a fresh `UUID` per decoded line for stable SwiftUI identity.
/// One option offered inside a guided-review `AskUserQuestion` (#083). Mirrors
/// the SDK's option shape as it arrives over the NDJSON wire: a `label` the user
/// picks, an optional human `description`, and an optional `preview` string the
/// skill may attach. Decodable/Equatable so a `.question` event round-trips and
/// so tests can assert exact payloads.
struct ReviewQuestionOption: Codable, Equatable {
    let label: String
    let description: String?
    let preview: String?

    init(label: String, description: String? = nil, preview: String? = nil) {
        self.label = label
        self.description = description
        self.preview = preview
    }
}

/// One question in a guided-review `AskUserQuestion` (#083). Mirrors the wire
/// `questions` array element: the `question` text, a short `header`, its
/// `options`, and whether multiple options may be selected. `multiSelect`
/// defaults to `false` when absent from the wire (the common single-select case).
struct ReviewQuestion: Codable, Equatable {
    let question: String
    let header: String
    let multiSelect: Bool
    let options: [ReviewQuestionOption]

    private enum CodingKeys: String, CodingKey {
        case question, header, multiSelect, options
    }

    init(question: String, header: String, multiSelect: Bool = false,
         options: [ReviewQuestionOption]) {
        self.question = question
        self.header = header
        self.multiSelect = multiSelect
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        question = try container.decode(String.self, forKey: .question)
        header = try container.decode(String.self, forKey: .header)
        // `multiSelect` is optional on the wire; default false when absent.
        multiSelect = try container.decodeIfPresent(Bool.self, forKey: .multiSelect) ?? false
        options = try container.decode([ReviewQuestionOption].self, forKey: .options)
    }
}

enum RunEvent: Codable, Equatable {
    /// A tool invocation surfaced for the live activity log.
    case activity(tool: String, detail: String?)
    /// Streamed assistant text (per-turn, not token-streamed).
    case text(chunk: String)
    /// Terminal success line carrying the run summary. In a `--session` run
    /// (#129) it ends one TURN, not the process: `costUsd` is cumulative across
    /// the session, `turns` is per turn, and `interrupted` is true only for a
    /// turn ended by an `interrupt` control line (the wire key is present only
    /// then).
    case done(costUsd: Double, turns: Int, stopReason: String?, interrupted: Bool = false)
    /// Terminal error line carrying a human-readable message.
    case error(message: String)
    /// A NON-terminal signal (task #092): the agent reached for a tool that was
    /// not on the allowlist and the SDK refused it. The run continues and still
    /// finishes — this is distinct from `error`, which is terminal.
    case denied(tool: String)
    /// The Agent SDK session id for this run, emitted once at start. A follow-up
    /// discussion turn passes it back via `--resume` to continue the session.
    case session(id: String)
    /// The agent's clean final answer, emitted on success just before `done`.
    /// Unlike the `text` chunks it excludes intermediate narration.
    case reply(text: String, sessionID: String)
    /// A NON-terminal signal (task #100): the launcher created (captured) a task
    /// and is reporting its authoritative real task id. Carried per-run so a live
    /// description-driven capture can re-key off its synthetic `capture:` key
    /// directly to this id — bypassing the ambiguous baseline-diff guard when two
    /// captures overlap. The run continues (and still finishes) after reporting.
    case captured(taskID: String)
    /// A guided-review question (#083): the `plan-review` skill reached for
    /// `AskUserQuestion` and the runner parked it, emitting this so the Swift app
    /// can render the choice panel. The app replies with an `answer` line on the
    /// run's stdin, keyed by the SAME `toolUseId`, which unblocks the agent.
    /// Emitted ONLY by a `.review` run; NON-terminal — the run keeps going once
    /// answered.
    case question(toolUseId: String, questions: [ReviewQuestion])
    /// A `--session` turn boundary (#129): `running` when a turn starts (the
    /// first one precedes `session`), `idle` immediately after that turn's
    /// `done`. NON-terminal — an idle session process stays alive awaiting
    /// stdin.
    case turn(state: TurnState)

    /// The two `turn` event states of the session protocol (#129).
    enum TurnState: String, Codable, Equatable {
        case running, idle
    }

    private enum CodingKeys: String, CodingKey {
        case kind, tool, detail, chunk, costUsd, turns, stopReason, message, sessionId, text, taskId, toolUseId, questions
        case interrupted, state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "activity":
            let tool = try container.decode(String.self, forKey: .tool)
            let detail = try container.decodeIfPresent(String.self, forKey: .detail)
            self = .activity(tool: tool, detail: detail)
        case "text":
            let chunk = try container.decode(String.self, forKey: .chunk)
            self = .text(chunk: chunk)
        case "done":
            let costUsd = try container.decode(Double.self, forKey: .costUsd)
            let turns = try container.decode(Int.self, forKey: .turns)
            let stopReason = try container.decodeIfPresent(String.self, forKey: .stopReason)
            let interrupted = try container.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
            self = .done(costUsd: costUsd, turns: turns, stopReason: stopReason,
                         interrupted: interrupted)
        case "error":
            let message = try container.decode(String.self, forKey: .message)
            self = .error(message: message)
        case "denied":
            // Reuses the existing `tool` key (task #092).
            let tool = try container.decode(String.self, forKey: .tool)
            self = .denied(tool: tool)
        case "session":
            let id = try container.decode(String.self, forKey: .sessionId)
            self = .session(id: id)
        case "reply":
            let text = try container.decode(String.self, forKey: .text)
            let sessionID = try container.decode(String.self, forKey: .sessionId)
            self = .reply(text: text, sessionID: sessionID)
        case "captured":
            // Task #100: the launcher's reported real task id.
            let taskID = try container.decode(String.self, forKey: .taskId)
            self = .captured(taskID: taskID)
        case "question":
            // Task #083: a parked guided-review question.
            let toolUseId = try container.decode(String.self, forKey: .toolUseId)
            let questions = try container.decode([ReviewQuestion].self, forKey: .questions)
            self = .question(toolUseId: toolUseId, questions: questions)
        case "turn":
            // #129: a session turn boundary. An unknown state throws, so the
            // line is skipped like an unknown kind.
            let state = try container.decode(TurnState.self, forKey: .state)
            self = .turn(state: state)
        default:
            // Unknown `kind`: throw a clear DecodingError. The caller
            // (`RunEvent.parseLines`) catches per-line decode failures and skips
            // the line, so a future contract addition degrades gracefully
            // rather than aborting the whole stream.
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown RunEvent kind: \(kind)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .activity(tool, detail):
            try container.encode("activity", forKey: .kind)
            try container.encode(tool, forKey: .tool)
            try container.encodeIfPresent(detail, forKey: .detail)
        case let .text(chunk):
            try container.encode("text", forKey: .kind)
            try container.encode(chunk, forKey: .chunk)
        case let .done(costUsd, turns, stopReason, interrupted):
            try container.encode("done", forKey: .kind)
            try container.encode(costUsd, forKey: .costUsd)
            try container.encode(turns, forKey: .turns)
            try container.encodeIfPresent(stopReason, forKey: .stopReason)
            if interrupted {
                try container.encode(true, forKey: .interrupted)
            }
        case let .error(message):
            try container.encode("error", forKey: .kind)
            try container.encode(message, forKey: .message)
        case let .denied(tool):
            try container.encode("denied", forKey: .kind)
            try container.encode(tool, forKey: .tool)
        case let .session(id):
            try container.encode("session", forKey: .kind)
            try container.encode(id, forKey: .sessionId)
        case let .reply(text, sessionID):
            try container.encode("reply", forKey: .kind)
            try container.encode(text, forKey: .text)
            try container.encode(sessionID, forKey: .sessionId)
        case let .captured(taskID):
            try container.encode("captured", forKey: .kind)
            try container.encode(taskID, forKey: .taskId)
        case let .question(toolUseId, questions):
            try container.encode("question", forKey: .kind)
            try container.encode(toolUseId, forKey: .toolUseId)
            try container.encode(questions, forKey: .questions)
        case let .turn(state):
            try container.encode("turn", forKey: .kind)
            try container.encode(state, forKey: .state)
        }
    }

    // MARK: - Newline splitting

    /// Splits a mutable byte buffer on `\n`, decoding each COMPLETE line into a
    /// `RunEvent` and retaining the trailing partial line in `buffer`. Blank
    /// lines and lines that fail to decode (e.g. an unknown `kind` or malformed
    /// JSON) are skipped. Factored out as a pure function so the newline /
    /// partial-line logic is unit-testable without spawning a `Process`.
    static func parseLines(from buffer: inout Data) -> [RunEvent] {
        let newline = UInt8(ascii: "\n")
        var events: [RunEvent] = []
        while let index = buffer.firstIndex(of: newline) {
            let lineData = buffer[buffer.startIndex..<index]
            // Drop the consumed line plus its newline.
            buffer.removeSubrange(buffer.startIndex...index)
            guard !lineData.isEmpty else { continue }
            if let event = try? JSONDecoder().decode(RunEvent.self, from: Data(lineData)) {
                events.append(event)
            }
        }
        return events
    }
}

/// Which skill the bundled Node runner should drive for a hand-off.
///
/// Mirrors the Node script's `--mode` flag (`run-task.ts`). `execute` runs
/// `plan-execute` in mandatory worktree isolation; `elaborate` runs
/// `plan-elaborate` autonomously to flesh out a pending task, OPTIONALLY folding
/// in a free-text `--description` as the user's guidance for the pass; `capture` runs
/// `plan-capture` autonomously to record a new task from a free-text
/// description (no existing task id); `captureElaborate` runs `plan-capture`
/// then chains into `plan-elaborate` autonomously to record AND flesh out a new
/// task from a free-text description (no existing task id), leaving it
/// `elaborated` (it does NOT execute); `executeYolo` runs
/// `plan-execute "<description>" yolo` to auto-capture, auto-elaborate, and
/// autonomously execute a new task from a free-text description (no existing
/// task id), leaving it in `review`; `reElaborate` runs `plan-elaborate` in
/// Path-C further-elaboration mode on an EXISTING already-elaborated task,
/// folding a free-text `--description` in as the user's refinement guidance —
/// the mode that REQUIRES both an existing task id and a description;
/// `delete` runs `plan-delete` autonomously to permanently remove an EXISTING
/// task's plan file (the in-app confirm having already stood in for the skill's
/// interactive gate), deliberately KEEPING the task's git branch so a single
/// click can never destroy commits.
/// Where a `.review` run should inspect the work (#083). Carried on a review
/// `TaskRun` and threaded to the Node runner's `--review-location <raw>` flag.
/// `kept` reviews the task's kept execution worktree; `worktree` spins up a
/// throwaway worktree off the branch; `main` reviews the main checkout. Lives
/// here (not its own file) because it is meaningful ONLY alongside `RunMode` and
/// the review argument builder it feeds.
enum ReviewLocation: String {
    case kept
    case worktree
    case main
}

enum RunMode: String {
    case execute
    case elaborate
    case capture
    case captureElaborate
    case executeYolo
    case reElaborate
    /// Resets a plan sitting in `review` / `in-review` back to `pending` and
    /// re-elaborates it from scratch (#091), OPTIONALLY folding in a free-text
    /// `--description` as the user's guidance and honouring the stored `deep`
    /// flag. Like `.reElaborate` it names an EXISTING task and may carry a
    /// description, but it applies to a reviewed (not yet-elaborated) plan — the
    /// companion to the review-state "execute more" action.
    case reElaborateReview
    /// Drives a GUIDED, INTERACTIVE `plan-review` of a `review`/`in-review` plan
    /// (#083). Names an EXISTING task (so `spawn` passes `--task-id`) and carries
    /// a `ReviewLocation` (threaded as `--review-location`), but NO description —
    /// the question/answer exchange flows over the run's stdin pipe, not through
    /// the prompt. The only mode whose runner parks on `AskUserQuestion` and is
    /// unblocked by a user answer; every other mode runs fully autonomously.
    case review
    /// Drives an INTERACTIVE `plan-complete` of an `in-review` plan: merges its
    /// branch into the target branch and archives the task. Names an EXISTING
    /// task but carries NO description — the prompt must be a bare
    /// `/plan-complete NNN` because any trailing text would be read as skill
    /// arguments (several of which are auto-accept keywords). Like `.review` it
    /// parks on `AskUserQuestion` (merge choice, confirmations) and is answered
    /// over the run's stdin. Always runs from the project root.
    case complete
    case delete
    /// Defers a pending/elaborated task by driving `plan-backlog` to move its
    /// file from `.plans/pending/` into `.plans/backlog/` (#077 follow-up).
    case backlog
    /// Brings a deferred task back by driving `plan-restore` to move its file
    /// from `.plans/backlog/` into `.plans/pending/`, PRESERVING its status.
    case restore
    /// Asks a one-shot question ABOUT an existing task by driving `plan-discuss`
    /// (#099): it names an EXISTING task (so `spawn` emits `--task-id`) AND
    /// carries the user's free-text question (so `spawn` also emits
    /// `--description`), mirroring `.reElaborate`'s both-flags-true shape. Unlike
    /// the elaborate/execute modes it changes nothing on disk — it reads the plan
    /// and replies — so there is no deep/keep companion and no reconciliation.
    case discuss

    /// Whether this mode operates on an EXISTING task, so `TaskRun.spawn` passes
    /// `--task-id <id>`. True for the existing-task modes `.execute` /
    /// `.elaborate` / `.reElaborate` / `.reElaborateReview` / `.delete` /
    /// `.backlog` / `.restore`; false for the description-driven modes
    /// (`.capture` / `.captureElaborate` / `.executeYolo`), whose task does not
    /// exist yet. Pure flag (no I/O) so the arg-shape contract is unit-testable
    /// without spawning a `node` process.
    ///
    /// This is INDEPENDENT of `usesDescription`: `.reElaborate`,
    /// `.reElaborateReview` and `.elaborate` are the modes where both are true
    /// (they work an existing task and may carry free-text guidance), so `spawn`
    /// can emit `--task-id` AND `--description` for them.
    var usesTaskID: Bool {
        switch self {
        case .execute, .elaborate, .reElaborate, .reElaborateReview, .review, .complete, .delete, .backlog, .restore, .discuss:
            return true
        case .capture, .captureElaborate, .executeYolo:
            return false
        }
    }

    /// Whether this mode carries a free-text `--description`, so `TaskRun.spawn`
    /// passes `--description <text>`. True for the description-driven modes
    /// (`.capture` / `.captureElaborate` / `.executeYolo`), for `.reElaborate`
    /// and `.reElaborateReview` (which fold the user's refinement guidance in
    /// alongside their `--task-id`), for `.elaborate`, and for `.execute` (which
    /// carries the direct-execute
    /// dialog's additional-prompting guidance, folded into the inline elaboration
    /// pass that `plan-execute` runs on a pending plan before implementing it).
    /// False for the plain existing-task modes `.delete` / `.backlog` /
    /// `.restore`, which are fully identified by their task id alone. Pure flag
    /// (no I/O) so the arg-shape contract is unit-testable without spawning a
    /// `node` process.
    ///
    /// This flag says the description CHANNEL is open, not that a description is
    /// mandatory: `spawn` emits `--description` only when a non-empty one is
    /// actually present. For the capture modes and `.reElaborate` the caller
    /// always supplies one (they are meaningless without it), but `.elaborate`'s
    /// and `.execute`'s descriptions are OPTIONAL — a bare `/plan-elaborate <id>`
    /// or `/plan-execute <id>` run passes `nil` and simply omits the flag,
    /// exactly as before.
    ///
    /// This is INDEPENDENT of `usesTaskID`: a mode can need both (`.reElaborate`,
    /// `.elaborate`, `.execute`) or just one — they are not an either/or, so
    /// `spawn` consults each flag on its own.
    var usesDescription: Bool {
        switch self {
        case .capture, .captureElaborate, .executeYolo, .reElaborate, .reElaborateReview, .elaborate, .execute, .discuss:
            return true
        case .delete, .backlog, .restore, .review, .complete:
            return false
        }
    }

    /// Whether this mode's runner may park on `AskUserQuestion` and wait for the
    /// user's answer over stdin. Only the guided `.review` and `.complete` runs
    /// do; every other mode runs fully autonomously and never gets a stdin pipe.
    var isInteractive: Bool {
        switch self {
        case .review, .complete:
            return true
        case .execute, .elaborate, .capture, .captureElaborate, .executeYolo,
             .reElaborate, .reElaborateReview, .delete, .backlog, .restore, .discuss:
            return false
        }
    }
}

extension RunMode {
    /// The present-participle verb for a run of this mode ("Executing",
    /// "Capturing & elaborating", …) — the shared label used by the run-progress
    /// dialog and the toolbar's live-runs indicator.
    var activityVerb: String {
        switch self {
        case .execute: return "Executing"
        case .elaborate: return "Elaborating"
        case .reElaborate, .reElaborateReview: return "Refining"
        case .review: return "Reviewing"
        case .complete: return "Completing"
        case .capture: return "Capturing"
        case .captureElaborate: return "Capturing & elaborating"
        case .executeYolo: return "Capturing & executing"
        case .delete: return "Deleting"
        case .backlog: return "Backlogging"
        case .restore: return "Restoring"
        case .discuss: return "Discussing"
        }
    }

    /// The lowercase action noun for a run of this mode ("execute", "refine",
    /// …), used where copy names the KIND of run rather than its activity — e.g.
    /// a held conversation's "the interrupted execute run" framing (#128).
    var actionName: String {
        switch self {
        case .execute: return "execute"
        case .elaborate: return "elaborate"
        case .reElaborate, .reElaborateReview: return "refine"
        case .review: return "review"
        case .complete: return "complete"
        case .capture: return "capture"
        case .captureElaborate: return "capture & elaborate"
        case .executeYolo: return "capture & execute"
        case .delete: return "delete"
        case .backlog: return "backlog"
        case .restore: return "restore"
        case .discuss: return "discuss"
        }
    }
}

/// A plain-value snapshot of one in-flight run — what the toolbar's live-runs
/// indicator needs, decoupled from the `Process`-owning `TaskRun` so the
/// mapping to display items is unit-testable without spawning `node`.
struct RunSnapshot: Equatable {
    let projectPath: String
    let taskID: String
    let mode: RunMode
    let description: String?
    /// True while an interactive run is parked on an `AskUserQuestion`.
    var needsInput: Bool = false
}

/// A `RunEvent` paired with a fresh `UUID` so the SwiftUI log list can iterate
/// `runner.lines` with stable identity (chosen over view-side `.enumerated()`
/// so appends don't re-key earlier rows). One is created per decoded line.
struct LoggedEvent: Identifiable, Equatable {
    let id = UUID()
    let event: RunEvent
}

/// Decides when a spawned run is complete: only once the process has exited
/// AND its stdout has reached EOF. The exit notification can arrive before the
/// final stdout bytes are read, so finishing on exit alone drops the tail of
/// the stream (typically the large `reply` and the `done` line).
///
/// Each signal returns the exit status exactly once — on whichever call
/// completes the pair — and `nil` otherwise. `gracePeriodElapsed()` completes
/// an exited run whose stdout never closed (a grandchild process can keep the
/// pipe open).
struct RunCompletionGate {
    private var streamDone = false
    private var exitStatus: Int32?
    private(set) var isComplete = false

    mutating func streamClosed() -> Int32? {
        streamDone = true
        return completeIfReady()
    }

    mutating func processExited(status: Int32) -> Int32? {
        exitStatus = status
        return completeIfReady()
    }

    mutating func gracePeriodElapsed() -> Int32? {
        guard !isComplete, let exitStatus else { return nil }
        isComplete = true
        return exitStatus
    }

    private mutating func completeIfReady() -> Int32? {
        guard !isComplete, streamDone, let exitStatus else { return nil }
        isComplete = true
        return exitStatus
    }
}

/// The per-turn posture of a `--session` run's `user` control line (#129),
/// mirroring `run-task.ts`: `discuss` is read-only (the runner wraps the text
/// in its read-only follow-up prompt), `apply` may edit this plan's file
/// (may-apply prompt), and `action` is sent verbatim (Continue nudges, slash
/// commands). A cleanly finished `action` turn ends the session process.
enum SessionPosture: String, Equatable {
    case discuss, apply, action
}

/// Spawns and supervises the bundled Node Agent-SDK process (`run-task.js`) for
/// a SINGLE task run, decoding its NDJSON progress stream into observable state
/// the detail-view sheet and card rows render.
///
/// One `TaskRun` exists per active task (created and tracked by `TaskRunner`),
/// so multiple tasks can run concurrently — each owns its own `Process`, its own
/// decoded `lines`, and its own `isRunning`/`phase`. The UI observes the run for
/// a specific task, so launching one task's run never disturbs another row.
///
/// Concurrency: the class is `@MainActor`, so all observable mutation is
/// main-actor isolated. The `Process` stdout `readabilityHandler` runs on a
/// background queue, so each decoded chunk hops back to the main actor before
/// touching state. Node resolution shells out on a detached task to avoid
/// blocking the UI, then hops back to spawn.
@MainActor
@Observable
final class TaskRun {
    /// The task id this run is working — also the run's identity. Mutable ONLY
    /// via `rekey(to:)` for the #053 hand-off (a still-running capture being
    /// re-keyed from its synthetic key to the real task id once plans-cc writes
    /// the plan); everything else treats it as fixed.
    private(set) var taskID: String

    /// The mode of this run (`.execute` / `.elaborate` / `.capture`), so the UI
    /// can label it ("Executing #019" vs "Elaborating #019").
    let mode: RunMode

    /// Free-text description for a `.capture` run, threaded to the Node runner's
    /// `--description` flag. Also carries `.reElaborate`'s required refinement
    /// guidance and `.elaborate`'s OPTIONAL guidance. `nil` for `.execute` runs
    /// and for a bare `.elaborate` (identified by their task id alone).
    let description: String?

    /// The project path this run operates in. Set for description-driven capture
    /// runs so `TaskRunner.reconcileFinishedCaptures(against:)` can locate the
    /// matching `ProjectTasks` and detect whether a brand-new task id appeared in
    /// that project since the run began. `nil` for existing-task runs (which are
    /// keyed by a real task id and need no reconciliation).
    let projectPath: String?

    /// The set of task ids that already existed in `projectPath` at the moment
    /// this capture run began. Reconciliation's matching anchor is "a NEW task id
    /// appeared in this project since the run began" — i.e. a task id present now
    /// but absent from this baseline — which is robust against back-to-back
    /// captures and plans-cc rewriting a title (it does NOT match on
    /// description/title strings). Empty for non-capture runs.
    let baselineTaskIDs: Set<String>

    /// Whether this run's elaborate pass should run in "deep" mode (#065). Maps
    /// directly to the valueless `--deep` process flag: when true, `spawn`
    /// appends `--deep` to the Node arguments and the launcher appends a trailing
    /// ` deep` token to its `/plan-elaborate <id>` line. This composes
    /// ORTHOGONALLY with `mode` — it is not a new `RunMode`; it rides alongside
    /// whichever elaborate-bearing mode is selected (captureElaborate,
    /// reElaborate, elaborate). Defaults false for non-deep runs.
    let deep: Bool

    /// Whether this run's execute pass should preserve its worktree (#078). Maps
    /// directly to the valueless `--keep` process flag: when true, `spawn` appends
    /// `--keep` to the Node arguments so plans-cc leaves the run's worktree in
    /// place after the execute run finishes (for parallel review) instead of
    /// tearing it down. This composes ORTHOGONALLY with `mode` — it is not a new
    /// `RunMode`; it rides alongside the selected mode. Defaults false for
    /// non-keep runs.
    let keep: Bool

    /// Whether this execute run should SKIP the inline elaboration pass (#133).
    /// Maps directly to the valueless `--no-elaborate` process flag and is
    /// meaningful ONLY with `mode == .execute`: when true, `arguments` appends
    /// `--no-elaborate` so the runner tells the agent to choose "Execute anyway"
    /// at plan-execute's not-elaborated gate and run the pending plan as-is,
    /// instead of #088's default inline auto-elaboration. Composes ORTHOGONALLY
    /// with `mode` — it is not a new `RunMode`; it rides alongside execute.
    /// Defaults false (= elaborate first), so every existing execute call site
    /// stays byte-for-byte as today (#088 preserved).
    let noElaborate: Bool

    /// Whether this per-plan discuss turn may APPLY the agreed change (#114).
    /// Maps directly to the valueless `--apply` process flag and is meaningful
    /// ONLY with `mode == .discuss`: when true, `arguments` appends `--apply` so
    /// the runner swaps its read-only discuss prompt + allowlist for a
    /// write-capable pair, letting the agent edit THIS plan's file via
    /// `plan-discuss` on request. Composes ORTHOGONALLY with `mode` — it is not a
    /// new `RunMode`; it rides alongside the discuss mode. Defaults false so every
    /// existing discuss call site stays byte-for-byte read-only.
    let apply: Bool

    /// The review target for a `.review` run (#083), threaded to the runner's
    /// `--review-location <raw>` flag. `nil` for every non-review mode (the
    /// argument builder emits the flag only when mode is `.review`).
    let reviewLocation: ReviewLocation?

    /// True for a persistent streaming-input run (#129): `arguments` appends
    /// `--session`, `spawn` always creates the stdin pipe, and the process
    /// survives turn ends (an interrupted or discuss/apply turn leaves it alive
    /// and idle). Turn boundaries drive `turnActive` / `onTurnEnd`; the process
    /// exiting still finishes the run through `finish`. Defaults false so every
    /// fire-and-forget launch is unchanged.
    let session: Bool

    /// The Agent SDK session id this run resumes, passed to the runner as
    /// `--resume <id>` so the agent keeps the earlier conversation's context.
    /// A discuss turn resumes its lineage; since #128 an action on a HELD plan
    /// resumes the held (interrupted) session. `nil` starts a fresh session.
    let resume: String?

    /// The authoritative real task id the launcher reported via a `captured`
    /// NDJSON event (task #100), or `nil` if none has arrived. For a live
    /// description-driven capture this is the id reconciliation prefers to re-key
    /// off its synthetic `capture:` key — bypassing the ambiguous baseline-diff
    /// guard when two captures overlap and both new ids are present at reconcile
    /// time (the bug: neither live run ever handed off). Internal bookkeeping, not
    /// part of the observable UI surface.
    var reportedTaskID: String?

    /// Bounded fallback counter for reconciliation. A finished capture that never
    /// observes a new task id (e.g. the underlying run failed, or plans-cc reused
    /// an id) must not stay pinned forever. Each reconcile pass that fails to find
    /// a match increments this; once it reaches `maxReconcileAttempts` the run is
    /// dismissed anyway so the spinner row can't get stuck. Internal mutable
    /// bookkeeping, not part of the observable UI surface.
    var reconcileAttempts = 0

    /// The bounded-fallback ceiling: after this many fruitless reconcile passes a
    /// finished capture is dismissed even without a confirmed new task id. Small
    /// by design — reconciliation runs once per run-finish (one extra pass per
    /// subsequent finish), so a handful of attempts is enough to cover a slow
    /// filesystem flush while still guaranteeing the row clears.
    static let maxReconcileAttempts = 3

    /// True from the moment the run is accepted until the process terminates (or
    /// `stop()` is called). Drives the progress sheet and per-row inline status.
    private(set) var isRunning = false

    /// Coarse lifecycle phase for immediate feedback. `.launching` the instant
    /// the run is accepted (before `node` resolves / the process spawns), so the
    /// UI shows a "Starting…" state with no dead air, then `.running` once the
    /// child process is live, then `nil` when finished.
    enum Phase { case launching, running }
    private(set) var phase: Phase?

    /// The decoded progress stream, in arrival order, for the scrolling log.
    /// Each entry wraps a `RunEvent` with a stable `UUID` for SwiftUI iteration.
    private(set) var lines: [LoggedEvent] = []

    /// Every denied tool call (task #092), in arrival order and WITH duplicates:
    /// if the agent retries a not-allowed tool three times this holds three
    /// entries, so both the raw count (`deniedTools.count`) and the distinct set
    /// (`deniedToolNames`) are derivable. A denial is NON-fatal — it never sets
    /// `error` or `summary`; it is surfaced to the UI / durable outcome only.
    private(set) var deniedTools: [String] = []

    /// The DISTINCT set of denied tool names, for a UI that wants to list which
    /// tools were refused without the per-retry duplication.
    var deniedToolNames: Set<String> { Set(deniedTools) }

    /// The Agent SDK session id reported by the runner (from `session`, then
    /// refreshed by `reply`). A discussion follow-up resumes this session.
    private(set) var sessionID: String?

    /// The agent's clean final answer from the `reply` event, or `nil` until one
    /// arrives (error results never carry one).
    private(set) var reply: String?

    /// Populated from the terminal `done` event: the run's cost and turn count.
    private(set) var summary: (costUsd: Double, turns: Int)?

    /// The raw `done` stop reason, retained for the durable `RunOutcome` record.
    /// Previously the stop reason was consumed by `handle(_:)` (mapped to a
    /// truncation error) and then dropped; keeping it lets the finish path log
    /// exactly WHY a run ended (e.g. `error_max_budget_usd`) — the field that
    /// answers "why did this task strand at in-progress?" after the sheet closes.
    private(set) var lastStopReason: String?

    /// Set in `handleTermination` when the process exited nonzero without any
    /// terminal `done`/`error` line — the "crashed" signal for the outcome log.
    private var exitedNonzeroWithoutTerminal = false

    /// The project path passed to `start(projectPath:)`, captured for the outcome
    /// record. The stored `projectPath` property is only set for description-
    /// driven capture runs (its reconciliation needs it); execute/elaborate runs
    /// leave it `nil` and carry the path through `start` instead, so we stash it
    /// here so the outcome log records the project for EVERY run kind.
    private var outcomeProjectPath: String?

    /// The project this run operates in, for every run kind: the capture-time
    /// `projectPath` when set, otherwise the path handed to
    /// `start(projectPath:)`. `nil` only for an existing-task run that has not
    /// been started. Stays readable after the run finishes.
    var runProjectPath: String? { projectPath ?? outcomeProjectPath }

    /// The durable run-outcome writer, invoked once from `finish(...)`. Injectable
    /// so tests can point it at a temp file (and so a test build with no writable
    /// home still works). Defaults to `~/.claude/plans-cc/run-outcomes.log`.
    private let outcomeLog: RunOutcomeLog

    /// Stamps the `RunOutcome.timestamp`. Injectable so tests get a deterministic
    /// value; defaults to the current time as an ISO-8601 string.
    private let now: () -> String

    /// A human-readable error: a missing-node / missing-script precondition, a
    /// `done`-less nonzero exit, or a streamed `error` event's message.
    private(set) var error: String?

    /// The guided-review question currently awaiting the user's answer (#083), or
    /// `nil` when none is pending. Set when a `.question` event arrives in
    /// `handle`, cleared when the user's answer is sent via `answer(...)` and on
    /// `finish`. Observable so the review panel can render/hide the choice UI.
    private(set) var pendingQuestion: PendingReviewQuestion?

    /// A guided-review question paired with the `toolUseId` its answer must echo.
    /// True when this run ended because the user stopped it (`stop()`), as
    /// opposed to a natural or errored finish (#128). `finish` records a stop
    /// exactly like a clean finish, so this is the only signal the plan's agent
    /// has that the run was INTERRUPTED and its session should be held.
    private(set) var wasStopped = false

    /// True when this run ended (any path) while parked on an `AskUserQuestion`
    /// (#128). `finish` clears `pendingQuestion`, so the parked state is
    /// snapshotted here first; an abandoned question also holds the session.
    private(set) var endedWhileParked = false

    struct PendingReviewQuestion: Equatable {
        let toolUseId: String
        let questions: [ReviewQuestion]
    }

    /// True while a `--session` turn is in flight (#129): set by `turn running`,
    /// cleared by `turn idle` and by `finish`. SEPARATE from `isRunning` (the
    /// process is alive): an idle held session is running but not turn-active.
    private(set) var turnActive = false

    /// Whether the most recent session turn ended interrupted (its `done`
    /// carried `interrupted: true`). Reset when the next turn starts.
    private(set) var lastTurnInterrupted = false

    /// The posture of the active (or, once idle, the last) session turn, or
    /// `nil` before the first turn starts. The first turn takes the launch
    /// posture (`initialPosture`), each later one the posture its `send` used.
    private(set) var turnPosture: SessionPosture?

    /// Postures of turns sent but not yet started, in order. Seeded with the
    /// launch posture; `send` appends, `turn running` pops the front.
    private var pendingTurnPostures: [SessionPosture] = []

    /// Fired on `turn idle` (#129) with whether that turn was interrupted. The
    /// process stays alive and `onFinish` is NOT called; a turn ended by the
    /// process exiting goes through `finish` instead and does not fire this.
    var onTurnEnd: ((_ interrupted: Bool) -> Void)?

    /// The write end of an interactive run's stdin pipe (#083), used by
    /// `answer(...)` to feed the agent the user's selection. Created ONLY for a
    /// `.review` / `.complete` run in `spawn` (`RunMode.isInteractive`); closed
    /// in `finish`. `nil` for every other mode.
    private var standardInput: Pipe?

    /// Serial queue guarding writes to the review stdin pipe (#083) so overlapping
    /// `answer(...)` calls can never interleave a half-written line.
    private let answerQueue = DispatchQueue(label: "com.plans.desktop.review-answer")

    /// The live child process, retained so `stop()` can terminate it.
    private var process: Process?

    /// Accumulates partial stdout bytes across readability chunks; split on
    /// `\n` so only complete NDJSON lines are decoded.
    private var buffer = Data()

    /// Tracks process exit + stdout EOF for the current spawn; the run finishes
    /// only when both have happened (or the grace period lapses after exit).
    private var completionGate = RunCompletionGate()

    /// Identifies the current spawn so callbacks from an earlier process (one
    /// that was stopped) can't complete a later run.
    private var spawnGeneration = 0

    /// How long to wait for stdout EOF after the process exits before finishing
    /// anyway.
    var streamCloseGracePeriod: Duration = .seconds(3)

    /// Called once when the run terminates (any path), so the coordinator can
    /// drop it from its active map and trigger a store reload.
    private var onFinish: (() -> Void)?

    /// Called with every decoded event after it is applied to this run's own
    /// state, so an observer (a discussion thread) can mirror the stream.
    var onEvent: ((RunEvent) -> Void)?

    /// Ignore SIGPIPE exactly once per process (#083): a `answer(...)` write that
    /// races the child's exit would otherwise deliver SIGPIPE and kill the whole
    /// app. Referenced from `init` so it runs before any review run can write.
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    init(taskID: String, mode: RunMode, description: String? = nil,
         projectPath: String? = nil, baselineTaskIDs: Set<String> = [],
         deep: Bool = false,
         keep: Bool = false,
         noElaborate: Bool = false,
         resume: String? = nil,
         apply: Bool = false,
         reviewLocation: ReviewLocation? = nil,
         session: Bool = false,
         outcomeLog: RunOutcomeLog = RunOutcomeLog(),
         now: @escaping () -> String = { ISO8601DateFormatter().string(from: Date()) }) {
        _ = TaskRun.ignoreSIGPIPE
        self.taskID = taskID
        self.mode = mode
        self.description = description
        self.projectPath = projectPath
        self.baselineTaskIDs = baselineTaskIDs
        self.deep = deep
        self.keep = keep
        self.noElaborate = noElaborate
        self.resume = resume
        self.apply = apply
        self.reviewLocation = reviewLocation
        self.session = session
        self.pendingTurnPostures = session ? [Self.initialPosture(mode: mode, apply: apply)] : []
        self.outcomeLog = outcomeLog
        self.now = now
    }

    // MARK: - Lifecycle

    /// Launches the bundled Node script for this run's task in `projectPath`.
    /// Resolves the bundled script + `node`, then spawns the process. On a
    /// missing precondition it sets `error` (and leaves `isRunning` false)
    /// instead of spawning. `onFinish` fires exactly once when the run ends.
    func start(projectPath: String, onFinish: @escaping () -> Void) {
        guard !isRunning else { return }
        self.onFinish = onFinish
        self.outcomeProjectPath = projectPath
        runnerLog.notice("start: task=\(self.taskID, privacy: .public) mode=\(self.mode.rawValue, privacy: .public) project=\(projectPath, privacy: .public)")

        lines = []
        summary = nil
        error = nil
        sessionID = nil
        reply = nil
        wasStopped = false
        endedWhileParked = false
        turnActive = false
        lastTurnInterrupted = false
        turnPosture = nil
        pendingTurnPostures = session ? [Self.initialPosture(mode: mode, apply: apply)] : []
        buffer = Data()
        completionGate = RunCompletionGate()
        spawnGeneration += 1
        phase = .launching
        isRunning = true

        // Resolve the bundled script first — a synchronous, non-blocking lookup.
        guard let scriptURL = Self.resolveScriptURL() else {
            runnerLog.error("start aborted: bundled run-task.js not found (bundlePath=\(Bundle.main.bundlePath, privacy: .public))")
            finish(error: "Bundled work-task script (run-task.js) not found.")
            return
        }
        runnerLog.notice("resolved script: \(scriptURL.path, privacy: .public)")

        // Resolve `node` off the main actor (it shells out via a login shell),
        // then continue on the main actor to spawn so observable mutation stays
        // main-actor bound. The detached resolution captures no `self`, so the
        // suspension point can't race against later main-actor state access.
        let taskID = self.taskID
        let mode = self.mode
        let description = self.description
        let deep = self.deep
        let keep = self.keep
        let noElaborate = self.noElaborate
        let resume = self.resume
        let apply = self.apply
        let reviewLocation = self.reviewLocation
        let session = self.session
        _Concurrency.Task { [weak self] in
            // One login-shell lookup yields both node and the login PATH; the
            // PATH becomes the child's so `npx`-launched MCP servers resolve.
            let loginEnv = await _Concurrency.Task.detached {
                TaskRun.resolveLoginEnvironment()
            }.value
            let nodePath = loginEnv?.nodePath
            let loginPath = loginEnv?.path
            guard let self else { return }
            guard self.isRunning else {
                runnerLog.notice("node resolved but run was already stopped; not spawning")
                return
            }
            guard let nodePath else {
                runnerLog.error("start aborted: could not locate node via login shell")
                self.finish(error: "Could not locate `node`. Install Node.js (e.g. via Homebrew or nvm) and try again.")
                return
            }
            runnerLog.notice("resolved node: \(nodePath, privacy: .public)")
            self.spawn(nodePath: nodePath, loginPath: loginPath, scriptURL: scriptURL,
                       projectPath: projectPath, taskID: taskID, mode: mode,
                       description: description, deep: deep, keep: keep,
                       noElaborate: noElaborate,
                       resume: resume, apply: apply, reviewLocation: reviewLocation,
                       session: session)
        }
    }

    /// Terminates the live process (if any) and finalizes the run. No-op when
    /// nothing is running.
    func stop() {
        guard isRunning else { return }
        wasStopped = true
        process?.terminate()
        process = nil
        finish(error: nil)
    }

    /// Re-keys this run's identity in place (the #053 hand-off mutator). When a
    /// still-running capture's project gains the real task id (plans-cc has
    /// written the plan while the long `.captureElaborate`/`.executeYolo` process
    /// keeps running), reconciliation moves the live run from its synthetic
    /// `capture:<path>:<UUID>` key to `newID`. This changes ONLY the identity —
    /// the live `Process`, decoded `lines`, `isRunning`/`phase`, `onFinish`
    /// callback, and reconciliation baseline all ride along unchanged — so the
    /// spinner hands off to the real plan row while the process is still tracked.
    func rekey(to newID: String) {
        taskID = newID
    }

    // MARK: - Spawning

    /// Assembles the Node runner's argv (script path first) for one run. Pure so
    /// the argument-shape contract is unit-testable without spawning a process.
    nonisolated static func arguments(scriptPath: String, projectPath: String,
                                      taskID: String, mode: RunMode,
                                      description: String?, deep: Bool, keep: Bool,
                                      resume: String?, apply: Bool = false,
                                      reviewLocation: ReviewLocation? = nil,
                                      session: Bool = false,
                                      noElaborate: Bool = false) -> [String] {
        var arguments = [
            scriptPath,
            "--project-root", projectPath,
        ]
        // The two arg flags are INDEPENDENT, not either/or. Existing-task modes
        // (execute / elaborate / reElaborate) pass `--task-id`; description-driven
        // modes (capture / captureElaborate / executeYolo) pass `--description`.
        // reElaborate and elaborate are the hybrids that can pass BOTH (they work
        // an existing task using free-text guidance) — reElaborate always carries
        // one, elaborate's is optional, and the `let description` binding below
        // omits the flag when none was supplied. The two flag sets are centralized
        // in `RunMode.usesTaskID` / `RunMode.usesDescription` so the arg-shape
        // contract is unit-testable without spawning a process.
        // The empty-id guard (#110): a whole-project discuss has no task, so it
        // passes an EMPTY `taskID` and must OMIT `--task-id` entirely. Every
        // existing call site threads a real, non-empty id, so this changes
        // nothing for them — only the project-discuss case is affected.
        if mode.usesTaskID, !taskID.isEmpty {
            arguments += ["--task-id", taskID]
        }
        if mode.usesDescription, let description, !description.isEmpty {
            arguments += ["--description", description]
        }
        arguments += ["--mode", mode.rawValue]
        // `--review-location` (#083) is a value flag emitted ONLY for `.review`,
        // selecting the checkout the guided review inspects (kept/worktree/main).
        // Appended immediately after `--mode` so the review argv shape is stable.
        if mode == .review, let reviewLocation {
            arguments += ["--review-location", reviewLocation.rawValue]
        }
        // `--deep` (#065) is a valueless flag, ORTHOGONAL to the
        // task-id/description split above: it can accompany ANY mode's elaborate
        // pass (captureElaborate / reElaborate / elaborate). Appended AFTER
        // `--mode` so the argument order stays stable/predictable.
        if deep {
            arguments += ["--deep"]
        }
        // `--keep` (#078) is a valueless flag, ORTHOGONAL to the
        // task-id/description split above: it preserves the run's worktree after
        // an execute run finishes. Appended AFTER `--mode` (alongside `--deep`) so
        // the argument order stays stable/predictable.
        if keep {
            arguments += ["--keep"]
        }
        // `--no-elaborate` (#133) is a valueless flag, ORTHOGONAL to the
        // task-id/description split above and meaningful ONLY with
        // `--mode execute`: it opts an execute run OUT of #088's default inline
        // auto-elaboration of a pending plan, so the agent chooses "Execute
        // anyway" at plan-execute's not-elaborated gate. The DEFAULT execute
        // path (noElaborate false) stays byte-for-byte as today — the flag is
        // emitted ONLY in the OFF case. Appended AFTER `--keep` (alongside
        // `--deep`/`--keep`) and BEFORE `--apply`/`--session`/`--resume` so the
        // argument order stays stable/predictable.
        if mode == .execute, noElaborate {
            arguments += ["--no-elaborate"]
        }
        // `--apply` (#114) is a valueless flag, ORTHOGONAL to the
        // task-id/description split above and meaningful ONLY with
        // `--mode discuss`: it opts a per-plan discuss turn OUT of its default
        // read-only posture, permitting the agent to apply the agreed change to
        // this plan's file via `plan-discuss`. The DEFAULT discuss path (apply
        // false) stays byte-for-byte read-only. Appended AFTER `--mode`
        // (alongside `--deep`/`--keep`) and BEFORE `--resume` so the argument
        // order stays stable/predictable.
        if mode == .discuss, apply {
            arguments += ["--apply"]
        }
        // `--session` (#129) is a valueless flag selecting the persistent
        // streaming-input runner (stdin control lines, per-turn events).
        // Appended BEFORE `--resume` so `--resume` stays last.
        if session {
            arguments += ["--session"]
        }
        // `--resume` continues a prior Agent SDK session. Since #128 it is
        // emitted for ANY mode when given (a held, interrupted session can be
        // continued by any action), always LAST. Callers pass nil when nothing
        // is held, so fire-and-forget argv is unchanged.
        if let resume, !resume.isEmpty {
            arguments += ["--resume", resume]
        }
        return arguments
    }

    private func spawn(nodePath: String, loginPath: String?, scriptURL: URL,
                       projectPath: String, taskID: String, mode: RunMode,
                       description: String?, deep: Bool, keep: Bool,
                       noElaborate: Bool, resume: String?,
                       apply: Bool, reviewLocation: ReviewLocation?, session: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodePath)
        // Give the child the login-shell PATH instead of the bare launchd one a
        // Dock-launched app inherits; the Agent SDK copies `process.env` into
        // the Claude CLI, so this is what stdio MCP servers and hooks see.
        let environment = TaskRun.buildChildEnvironment(
            base: ProcessInfo.processInfo.environment,
            loginPath: loginPath,
            nodePath: nodePath
        )
        proc.environment = environment
        runnerLog.notice("child PATH (\(loginPath == nil ? "fallback" : "login shell", privacy: .public)): \(environment["PATH"] ?? "", privacy: .public)")
        proc.arguments = Self.arguments(
            scriptPath: scriptURL.path, projectPath: projectPath, taskID: taskID,
            mode: mode, description: description, deep: deep, keep: keep,
            resume: resume, apply: apply, reviewLocation: reviewLocation,
            session: session, noElaborate: noElaborate
        )

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        // #083: a guided review (and an interactive complete) answers
        // `AskUserQuestion` over stdin. Only those modes get a stdin pipe; every
        // other mode leaves `standardInput` nil (and the child inherits/ignores
        // stdin as before). A `--session` run (#129) is driven entirely over
        // stdin, so it always gets one.
        if mode.isInteractive || session {
            let stdinPipe = Pipe()
            proc.standardInput = stdinPipe
            standardInput = stdinPipe
        }

        let generation = spawnGeneration

        // Background-queue handler: hop each chunk to the main queue for
        // decoding, and signal EOF the same way. `DispatchQueue.main.async` is
        // FIFO, so the EOF signal is processed only after every chunk read
        // before it has been ingested. Termination can fire before the last
        // stdout bytes are read, which is why the run waits for EOF (see
        // `RunCompletionGate`) and why the handler is cleared here, not in
        // `terminationHandler`. Clearing at EOF also stops the handler firing
        // repeatedly with empty data once the pipe closes.
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.streamClosed(generation: generation)
                    }
                }
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.receive(data, generation: generation)
                }
            }
        }

        // Drain stderr so the child can't block once the pipe buffer (~64 KB)
        // fills, and log it so spawn failures (missing node, bad PATH, runner
        // crashes) show up in the unified log. Nothing else reads stderr.
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil  // EOF: stop the drain.
                return
            }
            for line in TaskRun.stderrLogLines(from: data) {
                runnerLog.notice("runner stderr: \(line, privacy: .public)")
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            let status = terminated.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.processExited(status: status, generation: generation)
                }
            }
        }

        runnerLog.notice("spawning: \(nodePath, privacy: .public) \(proc.arguments?.joined(separator: " ") ?? "", privacy: .public)")
        do {
            try proc.run()
            process = proc
            phase = .running
            runnerLog.notice("process launched (pid=\(proc.processIdentifier))")
        } catch {
            runnerLog.error("process launch failed: \(error.localizedDescription, privacy: .public)")
            finish(error: "Failed to launch work-task process: \(error.localizedDescription)")
        }
    }

    // MARK: - Stream handling (main actor)

    /// Ingests a stdout chunk from the current spawn; chunks from an earlier
    /// (stopped) process are ignored.
    private func receive(_ data: Data, generation: Int) {
        guard generation == spawnGeneration else { return }
        ingest(data)
    }

    /// Stdout reached EOF: every byte has been ingested, so the run can finish
    /// as soon as the process has also exited.
    private func streamClosed(generation: Int) {
        guard generation == spawnGeneration, isRunning else { return }
        if let status = completionGate.streamClosed() {
            handleTermination(status: status)
        }
    }

    /// The process exited. Finishes immediately if stdout already closed;
    /// otherwise waits for EOF, falling back to finishing after
    /// `streamCloseGracePeriod` in case a grandchild holds the pipe open.
    private func processExited(status: Int32, generation: Int) {
        guard generation == spawnGeneration, isRunning else { return }
        if let status = completionGate.processExited(status: status) {
            handleTermination(status: status)
            return
        }
        let grace = streamCloseGracePeriod
        _Concurrency.Task { [weak self] in
            try? await _Concurrency.Task.sleep(for: grace)
            guard let self, generation == self.spawnGeneration, self.isRunning,
                  let status = self.completionGate.gracePeriodElapsed() else { return }
            runnerLog.notice("stdout EOF not seen \(grace, privacy: .public) after exit; finishing anyway (task=\(self.taskID, privacy: .public))")
            self.handleTermination(status: status)
        }
    }

    /// Appends a stdout chunk and dispatches every complete decoded line.
    private func ingest(_ data: Data) {
        buffer.append(data)
        for event in RunEvent.parseLines(from: &buffer) {
            handle(event)
        }
    }

    /// The set of `done` stop reasons that mean the agent was cut short by a cap
    /// (budget or turn limit) rather than finishing the task. When the run stops
    /// for one of these, the work is incomplete and the task was left at
    /// in-progress (it never reached review), so the UI must surface an error.
    /// Centralized here as the single source of truth so it is unit-testable and
    /// reused by `handle(_:)` (mirrors the `static`-helper pattern used for
    /// `RunMode.usesDescription` / `TaskRunner.captureMode`).
    nonisolated static let truncatingStopReasons: Set<String> = [
        "error_max_budget_usd",
        "error_max_turns",
    ]

    /// The `done` stop reason the launcher emits when an `execute` run finished
    /// cleanly (SDK `result` arrived, no cap) BUT the task never reached a
    /// terminal `review` state — it was left stranded at in-progress because
    /// `plan-execute` stopped one layer too early (task #058). This is distinct
    /// from the budget/turn-cap truncation reasons above: the run was not cut
    /// short, it simply handed off without finishing, so it needs its own
    /// user-facing message. Single source of truth for the string — reused by
    /// `RunOutcome.classify` so the literal lives in exactly one Swift file.
    nonisolated static let strandedStopReason = "stranded_at_in_progress"

    /// Maps a `done` event's `stopReason` to a human-readable error message when
    /// the run did not finish the task — either cut short by a budget/turn cap,
    /// or stranded at in-progress without reaching review — or `nil` for a clean
    /// finish (including a missing/normal reason). Pure so the mapping is
    /// unit-testable without spawning a process.
    nonisolated static func truncationError(for stopReason: String?) -> String? {
        truncationError(for: stopReason, mode: .execute)
    }

    /// Mode-aware variant of `truncationError(for:)`. A guided review or complete
    /// run that hits a cap gets copy naming its own skill to re-run, rather than
    /// the execute wording (which would wrongly point at `/plan-execute`). Every
    /// other mode keeps the execute copy unchanged.
    nonisolated static func truncationError(for stopReason: String?, mode: RunMode) -> String? {
        guard let stopReason else { return nil }
        switch mode {
        case .review:
            guard truncatingStopReasons.contains(stopReason) else { return nil }
            return "Review cut short — agent budget/turn cap hit before it finished. "
                + "Re-run the review (/plan-review) to pick up where it left off."
        case .complete:
            guard truncatingStopReasons.contains(stopReason) else { return nil }
            return "Completion cut short — agent budget/turn cap hit before it finished. "
                + "Check the task's status and branch, then re-run /plan-complete."
        default:
            break
        }
        if truncatingStopReasons.contains(stopReason) {
            return "Run cut short — agent budget/turn cap hit before completion. "
                + "The task was left at in-progress (it did not reach review). "
                + "Re-run /plan-execute to resume, or raise the budget."
        }
        if stopReason == strandedStopReason {
            return "Run ended but the task never reached review — it was left "
                + "stranded at in-progress. Re-run /plan-execute to finish it."
        }
        return nil
    }

    /// Applies one decoded event to observable state: append to the log, and
    /// fan terminal events out to the dedicated `summary` / `error` fields.
    ///
    /// #129: in a `--session` run, a discuss/apply-posture turn is rendered by
    /// the plan's discussion thread, so its events are NOT appended to `lines`
    /// (the run log stays the action turns' log). The posture is read AFTER the
    /// event is applied, so a turn's own `turn running` is classified by it.
    private func handle(_ event: RunEvent) {
        var endedTurn = false
        defer {
            if !(session && PlanAgent.isDiscussionTurn(self)) {
                lines.append(LoggedEvent(event: event))
            }
            onEvent?(event)
            if endedTurn {
                onTurnEnd?(lastTurnInterrupted)
            }
        }
        switch event {
        case let .done(costUsd, turns, stopReason, interrupted):
            // Always record the cost/turns summary. When the run did not finish
            // the task — cut short by a cap (budget/turns) OR stranded at
            // in-progress without reaching review (task #058) — ALSO set `error`
            // so the red banner fires above the summary and the user knows to
            // re-run to finish it.
            summary = (costUsd: costUsd, turns: turns)
            lastStopReason = stopReason
            lastTurnInterrupted = interrupted
            if let failureMessage = Self.truncationError(for: stopReason, mode: mode), error == nil {
                error = failureMessage
            }
        case let .error(message):
            error = message
        case let .denied(tool):
            // A denied tool call is NON-fatal (task #092): accumulate it for the
            // UI / durable outcome, but do NOT touch `error` or `summary` — the
            // run is still running/finishing normally.
            deniedTools.append(tool)
        case let .session(id):
            sessionID = id
        case let .reply(text, id):
            // Informational only: the reply never affects `error` / `summary`.
            reply = text
            sessionID = id
        case let .captured(taskID):
            // The launcher's authoritative real task id (task #100). NON-terminal
            // like `.denied`: record it for reconciliation's live-capture hand-off
            // but do NOT touch `error` or `summary` — the run keeps running.
            reportedTaskID = taskID
        case let .question(toolUseId, questions):
            // Task #083: the runner parked on a guided-review question. Surface it
            // as the pending question so the review panel can render the choices;
            // NON-terminal — the run resumes once `answer(...)` is sent.
            pendingQuestion = PendingReviewQuestion(toolUseId: toolUseId, questions: questions)
        case .turn(.running):
            // #129: a session turn started. Per-turn state resets (reply, the
            // interrupted flag, and the error/summary/stop reason, so a turn's
            // failure never leaks into the next); the turn takes the posture of
            // the message that started it.
            turnActive = true
            lastTurnInterrupted = false
            reply = nil
            error = nil
            summary = nil
            lastStopReason = nil
            if !pendingTurnPostures.isEmpty {
                turnPosture = pendingTurnPostures.removeFirst()
            }
        case .turn(.idle):
            // #129: the turn ended with the process alive. A parked question
            // can't outlive its turn (the runner denied it).
            pendingQuestion = nil
            endedTurn = turnActive
            turnActive = false
        case .activity, .text:
            break
        }
    }

    /// Serializes one `answer` NDJSON line for the review stdin contract (#083).
    /// The wire field is `toolUseId` (lowercase d), matching what the runner
    /// reads, even though the SDK's own option is `toolUseID`. Newline-terminated
    /// so the runner's line splitter consumes it. Pure so the shape is testable
    /// without a pipe. Keys sorted for deterministic output.
    nonisolated static func answerLine(toolUseId: String,
                                       answers: [String: String]) -> String {
        let obj: [String: Any] = [
            "kind": "answer",
            "toolUseId": toolUseId,
            "answers": answers,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return json + "\n"
    }

    /// Sends the user's answer to a parked guided-review question (#083): writes
    /// one `answer` NDJSON line to the review stdin pipe on a private serial queue
    /// (so overlapping sends never interleave) and clears `pendingQuestion`. A
    /// no-op when there is no stdin pipe (non-review run or not yet spawned).
    func answer(toolUseId: String, answers: [String: String]) {
        pendingQuestion = nil
        guard let handle = standardInput?.fileHandleForWriting else { return }
        let line = Self.answerLine(toolUseId: toolUseId, answers: answers)
        answerQueue.async {
            // SIGPIPE is ignored process-wide (see `ignoreSIGPIPE`), so a write
            // racing the child's exit throws rather than killing the app; swallow.
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    // MARK: - Session control lines (#129)

    /// The first turn's posture for a session launched in `mode` (mirrors
    /// `run-task.ts`): discuss is `discuss`, discuss `--apply` is `apply`, and
    /// every other mode is `action`.
    nonisolated static func initialPosture(mode: RunMode, apply: Bool) -> SessionPosture {
        guard mode == .discuss else { return .action }
        return apply ? .apply : .discuss
    }

    /// Serializes one `user` control line: a follow-up message for a session
    /// run with its per-turn posture. Sorted keys, newline-terminated.
    nonisolated static func userLine(text: String, posture: SessionPosture) -> String {
        controlLine(["kind": "user", "text": text, "posture": posture.rawValue])
    }

    /// Serializes the `interrupt` control line (stop the current turn; the
    /// session process stays alive and idle).
    nonisolated static func interruptLine() -> String {
        controlLine(["kind": "interrupt"])
    }

    /// Serializes the `close` control line (graceful: denies a parked question
    /// and ends input; a running turn still finishes).
    nonisolated static func closeLine() -> String {
        controlLine(["kind": "close"])
    }

    /// One sorted-keys JSON object plus a newline, the stdin wire shape.
    private nonisolated static func controlLine(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return json + "\n"
    }

    /// Sends a follow-up message into the live session (#129). Blank text is
    /// ignored (the runner would drop it, desyncing `pendingTurnPostures`). A
    /// no-op without a stdin pipe.
    func send(text: String, posture: SessionPosture) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, standardInput != nil else { return }
        pendingTurnPostures.append(posture)
        writeControlLine(Self.userLine(text: trimmed, posture: posture))
    }

    /// Interrupts the session's current turn (#129); the runner ignores it when
    /// idle. The process stays alive — this is NOT `stop()`.
    func interrupt() {
        writeControlLine(Self.interruptLine())
    }

    /// Asks the session to close gracefully (#129). The pipe is left open;
    /// `finish` closes it when the process exits. For a fast stop, `interrupt()`
    /// first; `stop()` (SIGTERM) remains the hard stop.
    func close() {
        writeControlLine(Self.closeLine())
    }

    /// Writes one control line on `answerQueue` (shared with `answer`, so lines
    /// never interleave), swallowing a broken-pipe error like `answer` does.
    private func writeControlLine(_ line: String) {
        guard let handle = standardInput?.fileHandleForWriting else { return }
        answerQueue.async {
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    #if DEBUG
    /// Test seam: waits for every queued stdin write to land. DEBUG-only.
    func flushStandardInputForTesting() {
        answerQueue.sync {}
    }

    /// Test seam: exposes the review-only stdin pipe so tests can assert it is
    /// created for `.review` and nil otherwise, without spawning a process.
    var standardInputForTesting: Pipe? { standardInput }

    /// Test seam: runs the review-only stdin-pipe creation path (`spawn`'s
    /// `mode == .review` branch) WITHOUT spawning a process. DEBUG-only.
    func makeStandardInputForTesting() {
        if mode.isInteractive || session {
            standardInput = Pipe()
        }
    }
    #endif

    #if DEBUG
    /// Test seam: feeds raw NDJSON bytes through the exact private ingest path
    /// (`ingest` → `parseLines` → `handle`) so unit tests can exercise terminal
    /// event handling without spawning a `Process`. DEBUG-only; not part of the
    /// shipping API.
    func ingestForTesting(_ ndjson: String) {
        ingest(Data(ndjson.utf8))
    }

    /// Test seam: drives the single termination point (`finish`) directly so the
    /// durable `RunOutcome` write can be verified without spawning a `Process`.
    /// `nonzeroCrash` simulates the `handleTermination` nonzero-exit-without-
    /// terminal path (the "crashed" classification). DEBUG-only.
    func finishForTesting(projectPath: String? = nil, error: String? = nil, nonzeroCrash: Bool = false) {
        if let projectPath { outcomeProjectPath = projectPath }
        if nonzeroCrash { exitedNonzeroWithoutTerminal = true }
        finish(error: error)
    }

    /// Test seam: flips the run into the live `.running` state (`isRunning ==
    /// true`) WITHOUT spawning a `Process`, so the #053 re-key path — which only
    /// fires for a still-running capture — is unit-testable. DEBUG-only.
    func markRunningForTesting(projectPath: String? = nil, onFinish: (() -> Void)? = nil) {
        if let projectPath { outcomeProjectPath = projectPath }
        if let onFinish { self.onFinish = onFinish }
        isRunning = true
        phase = .running
    }
    /// Test seam: signals the process exit as the `terminationHandler` would.
    func processExitedForTesting(status: Int32) {
        processExited(status: status, generation: spawnGeneration)
    }

    /// Test seam: signals stdout EOF as the readability handler would.
    func streamClosedForTesting() {
        streamClosed(generation: spawnGeneration)
    }
    #endif

    /// Finalizes a run once the process has exited and stdout is drained.
    /// Surfaces a generic error only if the process exited nonzero without any
    /// `done`/`error` line being seen (an unexpected crash); a clean `stop()` or
    /// a contract-reported terminal event is left untouched. A no-op once the
    /// run has already finished (e.g. via `stop()`).
    private func handleTermination(status: Int32) {
        guard isRunning else { return }
        // Drain any trailing buffered line that lacked a final newline.
        buffer.append(UInt8(ascii: "\n"))
        for event in RunEvent.parseLines(from: &buffer) {
            handle(event)
        }

        runnerLog.notice("process terminated: task=\(self.taskID, privacy: .public) status=\(status) lines=\(self.lines.count) hasSummary=\(self.summary != nil) hasError=\(self.error != nil)")
        var generic: String?
        if status != 0 && summary == nil && error == nil {
            generic = "Work-task process exited unexpectedly (code \(status))."
            exitedNonzeroWithoutTerminal = true
        }
        process = nil
        finish(error: generic)
    }

    /// Single termination point: optionally records a final error, clears the
    /// running flags, and notifies the coordinator exactly once.
    private func finish(error: String?) {
        if let error, self.error == nil { self.error = error }
        phase = nil
        isRunning = false
        // #129: a turn can't outlive its process; no `onTurnEnd` here.
        turnActive = false
        // #083: a finishing review run abandons any still-parked question and
        // closes its stdin pipe's write end so the child (if still draining) sees
        // EOF. Best-effort — ignore a close error on an already-torn-down handle.
        // #128: snapshot whether the run was parked BEFORE clearing the question.
        endedWhileParked = pendingQuestion != nil
        pendingQuestion = nil
        if let standardInput {
            try? standardInput.fileHandleForWriting.close()
            self.standardInput = nil
        }
        // A discussion turn is read-only Q&A, not a lifecycle action: outcomes
        // are keyed by (project, task), so recording one would raise or mask the
        // task's failure badge.
        if mode != .discuss {
            writeOutcome()
        }
        let cb = onFinish
        onFinish = nil
        cb?()
    }

    /// Writes the durable `RunOutcome` for this run exactly once, from the single
    /// termination point. Captures the cost/turns summary, the raw stop reason,
    /// the final error, and the derived classification so a stranded task can be
    /// diagnosed long after the progress sheet has closed. Best-effort — the
    /// writer swallows IO errors so logging never disturbs the finish path.
    /// `projectPath` is `nil` for existing-task runs that never spawned (a
    /// missing-precondition error before `start`'s project was threaded through);
    /// in that case we record an empty string rather than skip the record.
    private func writeOutcome() {
        let classification = RunOutcome.classify(
            stopReason: lastStopReason,
            errorMessage: error,
            exitedNonzeroWithoutTerminal: exitedNonzeroWithoutTerminal
        )
        let outcome = RunOutcome(
            timestamp: now(),
            taskID: taskID,
            mode: mode.rawValue,
            projectPath: runProjectPath ?? "",
            costUsd: summary?.costUsd ?? 0,
            turns: summary?.turns ?? 0,
            stopReason: lastStopReason,
            errorMessage: error,
            classification: classification,
            // Task #092: carry the denial tally into the durable record. The
            // count preserves retries; the distinct names aid diagnosis.
            deniedToolCount: deniedTools.count,
            deniedTools: Array(deniedToolNames).sorted()
        )
        outcomeLog.append(outcome)
    }

    // MARK: - Resolution helpers

    /// Resolves the bundled `run-task.js`. Returns `nil` when absent (expected
    /// under `swift test` / dev runs where the bundle lacks the resource).
    private static func resolveScriptURL() -> URL? {
        Bundle.main.url(
            forResource: "run-task",
            withExtension: "js",
            subdirectory: "work-task"
        )
    }

    /// What one login-shell lookup yields: the `node` binary's path and the
    /// login shell's `PATH`. Either may be `nil` (node not installed, or the
    /// marked line missing from the shell's output).
    struct LoginShellEnvironment: Sendable, Equatable {
        var nodePath: String?
        var path: String?
    }

    /// A lock-guarded cache of the resolved login-shell environment (node path
    /// plus login PATH), so we only shell out once per app run even though
    /// `resolveLoginEnvironment()` is `nonisolated`.
    private final class LoginEnvironmentCache: @unchecked Sendable {
        private let lock = NSLock()
        private var value: LoginShellEnvironment?

        func get() -> LoginShellEnvironment? { lock.withLock { value } }
        func set(_ env: LoginShellEnvironment) { lock.withLock { value = env } }
    }

    private nonisolated static let loginEnvironmentCache = LoginEnvironmentCache()

    /// Markers the login-shell lookup prefixes onto its two meaningful lines,
    /// so noise printed by profile scripts can be told apart from the answer.
    private nonisolated static let nodeMarker = "__NODE__"
    private nonisolated static let pathMarker = "__PATH__"

    /// How long the login shell may take before it is terminated. A profile
    /// that prompts or hangs must not wedge a run's launch.
    private nonisolated static let loginShellTimeout: TimeInterval = 5

    /// Splits a raw stderr chunk from the child into trimmed, non-empty lines
    /// for logging. Decodes lossily so invalid or split UTF-8 still gets logged.
    nonisolated static func stderrLogLines(from data: Data) -> [String] {
        String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Parses the marked output of the login-shell lookup. Keeps the LAST
    /// `__NODE__` / `__PATH__` line of each kind (profile scripts run first, so
    /// the lookup's own lines come last) and ignores everything else. Empty
    /// values parse to `nil`.
    nonisolated static func parseLoginShellOutput(_ output: String) -> LoginShellEnvironment {
        var result = LoginShellEnvironment()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix(nodeMarker) {
                result.nodePath = nonEmpty(String(line.dropFirst(nodeMarker.count)))
            } else if line.hasPrefix(pathMarker) {
                result.path = nonEmpty(String(line.dropFirst(pathMarker.count)))
            }
        }
        return result
    }

    private nonisolated static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Builds the spawned process's environment: `base` (the app's own
    /// environment) with `PATH` replaced. A Dock-launched app inherits
    /// launchd's bare `/usr/bin:/bin:/usr/sbin:/sbin`, so without this the
    /// runner — and the Claude CLI and stdio MCP servers (`npx …`) it starts —
    /// can't find `node`/`npx`.
    ///
    /// - With a login PATH: use it, prepending node's directory when it isn't
    ///   already present (so `#!/usr/bin/env node` shebangs find the same node).
    /// - Without one: node's directory, then `/opt/homebrew/bin`,
    ///   `/usr/local/bin`, then the base PATH entries.
    ///
    /// Duplicate and empty entries are dropped (first occurrence wins).
    nonisolated static func buildChildEnvironment(
        base: [String: String],
        loginPath: String?,
        nodePath: String?
    ) -> [String: String] {
        let nodeDir = nodePath
            .map { ($0 as NSString).deletingLastPathComponent }
            .flatMap(nonEmpty)
        func entries(_ path: String?) -> [String] {
            (path ?? "").split(separator: ":").map(String.init)
        }

        var candidates: [String]
        if let loginPath = loginPath.flatMap(nonEmpty) {
            let loginEntries = entries(loginPath)
            candidates = loginEntries
            if let nodeDir, !loginEntries.contains(nodeDir) {
                candidates.insert(nodeDir, at: 0)
            }
        } else {
            candidates = (nodeDir.map { [$0] } ?? [])
                + ["/opt/homebrew/bin", "/usr/local/bin"]
                + entries(base["PATH"])
        }

        var seen = Set<String>()
        let deduped = candidates.filter { !$0.isEmpty && seen.insert($0).inserted }

        var env = base
        env["PATH"] = deduped.joined(separator: ":")
        return env
    }

    /// Accumulates the login shell's stdout across threads (the reader runs on
    /// a background queue so the caller can enforce a timeout).
    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newData: Data) { lock.withLock { data = newData } }
        func get() -> Data { lock.withLock { data } }
    }

    /// Resolves `node` and the login PATH with ONE login-shell call, so
    /// Homebrew/nvm setups are honored. Caches the result once node is found.
    /// Returns `nil` when the shell fails, times out, or `node` is not found.
    /// Must be called OFF the main actor (it blocks).
    nonisolated static func resolveLoginEnvironment() -> LoginShellEnvironment? {
        if let cached = loginEnvironmentCache.get() { return cached }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = [
            "-lc",
            "command -v node | sed 's/^/\(nodeMarker)/'; printf '\(pathMarker)%s\\n' \"$PATH\"",
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            runnerLog.error("resolveNodePath: failed to run login shell: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        // Read on a background queue so a hung profile can't block us past the
        // timeout; the read finishes once the shell (and anything holding its
        // stdout) exits.
        let output = OutputBox()
        let done = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            output.set(reader.readDataToEndOfFile())
            done.signal()
        }
        if done.wait(timeout: .now() + loginShellTimeout) == .timedOut {
            proc.terminate()
            runnerLog.error("resolveNodePath: login shell timed out after \(loginShellTimeout)s; terminated")
            return nil
        }
        proc.waitUntilExit()

        let parsed = parseLoginShellOutput(String(decoding: output.get(), as: UTF8.self))
        guard parsed.nodePath != nil else {
            runnerLog.error("resolveNodePath: `command -v node` returned empty (shell exited \(proc.terminationStatus))")
            return nil
        }
        if parsed.path == nil {
            runnerLog.error("resolveNodePath: login shell printed no PATH; child will use fallback PATH")
        }
        loginEnvironmentCache.set(parsed)
        return parsed
    }

    /// Resolves the `node` binary via a login shell (see
    /// `resolveLoginEnvironment()`). Returns `nil` when `node` is not found or
    /// the shell call fails. Must be called OFF the main actor (it blocks).
    nonisolated static func resolveNodePath() -> String? {
        resolveLoginEnvironment()?.nodePath
    }

    /// The login-shell PATH cached by a previous successful resolution, or
    /// `nil` if none has completed yet (or the shell printed no PATH).
    nonisolated static func cachedLoginPath() -> String? {
        loginEnvironmentCache.get()?.path
    }
}

/// Coordinates concurrent task runs. One shared instance is created in
/// `AppDelegate` and injected via `.environment(...)`, so card rows and detail
/// windows resolve the `TaskRun` for a specific (project path, task id) pair.
/// Multiple tasks can run at once — each gets its own `TaskRun`.
@MainActor
@Observable
final class TaskRunner {
    /// The single per-plan agents, keyed by `runKey(projectPath:taskID:)` — the
    /// owning project path plus the FULL task id — so the same id in two
    /// projects, or `1000` vs `100` (#090), never share an entry. A capture's
    /// synthetic `capture:<path>:<UUID>` id is already project-scoped and unique,
    /// so it is its own key. ONE agent per plan (#117) owns the exclusive gate,
    /// the unified transcript, and the session lineage; every launch — execute,
    /// elaborate, review, complete, capture AND discuss — routes through it, so a
    /// plan has at most one thing working on it at a time. An agent stays in the
    /// map after finishing so the UI can still show its transcript/summary/error
    /// until the user dismisses it.
    private(set) var agents: [String: PlanAgent] = [:]

    /// Active and recently-finished NON-discuss runs, derived from `agents`'
    /// `currentRun`s and keyed by the same `runKey`. Preserves the historical
    /// `runner.runs[key]` / `.values` / `.isEmpty` surface callers rely on while
    /// `agents` is the real registry. A discuss turn's `TaskRun` is held on its
    /// agent's thread, never here, so it never reads as a task run (#117).
    var runs: [String: TaskRun] {
        var result: [String: TaskRun] = [:]
        for (key, agent) in agents {
            if let run = agent.currentRun { result[key] = run }
        }
        return result
    }

    /// A callback invoked whenever any run finishes, with the project path the
    /// run worked in, so the app can reload the store, surface the task's new
    /// status and sync that project's plans. Set by the app at injection.
    var onAnyRunFinished: ((_ projectPath: String) -> Void)?

    /// Capture hand-offs applied since launch (#117): maps a synthetic capture
    /// key (`capture:<path>:<uuid>`) to the real `TaskRow.ID` (`path + "/" + id`)
    /// its agent migrated to. The browser's capture-aware selection invariant
    /// consults this to REMAP a synthetic `capture:` detail selection to the real
    /// plan row once reconciliation migrates the agent — so the placeholder dock
    /// follows the plan instead of closing. Observable so the remap fires on the
    /// same reload that surfaces the new row.
    private(set) var captureMigrations: [String: String] = [:]

    /// The synthetic capture keys the runner currently HOLDS (an in-flight or
    /// finished-but-not-reconciled capture agent). The selection invariant keeps
    /// a synthetic `capture:` selection alive while its id is here, so the
    /// "Capturing…" placeholder dock stays open across reloads.
    var heldCaptureIDs: Set<String> {
        Set(agents.keys.filter(Self.isSyntheticCaptureID))
    }

    /// Per-plan discussion threads, derived from the owning agents and keyed by
    /// the same `runKey`. Preserves the historical `runner.discussions` surface;
    /// each thread is now OWNED by the plan's single agent (#117), so a discuss
    /// turn goes through the same gate as every run.
    var discussions: [String: DiscussionThread] {
        agents.mapValues(\.thread)
    }

    #if DEBUG
    /// Test seam: when set, `ask` hands the discuss run and its finish callback
    /// here instead of spawning a process. DEBUG-only.
    var discussLauncherForTesting: ((TaskRun, String, @escaping () -> Void) -> Void)?

    /// Test seam mirroring `discussLauncherForTesting` for NON-discuss runs
    /// (#117): when set, every `run`/`review`/`complete`/`capture` launch hands
    /// its `TaskRun`, project path and finish callback here instead of spawning a
    /// `node` process, so every mode is testable. DEBUG-only.
    var runLauncherForTesting: ((TaskRun, String, @escaping () -> Void) -> Void)?
    #endif

    init() {}

    /// The agent for `key`, created on first access. Stable across plan switches
    /// so an in-flight run/turn still lands when the user navigates away.
    private func agentOrCreate(key: String) -> PlanAgent {
        if let existing = agents[key] { return existing }
        let agent = PlanAgent()
        agents[key] = agent
        return agent
    }

    /// The agent for `taskID` in `projectPath`, or `nil` (never creates one).
    func agent(for taskID: String, in projectPath: String) -> PlanAgent? {
        agents[Self.runKey(projectPath: projectPath, taskID: taskID)]
    }

    /// Starts `run`'s process (or hands it to the test seam) and wires its finish
    /// callback so the agent returns to idle, lineage is recorded, the capture
    /// reconcile fires, and `onAnyRunFinished` reloads the store. Shared by every
    /// non-discuss launch so the gate/transcript bookkeeping lives in one place.
    private func launchRun(_ run: TaskRun, agent: PlanAgent, projectPath: String) {
        let onFinish: () -> Void = { [weak self, weak agent, weak run] in
            guard let agent, let run else { return }
            if run.session {
                self?.sessionProcessEnded(run, agent: agent, projectPath: projectPath)
                return
            }
            agent.completeRunSegment(run, projectRoot: projectPath)
            // #128 review: a composer message sent while this run was live
            // stopped it; launch that discuss turn now that the agent is idle and
            // `nextHold` has held the stopped run's session.
            self?.drainQueuedSend(agent)
            self?.onAnyRunFinished?(projectPath)
        }
        if run.session {
            wireSession(run, agent: agent, projectPath: projectPath)
        } else {
            run.onEvent = { [weak agent, weak run] _ in
                guard let agent, let run else { return }
                agent.syncStateFromRun(run)
            }
        }
        #if DEBUG
        if let launcher = runLauncherForTesting {
            launcher(run, projectPath, onFinish)
            return
        }
        #endif
        run.start(projectPath: projectPath, onFinish: onFinish)
    }

    // MARK: - Live sessions (#129)

    /// Wires a `--session` run into its plan's agent (#129). The process is the
    /// agent's `liveSession` from launch until it exits or is handed off. While
    /// a turn runs, the run sits in the slot matching the turn: `currentRun` for
    /// an action turn (its events drive the gate and its `.run` log segment) or
    /// `thread.activeRun` for a discuss/apply turn (its events fold into the
    /// thread's pending turn via `applyDiscussEvent`). Between turns it is in
    /// neither slot, so an idle held session never reads as a running task.
    /// Events and turn ends from a session the agent no longer tracks (closed,
    /// handed off) are ignored.
    private func wireSession(_ run: TaskRun, agent: PlanAgent, projectPath: String) {
        agent.adoptLiveSession(run)
        run.onEvent = { [weak agent, weak run] event in
            guard let agent, let run, agent.liveSession === run else { return }
            if agent.thread.activeRun === run {
                agent.applyDiscussEvent(event)
                agent.syncStateFromRun(run)
            } else if agent.currentRun === run {
                agent.syncStateFromRun(run)
            }
        }
        run.onTurnEnd = { [weak self, weak agent, weak run] interrupted in
            guard let self, let agent, let run else { return }
            self.sessionTurnEnded(run, agent: agent, projectPath: projectPath,
                                  interrupted: interrupted)
        }
    }

    /// A session turn ended with the process alive (#129).
    ///
    /// - An action turn reloads the store (the agent may have written plan
    ///   files). A finished one returns at once: the runner exits the process
    ///   (a finished action closes its session) and `sessionProcessEnded`
    ///   completes the run segment. An interrupted one is the held
    ///   conversation: `endSessionTurn` holds the session and idles the gate,
    ///   and the run is released from `currentRun` (its log stays).
    /// - A discuss/apply turn completes (or is marked cancelled) on the thread,
    ///   and a clean apply turn runs its `onApplied`.
    ///
    /// Either way a message queued behind the interrupt is then delivered into
    /// the same, now idle, session.
    private func sessionTurnEnded(_ run: TaskRun, agent: PlanAgent, projectPath: String,
                                  interrupted: Bool) {
        guard agent.liveSession === run else { return }
        if agent.currentRun === run {
            guard interrupted else { return }
            agent.endSessionTurn(run, projectRoot: projectPath)
            agent.releaseSessionTurn(run)
            onAnyRunFinished?(projectPath)
        } else if agent.thread.activeRun === run {
            let applied = sessionApplied.removeValue(forKey: ObjectIdentifier(run))
            agent.endSessionDiscussTurn(run, projectRoot: projectPath, interrupted: interrupted)
            if !interrupted, run.error == nil, agent.thread.turns.last?.error == nil {
                applied?()
            }
        } else {
            return
        }
        drainQueuedSend(agent)
    }

    /// A session process exited (#129): forget it as the live session, then
    /// finish whatever turn it was running — an action turn through the normal
    /// `completeRunSegment` path (which also reloads the store), a discuss turn
    /// through `completeDiscussTurn`. An idle or handed-off session's exit
    /// touches nothing else, so it can never idle a gate another run now holds.
    private func sessionProcessEnded(_ run: TaskRun, agent: PlanAgent, projectPath: String) {
        sessionApplied[ObjectIdentifier(run)] = nil
        if agent.liveSession === run {
            agent.dropLiveSession()
        }
        if agent.currentRun === run {
            agent.completeRunSegment(run, projectRoot: projectPath)
            drainQueuedSend(agent)
            onAnyRunFinished?(projectPath)
        } else if agent.thread.activeRun === run {
            agent.completeDiscussTurn(error: run.error, cwd: projectPath,
                                      resumedFrom: run.resume)
            agent.thread.activeRun = nil
            drainQueuedSend(agent)
        }
    }

    /// Launches (or, with a live idle session, delivers) the composer message
    /// queued behind an interrupt, once the agent is idle.
    private func drainQueuedSend(_ agent: PlanAgent) {
        guard let queued = agent.takeQueuedSend() else { return }
        launchDiscuss(agent: agent, projectPath: queued.projectPath,
                      taskID: queued.taskID, question: queued.question,
                      apply: queued.apply, onApplied: queued.onApplied)
    }

    /// The `onApplied` callbacks of apply-posture session turns in flight,
    /// keyed by the session run (one turn per session at a time).
    private var sessionApplied: [ObjectIdentifier: () -> Void] = [:]

    /// The agent's live session process when it can take a new message now:
    /// alive, between turns, with the agent idle.
    private func idleLiveSession(_ agent: PlanAgent) -> TaskRun? {
        guard agent.canStartNow, let live = agent.liveSession,
              live.session, live.isRunning, !live.turnActive else { return nil }
        return live
    }

    /// The live session when it is the thing the agent is busy with (or the
    /// agent is idle), so a send or Stop should act on it; `nil` when the agent
    /// is busy with a non-session run (e.g. a kept review).
    private func sessionInUse(_ agent: PlanAgent) -> TaskRun? {
        guard let live = agent.liveSession, live.isRunning else { return nil }
        if agent.canStartNow || agent.currentRun === live || agent.activeDiscussRun === live {
            return live
        }
        return nil
    }

    /// Interrupts a session's turn (#129). Before its first turn has started
    /// the runner would ignore an `interrupt`, so a still-launching session is
    /// stopped (SIGTERM) instead.
    private func interruptOrStop(_ run: TaskRun) {
        if run.turnPosture == nil && !run.turnActive {
            run.stop()
        } else {
            run.interrupt()
        }
    }

    /// Detaches and closes a session the agent no longer uses (hand-off, Close
    /// conversation, New conversation): its late events and turn ends are
    /// ignored; a running turn is interrupted first so `close` takes effect
    /// promptly.
    private func retireSession(_ run: TaskRun) {
        run.onEvent = nil
        run.onTurnEnd = nil
        sessionApplied[ObjectIdentifier(run)] = nil
        if run.turnActive { run.interrupt() }
        run.close()
    }

    /// Hands off the agent's live session before a fresh launch (#129): the
    /// session's cwd, system prompt and allowlist are fixed when its query
    /// starts, so an action chip closes it and launches a new process that
    /// resumes the held id instead of pushing the action into it.
    private func handOffLiveSession(_ agent: PlanAgent) {
        if let live = agent.dropLiveSession() {
            retireSession(live)
        }
    }

    /// The text Continue sends (posture `action`, verbatim) into the plan's
    /// live held session (#129). Pure so it is testable.
    nonisolated static func continueText(mode: RunMode) -> String {
        "Continue the interrupted \(mode.actionName) run from where you left off and see it through to the end."
    }

    /// Continue for a held conversation (#129): when the plan's live session is
    /// idle and was launched in the held mode, re-enter its run segment and send
    /// `continueText` as an `action` turn, so the agent carries on in the same
    /// process (a clean finish then exits it, clearing the hold). Returns false
    /// — the caller falls back to the action's modal, which launches with
    /// `--resume` — when nothing is held, there is no idle live session, or it
    /// was launched for another mode.
    @discardableResult
    func continueHeld(projectPath: String, taskID: String) -> Bool {
        guard let agent = agent(for: taskID, in: projectPath),
              let hold = agent.hold,
              let live = idleLiveSession(agent),
              live.mode == hold.mode, Self.resumesHeldSession(live.mode),
              agent.beginRunSegment(live) else { return false }
        live.send(text: Self.continueText(mode: hold.mode), posture: .action)
        return true
    }

    /// Answers `run`'s parked question and re-syncs its agent's gate at once
    /// (a discuss turn returns to `working(.discuss)`, an action to its mode),
    /// rather than waiting for the run's next event.
    func answer(_ run: TaskRun, toolUseId: String, answers: [String: String]) {
        run.answer(toolUseId: toolUseId, answers: answers)
        let key = Self.runKey(projectPath: run.runProjectPath ?? "", taskID: run.taskID)
        agents[key]?.syncStateFromRun(run)
    }

    /// The run whose parked question the agent at `key` is waiting on (the
    /// current run, the live session, or a discuss turn), else its current run.
    func questionRun(forKey key: String) -> TaskRun? {
        agents[key]?.pendingQuestionRun ?? runs[key]
    }

    /// The `runs` key for `taskID` in `projectPath`: the path and full id joined
    /// by a NUL (which can appear in neither), so distinct pairs never collide.
    /// A synthetic capture id (`captureKey(projectPath:) + ":" + UUID`) already
    /// embeds its project and is unique, so it is returned unchanged — letting
    /// capture rows use the same `(taskID, projectPath)` lookups as plan rows.
    nonisolated static func runKey(projectPath: String, taskID: String) -> String {
        if isSyntheticCaptureID(taskID) { return taskID }
        return projectPath + "\u{0}" + taskID
    }

    /// True for a description-driven run's synthetic `capture:<path>:<UUID>` id.
    /// A real task id never matches: it is a digit run or (for a stray filename)
    /// at most 3 characters (§5.2).
    nonisolated static func isSyntheticCaptureID(_ taskID: String) -> Bool {
        taskID.hasPrefix("capture:")
    }

    /// The run for `taskID` in `projectPath`, if one exists (active or
    /// finished-but-not-dismissed).
    func run(for taskID: String, in projectPath: String) -> TaskRun? {
        runs[Self.runKey(projectPath: projectPath, taskID: taskID)]
    }

    /// True when a run is currently in flight for `taskID` in `projectPath`.
    func isRunning(taskID: String, in projectPath: String) -> Bool {
        run(for: taskID, in: projectPath)?.isRunning ?? false
    }

    /// Every live `TaskRun` across all agents, of EVERY kind — the non-discuss
    /// `currentRun` AND the agent's live discuss turn (#117). This is the single
    /// basis for the running counts/snapshots/`hasRunningRun` so a discuss turn
    /// now counts as agent activity everywhere (quit guard, toolbar indicator,
    /// `isProjectBusy`). Only in-flight runs are returned.
    ///
    /// #129: a live `--session` process counts only while a turn is active (it
    /// then also sits in `currentRun` / `activeDiscussRun`), so an idle held
    /// session is never "running" for the quit guard, the toolbar or the sync
    /// pause.
    private var liveRuns: [TaskRun] {
        var result: [TaskRun] = []
        for agent in agents.values {
            if let run = agent.currentRun, run.isRunning { result.append(run) }
            if let discuss = agent.activeDiscussRun, discuss.isRunning,
               !result.contains(where: { $0 === discuss }) {
                result.append(discuss)
            }
            if let live = agent.liveSession, live.isRunning, live.turnActive,
               !result.contains(where: { $0 === live }) {
                result.append(live)
            }
        }
        return result
    }

    /// How many runs are currently in flight across all tasks. This is the single
    /// source of truth the quit-confirmation hook (`applicationShouldTerminate`)
    /// queries to decide whether to prompt before terminating — so the alert and
    /// the live spinner state never disagree. Finished-but-not-dismissed runs are
    /// not counted. Discuss turns DO count (#117).
    var runningRunCount: Int { liveRuns.count }

    /// Snapshots of every run currently in flight (finished runs excluded), for
    /// the browser toolbar's live-runs indicator. Discuss turns are included so
    /// the indicator reflects every busy agent (#117).
    var runningSnapshots: [RunSnapshot] {
        liveRuns.compactMap(Self.snapshot(of:))
    }

    /// The snapshot of one run, or `nil` when it is not running (or has no
    /// project yet). `needsInput` reflects a parked question.
    static func snapshot(of run: TaskRun) -> RunSnapshot? {
        guard run.isRunning, let path = run.runProjectPath else { return nil }
        // #129: a discuss turn inside an action-launched session reads as
        // discussing, not as the launch mode.
        let mode: RunMode = PlanAgent.isDiscussionTurn(run) ? .discuss : run.mode
        return RunSnapshot(projectPath: path, taskID: run.taskID,
                           mode: mode, description: run.description,
                           needsInput: run.pendingQuestion != nil)
    }

    /// Convenience over `runningRunCount` for the common "is anything running?"
    /// branch in the terminate hook.
    var hasRunningRuns: Bool { runningRunCount > 0 }

    /// True when any plan has a live `--session` process (#129), even an idle
    /// held one that doesn't count as running. Quitting still closes them.
    var hasLiveSessions: Bool {
        agents.values.contains { $0.liveSession?.isRunning ?? false }
    }

    /// True when any run of any mode is currently in flight in the project at
    /// `projectPath` — including a discuss turn (#117), so `isProjectBusy` pauses
    /// sync while an agent talks. Paths are compared after standardization, so a
    /// trailing slash or `.` component does not split one project in two.
    func hasRunningRun(inProject projectPath: String) -> Bool {
        let target = Self.standardizedPath(projectPath)
        return liveRuns.contains { run in
            guard let path = run.runProjectPath else { return false }
            return Self.standardizedPath(path) == target
        }
    }

    private nonisolated static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Launches a run for `taskID` in `projectPath` with `mode`. If a run for
    /// this task is already in flight, this is a no-op; otherwise it replaces any
    /// prior finished run for the task and starts a fresh one. `description` is
    /// the free-text guidance threaded to the runner's `--description` flag for a
    /// `.reElaborate` refinement of an existing task, or the OPTIONAL guidance an
    /// `.elaborate` run may carry; it defaults to `nil` so the plain
    /// existing-task modes (`.execute` / bare `.elaborate`) and all existing call
    /// sites compile unchanged.
    /// `deep` (#065) is orthogonal to mode selection: when true it rides through
    /// to the `TaskRun`'s `--deep` process flag so the run's elaborate pass goes
    /// deep. It has no effect on modes without an elaborate pass (`.execute` /
    /// `.delete`). Defaulted false to keep existing call sites compiling.
    /// `keep` (#078) is orthogonal to mode selection: when true it rides through
    /// to the `TaskRun`'s `--keep` process flag so an execute run's worktree is
    /// preserved for parallel review. Defaulted false to keep existing call sites
    /// compiling.
    /// `resume` (#128) is an explicit session to continue; when `nil` the run
    /// resumes the plan's HELD session (an interrupted run's, see
    /// `PlanAgent.hold`) when it lives in `projectPath` and `mode` is a skill
    /// action that can continue a conversation (`resumesHeldSession`). With
    /// nothing held, the argv is exactly today's.
    func run(projectPath: String, taskID: String, mode: RunMode = .execute,
             description: String? = nil, deep: Bool = false, keep: Bool = false,
             noElaborate: Bool = false, resume: String? = nil) {
        let key = Self.runKey(projectPath: projectPath, taskID: taskID)
        let agent = agentOrCreate(key: key)
        guard agent.canStartNow else {
            runnerLog.notice("run ignored: agent for task \(taskID, privacy: .public) is busy")
            return
        }
        // #129: a live held session hands off — closed, then this launch
        // resumes its id (`heldResume`) in a fresh session process.
        handOffLiveSession(agent)
        let effectiveResume = resume
            ?? (Self.resumesHeldSession(mode) ? agent.heldResume(forCwd: projectPath) : nil)
        let taskRun = TaskRun(taskID: taskID, mode: mode, description: description,
                              deep: deep, keep: keep, noElaborate: noElaborate,
                              resume: effectiveResume,
                              session: Self.launchesAsSession(mode))
        guard agent.beginRunSegment(taskRun) else { return }
        launchRun(taskRun, agent: agent, projectPath: projectPath)
    }

    /// Launches a GUIDED `.review` run for `taskID` in `projectPath` at
    /// `location` (#083). Keyed in `runs` exactly like `run(...)` — a no-op if a
    /// run for this task is already in flight — so the review surfaces as a normal
    /// tracked run (spinner, live log) while its question/answer exchange flows
    /// over the run's stdin pipe. Unlike `run(...)` it carries NO description and
    /// threads the `ReviewLocation` through to the `--review-location` flag.
    ///
    /// `resume` (#128): an explicit session to continue, else the plan's held
    /// session when it lives in `projectPath`. A `kept` review runs in the kept
    /// worktree, where the CLI can't find a project-root session, so it ALWAYS
    /// starts fresh (and, via `PlanAgent.nextHold`, leaves the hold intact).
    func review(projectPath: String, taskID: String, location: ReviewLocation,
                resume: String? = nil) {
        let key = Self.runKey(projectPath: projectPath, taskID: taskID)
        let agent = agentOrCreate(key: key)
        guard agent.canStartNow else {
            runnerLog.notice("review ignored: agent for task \(taskID, privacy: .public) is busy")
            return
        }
        handOffLiveSession(agent)
        let effectiveResume = location == .kept
            ? nil
            : (resume ?? agent.heldResume(forCwd: projectPath))
        // #129: a kept review stays a fire-and-forget process (its worktree
        // session can never be held); every other review is a session.
        let taskRun = TaskRun(taskID: taskID, mode: .review, resume: effectiveResume,
                              reviewLocation: location, session: location != .kept)
        guard agent.beginRunSegment(taskRun) else { return }
        launchRun(taskRun, agent: agent, projectPath: projectPath)
    }

    /// Launches an interactive `.complete` run for `taskID` in `projectPath`,
    /// driving `/plan-complete NNN` from the project root. The caller must have
    /// already obtained the user's explicit confirmation — completing merges the
    /// branch and archives the task. Keyed like any other run (a no-op while a
    /// run for this task is in flight); its questions arrive as `.question`
    /// events and are answered over stdin exactly like a guided review.
    /// `resume` (#128) behaves as in `run(...)`: explicit, else the held session.
    func complete(projectPath: String, taskID: String, resume: String? = nil) {
        run(projectPath: projectPath, taskID: taskID, mode: .complete, resume: resume)
    }

    /// Whether a `run(...)` launch of `mode` continues the plan's held session
    /// (#128): the skill actions a user may "carry on" with after an interrupt.
    /// Discuss resumes through `launchDiscuss`; capture modes never resume (a
    /// fresh synthetic agent holds nothing); delete / backlog / restore are
    /// housekeeping moves that start clean and leave the hold as it is.
    nonisolated static func resumesHeldSession(_ mode: RunMode) -> Bool {
        switch mode {
        case .execute, .elaborate, .reElaborate, .reElaborateReview, .review, .complete:
            return true
        case .capture, .captureElaborate, .executeYolo, .delete, .backlog, .restore, .discuss:
            return false
        }
    }

    /// Whether a `run(...)` launch of `mode` runs as a persistent `--session`
    /// process (#129): exactly the resumable skill actions, so Stop can
    /// interrupt them into a live held conversation. Capture modes, executeYolo
    /// and housekeeping stay single-turn fire-and-forget processes (a kept
    /// review is excluded in `review(...)`).
    nonisolated static func launchesAsSession(_ mode: RunMode) -> Bool {
        resumesHeldSession(mode)
    }

    /// The review session a discussion may resume, or `nil` when it can't be
    /// resumed from the project root (a `kept` review, whose session lives under
    /// the kept worktree's directory) or there is no session. Pure so the rule
    /// is testable.
    nonisolated static func resumableReviewSession(sessionID: String?,
                                                   location: ReviewLocation?) -> String? {
        guard let sessionID, !sessionID.isEmpty, location != .kept else { return nil }
        return sessionID
    }

    /// The synthetic run-identity PREFIX for description-driven runs (capture or
    /// executeYolo) in `projectPath`. There is no real task id at this point, so
    /// each run is keyed under this prefix plus a unique suffix (see
    /// `capture(...)`). The prefix is independent of mode so a project's progress
    /// rows and popovers track either run kind. `runningCaptures(projectPath:)`
    /// filters on `captureKey(projectPath:) + ":"` to gather a project's runs.
    nonisolated static func captureKey(projectPath: String) -> String { "capture:" + projectPath }

    /// The visible description-driven capture/executeYolo rows for `projectPath`,
    /// in a stable order. Matches the per-run keys built by `capture(...)` by
    /// filtering on the `captureKey(projectPath:) + ":"` prefix — the trailing `:`
    /// separator ensures a different project whose path is a string prefix of this
    /// one (e.g. `/a` vs `/ab`) is NOT matched. Sorted by `taskID` so the render
    /// order is stable across polls.
    ///
    /// Hand-off visibility (task #051): this returns EVERY capture run still
    /// present in `runs` for the project — both in-flight runs AND
    /// finished-but-not-yet-reconciled ones — NOT just `isRunning` runs. The
    /// spinner row must persist from process exit until reconciliation confirms
    /// the new plan row has appeared and removes the run from `runs` via
    /// `dismiss(taskID:in:)`. Because reconciliation (and the manual popover-dismiss
    /// path) is what removes the run from the map, "row visible" is exactly "run
    /// still in `runs`", so the spinner-out / plan-row-in transition is atomic.
    /// An errored capture stays visible INDEFINITELY: reconcile never
    /// auto-dismisses a run whose `error` is set (that silent clearing is how
    /// failed captures used to vanish unread), so only the manual
    /// popover-dismiss clears it. The `captureRow` UI renders a warning glyph
    /// for that state; the clean-run states keep the `ProgressView`, which
    /// reads as "still creating" for the brief hand-off window.
    func runningCaptures(projectPath: String) -> [TaskRun] {
        let prefix = Self.captureKey(projectPath: projectPath) + ":"
        return runs.values
            .filter { $0.taskID.hasPrefix(prefix) }
            .sorted { $0.taskID < $1.taskID }
    }

    /// Launches a description-driven run for `projectPath` from a brand-new
    /// task's `description`. The mode is selected from the flags: when `execute`
    /// is true it runs `plan-execute "<description>" yolo` (mode `.executeYolo`)
    /// to auto-capture, auto-elaborate, and execute it autonomously in a
    /// worktree, leaving it in `review`; otherwise when `elaborate` is true it
    /// runs `plan-capture` then chains into `plan-elaborate` (mode
    /// `.captureElaborate`) to capture AND flesh out the task, leaving it
    /// `elaborated` (it does NOT execute); otherwise (the default) it `capture`s
    /// the task and leaves it `pending`. `execute` takes precedence over
    /// `elaborate`. Because no task id exists yet, the run is tracked under a
    /// UNIQUE per-run identity key (`captureKey(projectPath:) + ":" + UUID()`),
    /// which also becomes the `TaskRun`'s `taskID`. Every submission therefore
    /// starts a fresh, independently-tracked run — captures are no longer guarded
    /// or serialized, so multiple can run back-to-back/concurrently for one
    /// project. Reuses the same start / finish reload path as `run(...)`, so each
    /// new task surfaces on the next store reload.
    /// `knownTaskIDs` is the set of task ids already present in `projectPath` at
    /// submission time, captured by the caller from the current `store.projects`.
    /// It becomes the run's reconciliation baseline so the hand-off can detect a
    /// genuinely NEW task id once plans-cc writes the captured plan. Defaulted to
    /// empty to keep existing call sites compiling; an empty baseline simply means
    /// "any task id present at reconcile time counts as new".
    /// `deep` (#065) is orthogonal to mode selection: when true it rides through
    /// to the `TaskRun`'s `--deep` process flag so the elaborate pass of a
    /// `.captureElaborate` run goes deep. It has no effect on a plain `.capture`
    /// (no elaborate pass) or an `.executeYolo` run (yolo takes no deep keyword),
    /// and does NOT influence `captureMode(...)`. Defaulted false to keep existing
    /// call sites compiling.
    /// `keep` (#078) is orthogonal to mode selection: when true it rides through
    /// to the `TaskRun`'s `--keep` process flag so an `.executeYolo` run's worktree
    /// is preserved for parallel review. It has no effect on a plain `.capture` or
    /// `.captureElaborate` run (no execute pass), and does NOT influence
    /// `captureMode(...)`. Defaulted false to keep existing call sites compiling.
    func capture(projectPath: String, description: String, execute: Bool = false, elaborate: Bool = false, deep: Bool = false, keep: Bool = false, knownTaskIDs: Set<String> = []) {
        let key = Self.captureKey(projectPath: projectPath) + ":" + UUID().uuidString
        let mode = Self.captureMode(execute: execute, elaborate: elaborate)
        let taskRun = TaskRun(taskID: key, mode: mode, description: description,
                              projectPath: projectPath, baselineTaskIDs: knownTaskIDs,
                              deep: deep, keep: keep)
        // A fresh synthetic key means a fresh agent, so the gate is always open.
        let agent = agentOrCreate(key: key)
        guard agent.beginRunSegment(taskRun) else { return }
        launchRun(taskRun, agent: agent, projectPath: projectPath)
    }

    /// The pure mode-selection behind `capture(...)`: Execute wins
    /// (`.executeYolo`), else Elaborate (`.captureElaborate`), else a plain
    /// `.capture`. Extracted as a `static func` so the precedence is unit-testable
    /// without starting a real run (which would spawn `node`). `capture(...)`
    /// calls this so the live behavior and the test share one source of truth.
    nonisolated static func captureMode(execute: Bool, elaborate: Bool) -> RunMode {
        execute ? .executeYolo : (elaborate ? .captureElaborate : .capture)
    }

    /// Stops the run for `taskID` in `projectPath`, if any (`stopAgent`).
    func stop(taskID: String, in projectPath: String) {
        stopAgent(projectPath: projectPath, taskID: taskID)
    }

    /// Stops whatever the plan's agent is doing (the dock's Stop, #129):
    /// - a turn of its live `--session` process is INTERRUPTED (no SIGTERM, no
    ///   finish): the turn ends interrupted, the process idles as the held
    ///   conversation;
    /// - a non-session run is terminated (SIGTERM), as before;
    /// - a non-session discuss turn is cancelled.
    func stopAgent(projectPath: String, taskID: String) {
        stopAgent(key: Self.runKey(projectPath: projectPath, taskID: taskID))
    }

    /// `stopAgent(projectPath:taskID:)` by run key (the active-runs sheet).
    func stopAgent(key: String) {
        guard let agent = agents[key] else { return }
        if let live = sessionInUse(agent), !agent.canStartNow {
            interruptOrStop(live)
            return
        }
        if let run = agent.currentRun, run.isRunning {
            run.stop()
            return
        }
        if let discuss = agent.activeDiscussRun {
            agent.cancelDiscussTurn()
            discuss.onEvent = nil
            discuss.stop()
        }
    }

    /// Stops every in-flight run (the quit-confirmation path), covering EVERY
    /// agent's live run of every kind — the non-discuss `currentRun` and the
    /// live discuss turn (#117). Finished runs are left alone (their `stop()` is
    /// a no-op anyway).
    ///
    /// #129: a live `--session` process (working or idle) is sent `interrupt`
    /// + `close` so it can wind down cleanly, and is terminated only if it is
    /// still alive after `gracePeriod`; `completion` then runs (at once when
    /// there was no session to wait for). Non-session runs are terminated now.
    func stopAllRunning(gracePeriod: Duration = .seconds(2),
                        completion: (() -> Void)? = nil) {
        var sessions: [TaskRun] = []
        for agent in agents.values {
            for run in [agent.liveSession, agent.currentRun, agent.activeDiscussRun] {
                guard let run, run.isRunning,
                      !sessions.contains(where: { $0 === run }) else { continue }
                if run.session {
                    run.interrupt()
                    run.close()
                    sessions.append(run)
                } else {
                    run.stop()
                }
            }
        }
        guard !sessions.isEmpty else {
            completion?()
            return
        }
        _Concurrency.Task { @MainActor in
            let step: Duration = .milliseconds(50)
            var waited: Duration = .zero
            while waited < gracePeriod, sessions.contains(where: \.isRunning) {
                try? await _Concurrency.Task.sleep(for: step)
                waited += step
            }
            for run in sessions where run.isRunning {
                run.stop()
            }
            completion?()
        }
    }

    // MARK: - Discussion

    /// The discussion thread for `taskID` in `projectPath`, created on first
    /// access. Owned by the plan's single agent (#117); stable across plan
    /// switches so an in-flight reply still lands.
    func thread(projectPath: String, taskID: String) -> DiscussionThread {
        agentOrCreate(key: Self.runKey(projectPath: projectPath, taskID: taskID)).thread
    }

    /// The existing discussion thread for `taskID` in `projectPath`, or `nil`.
    /// Never creates one (nor its agent), so views can read it during rendering
    /// without mutating observable state.
    func discussion(projectPath: String, taskID: String) -> DiscussionThread? {
        agent(for: taskID, in: projectPath)?.thread
    }

    /// The whole-project discussion thread for `projectPath`, or `nil` (#110).
    /// Keyed on an EMPTY task id, so it is distinct from every per-task thread
    /// for the same project. Read-only: never creates one, mirroring
    /// `discussion(projectPath:taskID:)`.
    func projectThread(projectPath: String) -> DiscussionThread? {
        discussion(projectPath: projectPath, taskID: "")
    }

    /// The whole-project discussion thread for `projectPath`, created on first
    /// access (#110). Keyed on an EMPTY task id, mirroring
    /// `thread(projectPath:taskID:)` — the project analogue it defers to.
    func projectThreadOrCreate(projectPath: String) -> DiscussionThread {
        thread(projectPath: projectPath, taskID: "")
    }

    /// Asks `question` about the plan: appends a pending turn and launches one
    /// `.discuss` run that resumes the thread's session. The run is held by the
    /// thread, never in `runs`.
    ///
    /// By default (`apply: false`) the turn is READ-ONLY: the agent is restricted
    /// to read tools, the plan file is never changed, and the turn's finish
    /// triggers NO store reload — `onApplied` is ignored. When `apply: true` (#114)
    /// the turn is write-capable (the `--apply` flag reaches the process) and, on a
    /// clean finish, `onApplied` is invoked so the caller can reload the store to
    /// pick up any edits the agent wrote. No-op for a blank question or a busy
    /// thread.
    func ask(projectPath: String, taskID: String, question: String,
             apply: Bool = false, onApplied: (() -> Void)? = nil) {
        let agent = agentOrCreate(key: Self.runKey(projectPath: projectPath, taskID: taskID))
        launchDiscuss(agent: agent, projectPath: projectPath, taskID: taskID,
                      question: question, apply: apply, onApplied: onApplied)
    }

    /// Sends a composer message for the plan (#128 review): the composer stays
    /// live while the agent works, and sending interrupts first.
    ///
    /// The pure `PlanAgent.sendDisposition` decides:
    /// - idle → the discuss turn launches now (exactly `ask`);
    /// - a live non-discuss run (working or parked on a question) → the message
    ///   is queued on the agent and the run is stopped; the run's finish path
    ///   launches it once `nextHold` has held the stopped session, so the turn
    ///   resumes it (no hold when the run never reported a session — the turn
    ///   then falls back to the ordinary `discussResume`);
    /// - a live discuss turn → it is cancelled and the new turn is sent in the
    ///   same thread;
    /// - otherwise (busy with nothing to interrupt, or already queued) → refused.
    ///
    /// `apply` stays per-turn. Returns whether the message was accepted, so the
    /// composer only clears its text when it was.
    ///
    /// #129: with a live `--session` process (the one the agent is working, or
    /// an idle held one), the message goes INTO it: delivered at once as a
    /// `user` line (posture `discuss`, or `apply`) when it idles, or — mid-turn
    /// — queued, the turn interrupted, and delivered from the interrupted
    /// turn's end. No new process is spawned.
    @discardableResult
    func send(projectPath: String, taskID: String, question: String,
              apply: Bool = false, onApplied: (() -> Void)? = nil) -> Bool {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let agent = agentOrCreate(key: Self.runKey(projectPath: projectPath, taskID: taskID))
        let live = sessionInUse(agent)
        let disposition = PlanAgent.sendDisposition(
            state: agent.state,
            hasLiveRun: agent.currentRun?.isRunning ?? false,
            hasLiveDiscussTurn: agent.activeDiscussRun != nil,
            hasQueuedSend: agent.queuedSend != nil,
            hasLiveSession: live != nil,
            sessionTurnActive: (live?.turnActive ?? false) || !agent.canStartNow)
        switch disposition {
        case .launchNow, .deliverToSession:
            return launchDiscuss(agent: agent, projectPath: projectPath, taskID: taskID,
                                 question: trimmed, apply: apply, onApplied: onApplied)
        case .interruptRunThenLaunch:
            agent.queueSend(PlanAgent.QueuedSend(question: trimmed, apply: apply,
                                                 projectPath: projectPath, taskID: taskID,
                                                 onApplied: onApplied))
            agent.currentRun?.stop()
            return true
        case .cancelTurnThenLaunch:
            cancelDiscussionTurn(projectPath: projectPath, taskID: taskID)
            launchDiscuss(agent: agent, projectPath: projectPath, taskID: taskID,
                          question: trimmed, apply: apply, onApplied: onApplied)
            return true
        case .refused:
            return false
        case .interruptSessionThenDeliver:
            guard let live else { return false }
            agent.queueSend(PlanAgent.QueuedSend(question: trimmed, apply: apply,
                                                 projectPath: projectPath, taskID: taskID,
                                                 onApplied: onApplied))
            interruptOrStop(live)
            return true
        }
    }

    /// Asks `question` about the WHOLE project (no task), launching a `.discuss`
    /// run with an EMPTY task id (#110). The project-scoped analogue of `ask`:
    /// it resolves/creates the project agent (keyed on an empty id) and reuses
    /// the exact same launch plumbing, so the run is held by the thread, never
    /// enters `runs`, and triggers no store reload. No-op for a blank question
    /// or a busy thread.
    ///
    /// `apply` (#117): a WRITE-CAPABLE project-discuss turn is REFUSED while ANY
    /// plan agent in `projectPath` is working, so an `--apply` project turn can
    /// never race a plan agent's execute/elaborate/apply. A read-only project
    /// turn (`apply: false`, every existing call site) is never gated by other
    /// agents.
    func askProject(projectPath: String, question: String, apply: Bool = false,
                    onApplied: (() -> Void)? = nil) {
        if apply, anyPlanAgentWorking(inProject: projectPath) {
            runnerLog.notice("apply project ask refused: a plan agent in \(projectPath, privacy: .public) is working")
            return
        }
        let agent = projectAgentOrCreate(projectPath: projectPath)
        launchDiscuss(agent: agent, projectPath: projectPath, taskID: "",
                      question: question, apply: apply, onApplied: onApplied)
    }

    /// The project-level agent for `projectPath` (keyed on an empty task id),
    /// created on first access.
    private func projectAgentOrCreate(projectPath: String) -> PlanAgent {
        agentOrCreate(key: Self.runKey(projectPath: projectPath, taskID: ""))
    }

    /// True when any PLAN agent (a real task id, not the project agent) in
    /// `projectPath` is currently working or awaiting input. The project agent
    /// itself (empty task id) is excluded. Used to gate an `--apply` project turn.
    func anyPlanAgentWorking(inProject projectPath: String) -> Bool {
        let projectKey = Self.runKey(projectPath: projectPath, taskID: "")
        let standardized = Self.standardizedPath(projectPath)
        for (key, agent) in agents where key != projectKey && agent.isBusy {
            // Resolve the agent's project from its live run, or fall back to the
            // key prefix. A capture agent's key already embeds the project path.
            let path = agent.currentRun?.runProjectPath
                ?? agent.activeDiscussRun?.runProjectPath
            if let path, Self.standardizedPath(path) == standardized { return true }
            // Keyed on `projectPath + NUL + taskID`, or a synthetic capture key
            // `capture:<path>:<uuid>`: either way the project path is a prefix.
            if key.hasPrefix(projectPath + "\u{0}") || key.hasPrefix(Self.captureKey(projectPath: projectPath) + ":") {
                return true
            }
        }
        return false
    }

    /// Shared body of `ask` / `askProject`: trims the question, begins a turn on
    /// `thread`, and launches a `.discuss` `TaskRun` for `taskID` (the real id
    /// for a per-task ask, or EMPTY for a project ask) resuming the thread's
    /// session. The run is held on `thread.activeRun`, never in `runs`, and the
    /// `discussLauncherForTesting` seam is honored. No-op for a blank question or
    /// a busy thread.
    ///
    /// `apply` (#114) flows straight into the `TaskRun`, so `apply: true` makes
    /// the discuss run write-capable (`--apply`). On a clean finish of an applying
    /// turn (`apply: true` and `taskRun.error == nil`) `onApplied` is invoked so
    /// the caller can reconcile the store with any edits the agent wrote. A plain
    /// read-only turn (`apply: false`) never touches `onApplied` — its finish is
    /// reload-free, exactly as before.
    ///
    /// #129: a per-plan turn is delivered INTO the plan's idle live session
    /// (`deliverToSession`) when there is one; otherwise it launches as a new
    /// `--session` process that stays alive after the turn. A whole-project
    /// discuss (empty `taskID`) stays a single-turn process. Returns whether the
    /// turn was accepted.
    @discardableResult
    private func launchDiscuss(agent: PlanAgent, projectPath: String,
                               taskID: String, question: String,
                               apply: Bool = false,
                               onApplied: (() -> Void)? = nil) -> Bool {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // The single gate: a discuss turn is refused while the agent is working
        // an execute/elaborate/review/complete run OR another discuss turn (#117).
        guard agent.canStartNow else { return false }

        let session = !taskID.isEmpty
        if session, let live = idleLiveSession(agent) {
            return deliverToSession(live, agent: agent, question: trimmed, apply: apply,
                                    onApplied: onApplied)
        }

        let thread = agent.thread
        // #118: the composer always continues from the plan's single agent
        // conversation via session LINEAGE, not the thread's own session. #128:
        // a HELD conversation (an interrupted run) wins over lineage. Resume the
        // held / last segment's session when it lives in THIS directory, else
        // start a fresh turn carrying the prior segment's summary as context.
        let resume = agent.discussResume(forCwd: projectPath)
        let freshContext = agent.freshTurnContext(cwd: projectPath)
        // `beginDiscussTurn` appends the pending turn to the thread, mirrors it
        // into the agent's transcript and enters `working(.discuss)`. Its own
        // return value (the thread's session) is ignored — lineage decides resume.
        _ = agent.beginDiscussTurn(question: trimmed, apply: apply)
        guard thread.turns.last != nil else { return false }
        // A discussion continued from a segment whose session can't be resumed
        // here carries that segment's summary as context on its first fresh turn.
        let outgoing = DiscussionThread.question(trimmed, withContext: freshContext?.summary,
                                                 from: freshContext?.source ?? .review)
        let taskRun = TaskRun(taskID: taskID, mode: .discuss, description: outgoing,
                              resume: resume, apply: apply, session: session)
        thread.activeRun = taskRun
        if session {
            wireSession(taskRun, agent: agent, projectPath: projectPath)
            if apply, let onApplied {
                sessionApplied[ObjectIdentifier(taskRun)] = onApplied
            }
        } else {
            taskRun.onEvent = { [weak agent, weak taskRun] event in
                guard let agent, let taskRun, agent.thread.activeRun === taskRun else { return }
                agent.applyDiscussEvent(event)
            }
        }
        let onFinish: () -> Void = { [weak self, weak agent, weak taskRun] in
            guard let agent, let taskRun else { return }
            if taskRun.session {
                self?.sessionProcessEnded(taskRun, agent: agent, projectPath: projectPath)
                return
            }
            guard agent.thread.activeRun === taskRun else { return }
            let error = taskRun.error
            // Record lineage against the directory this turn actually ran in
            // (#118), so the next composer resumes/reframes from THIS cwd.
            agent.completeDiscussTurn(error: error, cwd: projectPath,
                                      resumedFrom: taskRun.resume)
            agent.thread.activeRun = nil
            if apply, error == nil {
                onApplied?()
            }
        }
        #if DEBUG
        if let launcher = discussLauncherForTesting {
            launcher(taskRun, projectPath, onFinish)
            return true
        }
        #endif
        taskRun.start(projectPath: projectPath, onFinish: onFinish)
        return true
    }

    /// Delivers a discuss/apply turn into the plan's idle live session (#129):
    /// the turn begins on the thread (gate `working(.discuss)`), the session
    /// run becomes the thread's `activeRun` so its events fold into that turn,
    /// and the text is written as a `user` line. No process is spawned.
    private func deliverToSession(_ live: TaskRun, agent: PlanAgent, question: String,
                                  apply: Bool, onApplied: (() -> Void)?) -> Bool {
        _ = agent.beginDiscussTurn(question: question, apply: apply)
        guard agent.thread.turns.last?.isPending == true else { return false }
        agent.thread.activeRun = live
        sessionApplied[ObjectIdentifier(live)] = apply ? onApplied : nil
        live.send(text: question, posture: apply ? .apply : .discuss)
        return true
    }

    /// Starts a fresh conversation for `taskID` in `projectPath`, terminating
    /// any in-flight turn. Its late events and finish are ignored. Clears the
    /// agent's transcript/lineage only when it is idle (a reset mid-turn first
    /// stops that turn, returning the agent to idle via the thread reset).
    ///
    /// #129: a live session that is NOT the held conversation is closed too, so
    /// the next message starts a fresh context; the held one is kept (New
    /// conversation keeps the hold, and the next turn would resume it anyway).
    func resetDiscussion(projectPath: String, taskID: String) {
        guard let agent = agent(for: taskID, in: projectPath) else { return }
        let inFlight = agent.thread.activeRun
        agent.thread.reset()
        agent.transcriptReset()
        if let live = agent.liveSession,
           !Self.isHeldSession(live, hold: agent.hold) || inFlight === live {
            agent.dropLiveSession()
            retireSession(live)
        }
        guard let inFlight, !inFlight.session else { return }
        inFlight.onEvent = nil
        inFlight.stop()
    }

    /// Whether `run` is the process of the held conversation `hold` (its
    /// session, or the one it resumed).
    private static func isHeldSession(_ run: TaskRun, hold: PlanAgent.SessionHold?) -> Bool {
        guard let hold else { return false }
        return run.sessionID == hold.id || run.resume == hold.id
    }

    /// "Close conversation" (#128) for `taskID` in `projectPath`: a full,
    /// idle-only reset of the plan's agent — transcript, thread, lineage AND the
    /// held session — so the next action starts clean. Returns whether it ran
    /// (false when there is no agent or it is busy).
    ///
    /// #129: the plan's live session process is closed (`close` on stdin) and
    /// forgotten, so the conversation really ends.
    @discardableResult
    func closeConversation(projectPath: String, taskID: String) -> Bool {
        guard let agent = agent(for: taskID, in: projectPath),
              agent.closeConversation() else { return false }
        if let live = agent.dropLiveSession() {
            retireSession(live)
        }
        return true
    }

    /// Ends the whole-project conversation for `projectPath` (#110): stops any
    /// in-flight turn and drops the project agent, so the next one starts empty.
    func endProjectDiscussion(projectPath: String) {
        resetDiscussion(projectPath: projectPath, taskID: "")
        agents[Self.runKey(projectPath: projectPath, taskID: "")] = nil
    }

    /// Stops the in-flight turn of the discussion for `taskID` in `projectPath`,
    /// marking it cancelled while keeping the conversation and its session.
    /// The stopped run's late events and finish are ignored.
    ///
    /// #129: a turn running inside the live session is interrupted instead;
    /// its turn end marks it cancelled and the process idles.
    func cancelDiscussionTurn(projectPath: String, taskID: String) {
        guard let agent = agent(for: taskID, in: projectPath) else { return }
        let inFlight = agent.thread.activeRun
        if let inFlight, inFlight.session, inFlight.isRunning {
            interruptOrStop(inFlight)
            return
        }
        agent.cancelDiscussTurn()
        inFlight?.onEvent = nil
        inFlight?.stop()
    }

    /// Drops a finished run for `taskID` in `projectPath` (e.g. when the user
    /// closes its progress sheet / dismisses an errored capture). No-op if the
    /// run is still in flight.
    ///
    /// For a SYNTHETIC capture key the whole agent is removed once its run is
    /// finished — a dismissed capture placeholder has no conversation to keep. A
    /// real plan's agent is kept (only its current run segment is dropped) so its
    /// transcript/discussion survives.
    func dismiss(taskID: String, in projectPath: String) {
        let key = Self.runKey(projectPath: projectPath, taskID: taskID)
        guard let agent = agents[key] else { return }
        if Self.isSyntheticCaptureID(taskID) {
            if !(agent.currentRun?.isRunning ?? false) {
                agents[key] = nil
            }
            return
        }
        agent.dismissCurrentRun()
    }

    // MARK: - Hand-off reconciliation

    /// The pure matching core behind `reconcileFinishedCaptures(against:)`,
    /// extracted as a `static func` so the anchor + bounded-fallback logic is
    /// unit-testable WITHOUT spawning a `node` process (the live `runs` map can
    /// only be populated by `capture()`/`run()`, which spawn). Given the current
    /// runs and the freshly-reloaded projects, it returns the set of run task ids
    /// that should be dismissed — and mutates each examined finished capture's
    /// `reconcileAttempts` so the caller's bounded fallback advances.
    ///
    /// Matching anchor (per task #051): a finished capture is resolved once its
    /// project contains a task id that was NOT in the run's `baselineTaskIDs` (the
    /// ids known when the run began) — i.e. a genuinely NEW id appeared. This is
    /// deliberately id-based, not description/title-based: title matching is
    /// race-prone for back-to-back captures and breaks when plans-cc rewrites the
    /// captured title. Each capture carries its own per-run baseline, so two
    /// back-to-back captures for one project each resolve against the ids they
    /// individually started with and never cross-dismiss.
    ///
    /// Bounded fallback: a finished capture that finds no new id has its
    /// `reconcileAttempts` incremented; once it reaches `maxReconcileAttempts` it
    /// is dismissed anyway so the spinner row can never stay pinned forever (e.g.
    /// the run failed before writing a plan, or the id set didn't change).
    ///
    /// Still-running runs and non-capture runs (no `projectPath`) are ignored.
    static func taskIDsToDismiss(
        runs: [String: TaskRun],
        projects: [ProjectTasks]
    ) -> Set<String> {
        return reconcile(runs: runs, projects: projects).toDismiss
    }

    /// The outcome of one reconciliation pass: which finished captures to dismiss
    /// (their spinner row hands off by removal) and which still-running captures
    /// to re-key (their live run hands off by moving to the real task id —
    /// `[syntheticKey: realID]`). Both surfaces are derived in one pass so the
    /// finished-path and running-path decisions can't disagree about which ids
    /// are already claimed.
    struct CaptureReconciliation: Equatable {
        /// Synthetic capture keys whose run should be dropped (no new id appeared
        /// and the bounded fallback elapsed, so the placeholder clears). Errored
        /// captures are NEVER here — they stay pinned until manually dismissed.
        var toDismiss: Set<String> = []
        /// Still-RUNNING captures to re-key in place: `[syntheticKey: realID]`.
        /// The live run (and its agent + transcript) moves to the real task id
        /// while the process keeps running.
        var toRekey: [String: String] = [:]
        /// FINISHED captures whose real id is now known (#117): `[syntheticKey:
        /// realID]`. The agent and its transcript MIGRATE to the real key instead
        /// of being dropped, so the placeholder dock's history follows the plan.
        /// Distinct from `toRekey` only in that the run already finished.
        var toMigrate: [String: String] = [:]
    }

    /// The pure matching core behind `reconcileFinishedCaptures(against:)`,
    /// extended for the #053 hand-off. Returns BOTH the finished-capture
    /// dismissals (identical to the prior `taskIDsToDismiss` behavior) and the
    /// still-running-capture re-keys.
    ///
    /// A still-running capture re-keys (rather than dismisses) so its long
    /// `.captureElaborate`/`.executeYolo` process — which writes the plan file
    /// early but keeps running for minutes — moves to the real task id the moment
    /// that id appears, eliminating the double row (synthetic spinner beside the
    /// real plan row). A re-key only fires when EXACTLY one running capture exists
    /// for the project AND exactly one new id appeared, so a single new id is
    /// never mis-attributed among concurrent captures. A live run never advances
    /// the bounded-fallback counter and is never force-dismissed.
    static func reconcile(
        runs: [String: TaskRun],
        projects: [ProjectTasks]
    ) -> CaptureReconciliation {
        var result = CaptureReconciliation()
        // Index current task ids by project path for O(1) lookup per run.
        var idsByProject: [String: Set<String>] = [:]
        for project in projects {
            idsByProject[project.projectPath] = Set(project.tasks.map(\.id))
        }

        // Ids that already have a run IN A PROJECT aren't claimable as that
        // project's "new" plan id this pass (e.g. a prior re-key's real id, or an
        // existing-task run's id). Scoped per project: a run for `002` elsewhere
        // says nothing about this project's `002`. Synthetic capture ids are
        // never task ids, so they claim nothing.
        var claimedByProject: [String: Set<String>] = [:]
        for run in runs.values {
            guard let path = run.runProjectPath,
                  !isSyntheticCaptureID(run.taskID) else { continue }
            claimedByProject[path, default: []].insert(run.taskID)
        }

        // How many RUNNING captures exist per project — a re-key only fires when
        // exactly one running capture is in flight for the project, so a single
        // new id can be attributed to it unambiguously.
        var runningCapturesByProject: [String: Int] = [:]
        for run in runs.values where run.isRunning {
            if let projectPath = run.projectPath {
                runningCapturesByProject[projectPath, default: 0] += 1
            }
        }

        for run in runs.values {
            // Only description-driven capture runs (those carrying a projectPath)
            // participate; existing-task runs are keyed by a real id already.
            guard let projectPath = run.projectPath else { continue }

            let currentIDs = idsByProject[projectPath] ?? []
            let newIDs = currentIDs
                .subtracting(run.baselineTaskIDs)
                .subtracting(claimedByProject[projectPath] ?? [])

            if run.isRunning {
                // Hand off a live capture by re-keying to the real id. Prefer the
                // run's OWN authoritative `reportedTaskID` (task #100, from the
                // `captured` event): it names the id THIS run created, so it
                // re-keys directly even when two captures overlap — the exact case
                // the baseline-diff guard below cannot disambiguate (two running
                // captures, both new ids present ⇒ neither ever handed off). The
                // id must still be genuinely new for the project (present now,
                // absent from the baseline) and not already claimed by another run
                // this pass, so two runs never claim the same id.
                if let reportedID = run.reportedTaskID,
                   currentIDs.contains(reportedID),
                   newIDs.contains(reportedID) {
                    result.toRekey[run.taskID] = reportedID
                    claimedByProject[projectPath, default: []].insert(reportedID)
                    continue
                }
                // Fallback (no reported id): re-key only when it can be attributed
                // unambiguously (one running capture for the project, one new id).
                // Never touch the bounded fallback for a live run.
                if runningCapturesByProject[projectPath] == 1, newIDs.count == 1,
                   let realID = newIDs.first {
                    result.toRekey[run.taskID] = realID
                    claimedByProject[projectPath, default: []].insert(realID)
                }
                continue
            }

            // A capture that finished IN ERROR is never auto-dismissed — not by
            // the new-id hand-off, not by the bounded fallback. Auto-dismissal
            // is exactly what made failed captures disappear before the user
            // could read the error (six Ensemble captures were silently
            // swallowed this way when the launcher's API call 400'd). The row
            // persists, rendering its error state, until the user opens the
            // popover and closes it (the manual `dismiss(taskID:in:)` path).
            if run.error != nil { continue }

            // A finished capture whose real id is now KNOWN migrates its agent
            // (with its transcript) to the real key instead of being dropped
            // (#117): the placeholder dock's history follows the plan. Prefer the
            // run's authoritative `reportedTaskID` (task #100); otherwise accept a
            // single unambiguous new id. When the new id is ambiguous (several new
            // ids, no reported id) fall back to the historical dismiss so the row
            // still clears rather than mis-attributing a transcript.
            if let reportedID = run.reportedTaskID,
               currentIDs.contains(reportedID), newIDs.contains(reportedID) {
                result.toMigrate[run.taskID] = reportedID
                claimedByProject[projectPath, default: []].insert(reportedID)
                continue
            }
            if newIDs.count == 1, let realID = newIDs.first {
                result.toMigrate[run.taskID] = realID
                claimedByProject[projectPath, default: []].insert(realID)
                continue
            }
            if !newIDs.isEmpty {
                // Several new ids and no reported id: can't attribute a transcript
                // safely, so drop the placeholder (prior behaviour).
                result.toDismiss.insert(run.taskID)
                continue
            }

            // No new id yet: advance the bounded fallback and dismiss once the
            // ceiling is hit so the row can't get stuck.
            run.reconcileAttempts += 1
            if run.reconcileAttempts >= TaskRun.maxReconcileAttempts {
                result.toDismiss.insert(run.taskID)
            }
        }
        return result
    }

    /// Reconciles finished capture spinner rows against the freshly-reloaded
    /// `projects`, dismissing each capture whose new plan has now appeared (or
    /// whose bounded fallback has elapsed). Called from the run-finish hand-off
    /// AFTER `store.reload()`, in the same main-actor turn, so SwiftUI paints one
    /// atomic transition (spinner out, plan row in) instead of two frames.
    /// `dismiss(taskID:in:)` stays idempotent — it only removes a finished, present
    /// run — so a still-running or already-removed run is a safe no-op.
    ///
    /// This is also the deferred terminal-state path for the NEW-TASK launcher
    /// modes (`captureElaborate` / `executeYolo`): the launcher can't run its
    /// #058 stranded-at-in-progress check for them (the new task's id is unknown
    /// at parse time), so it relies on this reconciliation to detect the
    /// newly-created task id post-reload — the accepted first-cut fallback.
    func reconcileFinishedCaptures(against projects: [ProjectTasks]) {
        let decision = Self.reconcile(runs: runs, projects: projects)

        // Apply re-keys / migrations FIRST and atomically: move each capture's
        // AGENT (with its transcript) from its synthetic key to the real task id,
        // so the placeholder dock hands off to the real plan row. A running
        // re-key and a finished migration are the same map move — the run's
        // `taskID` becomes the bare real id (what the UI labels and the runner
        // passes as `--task-id`); a running re-key also keeps the process tracked.
        for (syntheticKey, realID) in decision.toRekey.merging(decision.toMigrate, uniquingKeysWith: { a, _ in a }) {
            guard let agent = agents[syntheticKey], let run = agent.currentRun,
                  let projectPath = run.projectPath else { continue }
            let realKey = Self.runKey(projectPath: projectPath, taskID: realID)
            guard agents[realKey] == nil else { continue }
            run.rekey(to: realID)
            agents[realKey] = agent
            agents[syntheticKey] = nil
            // Record the hand-off so a synthetic `capture:` detail selection
            // remaps to the real `path/id` row (#117).
            captureMigrations[syntheticKey] = projectPath + "/" + realID
        }

        // `toDismiss` holds synthetic capture ids, which are their own map keys.
        // Dropping the agent clears its placeholder row.
        for key in decision.toDismiss {
            if let agent = agents[key], !(agent.currentRun?.isRunning ?? false) {
                agents[key] = nil
            }
        }
    }

    #if DEBUG
    /// Test seam: inserts a pre-built `TaskRun` directly into the otherwise
    /// `private(set)` `runs` map so reconciliation can be unit-tested without
    /// spawning a `node` process. DEBUG-only; not part of the shipping API.
    /// (The pure `taskIDsToDismiss(runs:projects:)` helper is the primary test
    /// surface; this exists for tests that prefer to drive the instance method.)
    /// Keyed like a live run: on the run's project path (`runProjectPath`, set
    /// for captures and by `markRunningForTesting`/`finishForTesting`) + id.
    func ingestRunForTesting(_ run: TaskRun) {
        let key = Self.runKey(projectPath: run.runProjectPath ?? "", taskID: run.taskID)
        let agent = PlanAgent()
        agent.adoptRunForTesting(run)
        agents[key] = agent
    }

    /// Test seam: the agent for `key`, if present. DEBUG-only.
    func agentForTesting(key: String) -> PlanAgent? { agents[key] }
    #endif
}
