#if os(macOS)
    import Foundation
    import os

    @MainActor
    extension RealtimePipelineCoordinator {
        /// Returns false when a concurrent call already stored a node for the model; that node is reused.
        @discardableResult
        func startRecognitionNode(
            for configuration: RealtimeLaneConfiguration,
            sessionID: UUID
        ) async throws -> Bool {
            let nodeID = configuration.recognitionNodeID
            let model = configuration.recognitionModel
            let streamsSpeechTranslation = configuration.translationProvider.streamsSpeechTranslation
            if streamsSpeechTranslation || model.runtime == .geminiTranscribeLive, !StoreManager.shared.isPremium {
                throw RealtimeGeminiLiveError.premiumRequired
            }
            let node = RealtimeRecognitionNode(
                model: model,
                speechTranslationTargetLanguageCode: streamsSpeechTranslation ? targetLanguage.rawValue : nil,
                speechTranslationSourceLanguageCode: streamsSpeechTranslation && sourceLanguage != .auto
                    ? sourceLanguage.rawValue
                    : nil
            )
            node.onResult = { [weak self] callbackSessionID, result in
                guard let self else { return }
                self.callbackDrain.enter()
                Task { @MainActor in
                    defer { self.callbackDrain.leave() }
                    self.receiveRecognition(
                        modelID: nodeID,
                        sessionID: callbackSessionID,
                        result: result
                    )
                }
            }
            node.onSpeechTranslation = { [weak self] callbackSessionID, update in
                guard let self else { return }
                self.callbackDrain.enter()
                Task { @MainActor in
                    defer { self.callbackDrain.leave() }
                    self.receiveSpeechTranslation(
                        nodeID: nodeID,
                        sessionID: callbackSessionID,
                        update: update
                    )
                }
            }
            node.onFailure = { [weak self] callbackSessionID, error in
                guard let self else { return }
                self.callbackDrain.enter()
                Task { @MainActor in
                    defer { self.callbackDrain.leave() }
                    self.receiveRecognitionFailure(
                        modelID: nodeID,
                        sessionID: callbackSessionID,
                        error: error
                    )
                }
            }
            try await node.start(
                locale: sourceLanguage == .auto
                    ? Locale(
                        identifier: model == .nemotronMultilingual2240 || model == .confuciusR2T2 ? "und" : "en-US"
                    )
                    : Locale(identifier: sourceLanguage.rawValue),
                sessionID: sessionID,
                timelineBaseOffset: isRunning ? audioFanout.currentAudioOffset : 0
            )
            // Loading takes seconds; a stop, restart or concurrent load may have happened meanwhile.
            guard sessionID == activeSessionID, !isStopping else {
                await node.stop()
                throw CancellationError()
            }
            guard recognitionNodes[nodeID] == nil else {
                // Not awaited: the caller continues with the stored node and must not suspend here.
                Task { await node.stop() }
                return false
            }
            recognitionNodes[nodeID] = node
            if recognitionSubscribers[nodeID] == nil {
                recognitionSubscribers[nodeID] = []
            }
            return true
        }

        func installLaneRuntime(
            _ configuration: RealtimeLaneConfiguration,
            startedOffset: TimeInterval,
            recognitionBaseline: RealtimeRecognitionSnapshot? = nil
        ) {
            let runtime = RealtimeLaneRuntime(
                configuration: configuration,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                audioSource: audioSource,
                startedOffset: startedOffset,
                recognitionBaseline: recognitionBaseline,
                displayMode: { [weak self] in self?.captionDisplayMode ?? .bilingual },
                elapsed: { [weak self] in self?.audioFanout.currentAudioOffset ?? startedOffset }
            )
            runtime.onChange = { [weak self] in
                self?.publishSnapshots()
            }
            laneRuntimes[configuration.id] = runtime
            recognitionSubscribers[configuration.recognitionNodeID, default: []].insert(configuration.id)
            realtimePipelineLogger.info(
                """
                lane installed id=\(configuration.id.uuidString, privacy: .public) \
                node=\(configuration.recognitionNodeID, privacy: .public) \
                references=\(self.recognitionSubscribers[configuration.recognitionNodeID]?.count ?? 0)
                """
            )
        }

        func startMOSSRecognition(url: URL, sessionID: UUID) {
            #if arch(arm64) && canImport(MLXAudioCore) && canImport(MLXAudioSTT)
                mossTask = Task { [weak self] in
                    do {
                        let segments = try await RealtimeHistoryMOSSReconstructor.shared.recognizeImportedAudio(
                            at: url
                        ) { progress in
                            switch progress {
                            case .loadingModel, .preparingAudio, .transcribing:
                                for laneID in self?.recognitionSubscribers[
                                    RecognitionModelDescriptor.mossTranscribeDiarize.id
                                ] ?? [] {
                                    self?.laneRuntimes[laneID]?.markRecognizing()
                                }
                            case .downloading, .translating:
                                break
                            }
                        }
                        try Task.checkCancellation()
                        let result = RealtimeRecognitionResult(snapshot: RealtimeRecognitionSnapshot(
                            stableSegments: segments,
                            audioOffset: segments.last?.endOffset,
                            isTerminal: true
                        ))
                        self?.receiveRecognition(
                            modelID: RecognitionModelDescriptor.mossTranscribeDiarize.id,
                            sessionID: sessionID,
                            result: result
                        )
                    } catch is CancellationError {
                        return
                    } catch {
                        self?.receiveRecognitionFailure(
                            modelID: RecognitionModelDescriptor.mossTranscribeDiarize.id,
                            sessionID: sessionID,
                            error: error
                        )
                    }
                }
            #else
                receiveRecognitionFailure(
                    modelID: RecognitionModelDescriptor.mossTranscribeDiarize.id,
                    sessionID: sessionID,
                    error: RealtimeRecognizerError.unsupportedModel(
                        RecognitionModelDescriptor.mossTranscribeDiarize.id
                    )
                )
            #endif
        }

        func receiveRecognition(
            modelID: String,
            sessionID: UUID,
            result: RealtimeRecognitionResult
        ) {
            guard sessionID == activeSessionID else { return }
            onRecognitionActivity?(modelID)
            if !isStopping, let audioOffset = result.audioOffset {
                let lag = max(0, audioFanout.currentAudioOffset - audioOffset)
                recognitionLagBreachCounts[modelID] = lag > 5
                    ? recognitionLagBreachCounts[modelID, default: 0] + 1
                    : 0
                if recognitionLagBreachCounts[modelID, default: 0] >= 3 {
                    didEncounterSustainedRecognitionLag = true
                    realtimePipelineLogger.warning(
                        "recognition lag model=\(modelID, privacy: .public) seconds=\(lag)"
                    )
                }
            }
            for laneID in recognitionSubscribers[modelID] ?? [] {
                laneRuntimes[laneID]?.receiveRecognition(result)
            }
        }

        func receiveSpeechTranslation(
            nodeID: String,
            sessionID: UUID,
            update: RealtimeSpeechTranslationUpdate
        ) {
            guard sessionID == activeSessionID else { return }
            for laneID in recognitionSubscribers[nodeID] ?? [] {
                laneRuntimes[laneID]?.receiveSpeechTranslation(update)
            }
        }

        func receiveRecognitionFailure(
            modelID: String,
            sessionID: UUID,
            error: Error
        ) {
            guard sessionID == activeSessionID else { return }
            let laneIDs = recognitionSubscribers[modelID] ?? []
            for laneID in laneIDs {
                laneRuntimes[laneID]?.fail(error)
            }
            onFailure?(laneIDs.first, error)
        }

        func removeSubscriber(_ laneID: UUID, modelID: String) async {
            guard let subscribers = recognitionSubscribers[modelID] else { return }
            if subscribers.count > 1 {
                recognitionSubscribers[modelID]?.remove(laneID)
                realtimePipelineLogger.info(
                    """
                    recognition node model=\(modelID, privacy: .public) \
                    references=\(self.recognitionSubscribers[modelID]?.count ?? 0)
                    """
                )
                return
            }

            let node = recognitionNodes.removeValue(forKey: modelID)
            audioFanout.update(recognitionNodes: Array(recognitionNodes.values))
            await node?.stop()
            await callbackDrain.wait()
            recognitionSubscribers[modelID]?.remove(laneID)
            let referenceCount = recognitionSubscribers[modelID]?.count ?? 0
            realtimePipelineLogger.info(
                "recognition node model=\(modelID, privacy: .public) references=\(referenceCount)"
            )
            recognitionSubscribers.removeValue(forKey: modelID)
        }

        func updateFanout() {
            audioFanout.update(recognitionNodes: Array(recognitionNodes.values))
        }

        func stopNodes() async {
            let recognitionNodes = Array(recognitionNodes.values)
            for node in recognitionNodes {
                await node.stop()
            }
            await callbackDrain.wait()
            self.recognitionNodes = [:]
            recognitionSubscribers = [:]
        }

        func stopInputNodesPreservingSubscribers() async {
            let recognitionNodes = Array(recognitionNodes.values)
            for node in recognitionNodes {
                await node.stop()
            }
            await callbackDrain.wait()
            self.recognitionNodes = [:]
        }

        func elapsed() -> TimeInterval {
            guard let startedAt else { return 0 }
            return max(0, (pausedAt ?? Date()).timeIntervalSince(startedAt) - pausedDuration)
        }

        func distinctNodeConfigurations(
            in configurations: [RealtimeLaneConfiguration]
        ) -> [RealtimeLaneConfiguration] {
            var nodeIDs = Set<String>()
            return configurations.filter { nodeIDs.insert($0.recognitionNodeID).inserted }
        }

        func publishSnapshots() {
            onSnapshotsChanged?(snapshots)
        }

        nonisolated static func resolvedMemoryPressureLevel(
            for event: DispatchSource.MemoryPressureEvent,
            systemLevel: () -> RealtimeMemoryPressureLevel? = { RealtimeMemoryStatus.pressureLevel() }
        ) -> RealtimeMemoryPressureLevel? {
            let hasNormal = event.contains(.normal)
            let hasWarning = event.contains(.warning)
            let hasCritical = event.contains(.critical)
            let flagCount = (hasNormal ? 1 : 0) + (hasWarning ? 1 : 0) + (hasCritical ? 1 : 0)
            guard flagCount > 0 else { return nil }
            if flagCount > 1, let liveLevel = systemLevel() {
                return liveLevel
            }
            if hasCritical {
                return .critical
            }
            if hasWarning {
                return .warning
            }
            return .normal
        }

        func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) async {
            guard let nextLevel = Self.resolvedMemoryPressureLevel(for: event) else { return }
            if nextLevel == .normal {
                realtimePipelineLogger.info("memory pressure returned to normal")
            } else {
                realtimePipelineLogger.warning(
                    "memory pressure event=\(event.rawValue, privacy: .public) level=\(nextLevel.rawValue, privacy: .public)"
                )
            }
            if nextLevel != memoryPressureLevel {
                memoryPressureLevel = nextLevel
                onMemoryPressureChanged?(nextLevel)
            }
            guard nextLevel.isCritical else { return }
            didEncounterCriticalMemoryPressure = true
            guard let candidate = configurations.reversed().first(where: {
                $0.id != primaryLaneID && !removingLaneIDs.contains($0.id) &&
                    !$0.translationProvider.streamsSpeechTranslation &&
                    $0.recognitionModel.runtime.isLocalStreamingRuntime
            }) else {
                return
            }
            await removeLane(id: candidate.id)
            let message = String(
                localized: "\(candidate.recognitionModel.title) stopped because the Mac reported critical memory pressure."
            )
            onLaneTerminated?(candidate.id, message)
        }
    }
#endif
