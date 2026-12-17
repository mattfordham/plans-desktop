import XCTest
@testable import Plans

/// Tests for the browser's pure view-model helpers (`BrowserViewModel`) and the
/// `TaskType` badge mapping. These assert plain values only — no SwiftUI views
/// are instantiated, mirroring `TaskStatusGlanceTests` and `PlansStoreTests`.
final class BrowserWindowTests: XCTestCase {

    // MARK: - Fixtures

    /// Builds a minimal `Task` via the memberwise initializer. Only the fields a
    /// given test cares about need to be set; the rest take inert defaults.
    private func makeTask(
        id: String,
        title: String? = nil,
        type: TaskType? = nil,
        status: TaskStatus? = nil,
        isBlocked: Bool = false,
        isKeptWorktree: Bool = false,
        blockedBy: [String] = [],
        isCompletedDir: Bool = false,
        failure: TaskFailure? = nil,
        modified: TimeInterval? = nil,
        created: String? = nil,
        completed: String? = nil
    ) -> Task {
        Task(
            id: id,
            title: title,
            type: type,
            status: status,
            created: created,
            completed: completed,
            branch: nil,
            isKeptWorktree: isKeptWorktree,
            blockedBy: blockedBy,
            sections: [],
            howProgress: (done: 0, total: 0),
            isBlocked: isBlocked,
            isCompletedDir: isCompletedDir,
            isBacklogged: false,
            failure: failure,
            modified: modified
        )
    }

    /// Builds a `ProjectTasks` fixture directly. `activeTasks` defaults to empty
    /// so staleness-only tests can ignore it; tests exercising `activeRows`
    /// populate it explicitly (the parser pre-sorts active tasks, so the fixture
    /// supplies them in the desired final order).
    private func makeProject(
        path: String,
        name: String,
        lastSeen: String = "",
        tasks: [Task] = [],
        counts: [TaskStatus: Int] = [:],
        activeTasks: [Task] = [],
        backloggedTasks: [Task] = []
    ) -> ProjectTasks {
        ProjectTasks(
            projectPath: path,
            projectName: name,
            lastSeen: lastSeen,
            tasks: tasks,
            counts: counts,
            activeTasks: activeTasks,
            backloggedTasks: backloggedTasks
        )
    }

    /// Replicates the BrowserWindow view's cross-project selected-row resolution:
    /// flatten every project's `activeRows` and find the row with `targetID`.
    /// Returns `nil` when no active row across any project matches.
    private func resolveSelectedRow(_ projects: [ProjectTasks], _ targetID: TaskRow.ID) -> TaskRow? {
        BrowserViewModel.resolveRow(in: projects, id: targetID)
    }

    // MARK: - (a) TaskType glyph + label totality

    func testBugGlyphAndLabel() {
        XCTAssertEqual(TaskType.bug.glyph, "🐞")
        XCTAssertEqual(TaskType.bug.label, "bug")
    }

    func testFeatureGlyphAndLabel() {
        XCTAssertEqual(TaskType.feature.glyph, "✨")
        XCTAssertEqual(TaskType.feature.label, "feature")
    }

    func testRefactorGlyphAndLabel() {
        XCTAssertEqual(TaskType.refactor.glyph, "♻️")
        XCTAssertEqual(TaskType.refactor.label, "refactor")
    }

    func testChoreGlyphAndLabel() {
        XCTAssertEqual(TaskType.chore.glyph, "🔧")
        XCTAssertEqual(TaskType.chore.label, "chore")
    }

    /// Every case maps to a non-empty glyph and label — totality guard.
    func testGlyphAndLabelTotalAcrossAllCases() {
        for type in TaskType.allCases {
            XCTAssertFalse(type.glyph.isEmpty, "empty glyph for \(type)")
            XCTAssertFalse(type.label.isEmpty, "empty label for \(type)")
        }
    }

    // MARK: - Status glyph mapping (matches plans-cc TUI `glyphFor`)

    /// The per-status glyph must match the plans-cc TUI dashboard `glyphFor`
    /// verbatim so the desktop reads identically to the terminal.
    func testStatusGlanceGlyphsMatchTUI() {
        XCTAssertEqual(TaskStatus.pending.glanceGlyph, "·")
        XCTAssertEqual(TaskStatus.elaborated.glanceGlyph, "○")
        XCTAssertEqual(TaskStatus.inProgress.glanceGlyph, "▶")
        XCTAssertEqual(TaskStatus.review.glanceGlyph, "★")
        XCTAssertEqual(TaskStatus.inReview.glanceGlyph, "◉")
        XCTAssertEqual(TaskStatus.completed.glanceGlyph, "✓")
    }

    /// Every status maps to a non-empty glyph — totality guard.
    func testStatusGlanceGlyphTotalAcrossAllCases() {
        for status in TaskStatus.allCases {
            XCTAssertFalse(status.glanceGlyph.isEmpty, "empty glyph for \(status)")
        }
    }

    // MARK: - TaskStatusIndicator (glyph + color, blocked precedence)

    /// A non-blocked task uses its status glyph + `glanceColor`.
    func testIndicatorUsesStatusGlyphAndColorWhenNotBlocked() {
        let indicator = TaskStatusIndicator(status: .inProgress, isBlocked: false)
        XCTAssertEqual(indicator.glyph, TaskStatus.inProgress.glanceGlyph)
        XCTAssertEqual(indicator.color, TaskStatus.inProgress.glanceColor)
    }

    /// `isBlocked` ALWAYS wins over the status (mirrors the TUI `glyphFor` /
    /// `colorForTask` precedence where the blocked check is first).
    func testIndicatorBlockedTakesPrecedenceOverStatus() {
        let indicator = TaskStatusIndicator(status: .inProgress, isBlocked: true)
        XCTAssertEqual(indicator.glyph, TaskStatusIndicator.blockedGlyph)   // "⊘"
        XCTAssertEqual(indicator.color, TaskStatusIndicator.blockedColor)   // #cc6666
    }

    /// A `nil` status (unrecognized/absent) falls back to a blank glyph in the
    /// neutral color, never a crash.
    func testIndicatorNilStatusFallsBackToNeutral() {
        let indicator = TaskStatusIndicator(status: nil, isBlocked: false)
        XCTAssertEqual(indicator.glyph, " ")
        XCTAssertEqual(indicator.color, TaskStatusIndicator.neutralColor)
    }

    /// A blocked task with a `nil` status still shows the blocked indicator.
    func testIndicatorBlockedWithNilStatusStillBlocked() {
        let indicator = TaskStatusIndicator(status: nil, isBlocked: true)
        XCTAssertEqual(indicator.glyph, TaskStatusIndicator.blockedGlyph)
        XCTAssertEqual(indicator.color, TaskStatusIndicator.blockedColor)
    }

    // MARK: - (b) sortByStaleness

    func testSortByStalenessOrdersDescendingWithGarbageAndAbsentLast() {
        let newest = makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-04T12:00:00Z")
        let older = makeProject(path: "/b", name: "bravo", lastSeen: "2026-01-01T00:00:00Z")
        let garbage = makeProject(path: "/c", name: "charlie", lastSeen: "not-a-date")
        let absent = makeProject(path: "/d", name: "delta", lastSeen: "")

        // Deliberately shuffled input order.
        let sorted = BrowserViewModel.sortByStaleness([garbage, older, absent, newest])

        XCTAssertEqual(sorted.map(\.projectName), ["alpha", "bravo", "charlie", "delta"])
    }

    func testSortByStalenessTreatsFractionalSecondsAsParseable() {
        let fractional = makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-04T12:00:00.123Z")
        let absent = makeProject(path: "/b", name: "bravo", lastSeen: "")

        let sorted = BrowserViewModel.sortByStaleness([absent, fractional])

        XCTAssertEqual(sorted.map(\.projectName), ["alpha", "bravo"])
    }

    func testSortByStalenessIsStableForBothUnparseable() {
        let first = makeProject(path: "/a", name: "alpha", lastSeen: "")
        let second = makeProject(path: "/b", name: "bravo", lastSeen: "garbage")
        let third = makeProject(path: "/c", name: "charlie", lastSeen: "")

        let sorted = BrowserViewModel.sortByStaleness([first, second, third])

        // All unparseable → preserve original registry order.
        XCTAssertEqual(sorted.map(\.projectName), ["alpha", "bravo", "charlie"])
    }

    // MARK: - (b2) #036 New Plan picker snapshot / path-identity key
    //
    // The New Plan sheet (`NewPlanModal`) drives its project picker from a LOCAL
    // snapshot of `BrowserViewModel.sortByStaleness(store.projects)` and refreshes
    // it only when the SET of project paths changes — keyed on
    // `store.projects.map(\.projectPath)`. These tests guard that identity key:
    // routine 5s re-parses (same paths, mutated metadata) must NOT change it,
    // while a genuine add/remove/relink MUST. They also confirm the snapshot
    // captures the live staleness ordering.

    /// Mirrors `NewPlanModal`'s `.onChange(of: store.projects.map(\.projectPath))`
    /// identity key.
    private func pathIdentityKey(_ projects: [ProjectTasks]) -> [String] {
        projects.map(\.projectPath)
    }

    /// A routine 5s re-parse that keeps the SAME project paths but mutates their
    /// metadata (`lastSeen`, `tasks`) leaves the path-identity key UNCHANGED — so
    /// the editor's snapshot is not refreshed and typing never churns.
    func testPathIdentityKeyUnchangedWhenOnlyMetadataMutates() {
        let before = [
            makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-01T00:00:00Z"),
            makeProject(path: "/b", name: "bravo", lastSeen: "2026-06-02T00:00:00Z"),
        ]
        // Same paths, but newer `lastSeen` and added tasks — a typical re-parse.
        let after = [
            makeProject(
                path: "/a",
                name: "alpha",
                lastSeen: "2026-06-07T12:00:00Z",
                tasks: [makeTask(id: "001", status: .inProgress)]
            ),
            makeProject(
                path: "/b",
                name: "bravo",
                lastSeen: "2026-06-07T13:00:00Z",
                tasks: [makeTask(id: "002", status: .pending)]
            ),
        ]
        XCTAssertEqual(pathIdentityKey(before), pathIdentityKey(after))
    }

    // MARK: - TaskRow.listIdentity (#132)

    /// The grouped task list keys its inner `ForEach` on `TaskRow.listIdentity`,
    /// which MUST change when a task's status changes. A status change moves the
    /// row from one `Section` to another inside the single flattened `LazyVStack`;
    /// a status-independent key would let SwiftUI reuse the already-realized row
    /// elsewhere and leave its status glyph stale (the #132 bug). Two rows for the
    /// same project + task id but different statuses therefore have DIFFERENT
    /// `listIdentity`.
    func testListIdentityChangesWhenStatusChanges() {
        let inProgress = TaskRow(projectPath: "/proj1", projectName: "proj1",
                                 task: makeTask(id: "001", status: .inProgress))
        let review = TaskRow(projectPath: "/proj1", projectName: "proj1",
                             task: makeTask(id: "001", status: .review))
        XCTAssertNotEqual(inProgress.listIdentity, review.listIdentity)
    }

