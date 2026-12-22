# Prefill

## Windows preview

Prefill for Windows suggests a short continuation in supported text fields on Windows 11 x64. Extract the [Windows preview ZIP](https://github.com/acwints/prefill/releases/tag/windows-preview-2) and open `Prefill.exe`. Use **Settings** in the system tray to select Anthropic, OpenRouter, or an OpenAI-compatible provider. The default endpoint is local Ollama at `http://localhost:11434/v1` with the `llama3.2` model. The Windows preview executable is unsigned and may trigger SmartScreen.

1. Place the caret in an editable field and press **Ctrl+Alt+Space** to request a suggestion.
2. Review the preview beside the caret. Press **Ctrl+Alt+Enter** to insert it or **Ctrl+Alt+Backspace** to dismiss it.

Prefill uses Windows UI Automation to identify the focused field and sends up to 600 characters before the caret and 120 after it to the configured provider. It skips password fields, selections, and controls that do not expose a supported editable caret. It rechecks the field before inserting text. Hosted providers receive the surrounding text when you request a suggestion. Enter API keys for custom endpoints in Settings. Keys entered there are held for the session and cleared if the provider or endpoint changes. You can set `ANTHROPIC_API_KEY`, `OPENROUTER_API_KEY`, or `OPENAI_API_KEY` for their official endpoints in your Windows environment.

To build from source using the .NET 10 SDK on Windows:

```powershell
dotnet run --project windows/Prefill.Windows.csproj
dotnet publish windows/Prefill.Windows.csproj -c Release -r win-x64 --self-contained -o dist/Prefill-win-x64
```

## macOS

A macOS menu bar app that suggests what to type in any text field, in any app.

- Click a first-name field and it offers your name.
- Click a Slack reply box and it drafts an answer to the last message.
- Click the browser address bar and it offers sites you visit.

Suggestions appear as ghost text in the field. `⇥` shows the next suggestion, `␣` accepts, `esc` dismisses, and typing anything else hides them.

Prefill also keeps a folder of markdown notes about you (Obsidian-compatible) that it updates from what you type, and a menu bar chat that can see your recent activity.

Screen recording lives in the companion app [Arrowclip](https://github.com/acwints/arrowclip). Prefill reads Arrowclip's recordings, so their transcripts become context for suggestions.

## Requirements

- macOS 14 or later on an Apple Silicon Mac
- An API key for one writer: [Anthropic](https://console.anthropic.com) (default), [OpenRouter](https://openrouter.ai), or any OpenAI-compatible endpoint, including a local [Ollama](https://ollama.com) server
- Studio Mic uses Apple's on-device speech recognition; on macOS 26 it is faster and more accurate

## Install

1. Download `Prefill-<version>.zip` from [Releases](https://github.com/acwints/prefill/releases) and double-click it to unzip.
2. Drag `Prefill.app` into your `Applications` folder.
3. Release builds are not notarized by Apple, so macOS blocks the first launch. Run this once in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Prefill.app
   ```

   Or open Prefill, dismiss the warning, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
4. Open Prefill. It has no Dock icon; look for the **P** icon in the menu bar.

### First run

1. Prefill opens **Welcome & Permissions**. Click the Accessibility button and switch Prefill on in **System Settings → Privacy & Security → Accessibility**. If suggestions don't appear afterwards, quit Prefill from its menu and open it again.
2. Right-click the menu bar icon → **Settings…** (`⌘,`) → **Providers & keys**, choose a provider and paste your API key. Keys are stored in `~/.prefill/config.json`.
3. Optional permissions, also in **Welcome & Permissions**: Contacts, Screen Recording and Microphone (see [Permissions](#permissions)).
4. Click into any text field and wait a moment for a suggestion.

To start Prefill when you log in, choose **Open at Login** from its menu.

### Update

Quit Prefill, replace `Prefill.app` in `Applications` with the new version, and run the `xattr` command again. macOS may ask for Accessibility again because release builds are not signed with an Apple Developer ID; if so, remove Prefill from the Accessibility list and add it back.

### Uninstall

Quit Prefill, delete `/Applications/Prefill.app`, and delete `~/.prefill` to remove your notes, settings and keys. Remove Prefill from **System Settings → Privacy & Security** under Accessibility, Contacts, Screen Recording and Microphone.

## Using Prefill

| Key | Action |
|---|---|
| `⇥` | Next suggestion |
| `␣` | Accept the suggestion |
| `esc` | Dismiss |
| Anything else | Hide suggestions and type normally |

`⏎` always works normally. **Settings → Accept with** changes which keys accept.

**Left-click** the menu bar icon for the chat panel and the pause control. **Right-click** it for the menu:

| Menu item | What it does |
|---|---|
| Pause Prefill | Stops everything for 1 hour, until tomorrow, or until you resume |
| Pause in this app for 1 hour | Stops suggestions in the frontmost app only |
| On Air (Live Stream) | Keeps the rolling activity summary used by suggestions and chat |
| Studio Mic (Live Transcript) | Adds on-device microphone transcription to the activity summary |
| Learn from Typing | Lets Prefill update your notes from what you type |
| Edit Profile | Opens `~/.prefill/brain/me.md` |
| Update Brain Now | Folds recent observations into your notes immediately |

## Permissions

| Permission | Required | Used for |
|---|---|---|
| Accessibility | Yes | Reading the focused field and nearby text, showing suggestions, typing accepted text |
| Contacts | No | Your name, email, phone and address from your own contact card |
| Screen Recording | No | Reading on-screen text when Accessibility exposes none, and noticing screen changes |
| Microphone | No | On-device transcription when **Studio Mic** is on |
| Full Disk Access | No | Reading Safari history for address-bar suggestions; Chrome, Arc, Brave and Edge history need no extra permission |

## Privacy

Prefill sees what you type and what is on screen, so it is worth knowing exactly what leaves your Mac.

**Sent to the provider you configure** whenever Prefill prepares suggestions, including ahead of time for fields you are likely to use next: the app and window name, the field's label and text, nearby on-screen text, your notes, and a short rolling summary of recent activity across apps. In a browser address bar or search field, your most visited and recently typed sites are included. Screenshots you paste into a field are sent with that request. Messages you send in the menu bar chat include the recent activity summary. Notes are updated by sending recent observations to the same provider; turn off **Learn from Typing** to stop that.

**Never read or sent:** password fields, one-time-code fields, password managers, private and incognito browser windows, and any app in `excludedApps`.

**Stays on your Mac:** everything in `~/.prefill`, and microphone audio (transcribed with on-device speech recognition). Transcripts of Arrowclip recordings become part of the activity summary above.

**Pausing:** **Pause Prefill** stops the keyboard tap, focus tracking, the activity stream, the microphone and learning until you resume.

There is no telemetry. Usage metrics are written to a local file only. The only network requests go to the providers you configure.

## Providers

| Provider | Role | Environment variable |
|---|---|---|
| Anthropic (default) | Writes suggestions, chat replies and note updates | `ANTHROPIC_API_KEY` |
| OpenRouter | Alternative writer | `OPENROUTER_API_KEY` |
| OpenAI-compatible, Ollama | Alternative writer; set the base URL and model in Settings | `OPENAI_API_KEY` |
| [TypeSafe Jev](https://typesafe.ai) (optional) | Fast routing and picking known values (names, URLs) before calling the writer | `TYPESAFE_API_KEY` |

A key in Settings takes precedence; the environment variable is used when the Settings field is empty. Note updates use the same provider as suggestions.

## Files in `~/.prefill`

| File | Contents |
|---|---|
| `config.json` | Settings and API keys (mode 600); edits apply without restarting |
| `brain/` | Markdown notes about you; `me.md` starts from your contact card and you can edit it |
| `observations.jsonl` | Text you typed or accepted, waiting to be folded into `brain/` |
| `accepted.jsonl` | Accepted suggestions |
| `stream-buffer.txt` | The rolling 30-minute activity summary |
| `telemetry.jsonl` | Local accept, dismiss and latency metrics |
| `last-prompt.txt`, `last-jev.json` | The last request, for debugging |
| `prefill.log` | Timings and errors |

Add other Obsidian vaults to `vaults` in `config.json` to let Prefill read them.

## Build from source

Requires Xcode 16 or later; Xcode 26 to build the macOS 26 transcription path.

```sh
git clone https://github.com/acwints/prefill.git
cd prefill
./build.sh                 # builds, signs, installs to ~/Applications/Prefill.app
open ~/Applications/Prefill.app
```

`build.sh` signs with your Apple Development certificate if you have one, otherwise ad-hoc. A stable signature keeps macOS permissions across rebuilds; with ad-hoc signing you may need to re-grant Accessibility after each build.

```sh
swift test                 # unit tests and the evals/corpus.json safety and routing gates
scripts/release.sh 0.2.0   # dist/Prefill-0.2.0.zip; see the script for Developer ID signing and notarization
```

Pushing a tag such as `v0.2.0` runs the release workflow, which tests, packages and publishes the zip as a GitHub release.

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md). Architecture notes are in [ROADMAP.md](./ROADMAP.md) and [docs/adr](./docs/adr).

## License

MIT; see [LICENSE](./LICENSE). Prefill includes code adapted from [KeyType](https://github.com/johnbean393/KeyType) and [Scrawl](https://github.com/kitlangton/scrawl), both MIT; see [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md).
