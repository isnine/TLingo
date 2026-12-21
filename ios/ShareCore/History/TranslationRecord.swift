//
//  TranslationRecord.swift
//  ShareCore
//
//  Created by Zander Wang on 2026/03/13.
//

import Foundation
import SwiftData

private let recordJSONDecoder = JSONDecoder()
private let recordJSONEncoder = JSONEncoder()

public extension TimeInterval {
    var clockLabel: String {
        let totalSeconds = max(0, Int(rounded()))
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

private extension TimeInterval {
    var minuteSecondLabel: String {
        let totalSeconds = max(0, Int(rounded()))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

public struct RealtimeHistorySegment: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var offset: TimeInterval
    public var sourceText: String
    public var translatedText: String

    public init(
        id: UUID = UUID(),
        offset: TimeInterval,
        sourceText: String,
        translatedText: String
    ) {
        self.id = id
        self.offset = offset
        self.sourceText = sourceText
        self.translatedText = translatedText
    }

    public var offsetLabel: String {
        offset.clockLabel
    }
}

public struct RealtimeHistoryAudioSegment: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var relativePath: String
    public var offset: TimeInterval
    public var duration: TimeInterval
    public var byteCount: Int64
}

public enum RealtimeHistoryAudioSource: String, Codable, Hashable, Sendable {
    case importedAudio
    case macAudio
    case microphone

    public var title: String {
        switch self {
        case .importedAudio:
            String(localized: "Imported Audio")
        case .macAudio:
            String(localized: "Mac Audio")
        case .microphone:
            String(localized: "Microphone")
        }
    }

    public var systemImage: String {
        switch self {
        case .importedAudio:
            "waveform.badge.plus"
        case .macAudio:
            "speaker.wave.2.fill"
        case .microphone:
            "mic.fill"
        }
    }
}

public enum RealtimeHistoryInputSource: String, Codable, Hashable, Sendable {
    case importedAudio
    case macAudio
    case microphone
    case iphoneAudio
}

public struct RealtimeHistoryAudioRecording: Codable, Hashable, Sendable {
    public var id = UUID()
    public var source: RealtimeHistoryAudioSource = .microphone
    public var directoryName: String
    public var format = "m4a"
    public var sampleRate: Double
    public var channelCount: Int
    public var segments: [RealtimeHistoryAudioSegment]

    public var duration: TimeInterval {
        segments.reduce(0) { $0 + $1.duration }
    }

    public var hasPlayableAudio: Bool {
        !segments.isEmpty
    }

    public var durationLabel: String {
        duration.minuteSecondLabel
    }
}

public extension RealtimeHistoryAudioRecording {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decode(.id, default: UUID())
        source = container.decode(.source, default: .microphone)
        directoryName = try container.decode(String.self, forKey: .directoryName)
        format = container.decode(.format, default: "m4a")
        sampleRate = try container.decode(Double.self, forKey: .sampleRate)
        channelCount = try container.decode(Int.self, forKey: .channelCount)
        segments = try container.decode([RealtimeHistoryAudioSegment].self, forKey: .segments)
    }
}

public struct RealtimeHistoryTranscriptSegment: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var source: RealtimeHistoryAudioSource
    public var offset: TimeInterval
    public var duration: TimeInterval
    public var text: String
    public var translatedText = ""
}

public struct RealtimeHistoryConversationItem: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var source: RealtimeHistoryAudioSource
    public var offset: TimeInterval
    public var text: String
    public var translatedText = ""
}

public struct RealtimeHistoryTranscriptionModel: Codable, Hashable, Sendable {
    public var source: RealtimeHistoryAudioSource
    public var modelID: String
    public var modelDisplayName: String
}

public enum RealtimeHistoryTrackSegmentRelation: String, Codable, Hashable, Sendable {
    case paired
    case sourceOnly
    case translationOnly
}