    /// `listIdentity` also tracks the other status-affecting fields that drive the
    /// row's indicator glyph: becoming blocked, or gaining a run-failure overlay,
    /// each yields a fresh identity so the glyph rebuilds.
    func testListIdentityChangesWhenBlockedOrFailedChanges() {
        let base = TaskRow(projectPath: "/proj1", projectName: "proj1",
                           task: makeTask(id: "001", status: .inProgress))
        let blocked = TaskRow(projectPath: "/proj1", projectName: "proj1",
                              task: makeTask(id: "001", status: .inProgress, isBlocked: true))
        let failed = TaskRow(
            projectPath: "/proj1", projectName: "proj1",
            task: makeTask(id: "001", status: .inProgress,
                           failure: TaskFailure(classification: .error, errorMessage: "boom",
                                                stopReason: nil, timestamp: "2026-01-01T00:00:00Z"))
        )
        XCTAssertNotEqual(base.listIdentity, blocked.listIdentity)
        XCTAssertNotEqual(base.listIdentity, failed.listIdentity)
    }

    /// The STABLE `id` (used for detail-column selection and state persistence) is
    /// status-independent, so it is UNCHANGED across a status change. Only
    /// `listIdentity` moves; selection keyed on `id` survives a re-group.
    func testStableIdUnchangedWhenStatusChanges() {
        let inProgress = TaskRow(projectPath: "/proj1", projectName: "proj1",
                                 task: makeTask(id: "001", status: .inProgress))
        let review = TaskRow(projectPath: "/proj1", projectName: "proj1",
                             task: makeTask(id: "001", status: .review))
        XCTAssertEqual(inProgress.id, review.id)
    }

    /// Adding a project changes the path-identity key — a genuine project-set
    /// change that MUST refresh the picker snapshot.
    func testPathIdentityKeyChangesWhenProjectAdded() {
        let before = [makeProject(path: "/a", name: "alpha")]
        let after = [
            makeProject(path: "/a", name: "alpha"),
            makeProject(path: "/b", name: "bravo"),
        ]
        XCTAssertNotEqual(pathIdentityKey(before), pathIdentityKey(after))
    }

    /// Removing a project changes the path-identity key — the picker snapshot must
    /// refresh to drop the vanished row.
    func testPathIdentityKeyChangesWhenProjectRemoved() {
        let before = [
            makeProject(path: "/a", name: "alpha"),
            makeProject(path: "/b", name: "bravo"),
        ]
        let after = [makeProject(path: "/a", name: "alpha")]
        XCTAssertNotEqual(pathIdentityKey(before), pathIdentityKey(after))
    }

    /// Relinking a project to a new path (same count, same name) still changes the
    /// path-identity key — the snapshot must refresh because the tag the picker
    /// binds to changed.
    func testPathIdentityKeyChangesWhenProjectRelinked() {
        let before = [makeProject(path: "/old", name: "alpha")]
        let after = [makeProject(path: "/new", name: "alpha")]
        XCTAssertNotEqual(pathIdentityKey(before), pathIdentityKey(after))
    }

    /// The picker snapshot is `sortByStaleness(store.projects)`, so its captured
    /// ordering matches the live staleness order even when the store delivers the
    /// projects shuffled — confirming the snapshot reproduces the live ordering.
    func testSnapshotCapturesLiveStalenessOrdering() {
        let newest = makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-04T12:00:00Z")
        let older = makeProject(path: "/b", name: "bravo", lastSeen: "2026-01-01T00:00:00Z")
        let absent = makeProject(path: "/c", name: "charlie", lastSeen: "")

        // What `refreshProjectsSnapshot()` would assign from a shuffled store.
        let snapshot = BrowserViewModel.sortByStaleness([absent, newest, older])

        XCTAssertEqual(snapshot.map(\.projectName), ["alpha", "bravo", "charlie"])
        // The path-identity key derived from the snapshot reflects that order.
        XCTAssertEqual(pathIdentityKey(snapshot), ["/a", "/b", "/c"])
    }

    // MARK: - (c) activeRows: one project's card rows

    /// Two projects; the second reuses task id "001" from the first to prove the
    /// composite id (`projectPath + "/" + task.id`) disambiguates them. Each
    /// project's `activeTasks` is supplied already non-completed and in final
    /// order (the parser pre-sorts; `activeRows` must NOT re-sort).
    private func twoProjectFixture() -> [ProjectTasks] {
        let p1 = makeProject(
            path: "/proj1",
            name: "proj1",
            activeTasks: [
                makeTask(id: "001", status: .inProgress),
                makeTask(id: "002", status: .pending),
            ]
        )
        let p2 = makeProject(
            path: "/proj2",
            name: "proj2",
            activeTasks: [
                makeTask(id: "001", status: .inProgress),
            ]
        )
        return [p1, p2]
    }

    /// `activeRows` maps a project's `activeTasks` to `TaskRow`s in the SAME
    /// order, with composite ids, and never re-sorts.
    func testActiveRowsPreservesOrderWithCompositeIds() {
        let project = makeProject(
            path: "/p",
            name: "p",
            activeTasks: [
                makeTask(id: "001", status: .inProgress),
                makeTask(id: "002", status: .pending),
            ]
        )
        let rows = BrowserViewModel.activeRows(project)
        XCTAssertEqual(rows.map(\.id), ["/p/001", "/p/002"])
    }

    /// A project carrying an empty `activeTasks` yields no rows.
    func testActiveRowsEmptyWhenNoActiveTasks() {
        let project = makeProject(path: "/p", name: "p", activeTasks: [])
        XCTAssertTrue(BrowserViewModel.activeRows(project).isEmpty)
    }

    /// `activeRows` carries the owning project's identity onto each row.
    func testActiveRowsCarriesProjectIdentity() {
        let project = makeProject(
            path: "/p",
            name: "myproj",
            activeTasks: [makeTask(id: "001", status: .inProgress)]
        )
        let row = BrowserViewModel.activeRows(project).first
        XCTAssertEqual(row?.projectPath, "/p")
        XCTAssertEqual(row?.projectName, "myproj")
        XCTAssertEqual(row?.id, "/p/001")
    }

    // MARK: - (c1b) backlogRows: one project's backlogged (deferred) rows (#077)

    /// `backlogRows` maps a project's `backloggedTasks` to `TaskRow`s in the SAME
    /// order (the parser's order — no re-sort), with composite ids, mirroring
    /// `activeRows`.
    func testBacklogRowsPreservesOrderWithCompositeIds() {
        let project = makeProject(
            path: "/p",
            name: "p",
            backloggedTasks: [
                makeTask(id: "010", status: .pending),
                makeTask(id: "011", status: .pending),
            ]
        )
        let rows = BrowserViewModel.backlogRows(project)
        XCTAssertEqual(rows.map(\.id), ["/p/010", "/p/011"])
    }

    /// A project carrying no backlogged tasks yields no backlog rows.
    func testBacklogRowsEmptyWhenNoBackloggedTasks() {
        let project = makeProject(path: "/p", name: "p", backloggedTasks: [])
        XCTAssertTrue(BrowserViewModel.backlogRows(project).isEmpty)
    }

    /// `backlogRows` carries the owning project's identity onto each row, exactly
    /// as `activeRows` does.
    func testBacklogRowsCarriesProjectIdentity() {
        let project = makeProject(
            path: "/p",
            name: "myproj",
            backloggedTasks: [makeTask(id: "042", status: .pending)]
        )
        let row = BrowserViewModel.backlogRows(project).first
        XCTAssertEqual(row?.projectPath, "/p")
        XCTAssertEqual(row?.projectName, "myproj")
        XCTAssertEqual(row?.id, "/p/042")
    }

