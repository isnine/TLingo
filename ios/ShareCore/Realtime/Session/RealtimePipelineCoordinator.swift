#if os(macOS)
    import AVFoundation
    import CoreMedia
    import Foundation
    import os

    let realtimePipelineLogger = Logger(
        subsystem: "com.zanderwang.AITranslator",
        category: "RealtimePipeline"
    )

    @MainActor
    final class RealtimePipelineCoordinator {
        nonisolated static let maximumLaneCount = 3

        nonisolated let audioFanout: RealtimePipelineAudioFanout

        var onSnapshotsChanged: (([RealtimeLaneSnapshot]) -> Void)?
        var onFailure: ((UUID?, Error) -> Void)?
        var onMemoryPressureChanged: ((RealtimeMemoryPressureLevel) -> Void)?
        var onLaneTerminated: ((UUID, String) -> Void)?
        var onRecognitionActivity: ((String) -> Void)?

        var configurations: [RealtimeLaneConfiguration] = []
        /// Lanes reserved by an `addLane` that is still loading its recognition model.
        var pendingLaneConfigurations: [RealtimeLaneConfiguration] = []
        /// Lanes whose removal has started; they stay in `configurations` until their track is saved.
        var removingLaneIDs: Set<UUID> = []
        var primaryLaneID: UUID?
        var recognitionNodes: [String: RealtimeRecognitionNode] = [:]
        var recognitionSubscribers: [String: Set<UUID>] = [:]
        var laneRuntimes: [UUID: RealtimeLaneRuntime] = [:]
        var completedTracks: [RealtimeHistoryTrack] = []
        var activeSessionID = UUID()
        var sourceLanguage: SourceLanguageOption = .auto
        var targetLanguage: TargetLanguageOption = .appLanguage
        var captionDisplayMode: RealtimeCaptionDisplayMode = .bilingual
        var startedAt: Date?
        var pausedAt: Date?
        var pausedDuration: TimeInterval = 0
        var isRunning = false
        var isStopping = false
        var memoryPressureSource: DispatchSourceMemoryPressure?
        var memoryPressureLevel: RealtimeMemoryPressureLevel = .normal
        var didEncounterCriticalMemoryPressure = false
        var recognitionLagBreachCounts: [String: Int] = [:]
        var didEncounterSustainedRecognitionLag = false
        var audioSource: RealtimeHistoryAudioSource?
        var mossTask: Task<Void, Never>?
        var deferredMOSSURL: URL?
        nonisolated let callbackDrain = RealtimeCallbackDrain()

        init(audioFanout: RealtimePipelineAudioFanout = RealtimePipelineAudioFanout()) {
            self.audioFanout = audioFanout
            memoryPressureLevel = RealtimeMemoryStatus.pressureLevel() ?? .normal
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical],
                queue: .main
            )
            source.setEventHandler { [weak self, weak source] in
                guard let source else { return }
                let event = source.data
                Task { @MainActor in
                    await self?.handleMemoryPressure(event)
                }
            }
            source.resume()
            memoryPressureSource = source
        }

        var snapshots: [RealtimeLaneSnapshot] {
            configurations.compactMap { laneRuntimes[$0.id]?.snapshot }
        }

        var tracks: [RealtimeHistoryTrack] {
            completedTracks + configurations.compactMap { laneRuntimes[$0.id]?.trackSnapshot() }
        }

        func start(
            configurations: [RealtimeLaneConfiguration],
            primaryLaneID: UUID,
            sourceLanguage: SourceLanguageOption,
            targetLanguage: TargetLanguageOption,
            captionDisplayMode: RealtimeCaptionDisplayMode,
            importedAudioURL: URL? = nil,
            serializesMOSS: Bool = false
        ) async throws {
            await stop()
            let uniqueConfigurations = try Self.validated(configurations)
            guard !memoryPressureLevel.isCritical || uniqueConfigurations.allSatisfy(\.runsOutsideAppMemory) else {
                throw RealtimePipelineError.memoryPressure
            }
            let hasMOSS = uniqueConfigurations.contains {
                $0.recognitionNodeID == RecognitionModelDescriptor.mossTranscribeDiarize.id
            }
            let sessionID = UUID()
            activeSessionID = sessionID
            self.configurations = uniqueConfigurations
            self.primaryLaneID = uniqueConfigurations.contains(where: { $0.id == primaryLaneID })
                ? primaryLaneID
                : uniqueConfigurations[0].id
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.captionDisplayMode = captionDisplayMode
            audioSource = importedAudioURL == nil ? nil : .importedAudio
            deferredMOSSURL = serializesMOSS && hasMOSS ? importedAudioURL : nil
            startedAt = nil
            pausedAt = nil
            pausedDuration = 0
            completedTracks = []
            recognitionLagBreachCounts = [:]
            didEncounterSustainedRecognitionLag = false
            didEncounterCriticalMemoryPressure = false

            do {
                for configuration in distinctNodeConfigurations(in: uniqueConfigurations)
                    where configuration.recognitionNodeID != RecognitionModelDescriptor.mossTranscribeDiarize.id
                {
                    try await startRecognitionNode(for: configuration, sessionID: sessionID)
                }
                if hasMOSS, importedAudioURL == nil {
                    throw RealtimeRecognizerError.unsupportedModel(
                        RecognitionModelDescriptor.mossTranscribeDiarize.id
                    )
                }
            } catch {
                // A stop or newer start during model loading already owns the pipeline state.
                if sessionID == activeSessionID, !isStopping {
                    await stopNodes()
                    laneRuntimes.removeAll()
                    self.configurations = []
                }
                throw error
            }

            startedAt = Date()
            for configuration in uniqueConfigurations {
                installLaneRuntime(configuration, startedOffset: 0)
            }
            isRunning = true
            updateFanout()
            for runtime in laneRuntimes.values {
                runtime.markListening()
            }
            if let importedAudioURL,
               hasMOSS,
               !serializesMOSS
            {
                startMOSSRecognition(url: importedAudioURL, sessionID: sessionID)
            }
            publishSnapshots()
        }

        func addLane(_ configuration: RealtimeLaneConfiguration) async throws {
            guard !memoryPressureLevel.isCritical || configuration.runsOutsideAppMemory else {
                throw RealtimePipelineError.memoryPressure
            }
            let reservedConfigurations = configurations + pendingLaneConfigurations
            guard reservedConfigurations.count < Self.maximumLaneCount else {
                throw RealtimePipelineError.maximumLaneCount
            }
            guard !reservedConfigurations.contains(where: { $0.combinationKey == configuration.combinationKey }) else {
                throw RealtimePipelineError.duplicateLane
            }
            _ = try Self.validated(reservedConfigurations + [configuration])

            var createdRecognitionNode = false
            let nodeID = configuration.recognitionNodeID
            if isRunning {
                if recognitionNodes[nodeID] == nil {
                    pendingLaneConfigurations.append(configuration)
                    defer { pendingLaneConfigurations.removeAll { $0.id == configuration.id } }
                    createdRecognitionNode = try await startRecognitionNode(
                        for: configuration,
                        sessionID: activeSessionID
                    )
                }
            }

            let activationOffset = audioFanout.currentAudioOffset
            let recognitionBaseline = recognitionNodes[nodeID]?.currentRecognitionSnapshot
            if createdRecognitionNode {
                recognitionNodes[nodeID]?.setTimelineBaseOffset(activationOffset)
            }
            configurations.append(configuration)
            installLaneRuntime(
                configuration,
                startedOffset: activationOffset,
                recognitionBaseline: recognitionBaseline
            )
            updateFanout()
            laneRuntimes[configuration.id]?.markListening()
            publishSnapshots()
        }

        func removeLane(id: UUID) async {
            guard configurations.count - removingLaneIDs.count > 1,
                  !removingLaneIDs.contains(id),
                  let configuration = configurations.first(where: { $0.id == id })
            else {
                return
            }
            removingLaneIDs.insert(id)
            defer { removingLaneIDs.remove(id) }

            await removeSubscriber(id, modelID: configuration.recognitionNodeID)
            if let runtime = laneRuntimes[id] {
                await runtime.stop()
                let track = runtime.trackSnapshot()
                if !track.segments.isEmpty {
                    completedTracks.append(track)
                }
            }
            laneRuntimes.removeValue(forKey: id)
            configurations.removeAll { $0.id == id }
            if primaryLaneID == id {
                primaryLaneID = configurations.first?.id
            }
            updateFanout()
            publishSnapshots()
        }

        func setPrimaryLaneID(_ id: UUID) {
            guard configurations.contains(where: { $0.id == id }) else { return }
            primaryLaneID = id
            publishSnapshots()
        }

        func updateCaptionDisplayMode(_ mode: RealtimeCaptionDisplayMode) {
            captionDisplayMode = mode
            for runtime in laneRuntimes.values {
                runtime.refreshPresentation()
            }
            publishSnapshots()
        }

        func clearCaptionDisplay() {
            for runtime in laneRuntimes.values {
                runtime.clearCaptionDisplay()
            }
            publishSnapshots()
        }

        func setPaused(_ isPaused: Bool) {
            if isPaused {
                pausedAt = Date()
            } else if let pausedAt {
                pausedDuration += Date().timeIntervalSince(pausedAt)
                self.pausedAt = nil
            }
            audioFanout.setPaused(isPaused)
            for node in recognitionNodes.values {
                node.setPaused(isPaused)
            }
            for runtime in laneRuntimes.values {
                runtime.setPaused(isPaused)
            }
        }

        func stop() async {
            guard isRunning || !recognitionNodes.isEmpty else {
                reset()
                return
            }
            isStopping = true
            audioFanout.update(recognitionNodes: [])
            mossTask?.cancel()
            await stopNodes()
            await mossTask?.value
            mossTask = nil
            for runtime in laneRuntimes.values {
                await runtime.stop()
            }
            activeSessionID = UUID()
            isRunning = false
            isStopping = false
            publishSnapshots()
        }

        func reset() {
            audioFanout.update(recognitionNodes: [])
            configurations = []
            primaryLaneID = nil
            recognitionNodes = [:]
            recognitionSubscribers = [:]
            laneRuntimes = [:]
            completedTracks = []
            activeSessionID = UUID()
            startedAt = nil
            pausedAt = nil
            pausedDuration = 0
            isRunning = false
            isStopping = false
            recognitionLagBreachCounts = [:]
            didEncounterSustainedRecognitionLag = false
            audioSource = nil
            mossTask?.cancel()
            mossTask = nil
            deferredMOSSURL = nil
            publishSnapshots()
        }

        nonisolated func append(_ sampleBuffer: CMSampleBuffer) {
            audioFanout.append(sampleBuffer)
        }

        nonisolated func append(_ pcmBuffer: AVAudioPCMBuffer) {
            audioFanout.append(pcmBuffer)
        }

        func finishImportedAudioInputAndWaitForOfflineRecognition() async {
            if let deferredMOSSURL {
                self.deferredMOSSURL = nil
                audioFanout.update(recognitionNodes: [])
                await stopInputNodesPreservingSubscribers()
                startMOSSRecognition(url: deferredMOSSURL, sessionID: activeSessionID)
            }
            await mossTask?.value
        }
    }
#endif
