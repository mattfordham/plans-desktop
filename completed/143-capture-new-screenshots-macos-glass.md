# Capture new screenshots (macOS updated with new glass UI) and update in README for both desktop app and plans-cc

**ID:** 143
**Created:** 2026-12-16T15:31
**Type:** chore
**Status:** completed
**Completed:** 2026-12-17T09:56
**Branch:** chore/143-capture-new-screenshots-macos-glass

## What
Capture new screenshots (MacOS was updated with new glass UI) and update in README for both desktop app and plans-cc

macOS was updated with a new glass UI appearance, so the native-app screenshots in both READMEs now render under the old system look and are stale. Recapture them against the current build and refresh the two READMEs. "Desktop app" is this repo (`plans-desktop`); "plans-cc" is the sibling source repo at `~/Work/Open Source/plans`. The two native-app shots are byte-identical copies shared across both repos, so a single recapture is copied into both. plans-cc's own `dashboard.png` is a terminal (TUI) shot unaffected by the macOS glass appearance and is out of scope.

## Why
Maintains project health: the README is the first thing a visitor sees. Screenshots captured under the previous macOS look no longer match what a user sees on current macOS, and stale demo visuals undermine trust in two public-facing repos at once.

## How Summary
Reuse the existing `demo/` tooling (unchanged): regenerate the deterministic fictional demo dataset, swap the live registry to it, build and launch the current (new-glass) build, recapture the menu-bar glance and browser window, restore the real registry, and copy the two recaptured PNGs into both repos (they are byte-identical duplicates). Then make a light prose touch-up in each README only where the new appearance warrants a mention; the alt texts describe content, not chrome, so they stay valid. Screenshot capture is an inherently manual macOS GUI step (no headless capture tooling exists in either repo) — it is tagged as an observation step and, in worktree/yolo mode, deferred to review. Because the two repos are siblings (not parent/child) and `demo/` is gitignored, the demo regeneration and the plans-cc-repo edits happen in the main working checkouts, not inside this task's worktree.

