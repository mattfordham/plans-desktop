# Color code projects. Use a colored pill style for each project. This will distinguish projects in sidebar and in "all plans" lists

**ID:** 138
**Created:** 2026-12-03T19:43
**Type:** feature
**Status:** in-progress
**Branch:** feature/138-color-code-projects-use-a-colored-pill
**Worktree:** /Users/matt/Work/Open Source/plans-desktop/.worktrees/138-color-code-projects-use-a-colored-pill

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
- [ ] Step 1: Write failing XCTest `Tests/PlansTests/ProjectColorTests.swift` — deterministic color for the same project path across calls, stable (non-randomized) hashing, distinct sample paths spread across the palette, palette size ≥ 8
- [ ] Step 2: Implement `Sources/Plans/ProjectColor.swift`: curated fixed-hex palette (~10 hues distinguishable from the status palette) + pure `projectColor(forPath:)` using a stable FNV-1a hash (never Swift's seeded `Hasher`), reusing `Color(hex:)`; make tests pass
- [ ] Step 3: Add a reusable, measurement-free `ProjectPill` view (name + path → capsule with `color.opacity(0.15)` fill and colored text, `lineLimit(1)`/tail truncation), mirroring the `PlanDetailView` status-pill idiom
- [ ] Step 4: Wire the pill into `BrowserWindow.projectRow(_:)` (sidebar Projects section), keyed by `project.projectPath`
- [ ] Step 5: Wire the pill into `TaskListView`'s `showsProjectLabel` branch (cross-project "all plans" lists), keeping the fixed `projectLabelWidth` column and truncation so layout doesn't shift
- [ ] Step 6: Run targeted tests (`swift test --filter ProjectColorTests`) and `swift build`; fix any fallout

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
_To be filled during execution_

## Changes
_To be filled during execution_

## Notes
_Additional context_