    /// `backlogRows` draws from `backloggedTasks`, NOT `activeTasks` — a project
    /// with active tasks but no backlog yields no backlog rows, and vice versa.
    func testBacklogRowsIndependentOfActiveTasks() {
        let project = makeProject(
            path: "/p",
            name: "p",
            activeTasks: [makeTask(id: "001", status: .inProgress)],
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        XCTAssertEqual(BrowserViewModel.backlogRows(project).map(\.id), ["/p/050"])
        XCTAssertEqual(BrowserViewModel.activeRows(project).map(\.id), ["/p/001"])
    }

    // MARK: - (c2) activeRows(matchingType:) — per-card type filter (#076)

    /// A mixed-type project fixture: a bug then a feature in `activeTasks`, so a
    /// type filter can be shown to keep only the matching rows in order.
    private func mixedTypeProject() -> ProjectTasks {
        makeProject(
            path: "/p",
            name: "p",
            activeTasks: [
                makeTask(id: "001", type: .bug, status: .inProgress),
                makeTask(id: "002", type: .feature, status: .pending),
            ]
        )
    }

    /// A `nil` filter is the pass-through case: it returns EVERY active row
    /// unchanged, matching `activeRows(_:)` exactly (same ids, same order).
    func testActiveRowsMatchingNilReturnsAllRows() {
        let project = mixedTypeProject()
        let unfiltered = BrowserViewModel.activeRows(project)
        let filtered = BrowserViewModel.activeRows(project, matchingType: nil)
        XCTAssertEqual(filtered.map(\.id), unfiltered.map(\.id))
        XCTAssertEqual(filtered.map(\.id), ["/p/001", "/p/002"])
    }

    /// A `.bug` filter keeps ONLY the bug row and drops the feature row.
    func testActiveRowsMatchingTypeKeepsOnlyMatchingRows() {
        let filtered = BrowserViewModel.activeRows(mixedTypeProject(), matchingType: .bug)
        XCTAssertEqual(filtered.map(\.id), ["/p/001"])
        XCTAssertEqual(filtered.first?.type, .bug)
    }

    /// A filter for a type absent from `activeTasks` (`.chore` here) yields an
    /// empty array.
    func testActiveRowsMatchingTypeAbsentYieldsEmpty() {
        let filtered = BrowserViewModel.activeRows(mixedTypeProject(), matchingType: .chore)
        XCTAssertTrue(filtered.isEmpty)
    }

    /// A filter that keeps MULTIPLE rows preserves their original order (the
    /// parser's pre-sort), never re-sorting.
    func testActiveRowsMatchingTypePreservesOrderForMultipleMatches() {
        let project = makeProject(
            path: "/p",
            name: "p",
            activeTasks: [
                makeTask(id: "001", type: .bug, status: .inProgress),
                makeTask(id: "002", type: .feature, status: .pending),
                makeTask(id: "003", type: .bug, status: .pending),
            ]
        )
        let filtered = BrowserViewModel.activeRows(project, matchingType: .bug)
        XCTAssertEqual(filtered.map(\.id), ["/p/001", "/p/003"])
    }

    // MARK: - filterRows(matchingType:) — single-project list type filter (#098)

    /// A `nil` filter passes every row through unchanged.
    func testFilterRowsMatchingNilReturnsAllRows() {
        let rows = BrowserViewModel.activeRows(mixedTypeProject())
        let filtered = BrowserViewModel.filterRows(rows, matchingType: nil)
        XCTAssertEqual(filtered.map(\.id), ["/p/001", "/p/002"])
    }

    /// A type filter keeps only matching rows, in their original order.
    func testFilterRowsMatchingTypeKeepsOnlyMatchingRows() {
        let rows = BrowserViewModel.activeRows(mixedTypeProject())
        XCTAssertEqual(BrowserViewModel.filterRows(rows, matchingType: .feature).map(\.id), ["/p/002"])
        XCTAssertTrue(BrowserViewModel.filterRows(rows, matchingType: .chore).isEmpty)
    }

    // MARK: - visibleUnderViewMode (#072/#096: one labelled All / Active view mode)

    /// `.all` keeps every project, including one with NO outstanding work.
    func testVisibleUnderViewModeAllKeepsEmptyProject() {
        let project = makeProject(
            path: "/p",
            name: "p",
            tasks: [makeTask(id: "099", status: .completed)],
            activeTasks: []
        )
        XCTAssertTrue(
            BrowserViewModel.visibleUnderViewMode(project, mode: .all)
        )
    }

    /// `.active` keeps a project that HAS outstanding work.
    func testVisibleUnderViewModeActiveKeepsProjectWithOutstandingWork() {
        let project = makeProject(
            path: "/p",
            name: "p",
            tasks: [makeTask(id: "001", status: .inProgress)],
            activeTasks: [makeTask(id: "001", status: .inProgress)]
        )
        XCTAssertTrue(
            BrowserViewModel.visibleUnderViewMode(project, mode: .active)
        )
    }

    /// `.active` filters out a project with NO outstanding work.
    func testVisibleUnderViewModeActiveFiltersEmptyProject() {
        let project = makeProject(
            path: "/p",
            name: "p",
            tasks: [makeTask(id: "099", status: .completed)],
            activeTasks: []
        )
        XCTAssertFalse(
            BrowserViewModel.visibleUnderViewMode(project, mode: .active)
        )
    }

    /// #096: `ProjectViewMode` is exactly All / Active — `.starred` was dropped
    /// because the sidebar's Favourites section already lists starred projects.
    func testProjectViewModeCasesAreAllAndActive() {
        XCTAssertEqual(ProjectViewMode.allCases, [.all, .active])
        XCTAssertEqual(ProjectViewMode.allCases.map(\.label), ["All", "Active"])
    }

    /// #096: the two-mode cycle flips between `.all` and `.active`.
    func testProjectViewModeNextCyclesBetweenAllAndActive() {
        XCTAssertEqual(ProjectViewMode.all.next, .active)
        XCTAssertEqual(ProjectViewMode.active.next, .all)
    }

    // MARK: - ProjectStackView.stackProjects (#096: the "All projects" card list)

    /// `.active` drops projects without outstanding work, keeping manual order.
    func testStackProjectsAppliesManualOrderAndViewMode() {
        let a = makeProject(path: "/a", name: "a",
                            tasks: [makeTask(id: "001", status: .pending)],
                            activeTasks: [makeTask(id: "001", status: .pending)])
        let b = makeProject(path: "/b", name: "b",
                            tasks: [makeTask(id: "002", status: .completed)])
        let c = makeProject(path: "/c", name: "c",
                            tasks: [makeTask(id: "003", status: .inProgress)],
                            activeTasks: [makeTask(id: "003", status: .inProgress)])
        let result = ProjectStackView.stackProjects(
            [a, b, c],
            manualOrderActive: true,
            order: ["/c", "/b", "/a"],
            viewMode: .active
        )
        XCTAssertEqual(result.map(\.projectPath), ["/c", "/a"])
    }

    /// With no manual order active, `.all` keeps every project in recency order
    /// (the same order `sortByStaleness` produces).
    func testStackProjectsFallsBackToRecencyWithoutManualOrder() {
        let a = makeProject(path: "/a", name: "a")
        let b = makeProject(path: "/b", name: "b")
        let result = ProjectStackView.stackProjects(
            [a, b], manualOrderActive: false, order: ["/b", "/a"], viewMode: .all
        )
        XCTAssertEqual(
            result.map(\.projectPath),
            BrowserViewModel.sortByStaleness([a, b]).map(\.projectPath)
        )
    }

    // MARK: - Cross-project selected-row resolution (mirrors the view)

    /// The view resolves `selectedRowID` by scanning EVERY project's active rows.
    /// A composite id belonging to the SECOND project resolves to that project's
    /// row even though both projects share task id "001".
    func testResolveSelectedRowFindsRowInSecondProject() {
        let row = resolveSelectedRow(twoProjectFixture(), "/proj2/001")
        XCTAssertEqual(row?.id, "/proj2/001")
        XCTAssertEqual(row?.projectPath, "/proj2")
    }

    /// The first project's "001" resolves independently of the second's.
    func testResolveSelectedRowDisambiguatesSharedTaskIdAcrossProjects() {
        let row = resolveSelectedRow(twoProjectFixture(), "/proj1/001")
        XCTAssertEqual(row?.projectPath, "/proj1")
    }

    /// An id present in no project's active rows resolves to `nil`.
    func testResolveSelectedRowReturnsNilForAbsentId() {
        XCTAssertNil(resolveSelectedRow(twoProjectFixture(), "/proj1/999"))
    }

    /// #131: an id belonging to a COMPLETED task now RESOLVES. The `.completed`
    /// smart view lists finished plans (via `completedRows`, which scans
    /// `project.tasks`), and clicking one must open it read-only in the detail
    /// column — so `resolveRow` consults completed rows after active and backlog.
    func testResolveSelectedRowReturnsCompletedTaskRow() {
        // p1's `tasks` includes a completed task excluded from `activeTasks`; its
        // composite id now resolves to the completed row.
        let p1 = makeProject(
            path: "/proj1",
            name: "proj1",
            tasks: [
                makeTask(id: "001", status: .inProgress),
                makeTask(id: "099", status: .completed),
            ],
            activeTasks: [makeTask(id: "001", status: .inProgress)]
        )
        let completed = resolveSelectedRow([p1], "/proj1/099")
        XCTAssertEqual(completed?.id, "/proj1/099")
        XCTAssertEqual(completed?.task.status, .completed)
        XCTAssertNotNil(resolveSelectedRow([p1], "/proj1/001"))
    }

    // MARK: - BrowserViewModel.resolveRow (shared cross-project lookup)

    /// The shared `resolveRow` helper finds a composite id belonging to the
    /// SECOND project even when both projects reuse task id "001".
    func testResolveRowFindsRowInSecondProject() {
        let row = BrowserViewModel.resolveRow(in: twoProjectFixture(), id: "/proj2/001")
        XCTAssertEqual(row?.id, "/proj2/001")
        XCTAssertEqual(row?.projectPath, "/proj2")
    }

    /// `resolveRow` returns `nil` for an id present in no project's active rows.
    func testResolveRowReturnsNilForAbsentId() {
        XCTAssertNil(BrowserViewModel.resolveRow(in: twoProjectFixture(), id: "/proj1/999"))
    }

    /// #077 follow-up: a BACKLOGGED row must resolve too. `ProjectCard`'s
    /// backlog section reuses `planRow`, so a backlogged row carries the same
    /// `OpenDetailOnTap` modifier as an active one and opens the detail pane
    /// with its composite id. But backlogged tasks live in a SEPARATE
    /// `backloggedTasks` collection that is deliberately excluded from
    /// `activeTasks`, so a resolver scanning only `activeRows` can never match
    /// one — the pane fell through to its "Plan not found" placeholder. The
    /// resolver must therefore consult backlog rows as well.
    func testResolveRowFindsBackloggedRow() {
        let project = makeProject(
            path: "/proj1",
            name: "proj1",
            activeTasks: [makeTask(id: "001", status: .inProgress)],
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        let row = BrowserViewModel.resolveRow(in: [project], id: "/proj1/050")
        XCTAssertEqual(row?.id, "/proj1/050")
        XCTAssertEqual(row?.projectPath, "/proj1")
        XCTAssertEqual(row?.task.id, "050")
    }

    /// A backlogged row resolves in the SECOND project even when both projects
    /// reuse the same task id — the composite id disambiguates, exactly as it
    /// does for active rows.
    func testResolveRowFindsBackloggedRowInSecondProject() {
        let p1 = makeProject(
            path: "/proj1",
            name: "proj1",
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        let p2 = makeProject(
            path: "/proj2",
            name: "proj2",
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        let row = BrowserViewModel.resolveRow(in: [p1, p2], id: "/proj2/050")
        XCTAssertEqual(row?.projectPath, "/proj2")
    }

    /// Resolution stays total: an id in neither the active nor the backlog rows
    /// still yields `nil` so the pane shows its placeholder rather than trapping.
    func testResolveRowReturnsNilWhenAbsentFromBothActiveAndBacklog() {
        let project = makeProject(
            path: "/proj1",
            name: "proj1",
            activeTasks: [makeTask(id: "001", status: .inProgress)],
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        XCTAssertNil(BrowserViewModel.resolveRow(in: [project], id: "/proj1/999"))
    }

    /// Active rows take precedence over backlog rows. A task id cannot legitimately
    /// occupy `pending/` and `backlog/` at once (the skills MOVE the file), but if a
    /// stale poll ever surfaced both, the active row is the truthful one — it
    /// reflects the task's live, outstanding state.
    func testResolveRowPrefersActiveRowOverBackloggedDuplicate() {
        let project = makeProject(
            path: "/proj1",
            name: "proj1",
            activeTasks: [makeTask(id: "001", status: .inProgress)],
            backloggedTasks: [makeTask(id: "001", status: .pending)]
        )
        let row = BrowserViewModel.resolveRow(in: [project], id: "/proj1/001")
        XCTAssertEqual(row?.task.status, .inProgress)
    }

    /// #073: the detail pane feeds `BrowserWindow`'s optional `detailRowID`
    /// straight into `PlanDetailView(rowID:)`, so resolution must stay total over
    /// EVERY id the pane can hold, including ids that go stale while the pane is
    /// open (the store re-reads on a 5s poll and a task can complete underneath
    /// it). Resolving against an empty project list — the worst case, every
    /// project gone — must yield `nil` rather than trapping, so the pane falls
    /// back to its "Plan not found" placeholder instead of crashing.
    func testResolveRowReturnsNilWhenEveryProjectDisappears() {
        let id = BrowserViewModel.activeRows(twoProjectFixture()[0])[0].id
        XCTAssertNotNil(BrowserViewModel.resolveRow(in: twoProjectFixture(), id: id))
        XCTAssertNil(BrowserViewModel.resolveRow(in: [], id: id))
    }

    // MARK: - BrowserViewModel.validSelection (detail-column selection, #095)

    /// A selection whose row still resolves (an active row) is kept as-is.
    func testValidSelectionKeepsIDThatStillResolves() {
        XCTAssertEqual(
            BrowserViewModel.validSelection("/proj2/001", in: twoProjectFixture()),
            "/proj2/001"
        )
    }

    /// A backlogged row's id is a valid selection — backlog rows open the
    /// detail column just like active rows.
    func testValidSelectionKeepsBacklogRowID() {
        let project = makeProject(
            path: "/proj1",
            name: "proj1",
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        XCTAssertEqual(
            BrowserViewModel.validSelection("/proj1/050", in: [project]),
            "/proj1/050"
        )
    }

    /// #131: a plan that COMPLETES (drops out of `activeTasks` but is still a
    /// `.completed` task in `project.tasks`) KEEPS its selection — it now opens
    /// read-only in the detail column via the completed-row lookup, so
    /// `validSelection` must not clear it.
    func testValidSelectionKeepsCompletedPlan() {
        let before = makeProject(
            path: "/proj1",
            name: "proj1",
            tasks: [makeTask(id: "001", status: .inProgress)],
            activeTasks: [makeTask(id: "001", status: .inProgress)]
        )
        // After completion the task leaves `activeTasks` but remains in `tasks`
        // with `.completed` status, so it still resolves.
        let after = makeProject(
            path: "/proj1",
            name: "proj1",
            tasks: [makeTask(id: "001", status: .completed)],
            activeTasks: []
        )
        XCTAssertEqual(BrowserViewModel.validSelection("/proj1/001", in: [before]), "/proj1/001")
        XCTAssertEqual(BrowserViewModel.validSelection("/proj1/001", in: [after]), "/proj1/001")
    }

    /// A deleted plan (its id now matches nothing, while siblings remain)
    /// clears the selection.
    func testValidSelectionClearsDeletedPlan() {
        XCTAssertNil(BrowserViewModel.validSelection("/proj1/999", in: twoProjectFixture()))
    }

    /// A deleted backlogged plan clears the selection too.
    func testValidSelectionClearsDeletedBacklogPlan() {
        let project = makeProject(
            path: "/proj1",
            name: "proj1",
            backloggedTasks: [makeTask(id: "050", status: .pending)]
        )
        XCTAssertNil(BrowserViewModel.validSelection("/proj1/051", in: [project]))
    }

    /// When the selected row's project disappears (unlinked), the selection
    /// clears — including the worst case where every project is gone.
    func testValidSelectionClearsWhenProjectIsGone() {
        let remaining = [twoProjectFixture()[1]]
        XCTAssertNil(BrowserViewModel.validSelection("/proj1/001", in: remaining))
        XCTAssertNil(BrowserViewModel.validSelection("/proj1/001", in: []))
    }

    /// No selection stays no selection.
    func testValidSelectionOfNilIsNil() {
        XCTAssertNil(BrowserViewModel.validSelection(nil, in: twoProjectFixture()))
    }

    // MARK: - BrowserViewModel.validSelection capture-awareness (#117)

    /// A synthetic `capture:` selection survives a reload while the runner still
    /// holds that capture (the placeholder dock stays open), even though no row
    /// carries that id.
    func testValidSelectionKeepsHeldCaptureSelection() {
        let capture = "capture:/proj1:ABC"
        let valid = BrowserViewModel.validSelection(
            capture,
            visibleIn: [],
            heldCaptureIDs: [capture],
            captureMigrations: [:]
        )
        XCTAssertEqual(valid, capture)
    }

    /// Once a held capture migrates to its real task id, its selection REMAPS to
    /// the real row id (`path/realID`) so the dock follows the plan.
    func testValidSelectionRemapsMigratedCaptureSelection() {
        let capture = "capture:/proj1:ABC"
        let valid = BrowserViewModel.validSelection(
            capture,
            visibleIn: [makeRow(path: "/proj1", id: "002")],
            heldCaptureIDs: [],
            captureMigrations: [capture: "/proj1/002"]
        )
        XCTAssertEqual(valid, "/proj1/002")
    }

    /// A capture the runner no longer holds (and never migrated) clears, because
    /// no row carries its id.
    func testValidSelectionClearsVanishedCapture() {
        let valid = BrowserViewModel.validSelection(
            "capture:/proj1:ABC",
            visibleIn: [makeRow(path: "/proj1", id: "002")],
            heldCaptureIDs: [],
            captureMigrations: [:]
        )
        XCTAssertNil(valid)
    }

    /// A normal (non-capture) selection falls back to the plain visibility rule.
    func testValidSelectionCaptureAwareFallsBackForPlanRows() {
        let rows = [makeRow(path: "/proj1", id: "001")]
        XCTAssertEqual(
            BrowserViewModel.validSelection("/proj1/001", visibleIn: rows,
                                            heldCaptureIDs: [], captureMigrations: [:]),
            "/proj1/001"
        )
        XCTAssertNil(
            BrowserViewModel.validSelection("/proj1/999", visibleIn: rows,
                                            heldCaptureIDs: [], captureMigrations: [:])
        )
    }

    private func makeRow(path: String, id: String) -> TaskRow {
        TaskRow(projectPath: path, projectName: path, task: makeTask(id: id, status: .pending))
    }

    // MARK: - BrowserViewModel.displayedRows / validSelection(visibleIn:) (#095)

    /// One project with an in-progress, a review, and a backlogged plan — enough
    /// to exercise which rows each sidebar selection displays.
    private func mixedStatusFixture(reviewID: String = "002", reviewStatus: TaskStatus = .review) -> [ProjectTasks] {
        [
            makeProject(
                path: "/proj1",
                name: "proj1",
                activeTasks: [
                    makeTask(id: "001", status: .inProgress),
                    makeTask(id: reviewID, status: reviewStatus),
                ],
                backloggedTasks: [makeTask(id: "050", status: .pending)]
            ),
        ]
    }

    private func displayedIDs(
        _ selection: SidebarSelection,
        _ projects: [ProjectTasks],
        stackProjects: [ProjectTasks]? = nil,
        showBacklog: Bool = false,
        showCompleted: Bool = false
    ) -> [TaskRow.ID] {
        BrowserViewModel.displayedRows(
            for: selection,
            in: projects,
            stackProjects: stackProjects ?? projects,
            showBacklog: showBacklog,
            showCompleted: showCompleted
        ).map(\.id)
    }

    /// A project with active, backlogged, and completed plans. `tasks` holds every
    /// parsed task (the source `completedRows` scans).
    private func completedFixture() -> [ProjectTasks] {
        let active = makeTask(id: "001", status: .inProgress)
        let backlogged = makeTask(id: "050", status: .pending)
        let done = makeTask(id: "090", status: .completed)
        return [
            makeProject(
                path: "/proj1",
                name: "proj1",
                tasks: [active, backlogged, done],
                activeTasks: [active],
                backloggedTasks: [backlogged]
            ),
        ]
    }

    /// A project list includes its completed rows only while they are shown,
    /// after the active and backlog rows.
    func testDisplayedRowsForProjectIncludesCompletedWhenShown() {
        let projects = completedFixture()
        XCTAssertEqual(
            displayedIDs(.project("/proj1"), projects, showCompleted: true),
            ["/proj1/001", "/proj1/090"]
        )
        XCTAssertEqual(
            displayedIDs(.project("/proj1"), projects, showBacklog: true, showCompleted: true),
            ["/proj1/001", "/proj1/050", "/proj1/090"]
        )
    }

    func testDisplayedRowsForProjectExcludesCompletedWhenHidden() {
        let projects = completedFixture()
        XCTAssertEqual(displayedIDs(.project("/proj1"), projects), ["/proj1/001"])
        XCTAssertEqual(
            displayedIDs(.project("/proj1"), projects, showBacklog: true),
            ["/proj1/001", "/proj1/050"]
        )
    }

    /// The completed toggle is scoped to the single-project list: the
    /// all-projects card stack never lists completed rows.
    func testDisplayedRowsForAllProjectsNeverIncludesCompleted() {
        let projects = completedFixture()
        XCTAssertEqual(
            displayedIDs(.allProjects, projects, showCompleted: true),
            ["/proj1/001"]
        )
        XCTAssertEqual(
            displayedIDs(.allProjects, projects, showBacklog: true, showCompleted: true),
            ["/proj1/001", "/proj1/050"]
        )
    }

    /// A smart view displays exactly that view's cross-project rows.
    func testDisplayedRowsForSmartViewMatchesSmartViewRows() {
        let projects = mixedStatusFixture()
        XCTAssertEqual(displayedIDs(.smart(.inProgress), projects), ["/proj1/001"])
        XCTAssertEqual(displayedIDs(.smart(.review), projects), ["/proj1/002"])
        XCTAssertEqual(displayedIDs(.smart(.backlog), projects), ["/proj1/050"])
    }

    /// A project list displays its active rows, plus backlog only when shown.
    func testDisplayedRowsForProjectHonorsShowBacklog() {
        let projects = mixedStatusFixture()
        XCTAssertEqual(displayedIDs(.project("/proj1"), projects), ["/proj1/001", "/proj1/002"])
        XCTAssertEqual(
            displayedIDs(.project("/proj1"), projects, showBacklog: true),
            ["/proj1/001", "/proj1/002", "/proj1/050"]
        )
        XCTAssertEqual(displayedIDs(.project("/missing"), projects), [])
    }

    /// The all-projects card stack displays every STACK project's active rows
    /// (plus backlog when shown) — the grid projects are the view-mode/focus
    /// filtered set, not necessarily every project.
    func testDisplayedRowsForAllProjectsUsesGridProjects() {
        let projects = twoProjectFixture()
        XCTAssertEqual(
            displayedIDs(.allProjects, projects),
            ["/proj1/001", "/proj1/002", "/proj2/001"]
        )
        XCTAssertEqual(
            displayedIDs(.allProjects, projects, stackProjects: [projects[1]]),
            ["/proj2/001"]
        )
        let withBacklog = mixedStatusFixture()
        XCTAssertEqual(
            displayedIDs(.allProjects, withBacklog, showBacklog: true),
            ["/proj1/001", "/proj1/002", "/proj1/050"]
        )
    }

    private func visibleSelection(
        _ id: TaskRow.ID?,
        _ selection: SidebarSelection,
        _ projects: [ProjectTasks],
        showBacklog: Bool = false
    ) -> TaskRow.ID? {
        BrowserViewModel.validSelection(
            id,
            visibleIn: BrowserViewModel.displayedRows(
                for: selection, in: projects, stackProjects: projects,
                showBacklog: showBacklog, showCompleted: false
            )
        )
    }

    /// Switching to a smart view that doesn't list the selected plan unloads it.
    func testSwitchingSmartViewThatHidesSelectionClearsIt() {
        XCTAssertNil(visibleSelection("/proj1/001", .smart(.review), mixedStatusFixture()))
    }

    /// Switching to a view that still lists the selected plan keeps it.
    func testSwitchingToViewThatStillContainsSelectionKeepsIt() {
        let projects = mixedStatusFixture()
        XCTAssertEqual(visibleSelection("/proj1/001", .smart(.inProgress), projects), "/proj1/001")
        XCTAssertEqual(visibleSelection("/proj1/001", .project("/proj1"), projects), "/proj1/001")
    }

    /// A poll that moves the selected plan out of the current smart view
    /// (In Progress -> Review) unloads it.
    func testPollMovingSelectionOutOfSmartViewClearsIt() {
        let before = mixedStatusFixture()
        let after = [
            makeProject(
                path: "/proj1",
                name: "proj1",
                activeTasks: [
                    makeTask(id: "001", status: .review),
                    makeTask(id: "002", status: .review),
                ]
            ),
        ]
        XCTAssertEqual(visibleSelection("/proj1/001", .smart(.inProgress), before), "/proj1/001")
        XCTAssertNil(visibleSelection("/proj1/001", .smart(.inProgress), after))
    }

    /// The card stack / a project list containing the selected plan keeps it;
    /// a backlogged selection survives only while backlog rows are shown.
    func testCardGridAndProjectViewContainingSelectionKeepIt() {
        let projects = mixedStatusFixture()
        XCTAssertEqual(visibleSelection("/proj1/002", .allProjects, projects), "/proj1/002")
        XCTAssertEqual(visibleSelection("/proj1/002", .project("/proj1"), projects), "/proj1/002")
        XCTAssertEqual(
            visibleSelection("/proj1/050", .allProjects, projects, showBacklog: true),
            "/proj1/050"
        )
        XCTAssertNil(visibleSelection("/proj1/050", .allProjects, projects))
    }

    /// No selection stays no selection under any view.
    func testValidSelectionVisibleInOfNilIsNil() {
        XCTAssertNil(visibleSelection(nil, .allProjects, mixedStatusFixture()))
    }

    // MARK: - windowTitle (#104: project name in the window titlebar)

    /// A live `.project(path)` selection titles the window with that project's
    /// `projectName` (already titleized at parse time — used verbatim).
    func testWindowTitleForLiveProjectReturnsProjectName() {
        let projects = [
            makeProject(path: "/proj1", name: "Proj One"),
            makeProject(path: "/proj2", name: "Proj Two"),
        ]
        XCTAssertEqual(BrowserViewModel.windowTitle(for: .project("/proj2"), in: projects), "Proj Two")
    }

    /// `.allProjects` keeps the default "Plans" title.
    func testWindowTitleForAllProjectsIsPlans() {
        let projects = [makeProject(path: "/proj1", name: "Proj One")]
        XCTAssertEqual(BrowserViewModel.windowTitle(for: .allProjects, in: projects), "Plans")
    }

    /// A smart view keeps the default "Plans" title.
    func testWindowTitleForSmartViewIsPlans() {
        let projects = [makeProject(path: "/proj1", name: "Proj One")]
        XCTAssertEqual(BrowserViewModel.windowTitle(for: .smart(.inProgress), in: projects), "Plans")
    }

    /// A stale `.project(path)` whose path is no longer among the live projects
    /// falls back (via `resolve`) to "Plans".
    func testWindowTitleForStaleProjectFallsBackToPlans() {
        let projects = [makeProject(path: "/proj1", name: "Proj One")]
        XCTAssertEqual(BrowserViewModel.windowTitle(for: .project("/gone"), in: projects), "Plans")
    }

    // MARK: - How checklist parsing (read-only render support)

    func testHowStepsParsesDoneAndNotDoneAndStripsPrefix() {
        let body = """
        - [ ] write the test
        - [x] make it pass
        - [X] also done
        some prose that is not a checkbox
        """
        let steps = BrowserViewModel.howSteps(body)
        XCTAssertEqual(steps, [
            .init(text: "write the test", done: false),
            .init(text: "make it pass", done: true),
            .init(text: "also done", done: true),
        ])
    }

    func testParagraphsSplitsOnBlankLines() {
        let body = "first para line one\nfirst para line two\n\nsecond para\n\n\nthird"
        XCTAssertEqual(
            BrowserViewModel.paragraphs(body),
            ["first para line one\nfirst para line two", "second para", "third"]
        )
    }

    // MARK: - Split-view column sizing (#096)

    /// The default window width holds all three columns at their ideal widths,
    /// so the card stack opens at its ideal width rather than being squeezed.
    func testDefaultWindowWidthHoldsAllColumnsAtIdealWidth() {
        XCTAssertGreaterThanOrEqual(
            BrowserWindow.defaultWindowWidth,
            BrowserWindow.sidebarIdealWidth
                + BrowserWindow.contentColumnIdealWidth
                + BrowserWindow.detailIdealWidth
        )
    }

    /// The window minimum still floors at the columns' MINIMUM widths, and the
    /// default window is larger than that minimum.
    func testWindowMinWidthHoldsAllColumnsAtMinimumWidth() {
        XCTAssertGreaterThanOrEqual(
            BrowserWindow.windowMinWidth,
            BrowserWindow.sidebarMinWidth
                + BrowserWindow.contentColumnMinWidth
                + BrowserWindow.detailMinWidth
        )
        XCTAssertLessThan(BrowserWindow.windowMinWidth, BrowserWindow.defaultWindowWidth)
    }

    /// The content column's ideal width sits between its minimum and a single
    /// readable card width — no multi-card ideal any more (#096 dropped the grid).
    func testContentColumnIdealWidthIsAboveMinimum() {
        XCTAssertGreaterThan(BrowserWindow.contentColumnIdealWidth, BrowserWindow.contentColumnMinWidth)
        XCTAssertLessThanOrEqual(BrowserWindow.contentColumnIdealWidth, 600)
    }

    // MARK: - Weekly-usage pill padding (#142)

    /// The weekly-usage pill gets extra side padding on macOS 26+, where toolbar
    /// items render inside glass capsules; older macOS keeps the original 4pt.
    func testUsagePillHorizontalPaddingMatchesOS() {
        let expected: CGFloat
        if #available(macOS 26, *) {
            expected = 12
        } else {
            expected = 4
        }
        XCTAssertEqual(BrowserWindow.usagePillHorizontalPadding, expected)
    }

    /// The stack-only toolbar items (view-mode menu, Sort by Recency) get side
    /// padding on macOS 26+, where their glass capsules otherwise hug the
    /// content; older macOS draws no capsule and stays unpadded.
    func testStackToolbarItemHorizontalPaddingMatchesOS() {
        let expected: CGFloat
        if #available(macOS 26, *) {
            expected = 8
        } else {
            expected = 0
        }
        XCTAssertEqual(ProjectStackView.toolbarItemHorizontalPadding, expected)
    }

    // MARK: - applyManualOrder (manual override ordering)

    /// Projects are ordered exactly as the `order` array dictates when every
    /// project path appears in it.
    func testApplyManualOrderOrdersByOverride() {
        let a = makeProject(path: "/a", name: "alpha")
        let b = makeProject(path: "/b", name: "bravo")
        let c = makeProject(path: "/c", name: "charlie")

        let ordered = BrowserViewModel.applyManualOrder([a, b, c], order: ["/c", "/a", "/b"])

        XCTAssertEqual(ordered.map(\.projectName), ["charlie", "alpha", "bravo"])
    }

    /// New project paths absent from the saved order sort to the TOP, preserving
    /// their original relative order, ahead of the override-listed projects.
    func testApplyManualOrderPutsNewPathsAtTop() {
        let known = makeProject(path: "/known", name: "known")
        let new1 = makeProject(path: "/new1", name: "new1")
        let new2 = makeProject(path: "/new2", name: "new2")

        // Input order: known, new1, new2. Override only lists "/known".
        let ordered = BrowserViewModel.applyManualOrder(
            [known, new1, new2],
            order: ["/known"]
        )

        // New paths lead (stable in original order), known follows.
        XCTAssertEqual(ordered.map(\.projectName), ["new1", "new2", "known"])
    }

    /// Order entries referencing projects that no longer exist are ignored.
    func testApplyManualOrderIgnoresStalePathsInOrder() {
        let a = makeProject(path: "/a", name: "alpha")
        let b = makeProject(path: "/b", name: "bravo")

        let ordered = BrowserViewModel.applyManualOrder(
            [a, b],
            order: ["/gone", "/b", "/also-gone", "/a"]
        )

        XCTAssertEqual(ordered.map(\.projectName), ["bravo", "alpha"])
    }

    /// An empty order returns the projects in their original order (all "new").
    func testApplyManualOrderEmptyOrderPreservesInput() {
        let a = makeProject(path: "/a", name: "alpha")
        let b = makeProject(path: "/b", name: "bravo")

        let ordered = BrowserViewModel.applyManualOrder([a, b], order: [])

        XCTAssertEqual(ordered.map(\.projectName), ["alpha", "bravo"])
    }

    // MARK: - reorder (compute new order after a drag-drop)

    /// Moving a later item BEFORE an earlier target shifts it up.
    func testReorderMovesItemUpBeforeTarget() {
        let result = BrowserViewModel.reorder(
            ["/a", "/b", "/c", "/d"],
            moving: "/d",
            before: "/b"
        )
        XCTAssertEqual(result, ["/a", "/d", "/b", "/c"])
    }

    /// Moving an earlier item BEFORE a later target shifts it down to just ahead
    /// of the target.
    func testReorderMovesItemDownBeforeTarget() {
        let result = BrowserViewModel.reorder(
            ["/a", "/b", "/c", "/d"],
            moving: "/a",
            before: "/d"
        )
        XCTAssertEqual(result, ["/b", "/c", "/a", "/d"])
    }

    /// Dropping an item onto itself leaves the order unchanged.
    func testReorderOntoSelfIsNoOp() {
        let result = BrowserViewModel.reorder(
            ["/a", "/b", "/c"],
            moving: "/b",
            before: "/b"
        )
        XCTAssertEqual(result, ["/a", "/b", "/c"])
    }

    /// A source path not present in the current order leaves it unchanged.
    func testReorderUnknownSourceIsNoOp() {
        let result = BrowserViewModel.reorder(
            ["/a", "/b"],
            moving: "/zzz",
            before: "/a"
        )
        XCTAssertEqual(result, ["/a", "/b"])
    }

    /// A `nil` target (dropped past the last card, no specific target) appends the
    /// moved item to the END of the order.
    func testReorderNilTargetMovesToEnd() {
        let result = BrowserViewModel.reorder(
            ["/a", "/b", "/c"],
            moving: "/a",
            before: nil
        )
        XCTAssertEqual(result, ["/b", "/c", "/a"])
    }

    // MARK: - moveOrder (sidebar Projects `.onMove` -> manual order, #096)

    /// Moving the first row below the third (`.onMove` destination 3) lands it
    /// after the third, matching SwiftUI's `move(fromOffsets:toOffset:)`.
    func testMoveOrderMovesRowDown() {
        let result = BrowserViewModel.moveOrder(
            ["/a", "/b", "/c", "/d"], fromOffsets: IndexSet(integer: 0), toOffset: 3
        )
        XCTAssertEqual(result, ["/b", "/c", "/a", "/d"])
    }

    /// Moving the last row to destination 0 puts it first.
    func testMoveOrderMovesRowToTop() {
        let result = BrowserViewModel.moveOrder(
            ["/a", "/b", "/c"], fromOffsets: IndexSet(integer: 2), toOffset: 0
        )
        XCTAssertEqual(result, ["/c", "/a", "/b"])
    }

    /// Destination == count appends to the end.
    func testMoveOrderMovesRowToEnd() {
        let result = BrowserViewModel.moveOrder(
            ["/a", "/b", "/c"], fromOffsets: IndexSet(integer: 0), toOffset: 3
        )
        XCTAssertEqual(result, ["/b", "/c", "/a"])
    }

    /// Out-of-range offsets (a stale `.onMove` racing a refresh) leave the order
    /// unchanged instead of trapping.
    func testMoveOrderOutOfRangeIsNoOp() {
        let paths = ["/a", "/b"]
        XCTAssertEqual(
            BrowserViewModel.moveOrder(paths, fromOffsets: IndexSet(integer: 5), toOffset: 0),
            paths
        )
        XCTAssertEqual(
            BrowserViewModel.moveOrder(paths, fromOffsets: IndexSet(integer: 0), toOffset: 9),
            paths
        )
    }

    // MARK: - activeCount (sidebar project-row count badge, #108)

    /// The badge count is exactly the project's `activeTasks.count`, and is `0`
    /// for a project with no active tasks (so the row suppresses its badge).
    func testActiveCountReflectsActiveTaskCount() {
        let busy = makeProject(
            path: "/busy",
            name: "busy",
            activeTasks: [
                makeTask(id: "001", status: .inProgress),
                makeTask(id: "002", status: .pending),
                makeTask(id: "003", status: .review)
            ]
        )
        let idle = makeProject(path: "/idle", name: "idle", activeTasks: [])

        XCTAssertEqual(BrowserViewModel.activeCount(busy), 3)
        XCTAssertEqual(BrowserViewModel.activeCount(idle), 0)
    }

    // MARK: - sidebarGlyph (combined Projects section icon, #097)

    /// A starred project's row uses the filled-star glyph; an unstarred one uses
    /// the folder glyph.
    func testSidebarGlyphReflectsStarredState() {
        XCTAssertEqual(BrowserViewModel.sidebarGlyph(starred: true), "star.fill")
        XCTAssertEqual(BrowserViewModel.sidebarGlyph(starred: false), "folder")
    }

    // MARK: - pinStarredFirst (starred projects lead the sidebar list, #097)

    /// Starred projects move above every unstarred project; each group keeps
    /// its incoming (recency / manual) relative order.
    func testPinStarredFirstFloatsStarredAboveOthersStably() {
        let a = makeProject(path: "/a", name: "alpha")
        let b = makeProject(path: "/b", name: "bravo")
        let c = makeProject(path: "/c", name: "charlie")
        let d = makeProject(path: "/d", name: "delta")

        let pinned = BrowserViewModel.pinStarredFirst([a, b, c, d], starred: ["/d", "/b"])

        XCTAssertEqual(pinned.map(\.projectName), ["bravo", "delta", "alpha", "charlie"])
    }

    /// With nothing starred the order is unchanged.
    func testPinStarredFirstWithNoStarsIsIdentity() {
        let a = makeProject(path: "/a", name: "alpha")
        let b = makeProject(path: "/b", name: "bravo")

        let pinned = BrowserViewModel.pinStarredFirst([a, b], starred: [])

        XCTAssertEqual(pinned.map(\.projectName), ["alpha", "bravo"])
    }

    // MARK: - autoScrollTarget (card-stack edge auto-scroll, #096)

    /// Scrolling down steps from the top-visible card to the next one.
    func testAutoScrollTargetStepsDown() {
        XCTAssertEqual(
            ProjectStackView.autoScrollTarget(in: ["/a", "/b", "/c"], current: "/a", direction: .down),
            "/b"
        )
    }

    /// Scrolling up steps to the previous card.
    func testAutoScrollTargetStepsUp() {
        XCTAssertEqual(
            ProjectStackView.autoScrollTarget(in: ["/a", "/b", "/c"], current: "/c", direction: .up),
            "/b"
        )
    }

    /// At either end there is nowhere to go, so the auto-scroll loop stops.
    func testAutoScrollTargetIsNilAtEdges() {
        XCTAssertNil(ProjectStackView.autoScrollTarget(in: ["/a", "/b"], current: "/a", direction: .up))
        XCTAssertNil(ProjectStackView.autoScrollTarget(in: ["/a", "/b"], current: "/b", direction: .down))
        XCTAssertNil(ProjectStackView.autoScrollTarget(in: [], current: nil, direction: .down))
    }

    /// No recorded scroll position means the stack is at its top: down steps to
    /// the second card, up has nowhere to go.
    func testAutoScrollTargetTreatsNilCurrentAsTop() {
        XCTAssertEqual(
            ProjectStackView.autoScrollTarget(in: ["/a", "/b"], current: nil, direction: .down),
            "/b"
        )
        XCTAssertNil(ProjectStackView.autoScrollTarget(in: ["/a", "/b"], current: nil, direction: .up))
    }

    /// A current id that is no longer displayed (filtered out or removed) is
    /// treated as the top too.
    func testAutoScrollTargetTreatsUnknownCurrentAsTop() {
        XCTAssertEqual(
            ProjectStackView.autoScrollTarget(in: ["/a", "/b"], current: "/gone", direction: .down),
            "/b"
        )
    }

    // MARK: - manual-order revert control (#017 step 4)

    /// The toolbar revert control's label reads as a recency-sort affordance so
    /// the user understands tapping it leaves the manual order.
    func testManualOrderRevertLabelDescribesRecencySort() {
        XCTAssertEqual(BrowserViewModel.manualOrderRevertLabel, "Sort by Recency")
    }

    // MARK: - shouldOpenNewPlan (#064: re-entrancy guard for the New Plan sheet)
    //
    // The New Plan sheet's open decision is extracted into a pure static helper so
    // the ⌘N re-present race and the "no projects" guard are unit-testable without
    // the store. It returns `nil` when a request is already active (so a second
    // ⌘N / toolbar tap while the sheet is open is a no-op that never re-seeds the
    // binding and wipes the in-flight draft) or when there are no projects,
    // otherwise a fresh request for the staleness-sorted first (most-recently-
    // touched) project.

    /// No projects → no request to open.
    func testShouldOpenNewPlanNilWhenNoProjects() {
        let result = BrowserWindow.shouldOpenNewPlan(
            currentRequest: nil,
            sortedProjects: []
        )
        XCTAssertNil(result)
    }

    /// A request is already active (the sheet is open) → the guard returns `nil`
    /// so a second ⌘N / toolbar tap does NOT re-present and clobber the draft.
    func testShouldOpenNewPlanNilWhenRequestAlreadyActive() {
        let active = NewPlanRequest(projectPath: "/a")
        let projects = [
            makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-04T12:00:00Z"),
            makeProject(path: "/b", name: "bravo", lastSeen: "2026-01-01T00:00:00Z"),
        ]
        let result = BrowserWindow.shouldOpenNewPlan(
            currentRequest: active,
            sortedProjects: projects
        )
        XCTAssertNil(result)
    }

    /// No active request + projects present → a fresh request targeting the FIRST
    /// (staleness-sorted, most-recently-touched) project.
    func testShouldOpenNewPlanTargetsFirstSortedProjectWhenIdle() {
        let projects = BrowserViewModel.sortByStaleness([
            makeProject(path: "/b", name: "bravo", lastSeen: "2026-01-01T00:00:00Z"),
            makeProject(path: "/a", name: "alpha", lastSeen: "2026-06-04T12:00:00Z"),
        ])
        let result = BrowserWindow.shouldOpenNewPlan(
            currentRequest: nil,
            sortedProjects: projects
        )
        XCTAssertEqual(result?.projectPath, "/a")
    }

    // MARK: - ProjectTasks.hasOutstandingWork (#021)

    /// A project with at least one active (outstanding) task reports work.
    func testHasOutstandingWorkTrueWhenActiveTasksPresent() {
        let project = makeProject(
            path: "/p",
            name: "p",
            activeTasks: [makeTask(id: "001", status: .inProgress)]
        )
        XCTAssertTrue(project.hasOutstandingWork)
    }

    /// A project with no active tasks reports no outstanding work, even when it
    /// carries completed tasks in `tasks`.
    func testHasOutstandingWorkFalseWhenNoActiveTasks() {
        let project = makeProject(
            path: "/p",
            name: "p",
            tasks: [makeTask(id: "099", status: .completed)],
            activeTasks: []
        )
        XCTAssertFalse(project.hasOutstandingWork)
    }

    // MARK: - (#094 Step 1) Smart-view rows + summary counts

    private func makeFailure() -> TaskFailure {
        TaskFailure(
            classification: .error,
            errorMessage: "boom",
            stopReason: nil,
            timestamp: "2026-11-07T10:00:00Z"
        )
    }

    func testSmartViewInProgressRowsAcrossProjects() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress),
                          makeTask(id: "002", status: .review)]
        )
        let b = makeProject(
            path: "/b", name: "B",
            activeTasks: [makeTask(id: "003", status: .inProgress)]
        )
        let rows = BrowserViewModel.rows(in: [a, b], matching: .inProgress)
        XCTAssertEqual(rows.map(\.id), ["/a/001", "/b/003"])
    }

