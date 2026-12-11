import Foundation

public struct RealtimeLatency: Codable, Equatable, Sendable {
    /// `nil` when the recognizer does not report where its text sits in the audio.
    public private(set) var recognitionMilliseconds: Int?
    public private(set) var translationMilliseconds: Int?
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

    private static func milliseconds(from duration: TimeInterval) -> Int {
        Int((max(0, duration) * 1000).rounded())
    }
}
