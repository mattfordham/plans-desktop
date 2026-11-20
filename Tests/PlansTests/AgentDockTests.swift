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
}
