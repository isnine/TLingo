import AVFoundation
import Foundation

public enum RealtimeHistorySpeakerProgress: Equatable, Sendable {
    case preparingAudio
    case identifying
    case translating(completed: Int, total: Int)
}

public enum RealtimeHistorySpeakerIdentifierError: LocalizedError, Equatable {
    case premiumRequired
    case unavailable
    case recordingUnavailable
    case speechNotRecognized
    case unsupportedLanguage

    public var errorDescription: String? {
        switch self {
        case .premiumRequired:
            return String(localized: "Speaker identification requires TLingo Premium.")
        case .unavailable:
            return String(localized: "Speaker identification is unavailable. Try again later.")
        case .recordingUnavailable:
            return String(localized: "No recording is available for the selected audio source.")
        case .speechNotRecognized:
            return String(localized: "No speech was recognized in the selected recording.")
        case .unsupportedLanguage:
            return String(localized: "This history language pair cannot be translated.")
        }
    }
}

struct RealtimeHistorySpeakerWord: Equatable {
    /// Includes the space before the next word.
    let text: String
    var speaker: Int
    let start: TimeInterval
    let end: TimeInterval
}

/// Uploads a finished recording to Gemini and rebuilds its transcript with speaker labels.
public enum RealtimeHistorySpeakerIdentifier {
    public static let modelID = "gemini-transcribe-1"
    private static let modelDisplayName = "Gemini Transcribe 1"
    private static let path = "/realtime/gemini-speakers"
    /// Gemini labels speakers in at most 15 minutes of audio per request.
    private static let windowDuration: TimeInterval = 15 * 60
    /// Adjacent windows share this much audio, so the same voice can be matched across them.
    private static let overlapDuration: TimeInterval = 2 * 60
    private static let sentenceBreakDuration: TimeInterval = 12
    private static let pauseBreakDuration: TimeInterval = 2

    @concurrent
    public static func identify(
        session: RealtimeHistorySession,
        source: RealtimeHistoryAudioSource,
        progress: @escaping @MainActor @Sendable (RealtimeHistorySpeakerProgress) -> Void
    ) async throws -> RealtimeHistoryTrack {
        guard let recording = session.audioRecordings.first(where: { $0.source == source && $0.hasPlayableAudio }) else {
            throw RealtimeHistorySpeakerIdentifierError.recordingUnavailable
        }
        guard let sourceLanguage = SourceLanguageOption.realtimeOption(englishName: session.sourceLanguage),
              let targetLanguage = TargetLanguageOption.realtimeOption(englishName: session.targetLanguage)
        else {
            throw RealtimeHistorySpeakerIdentifierError.unsupportedLanguage
        }

        await progress(.preparingAudio)
        let pcmURL = try await RealtimeHistoryAudioTimeline.makeTemporaryPCMFile(for: recording)
        defer { try? FileManager.default.removeItem(at: pcmURL) }
        let words = try await recognize(pcmURL: pcmURL, progress: progress)
        let segments = Self.segments(from: words, source: source)
        guard !segments.isEmpty else {
            throw RealtimeHistorySpeakerIdentifierError.speechNotRecognized
        }

        await progress(.translating(completed: 0, total: segments.count))
        let indexes = Dictionary(uniqueKeysWithValues: segments.enumerated().map { ($1.transcript.id, $0) })
        let translated = try await RealtimeHistoryAudioPostProcessor.translateTranscriptSegments(
            segments.map(\.transcript),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            translateText: { text in
                try await AppleTranslationService.shared.translateRealtimeSentencesWithInstalledLanguages(
                    text: text,
                    source: sourceLanguage.localeLanguage,
                    target: targetLanguage.localeLanguage
                ).response.get()
            },
            onSegmentTranslated: { segment in
                await progress(.translating(completed: (indexes[segment.id] ?? 0) + 1, total: segments.count))
            }
        )
        return RealtimeHistoryTrack(
            audioSource: source,
            endedOffset: RealtimeHistoryAudioTimeline.duration(for: recording),
            recognitionModelID: modelID,
            recognitionModelDisplayName: modelDisplayName,
            translationProviderID: ModelConfig.appleTranslateID,
            translationProviderDisplayName: ModelConfig.appleTranslate.displayName,
            segments: zip(translated, segments).map { segment, recognized in
                RealtimeHistoryTrackSegment(
                    id: segment.id,
                    offset: segment.offset,
                    duration: segment.duration,
                    speakerID: "G\(recognized.speaker + 1)",
                    sourceText: segment.text,
                    translatedText: segment.translatedText,
                    relation: segment.translatedText.isEmpty ? .sourceOnly : .paired
                )
            },
            updatedAt: Date()
        )
    }

    // MARK: - Recognition

    private struct Response: Decodable {
        struct Word: Decodable {
            let text: String
            let speaker: String?
            let start: TimeInterval
            let end: TimeInterval
        }

        let words: [Word]
    }