    // MARK: - (#101) activeRunItems: the top-bar live-runs indicator

    /// A run on an existing task resolves to that task's row: its title, its
    /// project name, the mode verb, and the row id to open in the detail column.
    func testActiveRunItemForExistingTaskResolvesItsRow() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", title: "Fix the thing", status: .pending)]
        )
        let items = BrowserViewModel.activeRunItems(
            from: [RunSnapshot(projectPath: "/a", taskID: "001", mode: .elaborate, description: nil)],
            projects: [a]
        )
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].verb, "Elaborating")
        XCTAssertEqual(items[0].title, "Fix the thing")
        XCTAssertEqual(items[0].projectName, "A")
        XCTAssertEqual(items[0].projectPath, "/a")
        XCTAssertEqual(items[0].rowID, "/a/001")
    }

    /// A capture run has no task yet: it shows its description and names its
    /// project. #117: it is now SELECTABLE — its synthetic `capture:` id is a
    /// valid detail selection (the "Capturing…" placeholder + dock), so it
    /// carries that id as its `rowID`.
    func testActiveRunItemForCaptureUsesDescriptionAndSyntheticRow() {
        let a = makeProject(path: "/a", name: "A")
        let items = BrowserViewModel.activeRunItems(
            from: [RunSnapshot(projectPath: "/a", taskID: "capture:/a:XYZ",
                               mode: .captureElaborate, description: "Add dark mode")],
            projects: [a]
        )
        XCTAssertEqual(items.map(\.verb), ["Capturing & elaborating"])
        XCTAssertEqual(items.map(\.title), ["Add dark mode"])
        XCTAssertEqual(items.map(\.projectName), ["A"])
        XCTAssertEqual(items[0].rowID, "capture:/a:XYZ")
    }

    /// A run whose task is not (or no longer) listed falls back to `#id` and the
    /// project path's last component, so the row is never blank.
    func testActiveRunItemFallsBackWhenTaskOrProjectUnknown() {
        let items = BrowserViewModel.activeRunItems(
            from: [RunSnapshot(projectPath: "/x/proj", taskID: "042", mode: .execute, description: nil)],
            projects: []
        )
        XCTAssertEqual(items.map(\.title), ["#042"])
        XCTAssertEqual(items.map(\.projectName), ["proj"])
        XCTAssertNil(items[0].rowID)
    }

    /// Items are ordered by project name then title, so the list is stable
    /// across polls regardless of dictionary order.
    func testActiveRunItemsAreStablyOrdered() {
        let a = makeProject(path: "/a", name: "Alpha",
                            activeTasks: [makeTask(id: "002", title: "Zed"),
                                          makeTask(id: "001", title: "Apple")])
        let b = makeProject(path: "/b", name: "Beta",
                            activeTasks: [makeTask(id: "003", title: "Mid")])
        let items = BrowserViewModel.activeRunItems(
            from: [RunSnapshot(projectPath: "/b", taskID: "003", mode: .execute, description: nil),
                   RunSnapshot(projectPath: "/a", taskID: "002", mode: .execute, description: nil),
                   RunSnapshot(projectPath: "/a", taskID: "001", mode: .execute, description: nil)],
            projects: [a, b]
        )
        XCTAssertEqual(items.map(\.title), ["Apple", "Zed", "Mid"])
    }

    /// A run parked on a question carries `needsInput` and sorts to the top, so
    /// a waiting question is the first thing the popover shows.
    func testActiveRunItemsSurfaceNeedsInputFirst() {
        let a = makeProject(path: "/a", name: "Alpha",
                            activeTasks: [makeTask(id: "001", title: "Apple")])
        let items = BrowserViewModel.activeRunItems(
            from: [RunSnapshot(projectPath: "/a", taskID: "001", mode: .execute, description: nil),
                   RunSnapshot(projectPath: "/z", taskID: "078", mode: .complete,
                               description: nil, needsInput: true)],
            projects: [a]
        )
        XCTAssertEqual(items.map(\.title), ["#078", "Apple"])
        XCTAssertEqual(items.map(\.needsInput), [true, false])
    }

    /// Clicking a parked run answers its question — even when its plan is no
    /// longer listed; otherwise the row opens the plan (or just its project).
    func testActiveRunRowActionAnswersParkedRunsEvenWithoutARow() {
        let parked = ActiveRunItem(id: "k", verb: "Completing", title: "#078", projectName: "P",
                                   projectPath: "/p", rowID: nil, needsInput: true)
        let parkedListed = ActiveRunItem(id: "k2", verb: "Reviewing", title: "T", projectName: "P",
                                         projectPath: "/p", rowID: "/p/001", needsInput: true)
        let busy = ActiveRunItem(id: "k3", verb: "Executing", title: "T", projectName: "P",
                                 projectPath: "/p", rowID: "/p/002", needsInput: false)
        XCTAssertEqual(BrowserViewModel.activeRunRowAction(parked), .answerQuestion)
        XCTAssertEqual(BrowserViewModel.activeRunRowAction(parkedListed), .answerQuestion)
        XCTAssertEqual(BrowserViewModel.activeRunRowAction(busy), .openPlan)
    }

    /// Every run mode has a present-participle verb for the indicator.
    func testRunModeActivityVerbs() {
        XCTAssertEqual(RunMode.execute.activityVerb, "Executing")
        XCTAssertEqual(RunMode.capture.activityVerb, "Capturing")
        XCTAssertEqual(RunMode.executeYolo.activityVerb, "Capturing & executing")
        XCTAssertEqual(RunMode.reElaborate.activityVerb, "Refining")
        XCTAssertEqual(RunMode.delete.activityVerb, "Deleting")
    }

    /// Ready-for-review and in-review are SEPARATE lenses: `.review` holds only
    /// tasks awaiting review, `.inReview` only tasks currently being reviewed.
    func testSmartViewReviewAndInReviewAreDistinctLenses() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .review),
                          makeTask(id: "002", status: .inReview),
                          makeTask(id: "003", status: .inProgress)]
        )
        XCTAssertEqual(BrowserViewModel.rows(in: [a], matching: .review).map(\.id), ["/a/001"])
        XCTAssertEqual(BrowserViewModel.rows(in: [a], matching: .inReview).map(\.id), ["/a/002"])
    }

    func testSmartViewBlockedActiveRowsOnly() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress, isBlocked: true),
                          makeTask(id: "002", status: .inProgress)]
        )
        let rows = BrowserViewModel.rows(in: [a], matching: .blocked)
        XCTAssertEqual(rows.map(\.id), ["/a/001"])
    }

    func testSmartViewFailedActiveRowsOnly() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress, failure: makeFailure()),
                          makeTask(id: "002", status: .inProgress)]
        )
        let rows = BrowserViewModel.rows(in: [a], matching: .failed)
        XCTAssertEqual(rows.map(\.id), ["/a/001"])
    }

    func testSmartViewBacklogRowsAcrossProjects() {
        let a = makeProject(
            path: "/a", name: "A",
            backloggedTasks: [makeTask(id: "009", status: .pending)]
        )
        let b = makeProject(
            path: "/b", name: "B",
            backloggedTasks: [makeTask(id: "010", status: .elaborated)]
        )
        let rows = BrowserViewModel.rows(in: [a, b], matching: .backlog)
        XCTAssertEqual(rows.map(\.id), ["/a/009", "/b/010"])
    }

    /// The Completed smart view lists every project's completed plans in ONE
    /// global newest-first order, interleaving projects rather than grouping
    /// them in project order.
    func testSmartViewCompletedRowsAcrossProjects() {
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "001", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "002", status: .inProgress),
                    makeTask(id: "004", status: .completed, completed: "2026-11-10T09:00")]
        )
        let b = makeProject(
            path: "/b", name: "B",
            tasks: [makeTask(id: "003", status: .completed, completed: "2026-11-05T09:00")]
        )
        let rows = BrowserViewModel.rows(in: [a, b], matching: .completed)
        XCTAssertEqual(rows.map(\.id), ["/a/004", "/b/003", "/a/001"])
    }

    /// A project's completed rows are newest-first by completion stamp, not in
    /// filename order; a date-only stamp parses too.
    func testCompletedRowsNewestFirstWithinProject() {
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "001", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "002", status: .completed, completed: "2026-11-21"),
                    makeTask(id: "003", status: .completed, completed: "2026-11-07T11:48")]
        )
        XCTAssertEqual(BrowserViewModel.completedRows(a).map(\.id),
                       ["/a/002", "/a/003", "/a/001"])
    }

    /// With no (or an unparseable) completion stamp, a row falls back to the
    /// file's modification time.
    func testCompletedRowsFallBackToModified() throws {
        let stamp = "2026-11-10T12:00"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let stampDate = try XCTUnwrap(formatter.date(from: stamp))
        let dayAfter = stampDate.addingTimeInterval(86_400).timeIntervalSinceReferenceDate
        let dayBefore = stampDate.addingTimeInterval(-86_400).timeIntervalSinceReferenceDate
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "001", status: .completed, modified: dayBefore),
                    makeTask(id: "002", status: .completed, completed: stamp),
                    makeTask(id: "003", status: .completed, modified: dayAfter,
                             completed: "not-a-date")]
        )
        XCTAssertEqual(BrowserViewModel.completedRows(a).map(\.id),
                       ["/a/003", "/a/002", "/a/001"])
    }

    /// The completion stamp wins over the modification time when both exist.
    func testCompletedRowsPreferCompletedStampOverModified() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let late = try XCTUnwrap(formatter.date(from: "2026-11-20T00:00"))
            .timeIntervalSinceReferenceDate
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "001", status: .completed, modified: late,
                             completed: "2026-11-01T00:00"),
                    makeTask(id: "002", status: .completed, completed: "2026-11-10T00:00")]
        )
        XCTAssertEqual(BrowserViewModel.completedRows(a).map(\.id), ["/a/002", "/a/001"])
    }

    /// Rows with no usable date at all sort after every dated row.
    func testCompletedRowsDatelessLast() {
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "009", status: .completed),
                    makeTask(id: "001", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "002", status: .completed, completed: "2026-11-02T09:00")]
        )
        XCTAssertEqual(BrowserViewModel.completedRows(a).map(\.id),
                       ["/a/002", "/a/001", "/a/009"])
    }

    /// Equal dates (and dateless rows among themselves) break ties by id,
    /// highest id first, using numeric id order rather than string order.
    func testCompletedRowsTieBreakByIdDescending() {
        let a = makeProject(
            path: "/a", name: "A",
            tasks: [makeTask(id: "099", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "1000", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "100", status: .completed, completed: "2026-11-01T09:00"),
                    makeTask(id: "005", status: .completed),
                    makeTask(id: "007", status: .completed)]
        )
        XCTAssertEqual(BrowserViewModel.completedRows(a).map(\.id),
                       ["/a/1000", "/a/100", "/a/099", "/a/007", "/a/005"])
    }

    func testSmartViewLabelsAndVocabulary() {
        XCTAssertEqual(SmartView.inProgress.label, TaskStatus.inProgress.filterLabel)
        XCTAssertEqual(SmartView.review.label, "Ready for review")
        XCTAssertEqual(SmartView.inReview.label, "In review")
        XCTAssertEqual(SmartView.inProgress.symbolName, TaskStatus.inProgress.symbolName)
        XCTAssertEqual(SmartView.review.symbolName, TaskStatus.review.symbolName)
        XCTAssertEqual(SmartView.inReview.symbolName, TaskStatus.inReview.symbolName)
        XCTAssertEqual(SmartView.review.color, TaskStatus.review.glanceColor)
        XCTAssertEqual(SmartView.inReview.color, TaskStatus.inReview.glanceColor)
        XCTAssertEqual(SmartView.blocked.symbolName, TaskStatusIndicator.blockedSymbol)
        XCTAssertEqual(SmartView.failed.symbolName, TaskStatusIndicator.failureSymbol)
        XCTAssertNotEqual(SmartView.blocked.symbolName, SmartView.failed.symbolName)
        XCTAssertEqual(SmartView.completed.label, TaskStatus.completed.filterLabel)
        XCTAssertEqual(SmartView.completed.symbolName, TaskStatus.completed.symbolName)
        XCTAssertEqual(SmartView.completed.color, TaskStatus.completed.glanceColor)
        // Non-empty labels/icons across every case (totality guard).
        for view in SmartView.allCases {
            XCTAssertFalse(view.label.isEmpty, "empty label for \(view)")
            XCTAssertFalse(view.symbolName.isEmpty, "empty symbol for \(view)")
        }
    }

    // MARK: - (#102) Status smart-view reorder + Pending + All Plans lenses

    /// Sidebar display order IS `SmartView.allCases` order: All Plans first, then
    /// Ready for review and In review, then Pending, In progress, Blocked, Failed,
    /// Backlog.
    func testSmartViewAllCasesOrder() {
        XCTAssertEqual(
            SmartView.allCases,
            [.all, .review, .inReview, .pending, .inProgress, .blocked, .failed, .backlog, .completed]
        )
    }

    /// Status lenses with a zero count are hidden from the sidebar; All Plans is
    /// always listed. Order follows `allCases`.
    func testVisibleSmartViewsHidesEmptyLenses() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .review),
                          makeTask(id: "002", status: .inProgress, isBlocked: true)]
        )
        XCTAssertEqual(
            BrowserViewModel.visibleSmartViews(in: [a], selection: .allProjects),
            [.all, .review, .inProgress, .blocked]
        )
        XCTAssertEqual(
            BrowserViewModel.visibleSmartViews(in: [], selection: .allProjects),
            [.all]
        )
    }

    /// The currently selected lens stays listed even at a zero count, so the
    /// sidebar selection never vanishes out from under the user.
    func testVisibleSmartViewsKeepsSelectedEmptyLens() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .review)]
        )
        XCTAssertEqual(
            BrowserViewModel.visibleSmartViews(in: [a], selection: .smart(.failed)),
            [.all, .review, .failed]
        )
    }

    /// The Pending lens returns only active rows whose status is `.pending`,
    /// across every project, preserving project + parser order.
    func testSmartViewPendingActiveRowsAcrossProjects() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .pending),
                          makeTask(id: "002", status: .inProgress)]
        )
        let b = makeProject(
            path: "/b", name: "B",
            activeTasks: [makeTask(id: "003", status: .pending)]
        )
        let rows = BrowserViewModel.rows(in: [a, b], matching: .pending)
        XCTAssertEqual(rows.map(\.id), ["/a/001", "/b/003"])
    }

    /// The All Plans lens returns every active row across projects — every
    /// non-completed status — preserving project order then parser order.
    func testSmartViewAllReturnsEveryActiveRowAcrossProjects() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .pending),
                          makeTask(id: "002", status: .inProgress),
                          makeTask(id: "003", status: .review)]
        )
        let b = makeProject(
            path: "/b", name: "B",
            activeTasks: [makeTask(id: "004", status: .inReview),
                          makeTask(id: "005", status: .elaborated)]
        )
        let rows = BrowserViewModel.rows(in: [a, b], matching: .all)
        XCTAssertEqual(rows.map(\.id), ["/a/001", "/a/002", "/a/003", "/b/004", "/b/005"])
    }

    /// Pending reuses the shared status label; All Plans reads "All Plans".
    func testSmartViewPendingAndAllLabels() {
        XCTAssertEqual(SmartView.pending.label, TaskStatus.pending.filterLabel)
        XCTAssertEqual(SmartView.all.label, "All Plans")
    }

    // MARK: - (#094 Step 2) Task staleness / sorting / grouping

    func testTaskStalenessUsesModifiedWhenPresent() {
        let t = makeTask(id: "001", modified: 1000)
        XCTAssertEqual(
            BrowserViewModel.taskStalenessDate(t),
            Date(timeIntervalSinceReferenceDate: 1000)
        )
    }

    func testTaskStalenessFallsBackToCreatedISOMinute() {
        let t = makeTask(id: "001", modified: nil, created: "2026-11-07T11:48")
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm"
        fmt.timeZone = TimeZone(identifier: "UTC")
        // Only assert it is non-nil and parses — exact TZ handling is internal.
        XCTAssertNotNil(BrowserViewModel.taskStalenessDate(t))
    }

    func testTaskStalenessFallsBackToCreatedDateOnly() {
        let t = makeTask(id: "001", modified: nil, created: "2026-11-07")
        XCTAssertNotNil(BrowserViewModel.taskStalenessDate(t))
    }

    func testTaskStalenessNilWhenNoDate() {
        let t = makeTask(id: "001", modified: nil, created: nil)
        XCTAssertNil(BrowserViewModel.taskStalenessDate(t))
        let garbage = makeTask(id: "002", modified: nil, created: "not-a-date")
        XCTAssertNil(BrowserViewModel.taskStalenessDate(garbage))
    }

    private func rows(_ project: ProjectTasks) -> [TaskRow] {
        BrowserViewModel.activeRows(project)
    }

    func testSortRowsByStatusPriority() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .pending),
                          makeTask(id: "002", status: .inReview),
                          makeTask(id: "003", status: .inProgress)]
        )
        let sorted = BrowserViewModel.sortRows(rows(a), by: .status)
        // Higher activePriority first: in-review(5) > in-progress(3) > pending(1)
        XCTAssertEqual(sorted.map(\.id), ["/a/002", "/a/003", "/a/001"])
    }

    func testSortRowsByProjectName() {
        let a = makeProject(path: "/a", name: "Zed",
                            activeTasks: [makeTask(id: "001", status: .inProgress)])
        let b = makeProject(path: "/b", name: "Alpha",
                            activeTasks: [makeTask(id: "002", status: .inProgress)])
        let all = rows(a) + rows(b)
        let sorted = BrowserViewModel.sortRows(all, by: .project)
        XCTAssertEqual(sorted.map(\.projectName), ["Alpha", "Zed"])
    }

    func testSortRowsByStalenessNewestFirstNilLast() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress, modified: 100),
                          makeTask(id: "002", status: .inProgress, modified: 900),
                          makeTask(id: "003", status: .inProgress, modified: nil, created: nil)]
        )
        let sorted = BrowserViewModel.sortRows(rows(a), by: .staleness)
        // Newest first (900 > 100), the dateless row last.
        XCTAssertEqual(sorted.map(\.id), ["/a/002", "/a/001", "/a/003"])
    }

    func testSortRowsByStalenessStableForTies() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress, modified: 500),
                          makeTask(id: "002", status: .inProgress, modified: 500)]
        )
        let sorted = BrowserViewModel.sortRows(rows(a), by: .staleness)
        XCTAssertEqual(sorted.map(\.id), ["/a/001", "/a/002"])
    }

    func testSortRowsByStalenessUsesCreatedFallback() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .inProgress, modified: nil, created: "2026-11-01T09:00"),
                          makeTask(id: "002", status: .inProgress, modified: nil, created: "2026-11-07T11:48")]
        )
        let sorted = BrowserViewModel.sortRows(rows(a), by: .staleness)
        XCTAssertEqual(sorted.map(\.id), ["/a/002", "/a/001"])
    }

    func testGroupRowsByStatusCombinesReview() {
        let a = makeProject(
            path: "/a", name: "A",
            activeTasks: [makeTask(id: "001", status: .review),
                          makeTask(id: "002", status: .inReview),
                          makeTask(id: "003", status: .inProgress)]
        )
        let groups = BrowserViewModel.groupRows(rows(a), by: .status)
        // Review + in-review collapse into one "Review" section.
        let reviewSection = groups.first { $0.title == "Review" }
        XCTAssertNotNil(reviewSection)
        XCTAssertEqual(Set(reviewSection?.rows.map(\.id) ?? []), ["/a/001", "/a/002"])
        XCTAssertTrue(groups.contains { $0.title == TaskStatus.inProgress.filterLabel })
    }

    func testGroupRowsByProject() {
        let a = makeProject(path: "/a", name: "Alpha",
                            activeTasks: [makeTask(id: "001", status: .inProgress)])
        let b = makeProject(path: "/b", name: "Beta",
                            activeTasks: [makeTask(id: "002", status: .inProgress)])
        let groups = BrowserViewModel.groupRows(rows(a) + rows(b), by: .project)
        XCTAssertEqual(groups.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(groups.first?.rows.map(\.id), ["/a/001"])
    }

    // MARK: - (#094 Step 3) SidebarSelection encoding + fallback

    func testSidebarSelectionAllRoundTrip() {
        let sel = SidebarSelection.allProjects
        XCTAssertEqual(sel.encoded, "all")
        XCTAssertEqual(SidebarSelection(encoded: "all"), .allProjects)
    }

    func testSidebarSelectionSmartRoundTrip() {
        for view in SmartView.allCases {
            let sel = SidebarSelection.smart(view)
            XCTAssertEqual(SidebarSelection(encoded: sel.encoded), sel)
        }
    }

    func testSidebarSelectionProjectRoundTripWithColonAndSlash() {
        let path = "/Users/x/My:Weird/Path"
        let sel = SidebarSelection.project(path)
        XCTAssertEqual(sel.encoded, "project:\(path)")
        XCTAssertEqual(SidebarSelection(encoded: sel.encoded), .project(path))
    }

    func testSidebarSelectionDecodeRejectsGarbage() {
        XCTAssertNil(SidebarSelection(encoded: "bogus"))
        XCTAssertNil(SidebarSelection(encoded: "smart:nope"))
    }

    func testResolveFallsBackToAllWhenProjectMissing() {
        let a = makeProject(path: "/a", name: "A")
        let resolved = BrowserViewModel.resolve(.project("/gone"), in: [a])
        XCTAssertEqual(resolved, .allProjects)
    }

    func testResolveKeepsLiveProject() {
        let a = makeProject(path: "/a", name: "A")
        let resolved = BrowserViewModel.resolve(.project("/a"), in: [a])
        XCTAssertEqual(resolved, .project("/a"))
    }

    func testResolveKeepsSmartAndAll() {
        let a = makeProject(path: "/a", name: "A")
        XCTAssertEqual(BrowserViewModel.resolve(.allProjects, in: [a]), .allProjects)
        XCTAssertEqual(
            BrowserViewModel.resolve(.smart(.inProgress), in: [a]),
            .smart(.inProgress)
        )
    }

    // MARK: - blockers(for:in:) (#135)

    /// A blocked task's UNMET blockers resolve to `(id, title)` pairs in
    /// `blockedBy` order; the title is looked up from the project's tasks.
    func testBlockersReturnsIdTitlePairsInOrder() {
        let blocked = makeTask(id: "003", status: .pending, isBlocked: true,
                               blockedBy: ["001", "002"])
        let one = makeTask(id: "001", title: "Add auth", status: .pending)
        let two = makeTask(id: "002", title: "Set up DB", status: .pending)
        let project = makeProject(path: "/a", name: "A", tasks: [blocked, one, two])

        let result = BrowserViewModel.blockers(for: blocked, in: project)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].id, "001")
        XCTAssertEqual(result[0].title, "Add auth")
        XCTAssertEqual(result[1].id, "002")
        XCTAssertEqual(result[1].title, "Set up DB")
    }

    /// A blocker id whose task is under `completed/` (`isCompletedDir == true`)
    /// is MET and therefore EXCLUDED from the result.
    func testBlockersExcludesCompletedBlockers() {
        let blocked = makeTask(id: "003", isBlocked: true, blockedBy: ["001", "002"])
        let doneOne = makeTask(id: "001", title: "Done", isCompletedDir: true)
        let openTwo = makeTask(id: "002", title: "Open")
        let project = makeProject(path: "/a", name: "A",
                                  tasks: [blocked, doneOne, openTwo])

        let result = BrowserViewModel.blockers(for: blocked, in: project)
        XCTAssertEqual(result.map(\.id), ["002"])
        XCTAssertEqual(result.map(\.title), ["Open"])
    }

    /// A `blockedBy` id with no matching task in the project yields `title == nil`
    /// but is still listed (unmet by default).
    func testBlockersTitleNilWhenIdNotFound() {
        let blocked = makeTask(id: "003", isBlocked: true, blockedBy: ["999"])
        let project = makeProject(path: "/a", name: "A", tasks: [blocked])

        let result = BrowserViewModel.blockers(for: blocked, in: project)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, "999")
        XCTAssertNil(result[0].title)
    }

    /// A task with no blockers yields an empty list.
    func testBlockersEmptyWhenNoBlockedBy() {
        let task = makeTask(id: "001", status: .pending)
        let project = makeProject(path: "/a", name: "A", tasks: [task])
        XCTAssertTrue(BrowserViewModel.blockers(for: task, in: project).isEmpty)
    }

    /// A task whose every blocker is completed yields an empty list.
    func testBlockersEmptyWhenAllBlockersCompleted() {
        let task = makeTask(id: "003", blockedBy: ["001", "002"])
        let doneOne = makeTask(id: "001", isCompletedDir: true)
        let doneTwo = makeTask(id: "002", isCompletedDir: true)
        let project = makeProject(path: "/a", name: "A",
                                  tasks: [task, doneOne, doneTwo])
        XCTAssertTrue(BrowserViewModel.blockers(for: task, in: project).isEmpty)
    }
}
