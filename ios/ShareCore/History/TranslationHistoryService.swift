//
//  TranslationHistoryService.swift
//  ShareCore
//
//  Created by Zander Wang on 2026/03/13.
//

import Foundation
import os
import SwiftData

private let logger = os.Logger(category: "History")

public extension Notification.Name {
    static let translationRecordSaved = Notification.Name("com.tlingo.translationRecordSaved")
}

public enum TranslationHistoryAnnotationError: LocalizedError, Equatable {
    case recordNotFound
    case invalidTarget
    case emptyMarkdown

    public var errorDescription: String? {
        switch self {
        case .recordNotFound:
            return String(localized: "History record was not found.")
        case .invalidTarget:
            return String(localized: "Annotation target is not part of this history record.")
        case .emptyMarkdown:
            return String(localized: "Annotation markdown is empty.")
        }
    }
}

public enum TranslationHistoryPersistenceError: Error, Equatable {
    case historyUnavailable
    case recordNotFound
}

@MainActor
public final class TranslationHistoryService {
    public static let shared = TranslationHistoryService()

    private static let appGroupIdentifier = AppPreferences.appGroupSuiteName
    private static let isAppExtension = Bundle.main.bundleURL.pathExtension == "appex"
    static let migrationMarkerKey = "history.v2.migrated"

    private let modelContainer: ModelContainer?
    private let persistentContext: ModelContext?
    public var activeRealtimeRequestID: UUID?
    /// The realtime session saved last, next to its encoded form. Captions autosave every few seconds and merge
    /// into the stored session; this spares decoding the whole transcript each time.
    private var lastSavedRealtimeSession: (data: Data, session: RealtimeHistorySession)?

    private convenience init() {
        self.init(
            storeURL: Self.historyStoreURL(),
            userDefaults: AppPreferences.sharedDefaults,
            pruneAudioRecordings: !Self.isAppExtension
        )
    }