public struct RealtimeHistoryTrackSegment: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var offset: TimeInterval
    public var duration: TimeInterval
    public var speakerID: String?
    public var sourceText: String
    public var translatedText: String
    public var relation: RealtimeHistoryTrackSegmentRelation

    public init(
        id: UUID = UUID(),
        offset: TimeInterval,
        duration: TimeInterval = 0.5,
        speakerID: String? = nil,
        sourceText: String = "",
        translatedText: String = "",
        relation: RealtimeHistoryTrackSegmentRelation
    ) {
        self.id = id
        self.offset = offset
        self.duration = duration
        self.speakerID = speakerID
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.relation = relation
    }

    public var offsetLabel: String {
        offset.clockLabel
    }

    public var endOffset: TimeInterval {
        offset + duration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        offset = try container.decode(TimeInterval.self, forKey: .offset)
        duration = container.decode(.duration, default: 0.5)
        speakerID = try? container.decode(String.self, forKey: .speakerID)
        sourceText = try container.decode(String.self, forKey: .sourceText)
        translatedText = try container.decode(String.self, forKey: .translatedText)
        relation = try container.decode(RealtimeHistoryTrackSegmentRelation.self, forKey: .relation)
    }
}

public struct RealtimeHistorySpeakerTurn: Codable, Hashable, Sendable {
    public var speakerID: String
    public var start: TimeInterval
    public var end: TimeInterval
}

/// Who spoke when in one recording. No turns means the recording holds no speech.
public struct RealtimeHistorySpeakerTimeline: Codable, Hashable, Sendable {
    public var source: RealtimeHistoryAudioSource
    /// In order and without overlaps.
    public var turns: [RealtimeHistorySpeakerTurn]
}

