# CLAUDE.md

Guidance for Claude Code when working in this repository.

## What this is

**Plans** is a native macOS app (SwiftUI, macOS 15+) that surfaces task data
managed by **plans-cc**, a lightweight task-management system for Claude Code.
plans-cc stores tasks as markdown files in a `.plans/` directory at the root of
each project; this app is a personal, machine-wide viewer across **all**
registered projects.

Two surfaces:
- **Menu bar glance (Surface A):** per-project task counts by status, compact
  glyph/label vocabulary, no window needed.
- **Browser window (Surface B):** cross-project browser — a three-column
  split view (sidebar / content / plan detail). The sidebar lists a "Status"
  section of cross-project smart views, Favourites, and Projects. Its "All projects"
  entry shows a vertical, scrolling stack of project cards
  (`ProjectStackView`, with its own stack-only toolbar items: All/Active view
  mode and Sort by Recency); a smart view or a single project shows a flat
  task list.

`desktop-app-spec.md` is the authoritative spec, including the two plans-cc data
contracts (the registry file and the task-file markdown format). Consult it
before changing registry or parsing logic.

## Build / run / test

```bash
swift build              # debug build
swift test               # run the XCTest suite
./build.sh               # release build -> assemble Plans.app -> open it
./install.sh             # release build -> install Plans.app into /Applications
```

`DEST_DIR=~/Applications ./install.sh` overrides the install destination.

## Layout

