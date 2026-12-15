# Interrupting Elaboration With A Follow-Up Reverts To Read-Only

**ID:** 140
**Created:** 2026-12-09T00:00
**Type:** bug
**Status:** completed
**Completed:** 2026-12-15T00:00
**Branch:** fix/140-interrupting-elaboration-reverts-to-read

## What
After interupting elaboration with a follow-up, it reverted to read-only. I should be able to get things back on track and complete elaboration

![pasted image](file:///Users/matt/Library/Application%20Support/Plans/attachments/0C401CCE-5C22-41B3-9E32-91D7B77685C5.png)

## Why
Improves reliability of the held-conversation flow: interrupting a running
elaboration with a follow-up is a core, encouraged interaction (type while the
agent works → the message goes into the live session, interrupting its turn),
but today it can strand the plan with no way to resume or finish the
elaboration — the dock drops its Continue / Elaborate controls and only offers
"New conversation", which discards the in-flight work. The user must be able to
send a follow-up mid-elaborate and still get the elaboration back on track.

## How Summary
After interrupting an elaborate (action-posture) turn with a follow-up that is
delivered as a discuss turn, the plan's `PlanAgent.hold` can end up `nil`, so
`AgentDock.conversationButtons` takes its `hold == nil` branch and renders only
"New conversation" (the "read-only" symptom). The fix lives in the pure hold
transitions in `PlanAgent.swift` (and their callers' inputs), not in the view
layer: ensure that an interrupted resumable action (`elaborate`, and by the same
logic `execute` / `review` / `complete`) establishes/retains an `.elaborate`
hold even across the follow-up discuss turn, including the window where the
action turn was interrupted before its session id had arrived. Drive the whole
mid-turn-interrupt → discuss-turn-completes round trip in a test and assert both
`hold.mode == .elaborate` and that `conversationButtons` includes
`.continueRun(.elaborate)`.

**Files of note:**
- `Sources/Plans/PlanAgent.swift` — `holdAfterSessionTurn` (409), `nextHold`
  (382), `holdAfterDiscussTurn` (518), `endSessionTurn` (430),
  `endSessionDiscussTurn` (460); the pure hold matrix where the hold is set,
  kept, re-pointed, or (the bug) dropped.
- `Sources/Plans/AgentDock.swift` — `conversationButtons` (169, the `hold == nil`
  branch at 176 that yields the read-only footer) and `dockFooterMode` (94); the
  pure render of hold + status. No view-layer special-casing goes here.
- `Sources/Plans/TaskRunner.swift` — `send` (1409), `sessionTurnEnded` (1943),
  `drainQueuedSend` (1987), `interruptOrStop` (2020); orchestration that sequences
  the action-turn interrupt and the delivered discuss turn.
- `Tests/PlansTests/PlanAgentTests.swift` — hold-matrix unit tests (notably
  `testInterruptedSessionTurnWithoutSessionIDKeepsCurrent` :746 and
  `testInterruptedDiscussSessionWithoutHoldDoesNotHold` :757, which lock in the
  current "no hold" behavior and must be revisited).
- `Tests/PlansTests/TaskRunnerTests.swift` — `testSendMidTurnInterruptsThenDeliversOnTurnEnd`
  (3692), which stops at the interrupt and never completes the discuss turn; extend
  (or add alongside) an `.elaborate` end-to-end variant.

## Diagnosis

**Most likely:** The interrupted elaborate action turn leaves `PlanAgent.hold`
`nil` when it is interrupted before its session id has arrived, and the follow-up
discuss turn then never establishes a hold either — so the dock permanently shows
no Continue/Elaborate controls. (`Sources/Plans/PlanAgent.swift:411-412` →
`:419`)
**Evidence:** `holdAfterSessionTurn` returns `current` (unchanged) when
`turn.sessionID` is empty (`PlanAgent.swift:411-412`); if the elaborate turn is
interrupted that early, `endSessionTurn` sets no hold. The delivered discuss turn
then runs `endSessionDiscussTurn`, which forces `posture → .discuss`
(`PlanAgent.swift:471`) and calls `holdAfterSessionTurn`; with no existing hold
to continue, the interrupted branch hits the guard at `PlanAgent.swift:419`
(`turn.mode != .discuss`) and returns `current` (still `nil`). The unit tests
`testInterruptedSessionTurnWithoutSessionIDKeepsCurrent` (`PlanAgentTests.swift:746`)
and `testInterruptedDiscussSessionWithoutHoldDoesNotHold` (`PlanAgentTests.swift:757`)
pin exactly these two "no hold" outcomes. A `nil` hold makes
`AgentDock.conversationButtons` return `[.newConversation]`
(`AgentDock.swift:176`) — the read-only footer.
**Confidence:** medium-high

**Alternative:** The hold is set with `mode == .elaborate` but the Elaborate chip
is still withheld because the plan's status after the interrupt makes
`canElaborate` / `canReElaborate` / `canReElaborateReview` all false, so only
`Continue` shows (a partial read-only specific to the elaboration goal).
(`Sources/Plans/AgentDock.swift:178-182`) — **Confidence:** low

**Alternative:** The discuss turn's `SessionTurnEnd` snapshot misreads
`posture` / `sessionID` / `resume` so the clean-`action`-clears-hold branch
(`PlanAgent.swift:422`) fires and clears an otherwise-valid hold. — **Confidence:** low

**To confirm:** Reproduce the exact one-step scenario on an `.elaborate` plan and
read `agent.hold` (and `hold.mode`) immediately after BOTH `sessionTurnEnded`
calls — once sending the follow-up within the first moment (before the session id
lands) and once after the elaborate turn has been streaming a while. A `nil` hold
only in the early case confirms the most-likely cause; a `nil` hold in both points
at the discuss-turn snapshot (third candidate).

## How
- [x] Step 1: Add a failing unit test in `Tests/PlansTests/PlanAgentTests.swift`
      that drives the full sequence on an `.elaborate` session — start an elaborate
      action turn, interrupt it with a follow-up delivered as a discuss turn, complete
      that discuss turn — and asserts `agent.hold?.mode == .elaborate` afterward.
      Cover BOTH timings: the follow-up arriving before the elaborate turn's session
      id, and after. This test reproduces the Diagnosis and is agent-verifiable
      (`swift test`), so it is untagged.
- [x] Step 2: Add a failing `AgentDock` test asserting that with that restored
      `.elaborate` hold and an elaboratable status,
      `AgentDock.conversationButtons(...)` includes `.continueRun(.elaborate)` (and
      the Elaborate chip where status permits) — not just `[.newConversation]`.
- [x] Step 3: Fix the hold transition in `Sources/Plans/PlanAgent.swift` so an
      interrupted resumable action establishes/retains its mode hold across the
      follow-up discuss turn, including the no-session-id-yet window. Prefer adjusting
      the pure `holdAfterSessionTurn` (and, if needed, the inputs
      `endSessionTurn` / `endSessionDiscussTurn` feed it) over any ad-hoc `hold =`
      mutation, keeping the matrix unit-testable. Do NOT persist session ids and do
      NOT special-case the view layer.
- [x] Step 4: Audit the sibling resumable actions (`execute`, `review`, `complete`)
      for the same mid-turn-interrupt-then-discuss gap and bring them under the fix /
      tests; the hold machinery is shared, so the same stranding applies.
- [x] Step 5: Re-examine the two tests that lock in the current "no hold" outcomes
      (`testInterruptedSessionTurnWithoutSessionIDKeepsCurrent`,
      `testInterruptedDiscussSessionWithoutHoldDoesNotHold`). Where the old behavior
      is now the bug, update the assertions; where the scenario is genuinely distinct
      from this one, leave it and document why in `## Changes`.
- [x] Step 6: Run `swift test` and confirm the whole suite is green, including the
      new tests from Steps 1–2 and any revised assertions from Step 5.

## Verification
- `swift test` passes, including the new tests:
  - After interrupting an elaborate turn with a follow-up (delivered as a discuss
    turn) and completing that turn, `agent.hold?.mode == .elaborate` for both the
    before-session-id and after-session-id timings.
  - `AgentDock.conversationButtons` returns a list containing
    `.continueRun(.elaborate)` (not `[.newConversation]`) for that restored hold on
    an elaboratable status.
- Manual check in the running app (`./build.sh`): start Elaborate on a plan, send a
  follow-up while it is working, let the follow-up turn finish, and confirm the dock
  footer still offers **Continue** (and **Elaborate** where status allows) so the
  elaboration can be driven to completion — rather than only **New conversation**.
- No regression in existing held-conversation behavior: the other hold-matrix tests
  still pass, and the fix adds no view-layer measurement (keeps `AgentDock` a pure
  render of hold + status).

## Impact Scope

### Files to Modify
- [x] `Sources/Plans/PlanAgent.swift` — adjust the pure hold transition(s) so an
      interrupted resumable action's mode hold survives the follow-up discuss turn
      (incl. the no-session-id-yet window).
- [x] `Tests/PlansTests/PlanAgentTests.swift` — add the end-to-end
      interrupt→discuss→complete hold test(s); revise the two "no hold" assertions
      where they now encode the bug.
- [ ] `Tests/PlansTests/TaskRunnerTests.swift` — add/extend an `.elaborate`
      mid-turn-interrupt variant that completes the delivered discuss turn.
      (NOT modified — the round trip is covered more directly at the pure
      hold-matrix level in `PlanAgentTests.swift` plus the `AgentDock` render
      test; see Deviation in ## Changes.)

### Related Files (may need updates)
- `Sources/Plans/AgentDock.swift` — add the `conversationButtons` assertion test;
  only touch the view/pure-derivation if the fix requires it (it should not).
- `Sources/Plans/TaskRunner.swift` — only if the fix must change what
  `endSessionTurn` / `endSessionDiscussTurn` are fed (orchestration), not the hold
  rule itself.
- `Sources/Plans/PlanDetailView.swift` — `canElaborate` family, only if the
  low-confidence status-gating alternative turns out to contribute.

### UI Affected
- Agent dock footer / conversation-buttons row (`AgentDock.conversationButtons`) —
  Continue + Elaborate chips reappear after a mid-elaborate follow-up, instead of a
  read-only "New conversation"-only footer.

## Assumptions

### Initial (from elaboration)
- [high] This is a hold-transition bug in `PlanAgent.swift`, not a view-layer bug.
  **Why:** `AgentDock.conversationButtons` is a pure function of `hold` + status
  (`AgentDock.swift:169-199`), and its `hold == nil` branch (`:176`) exactly
  produces the reported "read-only" footer; the only driver of `hold` is the pure
  transition matrix (`holdAfterSessionTurn`/`nextHold`/`holdAfterDiscussTurn`), and
  CLAUDE.md directs fixes to live in those pure functions, not the view.
- [high] "Reverted to read-only" means the dock footer lost its Continue/Elaborate
  resume controls (showing at most "New conversation"), i.e. `hold` became `nil`.
  **Why:** that is the only code path that removes those controls while leaving the
  composer present (`conversationButtons` :175-176), and it matches the report
  "could not get things back on track / complete elaboration". Recorded as the
  working interpretation since no interactive clarification was possible; the pasted
  screenshot (not machine-readable here) is expected to corroborate it.
- [low] The most likely trigger is interrupting the elaborate turn before its
  session id has arrived (the no-session-id window), per candidate cause #1.
  **Why:** research found `holdAfterSessionTurn` returns `current` on empty
  `sessionID` (`PlanAgent.swift:411-412`) and the discuss turn then can't establish
  a hold (`:419`); but research could not statically guarantee a nil hold in the
  clean happy path, so Step 1 deliberately tests BOTH timings rather than assuming
  only the early one, and the To-confirm observation discriminates them during
  execution.
- [low] The fix should extend to the sibling resumable actions (`execute`,
  `review`, `complete`), not just `elaborate`. **Why:** the hold machinery is shared
  across all resumable actions (CLAUDE.md §Held conversation), so the same stranding
  plausibly applies; chosen to prevent a one-off `elaborate`-only patch, but the
  source description only names elaboration, so this is a scope judgement worth
  review (Step 4 is explicitly an audit, gated on finding the same gap).
- [low] No `**Build:**` route is proposed. **Why:** this is a Swift bug fix in the
  hold state machine; there is no `design-system/` directory and no component/section
  build involved.

### Discovered during execution
- [high] Candidate cause #1 confirmed: the bug is ONLY the no-session-id-yet
  timing. The after-session-id test
  (`testMidElaborateFollowUpAfterSessionIDKeepsElaborateHold`) passed before any
  fix (the interrupted action turn already set the `.elaborate` hold via
  `endSessionTurn`), while the before-session-id test
  (`testMidElaborateFollowUpBeforeSessionIDKeepsElaborateHold`) failed with a
  `nil` hold. **Why:** matches the Diagnosis "most likely" exactly — discriminated
  by running both timings as the To-confirm step directed.
- [low] Placed the fix in the pure `holdAfterSessionTurn`'s clean-turn branch:
  when `current == nil` and a clean (non-failed) follow-up turn carries a launch
  `mode` that is a resumable action (`mode != .discuss && mode.usesTaskID`),
  establish that mode's hold from the turn's session id. **Why:** the follow-up
  discuss turn is the first place the stranded action's session id becomes
  known; the launch `mode` (preserved by `endSessionDiscussTurn`, which only
  rewrites posture→discuss) is the only signal distinguishing an
  action-launched session from a pure `.discuss` session. Chose this over
  mutating `hold` in `endSessionDiscussTurn` to keep the matrix pure/testable.
- [low] The fix is already mode-agnostic across resumable actions
  (`elaborate`/`execute`/`review`/`complete`), so the sibling-action gap named
  in Step 4 is covered by the same one-line rule. **Why:** the hold machinery is
  shared; gating on `mode.usesTaskID` naturally includes all of them. This made
  the pre-existing `testDiscussAndApplyTurnsLeaveTheHold` `current: nil` case
  (which used the default `.execute` launch mode) now expect an `.execute` hold —
  updated that assertion and added a pure-`.discuss`-launch case proving a
  discussion-only session still never holds. Step 5 (later segment) should
  confirm this reading of that test.
- [high] Step 4 audit confirmed: `execute` / `review` / `complete` are all
  covered by the segment-1 mode-agnostic rule WITHOUT any further change to the
  pure function. **Why:** `RunMode.usesTaskID` (TaskRunner.swift:363-370) is
  true for `.execute`, `.elaborate`, `.reElaborate`, `.reElaborateReview`,
  `.review`, `.complete`, `.delete`, `.backlog`, `.restore`; the recovery branch
  in `holdAfterSessionTurn` (PlanAgent.swift:431) gates on
  `turn.mode != .discuss && turn.mode.usesTaskID`, and both `endSessionTurn` and
  `endSessionDiscussTurn` route every mode through this same function. The
  interrupted-turn branch (`nextHold`-style) and the `holdAfterDiscussTurn`
  re-point rule are likewise mode-agnostic. No sibling mode escapes the rule, so
  no fix extension was needed. Added
  `testMidExecuteFollowUpBeforeSessionIDKeepsExecuteHold` as living proof of the
  `.execute` sibling across the before-session-id interrupt→discuss→complete
  shape.
- [high] Step 5 decision: BOTH protected tests
  (`testInterruptedSessionTurnWithoutSessionIDKeepsCurrent`,
  `testInterruptedDiscussSessionWithoutHoldDoesNotHold`) are left UNCHANGED —
  their scenarios are genuinely distinct from the #140 bug. **Why:** the first
  exercises the function's top guard (nil / empty `sessionID` → return
  `current`), which fires BEFORE the #140 recovery branch; with no session id
  there is literally nothing to hold, so nil is still correct (the #140 recovery
  only fires once the follow-up turn CARRIES an id). The second is a
  pure-`.discuss`-launched session (`turn.mode == .discuss`), which the recovery
  branch explicitly excludes (mirroring `nextHold`), so it correctly still never
  holds. Segment 1's `testDiscussAndApplyTurnsLeaveTheHold` change is consistent
  with this reading and confirmed correct.

## Changes

### Fix (Step 3)
- `Sources/Plans/PlanAgent.swift` — `holdAfterSessionTurn`: added a clean-turn
  branch so that when there is no current hold (`current == nil`) and the
  follow-up turn's launch `mode` is a resumable action
  (`mode != .discuss && mode.usesTaskID`), the hold for that mode is established
  from the turn's session id. This recovers the hold that was stranded when the
  resumable action turn was interrupted before its session id had arrived. The
  rule is mode-agnostic, so it covers `elaborate`, `execute`, `review`, and
  `complete`. No session ids are persisted; `AgentDock` is untouched (the
  read-only footer was a downstream symptom of the nil hold, not a view bug).

### Tests (Steps 1–2)
- `Tests/PlansTests/PlanAgentTests.swift` — added
  `testMidElaborateFollowUpBeforeSessionIDKeepsElaborateHold` (the RED repro: nil
  hold before the fix) and `testMidElaborateFollowUpAfterSessionIDKeepsElaborateHold`
  (the after-session-id timing, already green pre-fix); both assert
  `agent.hold?.mode == .elaborate` after the interrupt→discuss→complete round trip.
- `Tests/PlansTests/AgentDockTests.swift` — added
  `testMidElaborateFollowUpRestoresContinueAndElaborate`, driving the before-session-id
  flow through a real `PlanAgent` and asserting
  `AgentDock.conversationButtons(...)` contains `.continueRun(.elaborate)` and
  `.elaborate` (not `[.newConversation]`) on an elaboratable status.

### Test revised (overlaps Step 5, confirmed there)
- `Tests/PlansTests/PlanAgentTests.swift` — `testDiscussAndApplyTurnsLeaveTheHold`
  (not one of the protected 746/757 pair): its `current: nil` / `.execute`-launch
  case encoded the sibling-execute form of this bug; updated to expect the
  `.execute` hold, and added a pure-`.discuss`-launch case proving a
  discussion-only session still never holds.

### Sibling-action audit (Step 4)
- AUDIT CONCLUSION: `execute` / `review` / `complete` are already covered by the
  segment-1 mode-agnostic rule — no fix extension required. `RunMode.usesTaskID`
  (`TaskRunner.swift:363`) is true for all resumable actions, and the recovery
  branch in `holdAfterSessionTurn` (`PlanAgent.swift:431`) gates on
  `turn.mode != .discuss && turn.mode.usesTaskID`. `endSessionTurn` and
  `endSessionDiscussTurn` both route every mode through `holdAfterSessionTurn`;
  the interrupted-turn branch and `holdAfterDiscussTurn` re-point rule are
  likewise mode-agnostic. No sibling mode bypasses the rule.
- `Tests/PlansTests/PlanAgentTests.swift` — added
  `testMidExecuteFollowUpBeforeSessionIDKeepsExecuteHold`: the same
  interrupt→discuss→complete sequence as the `.elaborate` before-session-id test
  but on `.execute`, asserting `agent.hold?.mode == .execute` and `id == "s-exec"`.
  Proves the sibling action recovers its hold across the no-session-id window.

### Protected-test review (Step 5)
- `testInterruptedSessionTurnWithoutSessionIDKeepsCurrent` (`:746`) — LEFT
  UNCHANGED. Distinct scenario: it exercises the function's top guard (nil /
  empty `sessionID` → return `current`), which fires BEFORE the #140 recovery
  branch. With no session id there is nothing to hold, so nil remains correct;
  the #140 recovery only fires once the follow-up turn carries a non-empty id.
- `testInterruptedDiscussSessionWithoutHoldDoesNotHold` (`:757`) — LEFT
  UNCHANGED. Distinct scenario: a pure-`.discuss`-launched session
  (`turn.mode == .discuss`), which the recovery branch explicitly excludes
  (mirroring `nextHold`). A discussion-only session correctly still never holds.
- Confirmed segment 1's `testDiscussAndApplyTurnsLeaveTheHold` update is correct
  and consistent with the above reading (its `current: nil` / `.execute`-launch
  case now expecting an `.execute` hold is the sibling of the recovered-hold rule;
  its added pure-`.discuss` case matches the second protected test's logic).

### Deviation — TaskRunnerTests.swift not modified
- The plan's Impact Scope suggested adding an `.elaborate` mid-turn-interrupt
  variant to `Tests/PlansTests/TaskRunnerTests.swift`. This was intentionally not
  done: the interrupt→follow-up-discuss→complete round trip is driven directly and
  deterministically at the pure hold-matrix level in `PlanAgentTests.swift` (both
  timings + the `.execute` sibling) plus the `AgentDock` render test. That exercises
  the exact bug (the nil-hold transition) and its user-visible symptom (the
  conversation-buttons footer) without the orchestration flakiness a `TaskRunner`
  end-to-end test would add. The plan explicitly allowed "add alongside", and the
  chosen coverage satisfies every Verification criterion.

### Full-suite verification (Step 6)
- `swift test` full run: 1139 tests executed. Task-140-related tests (the three
  `#140` hold tests, the `AgentDock` restore test, and the new `.execute` sibling
  test) all PASS. Orchestrator independently re-ran all 7 task-140 tests → 0
  failures, and independently reproduced the pre-existing
  `testBlockedOrBackloggedGetNoChips` failure on the stashed baseline, confirming
  the no-regression verdict below.
- Pre-existing failures (9 assertion failures across 7 test cases), PROVEN
  unrelated to task #140: `AgentDockTests/testBlockedOrBackloggedGetNoChips`, and
  the `TaskRunnerTests` `PlanDetailView.can*` predicate family —
  `testCanWorkGating`, `testCanElaborateGating`, `testCanReElaborateGating`,
  `testCanExecutePendingGating`, `testCanExecuteReviewGating`,
  `testCanReElaborateReviewGating`. Evidence: with the fix stashed on clean
  baseline 7491df1 (`git stash` → `swift test` → `git stash pop`), the EXACT same
  9 failures occur; the fix adds zero new failures. These are pure
  `PlanDetailView` availability predicates (likely time/date-dependent) with no
  relation to the `PlanAgent` hold machinery this task touches — out of scope for
  #140, not fixed here.

## Notes
_Additional context_
