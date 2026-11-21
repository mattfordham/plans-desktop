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

    func testDockOpenedKeyIsNamespacedPerProject() {
        XCTAssertEqual(
            AgentDock.dockOpenedKey(projectPath: "/a/project"),
            "agentDockOpened:/a/project"
        )
        XCTAssertNotEqual(
            AgentDock.dockOpenedKey(projectPath: "/a/project"),
            AgentDock.dockOpenedKey(projectPath: "/b/project")
        )
    }

    func testDockWasOpenedDefaultsFalseWhenUnset() {
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/a/project", defaults: defaults)
        )
    }

    func testSetDockOpenedTruePersistsTheFlag() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", defaults: defaults)
        XCTAssertTrue(
            AgentDock.dockWasOpened(projectPath: "/a/project", defaults: defaults)
        )
    }

    /// Collapsing (setting opened = false) REMOVES the key, returning the project
    /// to the collapsed-by-default state rather than storing a sticky `false`.
    func testSetDockOpenedFalseRemovesTheFlag() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", defaults: defaults)
        AgentDock.setDockOpened(false, projectPath: "/a/project", defaults: defaults)
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/a/project", defaults: defaults)
        )
        XCTAssertNil(
            defaults.object(forKey: AgentDock.dockOpenedKey(projectPath: "/a/project"))
        )
    }

    func testPerProjectFlagsAreIndependent() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", defaults: defaults)
        XCTAssertTrue(
            AgentDock.dockWasOpened(projectPath: "/a/project", defaults: defaults)
        )
        XCTAssertFalse(
            AgentDock.dockWasOpened(projectPath: "/b/project", defaults: defaults)
        )
    }

    /// Collapsed-by-default: a project the user never opened is collapsed.
    func testInitialCollapsedTrueWhenNeverOpened() {
        XCTAssertTrue(
            AgentDock.initialCollapsed(projectPath: "/a/project", defaults: defaults)
        )
    }

    /// Once opened, a project is no longer collapsed by default.
    func testInitialCollapsedFalseAfterOpened() {
        AgentDock.setDockOpened(true, projectPath: "/a/project", defaults: defaults)
        XCTAssertFalse(
            AgentDock.initialCollapsed(projectPath: "/a/project", defaults: defaults)
        )
    }

    // MARK: - Held conversation (#128 Step 6)

    private let held = PlanAgent.SessionHold(id: "s-held", cwd: "/proj",
                                             mode: .execute, summary: "midway")

    @MainActor
    private func affordances(hold: PlanAgent.SessionHold?,
                             state: PlanAgent.AgentState = .idle,
                             status: TaskStatus?, branch: String? = nil,
                             isBlocked: Bool = false,
                             isBacklogged: Bool = false) -> [AgentDock.ComposerAffordance] {
        AgentDock.composerAffordances(hold: hold, state: state, status: status,
                                      branch: branch, isBlocked: isBlocked,
                                      isBacklogged: isBacklogged)
    }

    /// No hold: the composer is today's plain ask box — no Continue, no chips.
    @MainActor
    func testNoAffordancesWithoutHold() {
        XCTAssertEqual(affordances(hold: nil, status: .pending), [])
        XCTAssertEqual(affordances(hold: nil, status: .inReview, branch: "b"), [])
    }

    /// Held but busy: nothing to offer (the footer isn't the composer anyway).
    @MainActor
    func testNoAffordancesWhileWorking() {
        XCTAssertEqual(affordances(hold: held, state: .working(.discuss), status: .elaborated), [])
        XCTAssertEqual(affordances(hold: held, state: .needsInput, status: .elaborated), [])
    }

    /// An execute interrupted on an in-progress plan: Continue only — the
    /// in-progress plan offers no other action through the shared predicates.
    @MainActor
    func testHeldInProgressOffersContinueOnly() {
        XCTAssertEqual(affordances(hold: held, status: .inProgress),
                       [.continueRun(.execute)])
    }

    @MainActor
    func testHeldPendingOffersElaborateAndExecute() {
        XCTAssertEqual(affordances(hold: held, status: .pending),
                       [.continueRun(.execute), .elaborate, .execute])
    }

    @MainActor
    func testHeldElaboratedOffersRefineAndExecute() {
        XCTAssertEqual(affordances(hold: held, status: .elaborated),
                       [.continueRun(.execute), .elaborate, .execute])
    }

    @MainActor
    func testHeldInReviewOffersAllFourWhenBranched() {
        XCTAssertEqual(affordances(hold: held, status: .inReview, branch: "feature/x"),
                       [.continueRun(.execute), .elaborate, .execute, .review, .complete])
        XCTAssertEqual(affordances(hold: held, status: .review, branch: "feature/x"),
                       [.continueRun(.execute), .elaborate, .execute, .review])
        XCTAssertEqual(affordances(hold: held, status: .inReview, branch: nil),
                       [.continueRun(.execute), .elaborate, .execute])
    }

    /// The chips use the same gates as the action bar: blocked / backlogged
    /// plans get no chips (Continue still offered — it resumes the held run).
    @MainActor
    func testBlockedOrBackloggedGetNoChips() {
        XCTAssertEqual(affordances(hold: held, status: .elaborated, isBlocked: true),
                       [.continueRun(.execute)])
        XCTAssertEqual(affordances(hold: held, status: .pending, isBacklogged: true),
                       [.continueRun(.execute)])
    }

    @MainActor
    func testContinueNamesTheInterruptedMode() {
        let review = PlanAgent.SessionHold(id: "s", cwd: "/proj", mode: .review, summary: nil)
        XCTAssertEqual(affordances(hold: review, status: .inProgress), [.continueRun(.review)])
    }

    // MARK: Status pill / header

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

    @MainActor
    func testIdleHeaderActionSwapsToCloseConversationWhileHeld() {
        XCTAssertEqual(AgentDock.idleHeaderAction(isHeld: true), .closeConversation)
        XCTAssertEqual(AgentDock.idleHeaderAction(isHeld: false), .newConversation)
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
        XCTAssertEqual(AgentDock.ComposerAffordance.continueRun(.execute).title, "Continue")
        XCTAssertEqual(AgentDock.ComposerAffordance.elaborate.title, "Elaborate")
        XCTAssertEqual(AgentDock.ComposerAffordance.execute.title, "Execute")
        XCTAssertEqual(AgentDock.ComposerAffordance.review.title, "Review")
        XCTAssertEqual(AgentDock.ComposerAffordance.complete.title, "Complete…")
    }
}
