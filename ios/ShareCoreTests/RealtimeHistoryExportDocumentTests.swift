//
//  RealtimeHistoryExportDocumentTests.swift
//  ShareCoreTests
//

import AVFoundation
import Foundation
import Testing

@testable import ShareCore

@Suite("RealtimeHistoryExportDocument")
struct RealtimeHistoryExportDocumentTests {
    private let segments = [
        RealtimeHistorySegment(offset: 0.1, sourceText: "Hello.", translatedText: "Hola."),
        RealtimeHistorySegment(offset: 0.35, sourceText: "Follow up.", translatedText: "Seguimiento."),
    ]

    @Test("Exports markdown, merged audio, and LRC files per source")
    func exportsMarkdownMergedAudioAndLRCFiles() throws {
        let fixture = try makeSessionWithAudio()
        defer { fixture.cleanup() }

        let wrapper = try RealtimeHistoryExportDocument(session: fixture.session).makeFileWrapper()
        let rootFiles = try #require(wrapper.fileWrappers)
        let markdown = try text(of: rootFiles["transcript.md"])
        let audioFiles = try #require(rootFiles["audio"]?.fileWrappers)
        let macFrameCount = try audioFrameCount(#require(audioFiles["mac-audio.m4a"]?.regularFileContents))
        let microphoneFrameCount = try audioFrameCount(#require(audioFiles["microphone.m4a"]?.regularFileContents))

        #expect(audioFiles.count == 4)
        #expect(audioFiles["mac-audio"] == nil)
        #expect(audioFiles["microphone"] == nil)
        #expect(macFrameCount > microphoneFrameCount)
        #expect(microphoneFrameCount > 0)
        #expect(try text(of: audioFiles["mac-audio.lrc"]) == "[00:00.100]Hello.\nHola.\n\n[00:00.350]Follow up.\nSeguimiento.\n")
        #expect(try text(of: audioFiles["microphone.lrc"]) == "[00:00.050]Mic hello.\nMic hola.\n")
        for expected in ["Hello.", "Hola.", "Follow up.", "Seguimiento."] {
            #expect(markdown.contains(expected), "\(expected)")
        }
        for unexpected in ["Bilingual Transcript", "## Audio", "## Conversation", "Request ID"] {
            #expect(!markdown.contains(unexpected), "\(unexpected)")
        }
    }

    @Test("Fails when an audio file is missing")
    func failsWhenAudioFileIsMissing() throws {
        let missing = RealtimeHistoryAudioSegment(
            relativePath: "missing/segment.m4a",
            offset: 0,
            duration: 3,
            byteCount: 3
        )
        let session = makeHistorySession(
            requestID: fixtureID(12),
            duration: 12,
            segments: segments,
            audioRecordings: [
                RealtimeHistoryAudioRecording(
                    source: .macAudio,
                    directoryName: "missing",
                    sampleRate: 16000,
                    channelCount: 1,
                    segments: [missing]
                ),
            ]
        )

        #expect(throws: RealtimeHistoryExportError.missingAudioFile("missing/segment.m4a")) {
            _ = try RealtimeHistoryExportDocument(session: session).makeFileWrapper()
        }
    }

    @Test("Exports one LRC file for each realtime track")
    func exportsTrackLRCFiles() throws {
        let first = RealtimeHistoryTrack(
            recognitionModelID: "apple-speech",
            recognitionModelDisplayName: "Apple Speech",
            translationProviderID: "apple_translator",
            translationProviderDisplayName: "Apple Translator",
            segments: [
                RealtimeHistoryTrackSegment(
                    offset: 1,
                    duration: 2,
                    speakerID: "S01",
                    sourceText: "Hello.",
                    translatedText: "Hola.",
                    relation: .paired
                ),
            ]
        )
        let second = RealtimeHistoryTrack(
            recognitionModelID: "qwen3-asr-int8",
            recognitionModelDisplayName: "Qwen3 ASR",
            translationProviderID: "apple_translation_realtime",
            translationProviderDisplayName: "Apple Translation Realtime",
            segments: [
                RealtimeHistoryTrackSegment(
                    offset: 2,
                    sourceText: "Source stream.",
                    relation: .sourceOnly
                ),
                RealtimeHistoryTrackSegment(
                    offset: 2.5,
                    translatedText: "Translation stream.",
                    relation: .translationOnly
                ),
            ]
        )
        let session = makeHistorySession(
            duration: 10,
            inputSource: "Mac Audio",
            modelID: first.translationProviderID,
            modelDisplayName: first.translationProviderDisplayName,
            segments: first.legacySegments,
            tracks: [first, second],
            primaryTrackID: first.id
        )

        let wrapper = try RealtimeHistoryExportDocument(session: session).makeFileWrapper()
        let rootFiles = try #require(wrapper.fileWrappers)
        let trackFiles = try #require(rootFiles["tracks"]?.fileWrappers)
        let markdown = try text(of: rootFiles["transcript.md"])

        #expect(trackFiles.count == 2)
        #expect(trackFiles.keys.contains { $0.contains("apple-speech-apple-translator") })
        #expect(trackFiles.keys.contains { $0.contains("qwen3-asr-apple-translation-realtime") })
        #expect(markdown.contains("## Mac Audio · Apple Speech → Apple Translator"))
        #expect(markdown.contains("## Mac Audio · Qwen3 ASR → Apple Translation Realtime"))
        #expect(markdown.contains("Speaker S01"))
        let firstLRCData = try #require(trackFiles.values.first {
            String(data: $0.regularFileContents ?? Data(), encoding: .utf8)?.contains("Speaker S01") == true
        }?.regularFileContents)
        #expect(String(data: firstLRCData, encoding: .utf8)?.contains("[Speaker S01] Hello.") == true)
    }

    private func text(of wrapper: FileWrapper?) throws -> String {
        let data = try #require(wrapper?.regularFileContents)
        return try #require(String(data: data, encoding: .utf8))
    }

    private func makeSessionWithAudio() throws -> (session: RealtimeHistorySession, cleanup: () -> Void) {
        let requestID = UUID()
        let macDirectory = "\(requestID.uuidString)-macAudio"
        let microphoneDirectory = "\(requestID.uuidString)-microphone"
        let macURL = try #require(RealtimeHistoryAudioStorage.directoryURL(for: macDirectory))
        let microphoneURL = try #require(RealtimeHistoryAudioStorage.directoryURL(for: microphoneDirectory))
        try FileManager.default.createDirectory(at: macURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: microphoneURL, withIntermediateDirectories: true)

        func recording(
            _ source: RealtimeHistoryAudioSource,
            _ directory: String,
            _ url: URL,
            offsets: [TimeInterval]
        ) throws -> RealtimeHistoryAudioRecording {
            let audioSegments = try offsets.enumerated().map { index, offset in
                let name = String(format: "segment-%04d.m4a", index + 1)
                let fileURL = url.appendingPathComponent(name)
                try writeAudioSegment(to: fileURL, frameCount: 4000)
                return RealtimeHistoryAudioSegment(
                    relativePath: "\(directory)/\(name)",
                    offset: offset,
                    duration: 0.25,
                    byteCount: byteCount(at: fileURL)
                )
            }
            return RealtimeHistoryAudioRecording(
                source: source,
                directoryName: directory,
                sampleRate: 16000,
                channelCount: 1,
                segments: audioSegments
            )
        }

        let session = try makeHistorySession(
            requestID: requestID,
            duration: 12,
            segments: segments,
            audioRecordings: [
                recording(.macAudio, macDirectory, macURL, offsets: [0, 0.25]),
                recording(.microphone, microphoneDirectory, microphoneURL, offsets: [0]),
            ],
            delayedTranscriptSegments: [
                RealtimeHistoryTranscriptSegment(
                    source: .microphone,
                    offset: 0.05,
                    duration: 0.25,
                    text: "Mic hello.",
                    translatedText: "Mic hola."
                ),
            ]
        )

        return (
            session,
            {
                try? FileManager.default.removeItem(at: macURL)
                try? FileManager.default.removeItem(at: microphoneURL)
            }
        )
    }

    private func writeAudioSegment(to url: URL, frameCount: AVAudioFrameCount) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000,
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        try file.write(from: buffer)
    }

    private func audioFrameCount(_ data: Data) throws -> AVAudioFramePosition {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TLingo-Realtime-Test-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return try AVAudioFile(forReading: url).length
    }

    private func byteCount(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
