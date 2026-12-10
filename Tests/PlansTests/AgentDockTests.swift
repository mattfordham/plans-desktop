import XCTest
@testable import Plans

/// Tests for the #125 clipping fix and the per-project dock-open persistence
/// helpers.
///
/// Two surfaces are covered:
/// - `RunLogContents`'s new `inline` (non-scrolling) hosting mode, selected via
///   the pure `RunLogContents.logListIsScrolling(inline:)` helper — the testable
///   seam for the view-body path swap (SwiftUI bodies aren't unit-tested here).
/// - `AgentDock`'s `nonisolated static` per-project opened-flag helpers, which
///   mirror `ReviewModal`'s per-project `UserDefaults` idiom. They are the
///   collapse-by-default persistence the NEXT segment wires into the dock's view
///   state; this segment only lands and tests the helpers.
final class AgentDockTests: XCTestCase {

    // MARK: - RunLogContents inline (non-scrolling) mode (#125, Step 2/3)

    /// Default hosting keeps the inner `ScrollView` (the popover / inset field):
    /// the helper reports the log list is scrolling.
    func testLogListScrollsByDefault() {
        XCTAssertTrue(RunLogContents.logListIsScrolling(inline: false))
    }

    /// Inline hosting (the dock transcript, which owns the single outer scroll
    /// container and its auto-scroll-to-bottom) renders the log lines as a plain
    /// non-scrolling `VStack`: the helper reports NOT scrolling.
    func testInlineLogListDoesNotScroll() {
        XCTAssertFalse(RunLogContents.logListIsScrolling(inline: true))
    }

    /// The `inline` property defaults to `false` so every existing (non-dock)
    /// call site keeps its scrolling log field unchanged.
    func testInlineDefaultsToFalse() {
        let contents = RunLogContents(run: nil)
        XCTAssertFalse(contents.inline)
    }

    // MARK: - AgentDock per-project dock-open persistence (#125, Step 4)

