# Fold verbose agent output behind collapsible pills in the dock transcript

**ID:** 139
**Created:** 2026-12-08T22:10
**Type:** feature
**Status:** completed
**Branch:** feature/139-fold-verbose-agent-output-behind-pills
**Completed:** 2026-12-09T09:55

## What
It seems like the output, the agent output that I see inside of the app is more verbose than what I see within Claude Code. Perhaps Claude Code folds certain things together and puts them behind sort of pill UI for collapsed contiguous sections, perhaps something like that.

![pasted image](file:///Users/matt/Library/Application%20Support/Plans/attachments/E71EC63D-5D34-4E64-B66A-6BB045B3E826.png)

The attached screenshot shows the agent dock's run-log transcript: a long, unbroken list of individual tool-call rows (`Grep …`, `Glob …`, `Read …`, `Read …`, `Bash …`, …), one line per invocation. Claude Code instead folds a contiguous run of tool calls into a single expandable "pill" (e.g. a summary row you click to reveal the individual calls), so the transcript reads compactly and the assistant's narration stands out. This task brings that folding to the Plans dock transcript.

## Why
Adds value by making the agent transcript scannable: a long execution currently renders every tool invocation as its own row, burying the assistant's narration (the part a human actually reads) in a wall of `Read`/`Grep`/`Glob`/`Bash` lines. Folding contiguous tool-call runs behind an expandable pill — collapsed by default, matching Claude Code — restores that signal-to-noise ratio while keeping every line one click away.

## How Summary
Add a pure, unit-testable grouping transform over a run's `[LoggedEvent]` that folds contiguous runs of tool-call events (`.activity`, length ≥ 2) into a group, passing narration (`.text`), diagnostic (`.denied`), and single tool calls through individually. Render each folded group in `RunLogContents.logColumn` as a collapsible pill — a chevron row summarizing the count and distinct tool names, collapsed by default, expanding (via ephemeral `@State` keyed by the group's stable id) to the exact `lineView(.activity …)` rows shown today. This is a render-time transform only: the `RunEvent`/`LoggedEvent` model, the Node `run-task.js` contract, auto-scroll, and `TaskRun.handle` are untouched. No size measurement is introduced (#096).

**Files of note:**
- `Sources/Plans/PlanDetailView.swift` — `struct RunLogContents` (line 1781): home of the new pure grouping helper + pill view; `logColumn` (line 1958) iterates `run.lines`; `lineView` (line 1992) switches on `RunEvent` and already distinguishes `.activity` (tool-call row) from `.text` (narration) and `.denied`.
- `Sources/Plans/TaskRunner.swift` — `enum RunEvent` (line 96) with `.activity(tool:detail:)` / `.text(chunk:)` / `.denied(tool:)`; `struct LoggedEvent: Identifiable, Equatable` (line 476) supplies the stable `id` used to key both the grouping and the per-group expand state. Read-only reference; not modified.
- `Sources/Plans/AgentDock.swift` — `runSegment`'s chevron-button idiom (`chevron.right` + `rotationEffect` + `withAnimation(.snappy(duration: 0.2))`, ~lines 509–538) and the ephemeral `collapsedRuns: Set<String>` pattern (line 69) are the visual + state templates the pill reuses for consistency. Read-only reference; not modified.
- `Tests/PlansTests/PlanDetailViewTests.swift` — existing `RunLogContents.scrollTarget(for:)` tests (lines 127–143) are the template for testing the new grouping helper against `[LoggedEvent]` fixtures.

## How
- [x] Step 1: Add a pure, `nonisolated`/`static` grouping helper to `RunLogContents` in `Sources/Plans/PlanDetailView.swift`, beside `scrollTarget(for:)` (line 1790). Define a small group model (e.g. `enum RunLogGroup { case toolRun([LoggedEvent]); case single(LoggedEvent) }`) carrying a stable id derived from its first `LoggedEvent.id`, and `static func group(_ lines: [LoggedEvent]) -> [RunLogGroup]` that folds contiguous runs of `.activity` events of length ≥ 2 into a `.toolRun`, and passes everything else (`.text`, `.denied`, single `.activity`, and all other cases) through as `.single`. Keep it a pure transform over the enum case — never string-parse the `Read`/`Grep` prefixes.
- [x] Step 2: Add a pure summary helper `static func toolRunSummary(_ lines: [LoggedEvent]) -> String` that renders the pill's collapsed label from a `.toolRun`: a count plus the distinct tool names in first-seen order (e.g. `"5 steps · Read, Grep, Bash"`). Keep it pure/static so it unit-tests directly.
- [x] Step 3: In `logColumn` (line 1958), change `ForEach(lines)` to iterate `Self.group(lines)` instead. For a `.single` group, render today's `lineView(logged.event).id(logged.id)` exactly as now (no visual change for narration, denied rows, or lone tool calls). For a `.toolRun` group, render the new collapsible pill view (Step 4). Preserve the existing `.frame(maxWidth: .infinity, alignment: .leading)` and spacing so layout is unchanged when nothing folds.
- [x] Step 4: Build the collapsible pill view inside `RunLogContents`. Collapsed (default): a chevron `Button` row (`chevron.right` + `rotationEffect(.degrees(expanded ? 90 : 0))` + `withAnimation(.snappy(duration: 0.2))`, mirroring `AgentDock.runSegment` ~lines 509–538) showing `toolRunSummary(...)`. Expanded: render each contained event via the existing `lineView(.activity …)` keyed by `logged.id`. Drive expansion from an ephemeral `@State private var expandedToolRuns: Set<String>` on `RunLogContents` keyed by the group's stable id (mirroring `AgentDock.collapsedRuns`), collapsed by default — no persistence, no size measurement.
- [x] Step 5: Add unit tests to `Tests/PlansTests/PlanDetailViewTests.swift` (modeled on the `scrollTarget` tests at lines 127–143) covering `group(_:)` and `toolRunSummary(_:)`: a contiguous run of ≥2 `.activity` folds into one `.toolRun`; a single `.activity` stays `.single`; a `.text` or `.denied` between two `.activity` runs splits them into two groups; interleaved `.text`/`.activity` preserves order; an empty list yields no groups; and the summary string reports the correct count and distinct tool-name list.
- [x] 👁 Step 6: Build (`swift build`) and run the app (`./build.sh`) against a project with a real multi-tool run and visually confirm: contiguous tool-call runs collapse into a pill by default, the pill expands/collapses on click to reveal the identical rows, narration and single tool calls are unchanged, `.denied` warning rows remain visible outside any pill, and a live streaming run still auto-scrolls without layout thrash.

## Verification
- `swift test` passes, including the new `group(_:)` / `toolRunSummary(_:)` unit tests.
- Build succeeds (`swift build`) with no warnings introduced.
- In the running app (`./build.sh`): a run with a contiguous block of ≥2 tool calls renders as a single collapsed pill summarizing count + tool names; clicking it reveals the exact individual tool-call rows and clicking again re-collapses them.
- Assistant narration (`.text`), lone single tool calls, and `.denied` "Tool not allowed" rows render exactly as before (no regression).
- A live, actively streaming run continues to auto-scroll to the newest line and shows no layout-loop hang (#096) — expansion is driven purely by state, with no self-measuring views.

## Impact Scope
_Not applicable — fewer than 3 files affected (changes concentrate in `PlanDetailView.swift` and its test file `PlanDetailViewTests.swift`; `TaskRunner.swift` and `AgentDock.swift` are read-only references)._

## Assumptions

### Initial (from elaboration)
- [low] Tool-call runs fold **collapsed by default**, matching Claude Code (the dock currently renders every line expanded). **Why:** the task's explicit comparison target is Claude Code, which collapses tool runs by default; this is the whole point of the request. Open question from research.
- [low] Only contiguous runs of **≥2** `.activity` events fold; a **single** tool call renders inline with no pill. **Why:** matches Claude Code (single calls shown inline, runs folded) and avoids wrapping every lone `Read` in pill chrome, which would add noise rather than remove it. Open question from research.
- [low] `.denied` ("Tool not allowed") rows are **never folded** — they stay visible and break the contiguity of an `.activity` run, splitting it into two groups. **Why:** denied rows are diagnostic (#092) and low-frequency; hiding them inside a collapsed pill would bury a signal the user needs, and they are rare enough that the split rarely matters. Open question from research.
- [low] Expansion state is **ephemeral user-driven `@State`** (a `Set<String>` keyed by group id), collapsed by default; a live streaming run's groups do **not** auto-expand-then-collapse. **Why:** mirrors the existing ephemeral `AgentDock.collapsedRuns` pattern, keeps the implementation small, and avoids auto-scroll/height thrash during a live run. Auto-expand-on-stream can be layered later if wanted. Open question from research.
- [low] The pill's collapsed summary shows **count + distinct tool names** (e.g. `"5 steps · Read, Grep, Bash"`) rather than per-tool glyphs. **Why:** avoids introducing a new per-tool glyph vocabulary in `TaskType+Glyph.swift` for v1 (research confirmed none exists today) while still conveying what the folded run did; a glyph vocabulary can be added later if desired. Open question from research.
- [high] Implemented as a **pure render-time grouping transform** over `run.lines`, leaving `RunEvent`/`LoggedEvent`, the Node `run-task.js` activity/text contract, `TaskRun.handle`, and auto-scroll (keyed on `lines.count`) untouched. **Why:** the `.activity`-vs-`.text` enum case is already a clean tool-call-vs-narration discriminator (research traced the prefixes to `run-task.js`'s `tool_use` emission), so no model or wire-protocol change is needed; the research "Approach Warnings" explicitly flag model changes and string-prefix parsing as over-engineering.
- [high] No size-measuring / `GeometryReader` feedback is introduced; expand/collapse is driven purely by state and conditional view inclusion, following the existing `AgentDock.runSegment` chevron idiom. **Why:** CLAUDE.md and the research "Approach Warnings" both flag #096 — measured-size feedback in the dock caused layout-loop hangs — as the primary hazard for exactly this surface.

### Discovered during execution
- [high] `RunLogGroup` conforms to `Identifiable` (not merely carrying an `id` property) and `group(_:)` is a non-isolated `static` instance-less func, so `ForEach(Self.group(lines))` keys directly off the group id with no `id:` closure. **Why:** cleanest fit for the existing `ForEach` pattern and keeps identity stable across re-renders.
- [high] The folded pill is styled as a muted `.caption`/`.secondary` chevron row (matching the surrounding `.activity` row typography) rather than copying `runSegment`'s larger `.subheadline` header. **Why:** `runSegment` is a top-level transcript-segment header; this pill sits inline among the activity rows it folds, so it should read at the activity rows' weight, not as a section header. The disclosure idiom (chevron + rotationEffect + snappy animation + plain button) is mirrored faithfully.
- [high] `toolRunSummary` pluralizes ("1 step" / "5 steps") and omits the `·` + names clause when there are no names. **Why:** `group(_:)` only ever hands `toolRunSummary` a ≥2 `.activity` run so names are always present in practice, but the guard keeps the pure helper total and sensible for any input the unit tests pass.
- [high] Step 5 tests assert `RunLogGroup` equality directly via its `Equatable` conformance (comparing whole `[RunLogGroup]` arrays) rather than inspecting the computed `id`. **Why:** the enum is `Equatable` and `LoggedEvent` is `Equatable`, so array equality is the strongest, most readable assertion of both grouping and order; it also catches a regression in the carried events that an id-only check would miss.

## Changes

### Segment 1 (steps 1–4) — `Sources/Plans/PlanDetailView.swift`
- Added `enum RunLogGroup: Identifiable` (`.toolRun([LoggedEvent])` / `.single(LoggedEvent)`) with a stable id derived from its first `LoggedEvent.id`, beside `RunLogContents.scrollTarget(for:)`.
- Added `static func group(_ lines: [LoggedEvent]) -> [RunLogGroup]`: pure transform folding contiguous runs of `.activity` events (length ≥ 2) into a `.toolRun`; `.text`, `.denied`, single `.activity`, and all other cases pass through as `.single`. Discriminates on the enum case only — no string-parsing of tool prefixes.
- Added `static func toolRunSummary(_ lines: [LoggedEvent]) -> String`: `"N step(s) · Tool, Tool, …"` from distinct tool names in first-seen order; pluralizes and omits the names clause when empty (kept total for unit tests).
- `logColumn` now iterates `Self.group(run.lines)`: `.single` renders `lineView(logged.event).id(logged.id)` exactly as before; `.toolRun` renders the new collapsible pill. Preserved per-row `.frame(maxWidth: .infinity, alignment: .leading)` and spacing.
- Added `toolRunPill(id:events:)`: a chevron `Button` (`chevron.right` + `rotationEffect` + `withAnimation(.snappy(duration: 0.2))`, mirroring `AgentDock.runSegment`) showing the summary when collapsed; expanded reveals each contained `.activity` via the existing `lineView(...)` keyed by `logged.id`. Styled at `.caption`/`.secondary` (activity-row weight), not the larger section-header weight.
- Added ephemeral `@State private var expandedToolRuns: Set<String>` keyed by group id, collapsed by default — no persistence, no size measurement (#096).
- `swift build` clean, no new warnings. `TaskRunner.swift` / `AgentDock.swift` untouched (read-only references).

### Segment 2 (step 5) — `Tests/PlansTests/PlanDetailViewTests.swift`
- Added 8 GREEN-phase unit tests over the pure helpers (no source changes needed):
  - `testGroupFoldsContiguousActivityRunIntoOneToolRun`, `testGroupKeepsSingleActivityAsSingle`, `testGroupSplitsActivityRunsAroundInterveningText`, `testGroupSplitsActivityRunsAroundInterveningDenied`, `testGroupPreservesInterleavedOrder`, `testGroupOfEmptyListYieldsNoGroups`, `testToolRunSummaryCountsStepsAndListsDistinctNames`, `testToolRunSummaryDeduplicatesNamesButCountsEveryStep`.
- Assert against whole `[RunLogGroup]` arrays via `Equatable`; de-dup test asserts `"4 steps · Read, Grep"` (count = all events, names de-duplicated first-seen).
- `swift test --filter PlanDetailViewTests`: PASS — 112 tests, 0 failures (includes the 8 new cases).

### Step 6 (👁 observation) — deferred to review
- Worktree mode: the visual confirmation (collapse-by-default, click to expand/collapse, narration/single-call/denied rows unchanged, live auto-scroll with no #096 thrash) is deferred to `/plan-review 139`, to be exercised against branch `feature/139-fold-verbose-agent-output-behind-pills`. Prerequisites (the pill UI + state) are implemented and the build/tests pass.

## Notes
The screenshot that prompted this task was captured in another registered project; its contents are not reproduced here (plan files are public — see CLAUDE.md). The behavior it illustrates is generic to the Plans dock transcript and reproducible in this repo's own runs.