public struct RealtimeHistoryTrack: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var audioSource: RealtimeHistoryAudioSource?
    public var startedOffset: TimeInterval
    public var endedOffset: TimeInterval?
    public var recognitionModelID: String
    public var recognitionModelDisplayName: String
    public var translationProviderID: String
    public var translationProviderDisplayName: String
    public var segments: [RealtimeHistoryTrackSegment]
    public var updatedAt: Date?

    public init(
        id: UUID = UUID(),
        audioSource: RealtimeHistoryAudioSource? = nil,
        startedOffset: TimeInterval = 0,
        endedOffset: TimeInterval? = nil,
        recognitionModelID: String,
        recognitionModelDisplayName: String,
        translationProviderID: String,
        translationProviderDisplayName: String,
        segments: [RealtimeHistoryTrackSegment] = [],
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.audioSource = audioSource
        self.startedOffset = startedOffset
        self.endedOffset = endedOffset
        self.recognitionModelID = recognitionModelID
        self.recognitionModelDisplayName = recognitionModelDisplayName
        self.translationProviderID = translationProviderID
        self.translationProviderDisplayName = translationProviderDisplayName
        self.segments = segments
        self.updatedAt = updatedAt
    }

    public var title: String {
        "\(recognitionModelDisplayName) → \(translationProviderDisplayName)"
    }

    public func conversationSpeakerID(for speakerID: String) -> String {
        guard recognitionModelID == RecognitionModelDescriptor.mossTranscribeDiarize.id,
              let separator = speakerID.firstIndex(of: "-")
        else {
            return speakerID
        }
        let partID = speakerID[..<separator]
        let localID = speakerID[speakerID.index(after: separator)...]
        guard partID.first == "P",
              partID.dropFirst().allSatisfy(\.isNumber),
              localID.first == "S",
              localID.dropFirst().allSatisfy(\.isNumber)
        else {
            return speakerID
        }
        return String(localID)
    }

    /// Assigns each unlabeled segment to whoever speaks most of it.
    public func labelingSpeakers(with turns: [RealtimeHistorySpeakerTurn]) -> RealtimeHistoryTrack {
        guard !turns.isEmpty, segments.allSatisfy({ $0.speakerID == nil }) else { return self }
        var track = self
        for index in segments.indices {
            let segment = segments[index]
            let nextOffset = segments.indices.contains(index + 1) ? segments[index + 1].offset : .infinity
            // Live segments record only when they start, so they last until the next one.
            let end = segment.duration > 0.5 ? segment.endOffset : max(segment.endOffset, nextOffset)
            track.segments[index].speakerID = Self.speakerID(in: turns, from: segment.offset, to: end)
        }
        return track
    }

    private static func speakerID(
        in turns: [RealtimeHistorySpeakerTurn],
        from start: TimeInterval,
        to end: TimeInterval
    ) -> String? {
        var low = 0
        var high = turns.count
        while low < high {
            let middle = (low + high) / 2
            if turns[middle].end <= start {
                low = middle + 1
            } else {
                high = middle
            }
        }
        var spoken: [String: TimeInterval] = [:]
        for turn in turns[low...].prefix(while: { $0.start < end }) {
            spoken[turn.speakerID, default: 0] += min(turn.end, end) - max(turn.start, start)
        }
        if let speaker = spoken.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }) {
            return speaker.key
        }
        guard low > 0 else { return turns.first?.speakerID }
        guard low < turns.count else { return turns.last?.speakerID }
        return start - turns[low - 1].end <= turns[low].start - end ? turns[low - 1].speakerID : turns[low].speakerID
    }

    public var dominantConversationSpeakerIDs: [String]? {
        dominantConversationSpeakerIDs(minimumShare: 0.5)
    }

    public func dominantConversationSpeakerIDs(minimumShare: Double) -> [String]? {
        var durationBySpeaker: [String: TimeInterval] = [:]
        for segment in segments {
            guard let speakerID = segment.speakerID else { continue }
            durationBySpeaker[conversationSpeakerID(for: speakerID), default: 0] += max(segment.duration, 0)
        }
        let durations = durationBySpeaker.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }
        guard durations.count >= 2 else { return nil }
        let total = durations.reduce(0) { $0 + $1.value }
        guard total > 0, (durations[0].value + durations[1].value) / total > minimumShare else {
            return nil
        }
        return [durations[0].key, durations[1].key]
    }

    /// Always exactly one active segment (nil only for an empty track): the latest segment that has
    /// started, or the first one before playback reaches it, so gaps and overlaps never leave
    /// zero or two highlights.
    public func activeSegmentID(at time: TimeInterval) -> UUID? {
        // Single pass; on equal offsets the later segment wins once started, the earlier one before.
        var latestStarted: (offset: TimeInterval, id: UUID)?
        var earliest: (offset: TimeInterval, id: UUID)?
        for segment in segments {
            if segment.offset <= time, segment.offset >= (latestStarted?.offset ?? -.infinity) {
                latestStarted = (segment.offset, segment.id)
            }
            if segment.offset < (earliest?.offset ?? .infinity) {
                earliest = (segment.offset, segment.id)
            }
        }
        return (latestStarted ?? earliest)?.id
    }

    public func closestSegmentID(to time: TimeInterval) -> UUID? {
        segments.min {
            $0.distance(to: time) < $1.distance(to: time)
        }?.id
    }

    public var legacySegments: [RealtimeHistorySegment] {
        segments.compactMap { segment in
            let source = segment.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = segment.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty || !translation.isEmpty else { return nil }
            let legacySource = source.isEmpty ? translation : source
            return RealtimeHistorySegment(
                id: segment.id,
                offset: segment.offset,
                sourceText: legacySource,
                translatedText: translation.isEmpty ? legacySource : translation
            )
        }
    }
}

private extension RealtimeHistoryTrackSegment {
    func distance(to time: TimeInterval) -> TimeInterval {
        time < offset ? offset - time : max(0, time - endOffset)
    }
}

public struct RealtimeHistorySession: Codable, Hashable, Sendable {
    public var requestID: UUID
    public var generatedTitle: String?
    public var startedAt: Date
    public var endedAt: Date
    public var duration: TimeInterval
    public var inputSource: String
    public var inputSourceID: RealtimeHistoryInputSource?
    public var sourceLanguage: String
    public var targetLanguage: String
    public var modelID: String
    public var modelDisplayName: String
    public var segments: [RealtimeHistorySegment]
    public var audioRecordings: [RealtimeHistoryAudioRecording]
    public var delayedTranscriptSegments: [RealtimeHistoryTranscriptSegment]
    public var delayedConversationItems: [RealtimeHistoryConversationItem]
    public var transcriptionModels: [RealtimeHistoryTranscriptionModel]
    public var tracks: [RealtimeHistoryTrack]
    public var primaryTrackID: UUID?
    public var speakerNames: [String: String]
    public var speakerTimelines: [RealtimeHistorySpeakerTimeline] = []

