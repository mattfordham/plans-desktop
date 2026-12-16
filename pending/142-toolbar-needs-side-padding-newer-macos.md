# Toolbar needs side padding on newer macOS

**ID:** 142
**Created:** 2026-12-16T15:10
**Type:** bug
**Status:** review
**Branch:** fix/142-toolbar-needs-side-padding-newer-macos

## What
On newer versions of macOS. This UI needs padding on the sides.

(Reported with a screenshot of the browser window toolbar: the archive/backlog
glyph button and the weekly-usage pill — "65% left · Resets Fri" — sit flush to
the window edges, with content touching/clipping at the sides on newer macOS.)

## Why
Improves the browser window's visual polish on newer macOS (Tahoe / macOS 26),
where the leading archive-glyph button and the trailing weekly-usage pill hug the
window edges because the app relies entirely on the OS default toolbar edge
inset, which tightened on macOS 26. Adding a small edge inset restores a
comfortable margin without regressing the correct spacing on macOS 15.

## How Summary
The browser toolbar never applies an explicit leading/trailing edge inset — it
defers to the OS default, which shrank on macOS 26 so the first and last toolbar
items now hug the window edges. Add a small, version-gated horizontal inset to
the leading-most toolbar item (the "New Plan" button) and the trailing-most item
(the `WeeklyUsageView` pill), gated behind `if #available(macOS 26, *)` so macOS
15 rendering is unchanged. The inset amount lives in a pure, testable helper on
`BrowserWindow` (measurement-free, per the #096 layout-loop house rule).

**Files of note:**
- `Sources/Plans/BrowserWindow.swift` — declares both toolbars (root items incl.
  New Plan at the leading edge; detail-column `WeeklyUsageView` at the trailing
  edge with the existing `.padding(.horizontal, 4)`); add the version-gated edge
  inset and the pure helper here.
- `Sources/Plans/WeeklyUsage.swift` — `WeeklyUsageView`, the trailing pill
  (`.fixedSize()`, no intrinsic edge margin) — reference only; padding stays at
  the call site.
- `Sources/Plans/PlansApp.swift` — window/scene definition; confirms NO custom
  `windowToolbarStyle`/titlebar config strips insets (reference only).
- `Tests/PlansTests/BrowserWindowTests.swift` — pure-value test target; add a
  test for the new edge-inset helper here.

## Diagnosis

**Most likely:** macOS 26 tightened the default toolbar edge spacing, and the app
relies entirely on that default — no explicit leading/trailing edge inset is
applied to the first/last toolbar items (`Sources/Plans/BrowserWindow.swift:114`
for the trailing usage pill, `:193`/`:221` for the leading items;
`Sources/Plans/PlansApp.swift:153` applies no window/toolbar style). Both edges
regress together and only on newer macOS, which matches the symptom.
**Evidence:** No `.windowStyle` / `windowToolbarStyle` / `.toolbarBackground` /
titlebar config exists anywhere in `Sources/`, so the style is the system
default; the trailing pill's only margin is a 4pt `.padding(.horizontal, 4)`
(`BrowserWindow.swift:119`) inside a `.fixedSize()` HStack, and the leading
archivebox/New-Plan items have no app-applied padding at all.
**Confidence:** high

**Alternative:** The usage pill's own 4pt padding is simply insufficient
(`BrowserWindow.swift:119`) — but this explains only the trailing edge, not the
leading archive glyph being flush, so it is at most a partial cause. —
**Confidence:** medium

**Alternative:** A custom window toolbar style strips default insets
(`PlansApp.swift:153`) — excluded: no such style exists in the codebase. —
**Confidence:** low

**To confirm:** Run the browser window on macOS 26 and measure the gap between
the window's left edge and the leading toolbar glyph, and the right edge and the
usage pill — confirm both are flush/too tight on macOS 26 but comfortable on
macOS 15, so a version-gated edge inset (not just a bigger pill padding) is the
right fix.

## How
- [ ] 👁 Step 1: Confirm the symptom on macOS 26 — run the browser window and
  observe the leading archive/New-Plan glyph and the trailing "65% left · Resets
  Fri" pill hugging the window edges, then confirm macOS 15 renders a comfortable
  margin (confirms the Diagnosis before the fix). Observation needed before the
  fix amount is finalized.
- [x] Step 2: Add a pure, measurement-free helper to `BrowserWindow` (e.g.
  `static var toolbarEdgeInset: CGFloat`) that returns a small positive inset
  (≈8pt) on macOS 26+ via `if #available(macOS 26, *)` and `0` otherwise — no
  `GeometryReader`/window-size measurement (respects the #096 layout-loop rule).
- [x] Step 3: Write a unit test in `Tests/PlansTests/BrowserWindowTests.swift`
  asserting the helper returns `0` below macOS 26 and the positive inset on
  macOS 26+ (test what is reachable at the current build-time OS; assert the
  value is non-negative and matches the expected constant for the running OS).
- [x] Step 4: Apply the helper's inset to the toolbar edges in
  `BrowserWindow.swift` — leading `.padding(.leading, …)` on the first root
  toolbar item ("New Plan") and extend the trailing `WeeklyUsageView` padding at
  `:119` so the pill clears the window's right edge. Keep macOS 15 unchanged
  (inset is `0` there).
- [x] Step 5: Build (`swift build`) and run the targeted test
  (`swift test --filter BrowserWindowTests`) to confirm compilation and the
  helper test pass.

## Verification
- On macOS 26, the leading toolbar glyph and the trailing usage pill have a
  comfortable margin from the window edges (no longer flush/clipped).
- On macOS 15, toolbar spacing is unchanged (the inset helper returns `0`).
- `swift build` succeeds and `swift test --filter BrowserWindowTests` passes.
- No window-size measurement is introduced (no layout-loop regression).

## Impact Scope
_Fewer than 3 files modified (BrowserWindow.swift + its test); Impact Scope omitted._

## Assumptions

### Initial (from elaboration)
- [low] Classified the task as a `bug` (visual defect / content clipped at edges),
  though the description contains no explicit bug keyword and the mechanical
  default would be `feature`. **Why:** the report describes a layout regression
  ("needs padding", content flush to edges) on newer macOS — a defect, not new
  functionality.
- [low] "Newer macOS" means macOS 26 (Tahoe); the fix is gated behind
  `if #available(macOS 26, *)` and leaves macOS 15 untouched. **Why:** the
  screenshot shows a Tahoe-era window (map "26" glyph visible) and research
  found the default toolbar edge inset tightened on macOS 26; version-gating
  avoids over-insetting on macOS 15 where the default is correct.
- [low] Fix both the leading and trailing edges, not just the usage pill's
  padding. **Why:** research (candidate 1, high confidence) shows both edges
  regress together on macOS 26 because the app applies no explicit edge inset;
  bumping only the pill padding leaves the leading glyph flush.
- [low] Put the inset amount in a pure helper (≈8pt) and unit-test it rather than
  inlining a literal in the view. **Why:** mirrors the codebase's pure-helper +
  thin-view convention and the #096 measurement-free house rule, and makes the
  version-gated value testable in the pure-value `BrowserWindowTests` target.
- [low] No `**Build:**` route added. **Why:** this is a native SwiftUI/AppKit
  toolbar-inset fix; there is no `design-system/` directory and no Figma-sourced
  component, so des-build routing does not apply.

### Discovered during execution
- [high] Named the helper `BrowserWindow.toolbarEdgeInset` as a static computed
  `CGFloat` property (not a `static func`). **Why:** it takes no arguments and
  mirrors the file's existing static-constant column-sizing values
  (`detailMinWidth`, etc.); a computed property reads at the call site exactly
  like those (`Self.toolbarEdgeInset`) while still letting `#available` decide
  the value at runtime.
- [high] Used `8` pt as the macOS 26+ inset and `0` on older macOS, gated by
  `if #available(macOS 26, *)`. **Why:** the plan specifies ~8pt and requires
  byte-for-byte-unchanged macOS 15 rendering, which `0` + no-op `.padding`
  guarantees.
- [high] Attached the leading inset via `.padding(.leading, …)` on the New Plan
  `Button` (inside its `ToolbarItem`), and the trailing inset as a SECOND
  `.padding(.trailing, …)` after the existing `.padding(.horizontal, 4)` on
  `WeeklyUsageView`. **Why:** keeping them as separate modifiers preserves the
  pill's base 4pt padding unchanged and makes the macOS 26-only addition
  explicit; folding into one call would obscure the preserved base padding.

## Changes

- `Sources/Plans/BrowserWindow.swift`:
  - Added a pure, measurement-free static helper `toolbarEdgeInset: CGFloat` —
    returns `8` on macOS 26+ (`if #available(macOS 26, *)`) and `0` on older
    macOS, with a comment explaining the macOS 26 default-inset regression and
    the #096 no-measurement constraint.
  - Applied `.padding(.leading, Self.toolbarEdgeInset)` to the leading root
    toolbar item (the "New Plan" button) so it clears the window's left edge on
    macOS 26.
  - Added `.padding(.trailing, Self.toolbarEdgeInset)` to the trailing
    `WeeklyUsageView` usage pill (after the existing `.padding(.horizontal, 4)`,
    which is preserved) so it clears the window's right edge on macOS 26.
  - On macOS 15 the helper returns `0`, so toolbar spacing is byte-for-byte
    unchanged (no `.padding` has any effect).
- `Tests/PlansTests/BrowserWindowTests.swift`:
  - Added `testToolbarEdgeInsetMatchesOSDefault`, asserting the inset is
    non-negative and equals the OS-matched expected constant (8 on macOS 26+,
    0 otherwise) via the same `#available` check.

**Verification run:** `swift build` succeeds; `swift test --filter
BrowserWindowTests` → 161 tests, 0 failures (new test passes). Full suite not
run (targeted-only rule). No `GeometryReader`/window-size measurement
introduced — no layout-loop (#096) regression.

**Deferred observation (Step 1):** the visual confirmation of the symptom on
macOS 26 vs macOS 15 was deferred to review (yolo mode). The fix rests on the
high-confidence Diagnosis (macOS 26 tightened the default toolbar edge inset);
a reviewer should visually confirm the leading glyph and trailing pill now have
a comfortable margin on macOS 26 and that macOS 15 is unchanged.

## Notes
_Additional context_
