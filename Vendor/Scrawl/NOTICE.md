# Ported Algorithms from Scrawl

Two Swift components in Prefill are adapted from [kitlangton/scrawl](https://github.com/kitlangton/scrawl)
under the MIT License (see [LICENSE](./LICENSE)):

- `Sources/PrefillBridge/SceneDiff.swift`: 64×36 luma thumbnail and `8×6`-block 4th-highest scene transition diff, adapted from `src/keyframes.rs`.
- `Sources/Prefill/StudioAudio.swift`: macOS 26+ on-device `SpeechAnalyzer` / `SpeechTranscriber` streaming pipeline, adapted from `helper/LiveTranscribe.swift` and `helper/Media.swift`.