    public var audioRecording: RealtimeHistoryAudioRecording? {
        get { audioRecordings.first }
        set { audioRecordings = newValue.map { [$0] } ?? [] }
    }

    public var primaryAudioSource: RealtimeHistoryAudioSource {
        if let source = audioRecordings.first(where: { !$0.segments.isEmpty })?.source {
            return source
        }
        return isMacAudioInput ? .macAudio : .microphone
    }

    private var isMacAudioInput: Bool {
        inputSourceID == .macAudio || inputSource == RealtimeHistoryAudioSource.macAudio.title
    }

    public init(
        requestID: UUID,
        generatedTitle: String? = nil,
        startedAt: Date,
        endedAt: Date,
        duration: TimeInterval,
        inputSource: String,
        inputSourceID: RealtimeHistoryInputSource? = nil,
        sourceLanguage: String,
        targetLanguage: String,
        modelID: String,
        modelDisplayName: String,
        segments: [RealtimeHistorySegment],
        audioRecording: RealtimeHistoryAudioRecording? = nil,
        audioRecordings: [RealtimeHistoryAudioRecording] = [],
        delayedTranscriptSegments: [RealtimeHistoryTranscriptSegment] = [],
        delayedConversationItems: [RealtimeHistoryConversationItem] = [],
        transcriptionModels: [RealtimeHistoryTranscriptionModel] = [],
        tracks: [RealtimeHistoryTrack] = [],
        primaryTrackID: UUID? = nil,
        speakerNames: [String: String] = [:]
    ) {
        self.requestID = requestID
        self.generatedTitle = generatedTitle
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.duration = duration
        self.inputSource = inputSource
        self.inputSourceID = inputSourceID
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.segments = segments
        self.audioRecordings = audioRecordings.isEmpty ? (audioRecording.map { [$0] } ?? []) : audioRecordings
        self.delayedTranscriptSegments = delayedTranscriptSegments
        self.delayedConversationItems = delayedConversationItems
        self.transcriptionModels = transcriptionModels
        self.speakerNames = speakerNames
        self.tracks = tracks
        self.primaryTrackID = primaryTrackID ?? tracks.first?.id
        if tracks.isEmpty, !segments.isEmpty {
            useLegacyTrack()
        }
    }

    private enum CodingKeys: String, CodingKey {
        case requestID
        case generatedTitle
        case startedAt
        case endedAt
        case duration
        case inputSource
        case inputSourceID
        case sourceLanguage
        case targetLanguage
        case modelID
        case modelDisplayName
        case segments
        case audioRecording
        case audioRecordings
        case delayedTranscriptSegments
        case delayedConversationItems
        case transcriptionModels
        case tracks
        case primaryTrackID
        case speakerNames
        case speakerTimelines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try container.decode(UUID.self, forKey: .requestID)
        generatedTitle = try? container.decode(String.self, forKey: .generatedTitle)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        inputSource = try container.decode(String.self, forKey: .inputSource)
        inputSourceID = try? container.decode(RealtimeHistoryInputSource.self, forKey: .inputSourceID)
        sourceLanguage = try container.decode(String.self, forKey: .sourceLanguage)
        targetLanguage = try container.decode(String.self, forKey: .targetLanguage)
        modelID = try container.decode(String.self, forKey: .modelID)
        modelDisplayName = try container.decode(String.self, forKey: .modelDisplayName)
        segments = try container.decode([RealtimeHistorySegment].self, forKey: .segments)
        let decodedRecordings: [RealtimeHistoryAudioRecording] = container.decode(.audioRecordings, default: [])
        if decodedRecordings.isEmpty,
           var legacyRecording = try? container.decode(RealtimeHistoryAudioRecording.self, forKey: .audioRecording)
        {
            if inputSourceID == .macAudio || inputSource == RealtimeHistoryAudioSource.macAudio.title {
                legacyRecording.source = .macAudio
            }
            audioRecordings = [legacyRecording]
        } else {
            audioRecordings = decodedRecordings
        }
        delayedTranscriptSegments = container.decode(.delayedTranscriptSegments, default: [])
        delayedConversationItems = container.decode(.delayedConversationItems, default: [])
        transcriptionModels = container.decode(.transcriptionModels, default: [])
        tracks = container.decode(.tracks, default: [])
        primaryTrackID = try? container.decode(UUID.self, forKey: .primaryTrackID)
        speakerNames = container.decode(.speakerNames, default: [:])
        speakerTimelines = container.decode(.speakerTimelines, default: [])
        if tracks.isEmpty {
            useLegacyTrack()
        } else if primaryTrackID == nil || !tracks.contains(where: { $0.id == primaryTrackID }) {
            primaryTrackID = tracks.first?.id
        }
    }

