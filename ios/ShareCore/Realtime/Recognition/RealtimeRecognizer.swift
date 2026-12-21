import AVFoundation
import CoreMedia
import Foundation

protocol RealtimeRecognizer: AnyObject {
    var sampleRate: Int { get }

    func start(model: RecognitionModelDescriptor, locale: Locale, sessionID: UUID) async throws
    func append(_ sampleBuffer: CMSampleBuffer)
    func append(_ pcmBuffer: AVAudioPCMBuffer)
    func setPaused(_ isPaused: Bool)
    func stop() async
}

enum RealtimeRecognizerError: LocalizedError {
    case unsupportedModel(String)
    case audioBacklogExceeded
    case audioBufferAllocationFailed

    var errorDescription: String? {
        switch self {
        case let .unsupportedModel(modelID):
            return "Unsupported recognition model: \(modelID)"
        case .audioBacklogExceeded:
            return "Realtime recognition could not keep up with the audio stream."
        case .audioBufferAllocationFailed:
            return "Realtime recognition could not allocate an audio buffer."
        }
    }
}

final class RealtimeRecognizerSlot: @unchecked Sendable {
    /// Audio captured while the recognizer loads; replayed once it is set.
    private static let maximumStartupBufferDuration: TimeInterval = 15

    private let lock = NSLock()
    private var recognizer: (any RealtimeRecognizer)?
    private var startupBuffer: [AVAudioPCMBuffer] = []
    private var startupBufferedDuration: TimeInterval = 0
    private var isBufferingStartupAudio = false
    private var isPaused = false
    private var appendedDuration: TimeInterval = 0

    /// Audio handed to the current recognizer, on the same timeline as its text offsets.
    var appendedAudioDuration: TimeInterval {
        lock.withLock { appendedDuration }
    }

    func beginStartupBuffering() {
        lock.lock()
        startupBuffer.removeAll()
        startupBufferedDuration = 0
        isBufferingStartupAudio = true
        lock.unlock()
    }

    func endStartupBuffering() {
        lock.lock()
        startupBuffer.removeAll()
        startupBufferedDuration = 0
        isBufferingStartupAudio = false
        lock.unlock()
    }

    func set(_ recognizer: (any RealtimeRecognizer)?) {
        lock.lock()
        defer { lock.unlock() }
        self.recognizer = recognizer
        isPaused = false
        appendedDuration = 0
        guard let recognizer else { return }
        let replay = startupBuffer
        startupBuffer.removeAll()
        startupBufferedDuration = 0
        isBufferingStartupAudio = false
        for buffer in replay {
            appendedDuration += Double(buffer.frameLength) / buffer.format.sampleRate
            recognizer.append(buffer)
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        let recognizer = lock.withLock {
            if self.recognizer != nil, !isPaused {
                let duration = CMSampleBufferGetDuration(sampleBuffer).seconds
                appendedDuration += duration.isFinite ? duration : 0
            }
            return self.recognizer
        }
        recognizer?.append(sampleBuffer)
    }

    func append(_ pcmBuffer: AVAudioPCMBuffer) {
        lock.lock()
        guard let recognizer else {
            if isBufferingStartupAudio {
                startupBuffer.append(pcmBuffer)
                startupBufferedDuration += Double(pcmBuffer.frameLength) / pcmBuffer.format.sampleRate
                while startupBufferedDuration > Self.maximumStartupBufferDuration, let first = startupBuffer.first {
                    startupBuffer.removeFirst()
                    startupBufferedDuration -= Double(first.frameLength) / first.format.sampleRate
                }
            }
            lock.unlock()
            return
        }
        if !isPaused {
            appendedDuration += Double(pcmBuffer.frameLength) / pcmBuffer.format.sampleRate
        }
        lock.unlock()
        recognizer.append(pcmBuffer)
    }

    func setPaused(_ isPaused: Bool) {
        let recognizer = lock.withLock {
            self.isPaused = isPaused
            return self.recognizer
        }
        recognizer?.setPaused(isPaused)
    }

    func stop() async {
        let recognizer = takeRecognizer()
        await recognizer?.stop()
    }

    private func takeRecognizer() -> (any RealtimeRecognizer)? {
        lock.lock()
        defer { lock.unlock() }
        let recognizer = recognizer
        self.recognizer = nil
        return recognizer
    }
}

final class RealtimeCallbackDrain: @unchecked Sendable {
    private let group = DispatchGroup()

    func enter() {
        group.enter()
    }

    func leave() {
        group.leave()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .userInitiated)) {
                continuation.resume()
            }
        }
    }

    @discardableResult
    func untrackedMainActorTask(
        _ operation: @escaping @MainActor @Sendable () async -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            await operation()
        }
    }
}

extension RealtimeLiveSpeechTranscriber: RealtimeRecognizer {
    var sampleRate: Int { RecognitionModelDescriptor.appleSpeech.sampleRate }

    func start(model: RecognitionModelDescriptor, locale: Locale, sessionID: UUID) async throws {
        guard model.runtime == .appleSpeech else {
            throw RealtimeRecognizerError.unsupportedModel(model.id)
        }
        try await start(locale: locale, sessionID: sessionID)
    }
}
