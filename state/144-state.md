# Execution State: Task #144

**Task:** All Navigation Is Laggy. Something Blocking It
**Branch:** fix/144-all-navigation-is-laggy-something
**Started:** 2026-12-22T20:38:26Z

## Segments
- Segment 1 (step 1, observation): complete
- Segment 2 (step 3, sidebar/derivation cost): complete
- Segment 3 (plan body layout in PlanDetailView.swift; scope approved by user): complete
- Segment 4 (step 5, observation): awaiting user observation in a new build

## Completed Steps
- Step 1: diagnosis confirmed by benchmark and by a user-run idle capture
- Step 3: sidebar counts no longer sort; Completed list cached on PlansStore; lastSeen parsed once per sort
- Step 4b: plan body split into small lazy rows

## Key Decisions
- Segment 1 measured (scratch benchmark at real data scale, 2,765 completed plans): sorting all completed plans for sidebar counts costs ~335 ms per navigation; plan body layout on selection adds ~270-540 ms.
- Evidence does not support Step 2 (card rows). Step 3 is supported but narrower: count without sorting. Step 4 not needed for streaming.

## Deviations
- Evidence points at `Sources/Plans/PlanDetailView.swift`, which is outside Impact Scope (user approved adding it).
- Side effect of Step 4b: selected text is lost once it scrolls well out of view. Needs user agreement.

## Observations
- Step 1: ✓ User ran a 15 s idle capture (branch: fix/144-all-navigation-is-laggy-something @ 84dd4eb): main thread 70% busy; completed-plans sort 46.4%, text layout 28.2%, drawing 19.0%, everything else under 4% each. Streaming capture not run by the user.

## Test Status
Segment 2: BrowserWindowTests, PlansStoreTests, BrowserViewModelStatusCountsTests: 292 tests, 0 failures (full suite not run)
Segment 3: PlanDetailViewTests 115 passed, MarkdownBlockRendererTests 20 passed; AgentDockTests 1 of 31 failed (testBlockedOrBackloggedGetNoChips), MarkdownPreparerTests 1 of 14 failed (testPrepareDetectsSchemelessURL). Executor reports both also fail on a clean copy of the last commit.