    /// Replaces `tracks` with one track built from the legacy flat `segments`.
    private mutating func useLegacyTrack() {
        let recognitionModel = transcriptionModels.first
        // A stable ID keeps every autosave of this session merging into one track.
        let legacyTrack = RealtimeHistoryTrack(
            id: requestID,
            audioSource: primaryAudioSource,
            recognitionModelID: recognitionModel?.modelID ?? RecognitionModelDescriptor.appleSpeech.id,
            recognitionModelDisplayName: recognitionModel?.modelDisplayName ?? RecognitionModelDescriptor.appleSpeech.title,
            translationProviderID: modelID,
            translationProviderDisplayName: modelDisplayName,
            segments: segments.map {
                RealtimeHistoryTrackSegment(
                    id: $0.id,
                    offset: $0.offset,
                    sourceText: $0.sourceText,
                    translatedText: $0.translatedText,
                    relation: .paired
                )
            }
        )
        tracks = [legacyTrack]
        primaryTrackID = legacyTrack.id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(requestID, forKey: .requestID)
        try container.encodeIfPresent(generatedTitle, forKey: .generatedTitle)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endedAt, forKey: .endedAt)
        try container.encode(duration, forKey: .duration)
        try container.encode(inputSource, forKey: .inputSource)
        try container.encodeIfPresent(inputSourceID, forKey: .inputSourceID)
        try container.encode(sourceLanguage, forKey: .sourceLanguage)
        try container.encode(targetLanguage, forKey: .targetLanguage)
        try container.encode(modelID, forKey: .modelID)
        try container.encode(modelDisplayName, forKey: .modelDisplayName)
        try container.encode(segments, forKey: .segments)
        try container.encode(audioRecordings, forKey: .audioRecordings)
        try container.encode(delayedTranscriptSegments, forKey: .delayedTranscriptSegments)
        try container.encode(delayedConversationItems, forKey: .delayedConversationItems)
        try container.encode(transcriptionModels, forKey: .transcriptionModels)
        try container.encode(tracks, forKey: .tracks)
        try container.encodeIfPresent(primaryTrackID, forKey: .primaryTrackID)
        try container.encode(speakerNames, forKey: .speakerNames)
        try container.encode(speakerTimelines, forKey: .speakerTimelines)
    }

    public var primaryTrack: RealtimeHistoryTrack? {
        tracks.first { $0.id == primaryTrackID } ?? tracks.first
    }

    /// Improved transcripts outrank the live track, matching the history detail's default version.
    public func preferredTrackID(for source: RealtimeHistoryAudioSource) -> UUID? {
        let sourceTracks = tracks.filter { ($0.audioSource ?? primaryAudioSource) == source }
        let improvedModelIDs = [
            RealtimeHistorySpeakerIdentifier.modelID,
            RecognitionModelDescriptor.mossTranscribeDiarize.id,
            RecognitionModelDescriptor.cohereTranscribe2Nano.id,
        ]
        return improvedModelIDs.lazy
            .compactMap { modelID in sourceTracks.first { $0.recognitionModelID == modelID }?.id }
            .first
            ?? sourceTracks.first { $0.id == primaryTrackID }?.id
            ?? sourceTracks.first?.id
    }

    public func transcriptionModel(for source: RealtimeHistoryAudioSource) -> RealtimeHistoryTranscriptionModel? {
        transcriptionModels.first { $0.source == source && !$0.modelDisplayName.isEmpty }
    }

    public var sourceText: String {
        displaySegments.map(\.sourceText).joined(separator: "\n")
    }

    public var translatedText: String {
        displaySegments.map(\.translatedText).joined(separator: "\n")
    }

    private var displaySegments: [RealtimeHistorySegment] {
        segments.isEmpty ? (primaryTrack?.legacySegments ?? []) : segments
    }

    public var sourceTextForCopy: String {
        Self.copyText(copyItems, [\.text])
    }

    public var translatedTextForCopy: String {
        Self.copyText(copyItems, [\.translatedText])
    }

    public var bilingualTextForCopy: String {
        Self.copyText(copyItems, [\.text, \.translatedText])
    }

    public func sourceTextForCopy(source: RealtimeHistoryAudioSource) -> String {
        Self.copyText(copyItems(source: source), [\.text])
    }

    public func translatedTextForCopy(source: RealtimeHistoryAudioSource) -> String {
        Self.copyText(copyItems(source: source), [\.translatedText])
    }

    public func bilingualTextForCopy(source: RealtimeHistoryAudioSource) -> String {
        Self.copyText(copyItems(source: source), [\.text, \.translatedText])
    }

    /// One block per item with the chosen fields' prefixed lines; bilingual blocks are separated by a blank line.
    private static func copyText(
        _ items: [RealtimeHistoryConversationItem],
        _ fields: [KeyPath<RealtimeHistoryConversationItem, String>]
    ) -> String {
        items.map { item in
            fields.map { item.prefixedCopyText(item[keyPath: $0]) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        .filter { !$0.isEmpty }
        .joined(separator: fields.count > 1 ? "\n\n" : "\n")
    }

    private var copyItems: [RealtimeHistoryConversationItem] {
        delayedConversationItems.isEmpty
            ? RealtimeHistoryConversationBuilder.build(from: self)
            : delayedConversationItems
    }

    private func copyItems(source: RealtimeHistoryAudioSource) -> [RealtimeHistoryConversationItem] {
        RealtimeHistoryConversationBuilder.build(from: self, source: source)
    }

    public var historyConversationContext: String {
        let header = """
        Realtime transcript (\(languageDirection)), \(startedAt.formatted(date: .abbreviated, time: .shortened)), \
        \(clockDurationLabel)
        Each cell is "[number] time speaker: original", followed by "→ translation" when available.
        """
        let cells = historyContextCells.enumerated().map { index, cell in
            let original = "[\(index + 1)] \(cell.label): \(cell.text)"
            return cell.translatedText.isEmpty ? original : "\(original)\n→ \(cell.translatedText)"
        }
        var budget = Self.maxConversationContextLength
        var kept: [String] = []
        for cell in cells.reversed() {
            budget -= cell.count + 1
            guard budget >= 0 else { break }
            kept.append(cell)
        }
        let omitted = kept.count < cells.count ? ["[earlier cells omitted]"] : []
        return ([header] + omitted + kept.reversed()).joined(separator: "\n")
    }

    var historyConversationTargets: [String: UUID] {
        Dictionary(uniqueKeysWithValues: historyContextCells.enumerated().map { ("\($0.offset + 1)", $0.element.id) })
    }

    public func displayTitle(fallback: String) -> String {
        let generated = generatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !generated.isEmpty {
            return generated
        }
        let first = displaySegments.first?.sourceText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? fallback : first
    }

    public var languageDirection: String {
        "\(sourceLanguage) → \(targetLanguage)"
    }

    public var durationLabel: String {
        Duration.seconds(max(0, Int(duration.rounded()))).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1)
        )
    }

    public var clockDurationLabel: String {
        duration.minuteSecondLabel
    }

    public var metaLine: String {
        "\(Self.relativeTimestampFormatter.string(from: startedAt)) · \(durationLabel) · \(languageDirection)"
    }

    private static let relativeTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}

