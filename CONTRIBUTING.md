# Contributing

## Setup

Requires Xcode 16 or later (Xcode 26 for the `SpeechAnalyzer` transcription path) on Apple Silicon.

```sh
./build.sh       # build, sign, install to ~/Applications and replace the running copy
swift test       # must pass before a pull request
```

Logs are in `~/.prefill/prefill.log`; the last request sent to the model is in `~/.prefill/last-prompt.txt`.

## Layout

| Path | Contents |
|---|---|
| `Sources/Prefill` | The app: focus tracking, overlay, activity stream, chat, settings, providers |
| `Sources/PrefillBridge` | Testable logic: field classification, prompt codecs, stream buffer, and the pieces below |
| `Tests/PrefillBridgeTests` | Unit tests and the `evals/corpus.json` gates |
| `Vendor/KeyType` | Vendored MIT code for accessibility capture and text insertion |
| `docs/adr` | Design decisions |

Key types:

| Type | Role |
|---|---|
| `SuggestionSession` | Input policy for the focused field: when to fetch, when a result is stale, what each key does. Pure; `Controller` performs its effects |
| `SuggestionRouting` + `Suggester` | One pipeline for interactive and prewarm suggestions: Jev routing, then the writer |
| `ProviderResolver`, `LLMClient`, `HTTPTransport` | Which provider, key and model to use, and how requests are sent; tests use a stub transport |
| `Config` + `SettingsStore` | Settings value, kept in memory and reloaded when `config.json` changes |

## Pull requests

- Keep changes focused, and add a test in `PrefillBridge` when logic can be tested without the UI.
- Anything that changes what is read from the screen or sent to a provider must keep password fields, private windows and `excludedApps` excluded, and must update the Privacy section of the README.
- Code adapted from other projects must be MIT-compatible and credited in `THIRD_PARTY_NOTICES.md`.
