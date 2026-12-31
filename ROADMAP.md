# Prefill Roadmap: Local Autocomplete + 1-Viewer Livestream

Prefill combines **KeyType** (AX focus, caret geometry, per-app insertion), **Scrawl** (on-device visual scene diffing and live `SpeechAnalyzer` audio), **TypeSafe Jev** (fast triage, routing, value picking), and **Claude** (reply/prose drafting & long-term `brain/` memory).

---

## Architecture

```
Mac (local, privacy-filtered)                         Cloud (opt-in, tiered)
─────────────────────────────                         ──────────────────────
[KeyType] AX focus + caret + insertion ──┐
[Scrawl]  8×6 luma scene diff (2s)     ──┼─▶ StreamBuffer (30 min rolling)
[Scrawl]  SpeechAnalyzer live mic      ──┤         │
[Scrawl]  ~/.scrawl capture watcher    ──┘         ▼
                                             [Jev] ~150ms parallel decision
                                              ├─ secret / nothing ─▶ suppress
                                              ├─ profile / URL    ─▶ instant 3 options
                                              └─ reply / prose    ─▶ [Claude] (prompt-cached)
                                                                          │
[Overlay] Tab cycle / Space accept  ◀─────────────────────────────────────┘
```

---

## Phased Plan

### Done — Foundation
- **KeyType plumbing vendored (MIT):** `AutocompleteCore`, `AppCompatibility`, `MacContextCapture`, `TextInsertion` wired into Prefill with browser URL bar support, transient pasteboard safety, and `SuffixOverlapGuard`.
- **Jev fast router & value picker:** Single parallel call for `route`, `needs_reply`, `pick_profile`, `pick_url`, and `pick_recent` via TypeSafe direct or OpenRouter, failing soft to Claude.

### Phase 1 — Rolling Stream Buffer & Visual Scene Diff (Shipping Now)
- **Rolling 30-minute `StreamBuffer`** storing compact cross-app context (`windowFocus`, `screenChange`, `speech`, `scrawlCapture`).
- **Privacy scenes:** Automatic blackout on password managers, `excludedApps`, sensitive fields, and private/incognito windows before anything enters the buffer or leaves the Mac.
- **Scrawl `8×6` luma scene-diff** (`SceneDiff`): downsamples active window to `64×36` and triggers only on real UI transitions (4th-highest block diff), ignoring cursor jitter.
- **Scrawl bundle ingestion:** Watches `~/Library/Application Support/scrawl/captures/` so any `⌥⇧S` Scrawl capture flows into Prefill's short-term memory.
- **ON AIR / Pause (BRB)** menu bar toggle + **View Live Stream** inspector (`~/.prefill/stream-buffer.txt`).
- Feeds `<recent_stream>` into both **Jev** and **Claude** for instant cross-app recall.

### Phase 2 — Studio Live Audio (Shipping Now, Opt-In)
- **On-device live mic transcription** ported from Scrawl's macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber` (`StudioAudio`), zero cloud audio cost.
- Opt-in **Studio Mic (Live Transcript)** menu bar toggle; stops `AVAudioEngine` immediately when toggled off or when ON AIR is paused.

### Phase 3 — Speculative Pre-Warming & Hillclimb Eval Harness (Shipped)
- **Speculative Pre-Warm cache (`PrewarmCache`):** Singleflight in-flight coalescing (`awaitInFlight`), `(bundleID, windowTitle, fieldKey)` isolation, rolling 60s speculation budget cap, empty-field discovery (`DiscoveredField`), and 56pt cursor `HoverProximity` pre-warming across messaging + AI chat/composer apps (Slack, Messages, Mail, Gmail, T3 Code, Claude, ChatGPT, Linear, GitHub, Notion).
- **Empty-field-only inline ghost text:** Non-mutating ghost preview inside the text box with blinking end-of-text caret, placeholder masking, Space-accept with smart trailing space, and zero-clipboard Unicode typing for short single-line strings.
- **Hillclimb Telemetry & Frozen Eval Harness:** Local telemetry (`~/.prefill/telemetry.jsonl`, **Settings → Metrics**), frozen `evals/corpus.json` v2.0.0 safety/routing/terminal/composer gates, `scripts/eval-hillclimb.sh`, `GLOSSARY.md`, and `docs/adr/` architectural decision records.

### Phase 4 — Multimodal Vision Paste (Shipped)
- **`⌘V` Image Paste Trigger:** Pasting any screenshot (`⌘⇧⌃4`, CleanShot, Scrawl) into an empty composer delivers Vision-powered suggestions right alongside the attached image.
- **Recording moved to Arrowclip:** screen recording, drawing, captions and the webcam bubble now live in the companion app Arrowclip. Prefill ingests Arrowclip recordings from `~/Library/Application Support/Arrowclip/Recordings/` into the stream (`ArrowclipRecordings`).

### Next (Phase 5)
- **SSE streaming for Suggestion #1** (paint the first ghost option at TTFT while #2/#3 stream in silently).
- **Jev-scored Brain retrieval** (`Brain.promptNotes`) and **Jev memory filter** (`Brain.observe`) to replace keyword matching.
- Hotkeyed floating **Viewer Chat** panel (talk/type directly to the agent watching your rolling stream without switching windows).
- Optional **Sparkle auto-updates & Homebrew Cask tap** for public release.