private extension RealtimeHistorySession {
    static let maxConversationContextLength = 48000

    struct HistoryContextCell {
        let id: UUID
        let label: String
        let text: String
        let translatedText: String
    }

    var historyContextCells: [HistoryContextCell] {
        let trackID = preferredTrackID(for: primaryAudioSource)
        if let track = tracks.first(where: { $0.id == trackID }) {
            return track.segments.map { segment in
                let speaker = segment.speakerID.map { rawID in
                    let groupedID = track.conversationSpeakerID(for: rawID)
                    return speakerNames[rawID] ?? speakerNames[groupedID] ?? groupedID
                }
                return HistoryContextCell(
                    id: segment.id,
                    label: [segment.offsetLabel, speaker].compactMap(\.self).joined(separator: " "),
                    text: segment.sourceText,
                    translatedText: segment.translatedText
                )
            }
        }
        let items = copyItems
        let showsSource = Set(items.map(\.source)).count > 1
        return items.map { item in
            HistoryContextCell(
                id: item.id,
                label: showsSource ? "\(item.offset.clockLabel) \(item.source.title)" : item.offset.clockLabel,
                text: item.text,
                translatedText: item.translatedText
            )
        }
    }
}

private extension RealtimeHistoryConversationItem {
    func prefixedCopyText(_ text: String) -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { "[\(offset.clockLabel)] \(source.title): \($0)" }
        return lines.joined(separator: "\n")
    }
}

