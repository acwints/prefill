# ADR-0001: Non-Mutating Inline Ghost Overlay over Direct AX Value Insertion

- **Status:** Accepted
- **Date:** 2026-11-23

## Context

Earlier iterations experimented with writing preview suggestions directly into the focused field via `AXUIElementSetAttributeValue(kAXSelectedTextAttribute)` and selecting the inserted range. In real macOS apps — notably Apple Mail and Gmail's `Search mail` / `Ask Gmail` bars — mutating the text attribute immediately triggered live search filtering and UI navigation without the user pressing Enter.

## Decision

Prefill **never mutates** the target text field until the user explicitly accepts a suggestion. Instead, `Overlay` paints non-mutating dimmed ghost text directly inside the focused text box (with a blinking end-of-text caret) and masks built-in empty-field placeholders using pixel-sampled RGB (`FieldColorSampler`), AX color probe, or `.hudWindow` vibrancy.

## Consequences

- Zero accidental live-search side effects or form submissions across Chrome, Safari, Mail, Slack, and Electron apps.
- Accepting a suggestion is the single explicit write point, routed through `Inserter`.
