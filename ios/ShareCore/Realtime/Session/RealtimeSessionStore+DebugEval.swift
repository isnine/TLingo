#if DEBUG && os(macOS)
    import Foundation

    /// Plays an audio file through the realtime lanes named in the environment and exports the session,
    /// so quality scripts exercise the same pipeline as a user importing audio.
    public extension RealtimeSessionStore {
        static var debugEvalOutputDirectory: URL? {
            ProcessInfo.processInfo.environment["TLINGO_REALTIME_EVAL_OUTPUT_DIR"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }

        func runDebugEval(outputDirectory: URL) async {
            let environment = ProcessInfo.processInfo.environment
            let restore = debugEvalRestoreAction()
            var report = DebugEvalReport(audio: environment["TLINGO_REALTIME_EVAL_AUDIO"] ?? "")
            do {
                try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
                guard !report.audio.isEmpty else { throw DebugEvalError.missingAudio }
                let lanes = try Self.debugEvalLanes(environment["TLINGO_REALTIME_EVAL_LANES"] ?? "")
                while isRealtimeSessionBusy {
                    try await Task.sleep(for: .milliseconds(200))
                }
                preferences.setRealtimeSourceLanguage(
                    SourceLanguageOption(rawValue: environment["TLINGO_REALTIME_EVAL_SOURCE"] ?? "") ?? .englishUnitedStates,
                    reason: "Realtime eval"
                )
                preferences.setRealtimeTargetLanguage(
                    TargetLanguageOption(rawValue: environment["TLINGO_REALTIME_EVAL_TARGET"] ?? "") ?? .simplifiedChinese,
                    reason: "Realtime eval"
                )
                laneConfigurations = lanes
                laneSnapshots = lanes.map { RealtimeLaneSnapshot(configuration: $0) }
                primaryLaneID = lanes[0].id
                setImportedAudioURL(URL(fileURLWithPath: report.audio))

                let startedAt = Date()
                var timeline = DebugEvalTimeline()
                await start()
                let requestID = historySessionBuilder.requestID
                while isRunning || isStarting || isStopping {
                    timeline.record(laneSnapshots, audioStarted: audioSampleCount > 0)
                    try await Task.sleep(for: .milliseconds(100))
                }
                report.timelines = timeline.lanes
                (report.wallSeconds, report.error) = (Date().timeIntervalSince(startedAt), errorMessage)
                guard let session = TranslationHistoryService.shared.fetchAll()
                    .first(where: { $0.requestID == requestID })?.realtimeSession
                else {
                    throw DebugEvalError.missingSession
                }
                try RealtimeHistoryExportDocument(session: session).makeFileWrapper().write(
                    to: outputDirectory.appendingPathComponent("export", isDirectory: true),
                    options: .atomic,
                    originalContentsURL: nil
                )
                report.tracks = session.tracks.map(DebugEvalTrack.init)
            } catch {
                report.error = [report.error, error.localizedDescription].compactMap(\.self).joined(separator: "\n")
            }

            restore()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try? encoder.encode(report).write(to: outputDirectory.appendingPathComponent("report.json"))
        }

        private func debugEvalRestoreAction() -> () -> Void {
            let lanes = laneConfigurations
            let primaryLaneID = primaryLaneID
            let source = preferences.realtimeSourceLanguage
            let target = preferences.realtimeTargetLanguage
            let modelID = preferences.realtimeRecognitionModelID
            let provider = preferences.realtimeTranslationProvider
            return { [self] in
                guard !isRealtimeSessionBusy else { return }
                laneConfigurations = lanes
                laneSnapshots = lanes.map { RealtimeLaneSnapshot(configuration: $0) }
                self.primaryLaneID = primaryLaneID
                preferences.setRealtimeSourceLanguage(source, reason: "Realtime eval")
                preferences.setRealtimeTargetLanguage(target, reason: "Realtime eval")
                preferences.setRealtimeRecognitionModelID(modelID)
                preferences.setRealtimeTranslationProvider(provider)
            }
        }

        /// `model:provider` pairs separated by commas, e.g. `apple-speech:apple_translator`.
        private static func debugEvalLanes(_ value: String) throws -> [RealtimeLaneConfiguration] {
            let lanes = try value.split(separator: ",").map { item in
                let parts = item.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2,
                      RecognitionModelStore.descriptor(forModelID: parts[0]) != nil,
                      let provider = RealtimeTranslationProvider(rawValue: parts[1])
                else {
                    throw DebugEvalError.invalidLane(String(item))
                }
                return RealtimeLaneConfiguration(recognitionModelID: parts[0], translationProvider: provider)
            }
            guard !lanes.isEmpty else { throw DebugEvalError.invalidLane(value) }
            return lanes
        }
    }

    private struct DebugEvalReport: Encodable {
        var audio: String
        var wallSeconds: TimeInterval = 0
        var error: String?
        var tracks: [DebugEvalTrack] = []
        var timelines: [DebugEvalTimeline.Lane] = []
    }

    private struct DebugEvalWords: Encodable {
        let time: TimeInterval
        let count: Int
    }

    private struct DebugEvalPair: Encodable {
        let source: String
        var stableAt: TimeInterval
        var translatedAt: TimeInterval?
    }

    /// Seconds since the first audio buffer, sampled every 100 ms, at which each piece of text first showed.
    private struct DebugEvalTimeline {
        struct Lane: Encodable {
            let recognitionModelID: String
            var visibleWords: [DebugEvalWords] = []
            var stableWords: [DebugEvalWords] = []
            var pairs: [DebugEvalPair] = []
        }

        private(set) var lanes: [Lane] = []
        private var audioStartedAt: Date?

        mutating func record(_ snapshots: [RealtimeLaneSnapshot], audioStarted: Bool) {
            if audioStartedAt == nil, audioStarted {
                audioStartedAt = Date()
            }
            guard let audioStartedAt else { return }
            let time = Date().timeIntervalSince(audioStartedAt)
            for (index, snapshot) in snapshots.enumerated() {
                if lanes.count <= index {
                    lanes.append(Lane(recognitionModelID: snapshot.configuration.recognitionModelID))
                }
                let words = "\(snapshot.sourceText) \(snapshot.pendingSourceText)"
                    .split(whereSeparator: \.isWhitespace).count
                if lanes[index].visibleWords.last?.count != words {
                    lanes[index].visibleWords.append(.init(time: time, count: words))
                }
                let stableWords = snapshot.sourceText.split(whereSeparator: \.isWhitespace).count
                if lanes[index].stableWords.last?.count != stableWords {
                    lanes[index].stableWords.append(.init(time: time, count: stableWords))
                }
                for pair in snapshot.sentencePairs {
                    let hasTranslation = !pair.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if let existing = lanes[index].pairs.firstIndex(where: { $0.source == pair.original }) {
                        if hasTranslation, lanes[index].pairs[existing].translatedAt == nil {
                            lanes[index].pairs[existing].translatedAt = time
                        }
                    } else {
                        lanes[index].pairs.append(.init(
                            source: pair.original,
                            stableAt: time,
                            translatedAt: hasTranslation ? time : nil
                        ))
                    }
                }
            }
        }
    }

    private struct DebugEvalTrack: Encodable {
        struct Segment: Encodable {
            let offset: TimeInterval
            let duration: TimeInterval
            let source: String
            let translation: String
        }

        let recognitionModelID: String
        let translationProviderID: String
        let segments: [Segment]

        init(_ track: RealtimeHistoryTrack) {
            recognitionModelID = track.recognitionModelID
            translationProviderID = track.translationProviderID
            segments = track.segments.map {
                Segment(offset: $0.offset, duration: $0.duration, source: $0.sourceText, translation: $0.translatedText)
            }
        }
    }

    private enum DebugEvalError: LocalizedError {
        case missingAudio
        case invalidLane(String)
        case missingSession

        var errorDescription: String? {
            switch self {
            case .missingAudio:
                return "TLINGO_REALTIME_EVAL_AUDIO is not set"
            case let .invalidLane(value):
                return "Invalid TLINGO_REALTIME_EVAL_LANES entry: \(value)"
            case .missingSession:
                return "The realtime session was not saved to history"
            }
        }
    }
#endif
