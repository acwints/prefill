@preconcurrency import AVFoundation
import Foundation
import Speech

/// On-device streaming microphone transcription using macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber`.
/// Adapted from Scrawl (`kitlangton/scrawl`, `helper/LiveTranscribe.swift`, MIT License).
/// Runs completely locally on Apple Silicon with zero cloud audio cost.
@MainActor
final class StudioAudio {
    private struct MicDenied: Error {}
    static let micDenied = "Grant Microphone access to Prefill for Studio Mic"

    /// One run of the mic. Each start gets its own, so a run still finishing its last words can't disturb the next one.
    @MainActor
    final class Session {
        fileprivate var task: Task<Void, Never>?
        /// Stops the recognizer without waiting for a result.
        var cancelRecognition: (() -> Void)?
        private(set) var stopped = false
        private var closed = false
        private var endCapture: (() -> Void)?
        private var unfinished = ""
        private let onTranscript: (String) -> Void

        fileprivate init(onTranscript: @escaping (String) -> Void) { self.onTranscript = onTranscript }

        /// Call right before the mic opens. `endCapture` releases the mic and tells the recognizer the audio is over.
        func open(endCapture: @escaping () -> Void) throws {
            if stopped || closed { throw CancellationError() }
            self.endCapture = endCapture
        }

        func heard(_ text: String, isFinal: Bool) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !closed, !text.isEmpty else { return }
            unfinished = isFinal ? "" : text
            if isFinal { onTranscript(text) }
        }

        func releaseMic() {
            endCapture?()
            endCapture = nil
        }

        fileprivate func stop(limit: Duration) {
            stopped = true
            guard endCapture != nil else { return close() }
            releaseMic()
            Task {
                try? await Task.sleep(for: limit)
                close()
            }
        }

        /// Ends the run, keeping words the recognizer never marked final.
        fileprivate func close() {
            guard !closed else { return }
            closed = true
            releaseMic()
            if !unfinished.isEmpty { onTranscript(unfinished) }
            cancelRecognition?()
            task?.cancel()
        }
    }

    var onTranscript: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?

    private let finishLimit: Duration
    private let listen: @MainActor (Session) async throws -> Void
    private var session: Session?

    init(finishLimit: Duration = .seconds(2), listen: @escaping @MainActor (Session) async throws -> Void = StudioAudio.listen) {
        self.finishLimit = finishLimit
        self.listen = listen
    }

    func start() {
        guard session == nil else { return }
        let session = Session { [weak self] in self?.onTranscript?($0) }
        self.session = session
        onStatus?(nil)

        session.task = Task { [weak self, listen] in
            do {
                try await listen(session)
            } catch is MicDenied {
                Log.write("studio-mic: microphone permission denied")
                self?.onStatus?(Self.micDenied)
            } catch {
                if !session.stopped {
                    Log.write("studio-mic error: \(error)")
                    self?.onStatus?("Studio Mic: \(error.localizedDescription)")
                }
            }
            session.close()
            if self?.session === session { self?.session = nil }
        }
    }

    /// Releases the mic at once. The last words still arrive, within `finishLimit`.
    func stop() {
        session?.stop(limit: finishLimit)
        session = nil
    }

    private static func listen(_ session: Session) async throws {
        guard await requestMicAccess() else { throw MicDenied() }

        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            do {
                return try await runSpeechAnalyzer(session)
            } catch {
                if session.stopped { return }
                Log.write("studio-mic SpeechAnalyzer unavailable (\(error.localizedDescription)) — falling back to SFSpeechRecognizer")
                session.releaseMic()
            }
        }
        #endif

        try await runSFSpeechRecognizer(session)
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

    private static func runSFSpeechRecognizer(_ session: Session) async throws {
        guard await requestSpeechRecognitionAccess() else {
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

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Prefill.StudioAudio", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No active microphone input format"
            ])
        }
        try session.open {
            inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            req.endAudio()
        }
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
            let task = recognizer.recognitionTask(with: req) { result, err in
                let text = result?.bestTranscription.formattedString ?? ""
                let isFinal = result?.isFinal ?? false
                let hasError = err != nil
                Task { @MainActor in
                    session.heard(text, isFinal: isFinal)
                    if isFinal || hasError {
                        finishOnce()
                    }
                }
            }
            session.cancelRecognition = { task.cancel() }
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
    private static func runSpeechAnalyzer(_ session: Session) async throws {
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

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        try await analyzer.prepareToAnalyze(in: targetFormat)

        try session.open {
            inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            cont.finish()
        }
        let resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    session.heard(String(result.text.characters), isFinal: result.isFinal)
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