**Files of note:**
- `README.md` — this repo's two screenshot references (lines 30, 32) and the "Two surfaces" prose
- `docs/images/menubar-glance-2026-12.png` — menu-bar glance shot to recapture (byte-identical to plans-cc's `desktop-menubar-2026-12.png`)
- `docs/images/browser-window-2026-12.png` — browser-window shot to recapture (byte-identical to plans-cc's `desktop-browser-2026-12.png`)
- `demo/make-demo.sh` — regenerates the fictional 5-project demo dataset (reuse as-is; gitignored, edit in main checkout)
- `demo/swap-registry.sh` — swaps the live registry to the demo one and back (reuse as-is)
- `~/Work/Open Source/plans/README.md` — plans-cc repo README; its two desktop-app image references (lines 353, 355) and surrounding "Desktop app (macOS)" prose
- `~/Work/Open Source/plans/docs/images/desktop-menubar-2026-12.png`, `desktop-browser-2026-12.png` — the plans-cc copies the recaptured PNGs must be copied into

## How
- [x] Step 1: In the plans-desktop MAIN checkout (not the worktree — `demo/` is gitignored), bump `demo/make-demo.sh`'s hardcoded `CREATED` date to the current date and re-run `demo/make-demo.sh`; verify the five fictional projects and their task files are written with no real project names/paths leaking.
- [x] Step 2: Make a light prose touch-up to this repo's `README.md` "Two surfaces" section only if the new macOS appearance warrants a mention (e.g. note screenshots reflect current macOS); keep the two-surfaces / three-column / agent-dock framing intact and confirm both screenshot `alt` texts still accurately describe the shots (they describe content, not chrome, so no change is expected).
- [x] Step 3: Make the matching light prose touch-up in the plans-cc repo `README.md` ("Desktop app (macOS)" section, lines ~340–355) and confirm its two desktop-app `alt` texts still match; leave `dashboard.png` and its prose untouched (TUI shot, unaffected by the OS glass look).
- [x] 👁 Step 4: Capture fresh screenshots against the current (new-glass) build — inherently manual macOS GUI step. Run `demo/swap-registry.sh use`, `./build.sh`, capture the menu-bar glance and the browser window reproducing the established framing (cross-project sidebar, a selected in-review plan's detail + action buttons + agent dock, colored project pills), save as NEW cache-busting filenames `docs/images/menubar-glance-2026-12-17.png` and `docs/images/browser-window-2026-12-17.png` (`git rm` the old `-2026-12.png` pair; README refs already updated during review), then **immediately** run `demo/swap-registry.sh restore`.
- [x] 👁 Step 5: Copy the two recaptured PNGs into the plans-cc repo so the shared shots stay in sync: `menubar-glance-2026-12-17.png` → `~/Work/Open Source/plans/docs/images/desktop-menubar-2026-12-17.png` and `browser-window-2026-12-17.png` → `~/Work/Open Source/plans/docs/images/desktop-browser-2026-12-17.png` (`git rm` the old `desktop-*-2026-12.png` pair there); verify each copied pair is byte-identical (`md5`).

## Verification
- `demo/make-demo.sh` runs cleanly and writes the five fictional projects with tasks across every status; no real project names or paths leak into the demo data; the real plans-cc registry is restored byte-identically afterward (`swap-registry.sh restore` reports a verified match).
- Both `docs/images/*.png` in plans-desktop are recaptured against the current build and visibly render under the new macOS glass appearance.
- The two recaptured PNGs are copied into the plans-cc repo and each plans-desktop/plans-cc pair is byte-identical (`md5` matches).
- Both READMEs render correctly on GitHub with every image resolving; all `alt` texts still match their images; `dashboard.png` is unchanged.

## Impact Scope

### Files to Modify
- [ ] `README.md` (plans-desktop) — light prose touch-up + `alt`-text check
- [ ] `docs/images/menubar-glance-2026-12.png` — recaptured screenshot
- [ ] `docs/images/browser-window-2026-12.png` — recaptured screenshot
- [ ] `demo/make-demo.sh` — bump hardcoded `CREATED` date (gitignored; edited in main checkout)
- [ ] `~/Work/Open Source/plans/README.md` — light prose touch-up + `alt`-text check for the two desktop-app shots
- [ ] `~/Work/Open Source/plans/docs/images/desktop-menubar-2026-12.png` — copied from the recaptured plans-desktop shot
- [ ] `~/Work/Open Source/plans/docs/images/desktop-browser-2026-12.png` — copied from the recaptured plans-desktop shot

### Related Files (may need updates)
- `demo/swap-registry.sh` — reused as-is for the registry swap/restore (no change expected)
- `.plans/completed/141-update-github-readme-fresh-screenshots.md` — step-by-step template for the plans-desktop half (prose + capture + restore + gitignored-worktree gotcha)

### Endpoints/UI Affected
- The screenshot images and the "Two surfaces" (plans-desktop) / "Desktop app (macOS)" (plans-cc) README sections.

## Assumptions

### Initial (from elaboration)
- [low] Screenshot capture (Steps 4–5) is treated as a manual `👁` observation step rather than adding a `screencapture`-based helper. **Why:** neither repo has headless-capture tooling and completed task #141 explicitly flagged adding one as scope creep; in worktree/yolo mode these steps are deferred to review for a human to perform.
- [low] `dashboard.png` in the plans-cc repo is left out of scope. **Why:** it is a terminal (TUI) dashboard shot; the new macOS glass appearance affects the Terminal window chrome, not the TUI content, so it is not materially staled by the OS update. Recapturing it would be extra manual work with little value.
- [low] The two desktop shots are recaptured once in plans-desktop and copied into the plans-cc repo (they are currently byte-identical duplicates). **Why:** research confirmed identical MD5s across both repos; keeping them in sync with a single capture is the least-surprising, lowest-effort choice and preserves the existing duplication rather than restructuring it (out of scope).
- [low] The `2026-12` date stamp in the image filenames is kept (overwrite in place). **Why:** today is still 2026-12, so re-dating would churn three README references for no benefit; overwriting keeps all five README references valid with zero path edits.
- [low] README prose gets at most a light touch-up, and quite possibly no change at all. **Why:** the `alt` texts describe content (task counts, cross-project list, agent dock), not macOS chrome; a new OS appearance changes pixels, not the described features. Research warned against over-editing.
- [low] This task is owned by plans-desktop (where it was captured) and spans both repos as one unit, with the plans-cc-repo edits (prose + image copies) applied in the sibling repo's main checkout. **Why:** the two repos are siblings, not parent/child, so plans-cc's multi-repo worktree model cannot span them; keeping it one task with cross-repo work done at capture/review time mirrors how #141 handled the gitignored `demo/` (edits in the main working dir).

### Discovered during execution
- [high] Review decision: screenshots get NEW day-stamped filenames (`*-2026-12-17.png`) instead of overwriting the `-2026-12` files, so GitHub's image cache can't serve stale shots. README refs in both repos updated at review time; old PNGs are removed once the new ones exist. Supersedes the initial "keep the `2026-12` stamp" assumption.
- [high] Edited + re-ran `demo/make-demo.sh` in the MAIN checkout (`/Users/matt/Work/Open Source/plans-desktop/demo/`), not the worktree, bumping `CREATED` from `2026-12-14T09:00` to `2026-12-16T09:00`. **Why:** `demo/` is gitignored and absent from the worktree; the single shared copy lives in the main checkout. Re-run wrote the same fictional five projects (Acme Web, Nimbus Api, Lighthouse Docs, Orchard, Pebble Cli), 14 tasks, all dated 2026-12-16; no real project names/paths/registry touched.
- [low] Added one line ("The screenshots below reflect the current macOS appearance.") above the screenshots in both READMEs rather than rewriting the prose. **Why:** the macOS change is a glass appearance, not a feature change; the two-surfaces / three-column / agent-dock framing is still accurate and the alt texts describe content, not chrome. A minimal note orients the reader without over-editing.
- [low] Left all four screenshot `alt` texts (two per README) unchanged. **Why:** they describe content (per-project task counts, cross-project list, in-review plan detail + action buttons + agent dock) which is unaffected by the OS glass appearance, so they remain accurate.

## Changes

### Step 1 — Regenerate demo dataset (done, main checkout)
- `demo/make-demo.sh`: bumped hardcoded `CREATED="2026-12-14T09:00"` → `CREATED="2026-12-16T09:00"` so the fictional sample data reads as current in the fresh screenshots.
- `bash -n` syntax check passed; re-ran `make-demo.sh` → wrote 14 tasks across the 5 fictional projects (Acme Web, Nimbus Api, Lighthouse Docs, Orchard, Pebble Cli), all dated 2026-12-16; script exited 0.
- NOTE: `demo/` is gitignored (`.gitignore:6`), so this edit lives in the shared MAIN working copy and does NOT appear in the branch diff. The script only writes `demo/projects/`; it never touches the real `~/.claude/plans-cc/projects.json` registry.

### Step 2 — plans-desktop README prose touch-up (done, tracked on branch)
- `README.md`: added one orienting line in the "Two surfaces" section, between the "Browser window" bullet and the first screenshot — `The screenshots below reflect the current macOS appearance.` Two-surfaces / three-column / agent-dock framing left intact.
- Both screenshot `alt` texts reviewed and left unchanged — they describe content (per-project counts; cross-project list + in-review plan detail + action buttons + agent dock), not macOS chrome, so still accurate.
- This is the only change in the branch's git diff (`M README.md`).

### Step 3 — plans-cc README prose touch-up (done, sibling repo, NOT committed)
- `~/Work/Open Source/plans/README.md`: added the matching line `The screenshots below reflect the current macOS appearance.` in the "Desktop app (macOS)" section (before the two desktop-app shots).
- Both desktop-app `alt` texts left unchanged — still accurate. `dashboard.png` (TUI shot) and its prose left completely untouched.
- Edited in place in the sibling repo's main checkout (the two repos are siblings, not parent/child, so this is outside the task branch's worktree). Left UNCOMMITTED for the human reviewer to commit in that repo.

### Steps 4–5 — Fresh screenshot capture + cross-repo copy (DEFERRED to review)
- Inherently manual macOS GUI steps (no headless capture tooling in either repo); deferred to review per worktree/yolo rules. The demo dataset is regenerated and ready. A human runs `demo/swap-registry.sh use`, `./build.sh`, captures both PNGs against the new-glass build, saves over `docs/images/menubar-glance-2026-12.png` and `docs/images/browser-window-2026-12.png`, runs `demo/swap-registry.sh restore`, then copies the two PNGs into the plans-cc repo (`desktop-menubar-2026-12.png`, `desktop-browser-2026-12.png`) and verifies byte-identity with `md5`.

## Notes
Capture (Steps 4–5) is an inherently manual macOS GUI step — launching the app against the demo registry and capturing the NSStatusItem panel + SwiftUI window, then copying the PNGs into the sibling plans-cc repo. An automated/headless executor can do Steps 1–3 (regenerate data, update prose in both READMEs) but the actual PNG capture + cross-repo copy must be done by a human; in worktree/yolo mode they are deferred to review. Always run `demo/swap-registry.sh restore` immediately after capturing to put the real plans-cc registry back (the script verifies byte-identity). The plans-cc repo lives at `~/Work/Open Source/plans` (sibling of this repo).