public extension TranslationRecord {
    var historyConversationContext: String {
        if let realtimeSession {
            return realtimeSession.historyConversationContext
        }

        var sections: [String] = [
            "Action: \(actionName.isEmpty ? "Unknown" : actionName)",
            "Timestamp: \(timestamp.formatted(date: .abbreviated, time: .shortened))",
            "Source:\n\(sourceText)",
        ]

        for result in modelResults {
            let modelName = result.modelDisplayName.isEmpty ? result.modelID : result.modelDisplayName
            sections.append(
                """
                Result (\(modelName)):
                \(result.resultText)
                """
            )
        }

        return sections.joined(separator: "\n\n")
    }
}

/// A single model's result within a translation request.
public struct ModelResult: Codable, Identifiable, Hashable {
    public var id: UUID
    public var modelID: String
    public var modelDisplayName: String
    public var resultText: String
    public var duration: TimeInterval

    public init(
        id: UUID = UUID(),
        modelID: String,
        modelDisplayName: String,
        resultText: String,
        duration: TimeInterval
    ) {
        self.id = id
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.resultText = resultText
        self.duration = duration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        modelID = try container.decode(String.self, forKey: .modelID)
        modelDisplayName = try container.decode(String.self, forKey: .modelDisplayName)
        resultText = try container.decode(String.self, forKey: .resultText)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
    }
}

private struct StoredConversationMessage: Codable {
    // ponytail: text-only history; persist image attachments if chat history must restore media.
    let id: UUID
    let role: String
    let content: String
    let reasoning: String?
    let timestamp: Date

    init(_ message: ChatMessage) {
        id = message.id
        role = message.role
        content = message.content
        reasoning = message.reasoning
        timestamp = message.timestamp
    }

    var chatMessage: ChatMessage {
        ChatMessage(
            id: id,
            role: role,
            content: content,
            reasoning: reasoning,
            timestamp: timestamp
        )
    }
}

@Model
public final class TranslationRecord {
    #Index<TranslationRecord>([\.timestamp], [\.requestID], [\.actionName, \.timestamp])

    public static let realtimeActionName = "Realtime"
    public static let realtimeSystemImageName = "waveform.and.mic"

    /// Resolves the SF Symbol for a history row's action name, including the
    /// built-in Realtime pseudo-action that isn't part of `AppConfigurationStore.actions`.
    @MainActor
    public static func systemImage(forActionNamed name: String, fallback: String = "bolt.fill") -> String {
        if name == realtimeActionName {
            return realtimeSystemImageName
        }
        return AppConfigurationStore.shared.actions
            .first(where: { $0.name == name })?
            .outputType.systemImageName ?? fallback
    }

    public var id: UUID
    public var requestID: UUID
    public var sourceText: String
    public var actionName: String
    public var targetLanguage: String
    public var timestamp: Date
    public var isConversation: Bool

    /// JSON-encoded `[ModelResult]`. SwiftData doesn't natively support arrays of
    /// Codable structs, so we store them as raw Data and expose a computed accessor.
    public var modelResultsData: Data

