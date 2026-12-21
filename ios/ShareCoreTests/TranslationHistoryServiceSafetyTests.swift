import Foundation
import Testing

@testable import ShareCore

@MainActor
@Suite("TranslationHistoryService safety")
struct TranslationHistoryServiceSafetyTests {
    @Test("A current store survives a second launch without a migration marker")
    func currentStoreSurvivesSecondLaunchWithoutMarker() throws {
        try withStore { open, defaults in
            let requestID = UUID()
            // The first service is a temporary, released before the relaunch.
            try open().saveThrowing(
                requestID: requestID,
                sourceText: "Hello",
                resultText: "Hola",
                actionName: "Translate",
                targetLanguage: "Spanish",
                modelID: "test",
                modelDisplayName: "Test",
                duration: 0
            )
            defaults.removeObject(forKey: TranslationHistoryService.migrationMarkerKey)
            #expect(open().fetchAll().map(\.requestID) == [requestID])
        }
    }

    @Test("Unknown store open errors preserve existing files")
    func unknownOpenErrorPreservesExistingFiles() {
        var openAttempts = 0
        var marked = false

        #expect(throws: TestError.openFailed) {
            try TranslationHistoryService.openCurrentStore(
                storeExisted: true,
                migrationCompleted: false,
                open: {
                    openAttempts += 1
                    throw TestError.openFailed
                },
                markMigrationCompleted: {
                    marked = true
                }
            ) as String
        }