    /// A per-test `UserDefaults` suite (UUID-named) so tests never touch
    /// `.standard` — mirroring the project's UUID-named filesystem-fixture
    /// isolation pattern.
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "AgentDockTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try super.tearDownWithError()
    }

    func testDockOpenedKeyIsNamespacedPerPlan() {
        XCTAssertEqual(
            AgentDock.dockOpenedKey(projectPath: "/a/project", taskID: "1"),
            "agentDockOpened:/a/project#1"
        )
        // Distinct by project (same taskID).
        XCTAssertNotEqual(
            AgentDock.dockOpenedKey(projectPath: "/a/project", taskID: "1"),
            AgentDock.dockOpenedKey(projectPath: "/b/project", taskID: "1")
        )
        // Distinct by taskID (same project).
        XCTAssertNotEqual(
            AgentDock.dockOpenedKey(projectPath: "/a/project", taskID: "1"),
            AgentDock.dockOpenedKey(projectPath: "/a/project", taskID: "2")
        )
    }

    func testDockWasOpenedDefaultsFalseWhenUnset() {
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
    }

    func testSetDockOpenedTruePersistsTheFlag() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", taskID: "1", defaults: defaults)
        XCTAssertTrue(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
    }

    /// Collapsing (setting opened = false) REMOVES the key, returning the plan
    /// to the collapsed-by-default state rather than storing a sticky `false`.
    func testSetDockOpenedFalseRemovesTheFlag() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", taskID: "1", defaults: defaults)
        AgentDock.setDockOpened(false, projectPath: "/a/project", taskID: "1", defaults: defaults)
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
        XCTAssertNil(
            defaults.object(forKey: AgentDock.dockOpenedKey(projectPath: "/a/project", taskID: "1"))
        )
    }

    func testPerProjectFlagsAreIndependent() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", taskID: "1", defaults: defaults)
        XCTAssertTrue(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/b/project", taskID: "1", defaults: defaults)
        )
    }

    /// The core #130 regression: two plans in the SAME project keep INDEPENDENT
    /// open flags. Opening the dock for one plan must NOT open it for a sibling.
    func testPerPlanFlagsAreIndependentWithinAProject() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", taskID: "1", defaults: defaults)
        XCTAssertTrue(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/a/project", taskID: "2", defaults: defaults)
        )
        // And the sibling stays collapsed-by-default.
        XCTAssertTrue(
            AgentDock.initialCollapsed(projectPath: "/a/project", taskID: "2", defaults: defaults)
        )
    }

    /// Collapsed-by-default: a plan the user never opened is collapsed.
    func testInitialCollapsedTrueWhenNeverOpened() {
        XCTAssertTrue(
            AgentDock.initialCollapsed(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
    }

    /// Once opened, a plan is no longer collapsed by default.
    func testInitialCollapsedFalseAfterOpened() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", taskID: "1", defaults: defaults)
        XCTAssertFalse(
            AgentDock.initialCollapsed(projectPath: "/a/project", taskID: "1", defaults: defaults)
        )
    }

    // MARK: - Held conversation (#128 Step 6)

    private let held = PlanAgent.SessionHold(id: "s-held", cwd: "/proj",
                                             mode: .execute, summary: "midway")

    @MainActor
    private func buttons(hold: PlanAgent.SessionHold?,
                         state: PlanAgent.AgentState = .idle,
                         status: TaskStatus?, branch: String? = nil,
                         isBlocked: Bool = false,
                         isBacklogged: Bool = false,
                         hasConversation: Bool = false) -> [AgentDock.ConversationButton] {
        AgentDock.conversationButtons(hold: hold, state: state, status: status,
                                      branch: branch, isBlocked: isBlocked,
                                      isBacklogged: isBacklogged,
                                      hasConversation: hasConversation)
    }

    /// No hold and nothing to clear: the row is empty (a plain ask box).
    @MainActor
    func testNoButtonsWithoutHoldOrConversation() {
        XCTAssertEqual(buttons(hold: nil, status: .pending), [])
        XCTAssertEqual(buttons(hold: nil, status: .inReview, branch: "b"), [])
    }

    /// No hold but an existing conversation: New conversation clears it.
    @MainActor
    func testNewConversationWhenIdleUnheldWithConversation() {
        XCTAssertEqual(buttons(hold: nil, status: .pending, hasConversation: true),
                       [.newConversation])
    }

    /// While the agent works or is parked on a question, the row is just Stop —
    /// whether or not a conversation is held.
    @MainActor
    func testStopOnlyWhileWorkingOrParked() {
        XCTAssertEqual(buttons(hold: held, state: .working(.discuss), status: .elaborated,
                               hasConversation: true), [.stop])
        XCTAssertEqual(buttons(hold: nil, state: .working(.execute), status: .elaborated), [.stop])
        XCTAssertEqual(buttons(hold: held, state: .needsInput, status: .elaborated), [.stop])
    }

    /// An execute interrupted on an in-progress plan: Continue, then Close
    /// conversation — the in-progress plan offers no other action through the
    /// shared predicates.
    @MainActor
    func testHeldInProgressOffersContinueAndClose() {
        XCTAssertEqual(buttons(hold: held, status: .inProgress),
                       [.continueRun(.execute), .closeConversation])
    }

    /// Close conversation replaces New conversation while held.
    @MainActor
    func testHeldNeverOffersNewConversation() {
        XCTAssertEqual(buttons(hold: held, status: .inProgress, hasConversation: true),
                       [.continueRun(.execute), .closeConversation])
    }

    @MainActor
    func testHeldPendingOffersElaborateAndExecute() {
        XCTAssertEqual(buttons(hold: held, status: .pending),
                       [.continueRun(.execute), .elaborate, .execute, .closeConversation])
    }

    @MainActor
    func testHeldElaboratedOffersRefineAndExecute() {
        XCTAssertEqual(buttons(hold: held, status: .elaborated),
                       [.continueRun(.execute), .elaborate, .execute, .closeConversation])
    }

    @MainActor
    func testHeldInReviewOffersAllFourWhenBranched() {
        XCTAssertEqual(buttons(hold: held, status: .inReview, branch: "feature/x"),
                       [.continueRun(.execute), .elaborate, .execute, .review, .complete,
                        .closeConversation])
        XCTAssertEqual(buttons(hold: held, status: .review, branch: "feature/x"),
                       [.continueRun(.execute), .elaborate, .execute, .review, .closeConversation])
        XCTAssertEqual(buttons(hold: held, status: .inReview, branch: nil),
                       [.continueRun(.execute), .elaborate, .execute, .closeConversation])
    }

    /// The chips use the same gates as the action bar: blocked / backlogged
    /// plans get no chips (Continue still offered — it resumes the held run).
    @MainActor
    func testBlockedOrBackloggedGetNoChips() {
        XCTAssertEqual(buttons(hold: held, status: .elaborated, isBlocked: true),
                       [.continueRun(.execute), .closeConversation])
        XCTAssertEqual(buttons(hold: held, status: .pending, isBacklogged: true),
                       [.continueRun(.execute), .closeConversation])
    }

    @MainActor
    func testContinueNamesTheInterruptedMode() {
        let review = PlanAgent.SessionHold(id: "s", cwd: "/proj", mode: .review, summary: nil)
        XCTAssertEqual(buttons(hold: review, status: .inProgress),
                       [.continueRun(.review), .closeConversation])
    }

    /// #140: after interrupting an elaborate turn with a follow-up delivered as
    /// a discuss turn (the elaborate turn interrupted BEFORE its session id
    /// arrived), the restored `.elaborate` hold makes the dock offer Continue +
    /// Elaborate on an elaboratable status — NOT the read-only
    /// `[.newConversation]` footer.
    @MainActor
    func testMidElaborateFollowUpRestoresContinueAndElaborate() {
        let agent = PlanAgent()
        // Elaborate action turn interrupted with no session id yet.
        let action = TaskRun(taskID: "7", mode: .elaborate, session: true)
        XCTAssertTrue(agent.beginRunSegment(action))
        action.markRunningForTesting(projectPath: "/proj")
        action.ingestForTesting(#"{"kind":"turn","state":"running"}"# + "\n"
            + #"{"kind":"done","costUsd":0.1,"turns":1,"interrupted":true}"# + "\n"
            + #"{"kind":"turn","state":"idle"}"# + "\n")
        agent.endSessionTurn(action, projectRoot: "/proj")
        agent.releaseSessionTurn(action)

        // The follow-up discuss turn carries the session id and completes.
        let discuss = TaskRun(taskID: "7", mode: .elaborate, session: true)
        discuss.markRunningForTesting(projectPath: "/proj")
        discuss.ingestForTesting(#"{"kind":"session","sessionId":"s-elab"}"# + "\n")
        _ = agent.beginDiscussTurn(question: "focus on X", apply: false)
        agent.thread.activeRun = discuss
        agent.applyDiscussEvent(.reply(text: "noted", sessionID: "s-elab"))
        agent.applyDiscussEvent(.done(costUsd: 0, turns: 1, stopReason: "end_turn"))
        agent.endSessionDiscussTurn(discuss, projectRoot: "/proj", interrupted: false)

        let result = buttons(hold: agent.hold, status: .elaborated, hasConversation: true)
        XCTAssertTrue(result.contains(.continueRun(.elaborate)),
                      "the dock must still offer Continue for the elaborate hold, not read-only")
        XCTAssertTrue(result.contains(.elaborate),
                      "an elaboratable status still offers the Elaborate chip")
        XCTAssertNotEqual(result, [.newConversation],
                          "a restored hold must not collapse to the read-only footer")
    }

    /// Only the skill chips (and Continue) route to an action-bar modal; Stop,
    /// Close and New conversation act on the agent directly.
    @MainActor
    func testConversationControlsHaveNoRoute() {
        XCTAssertNil(AgentDock.route(for: .stop, status: .inProgress))
        XCTAssertNil(AgentDock.route(for: .closeConversation, status: .inProgress))
        XCTAssertNil(AgentDock.route(for: .newConversation, status: .inProgress))
    }

    // MARK: Status pill

    @MainActor
    func testStatusPillShowsHeldWhenIdleAndHeld() {
        XCTAssertEqual(AgentDock.statusPillLabel(state: .idle, isHeld: true),
                       "Interrupted · conversation held")
        XCTAssertEqual(AgentDock.statusPillLabel(state: .idle, isHeld: false), "Idle")
        XCTAssertEqual(AgentDock.statusPillLabel(state: .working(.execute), isHeld: true),
                       "Executing…")
        XCTAssertEqual(AgentDock.statusPillLabel(state: .needsInput, isHeld: true),
                       "Needs your answer")
    }

    /// The composer stays live while busy; its placeholder says sending
    /// interrupts.
    @MainActor
    func testComposerPlaceholderSaysSendingInterruptsWhileBusy() {
        XCTAssertEqual(AgentDock.composerPlaceholder(state: .working(.execute), isHeld: false),
                       "Send to interrupt and discuss…")
        XCTAssertEqual(AgentDock.composerPlaceholder(state: .needsInput, isHeld: true),
                       "Send to interrupt and discuss…")
        XCTAssertEqual(AgentDock.composerPlaceholder(state: .idle, isHeld: true),
                       "Discuss the interrupted run…")
        XCTAssertEqual(AgentDock.composerPlaceholder(state: .idle, isHeld: false),
                       "Ask about this plan…")
    }

    // MARK: Routing to the existing modals

    /// Each affordance routes to the SAME modal / confirmation the action bar
    /// uses for the plan's current status.
    @MainActor
    func testRoutesMatchActionBarModals() {
        XCTAssertEqual(AgentDock.route(for: .elaborate, status: .pending), .elaborate)
        XCTAssertEqual(AgentDock.route(for: .elaborate, status: .elaborated), .reElaborate)
        XCTAssertEqual(AgentDock.route(for: .elaborate, status: .inReview), .reviewReElaborate)
        XCTAssertEqual(AgentDock.route(for: .execute, status: .pending), .executePending)
        XCTAssertEqual(AgentDock.route(for: .execute, status: .elaborated), .execute)
        XCTAssertEqual(AgentDock.route(for: .execute, status: .review), .executePending)
        XCTAssertEqual(AgentDock.route(for: .review, status: .inReview), .review)
        XCTAssertEqual(AgentDock.route(for: .complete, status: .inReview), .complete)
    }

    /// Continue re-launches the interrupted mode through that mode's modal,
    /// picked by the plan's CURRENT status (an interrupted execute leaves it
    /// in-progress, which the plain Execute modal handles).
    @MainActor
    func testContinueRoutesByInterruptedModeAndStatus() {
        XCTAssertEqual(AgentDock.route(for: .continueRun(.execute), status: .inProgress), .execute)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.execute), status: .pending), .executePending)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.elaborate), status: .pending), .elaborate)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.elaborate), status: .elaborated), .reElaborate)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.reElaborate), status: .elaborated), .reElaborate)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.reElaborateReview), status: .inReview),
                       .reviewReElaborate)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.review), status: .inReview), .review)
        XCTAssertEqual(AgentDock.route(for: .continueRun(.complete), status: .inReview), .complete)
    }

    @MainActor
    func testAffordanceTitles() {
        XCTAssertEqual(AgentDock.ConversationButton.continueRun(.execute).title, "Continue")
        XCTAssertEqual(AgentDock.ConversationButton.elaborate.title, "Elaborate")
        XCTAssertEqual(AgentDock.ConversationButton.execute.title, "Execute")
        XCTAssertEqual(AgentDock.ConversationButton.review.title, "Review")
        XCTAssertEqual(AgentDock.ConversationButton.complete.title, "Complete…")
        XCTAssertEqual(AgentDock.ConversationButton.stop.title, "Stop")
        XCTAssertEqual(AgentDock.ConversationButton.closeConversation.title, "Close conversation")
        XCTAssertEqual(AgentDock.ConversationButton.newConversation.title, "New conversation")
    }

    // MARK: - Live session states (#129)

    /// A discuss turn running inside a live session that parks on a question
    /// shows the question form above the composer, like an action run.
    @MainActor
    func testParkedSessionDiscussTurnShowsQuestionWithComposer() {
        XCTAssertEqual(AgentDock.dockFooterMode(state: .needsInput, canDiscuss: true),
                       .question(composer: true))
        XCTAssertEqual(buttons(hold: held, state: .needsInput, status: .inProgress), [.stop])
    }

    /// A message delivered into the held live session reads as discussing;
    /// once that turn ends the idle live session still reads as held.
    @MainActor
    func testLiveSessionDiscussTurnAndIdleHeldSessionLabels() {
        XCTAssertEqual(AgentDock.statusPillLabel(state: .working(.discuss), isHeld: true),
                       "Discussing…")
        XCTAssertEqual(buttons(hold: held, state: .working(.discuss), status: .inProgress), [.stop])
        XCTAssertEqual(AgentDock.statusPillLabel(state: .idle, isHeld: true),
                       "Interrupted · conversation held")
        XCTAssertEqual(AgentDock.composerPlaceholder(state: .idle, isHeld: true),
                       "Discuss the interrupted run…")
        XCTAssertEqual(buttons(hold: held, status: .inProgress),
                       [.continueRun(.execute), .closeConversation])
    }

    /// The tooltips say what the buttons do with a live session: Stop
    /// interrupts and keeps the conversation, Continue carries on in the live
    /// session, Close conversation also ends its agent process.
    @MainActor
    func testButtonHelpReflectsTheLiveSession() {
        XCTAssertEqual(AgentDock.buttonHelp(.stop, hasLiveSession: true),
                       "Interrupt the agent — the conversation stays open")
        XCTAssertEqual(AgentDock.buttonHelp(.stop, hasLiveSession: false), "Stop the agent")
        XCTAssertEqual(AgentDock.buttonHelp(.continueRun(.execute), hasLiveSession: true),
                       "Carry on the interrupted execute run in its live session")
        XCTAssertEqual(AgentDock.buttonHelp(.continueRun(.execute), hasLiveSession: false),
                       "Carry on the interrupted execute run in the same conversation")
        XCTAssertEqual(AgentDock.buttonHelp(.closeConversation, hasLiveSession: true),
                       "End the held conversation and close its agent — the next action starts clean")
        XCTAssertEqual(AgentDock.buttonHelp(.execute, hasLiveSession: true),
                       "Run Execute in the held conversation")
    }
}