    private static func recognize(
        pcmURL: URL,
        progress: @escaping @MainActor @Sendable (RealtimeHistorySpeakerProgress) -> Void
    ) async throws -> [RealtimeHistorySpeakerWord] {
        let pcmFile = try AVAudioFile(forReading: pcmURL)
        let sampleRate = pcmFile.processingFormat.sampleRate
        let duration = Double(pcmFile.length) / sampleRate
        var words: [RealtimeHistorySpeakerWord] = []
        var windowStart: TimeInterval = 0
        while true {
            try Task.checkCancellation()
            let windowEnd = min(windowStart + windowDuration, duration)
            let audio = try encodedAudio(
                from: pcmFile,
                frames: AVAudioFramePosition(windowStart * sampleRate) ..< AVAudioFramePosition(windowEnd * sampleRate)
            )
            await progress(.identifying)
            let window = try await requestWords(audio: audio, offset: windowStart)
            words = merging(window, into: words, overlap: windowStart ..< windowStart + overlapDuration)
            guard windowEnd < duration else { return words }
            windowStart = windowEnd - overlapDuration
        }
    }

    private static func encodedAudio(
        from pcmFile: AVAudioFile,
        frames: Range<AVAudioFramePosition>
    ) throws -> Data {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TLingo-Speakers-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = pcmFile.processingFormat
        let output = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32000,
            ],
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        pcmFile.framePosition = frames.lowerBound
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else {
            throw RealtimeHistoryAudioTimelineError.conversionUnavailable
        }
        while pcmFile.framePosition < frames.upperBound {
            let remaining = frames.upperBound - pcmFile.framePosition
            try pcmFile.read(into: buffer, frameCount: min(buffer.frameCapacity, AVAudioFrameCount(remaining)))
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
        }
        output.close()
        return try Data(contentsOf: url)
    }

    private static func requestWords(audio: Data, offset: TimeInterval) async throws -> [RealtimeHistorySpeakerWord] {
        struct Body: Encodable {
            let audio: Data
            let customVocabulary: [String]
        }

        let body = try JSONEncoder().encode(Body(audio: audio, customVocabulary: RealtimeCustomWords.load()))
        let data: Data
        do {
            data = try await RealtimeGeminiTranscribeRecognizer.requestToken(path: path, body: body, timeout: 300)
        } catch RealtimeGeminiLiveError.premiumRequired {
            throw RealtimeHistorySpeakerIdentifierError.premiumRequired
        } catch RealtimeGeminiLiveError.unavailable {
            throw RealtimeHistorySpeakerIdentifierError.unavailable
        }
        var speakers: [String: Int] = [:]
        var current = 0
        return try JSONDecoder().decode(Response.self, from: data).words.map { word in
            if let label = word.speaker {
                current = speakers[label, default: speakers.count]
                speakers[label] = current
            }
            return RealtimeHistorySpeakerWord(
                text: word.text,
                speaker: current,
                start: word.start + offset,
                end: word.end + offset
            )
        }
    }

    // MARK: - Assembly

    /// Speaker numbers only hold within one window, so voices heard in both windows are matched by when
    /// they speak during the overlap; voices first heard in the new window get new numbers.
    static func merging(
        _ window: [RealtimeHistorySpeakerWord],
        into words: [RealtimeHistorySpeakerWord],
        overlap: Range<TimeInterval>
    ) -> [RealtimeHistorySpeakerWord] {
        guard !words.isEmpty else { return window }

        struct Pair: Hashable {
            let new: Int
            let old: Int
        }
        var sharedTime: [Pair: TimeInterval] = [:]
        let oldWords = words.filter { $0.end > overlap.lowerBound }
        for new in window where new.start < overlap.upperBound {
            for old in oldWords where old.start < new.end && new.start < old.end {
                sharedTime[Pair(new: new.speaker, old: old.speaker), default: 0] +=
                    min(old.end, new.end) - max(old.start, new.start)
            }
        }
        var numbers: [Int: Int] = [:]
        for (pair, _) in sharedTime.sorted(by: { $0.value > $1.value })
            where numbers[pair.new] == nil && !numbers.values.contains(pair.old)
        {
            numbers[pair.new] = pair.old
        }
        var nextNumber = (words.map(\.speaker).max() ?? -1) + 1
        let middle = (overlap.lowerBound + overlap.upperBound) / 2
        var merged = words.filter { $0.start < middle }
        for var word in window where word.start >= middle {
            if numbers[word.speaker] == nil {
                numbers[word.speaker] = nextNumber
                nextNumber += 1
            }
            word.speaker = numbers[word.speaker] ?? word.speaker
            merged.append(word)
        }
        return merged
    }

    /// One segment per speaker turn; long turns break at sentence ends and pauses.
    static func segments(
        from words: [RealtimeHistorySpeakerWord],
        source: RealtimeHistoryAudioSource
    ) -> [(speaker: Int, transcript: RealtimeHistoryTranscriptSegment)] {
        var turns: [[RealtimeHistorySpeakerWord]] = []
        for word in words {
            if let turn = turns.last, let first = turn.first, let last = turn.last,
               last.speaker == word.speaker,
               word.start - last.end < pauseBreakDuration,
               last.end - first.start < sentenceBreakDuration || !endsSentence(last.text)
            {
                turns[turns.count - 1].append(word)
            } else {
                turns.append([word])
            }
        }
        return turns.compactMap { turn in
            let text = turn.map(\.text).joined().whitespaceTrimmed
            guard let first = turn.first, let last = turn.last, !text.isEmpty else { return nil }
            return (first.speaker, RealtimeHistoryTranscriptSegment(
                source: source,
                offset: first.start,
                duration: max(0.5, last.end - first.start),
                text: text
            ))
        }
    }

    private static func endsSentence(_ text: String) -> Bool {
        text.whitespaceTrimmed.last.map { ".!?。！？…".contains($0) } ?? false
    }
}