        #expect(openAttempts == 1)
        #expect(!marked)
    }

    @Test("Fetch failure and corrupt realtime data skip audio pruning")
    func unreadableRecordsSkipAudioPruning() {
        let corrupt = TranslationRecord(sourceText: "Hello")
        corrupt.realtimeSessionData = Data("not-json".utf8)
        let fetches: [(String, () throws -> [TranslationRecord])] = [
            ("fetch failure", { throw TestError.fetchFailed }),
            ("corrupt realtime data", { [corrupt] }),
        ]
        for (label, fetchRecords) in fetches {
            var pruned = false
            TranslationHistoryService.pruneUnreferencedAudioRecordings(
                fetchRecords: fetchRecords,
                prune: { _ in pruned = true }
            )
            #expect(!pruned, "\(label)")
        }
    }

    @Test("Failed record persistence keeps external audio")
    func failedPersistenceKeepsExternalAudio() {
        var deleted = false

        #expect(throws: TestError.persistFailed) {
            try TranslationHistoryService.deleteAudioAfterPersistence(
                recordings: [],
                persist: {
                    throw TestError.persistFailed
                },
                deleteAudio: { _ in
                    deleted = true
                }
            )
        }
        #expect(!deleted)
    }

    @Test("Updating a realtime title preserves the latest session")
    func realtimeTitleUpdatePreservesSession() throws {
        try withStore { open, _ in
            let service = open()
            let requestID = UUID()
            let latest = session(requestID, "Latest complete transcript", "Latest translation", duration: 30)
            try service.saveRealtimeSession(latest)
            try service.updateRealtimeGeneratedTitle(requestID: requestID, title: "Project status meeting")
            let stored = try #require(service.fetchAll().first?.realtimeSession)
            #expect(stored.generatedTitle == "Project status meeting")
            #expect(stored.sourceText == latest.sourceText)
            #expect(stored.translatedText == latest.translatedText)
            #expect(stored.duration == latest.duration)
        }
    }

    @Test("An autosave keeps a title written since the previous autosave")
    func autosaveKeepsTitleWrittenBetweenSaves() throws {
        try withStore { open, _ in
            let service = open()
            let requestID = UUID()
            try service.saveRealtimeSession(session(requestID, "First", "Uno", duration: 10))
            try service.saveRealtimeSession(session(requestID, "First second", "Uno dos", duration: 20))
            try service.updateRealtimeGeneratedTitle(requestID: requestID, title: "Counting")
            try service.saveRealtimeSession(session(requestID, "First second third", "Uno dos tres", duration: 30))
            let stored = try #require(service.fetchAll().first?.realtimeSession)
            #expect(stored.generatedTitle == "Counting")
            #expect(stored.sourceText == "First second third")
        }
    }

    @Test("A session that cannot be encoded leaves the stored one alone")
    func unencodableSessionKeepsStoredSession() throws {
        try withStore { open, _ in
            let service = open()
            let requestID = UUID()
            try service.saveRealtimeSession(session(requestID, "Kept", "Guardado", duration: 10))
            #expect(throws: EncodingError.self) {
                try service.saveRealtimeSession(session(requestID, "Broken", "Roto", duration: .infinity))
            }
            #expect(service.fetchAll().first?.realtimeSession?.sourceText == "Kept")
        }
    }

    @Test("Updating speaker names preserves the latest session")
    func speakerNameUpdatePreservesSession() throws {
        try withStore { open, _ in
            let service = open()
            let requestID = UUID()
            let latest = session(requestID, "Latest transcript", "Latest translation", duration: 30)
            try service.saveRealtimeSession(latest)
            let updated = try service.updateRealtimeSpeakerNames(
                requestID: requestID,
                names: ["S01": "Teacher", "S02": "  "]
            )
            #expect(updated.speakerNames == ["S01": "Teacher"])
            #expect(updated.sourceText == latest.sourceText)
            #expect(updated.duration == latest.duration)
            #expect(open().fetchAll().first?.realtimeSession?.speakerNames == ["S01": "Teacher"])
        }
    }

    @Test("Reconstructed track updates only its matching source and model")
    func reconstructedTrackUpdatesMatchingTrack() throws {
        try withStore { open, _ in
            let service = open()
            let requestID = UUID()
            let latest = session(requestID, "Latest primary", "Latest translation", duration: 20)
            try service.saveRealtimeSession(latest)

            let firstTrack = RealtimeHistoryTrack(
                audioSource: .microphone,
                recognitionModelID: "moss-transcribe-diarize",
                recognitionModelDisplayName: "MOSS Diarization",
                translationProviderID: "apple-translate",
                translationProviderDisplayName: "Apple Translate",
                segments: [
                    RealtimeHistoryTrackSegment(
                        offset: 2,
                        duration: 3,
                        speakerID: "S01",
                        sourceText: "First",
                        translatedText: "Primero",
                        relation: .paired
                    ),
                ]
            )
            let firstSaved = try service.saveRealtimeTrack(requestID: requestID, track: firstTrack)
            let savedTrackID = try #require(firstSaved.tracks.first {
                $0.recognitionModelID == "moss-transcribe-diarize"
            }?.id)

            var updatedTrack = firstTrack
            updatedTrack.id = UUID()
            updatedTrack.segments[0].sourceText = "Updated"
            let updated = try service.saveRealtimeTrack(requestID: requestID, track: updatedTrack)

            let isMossTrack: (RealtimeHistoryTrack) -> Bool = { $0.recognitionModelID == "moss-transcribe-diarize" }
            let mossTracks = updated.tracks.filter(isMossTrack)
            #expect(mossTracks.count == 1)
            #expect(mossTracks.first?.id == savedTrackID)
            #expect(mossTracks.first?.segments.first?.sourceText == "Updated")
            #expect(updated.sourceText == latest.sourceText)
            #expect(updated.duration == latest.duration)
        }
    }

    /// Runs `body` over a throwaway store; `open` starts a service (a relaunch when called again) on the same files.
    private func withStore(
        _ body: (_ open: () -> TranslationHistoryService, _ defaults: UserDefaults) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let storeURL = directory.appendingPathComponent("TranslationHistory.store")
        let suiteName = "TranslationHistoryServiceSafetyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        let open = {
            TranslationHistoryService(
                storeURL: storeURL,
                userDefaults: defaults,
                pruneAudioRecordings: false
            )
        }
        try body(open, defaults)
    }

    private func session(
        _ requestID: UUID,
        _ sourceText: String,
        _ translatedText: String,
        duration: TimeInterval
    ) -> RealtimeHistorySession {
        makeHistorySession(
            requestID: requestID,
            duration: duration,
            inputSource: "Mac Audio",
            inputSourceID: .macAudio,
            segments: [RealtimeHistorySegment(offset: 0, sourceText: sourceText, translatedText: translatedText)]
        )
    }
}

private enum TestError: Error, Equatable {
    case openFailed
    case fetchFailed
    case persistFailed
}