- `Sources/Plans/` — app source (SwiftUI views, store, parsers).
  - `PlansApp.swift` — `@main`; `AppDelegate`, scene/window definitions.
  - `PlansStore.swift` — shared observable store; polling refresh.
  - `RegistryReader.swift` — reads the plans-cc registry (Data Contract 1).
  - `TaskParser.swift` — parses `.plans` task markdown (Data Contract 2;
    mirrors plans-cc `lib/parse-tasks.js`).
  - `MenuBarLabel.swift` / `MenuBarView.swift` — Surface A.
  - `BrowserWindow.swift` / `PlanDetailView.swift` / `ProjectCard.swift` —
    Surface B.
  - `ProjectStackView.swift` — the "All projects" card stack (a plain
    `ScrollView` + `VStack` of full-width, natural-height cards; drag reorder;
    stack-only toolbar). Nothing in it measures its own size — keep it that way
    (measured-size feedback caused layout-loop hangs, #096).
  - `TaskStatus+Glance.swift` / `TaskType+Glyph.swift` — glyph/label vocabulary.
- `Tests/PlansTests/` — XCTest unit tests.
- `Resources/` — `Info.plist`, `Plans.icns`.
- `Tools/make-icon.swift` — icon generation helper.

## Conventions

- **TDD.** Write a failing test first, then the implementation. Tests live in
  `Tests/PlansTests/` as `*Tests.swift` using XCTest with `@testable import Plans`.
- **Filesystem tests** write fixtures into a unique per-test temp directory
  (UUID-named) created in `setUpWithError` — follow that pattern for new ones.
- **Single shared store.** `PlansStore` is created once in `AppDelegate` and
  injected via `.environment(store)`. It is created in the delegate (not in
  `.onAppear`) so the initial `startPolling()` load completes before the menu
  panel first opens. Don't introduce a second store instance.
- **Selection-driven detail column.** Plan detail lives in the browser's
  `NavigationSplitView` detail column, driven by `BrowserWindow`'s single
  (unpersisted) `selectedRowID`, shared by card rows, task-list rows, and
  in-flight capture rows via `onOpenDetail`. It renders `PlanDetailView(rowID:)`
  keyed by `.id(selectedRowID)` so per-plan state resets; the selection is
  cleared via the capture-aware `BrowserViewModel.validSelection` when its row
  disappears (a synthetic `capture:` id is kept while the capture runs and
  remapped to the real row once it migrates). There is no separate detail window.
- **Agent dock (#117).** The plan body is pinned at the top of the detail column
  with an always-present **agent dock** (`AgentDock.swift`) docked beneath it.
  The dock is vertically resizable via `ResizableAgentDock`: a drag handle sets a
  persisted point height (`agentDockHeight`) used as the dock's `maxHeight`; the
  window height is read only when a drag begins, never during layout (#096). The dock REPLACES the former top progress
  drawer, the review / finished-review panels, and the stand-alone Discuss
  composer with ONE surface driven by the plan's single `PlanAgent`: a header
  with NO buttons (collapse chevron + status pill; the whole row toggles
  collapse), a unified transcript (run logs via `RunLogContents`, discuss turns
  via `AgentTurnView`, finished-review follow-ups), and a footer chosen by the
  pure `AgentDock.dockFooterMode(state:canDiscuss:)`. The composer is ALWAYS
  present when the plan can be discussed — idle, working, and parked (with the
  `ParkedQuestionForm` above it, resolved through `PlanAgent.pendingQuestionRun`
  so a discuss turn's question shows too). There is no "Stop to interrupt" band:
  sending while the agent works goes through `TaskRunner.send`, which (per the
  pure `PlanAgent.sendDisposition`) writes the message into the plan's live
  session (see below), interrupting its turn first and delivering from that
  turn's end (the message waits as `PlanAgent.queuedSend`); a non-session run
  is still stopped and the discuss turn launched from its finish path. Every
  conversation control sits in ONE row directly above the field
  (`AgentDock.conversationButtons`): Stop while working/parked; Continue + skill
  chips + Close conversation while held; New conversation when idle with a
  conversation to clear. Header/housekeeping actions elsewhere are gated behind
  the agent's single busy gate. A synthetic `capture:`
  selection shows a "Capturing…" placeholder over the same dock, which also hosts
  Dismiss for an errored capture. Live spinners and the toolbar's active-runs
  indicator all "select the plan (or capture) and focus the dock" rather than
  opening per-row popovers.
- **Held conversation (#128, live since #129).** Actions are clean-context by
  default. Resumable actions (execute, elaborate, re-elaborate, review except a
  kept one, complete) and per-plan discuss turns run as a persistent
  `run-task.js --session` process. Its stdin takes control lines
  (`TaskRun.send` / `interrupt` / `close` / `answer`: `user{text,posture}`
  with posture `discuss` | `apply` | `action`, `interrupt`, `answer`, `close`;
  EOF = close) and its stdout adds `turn{state:running|idle}` and
  `done.interrupted`. Only a cleanly finished `action` turn exits the process,
  so a finished action still closes its session. Stop (`TaskRunner.stopAgent`)
  INTERRUPTS the session's turn — no SIGTERM — and the process stays alive and
  idle as the plan's `PlanAgent.liveSession`, with `PlanAgent.hold`
  (`SessionHold`) set by the pure `holdAfterSessionTurn` (cwd must be the
  project root). While a turn runs the session sits in `currentRun` (action) or
  `thread.activeRun` (discuss/apply, rendered as a `DiscussionThread` turn and
  kept out of the run log); between turns it is in neither, so an idle held
  session never counts as running (quit guard, toolbar, sync pause). Messages
  go INTO the live session (posture `discuss`, or `apply` via the apply
  toggle), and a discuss turn can park on `AskUserQuestion`. Continue
  (`TaskRunner.continueHeld`) sends `TaskRunner.continueText` as an `action`
  turn into the session when it was launched in the held mode; otherwise it
  opens the action's modal. The Elaborate / Execute / Review / Complete chips
  (routed by `PlanDetailView.openDockAction` to the existing modals) hand off:
  `close` the live session, then launch a fresh `--session --resume <held id>`
  process (cwd, system prompt and allowlist are fixed per process). Close
  conversation clears the hold and closes the process; New conversation
  (`resetDiscussion`) keeps the hold and closes a live session that isn't the
  held one. Quit / `stopAllRunning` send `interrupt` + `close` and SIGTERM only
  after a grace period. Non-session runs (kept review, capture modes,
  executeYolo, housekeeping, whole-project discuss) are unchanged: Stop is
  SIGTERM, and a stopped run's hold comes from the pure `PlanAgent.nextHold`.
  The status pill shows "Interrupted · conversation held". The hold is in
  memory only. Never persist session ids into `.plans/` (public).
- **Glyph/label vocabulary** for statuses and types is centralized in
  `TaskStatus+Glance.swift` and `TaskType+Glyph.swift` — change it there, not
  inline in views.
- No external package dependencies — keep it pure SwiftPM + SwiftUI/AppKit.

## Notes

- `Plans.app/`, `.build/`, `.plans/`, and `.worktrees/` are gitignored.
- Run `swift test` after changes; ensure all tests pass before considering a
  task complete.
- Commit messages: describe what changed and why; do not attribute commits to
  Claude. Commit or push only when asked.
- **Plan files are public.** `.plans/` lives on the `plans` branch of this public
  repo. Never write other registered projects' names, paths, task ids/titles,
  transcript paths, or service URLs (Sentry orgs, etc.) into plan files — the app
  reads every project on the machine, so evidence from live data is tempting. Use
  neutral placeholders (`Client A`, `~/Work/client-a`, `<session-id>`,
  `https://<org>.sentry.io/issues/<id>/`) and `~` instead of `/Users/<name>`.