    /// JSON-encoded `RealtimeHistorySession` for realtime records. Stored at the
    /// record level (mirroring `modelResultsData`) rather than smuggled inside a `ModelResult`.
    public var realtimeSessionData: Data?
    public var historyAnnotationsData: Data?
    public var conversationMessagesData: Data?

    public var modelResults: [ModelResult] {
        get {
            (try? recordJSONDecoder.decode([ModelResult].self, from: modelResultsData)) ?? []
        }
        set {
            modelResultsData = (try? recordJSONEncoder.encode(newValue)) ?? Data()
        }
    }

    public var realtimeSession: RealtimeHistorySession? {
        get {
            realtimeSessionData.flatMap { try? recordJSONDecoder.decode(RealtimeHistorySession.self, from: $0) }
        }
        set {
            realtimeSessionData = newValue.flatMap { try? recordJSONEncoder.encode($0) }
        }
    }

    /// Write paths merge into existing data, so a decode failure must not read as empty.
    func decodedModelResults() throws -> [ModelResult] {
        guard !modelResultsData.isEmpty else { return [] }
        return try recordJSONDecoder.decode([ModelResult].self, from: modelResultsData)
    }

    /// JSON has no infinite or NaN times; failing to encode one must not erase the session already stored.
    func storeRealtimeSession(_ session: RealtimeHistorySession) throws {
        realtimeSessionData = try recordJSONEncoder.encode(session)
    }

    func decodedRealtimeSession() throws -> RealtimeHistorySession? {
        try realtimeSessionData.map { try recordJSONDecoder.decode(RealtimeHistorySession.self, from: $0) }
    }

    public var conversationMessages: [ChatMessage] {
        get {
            guard let conversationMessagesData,
                  let stored = try? recordJSONDecoder.decode([StoredConversationMessage].self, from: conversationMessagesData)
            else {
                return []
            }
            return stored.map(\.chatMessage)
        }
        set {
            conversationMessagesData = newValue.isEmpty
                ? nil
                : try? recordJSONEncoder.encode(newValue.map(StoredConversationMessage.init))
        }
    }

    public var historyAnnotations: [String: String] {
        get {
            guard let historyAnnotationsData else { return [:] }
            return (try? recordJSONDecoder.decode([String: String].self, from: historyAnnotationsData)) ?? [:]
        }
        set {
            historyAnnotationsData = newValue.isEmpty ? nil : try? recordJSONEncoder.encode(newValue)
        }
    }

    public func annotation(for targetID: UUID) -> String? {
        let trimmed = historyAnnotations[targetID.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Short target_id values the history chat model sees, mapped to annotation target IDs.
    public var historyConversationTargets: [String: UUID] {
        realtimeSession?.historyConversationTargets ?? ["record": id]
    }

    public var annotationTargetIDs: Set<UUID> {
        guard let realtimeSession else { return [id] }
        let trackTargetIDs = realtimeSession.tracks.flatMap { track in
            track.segments.map(\.id)
        }
        let items = realtimeSession.delayedConversationItems.isEmpty
            ? RealtimeHistoryConversationBuilder.build(from: realtimeSession)
            : realtimeSession.delayedConversationItems
        return Set(trackTargetIDs + items.map(\.id))
    }

    public var isRealtimeRecord: Bool {
        realtimeSessionData != nil || actionName == Self.realtimeActionName
    }

    public init(
        id: UUID = UUID(),
        requestID: UUID = UUID(),
        sourceText: String,
        actionName: String = "",
        targetLanguage: String = "",
        timestamp: Date = Date(),
        isConversation: Bool = false,
        modelResults: [ModelResult] = [],
        conversationMessages: [ChatMessage] = []
    ) {
        self.id = id
        self.requestID = requestID
        self.sourceText = sourceText
        self.actionName = actionName
        self.targetLanguage = targetLanguage
        self.timestamp = timestamp
        self.isConversation = isConversation
        modelResultsData = (try? recordJSONEncoder.encode(modelResults)) ?? Data()
        realtimeSessionData = nil
        historyAnnotationsData = nil
        conversationMessagesData = conversationMessages.isEmpty
            ? nil
            : try? recordJSONEncoder.encode(conversationMessages.map(StoredConversationMessage.init))
    }
}