    init(
        storeURL: URL?,
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard,
        pruneAudioRecordings: Bool = true
    ) {
        guard let storeURL else {
            logger.debug("Could not determine storage directory — history disabled")
            modelContainer = nil
            persistentContext = nil
            return
        }

        let directory = storeURL.deletingLastPathComponent()

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let storeExisted = fileManager.fileExists(atPath: storeURL.path)
            let container = try Self.openCurrentStore(
                storeExisted: storeExisted,
                migrationCompleted: userDefaults.bool(forKey: Self.migrationMarkerKey),
                open: {
                    try Self.makeModelContainer(at: storeURL)
                },
                markMigrationCompleted: {
                    userDefaults.set(true, forKey: Self.migrationMarkerKey)
                }
            )
            let context = ModelContext(container)
            context.autosaveEnabled = false
            modelContainer = container
            persistentContext = context
            if pruneAudioRecordings {
                // The sweep reads every record; keep it off the main thread and Home's first frame.
                Task.detached(priority: .utility) {
                    Self.pruneUnreferencedAudioRecordings(using: ModelContext(container))
                }
            }
            logger.info("Initialized at \(storeURL.path, privacy: .public)")
        } catch {
            logger.error("ModelContainer init failed: \(error.localizedDescription, privacy: .public)")
            modelContainer = nil
            persistentContext = nil
        }
    }

    // MARK: - Save

    // Saves or appends a model result to the record identified by `requestID`.
    // swiftlint:disable:next function_parameter_count
    public func save(
        requestID: UUID,
        sourceText: String,
        resultText: String,
        actionName: String,
        targetLanguage: String,
        modelID: String,
        modelDisplayName: String,
        duration: TimeInterval,
        isConversation: Bool = false,
        conversationMessages: [ChatMessage]? = nil
    ) {
        do {
            try saveThrowing(
                requestID: requestID,
                sourceText: sourceText,
                resultText: resultText,
                actionName: actionName,
                targetLanguage: targetLanguage,
                modelID: modelID,
                modelDisplayName: modelDisplayName,
                duration: duration,
                isConversation: isConversation,
                conversationMessages: conversationMessages
            )
        } catch {
            logger.error("Save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // swiftlint:disable:next function_parameter_count
    public func saveThrowing(
        requestID: UUID,
        sourceText: String,
        resultText: String,
        actionName: String,
        targetLanguage: String,
        modelID: String,
        modelDisplayName: String,
        duration: TimeInterval,
        isConversation: Bool = false,
        conversationMessages: [ChatMessage]? = nil
    ) throws {
        guard let persistentContext else { throw TranslationHistoryPersistenceError.historyUnavailable }

        let newResult = (!resultText.isEmpty || conversationMessages == nil) ? ModelResult(
            modelID: modelID,
            modelDisplayName: modelDisplayName,
            resultText: resultText,
            duration: duration
        ) : nil

        if let existing = try Self.record(requestID: requestID, in: persistentContext) {
            if let newResult {
                var results = try existing.decodedModelResults()
                results.append(newResult)
                existing.modelResults = results
            }
            if let conversationMessages {
                existing.conversationMessages = conversationMessages
            }
        } else {
            let record = TranslationRecord(
                requestID: requestID,
                sourceText: sourceText,
                actionName: actionName,
                targetLanguage: targetLanguage,
                isConversation: isConversation,
                modelResults: newResult.map { [$0] } ?? [],
                conversationMessages: conversationMessages ?? []
            )
            persistentContext.insert(record)
        }

        try Self.commit(persistentContext)
        logger.debug("Saved translation record for request \(requestID.uuidString.prefix(8), privacy: .public)")
        NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
    }

    public func saveRealtimeSession(_ session: RealtimeHistorySession) throws {
        guard let persistentContext else { throw TranslationHistoryPersistenceError.historyUnavailable }

        let newResult = ModelResult(
            modelID: session.modelID,
            modelDisplayName: session.modelDisplayName,
            resultText: session.translatedText,
            duration: session.duration
        )

        if let existing = try Self.record(requestID: session.requestID, in: persistentContext) {
            let session = try Self.mergingRealtimeAutosave(session, into: storedRealtimeSession(of: existing))
            try existing.storeRealtimeSession(session)
            existing.sourceText = session.sourceText
            existing.actionName = TranslationRecord.realtimeActionName
            existing.targetLanguage = session.targetLanguage
            existing.timestamp = session.startedAt
            existing.isConversation = false
            existing.modelResults = [newResult]
            lastSavedRealtimeSession = existing.realtimeSessionData.map { ($0, session) }
        } else {
            let record = TranslationRecord(
                requestID: session.requestID,
                sourceText: session.sourceText,
                actionName: TranslationRecord.realtimeActionName,
                targetLanguage: session.targetLanguage,
                timestamp: session.startedAt,
                modelResults: [newResult]
            )
            try record.storeRealtimeSession(session)
            persistentContext.insert(record)
        }

        try Self.commit(persistentContext)
        logger.debug("Saved realtime session for request \(session.requestID.uuidString.prefix(8), privacy: .public)")
        NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
    }

    private func storedRealtimeSession(of record: TranslationRecord) throws -> RealtimeHistorySession? {
        if let last = lastSavedRealtimeSession, last.data == record.realtimeSessionData {
            return last.session
        }
        return try record.decodedRealtimeSession()
    }

    public func updateRealtimeGeneratedTitle(requestID: UUID, title: String) throws {
        try updateRealtimeSession(requestID: requestID) { $0.generatedTitle = title }
    }

    /// Applies `update` to the realtime session stored for `requestID`, then saves and notifies.
    @discardableResult
    private func updateRealtimeSession(
        requestID: UUID,
        _ update: (inout RealtimeHistorySession) -> Void
    ) throws -> RealtimeHistorySession {
        guard let persistentContext else { throw TranslationHistoryPersistenceError.historyUnavailable }
        guard let record = try Self.record(requestID: requestID, in: persistentContext),
              var session = record.realtimeSession
        else {
            throw TranslationHistoryPersistenceError.recordNotFound
        }
        update(&session)
        try record.storeRealtimeSession(session)
        try Self.commit(persistentContext)
        NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
        return session
    }

    private static func record(requestID: UUID, in context: ModelContext) throws -> TranslationRecord? {
        var descriptor = FetchDescriptor<TranslationRecord>(
            predicate: #Predicate { $0.requestID == requestID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private static func record(id: UUID, in context: ModelContext) throws -> TranslationRecord? {
        var descriptor = FetchDescriptor<TranslationRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Saves `context`, rolling back its pending changes when the save fails.
    private static func commit(_ context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    static func mergingRealtimeAutosave(
        _ incoming: RealtimeHistorySession,
        into current: RealtimeHistorySession?
    ) -> RealtimeHistorySession {
        guard let current else { return incoming }
        var merged = incoming

        if merged.endedAt < current.endedAt ||
            (merged.endedAt == current.endedAt && merged.segments.count < current.segments.count)
        {
            merged.segments = current.segments
            merged.endedAt = current.endedAt
            merged.duration = max(merged.duration, current.duration)
        }
        if merged.audioRecordings.isEmpty, !current.audioRecordings.isEmpty {
            merged.audioRecordings = current.audioRecordings
        } else {
            var recordingsByID = Dictionary(uniqueKeysWithValues: current.audioRecordings.map { ($0.id, $0) })
            for recording in merged.audioRecordings {
                if let existing = recordingsByID[recording.id],
                   existing.segments.count > recording.segments.count
                {
                    continue
                }
                recordingsByID[recording.id] = recording
            }
            let incomingRecordingOrder = merged.audioRecordings.map(\.id)
            let extraCurrentOrder = current.audioRecordings.map(\.id).filter { !incomingRecordingOrder.contains($0) }
            merged.audioRecordings = (incomingRecordingOrder + extraCurrentOrder).compactMap { recordingsByID[$0] }
        }
        func fillIfEmpty<Value: Collection>(_ value: inout Value, from fallback: Value) {
            if value.isEmpty {
                value = fallback
            }
        }
        fillIfEmpty(&merged.delayedTranscriptSegments, from: current.delayedTranscriptSegments)
        fillIfEmpty(&merged.delayedConversationItems, from: current.delayedConversationItems)
        fillIfEmpty(&merged.transcriptionModels, from: current.transcriptionModels)
        merged.generatedTitle = merged.generatedTitle ?? current.generatedTitle
        fillIfEmpty(&merged.speakerNames, from: current.speakerNames)
        fillIfEmpty(&merged.speakerTimelines, from: current.speakerTimelines)

        var mergedTracksByID = Dictionary(uniqueKeysWithValues: current.tracks.map { ($0.id, $0) })
        for incomingTrack in merged.tracks {
            if let currentTrack = mergedTracksByID[incomingTrack.id],
               let currentUpdatedAt = currentTrack.updatedAt,
               let incomingUpdatedAt = incomingTrack.updatedAt,
               currentUpdatedAt > incomingUpdatedAt
            {
                continue
            }
            mergedTracksByID[incomingTrack.id] = incomingTrack
        }
        let incomingOrder = merged.tracks.map(\.id)
        let preservedOrder = current.tracks.map(\.id).filter { !incomingOrder.contains($0) }
        merged.tracks = (incomingOrder + preservedOrder).compactMap { mergedTracksByID[$0] }
        merged.primaryTrackID = merged.primaryTrackID ?? current.primaryTrackID
        return merged
    }

    public func saveAnnotation(
        recordID: UUID,
        targetID: UUID,
        markdown: String
    ) throws {
        guard let persistentContext else { throw TranslationHistoryAnnotationError.recordNotFound }
        let trimmedMarkdown = markdown.whitespaceTrimmed
        guard !trimmedMarkdown.isEmpty else { throw TranslationHistoryAnnotationError.emptyMarkdown }

        guard let record = try Self.record(id: recordID, in: persistentContext) else {
            throw TranslationHistoryAnnotationError.recordNotFound
        }
        guard record.annotationTargetIDs.contains(targetID) else {
            throw TranslationHistoryAnnotationError.invalidTarget
        }

        var annotations = record.historyAnnotations
        annotations[targetID.uuidString] = trimmedMarkdown
        record.historyAnnotations = annotations

        do {
            try Self.commit(persistentContext)
        } catch {
            logger.error("Annotation save failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
    }

    // MARK: - Fetch

    public func fetchRecord(id: UUID) -> TranslationRecord? {
        fetch { try [Self.record(id: id, in: $0)].compactMap(\.self) }.first
    }

    public func fetchAll() -> [TranslationRecord] {
        var descriptor = FetchDescriptor<TranslationRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 500
        return fetch { try $0.fetch(descriptor) }
    }

    /// Newest text translations (no realtime or conversation records), one page at a time.
    public func fetchTextRecords(offset: Int, limit: Int) -> [TranslationRecord] {
        let realtimeActionName = TranslationRecord.realtimeActionName
        var descriptor = FetchDescriptor<TranslationRecord>(
            predicate: #Predicate {
                !$0.isConversation && $0.realtimeSessionData == nil && $0.actionName != realtimeActionName
            },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchOffset = offset
        descriptor.fetchLimit = limit
        return fetch { try $0.fetch(descriptor) }
    }

    public func fetchSince(_ date: Date) -> [TranslationRecord] {
        var descriptor = FetchDescriptor<TranslationRecord>(
            predicate: #Predicate { $0.timestamp >= date },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 500
        return fetch { try $0.fetch(descriptor) }
    }

    /// An unreadable store looks like an empty history, so say in the log which of the two it is.
    private func fetch(_ query: (ModelContext) throws -> [TranslationRecord]) -> [TranslationRecord] {
        guard let persistentContext else { return [] }
        do {
            return try query(persistentContext)
        } catch {
            logger.error("Fetch failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - Delete

    @discardableResult
    public func delete(_ record: TranslationRecord) -> Bool {
        guard let persistentContext else { return false }
        do {
            guard let found = try Self.record(id: record.id, in: persistentContext) else { return false }
            guard found.requestID != activeRealtimeRequestID else {
                logger.info("Skipped deleting active realtime session")
                return false
            }
            let audioRecordings = found.realtimeSession?.audioRecordings ?? []
            persistentContext.delete(found)
            try Self.deleteAudioAfterPersistence(
                recordings: audioRecordings,
                persist: {
                    try persistentContext.save()
                },
                deleteAudio: { recordings in
                    RealtimeHistoryAudioStorage.deleteRecordings(recordings)
                }
            )
            NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
            return true
        } catch {
            persistentContext.rollback()
            logger.error("Delete failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    @discardableResult
    public func deleteAll() -> Bool {
        guard let persistentContext else { return false }
        do {
            let records = try persistentContext.fetch(FetchDescriptor<TranslationRecord>())
            let deletable = records.filter { $0.requestID != activeRealtimeRequestID }
            let recordings = deletable.flatMap { $0.realtimeSession?.audioRecordings ?? [] }
            for record in deletable {
                persistentContext.delete(record)
            }
            try Self.deleteAudioAfterPersistence(
                recordings: recordings,
                persist: {
                    try persistentContext.save()
                },
                deleteAudio: { recordings in
                    RealtimeHistoryAudioStorage.deleteRecordings(recordings)
                }
            )
            NotificationCenter.default.post(name: .translationRecordSaved, object: nil)
            logger.info("Deleted \(deletable.count, privacy: .public) history records")
            return true
        } catch {
            persistentContext.rollback()
            logger.error("Delete all failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Store URL

    private static func historyStoreURL() -> URL? {
        #if os(macOS)
            // Use Application Support on macOS to avoid the "Access Data from Other Apps"
            // permission dialog that App Group containers trigger.
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        #else
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        #endif
        return base?
            .appendingPathComponent("History", isDirectory: true)
            .appendingPathComponent("TranslationHistory.store")
    }
}

// MARK: - Migration

extension TranslationHistoryService {
    public func updateRealtimeSpeakerNames(
        requestID: UUID,
        names: [String: String]
    ) throws -> RealtimeHistorySession {
        try updateRealtimeSession(requestID: requestID) { session in
            session.speakerNames = names.filter { !$0.value.whitespaceTrimmed.isEmpty }
        }
    }

    public func saveRealtimeSpeakerTimelines(
        requestID: UUID,
        timelines: [RealtimeHistorySpeakerTimeline]
    ) throws -> RealtimeHistorySession {
        try updateRealtimeSession(requestID: requestID) { session in
            session.speakerTimelines = timelines
        }
    }

    public func saveRealtimeTrack(
        requestID: UUID,
        track incomingTrack: RealtimeHistoryTrack
    ) throws -> RealtimeHistorySession {
        try updateRealtimeSession(requestID: requestID) { session in
            var track = incomingTrack
            if let index = session.tracks.firstIndex(where: { existing in
                existing.id == track.id ||
                    existing.audioSource == track.audioSource &&
                    existing.recognitionModelID == track.recognitionModelID &&
                    existing.translationProviderID == track.translationProviderID
            }) {
                track.id = session.tracks[index].id
                session.tracks[index] = track
            } else {
                session.tracks.append(track)
            }
        }
    }

    static func openCurrentStore<Store>(
        storeExisted: Bool,
        migrationCompleted: Bool,
        open: () throws -> Store,
        markMigrationCompleted: () -> Void
    ) throws -> Store {
        do {
            let store = try open()
            markMigrationCompleted()
            return store
        } catch {
            logger.error(
                """
                History store open failed; preserving existing files and deferring legacy migration. \
                storeExisted=\(storeExisted, privacy: .public) \
                migrationCompleted=\(migrationCompleted, privacy: .public) \
                error=\(error.localizedDescription, privacy: .public)
                """
            )
            throw error
        }
    }

    static func deleteAudioAfterPersistence(
        recordings: [RealtimeHistoryAudioRecording],
        persist: () throws -> Void,
        deleteAudio: ([RealtimeHistoryAudioRecording]) -> Void
    ) throws {
        try persist()
        deleteAudio(recordings)
    }

    nonisolated static func pruneUnreferencedAudioRecordings(
        fetchRecords: () throws -> [TranslationRecord],
        prune: (Set<String>) -> Void
    ) {
        do {
            let records = try fetchRecords()
            let referenced = try Set(records.flatMap { record -> [String] in
                guard let data = record.realtimeSessionData else { return [] }
                return try JSONDecoder()
                    .decode(RealtimeHistorySession.self, from: data)
                    .audioRecordings
                    .map(\.directoryName)
            })
            prune(referenced)
        } catch {
            logger.error("Skipped realtime audio pruning: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func makeModelContainer(at storeURL: URL) throws -> ModelContainer {
        let schema = Schema([TranslationRecord.self])
        let config = ModelConfiguration(
            "TranslationHistory",
            schema: schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    private nonisolated static func pruneUnreferencedAudioRecordings(using context: ModelContext) {
        pruneUnreferencedAudioRecordings(
            fetchRecords: {
                try context.fetch(FetchDescriptor<TranslationRecord>())
            },
            prune: { referencedDirectoryNames in
                RealtimeHistoryAudioStorage.pruneUnreferencedRecordings(
                    referencedDirectoryNames: referencedDirectoryNames
                )
            }
        )
    }
}
