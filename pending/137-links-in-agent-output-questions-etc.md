# Links in agent output/questions/etc should be clickable

**ID:** 137
**Created:** 2026-11-30T10:48
**Type:** feature
**Status:** in-progress
**Branch:** feature/137-links-in-agent-output-questions-etc
**Worktree:** /Users/matt/Work/Open Source/plans-desktop/.worktrees/137-links-in-agent-output-questions-etc

## What
Links in agent output/questions/etc should be clickable

![pasted image](file://~/Library/Application Support/Plans/attachments/7CFBED1B-C6E2-44C1-A129-FD265D54C847.png)

## Why
Adds value by making URLs that appear in agent-produced text (run-log output, discuss replies, plan sections) tappable instead of plain, selectable-only text — so a user can click a link an agent emits rather than copy-pasting it into a browser.

## How Summary
Add bare-URL link detection to the single inline-rich-text choke point, `MarkdownPreparer.prepareInline`: after the existing markdown parse and font styling, run `NSDataDetector` (link type) over the text and set the `.link` attribute on each detected URL run that doesn't already carry one. SwiftUI's `Text(attributedString)` renders `.link` runs as clickable on macOS, so every surface already rendering through `MarkdownBlockView` (run-log text, discuss replies, plan sections, `ProjectDiscussionView`) gains clickable links with no view change. Markdown-syntax `[text](url)` links continue to work via the existing parser. The `PreparedMarkdownCache` caches results, so detection runs once per body.

**Files of note:**
- `Sources/Plans/MarkdownPreparer.swift` — `prepareInline` is the one pure helper where link detection is added; `PreparedMarkdownCache` memoizes it.
- `Tests/PlansTests/MarkdownPreparerTests.swift` — TDD home; `preparedParagraph` + per-run assertions are the pattern for a "URL becomes a `.link` run" test.
- `Sources/Plans/PlanDetailView.swift` — hosts `MarkdownBlockView` (renders `Text(attributedString)` so links come through for free) and `RunLogContents` (routes `.text` chunks through it).

## How
- [ ] Step 1: Add a failing test in `Tests/PlansTests/MarkdownPreparerTests.swift` asserting that a bare URL in a paragraph (e.g. `see https://example.com now`) produces an `AttributedString` whose matching run carries a `.link` attribute equal to that URL, and that a non-URL paragraph carries no `.link` run (RED).
- [ ] Step 2: In `Sources/Plans/MarkdownPreparer.swift`, add bare-URL detection to `prepareInline`: after the existing font/inline-code styling, run `NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)` over the attributed string's plain characters and set `.link = url` on each matched range that does not already carry a `.link` (so existing markdown `[text](url)` links are preserved). Keep the helper pure. Make Step 1 pass (GREEN).
- [ ] Step 3: Add a test asserting a markdown-syntax link `[text](https://example.com)` still yields a `.link` run (i.e. detection does not clobber or duplicate parser-produced links), and that `prepareInline` still styles prose/inline-code as before. Confirm all `MarkdownPreparerTests` pass.
- [ ] 👁 Step 4: Build and run the app (`./build.sh`), open a plan with agent output / a discuss reply / run-log text containing a URL, and confirm the URL renders as a clickable link that opens in the default browser, that surrounding text styling is unchanged, and that text selection still works.

## Verification
- `swift test` run scoped to `MarkdownPreparerTests` passes, including the new bare-URL and markdown-link cases.
- In the running app, a URL in agent run-log output / a discuss reply is rendered as a clickable link and opens in the default browser.
- Non-URL agent text and existing markdown (bold, inline code, markdown links) render exactly as before; transcript text remains selectable.

## Impact Scope
_To be filled during elaboration (if 3+ files affected)_

## Assumptions

### Initial (from elaboration)
- [low] Scope is the `MarkdownBlockView` / `prepareInline` rich-text path only (run-log text chunks, discuss replies, plan sections, `ProjectDiscussionView`). The plain-`Text` surfaces — the user's own discuss question bubble (`AgentDock.swift`), parked-question header/body/options (`ParkedQuestionForm.swift`), and error banners — are left out of scope. **Why:** research flagged this as the cheapest high-value win; those plain-`Text` sites would each need conversion and the capture didn't call them out specifically.
- [low] Both bare URLs (`https://…`) and markdown-syntax `[text](url)` links are linkified; bare-URL detection via `NSDataDetector` is the main reason to add anything, since agent/run-log output rarely uses markdown link syntax. **Why:** research "Suggested Approach" and the capture's intent ("links in agent output") point at bare URLs as the common case.
- [low] `file://` and `http(s)://` links open via SwiftUI's default `openURL` handler; no custom `NSWorkspace` Finder-reveal routing is added. **Why:** keeps scope tight; a Finder-reveal environment handler is a separate enhancement and the default handler already opens web URLs correctly.
- [low] Bare file paths without a scheme (e.g. `Sources/Plans/Foo.swift`) are NOT linkified — `NSDataDetector` only catches schemed URLs. **Why:** custom path detection is out of scope and error-prone.
- The attachment path was rewritten to use `~` instead of the absolute home directory, per the public-plans redaction convention.

### Discovered during execution
_To be filled during execution_

## Changes
_To be filled during execution_

## Notes
_Additional context_
