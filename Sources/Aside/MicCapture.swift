import AVFoundation

enum CaptureError: LocalizedError {
    case microphoneDenied
    case noMicrophone
    case coreAudio(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Microphone access is off. Turn it on in System Settings > Privacy & Security > Microphone."
        case .noMicrophone:
            return "No microphone found."
        case .coreAudio(let step, let status):
            return "Could not capture the Mac's audio (\(step), code \(status)). Check System Settings > Privacy & Security > Screen & System Audio Recording."
        }
    }
}

/// Captures the user's own voice from the default microphone.
final class MicCapture {
    private let engine = AVAudioEngine()
    private var running = false

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noMicrophone }
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            onBuffer(buffer)
        }
        engine.prepare()
        try engine.start()
        running = true
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }
}
