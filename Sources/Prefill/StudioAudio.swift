@preconcurrency import AVFoundation
import Foundation
import Speech

/// On-device streaming microphone transcription using macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber`.
/// Adapted from Scrawl (`kitlangton/scrawl`, `helper/LiveTranscribe.swift`, MIT License).
/// Runs completely locally on Apple Silicon with zero cloud audio cost.
@MainActor
final class StudioAudio {
    static let micDenied = "Grant Microphone access to Prefill for Studio Mic"

    var onTranscript: ((String) -> Void)?
    /// Fired for partial/in-progress phrases so short recordings never miss the last spoken words on stop.
    var onVolatileTranscript: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    private(set) var isRunning = false

    private var runTask: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var continuation: Any?
    private var legacyRequest: SFSpeechAudioBufferRecognitionRequest?
    private var legacyTask: SFSpeechRecognitionTask?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        onStatus?(nil)

        runTask = Task { [weak self] in
            guard let self else { return }
            let granted = await Self.requestMicAccess()
            guard granted, !Task.isCancelled else {
                self.isRunning = false
                if !granted {
                    self.onStatus?(Self.micDenied)
                    Log.write("studio-mic: microphone permission denied")
                }
                return
            }

            var usedModern = false
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                do {
                    try await self.runSpeechAnalyzer()
                    usedModern = true
                } catch is CancellationError {
                    usedModern = true
                } catch {
                    Log.write("studio-mic SpeechAnalyzer unavailable (\(error.localizedDescription)) — falling back to SFSpeechRecognizer")
                    self.cleanupEngine()
                }
            }
            #endif

            if !usedModern, !Task.isCancelled {
                do {
                    try await self.runSFSpeechRecognizer()
                } catch is CancellationError {
                    // Expected on stop.
                } catch {
                    Log.write("studio-mic SFSpeechRecognizer error: \(error)")
                    self.onStatus?("Studio Mic: \(error.localizedDescription)")
                }
            }

            self.cleanupEngine()
            self.isRunning = false
        }
    }

    func stop() {
        isRunning = false
        cleanupEngine()
        legacyTask?.cancel()
        legacyTask = nil
        runTask?.cancel()
        runTask = nil
    }

    /// Gracefully ends mic capture and lets the recognizer flush the last spoken words (up to ~550ms)
    /// before tearing down, so short 3-10s recordings always capture the full spoken sentence.
    func stopAndFlush(maxWaitMs: UInt64 = 550) async {
        guard isRunning else { return }
        isRunning = false
        cleanupEngine()
        if let task = runTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await task.value }
                group.addTask { try? await Task.sleep(nanoseconds: maxWaitMs * 1_000_000) }
                _ = await group.next()
                group.cancelAll()
            }
            task.cancel()
        }
        legacyTask?.cancel()
        legacyTask = nil
        runTask = nil
    }

    private func cleanupEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        legacyRequest?.endAudio()
        legacyRequest = nil
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            (continuation as? AsyncStream<AnalyzerInput>.Continuation)?.finish()
        }
        #endif
        continuation = nil
    }

    private static func requestSpeechRecognitionAccess() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    private func runSFSpeechRecognizer() async throws {
        guard await Self.requestSpeechRecognitionAccess() else {
            throw NSError(domain: "Prefill.StudioAudio", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Grant Speech Recognition access to Prefill in System Settings"
            ])
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw NSError(domain: "Prefill.StudioAudio", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "SFSpeechRecognizer is unavailable"
            ])
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        self.legacyRequest = req

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Prefill.StudioAudio", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No active microphone input format"
            ])
        }
        self.engine = audioEngine

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
        Log.write("studio-mic: live SFSpeechRecognizer started (onDevice=\(recognizer.supportsOnDeviceRecognition))")

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finishOnce: @MainActor () -> Void = {
                guard !resumed else { return }
                resumed = true
                cont.resume()
            }
            self.legacyTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
                let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let isFinal = result?.isFinal ?? false
                let hasError = err != nil
                Task { @MainActor [weak self] in
                    if !text.isEmpty {
                        if isFinal {
                            self?.onTranscript?(text)
                        } else {
                            self?.onVolatileTranscript?(text)
                        }
                    }
                    if isFinal || hasError {
                        finishOnce()
                    }
                }
            }
        }
    }

    /// Post-stop backup transcription directly from a recorded `.mp4` file (uses on-device `SFSpeechRecognizer`).
    static func transcribeMediaFile(_ url: URL, timeoutSeconds: Double = 3.0) async -> String {
        guard await requestSpeechRecognitionAccess() else { return "" }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            return ""
        }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            var resumed = false
            var best = ""
            var task: SFSpeechRecognitionTask?

            let finishOnce: @MainActor (String) -> Void = { value in
                guard !resumed else { return }
                resumed = true
                task?.cancel()
                cont.resume(returning: value)
            }

            task = recognizer.recognitionTask(with: req) { result, err in
                let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let isFinal = result?.isFinal ?? false
                let hasError = err != nil
                Task { @MainActor in
                    if !text.isEmpty { best = text }
                    if isFinal || hasError {
                        finishOnce(best)
                    }
                }
            }

            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                finishOnce(best)
            }
        }
    }

    private static func requestMicAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private func runSpeechAnalyzer() async throws {
        guard SpeechTranscriber.isAvailable else {
            throw NSError(domain: "Prefill.StudioAudio", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "On-device SpeechTranscriber is unavailable on this Mac"
            ])
        }

        let supported = await SpeechTranscriber.supportedLocales
        let preferred = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        let locale: Locale
        if let preferred, supported.contains(where: { $0.identifier(.bcp47) == preferred.identifier(.bcp47) }) {
            locale = preferred
        } else if let english = supported.first(where: { $0.language.languageCode == .english }) {
            locale = english
        } else if let first = supported.first {
            locale = first
        } else {
            throw NSError(domain: "Prefill.StudioAudio", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "No supported on-device speech locale found"
            ])
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: []
        )

        let status = await AssetInventory.status(forModules: [transcriber])
        if status != .installed {
            if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                Log.write("studio-mic: downloading on-device speech model for \(locale.identifier)")
                try await installRequest.downloadAndInstall()
            } else {
                throw NSError(domain: "Prefill.StudioAudio", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "On-device speech model for \(locale.identifier) is not installed"
                ])
            }
        }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Prefill.StudioAudio", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No active microphone input format"
            ])
        }

        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) ?? inputFormat
        let converter: AVAudioConverter? = (targetFormat == inputFormat)
            ? nil
            : AVAudioConverter(from: inputFormat, to: targetFormat)

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        self.engine = audioEngine
        self.continuation = cont

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        try await analyzer.prepareToAnalyze(in: targetFormat)

        let resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let isFinal = result.isFinal
                    await MainActor.run {
                        if isFinal {
                            self?.onTranscript?(text)
                        } else {
                            self?.onVolatileTranscript?(text)
                        }
                    }
                }
            } catch is CancellationError {
                // Expected on stop.
            } catch {
                Log.write("studio-mic results error: \(error)")
            }
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            guard let converted = Self.convertBuffer(buffer, using: converter, to: targetFormat) else { return }
            cont.yield(AnalyzerInput(buffer: converted))
        }

        audioEngine.prepare()
        try audioEngine.start()
        Log.write("studio-mic: live on-device transcription started (\(locale.identifier))")

        defer {
            resultsTask.cancel()
        }
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask.value
    }

    private nonisolated static func convertBuffer(
        _ buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter?,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var provided = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if provided {
                status.pointee = .noDataNow
                return nil
            }
            provided = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return out
    }
    #endif
}
