import AVFoundation
import Speech

enum TranscriberError: LocalizedError {
    case unsupportedLocale(String)
    case noAudioFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let id):
            return "On-device transcription does not support the language \(id)."
        case .noAudioFormat:
            return "The speech model is not installed yet. Connect to the internet and start again."
        }
    }
}

/// Turns one live audio stream into text on this Mac with Apple's SpeechAnalyzer.
/// No audio leaves the machine and nothing is written to disk here.
///
/// The streaming setup (volatile results, model download and reservation, buffer
/// conversion) follows FluidInference/swift-scribe (MIT). See ACKNOWLEDGMENTS.md.
final class LiveTranscriber: @unchecked Sendable {
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?
    /// Guards the fields that the audio thread reads while the main thread starts or stops.
    private let lock = NSLock()

    /// `onResult(text, isFinal)`: partial text is replaced by later results until `isFinal` is true.
    func start(
        locale: Locale,
        onResult: @escaping @Sendable (String, Bool) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriberError.unsupportedLocale(locale.identifier)
        }
        let transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )

        // Downloads the on-device speech model the first time (needs internet once).
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        // Keep the model reserved for this app so the system does not evict it mid-call.
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47) == supported.identifier(.bcp47) }) {
            _ = try? await AssetInventory.reserve(locale: supported)
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriberError.noAudioFormat
        }

        let (sequence, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        self.transcriber = transcriber
        self.analyzer = analyzer
        lock.withLock {
            self.analyzerFormat = format
            self.input = continuation
        }

        resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    onResult(text, result.isFinal)
                }
            } catch is CancellationError {
                // Normal on stop.
            } catch {
                onError(error)
            }
        }

        try await analyzer.start(inputSequence: sequence)
    }

    /// Called from audio threads. Converts to the model's format and queues the audio.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let format = analyzerFormat, let input, buffer.frameLength > 0 else { return }
        guard let converted = convert(buffer, to: format) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    func stop() async {
        lock.withLock {
            input?.finish()
            input = nil
            analyzerFormat = nil
            converter = nil
        }
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        // Give the last results a moment to arrive, then stop listening for them.
        try? await Task.sleep(for: .milliseconds(300))
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
        transcriber = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format {
            // Copy, because the caller may reuse the memory behind `buffer`.
            guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return nil }
            copy.frameLength = buffer.frameLength
            let src = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (s, d) in zip(src, dst) {
                if let sData = s.mData, let dData = d.mData {
                    memcpy(dData, sData, Int(min(s.mDataByteSize, d.mDataByteSize)))
                }
            }
            return copy
        }

        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
