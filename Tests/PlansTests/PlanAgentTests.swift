import XCTest
@testable import Plans

/// Tests for `PlanAgent` — the single per-plan agent (#117). It owns one
/// exclusive gate (idle | working | needsInput), one unified transcript of
/// segments (runs and discuss turns), and session lineage. The turn logic is
/// delegated to an owned `DiscussionThread`, so the first third of this file
/// ports `DiscussionThreadTests`' turn-model/event-folding cases to prove the
/// absorbed behaviour stays covered through the agent's surface.
@MainActor
final class PlanAgentTests: XCTestCase {

    // MARK: - Gate: pure canStart / busyReason

    func testCanStartWhenIdle() {
        XCTAssertTrue(PlanAgent.canStart(state: .idle))
    }

    func testCannotStartWhileWorking() {
        XCTAssertFalse(PlanAgent.canStart(state: .working(.execute)))
        XCTAssertFalse(PlanAgent.canStart(state: .working(.discuss)))
    }

    func testCannotStartWhileNeedsInput() {
        XCTAssertFalse(PlanAgent.canStart(state: .needsInput))
    }

    func testBusyReasonIsNilWhenIdle() {
        XCTAssertNil(PlanAgent.busyReason(state: .idle))
    }

    func testBusyReasonUsesActivityVerbWhileWorking() {
        let reason = PlanAgent.busyReason(state: .working(.execute))
        XCTAssertNotNil(reason)
        XCTAssertTrue(reason!.contains(RunMode.execute.activityVerb))
    }

    func testBusyReasonForDiscussUsesActivityVerb() {
        let reason = PlanAgent.busyReason(state: .working(.discuss))
        XCTAssertTrue(reason!.contains(RunMode.discuss.activityVerb))
    }

    func testBusyReasonWhenNeedsInputNamesAnswer() {
        let reason = PlanAgent.busyReason(state: .needsInput)
        XCTAssertNotNil(reason)
    }

    /// #128 review: the working reason points at the persistent composer, not
    /// at a header Stop button alone.
    func testBusyReasonWhileWorkingMentionsSendingAMessage() {
        XCTAssertEqual(PlanAgent.busyReason(state: .working(.execute)),
                       "Agent is \(RunMode.execute.activityVerb) — send a message or Stop to interrupt")
    }

    // MARK: - Send-to-interrupt (#128 review)

