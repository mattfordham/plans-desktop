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
  `ParkedQuestionForm` above it). There is no "Stop to interrupt" band: sending
  while the agent works goes through `TaskRunner.send`, which (per the pure
  `PlanAgent.sendDisposition`) stops a live run and launches the discuss turn
  from that run's finish path (the message waits as `PlanAgent.queuedSend`), or
  cancels a live discuss turn and sends the new one in the same thread. Every
  conversation control sits in ONE row directly above the field
  (`AgentDock.conversationButtons`): Stop while working/parked; Continue + skill
  chips + Close conversation while held; New conversation when idle with a
  conversation to clear. Header/housekeeping actions elsewhere are gated behind
  the agent's single busy gate. A synthetic `capture:`
  selection shows a "Capturing…" placeholder over the same dock, which also hosts
  Dismiss for an errored capture. Live spinners and the toolbar's active-runs
  indicator all "select the plan (or capture) and focus the dock" rather than
  opening per-row popovers.
- **Held conversation (#128).** Actions are clean-context by default. A plan's
  `PlanAgent.hold` (`SessionHold`) is set only when a run is user-stopped or
  abandoned while parked on a question, and only if its cwd is the project root.
  The pure `PlanAgent.nextHold` decides this. While held, Execute / Elaborate /
  re-elaborate / Review / Complete launches and discuss turns pass
  `--resume <held session>`. A kept review and capture modes always start fresh.
  The hold clears when an action launched from it finishes cleanly, or on
  `closeConversation()`. New conversation (`resetDiscussion`) keeps it. Sending a
  message while a run is live interrupts it, so the stop sets the hold and the
  queued discuss turn resumes it (no session id ⇒ no hold ⇒ the ordinary
  `discussResume`). The status pill shows "Interrupted · conversation held";
  the row above the composer offers Continue plus Elaborate / Execute / Review /
  Complete chips and Close conversation (`AgentDock.conversationButtons`, chips
  routed by `PlanDetailView.openDockAction` to the existing modals). The hold is in memory
  only. Never persist session ids into `.plans/` (public). Phase 2, a persistent
  streaming-input runner with `query.interrupt()`, is #129.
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
