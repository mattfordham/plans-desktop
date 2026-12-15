# Update GitHub README with fresh screenshots

**ID:** 141
**Created:** 2026-12-14T21:21
**Type:** chore
**Status:** in-progress
**Branch:** chore/141-update-github-readme-fresh-screenshots
**Worktree:** /Users/matt/Work/Open Source/plans-desktop/.worktrees/141-update-github-readme-fresh-screenshots

## What
Update, github, read me with fresh screenshots. Things have changed.

The two screenshots in the README (`docs/images/menubar-glance.png` and
`docs/images/browser-window.png`) were captured on 2026-11-18 and predate several
user-visible UI changes — most notably the stable **colored project pills** and
per-project color picker (#138), and the cross-project **Completed** smart view
(#130). The README prose is structurally accurate but under-describes these new,
screenshot-visible features. Refresh the demo dataset, recapture both screenshots
against the current build, and lightly update the prose.

## Why
Maintains project health: the README is the first thing a visitor sees, and stale
screenshots that don't match the shipped app undermine trust and hide the features
(colored pills, Completed view) added since the last capture.

## How Summary
Regenerate the deterministic fictional demo dataset with `demo/make-demo.sh`, point
the running app at it with `demo/swap-registry.sh use`, build + launch the current
app, recapture the menu-bar glance and browser window (showing the new colored
project pills and Completed smart view), restore the real registry, then make a
light prose touch-up so the "Browser window" description mentions the color-coded
pills and Completed view. Screenshot *capture itself is an inherently manual GUI
step* (no headless capture exists in the repo) — it is tagged as an observation
step and, in worktree/yolo mode, deferred to review.

**Files of note:**
- `README.md` — the two `<img>`/`![]` screenshot references and the "Two surfaces" prose to touch up
- `docs/images/menubar-glance.png` — menu-bar glance screenshot to recapture
- `docs/images/browser-window.png` — browser-window screenshot to recapture
- `demo/make-demo.sh` — regenerates the fictional 5-project demo dataset (reuse as-is)
- `demo/swap-registry.sh` — swaps the live registry to the demo one and back (reuse as-is)

## How
- [ ] Step 1: Regenerate the demo dataset with `demo/make-demo.sh`; bump its hardcoded `CREATED` date to the current date so the sample data reads as fresh, and verify the five fictional projects + task files are written.
- [ ] Step 2: Update the README prose: extend the "Browser window" bullet to mention color-coded project pills (and the per-project color picker) and the cross-project "Completed" smart view; confirm the two screenshot `alt` texts still accurately describe the shots. Keep edits minimal — the "two surfaces" / three-column / agent-dock framing stays.
- [ ] 👁 Step 3: Capture fresh screenshots against the current build (manual GUI step): run `demo/swap-registry.sh use`, `./build.sh`, capture the menu-bar glance and the browser window (reproduce the prior framing — All-projects/cross-project sidebar with a selected in-review plan's detail, action buttons, and agent dock — deliberately showing the new colored project pills), save over `docs/images/menubar-glance.png` and `docs/images/browser-window.png`, then **immediately** run `demo/swap-registry.sh restore`.

## Verification
- `demo/make-demo.sh` runs cleanly and writes the five fictional projects with tasks across every status; no real project names or paths leak into the demo data.
- The README prose mentions the colored project pills and the Completed smart view, and both screenshot `alt` texts still match their images.
- Both `docs/images/*.png` are recaptured against the current build and visibly show the new UI (colored project pills); the real plans-cc registry is restored byte-identically afterward (`swap-registry.sh restore` reports a verified match).
- `README.md` renders correctly on GitHub with both images resolving.

## Impact Scope

### Files to Modify
- [ ] `README.md` — light prose touch-up (colored pills, Completed view) + `alt`-text check
- [ ] `docs/images/menubar-glance.png` — recaptured screenshot
- [ ] `docs/images/browser-window.png` — recaptured screenshot
- [ ] `demo/make-demo.sh` — bump the hardcoded `CREATED` date for fresh-looking sample data

### Related Files (may need updates)
- `demo/swap-registry.sh` — reused as-is for the registry swap/restore (no change expected)

### Endpoints/UI Affected
- The two README screenshots and the "Two surfaces" section's prose.

## Assumptions

### Initial (from elaboration)
- [low] Screenshot capture is treated as a manual `👁` observation step rather than adding a `screencapture`-based helper. **Why:** the repo has no headless-capture tooling and the prior three `docs:` screenshot commits describe a manual, iterative capture; adding a capture helper is scope creep that should get explicit sign-off. In worktree/yolo mode this step is deferred to review for a human to perform.
- [low] The new browser-window screenshot should reproduce the prior framing (a selected in-review plan with detail + action buttons + agent dock visible) while deliberately showing the new colored project pills. **Why:** research surfaced this as an open question; reproducing the established framing is the least-surprising choice and keeps the `alt` text valid, while the colored pills are the single most screenshot-staling change to showcase.
- [low] README prose gets a light touch-up (colored pills + Completed smart view) rather than a full feature-list rewrite. **Why:** research warned against over-editing; the "two surfaces" framing is still accurate and the fresh screenshots carry the visual detail, so only the newly-visible features warrant a mention.
- [low] `demo/make-demo.sh`'s hardcoded `CREATED` date is bumped to the current date. **Why:** keeps the sample data reading as current in the fresh screenshots; it is a harmless, deterministic change to fictional demo data.

### Discovered during execution
_To be filled during execution_

## Changes
_To be filled during execution_

## Notes
Screenshot capture (Step 3) is an inherently manual macOS GUI step — launching the
app against the demo registry and capturing the NSStatusItem panel + SwiftUI window.
An automated/headless executor can do Steps 1–2 (regenerate data, update prose) but
Step 3's actual PNG capture must be done by a human; in worktree/yolo mode it is
deferred to review. Always run `demo/swap-registry.sh restore` immediately after
capturing to put the real plans-cc registry back (the script verifies byte-identity).
