# Interrupting Elaboration With A Follow-Up Reverts To Read-Only

**ID:** 140
**Created:** 2026-12-09T00:00
**Type:** bug
**Status:** in-progress
**Branch:** fix/140-interrupting-elaboration-reverts-to-read
**Worktree:** /Users/matt/Work/Open Source/plans-desktop/.worktrees/140-interrupting-elaboration-reverts-to-read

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
- [ ] Step 1: Add a failing unit test in `Tests/PlansTests/PlanAgentTests.swift`
      that drives the full sequence on an `.elaborate` session — start an elaborate
      action turn, interrupt it with a follow-up delivered as a discuss turn, complete
      that discuss turn — and asserts `agent.hold?.mode == .elaborate` afterward.
      Cover BOTH timings: the follow-up arriving before the elaborate turn's session
      id, and after. This test reproduces the Diagnosis and is agent-verifiable
      (`swift test`), so it is untagged.
- [ ] Step 2: Add a failing `AgentDock` test asserting that with that restored
      `.elaborate` hold and an elaboratable status,
      `AgentDock.conversationButtons(...)` includes `.continueRun(.elaborate)` (and
      the Elaborate chip where status permits) — not just `[.newConversation]`.
- [ ] Step 3: Fix the hold transition in `Sources/Plans/PlanAgent.swift` so an
      interrupted resumable action establishes/retains its mode hold across the
      follow-up discuss turn, including the no-session-id-yet window. Prefer adjusting
      the pure `holdAfterSessionTurn` (and, if needed, the inputs
      `endSessionTurn` / `endSessionDiscussTurn` feed it) over any ad-hoc `hold =`
      mutation, keeping the matrix unit-testable. Do NOT persist session ids and do
      NOT special-case the view layer.
- [ ] Step 4: Audit the sibling resumable actions (`execute`, `review`, `complete`)
      for the same mid-turn-interrupt-then-discuss gap and bring them under the fix /
      tests; the hold machinery is shared, so the same stranding applies.
- [ ] Step 5: Re-examine the two tests that lock in the current "no hold" outcomes
      (`testInterruptedSessionTurnWithoutSessionIDKeepsCurrent`,
      `testInterruptedDiscussSessionWithoutHoldDoesNotHold`). Where the old behavior
      is now the bug, update the assertions; where the scenario is genuinely distinct
      from this one, leave it and document why in `## Changes`.
- [ ] Step 6: Run `swift test` and confirm the whole suite is green, including the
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
- [ ] `Sources/Plans/PlanAgent.swift` — adjust the pure hold transition(s) so an
      interrupted resumable action's mode hold survives the follow-up discuss turn
      (incl. the no-session-id-yet window).
- [ ] `Tests/PlansTests/PlanAgentTests.swift` — add the end-to-end
      interrupt→discuss→complete hold test(s); revise the two "no hold" assertions
      where they now encode the bug.
- [ ] `Tests/PlansTests/TaskRunnerTests.swift` — add/extend an `.elaborate`
      mid-turn-interrupt variant that completes the delivered discuss turn.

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
_To be filled during execution_

## Changes
_To be filled during execution_

## Notes
_Additional context_
