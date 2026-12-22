import Foundation

public struct RealtimeLatency: Codable, Equatable, Sendable {
    /// `nil` when the recognizer does not report where its text sits in the audio.
    public fileprivate(set) var recognitionMilliseconds: Int?
    public fileprivate(set) var translationMilliseconds: Int?
    private var newestTextOffset: TimeInterval = 0

    public init() {}

    /// Measures how far the captured audio is ahead of newly recognized text.
    mutating func noteRecognition(_ result: RealtimeRecognitionResult, capturedAudioDuration: TimeInterval) {
        guard let snapshot = result.snapshot,
              let textOffset = (snapshot.pendingSegment ?? snapshot.stableSegments.last)?.endOffset
              ?? snapshot.tokenTimings.last?.endTime,
              textOffset > newestTextOffset
        else { return }
        newestTextOffset = textOffset
        recognitionMilliseconds = Self.milliseconds(from: capturedAudioDuration - textOffset)
    }

    mutating func noteTranslation(of request: RealtimeTextTranslationRequest) {
        translationMilliseconds = Self.milliseconds(from: Date().timeIntervalSince(request.createdAt))
    }

    fileprivate static func milliseconds(from duration: TimeInterval) -> Int {
        Int((max(duration, 0) * 1000).rounded())
    }
}

/// Measures Gemini Live latency as the audio sent but not yet answered. The server reports the audio
/// each response consumed as tokens, so pauses and reconnects do not count as delay.
struct RealtimeGeminiLiveLatencyMeter {
    static let audioTokensPerSecond = 25.0

    private(set) var latency = RealtimeLatency()
    private var sentDuration: TimeInterval = 0
    private var lastChunkDuration: TimeInterval = 0
    private var lastSentAt: TimeInterval = 0
    private var processedDuration: TimeInterval = 0
    private var sourceReceivedOffset: TimeInterval?

    /// Audio offsets restart with each socket.
    mutating func beginConnection() {
        let latency = latency
        self = Self()
        self.latency = latency
    }

    mutating func noteSent(duration: TimeInterval, at time: TimeInterval) {
        sentDuration += duration
        lastChunkDuration = duration
        lastSentAt = time
    }

    mutating func noteSource(at time: TimeInterval) {
        sourceReceivedOffset = audioOffset(at: time)
    }

    /// Usage follows the source transcription of the same audio.
    mutating func noteProcessed(audioTokenCount: Int) {
        processedDuration += Double(audioTokenCount) / Self.audioTokensPerSecond
        guard let sourceReceivedOffset else { return }
        latency.recognitionMilliseconds = RealtimeLatency.milliseconds(from: sourceReceivedOffset - processedDuration)
        self.sourceReceivedOffset = nil
    }

    mutating func noteTranslation(at time: TimeInterval) {
        guard processedDuration > 0 else { return }
        latency.translationMilliseconds = RealtimeLatency.milliseconds(from: audioOffset(at: time) - processedDuration)
    }

    private func audioOffset(at time: TimeInterval) -> TimeInterval {
        sentDuration + min(max(0, time - lastSentAt), lastChunkDuration)
    }
}
