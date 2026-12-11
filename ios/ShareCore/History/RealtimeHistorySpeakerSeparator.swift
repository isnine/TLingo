#if os(iOS) && arch(arm64) && canImport(FluidAudio)
    import CoreML
    import FluidAudio
    import Foundation

    /// Finds out on device who spoke when in a finished recording.
    @MainActor
    public enum RealtimeHistorySpeakerSeparator {
        private static var tasks: [UUID: Task<RealtimeHistorySession, Error>] = [:]
        private static var lastTask: Task<RealtimeHistorySession, Error>?

        public static func needsSeparation(_ session: RealtimeHistorySession) -> Bool {
            !pendingRecordings(in: session).isEmpty
        }

        public static func separate(_ session: RealtimeHistorySession) async throws -> RealtimeHistorySession {
            if let task = tasks[session.requestID] {
                return try await task.value
            }
            let previous = lastTask
            let task = Task {
                defer { tasks[session.requestID] = nil }
                // One at a time: each run briefly needs about 500 MB.
                _ = await previous?.result
                var timelines = session.speakerTimelines
                for recording in pendingRecordings(in: session) {
                    try await timelines.append(RealtimeHistorySpeakerTimeline(
                        source: recording.source,
                        turns: turns(in: recording)
                    ))
                }
                return try TranslationHistoryService.shared.saveRealtimeSpeakerTimelines(
                    requestID: session.requestID,
                    timelines: timelines
                )
            }
            tasks[session.requestID] = task
            lastTask = task
            return try await task.value
        }

        private static func pendingRecordings(in session: RealtimeHistorySession) -> [RealtimeHistoryAudioRecording] {
            session.audioRecordings.filter { recording in
                recording.hasPlayableAudio && !session.speakerTimelines.contains { $0.source == recording.source }
            }
        }

        @concurrent
        private nonisolated static func turns(
            in recording: RealtimeHistoryAudioRecording
        ) async throws -> [RealtimeHistorySpeakerTurn] {
            let url = try await RealtimeHistoryAudioTimeline.makeTemporaryPCMFile(for: recording)
            defer { try? FileManager.default.removeItem(at: url) }
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndNeuralEngine
            let manager = OfflineDiarizerManager()
            try await manager.prepareModels(
                directory: RecognitionModelStore.shared.prepareSpeakerSeparationModels(),
                configuration: configuration
            )
            do {
                return try await turns(from: manager.process(url).segments)
            } catch OfflineDiarizationError.noSpeechDetected {
                return []
            }
        }

        private nonisolated static func turns(from segments: [TimedSpeakerSegment]) -> [RealtimeHistorySpeakerTurn] {
            var speakerIDs: [String: String] = [:]
            return segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }.map { segment in
                let speakerID = speakerIDs[segment.speakerId] ?? "L\(speakerIDs.count + 1)"
                speakerIDs[segment.speakerId] = speakerID
                return RealtimeHistorySpeakerTurn(
                    speakerID: speakerID,
                    start: TimeInterval(segment.startTimeSeconds),
                    end: TimeInterval(segment.endTimeSeconds)
                )
            }
        }
    }
#endif
