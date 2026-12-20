# All Navigation Is Laggy. Something Blocking It

**ID:** 144
**Created:** 2026-12-19T18:56
**Type:** bug
**Status:** pending

## What
All navigation is laggy. Something blocking it.

## Why
_To be filled during elaboration_

## How Summary
_To be filled during elaboration_

## How
_To be filled during elaboration_

## Verification
_To be filled during elaboration_

## Impact Scope
_To be filled during elaboration (if 3+ files affected)_

## Assumptions

### Initial (from elaboration)
- Captured autonomously; the original description is terse. Assumed "navigation"
  refers to moving around the browser window (Surface B) — switching sidebar
  entries (Status smart views, Favourites, Projects/All projects) and selecting
  rows that drive the plan-detail column — rather than menu-bar glance navigation.
- Assumed "something blocking it" points to main-thread blocking: synchronous work
  on the UI thread (e.g. parsing/registry reads, store refresh/polling, or layout)
  stalling SwiftUI navigation transitions, rather than a network stall.
- These are provisional assumptions to be confirmed during elaboration.

### Discovered during execution
_To be filled during execution_

## Changes
_To be filled during execution_

## Notes
_Additional context_
