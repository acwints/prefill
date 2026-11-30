# ADR-0003: Zero-Clipboard Unicode Typing for Short Single-Line Suggestions

- **Status:** Accepted
- **Date:** 2026-11-23

## Context

Using clipboard paste (`⌘V` / `⌥⇧⌘V`) for short completions in heavy Chrome/Electron tabs (e.g., 900MB+ Gmail tabs) suffered from race conditions where the host app read stale clipboard contents or pasted before `NSPasteboard` committed, leaking the user's previous clipboard text into the field.

## Decision

- Short single-line suggestions (`<= 120` chars, no newlines, non-Google-Docs) are inserted via direct Unicode `CGEvent` injection (`.chunkedStringInjection(size: 8)` using a `.privateState` event source) — **zero clipboard touch**.
- Long or multi-line replies (and Google Docs) use main-thread `TransientSystemPasteboard` with a 35ms commit delay, `org.nspasteboard.TransientType` tagging, and an 800ms restore guard that never overwrites externally copied clipboard data.
- Single-line fields strip `\r`/`\n` via `FieldClassifier.sanitize` before insertion so accepting can never trigger unintended form submission.

## Consequences

- Eliminates clipboard leak bugs on search bars, forms, and chat boxes.
- Preserves the user's clipboard history across clipboard managers.
