# ADR-0002: Empty-Field-Only Suggestions and Spacebar Ergonomics

- **Status:** Accepted
- **Date:** 2026-11-23

## Context

Triggering autocomplete mid-sentence created three compounding UX problems:
1. Popups competed with active typing and thoughts.
2. Accepting with Space conflicted with typing normal word spaces, forcing a split mental model (`␣` when empty vs `→` mid-sentence).
3. Accepting with Return hijacked form submission / chat send.

## Decision

1. **Empty-field-only:** Prefill only triggers when focusing an empty field (or pasting a screenshot into an empty composer via `⌘V`). The moment the user starts typing, accepts, or presses Return, Prefill goes silent for that field's focus session.
2. **Spacebar accepts + advances:** In default mode (`KeybindingPolicy`), `⇥` (or `↓`/`↑`) cycles, `␣` accepts and appends one trailing space (except in browser URL bars, URLs, emails, or text already ending in whitespace) so the user can immediately keep typing, `esc` dismisses, and `⏎` always passes through untouched.

## Consequences

- Zero Spacebar or Return misfires while typing.
- Focus debounce drops safely from `120ms` to `40ms` since typing no longer re-schedules fetches.
- Single, effortless mental model across every macOS app.
