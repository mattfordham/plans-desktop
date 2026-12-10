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

    // MARK: - #129: live session (persistent streaming-input runner)

    /// With no live session every existing disposition is unchanged (the new
    /// inputs default to false).
    func testSendDispositionWithoutSessionIsUnchanged() {
        for (state, run, turn, queued) in [(PlanAgent.AgentState.idle, false, false, false),
                                           (.working(.execute), true, false, false),
                                           (.needsInput, true, false, false),
                                           (.working(.discuss), false, true, false),
                                           (.working(.execute), true, false, true)] {
            XCTAssertEqual(
                PlanAgent.sendDisposition(state: state, hasLiveRun: run, hasLiveDiscussTurn: turn,
                                          hasQueuedSend: queued, hasLiveSession: false,
                                          sessionTurnActive: false),
                PlanAgent.sendDisposition(state: state, hasLiveRun: run, hasLiveDiscussTurn: turn,
                                          hasQueuedSend: queued))
        }
    }

    /// An idle live session takes the message directly over stdin.
    func testSendDeliversToAnIdleLiveSession() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .idle, hasLiveRun: false,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: false,
                                                 hasLiveSession: true, sessionTurnActive: false),
                       .deliverToSession)
    }

    /// A session turn in flight (working or parked on a question) is
    /// interrupted; the message waits for that turn's end. A live session takes
    /// precedence over the fire-and-forget interrupt/cancel paths.
    func testSendInterruptsAnActiveSessionTurn() {
        for state in [PlanAgent.AgentState.working(.execute), .working(.discuss), .needsInput] {
            XCTAssertEqual(PlanAgent.sendDisposition(state: state, hasLiveRun: true,
                                                     hasLiveDiscussTurn: true, hasQueuedSend: false,
                                                     hasLiveSession: true, sessionTurnActive: true),
                           .interruptSessionThenDeliver, "\(state)")
        }
    }

    /// A message already queued behind a session interrupt refuses a second.
    func testSendRefusedWhenASessionSendIsAlreadyQueued() {
        XCTAssertEqual(PlanAgent.sendDisposition(state: .working(.execute), hasLiveRun: true,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: true,
                                                 hasLiveSession: true, sessionTurnActive: true),
                       .refused)
        XCTAssertEqual(PlanAgent.sendDisposition(state: .idle, hasLiveRun: false,
                                                 hasLiveDiscussTurn: false, hasQueuedSend: true,
                                                 hasLiveSession: true, sessionTurnActive: false),
                       .refused)
    }

    func testAdoptAndDropLiveSession() {
        let agent = PlanAgent()
        XCTAssertNil(agent.liveSession)
        let run = TaskRun(taskID: "7", mode: .execute, session: true)
        agent.adoptLiveSession(run)
        XCTAssertTrue(agent.liveSession === run)
        XCTAssertTrue(agent.dropLiveSession() === run)
        XCTAssertNil(agent.liveSession)
        XCTAssertNil(agent.dropLiveSession())
    }

    private let questionJSON = #"{"kind":"question","toolUseId":"tu-1","questions":[{"question":"Which?","header":"h","options":[{"label":"A"}]}]}"# + "\n"

    /// `pendingQuestionRun` resolves whichever of the current run, the live
    /// session, or the discuss run is parked on a question.
    func testPendingQuestionRunResolvesTheParkedRun() {
        let agent = PlanAgent()
        XCTAssertNil(agent.pendingQuestionRun)

        let current = TaskRun(taskID: "7", mode: .execute)
        agent.adoptRunForTesting(current)
        XCTAssertNil(agent.pendingQuestionRun, "no run is parked")

        let session = TaskRun(taskID: "7", mode: .execute, session: true)
        agent.adoptLiveSession(session)
        session.ingestForTesting(questionJSON)
        XCTAssertTrue(agent.pendingQuestionRun === session)

        let discuss = TaskRun(taskID: "7", mode: .discuss)
        agent.thread.activeRun = discuss
        discuss.ingestForTesting(questionJSON)
        XCTAssertTrue(agent.pendingQuestionRun === session, "current, then session, then discuss")

        _ = agent.dropLiveSession()
        XCTAssertTrue(agent.pendingQuestionRun === discuss)

        current.ingestForTesting(questionJSON)
        XCTAssertTrue(agent.pendingQuestionRun === current)
    }

    /// A discuss turn that parks on `AskUserQuestion` moves the agent to
    /// `needsInput`; answering returns it to `working(.discuss)`.
    func testDiscussQuestionEntersNeedsInputAndAnswerResumesWorking() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .discuss, session: true)
        run.makeStandardInputForTesting()
        _ = agent.beginDiscussTurn(question: "which approach?", apply: false)
        agent.thread.activeRun = run
        run.ingestForTesting(questionJSON)
        agent.applyDiscussEvent(.question(toolUseId: "tu-1",
                                          questions: run.pendingQuestion?.questions ?? []))
        XCTAssertEqual(agent.state, .needsInput)
        XCTAssertFalse(agent.canStartNow)
        guard case let .turn(turn) = agent.transcript.last else {
            return XCTFail("expected the turn segment")
        }
        XCTAssertTrue(turn.isPending, "the question doesn't end the turn")
        XCTAssertNil(turn.error)

        run.answer(toolUseId: "tu-1", answers: ["Which?": "A"])
        agent.syncStateFromRun(run)
        XCTAssertEqual(agent.state, .working(.discuss))

        agent.applyDiscussEvent(.reply(text: "went with A", sessionID: "s1"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.completeDiscussTurn(error: nil)
        XCTAssertEqual(agent.state, .idle)
    }

    // MARK: holdAfterSessionTurn

    private func turnEnd(_ mode: RunMode = .execute, posture: SessionPosture = .action,
                         session: String? = "s-held", cwd: String? = "/proj",
                         interrupted: Bool = false, failed: Bool = false,
                         resumedFrom: String? = nil,
                         summary: String? = "partial") -> PlanAgent.SessionTurnEnd {
        PlanAgent.SessionTurnEnd(mode: mode, posture: posture, sessionID: session, cwd: cwd,
                                 interrupted: interrupted, failed: failed,
                                 resumedFrom: resumedFrom, summary: summary)
    }

    func testInterruptedSessionTurnHoldsItsSession() {
        XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
            current: nil, turn: turnEnd(session: "s-1", interrupted: true), projectRoot: "/proj"),
            PlanAgent.SessionHold(id: "s-1", cwd: "/proj", mode: .execute, summary: "partial"))
    }

    /// Interrupting a follow-up turn of the held session keeps the hold on the
    /// same session (and its interrupted mode), refreshing the summary.
    func testInterruptedFollowUpTurnKeepsTheHoldsMode() {
        let next = PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(.execute, posture: .discuss, interrupted: true,
                                         summary: "later"),
            projectRoot: "/proj")
        XCTAssertEqual(next, PlanAgent.SessionHold(id: "s-held", cwd: "/proj",
                                                   mode: .execute, summary: "later"))
    }

    /// A held session resumed into a new process that reports a forked id
    /// re-points the hold.
    func testInterruptedResumedSessionRepointsHold() {
        let next = PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(session: "s-fork", interrupted: true, resumedFrom: "s-held"),
            projectRoot: "/proj")
        XCTAssertEqual(next?.id, "s-fork")
        XCTAssertEqual(next?.mode, .execute)
    }

    func testInterruptedSessionTurnOutsideProjectRootDoesNotHold() {
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: nil, turn: turnEnd(cwd: "/worktree", interrupted: true), projectRoot: "/proj"))
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: nil, turn: turnEnd(cwd: nil, interrupted: true), projectRoot: "/proj"))
        XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(cwd: "/worktree", interrupted: true), projectRoot: "/proj"),
            held)
    }

    func testInterruptedSessionTurnWithoutSessionIDKeepsCurrent() {
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: nil, turn: turnEnd(session: nil, interrupted: true), projectRoot: "/proj"))
        XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(session: "", interrupted: true), projectRoot: "/proj"),
            held)
    }

    /// A discuss-launched session interrupted with nothing held sets no hold
    /// (mirrors `nextHold`: discuss/capture modes never hold); the live
    /// session itself stays available for follow-ups.
    func testInterruptedDiscussSessionWithoutHoldDoesNotHold() {
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: nil, turn: turnEnd(.discuss, posture: .discuss, interrupted: true),
            projectRoot: "/proj"))
    }

    func testCleanActionTurnClearsTheHold() {
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(posture: .action), projectRoot: "/proj"))
        XCTAssertNil(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(session: "s-fork", resumedFrom: "s-held"), projectRoot: "/proj"))
    }

    func testCleanActionTurnOfAnotherSessionLeavesTheHold() {
        XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(session: "s-other"), projectRoot: "/proj"), held)
    }

    func testDiscussAndApplyTurnsLeaveTheHold() {
        for posture in [SessionPosture.discuss, .apply] {
            XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
                current: held, turn: turnEnd(posture: posture), projectRoot: "/proj"), held)
            // #140: with nothing held, a clean follow-up turn of a session
            // LAUNCHED as a resumable action (`turnEnd` defaults to `.execute`)
            // establishes that action's mode hold, so an interrupted action
            // whose id only arrived on the follow-up can still be resumed.
            XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
                current: nil, turn: turnEnd(posture: posture), projectRoot: "/proj"),
                PlanAgent.SessionHold(id: "s-held", cwd: "/proj", mode: .execute,
                                      summary: "partial"))
            // A session launched purely to discuss still never holds.
            XCTAssertNil(PlanAgent.holdAfterSessionTurn(
                current: nil, turn: turnEnd(.discuss, posture: posture), projectRoot: "/proj"))
        }
    }

    func testFailedActionTurnKeepsTheHold() {
        XCTAssertEqual(PlanAgent.holdAfterSessionTurn(
            current: held, turn: turnEnd(failed: true), projectRoot: "/proj"), held)
    }

    /// Snapshot of a live session run's last turn.
    func testSessionTurnEndSnapshotsARun() {
        let run = TaskRun(taskID: "7", mode: .execute, resume: "s-held", session: true)
        run.markRunningForTesting(projectPath: "/proj")
        run.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"session","sessionId":"s-held"}"# + "\n"
            + #"{"kind":"text","chunk":"halfway"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":2,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        XCTAssertEqual(PlanAgent.SessionTurnEnd(run), turnEnd(
            .execute, posture: .action, session: "s-held", cwd: "/proj", interrupted: true,
            failed: false, resumedFrom: "s-held", summary: "halfway"))
    }

    /// `endSessionTurn` applies the hold rule and lineage, and idles the gate
    /// while the session process stays alive.
    func testEndSessionTurnHoldsInterruptedTurnAndIdles() {
        let agent = PlanAgent()
        let run = TaskRun(taskID: "7", mode: .execute, session: true)
        XCTAssertTrue(agent.beginRunSegment(run))
        run.markRunningForTesting(projectPath: "/proj")
        run.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"session","sessionId":"s-1"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":2,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        agent.endSessionTurn(run, projectRoot: "/proj")
        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.hold?.id, "s-1")
        XCTAssertEqual(agent.hold?.mode, .execute)
        XCTAssertEqual(agent.lastSession?.interrupted, true)
        XCTAssertEqual(agent.lastSession?.id, "s-1")
        XCTAssertTrue(run.isRunning, "the agent never stops the process")
    }

    // MARK: - #129 Step 6: live-session turn bookkeeping

    private func sessionRun(_ mode: RunMode = .execute, apply: Bool = false) -> TaskRun {
        let run = TaskRun(taskID: "7", mode: mode, apply: apply, session: true)
        run.markRunningForTesting(projectPath: "/proj")
        run.makeStandardInputForTesting()
        return run
    }

    /// A discuss/apply-posture turn inside an action-launched session reads as
    /// `working(.discuss)`, not the launch mode; an action turn reads the mode.
    func testSyncStateFromRunUsesDiscussForDiscussPostureSessionTurns() {
        let agent = PlanAgent()
        let run = sessionRun()
        agent.enterWorkingForTesting(.discuss)
        run.send(text: "why?", posture: .discuss)
        run.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n")
        // The first queued posture was the launch's `action`; drain it.
        run.ingestForTesting(#"{"kind":"turn","state":"idle"}"# + "\n"
            + #"{"kind":"turn","state":"running"}"# + "\n")
        XCTAssertEqual(run.turnPosture, .discuss)
        agent.syncStateFromRun(run)
        XCTAssertEqual(agent.state, .working(.discuss))

        let action = sessionRun()
        action.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n")
        agent.syncStateFromRun(action)
        XCTAssertEqual(agent.state, .working(.execute))
    }

    /// Releasing a session turn drops the run from `currentRun` (so it no
    /// longer reads as a task run) but keeps its log segment in the transcript.
    func testReleaseSessionTurnKeepsTheSegment() {
        let agent = PlanAgent()
        let run = sessionRun()
        XCTAssertTrue(agent.beginRunSegment(run))
        agent.releaseSessionTurn(run)
        XCTAssertNil(agent.currentRun)
        XCTAssertEqual(agent.transcript.count, 1)

        let discuss = sessionRun(.discuss)
        agent.thread.activeRun = discuss
        agent.releaseSessionTurn(discuss)
        XCTAssertNil(agent.thread.activeRun)
    }

    /// Re-beginning a live session's run (Continue) moves its single segment to
    /// the end of the transcript rather than duplicating it, and other idle
    /// session segments are pruned like finished runs.
    func testBeginRunSegmentReappendsALiveSessionRunOnce() {
        let agent = PlanAgent()
        let run = sessionRun()
        XCTAssertTrue(agent.beginRunSegment(run))
        agent.releaseSessionTurn(run)
        agent.enterWorkingForTesting(.discuss)
        _ = agent.thread.beginTurn(question: "q")
        agent.completeDiscussTurn(error: nil)
        XCTAssertTrue(agent.beginRunSegment(run))
        let runSegments = agent.transcript.filter {
            if case .run = $0 { return true }
            return false
        }
        XCTAssertEqual(runSegments.count, 1)
        guard case let .run(last)? = agent.transcript.last else { return XCTFail("run last") }
        XCTAssertTrue(last === run)
        XCTAssertEqual(agent.state, .working(.execute))
    }

    /// A clean discuss turn inside a live session completes the thread turn,
    /// records lineage, keeps the hold, releases the run and idles the gate.
    func testEndSessionDiscussTurnCompletesTheTurn() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        let run = sessionRun()
        run.ingestForTesting(#"{"kind":"session","sessionId":"s-held"}"# + "\n")
        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        agent.thread.activeRun = run
        agent.applyDiscussEvent(.reply(text: "because", sessionID: "s-held"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.endSessionDiscussTurn(run, projectRoot: "/proj", interrupted: false)
        XCTAssertEqual(agent.state, .idle)
        XCTAssertNil(agent.thread.activeRun)
        XCTAssertEqual(agent.thread.turns.last?.reply, "because")
        XCTAssertFalse(agent.thread.turns.last?.isPending ?? true)
        XCTAssertFalse(agent.thread.turns.last?.isCancelled ?? true)
        XCTAssertEqual(agent.hold, held)
        XCTAssertEqual(agent.lastSession?.id, "s-held")
    }

    /// An interrupted discuss turn reads as cancelled (even after its `done`
    /// arrived) and keeps the conversation.
    func testEndSessionDiscussTurnInterruptedMarksCancelled() {
        let agent = PlanAgent()
        let run = sessionRun(.discuss)
        _ = agent.beginDiscussTurn(question: "why?", apply: false)
        agent.thread.activeRun = run
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: nil, interrupted: true))
        agent.endSessionDiscussTurn(run, projectRoot: "/proj", interrupted: true)
        XCTAssertEqual(agent.state, .idle)
        XCTAssertTrue(agent.thread.turns.last?.isCancelled ?? false)
        guard case let .turn(turn)? = agent.transcript.last else { return XCTFail("turn last") }
        XCTAssertTrue(turn.isCancelled, "the transcript mirrors the cancelled turn")
    }

    /// A session process finishing on a clean action turn (e.g. a Continue of
    /// the held session) clears the hold even though the process was not
    /// launched with `--resume` of it.
    func testCompleteRunSegmentOfSessionClearsHoldOnCleanActionTurn() {
        let agent = PlanAgent()
        agent.setHoldForTesting(held)
        let run = sessionRun()
        XCTAssertTrue(agent.beginRunSegment(run))
        run.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"session","sessionId":"s-held"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":2,"stopReason":"end_turn"}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        run.finishForTesting(projectPath: "/proj")
        agent.completeRunSegment(run, projectRoot: "/proj")
        XCTAssertNil(agent.hold)
        XCTAssertEqual(agent.state, .idle)
    }

    // MARK: - #140 mid-elaborate follow-up keeps the elaborate hold

    /// Interrupting an elaborate action turn with a follow-up delivered as a
    /// discuss turn — with the elaborate turn interrupted AFTER its session id
    /// arrived — leaves the plan holding its `.elaborate` session so the dock
    /// can still offer Continue / Elaborate.
    func testMidElaborateFollowUpAfterSessionIDKeepsElaborateHold() {
        let agent = PlanAgent()
        // The elaborate action turn: session id lands, then it is interrupted
        // (the user typed a follow-up while it worked).
        let action = TaskRun(taskID: "7", mode: .elaborate, session: true)
        XCTAssertTrue(agent.beginRunSegment(action))
        action.markRunningForTesting(projectPath: "/proj")
        action.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"session","sessionId":"s-elab"}"# + "\n"
            + #"{"kind":"text","chunk":"half a plan"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":2,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        agent.endSessionTurn(action, projectRoot: "/proj")
        agent.releaseSessionTurn(action)

        // The follow-up is delivered as a clean discuss turn inside the SAME
        // live session.
        let discuss = TaskRun(taskID: "7", mode: .elaborate, session: true)
        discuss.markRunningForTesting(projectPath: "/proj")
        discuss.ingestForTesting(#"{"kind":"session","sessionId":"s-elab"}"# + "\n")
        _ = agent.beginDiscussTurn(question: "actually, focus on X", apply: false)
        agent.thread.activeRun = discuss
        agent.applyDiscussEvent(.reply(text: "noted, refocusing", sessionID: "s-elab"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.endSessionDiscussTurn(discuss, projectRoot: "/proj", interrupted: false)

        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.hold?.mode, .elaborate,
                       "the interrupted elaborate's mode hold must survive the follow-up turn")
        XCTAssertEqual(agent.hold?.id, "s-elab")
    }

    /// Same sequence, but the elaborate action turn is interrupted BEFORE its
    /// session id arrived (the no-session-id window). The follow-up discuss turn
    /// then carries the session id, and the plan must still end up holding the
    /// `.elaborate` session rather than stranded with no hold (#140 bug).
    func testMidElaborateFollowUpBeforeSessionIDKeepsElaborateHold() {
        let agent = PlanAgent()
        // The elaborate action turn is interrupted before any session id landed.
        let action = TaskRun(taskID: "7", mode: .elaborate, session: true)
        XCTAssertTrue(agent.beginRunSegment(action))
        action.markRunningForTesting(projectPath: "/proj")
        action.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":1,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        agent.endSessionTurn(action, projectRoot: "/proj")
        agent.releaseSessionTurn(action)

        // The follow-up discuss turn reports the session id for the first time.
        let discuss = TaskRun(taskID: "7", mode: .elaborate, session: true)
        discuss.markRunningForTesting(projectPath: "/proj")
        discuss.ingestForTesting(#"{"kind":"session","sessionId":"s-elab"}"# + "\n")
        _ = agent.beginDiscussTurn(question: "actually, focus on X", apply: false)
        agent.thread.activeRun = discuss
        agent.applyDiscussEvent(.reply(text: "noted, refocusing", sessionID: "s-elab"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.endSessionDiscussTurn(discuss, projectRoot: "/proj", interrupted: false)

        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.hold?.mode, .elaborate,
                       "the no-session-id-yet elaborate must still hold once the follow-up reports the id")
        XCTAssertEqual(agent.hold?.id, "s-elab")
    }

    /// The same mid-turn-interrupt→discuss→complete sequence on a sibling
    /// resumable action (`.execute`) recovers the `.execute` hold across the
    /// no-session-id window, proving the #140 recovery rule is mode-agnostic
    /// (it gates on `mode.usesTaskID`, which covers `execute`/`review`/`complete`
    /// as well as `elaborate`). Without the fix the execute would strand with no
    /// hold, dropping the dock's Continue / resume controls.
    func testMidExecuteFollowUpBeforeSessionIDKeepsExecuteHold() {
        let agent = PlanAgent()
        // The execute action turn is interrupted before any session id landed.
        let action = TaskRun(taskID: "7", mode: .execute, session: true)
        XCTAssertTrue(agent.beginRunSegment(action))
        action.markRunningForTesting(projectPath: "/proj")
        action.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":1,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        agent.endSessionTurn(action, projectRoot: "/proj")
        agent.releaseSessionTurn(action)

        // The follow-up discuss turn reports the session id for the first time.
        let discuss = TaskRun(taskID: "7", mode: .execute, session: true)
        discuss.markRunningForTesting(projectPath: "/proj")
        discuss.ingestForTesting(#"{"kind":"session","sessionId":"s-exec"}"# + "\n")
        _ = agent.beginDiscussTurn(question: "actually, start with the migration", apply: false)
        agent.thread.activeRun = discuss
        agent.applyDiscussEvent(.reply(text: "noted, migration first", sessionID: "s-exec"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.endSessionDiscussTurn(discuss, projectRoot: "/proj", interrupted: false)

        XCTAssertEqual(agent.state, .idle)
        XCTAssertEqual(agent.hold?.mode, .execute,
                       "the sibling execute action must recover its hold the same way elaborate does")
        XCTAssertEqual(agent.hold?.id, "s-exec")
    }
}
