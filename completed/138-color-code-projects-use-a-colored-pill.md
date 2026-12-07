# Color code projects. Use a colored pill style for each project. This will distinguish projects in sidebar and in "all plans" lists

**ID:** 138
**Created:** 2026-12-03T19:43
**Type:** feature
**Status:** completed
**Completed:** 2026-12-07T10:45
**Branch:** feature/138-color-code-projects-use-a-colored-pill

## What
Color code projects. Use a colored pill style for each project. This will distinguish projects in sidebar and in "all plans" lists

## Why
Adds value by giving every project a stable visual identity: in the sidebar's Projects section and in cross-project ("all plans") task lists, rows from different projects currently look identical except for their text label. A per-project colored pill lets the eye group and distinguish projects at a glance.

## How Summary
Add a centralized per-project color vocabulary (a curated fixed-hex palette plus a deterministic stable-hash of `projectPath` → palette index, mirroring `TaskStatus+Glance.swift`), a small measurement-free `ProjectPill` capsule view mirroring the existing status-pill idiom, and wire it into the two required surfaces: sidebar project rows and the project-label column of cross-project task lists.

**Files of note:**
- `Sources/Plans/ProjectColor.swift` (new) — palette + stable `projectColor(forPath:)` helper
- `Sources/Plans/BrowserWindow.swift` — sidebar `projectRow(_:)` gains the pill
- `Sources/Plans/TaskListView.swift` — `showsProjectLabel` column renders the pill
- `Sources/Plans/TaskStatus+Glance.swift` — pattern template; home of `Color(hex:)` to reuse
- `Tests/PlansTests/ProjectColorTests.swift` (new) — determinism/palette tests

