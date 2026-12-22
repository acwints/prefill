# ADR-0004: Pre-Click Anticipation and Draw-on-Screen Vision Paste

> **Partly superseded (2026-11-30):** the Draw & Capture overlay moved out of Prefill into the companion app Arrowclip. Pre-click anticipation and screenshot Vision paste still apply.

- **Status:** Accepted
- **Date:** 2026-11-23

## Context

Cold cloud LLM calls take ~1.2–2.0s after clicking into a text box, plus ~200–450ms of AX/OCR scraping. Meanwhile, users spend 1–4 seconds reading a page, moving their cursor toward an input box, or annotating a screenshot before pasting it.

## Decision

1. **Pre-click speculation with singleflight coalescing (`PrewarmCache`):**
   - `StreamWatcher` discovers visible empty input rects (`DiscoveredField`) and caches `PageSnapshot` while the user reads.
   - High-intent surfaces (messaging, email, AI chat/composers like T3 Code, Claude, ChatGPT, Linear, GitHub) pre-warm on settle; any empty field pre-warms when the cursor enters its 56pt `HoverProximity` halo (budget-capped at 8 speculative calls/min).
   - Clicking into a field joins any in-flight pre-warm (`awaitInFlight`) instead of starting a duplicate request, and cold misses reuse `<6s` cached `PageSnapshot` text.
2. **Live Draw & Capture (`⌥⇧A`) + Vision Paste (`⌘V`):**
   - `ScreenAnnotator` opens a transparent, non-activating live overlay in **Pointer (click-through)** mode so the user can still move, click, scroll, and interact with apps underneath. Holding **`⌥` + drag** draws on the fly (or toggling **Draw** / **`⌥⇧D`** locks drawing), and pressing **`⌥⇧A`** again snaps the live display, composites strokes, smart-crops + copies PNG to clipboard, and immediately fires a background Claude Vision pre-warm keyed by image SHA-256.
   - Pressing `⌘V` with an image on the clipboard into an empty composer delivers the pre-warmed Vision suggestion at ~0ms (or runs Vision on any external macOS screenshot).

## Consequences

- Perceived suggestion latency drops from ~1.5–2.0s toward ~0–400ms on anticipated clicks and ~0ms on annotated screenshot pastes.
- Speculation stays privacy-safe and cost-bounded via `StreamBuffer.isPrivateScene`, fingerprint deduplication, and rolling per-minute budget caps.
