# All Navigation Is Laggy. Something Blocking It

**ID:** 144
**Created:** 2026-12-19T18:56
**Type:** bug
**Status:** in-progress
**Branch:** fix/144-all-navigation-is-laggy-something

## What
All navigation is laggy. Something blocking it.

## Why
Improves reliability and perceived responsiveness of the browser window (Surface B):
navigating the sidebar and selecting plan rows should feel instant, not stall the
UI. The lag is a main-thread cost on the navigation path, so every interaction in
the primary surface of the app is degraded until it is fixed.

## How Summary
The lag is almost certainly SwiftUI view-tree construction cost, not I/O — polling,
parsing, git, and markdown prep are already off-main and change-gated. On the
default "All projects" view, `ProjectStackView` is a deliberately **non-lazy**
`ScrollView`/`VStack` and each `ProjectCard` renders **all** its task rows in a
non-lazy `VStack`/`ForEach`, so the whole stack (every card × every row) is
rebuilt and laid out synchronously whenever `BrowserWindow.body` invalidates. That
body also recomputes several O(projects × tasks) derived collections
(`displayedRows`, the smart-view counts) on each invalidation, and its `.onChange`
hooks recompute them again. A navigation tap (sidebar switch / row select) mutates
observable state, invalidates the body, and pays this full cost; a streaming agent
run mutates the agent frequently and triggers the same rebuild repeatedly. The fix
confirms whether the lag is idle- or run-driven, then reduces view-tree
construction cost and invalidation frequency — **without** reintroducing the #096
self-measuring layout that previously hung the app.