## How
- [x] Step 1: Write failing XCTest `Tests/PlansTests/ProjectColorTests.swift` — deterministic color for the same project path across calls, stable (non-randomized) hashing, distinct sample paths spread across the palette, palette size ≥ 8
- [x] Step 2: Implement `Sources/Plans/ProjectColor.swift`: curated fixed-hex palette (~10 hues distinguishable from the status palette) + pure `projectColor(forPath:)` using a stable FNV-1a hash (never Swift's seeded `Hasher`), reusing `Color(hex:)`; make tests pass
- [x] Step 3: Add a reusable, measurement-free `ProjectPill` view (name + path → capsule with `color.opacity(0.15)` fill and colored text, `lineLimit(1)`/tail truncation), mirroring the `PlanDetailView` status-pill idiom
- [x] Step 4: Wire the pill into `BrowserWindow.projectRow(_:)` (sidebar Projects section), keyed by `project.projectPath`
- [x] Step 5: Wire the pill into `TaskListView`'s `showsProjectLabel` branch (cross-project "all plans" lists), keeping the fixed `projectLabelWidth` column and truncation so layout doesn't shift
- [x] Step 6: Run targeted tests (`swift test --filter ProjectColorTests`) and `swift build`; fix any fallout

## Verification
- `swift test --filter ProjectColorTests` passes; `swift build` succeeds
- Sidebar Projects rows show each project name in its colored pill; colors are stable across app relaunches
- Cross-project smart-view ("all plans") task lists show the project label as the same colored pill per project, without layout shift in the fixed-width column
- No self-measuring views introduced (no GeometryReader/size feedback) in card-stack-adjacent code (#096)

## Impact Scope

### Files to Modify
- [ ] `Sources/Plans/ProjectColor.swift` — NEW: palette + stable path→color helper (+ `ProjectPill` view)
- [ ] `Sources/Plans/BrowserWindow.swift` — sidebar `projectRow(_:)` renders the pill
- [ ] `Sources/Plans/TaskListView.swift` — project-label column renders the pill
- [ ] `Tests/PlansTests/ProjectColorTests.swift` — NEW: determinism/palette tests

### Related Files (may need updates)
- `Sources/Plans/TaskStatus+Glance.swift` — `Color(hex:)` lives here; project palette must stay visually distinct from status hues
- `Sources/Plans/ProjectCard.swift` / `MenuBarView.swift` / `PlanDetailView.swift` — optional secondary surfaces, out of v1 scope
- `desktop-app-spec.md` — spec may document the new color vocabulary

### Endpoints/UI Affected
- Browser window sidebar (Projects section rows) — colored pills
- Cross-project smart-view task lists — project label column becomes colored pills

## Assumptions

### Initial (from elaboration)
- [low] Scope limited to the two surfaces the task names: sidebar project rows and cross-project task-list project labels. Project cards, menu bar, and plan-detail eyebrow are left unchanged for v1. **Why:** the What names exactly these two surfaces; research flagged the others as optional.
- [low] Colors are deterministically auto-assigned (stable FNV-1a hash of `projectPath` → fixed palette), not user-chosen; no persistence added. **Why:** zero-persistence approach matches the codebase's curated fixed-palette philosophy; user override can be added later via the `starredProjectPaths` UserDefaults pattern.
- [high] Pill rendering mirrors the existing status-pill idiom (capsule, `color.opacity(0.15)` fill, colored text). **Why:** the task title says "colored pill style" and `PlanDetailView`'s status pill is the established idiom in this codebase.
- [low] Palette collisions are acceptable: with ~10 curated hues, two projects may share a color when more than ~10 projects are registered. **Why:** a curated distinguishable palette beats generated hues for legibility; collisions only reduce (not break) the distinguishing value.

### Discovered during execution
- [low] Chose 10 specific Gruvbox-derived accent hexes for the project palette, deliberately avoiding the status palette's gray/teal/amber/blue/pink/green and the alarm red (0xcc6666). **Why:** the task asked for ~10 hues distinguishable from the status palette; these are spread around the wheel and sit in the Gruvbox family already established by the status palette for a consistent look.
- [low] Exposed the mapping as a pure-static enum namespace `ProjectColor` with `palette`, `paletteCount`, `paletteIndex(forPath:)`, and `color(forPath:)` (rather than the task's suggested free function `projectColor(forPath:)`). **Why:** the segment guidance explicitly offered the enum-namespace option and said asserting on the palette index is fine; an integer index is far easier to unit-test deterministically than SwiftUI `Color` equality.
- [high] Tests assert determinism via the integer `paletteIndex` (plus a pinned independent FNV-1a recomputation to prove no seeded `Hasher` is used) rather than comparing `Color` values. **Why:** segment guidance and the existing `TaskStatusGlanceTests` pattern; `Color` equality is awkward/fragile.
- [low] In the sidebar `projectRow`, kept the starred/folder glyph as the `Label` icon and put the `ProjectPill` in the `Label` title slot (glyph + pill), rather than replacing the glyph entirely or dropping the pill alongside a plain `Text`. **Why:** the step required preserving the starred affordance; using `Label`'s icon/title split keeps the existing glyph, selection `.tag`, and trailing count layout untouched while swapping only the name rendering for the pill.
- [low] In `TaskListView`'s `showsProjectLabel` branch, replaced the leading `Text(row.projectName)` with `ProjectPill(name:path:)` keyed by `row.projectPath`, keeping the same `.frame(width: projectLabelWidth, alignment: .leading)` and `OpenDetailOnTap` modifier, and dropped the now-redundant `.font/.foregroundStyle/.lineLimit/.truncationMode` (the pill owns its own styling and truncation). **Why:** the step required the fixed column width and truncation to be preserved so columns don't shift; the pill already does `lineLimit(1)` + tail truncation internally, so leaving the old text modifiers would be dead code.

## Changes
- Added `Sources/Plans/ProjectColor.swift` (new): `ProjectColor` enum namespace with a curated, doc-commented 10-entry hex palette (Gruvbox-family accents, distinct from status/alarm hues), seedless FNV-1a 32-bit `paletteIndex(forPath:)`, `color(forPath:)` reusing `Color(hex:)`, plus the measurement-free `ProjectPill` capsule view (`color.opacity(0.15)` fill, colored text, `lineLimit(1)` + tail truncation).
- Added `Tests/PlansTests/ProjectColorTests.swift` (new): 8 tests — determinism (index + color), single-char sensitivity, pinned independent FNV-1a recomputation (proves no seeded `Hasher`), in-bounds edge-case paths, palette size ≥ 8, `paletteCount` consistency, spread across ≥ 5 hues over 40 paths. `swift test --filter ProjectColorTests`: 8/8 pass; `swift build` clean.
- Modified `Sources/Plans/BrowserWindow.swift`: sidebar `projectRow(_:)` now renders `Label { ProjectPill(name:path:) } icon: { sidebar glyph }` — starred/folder glyph, selection `.tag`, trailing active-count, and drag reorder preserved; only the name rendering swapped for the pill.
- Modified `Sources/Plans/TaskListView.swift`: `showsProjectLabel` branch renders `ProjectPill(name: row.projectName, path: row.projectPath)` in the same fixed `.frame(width: projectLabelWidth, alignment: .leading)` column with `OpenDetailOnTap` preserved; redundant text modifiers removed (pill owns its styling/truncation).
- Final verification: `swift test --filter ProjectColorTests` 8/8 pass; `swift build` clean, no warnings.
- Review follow-ups (2026-12-07): replaced the palette with ten bright accents that clear 4.5:1 contrast on a dark background (test-asserted); pill shape changed from a capsule to a 5pt rounded rectangle; the pill renders solid with dark text on a selected row; added a right-click "Color" submenu on sidebar project rows (Automatic or one of the ten hues), persisted per project in UserDefaults via `PlansStore.projectColorOverrides` and resolved by `ProjectColor.paletteIndex(forPath:overrides:)`.

## Notes
_Additional context_
