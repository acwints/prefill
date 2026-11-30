# Third-Party Notices

Prefill incorporates or adapts MIT-licensed code from the following open-source projects:

## KeyType
- Source: https://github.com/johnbean393/KeyType
- License: MIT License (Copyright (c) 2026 Xi Nai Lai)
- Location: `Vendor/KeyType/` (`AutocompleteCore`, `AppCompatibility`, `MacContextCapture`, `TextInsertion`)
- License file: `Vendor/KeyType/LICENSE`

## Scrawl
- Source: https://github.com/kitlangton/scrawl
- License: MIT License (Copyright (c) 2026 Kit Langton)
- Adapted components:
  - `Sources/PrefillBridge/SceneDiff.swift` (64×36 luma thumbnail and 8×6 block transition diff from `src/keyframes.rs`)
  - `Sources/Prefill/StudioAudio.swift` (macOS 26+ `SpeechAnalyzer` live transcription pattern from `helper/LiveTranscribe.swift`)
- License file: `Vendor/Scrawl/LICENSE`
