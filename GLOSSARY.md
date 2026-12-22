# Prefill Glossary

Canonical domain and architecture vocabulary for Prefill. Use these terms consistently across code, tests, ADRs, and PRs.

## Architecture Vocabulary (Deep-Module Design)

- **Module:** Any boundary-bearing unit with one **Interface** and an **Implementation** (`PrefillBridge` pure modules or `Prefill` macOS adapters).
- **Interface:** Everything a caller or test must know to use a module correctly — signatures, invariants, ordering rules, error modes, and performance contracts. *The interface is the test surface.*
- **Depth:** Leverage at the interface — a lot of behavior hidden behind a small, simple surface.
- **Seam:** Where a module's interface lives so behavior can vary or be tested without editing callers.
- **Adapter:** A concrete macOS/HTTP implementation sitting at a seam (e.g., `Suggester` over `WriterCodec`, `Controller` over `PrewarmCache` + `KeybindingPolicy`).
- **Locality:** Related rules and knowledge live in one place so a fix lands once and applies everywhere.

## Domain Terms

- **Empty Field:** A focused text input whose trimmed `textBefore` and `textAfter` are both empty (after stripping placeholder echo and ProseMirror stray newlines). Prefill only suggests in empty fields and stays silent once typing starts.
- **Ghost Overlay (`Overlay`):** Non-mutating dimmed suggestion text drawn directly inside the focused text box with a blinking end-of-text caret and compact source/latency badge pill. Never mutates the target app's text buffer before explicit acceptance.
- **Placeholder Mask:** Tightly fitted background behind ghost text in an empty field that hides the host app's built-in placeholder (`"Ask Gmail"`, `"Ask anything..."`) using pixel-sampled interior RGB (`FieldColorSampler`), AX color probe, or subtle `.hudWindow` vibrancy.
- **Page Snapshot (`PageSnapshot`):** Cached snapshot of the frontmost window's visible text, URL, and **Discovered Fields** (`DiscoveredField` rects/roles/labels) captured while the user is reading.
- **Rolling Stream (`StreamBuffer`):** 30-minute privacy-filtered cross-app working memory (`windowFocus`, `screenChange`, `speech`, `scrawlCapture`) fed into Jev and Claude as `<recent_stream>`.
- **Privacy Scene:** Any password manager, `excludedApps` bundle ID, Incognito/Private window, or sensitive field (`FieldClassifier.isSensitiveFieldLabel`) automatically blacked out before touching the stream, pre-warm cache, or cloud models.
- **Singleflight Pre-Warm (`PrewarmCache`):** Speculative background cache keyed by `(bundleID, windowTitle, fieldKey)` (or `vision:<imageHash>`) that both serves instant `~0ms` hits and lets a user click join an already in-flight request via `awaitInFlight`.
- **Hover Proximity (`HoverProximity`):** Pure geometry detector checking whether the cursor has entered a 56pt halo around a visible empty `DiscoveredField` to trigger speculation 300–600ms before `mouseDown`.
- **Arrowclip recording (`ArrowclipRecordings`):** A screen recording made in the companion app Arrowclip. Prefill adds each one's transcript to the stream, and lets `⌘V` of a recording attach the video untouched.
- **Writer Codec (`WriterCodec`):** Pure `PrefillBridge` module owning prompt assembly, Anthropic/OpenAI/OpenRouter multimodal request payloads, prompt caching, and response parsing.
- **Brain (`Brain`):** Local Obsidian-compatible markdown folder (`~/.prefill/brain/`) consolidated periodically from non-sensitive user observations.