**Files of note:**
- `Sources/Plans/ProjectStackView.swift` — non-lazy card stack (`ScrollView`/`VStack`/`ForEach`, ~L240-245); `stackProjects` recomputed each body eval (~L230-237)
- `Sources/Plans/ProjectCard.swift` — each card renders all rows non-lazily (~L434-435, L555-560); `visibleRows`/`activeRows` re-derived each render (~L91)
- `Sources/Plans/BrowserWindow.swift` — `NavigationSplitView` host; recomputes `displayedRows`/smart-view counts per invalidation; `.onChange` hooks re-run `revalidateSelection`
- `Sources/Plans/PlansStore.swift` — reference for the established equality-gated `publishProjects` / `parseCache` (#066) "only invalidate on real change" discipline
- `Sources/Plans/TaskListView.swift` — already uses `LazyVStack` for the single-project / smart-view list path; precedent (with #096 caveats)

## Diagnosis

**Most likely:** The "All projects" card stack and its per-card rows are built
eagerly — a non-lazy `VStack`/`ForEach` over all projects, each `ProjectCard` a
non-lazy `VStack`/`ForEach` over all its rows — so a navigation tap invalidates
`BrowserWindow.body` and rebuilds/lays out the entire stack synchronously on the
main thread, with cost scaling as projects × rows. (`Sources/Plans/ProjectStackView.swift:240`, `Sources/Plans/ProjectCard.swift:434`)
**Evidence:** `ProjectStackView` is intentionally a plain non-lazy `ScrollView`+`VStack`
(header comment L6-14: "non-lazy `VStack` is fine" because the project count is
assumed small); `ProjectCard` renders every row via a non-lazy `VStack`/`ForEach`
(L434-435, L555-560); the whole stack sits in `BrowserWindow`'s split-view content
column, which rebuilds on each body invalidation. Store-side I/O is ruled out as the
origin — parse is off-main and change-gated (`reloadAsync`, #066 `parseCache`), git
throttled, markdown cached — so the main-thread cost on the navigation path is view
construction, not blocking I/O.
**Confidence:** high

**Alternative:** `BrowserWindow.body` recomputes O(projects × tasks) derived
collections every invalidation and its `.onChange` hooks recompute them again —
`displayedRows` → `stackProjects` (sort+filter), the sidebar's `visibleSmartViews`
+ per-row `smartViewRow` counts each scanning every project's tasks across ~9 smart
views, and `.onChange(of: displayedRows.map(\.id))` → `revalidateSelection` →
`displayedRows` again. (`Sources/Plans/BrowserWindow.swift:485`) — **Confidence:** medium

**Alternative:** Observable fan-out from `TaskRunner`/`PlanAgent` during a live run —
`BrowserWindow.body` reads computed `runner.runningSnapshots` / `captureMigrations`
/ `heldCaptureIDs`, so a streaming run invalidates the body (and rebuilds the eager
stack) on every stream event, making navigation feel laggy specifically while work
is running. (`Sources/Plans/BrowserWindow.swift:250`) — **Confidence:** medium

**Alternative:** ~~Synchronous file I/O (registry read / task parse) blocking the UI
on each navigation~~ — disproved by research: parsing is off-main and change-gated,
git subprocesses are throttled/off-main, markdown is cached, and no selection/sidebar
change triggers a `reload()`/re-parse. The obvious "I/O blocks the UI thread" theory
is not supported by the code. — **Confidence:** low

**To confirm:** Does the lag occur when the app is idle (no agent run in flight),
or only while a run is streaming into the dock? Profile with Instruments (Time
Profiler / SwiftUI Cause & Effect): if the main-thread hotspot is in
`ProjectStackContent`/`ProjectCard` body+layout and scales with project/task count
→ most-likely cause; if it is in `displayedRows`/smart-view recomputation →
alternative #1; if invalidations are tied to `PlanAgent` mutations during a run →
alternative #2.

## How
- [x] 👁 Step 1: Confirm the Diagnosis — run the app and profile navigation with Instruments (Time Profiler + SwiftUI "Cause & Effect"/view-body-update tracking). With the "All projects" stack visible, switch sidebar entries and select rows both at idle AND while an agent run streams, and record where the main-thread time goes (card/row body+layout vs. `displayedRows`/smart-view recompute vs. `PlanAgent`-driven invalidations). This confirms which candidate cause dominates before any fix. (requires user observation; the result selects which of Steps 2–4 are needed)
- [ ] Step 2: Cut the per-card row build cost — in `Sources/Plans/ProjectCard.swift` (~L434-435, L555-560), avoid eagerly constructing/laying out every task row on each render. Prefer narrowing the rendered rows or giving rows stable identity so unchanged cards are not rebuilt; only if measurement (Step 1) shows row count is the driver AND the #096 caveat is respected, consider a lazy container. Do NOT introduce `GeometryReader`/preference-key self-measurement.
- [x] Step 3: Reduce `BrowserWindow.body` redundant work — memoize or cache the O(projects × tasks) derivations (`displayedRows`/`stackProjects`, `visibleSmartViews` + `smartViewRow` counts) so a navigation state change does not recompute them from scratch, and ensure the `.onChange` hooks (~L148, L159, L166) do not recompute `displayedRows` a second time per transition. Follow the equality-gated `publishProjects`/#066 pattern in `PlansStore.swift` — only invalidate/recompute on a real change.
- [ ] Step 4: Narrow observation scope so navigation state and streaming-run mutations do not invalidate the whole content stack — isolate the subviews that actually read `runner.runningSnapshots`/`captureMigrations`/`heldCaptureIDs` and the selection state, so a sidebar switch or a stream event does not rebuild `ProjectStackView`. Apply only the subset of Steps 2–4 that Step 1 identified as load-bearing.
- [x] Step 4b (added during execution, approved by the user): Cut the cost of laying out the whole plan body when a plan is selected, in `Sources/Plans/PlanDetailView.swift`, keeping scrolling, text selection and column resizing working (#096).
- [ ] 👁 Step 5: Re-profile to verify the main-thread hotspot on the navigation path is gone (or materially reduced) under the same idle and streaming conditions as Step 1, and confirm no #096-style layout loop was reintroduced (app does not hang; split-view column resizes cleanly).

## Verification
- Reproduce the original lag first (per Step 1), then confirm navigation —
  switching sidebar entries and selecting plan rows on the "All projects" stack —
  feels responsive both at idle and while an agent run streams, with a user base of
  many projects/tasks.
- Instruments shows the main-thread cost on the navigation path (card/row
  body+layout and/or `displayedRows`/smart-view recompute) materially reduced
  versus the Step 1 baseline.
- No #096 regression: the browser window does not hang and the split-view content
  column resizes cleanly; no `GeometryReader`/preference-key self-measurement was
  introduced into `ProjectStackView`.
- `swift test` passes with no regressions.

## Impact Scope

### Files to Modify
- [ ] `Sources/Plans/ProjectCard.swift` — reduce eager per-card row construction; stable row identity (Step 2)
- [ ] `Sources/Plans/BrowserWindow.swift` — memoize O(projects × tasks) derivations; de-duplicate `.onChange` recompute; narrow observation scope (Steps 3–4)
- [ ] `Sources/Plans/ProjectStackView.swift` — only if Step 1 shows the stack container itself is a driver; MUST respect the #096 non-measuring constraint (Steps 2/4)

- [ ] `Sources/Plans/PlanDetailView.swift` — plan body layout cost on selection (Step 4b, added during execution)
- [x] `Sources/Plans/PlansStore.swift` — cached Completed list (Step 3)

### Related Files (may need updates)
- `Sources/Plans/PlansStore.swift` — source of the equality-gated publish / `parseCache` pattern to mirror; may gain a cached derivation if a view input is hoisted here
- `Sources/Plans/TaskListView.swift` — existing `LazyVStack` precedent to cross-check against (and to keep consistent if row-identity changes)
- `Sources/Plans/TaskRunner.swift` / `Sources/Plans/PlanAgent.swift` — the computed `runningSnapshots`/`captureMigrations`/`heldCaptureIDs` whose observation scope may need narrowing (Step 4)

### Endpoints/UI Affected
- Surface B browser window navigation — sidebar entry switching and plan-row selection (the laggy interactions)
- Surface B "All projects" card stack (`ProjectStackView`) rendering — primary suspected hotspot
- Tests: `Tests/PlansTests/` — add/adjust coverage for any extracted/memoized derivation that is pure and unit-testable

## Assumptions

### Initial (from elaboration)
- Captured autonomously; the original description is terse. Assumed "navigation"
  refers to moving around the browser window (Surface B) — switching sidebar
  entries (Status smart views, Favourites, Projects/All projects) and selecting
  rows that drive the plan-detail column — rather than menu-bar glance navigation.
- Assumed "something blocking it" points to main-thread blocking: synchronous work
  on the UI thread (e.g. parsing/registry reads, store refresh/polling, or layout)
  stalling SwiftUI navigation transitions, rather than a network stall.
- These are provisional assumptions to be confirmed during elaboration.
- [high] Root cause is SwiftUI view-tree construction cost on the navigation path,
  NOT synchronous I/O. **Why:** research confirmed parsing is off-main and
  change-gated (`reloadAsync`, #066 `parseCache`), git throttled/off-main, markdown
  cached (`PreparedMarkdownCache`), and no selection/sidebar change triggers a
  re-parse — so the original "something blocking it = I/O on the UI thread"
  assumption is downgraded and struck through in the Diagnosis.
- [high] Primary suspect is the eager, non-lazy "All projects" card stack and its
  non-lazy per-card rows, since that is the default view and the only structural
  main-thread cost on the navigation path that scales with projects × tasks.
  **Why:** `ProjectStackView.swift:240-245` and `ProjectCard.swift:434-435,555-560`
  are explicitly non-lazy (the header comment assumes a small project count), and
  `BrowserWindow.body` rebuilds the whole content column on each invalidation.
- [low] Scoped the fix as a confirm-then-optimize sequence (profile first, then
  apply only the subset of Steps 2–4 the profile implicates) rather than
  committing up front to a single structural change. **Why:** research returned
  three plausible compounding causes (eager construction, redundant derivations,
  observable fan-out) and could not profile the running app, so the discriminating
  observation must drive which fix lands.
- [low] Deliberately did NOT prescribe switching `ProjectStackView` to a
  `LazyVStack` as the fix, despite `TaskListView` using one. **Why:** the #096
  layout-loop history makes lazy-stack height estimation and any self-measurement a
  known app-hang hazard inside the split-view column; the header comment forbids it,
  so a lazy switch is gated behind Step 1's measurement and the explicit no-measure
  constraint rather than assumed safe.
- [low] Did NOT add a `**Build:**` route. **Why:** this is a performance/correctness
  bug in existing SwiftUI/AppKit views, not the construction of a `design-system/`
  component, and this project has no `design-system/` directory.

### Discovered during execution
- [high] The dominant cause is the sidebar's Completed lens, not eager card rows.
  Each `BrowserWindow.body` evaluation calls `rows(in:matching: .completed)` twice
  (`visibleSmartViews`, then `smartViewRow`'s count), and each call date-parses and
  sorts every completed task only to test emptiness or count. **Why:** a sample of the
  installed app showed it as the largest main-thread cost; in a scratch benchmark at
  the real scale (22 live projects, 19 active, 2,765 completed) it cost about 165 ms
  per call, about 335 ms per navigation, on an M1 Pro.
- [high] A second cause, not in the Diagnosis: selecting a plan lays out its whole body
  in the detail column, about 270-540 ms more, growing with plan length and barely
  cheaper on a revisit. **Why:** benchmark timings with the Completed-lens cost removed.
- [high] A third cause applies only when the manual card order is off:
  `sortByStaleness` builds ISO date formatters inside its comparator, about 90 ms per
  call and about 355 ms per navigation. **Why:** benchmark with manual order on vs. off.
- [high] The Diagnosis's primary cause (eager card rows) is not supported at this scale,
  and streamed text lines did not re-evaluate `BrowserWindow.body`. **Why:** with the
  other costs removed, deselecting a plan with all 22 cards on screen took about
  100-125 ms in total; 20 streamed lines caused zero sidebar or card evaluations.
- [low] Benchmarked an instrumented scratch copy of the source against renamed copies of
  the plan files, in an off-screen window, instead of launching a second app. **Why:** a
  second instance would share preferences and plan files and could start syncs or runs.
  Absolute times in the user's visible window may differ; user confirmation is pending.
- [high] Sidebar counts use one matching rule shared with `rows(in:matching:)`, and a
  test checks they agree for every smart view. **Why:** two separate filters could drift
  apart and show a count that differs from the list.
- [low] The sorted Completed list is cached on `PlansStore` and cleared whenever `projects`
  is assigned, including git-only changes. **Why:** it reuses the existing equality-gated
  publish, so it cannot go stale, and an extra re-sort is cheap once dates are remembered.
- [low] Parsed plan timestamps are remembered by raw string for the life of the app, rather
  than replacing `DateFormatter` with a hand-written parser. **Why:** it keeps the order
  exactly as it was; the cost is one slow parse the first time Completed is opened, and a
  system time-zone change does not re-date remembered stamps until relaunch.
- [high] The plan body is one `LazyVStack` of small rows (heading, step, block, single list
  item), not a lazy stack of whole sections. **Why:** with only sections lazy, one 35 KB
  section still cost about 355-375 ms to select; with rows it costs about 120-155 ms, close
  to the roughly 115 ms floor for a tiny plan.
- [low] Accepted that the scroll bar is approximate until rows have been seen: total height is
  SwiftUI's estimate, so the thumb can change size and a jump to the end can take a second
  nudge. **Why:** exact heights need the full layout being removed, or self-measurement (#096).
- [low] Accepted that selected text is deselected once it scrolls well out of view, so copying
  after scrolling away copies nothing; before, the selection survived. **Why:** a lazy stack
  discards off-screen rows, and no cheap way to keep them was found. Selection was already
  limited to one paragraph or list item at a time. Needs the user's agreement in Step 5.
- [low] A section heading with nothing under it now has 12 pt less space below it.
  **Why:** the old gap came from an empty body view; reproducing it was not worth a special row.

## Changes
- Step 1 (diagnosis, no code changed): a 15 s idle capture of the installed app while
  navigating showed the main thread 70% busy: completed-plans sort 46.4%, text
  measuring/layout 28.2%, drawing 19.0%. This is the baseline for Step 5.
- Step 3 (`BrowserWindow.swift`, `PlansStore.swift`; comment only in `RunOutcomeLog.swift`):
  sidebar counts no longer sort or parse dates (synthetic benchmark at the same scale:
  320 ms to 0.27 ms per render); the Completed list is sorted once per data change; the
  recency sort parses each date once (120 ms to 2.4 ms). Four tests added. The first
  Completed view after launch still costs about 160 ms.
- Step 4b (`PlanDetailView.swift`): the plan body is now one `LazyVStack` of small rows
  (heading, step, block or list item) instead of whole sections. First selection, off-screen
  with synthetic plans: typical 224 to 128 ms, large 303 to 136 ms, very long 772 to 158 ms;
  short plans are not faster (117 to 130 ms). Three tests added. Side effects: selected text
  is lost once it scrolls well out of view, and the scroll bar size is approximate.
- Steps 2 and 4 not done: measurements did not support them.

## Notes
_Additional context_