    func testSendLaunchesNowWhenIdle() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .idle, hasLiveRun: false,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false),
                       .launchNow)
    }

    func testSendInterruptsALiveRunWhileWorkingOrParked() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.execute), hasLiveRun: true,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false),
                       .interruptRunThenLaunch)
        XCTAssertEqual(PlanAgent.sendDisposition(state: .needsInput, hasLiveRun: true,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false),
                       .interruptRunThenLaunch)
    }

    func testSendCancelsALiveDiscussTurn() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.discuss), hasLiveRun: false,
                                                 hasLiveDiscussTurn: true, hasQueuedSend: false),
                       .cancelTurnThenLaunch)
    }

    /// Busy with nothing to interrupt (an inconsistent gate) or a send already
    /// queued behind an interrupt: refuse rather than drop or double-launch.
    func testSendRefusedWhenNothingToInterruptOrAlreadyQueued() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.execute), hasLiveRun: false,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false),
                       .refused)
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.discuss), hasLiveRun: false,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false),
                       .refused)
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.execute), hasLiveRun: true,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: true),
                       .refused)
    }

    func testQueuedSendIsTakenOnce() {
        let agent = PlanAgent()
        agent.queueSend(PlanAgent.QueuedSend(question: "why?", apply: true,
                                             projectPath: "/p", taskID: "7"))
        XCTAssertEqual(agent.queuedSend?.question, "why?")
        let taken = agent.takeQueuedSend()
        XCTAssertEqual(taken?.question, "why?")
        XCTAssertEqual(taken?.apply, true)
        XCTAssertNil(agent.queuedSend)
        XCTAssertNil(agent.takeQueuedSend())
    }

    // MARK: - Gate matrix on a live agent

    func testNewAgentIsIdleAndEmpty() {
        let agent = PlanAgent()
        XCTAssertEqual(agent.state, .idle)
        XCTAssertTrue(agent.transcript.isEmpty)
        XCTAssertTrue(agent.canStartNow)
    }

    /// Execute refuses discuss/apply and any second run while working.
    func testWorkingExecuteRefusesEverything() {
        let agent = PlanAgent()
        agent.enterWorkingForTesting(.execute)
        XCTAssertFalse(agent.canStartNow)
        XCTAssertFalse(agent.beginRunSegment(TaskRun(taskID: "7", mode: .elaborate)))
        XCTAssertFalse(agent.beginDiscussTurn(question: "why?", apply: false) != nil)
        XCTAssertFalse(agent.beginDiscussTurn(question: "fix it", apply: true) != nil)
    }

    /// A discuss/apply turn refuses a run (and a second discuss) while working.
    /// A fresh discuss turn returns `nil` (no session to resume) on SUCCESS, so
    /// acceptance is read from the gate state, not the return value.
    func testWorkingDiscussRefusesRuns() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        XCTAssertEqual(agent.state, .working(.discuss))
        XCTAssertFalse(agent.beginRunSegment(TaskRun(taskID: "7", mode: .execute)))
        XCTAssertFalse(agent.canStartNow)
        XCTAssertEqual(agent.transcript.count, 1, "a refused second turn is not appended")
    }

    /// review/complete `needsInput` refuses everything.
    func testNeedsInputRefusesEverything() {
        let agent = PlanAgent()
        agent.enterNeedsInputForTesting()
        XCTAssertFalse(agent.canStartNow)
        XCTAssertFalse(agent.beginRunSegment(TaskRun(taskID: "7", mode: .execute)))
        XCTAssertNil(agent.beginDiscussTurn(question: "q", apply: false))
    }

    func testBeginRunSegmentAppendsSegmentAndWorks() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute)
        XCTAssertTrue(agent.beginRunSegment(run))
        XCTAssertEqual(agent.state, .working(.execute))
        XCTAssertEqual(agent.transcript.count, 1)
        if case let .run(segmentRun) = agent.transcript[0] {
            XCTAssertTrue(segmentRun === run)
        } else {
            XCTFail("expected a run segment")
        }
    }

    /// A run that finishes returns the agent to idle and leaves its segment in
    /// the transcript until the NEXT run prunes it.
    func testFinishedRunReturnsToIdleAndKeepsSegment() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute)
        _ = agent.beginRunSegment(run)
        agent.completeRunSegment(run)
        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.transcript.count, 1)
        XCTAssertTrue(agent.canStartNow)
    }

    /// Starting a NEW run after a prior run finished prunes the finished run
    /// (#121): the transcript holds exactly the new `.run` segment, not a stack.
    func testBeginningNewRunPrunesPriorFinishedRun() {
        let agent = PlanAgent()
        let first = TaskRun(taskID: "7", mode: .elaborate)
        _ = agent.beginRunSegment(first)
        agent.completeRunSegment(first)

        let second = TaskRun(taskID: "7", mode: .execute)
        XCTAssertTrue(agent.beginRunSegment(second))
        XCTAssertEqual(agent.transcript.count, 1, "prior finished run is pruned")
        guard case let .run(segmentRun) = agent.transcript[0] else {
            return XCTFail("expected the new run segment")
        }
        XCTAssertTrue(segmentRun === second, "only the new run remains")
    }

    /// Pruning finished runs on a new run leaves discuss `.turn` segments from
    /// the current conversation untouched (#121): they persist until "New
    /// conversation", orthogonal to the run view.
    func testBeginningNewRunPreservesTurnSegments() {
        let agent = PlanAgent()
        // A completed discuss turn, then a finished run.
        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        agent.applyDiscussEvent(.reply(text: "because", sessionID: "s1"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.completeDiscussTurn(error: nil)
        let first = TaskRun(taskID: "7", mode: .elaborate)
        _ = agent.beginRunSegment(first)
        agent.completeRunSegment(first)

        let second = TaskRun(taskID: "7", mode: .execute)
        XCTAssertTrue(agent.beginRunSegment(second))

        // The turn survives; exactly one run remains (the new one).
        let turns = agent.transcript.filter { if case .turn = $0 { return true }; return false }
        let runs = agent.transcript.filter { if case .run = $0 { return true }; return false }
        XCTAssertEqual(turns.count, 1, "discuss turn persists through run pruning")
        XCTAssertEqual(runs.count, 1, "only the new run remains")
    }

    // MARK: - Discuss turns via the owned thread (segment ported from DiscussionThreadTests)

    func testBeginDiscussTurnAppendsPendingTurnAndWorks() {
        let agent = PlanAgent()
        let resume = agent.beginDiscussTurn(question: "Why this approach?", apply: false)
        XCTAssertNil(resume)
        XCTAssertEqual(agent.state, .working(.discuss))
        XCTAssertEqual(agent.transcript.count, 1)
        guard case let .turn(turn) = agent.transcript[0] else {
            return XCTFail("expected a turn segment")
        }
        XCTAssertEqual(turn.question, "Why this approach?")
        XCTAssertTrue(turn.isPending)
    }

    func testDiscussTurnFoldsEventsAndReturnsToIdle() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "q", apply: false)
        agent.applyDiscussEvent(.activity(tool: "Read", detail: "plan.md"))
        agent.applyDiscussEvent(.session(id: "s1"))
        agent.applyDiscussEvent(.reply(text: "Because **reasons**.", sessionID: "s2"))
        agent.applyDiscussEvent(.done(costUsd: 0.1, turns: 1, stopReason: "end_turn"))
        guard case let .turn(turn) = agent.transcript.last else {
            return XCTFail("expected a turn segment")
        }
        XCTAssertEqual(turn.reply, "Because **reasons**.")
        XCTAssertFalse(turn.isPending)
        agent.completeDiscussTurn(error: nil)
        XCTAssertEqual(agent.state, .idle)
    }

    func testDiscussSecondTurnResumesSession() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "q1", apply: false)
        agent.applyDiscussEvent(.reply(text: "a", sessionID: "sess-1"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.completeDiscussTurn(error: nil)
        let resume = agent.beginDiscussTurn(question: "q2", apply: false)
        XCTAssertEqual(resume, "sess-1")
    }

    func testCompleteDiscussTurnRecordsRunErrorOnlyWhenTurnHasNone() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "q", apply: false)
        agent.completeDiscussTurn(error: "Bundled work-task script (run-task.js) not found.")
        guard case let .turn(turn) = agent.transcript.last else {
            return XCTFail("expected a turn segment")
        }
        XCTAssertEqual(turn.error, "Bundled work-task script (run-task.js) not found.")
        XCTAssertFalse(turn.isPending)
    }

    func testCancelDiscussTurnKeepsHistoryAndSessionAndIdles() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "q1", apply: false)
        agent.applyDiscussEvent(.reply(text: "a1", sessionID: "s1"))
        agent.applyDiscussEvent(.done(costUsd: 0.1, turns: 1, stopReason: "end_turn"))
        agent.completeDiscussTurn(error: nil)
        _ = agent.beginDiscussTurn(question: "q2", apply: false)
        agent.cancelDiscussTurn()
        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.transcript.count, 2)
        guard case let .turn(turn) = agent.transcript.last else {
            return XCTFail("expected a turn segment")
        }
        XCTAssertTrue(turn.isCancelled)
        XCTAssertEqual(agent.beginDiscussTurn(question: "q3", apply: false), "s1")
    }

    // MARK: - Lineage

    /// After a run in `cwd`, a composer in the SAME cwd resumes that run's
    /// session; a different cwd starts fresh and carries the prior reply as
    /// context.
    func testLineageResumesWhenSameCwd() {
        let agent = PlanAgent()
        agent.recordLineage(sessionID: "run-sess", cwd: "/proj", summary: "did the thing")
        XCTAssertEqual(agent.resumeSession(forCwd: "/proj"), "run-sess")
        XCTAssertNil(agent.contextForFreshTurn(cwd: "/proj"))
    }

    func testLineageStartsFreshWithContextWhenDifferentCwd() {
        let agent = PlanAgent()
        agent.recordLineage(sessionID: "run-sess", cwd: "/worktree", summary: "did the thing")
        XCTAssertNil(agent.resumeSession(forCwd: "/proj"))
        XCTAssertEqual(agent.contextForFreshTurn(cwd: "/proj"), "did the thing")
    }

    func testLineageNoSessionCarriesContext() {
        let agent = PlanAgent()
        agent.recordLineage(sessionID: nil, cwd: "/proj", summary: "summary")
        XCTAssertNil(agent.resumeSession(forCwd: "/proj"))
        XCTAssertEqual(agent.contextForFreshTurn(cwd: "/proj"), "summary")
    }

    // MARK: - Reset ("New conversation")

    func testResetClearsTranscriptAndLineageWhenIdle() {
        let agent = PlanAgent()
        _ = agent.beginDiscussTurn(question: "q", apply: false)
        agent.applyDiscussEvent(.reply(text: "a", sessionID: "s1"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.completeDiscussTurn(error: nil)
        agent.recordLineage(sessionID: "s1", cwd: "/proj", summary: "x")
        XCTAssertTrue(agent.reset())
        XCTAssertTrue(agent.transcript.isEmpty)
        XCTAssertNil(agent.resumeSession(forCwd: "/proj"))
        XCTAssertEqual(agent.state, .idle)
    }

    func testResetRefusedWhileWorking() {
        let agent = PlanAgent()
        _ = agent.beginRunSegment(TaskRun(taskID: "7", mode: .execute))
        XCTAssertFalse(agent.reset())
        XCTAssertEqual(agent.transcript.count, 1)
    }

    // MARK: - needsInput wiring from a run segment's pending question

    func testRunSegmentWithPendingQuestionEntersNeedsInput() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .review)
        _ = agent.beginRunSegment(run)
        run.ingestForTesting(#"{"kind":"question","toolUseId":"t1","questions":[{"question":"Approve?","header":"h","options":[{"label":"Yes"}]}]}"# + "\n")
        agent.syncStateFromRun(run)
        XCTAssertEqual(agent.state, .needsInput)
        run.ingestForTesting(#"{"kind":"reply","text":"done","sessionId":"s"}"# + "\n")
        agent.completeRunSegment(run)
        XCTAssertEqual(agent.state, .idle)
    }

    // MARK: - #128: session hold (interrupt-and-discuss)

    private func ended(_ mode: RunMode = .execute, session: String? = "s-run",
                       cwd: String? = "/proj", stopped: Bool = false,
                       parked: Bool = false, failed: Bool = false,
                       resumedFrom: String? = nil,
                       summary: String? = "partial") -> PlanAgent.EndedRun {
        PlanAgent.EndedRun(mode: mode, sessionID: session, cwd: cwd,
                           wasStopped: stopped, endedWhileParked: parked,
                           failed: failed, resumedFrom: resumedFrom, summary: summary)
    }

    private let held = PlanAgent.SessionHold(id: "s-held", cwd: "/proj",
                                             mode: .execute, summary: "earlier")

    func testStoppedRunInProjectRootSetsHold() {
        let next = PlanAgent.nextHold(current: nil, endedRun: ended(stopped: true),
                                      projectRoot: "/proj")
        XCTAssertEqual(next, PlanAgent.SessionHold(id: "s-run", cwd: "/proj",
                                                   mode: .execute, summary: "partial"))
    }

    func testRunAbandonedWhileParkedSetsHold() {
        let next = PlanAgent.nextHold(current: nil,
                                      endedRun: ended(.complete, parked: true),
                                      projectRoot: "/proj")
        XCTAssertEqual(next?.id, "s-run")
        XCTAssertEqual(next?.mode, .complete)
    }

    func testStoppedRunWithoutSessionDoesNotSetHold() {
        XCTAssertNil(PlanAgent.nextHold(current: nil, endedRun: ended(session: nil, stopped: true),
                                        projectRoot: "/proj"))
        XCTAssertNil(PlanAgent.nextHold(current: nil, endedRun: ended(session: "", stopped: true),
                                        projectRoot: "/proj"))
    }

    func testStoppedRunInAnotherDirectoryDoesNotSetHold() {
        XCTAssertNil(PlanAgent.nextHold(current: nil,
                                        endedRun: ended(cwd: "/elsewhere", stopped: true),
                                        projectRoot: "/proj"))
    }

    /// A kept review runs in the kept worktree (cwd unknown to the root), so a
    /// stop never sets — and never disturbs — the hold.
    func testKeptReviewNeverSetsHoldAndLeavesItIntact() {
        let kept = ended(.review, cwd: nil, stopped: true)
        XCTAssertNil(PlanAgent.nextHold(current: nil, endedRun: kept, projectRoot: "/proj"))
        XCTAssertEqual(PlanAgent.nextHold(current: held, endedRun: kept, projectRoot: "/proj"), held)
        let keptClean = ended(.review, cwd: nil)
        XCTAssertEqual(PlanAgent.nextHold(current: held, endedRun: keptClean, projectRoot: "/proj"), held)
    }

    func testCleanFinishLaunchedFromHoldClearsIt() {
        XCTAssertNil(PlanAgent.nextHold(current: held,
                                        endedRun: ended(resumedFrom: "s-held"),
                                        projectRoot: "/proj"))
    }

    func testFailedRunKeepsHold() {
        XCTAssertEqual(PlanAgent.nextHold(current: held,
                                          endedRun: ended(failed: true, resumedFrom: "s-held"),
                                          projectRoot: "/proj"), held)
    }

    /// Stopping a run launched from the hold keeps a hold — re-pointed at the
    /// latest session/mode so the next Continue resumes the newest context.
    func testStoppedAgainKeepsHoldOnLatestSession() {
        let next = PlanAgent.nextHold(current: held,
                                      endedRun: ended(.elaborate, session: "s-held",
                                                      stopped: true, resumedFrom: "s-held"),
                                      projectRoot: "/proj")
        XCTAssertEqual(next?.id, "s-held")
        XCTAssertEqual(next?.mode, .elaborate)
    }

    func testStoppedAgainBeforeSessionReportedKeepsHold() {
        XCTAssertEqual(PlanAgent.nextHold(current: held,
                                          endedRun: ended(session: nil, stopped: true,
                                                          resumedFrom: "s-held"),
                                          projectRoot: "/proj"), held)
    }

    func testCleanRunWithoutHoldLeavesNil() {
        XCTAssertNil(PlanAgent.nextHold(current: nil, endedRun: ended(), projectRoot: "/proj"))
    }

    /// A clean run that was NOT launched from the hold (a fresh run) leaves it.
    func testCleanRunNotFromHoldLeavesHold() {
        XCTAssertEqual(PlanAgent.nextHold(current: held, endedRun: ended(), projectRoot: "/proj"), held)
    }

    func testCaptureAndDiscussModesNeverSetHold() {
        for mode in [RunMode.capture, .captureElaborate, .executeYolo, .discuss] {
            XCTAssertNil(PlanAgent.nextHold(current: nil, endedRun: ended(mode, stopped: true),
                                            projectRoot: "/proj"), "\(mode)")
        }
    }

    /// The live wiring: a stopped run completing its segment sets the agent's
    /// hold; discuss turns keep it.
    func testCompleteRunSegmentMaintainsHoldAndDiscussKeepsIt() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute)
        _ = agent.beginRunSegment(run)
        run.markRunningForTesting(projectPath: "/proj")
        run.ingestForTesting(#"{"kind":"session","sessionId":"s-live"}"# + "\n")
        run.stop()
        agent.completeRunSegment(run, projectRoot: "/proj")
        XCTAssertEqual(agent.hold?.id, "s-live")
        XCTAssertEqual(agent.hold?.mode, .execute)

        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        agent.applyDiscussEvent(.reply(text: "because", sessionID: "s-live"))
        agent.completeDiscussTurn(error: nil, cwd: "/proj")
        XCTAssertEqual(agent.hold?.id, "s-live", "discuss turns keep the hold")
    }

    func testCleanRunSegmentDoesNotSetHold() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute)
        _ = agent.beginRunSegment(run)
        run.markRunningForTesting(projectPath: "/proj")
        run.ingestForTesting(#"{"kind":"session","sessionId":"s-live"}"# + "\n")
        run.processExitedForTesting(status: 0)
        run.streamClosedForTesting()
        agent.completeRunSegment(run, projectRoot: "/proj")
        XCTAssertNil(agent.hold)
        XCTAssertEqual(agent.lastSession?.id, "s-live", "#118 lineage unchanged")
    }

    func testCloseConversationClearsEverythingIncludingHold() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        _ = agent.beginDiscussTurn(question: "q", apply: false)
        agent.applyDiscussEvent(.reply(text: "a", sessionID: "s-held"))
        agent.completeDiscussTurn(error: nil, cwd: "/proj")
        XCTAssertTrue(agent.closeConversation())
        XCTAssertNil(agent.hold)
        XCTAssertNil(agent.lastSession)
        XCTAssertTrue(agent.transcript.isEmpty)
        XCTAssertTrue(agent.thread.turns.isEmpty)
    }

    func testCloseConversationRefusedWhileWorking() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        agent.enterWorkingForTesting(.discuss)
        XCTAssertFalse(agent.closeConversation())
        XCTAssertEqual(agent.hold, held)
    }

    /// "New conversation" (`reset`) is not Close conversation: the hold survives.
    func testResetKeepsHold() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        XCTAssertTrue(agent.reset())
        XCTAssertEqual(agent.hold, held)
    }

    func testHeldResumeOnlyInSameDirectory() {
        let agent = PlanAgent()
        XCTAssertNil(agent.heldResume(forCwd: "/proj"))
        agent.setHoldForTesting(held)
        XCTAssertEqual(agent.heldResume(forCwd: "/proj"), "s-held")
        XCTAssertNil(agent.heldResume(forCwd: "/other"))
    }

    // MARK: - Held discuss turns (#128 Step 5)

    /// A discuss turn resumes the HELD session in its directory, preferring it
    /// over the #118 lineage session.
    func testDiscussResumePrefersHoldOverLineage() {
        let agent = PlanAgent()
        agent.recordLineage(sessionID: "s-lineage", cwd: "/proj", summary: nil)
        XCTAssertEqual(agent.discussResume(forCwd: "/proj"), "s-lineage")
        agent.setHoldForTesting(held)
        XCTAssertEqual(agent.discussResume(forCwd: "/proj"), "s-held")
        XCTAssertNil(agent.freshTurnContext(cwd: "/proj"),
                     "a resumed held session needs no extra context")
    }

    /// The pure hold rule for a finished discuss turn: a turn that resumed the
    /// hold and reported a (possibly new) session re-points the hold at it so
    /// Continue carries the discussion; anything else keeps the hold as it was.
    func testHoldAfterDiscussTurn() {
        XCTAssertNil(PlanAgent.holdAfterDiscussTurn(current: nil, resumedFrom: "x",
                                                    sessionID: "y", failed: false))
        XCTAssertEqual(PlanAgent.holdAfterDiscussTurn(current: held, resumedFrom: "s-held",
                                                      sessionID: "s-new", failed: false)?.id,
                       "s-new")
        XCTAssertEqual(PlanAgent.holdAfterDiscussTurn(current: held, resumedFrom: "s-held",
                                                      sessionID: "s-new", failed: false)?.mode,
                       .execute, "the interrupted mode is preserved")
        XCTAssertEqual(PlanAgent.holdAfterDiscussTurn(current: held, resumedFrom: "s-held",
                                                      sessionID: "s-new", failed: true), held)
        XCTAssertEqual(PlanAgent.holdAfterDiscussTurn(current: held, resumedFrom: "other",
                                                      sessionID: "s-new", failed: false), held)
        XCTAssertEqual(PlanAgent.holdAfterDiscussTurn(current: held, resumedFrom: "s-held",
                                                      sessionID: nil, failed: false), held)
    }

    func testHeldDiscussTurnRepointsHoldAtItsSession() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        agent.applyDiscussEvent(.reply(text: "because", sessionID: "s-forked"))
        agent.completeDiscussTurn(error: nil, cwd: "/proj", resumedFrom: "s-held")
        XCTAssertEqual(agent.hold?.id, "s-forked")
        XCTAssertEqual(agent.hold?.mode, .execute)
    }

    /// A run interrupted before it reported any session sets no hold, so a fresh
    /// turn carries its summary framed as the interrupted <mode> run.
    func testFreshTurnContextNamesInterruptedRun() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute)
        _ = agent.beginRunSegment(run)
        run.markRunningForTesting(projectPath: "/proj")
        run.ingestForTesting(#"{"kind":"text","chunk":"halfway there"}"# + "\n")
        run.stop()
        agent.completeRunSegment(run, projectRoot: "/proj")
        XCTAssertNil(agent.hold)
        let context = agent.freshTurnContext(cwd: "/proj")
        XCTAssertEqual(context?.summary, "halfway there")
        XCTAssertEqual(context?.source, .interruptedRun(.execute))
    }

    /// A kept review (session not resumable here) frames its summary as a review.
    func testFreshTurnContextForReviewLineage() {
        let agent = PlanAgent()
        agent.recordLineage(sessionID: "s", cwd: "/worktree", summary: "LGTM", mode: .review)
        XCTAssertEqual(agent.freshTurnContext(cwd: "/proj")?.source, .review)
        XCTAssertEqual(agent.freshTurnContext(cwd: "/proj")?.summary, "LGTM")
    }
}
