#if os(macOS)
    import Foundation

    /// Mac sessions run several recognition and translation lanes side by side; the primary one feeds the captions.
    public extension RealtimeSessionStore {
        var canAddRealtimeLane: Bool {
            guard laneConfigurations.count < RealtimePipelineCoordinator.maximumLaneCount else {
                return false
            }
            guard realtimeMemoryPressureLevel.isCritical else {
                return true
            }
            return RecognitionModelStore.selectableDescriptor(
                forModelID: preferences.realtimeRecognitionModelID
            ).runtime.runsOutsideAppMemory
        }

        var primaryLaneConfiguration: RealtimeLaneConfiguration? {
            laneConfigurations.first(where: { $0.id == primaryLaneID }) ?? laneConfigurations.first
        }

        var hasImportedAudio: Bool {
            importedAudioURL != nil
        }

        var hasMOSSLane: Bool {
            laneConfigurations.contains { $0.recognitionModel.isOfflineOnly }
        }

        var canPauseCurrentSession: Bool {
            !hasMOSSLane
        }

        var laneConfigurationStartBlocker: RealtimeStartBlocker? {
            Self.startConfigurationBlocker(
                configurations: laneConfigurations,
                hasImportedAudio: hasImportedAudio,
                memoryPressureLevel: realtimeMemoryPressureLevel,
                sourceLanguage: preferences.realtimeSourceLanguage
            )
        }

        internal nonisolated static func startConfigurationBlocker(
            configurations: [RealtimeLaneConfiguration],
            hasImportedAudio: Bool,
            memoryPressureLevel: RealtimeMemoryPressureLevel = .normal,
            sourceLanguage: SourceLanguageOption = .auto,
            physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
        ) -> RealtimeStartBlocker? {
            guard !configurations.isEmpty else {
                return .missingLane
            }
            guard !memoryPressureLevel.isCritical ||
                configurations.allSatisfy(\.runsOutsideAppMemory)
            else {
                return .memoryPressure
            }
            for configuration in configurations where !configuration.translationProvider.streamsSpeechTranslation {
                let model: RecognitionModelDescriptor
                if configuration.recognitionModelID == RecognitionModelDescriptor.mossTranscribeDiarize.id {
                    model = .mossTranscribeDiarize
                } else if configuration.recognitionModelID == RecognitionModelDescriptor.geminiTranscribeLive.id {
                    model = .geminiTranscribeLive
                } else {
                    guard let descriptor = RecognitionModelStore.descriptor(
                              forModelID: configuration.recognitionModelID
                          ),
                          RecognitionModelStore.selectableModels.contains(where: { $0.id == descriptor.id })
                    else {
                        return .unsupportedRecognitionModel(configuration.recognitionModelID)
                    }
                    model = descriptor
                }
                if model.isOfflineOnly {
                    guard RecognitionModelStore.isRuntimeSupported(model) else {
                        return .unsupportedRecognitionModel(model.title)
                    }
                    guard hasImportedAudio else {
                        return .importedAudioRequired(model.title)
                    }
                } else if !RecognitionModelStore.isSelectable(model),
                          model.runtime != .geminiTranscribeLive || !RecognitionModelStore.isRuntimeSupported(model)
                {
                    return .unsupportedRecognitionModel(model.title)
                }
                guard model.supports(sourceLanguage: sourceLanguage) else {
                    return .unsupportedSourceLanguage(model.title, sourceLanguage.primaryLabel)
                }
            }
            do {
                _ = try RealtimePipelineCoordinator.validated(
                    configurations,
                    physicalMemory: physicalMemory
                )
                return nil
            } catch let error as RealtimePipelineError {
                return RealtimeStartBlocker(error)
            } catch {
                return nil
            }
        }

        internal nonisolated static func shouldSerializeMOSS(
            configurations: [RealtimeLaneConfiguration],
            physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
        ) -> Bool {
            guard physicalMemory >= 24 * 1024 * 1024 * 1024 else { return false }
            return configurations.contains { $0.recognitionModel.isOfflineOnly } &&
                configurations.contains { $0.recognitionModel.runtime.isLocalStreamingRuntime }
        }

        func refreshRealtimeMemoryPressure() {
            realtimePipelineCoordinator.refreshMemoryPressure()
        }

        func setImportedAudioURL(_ url: URL?) {
            guard !isRealtimeSessionBusy else { return }
            importedAudioURL = url
            if url == nil {
                restorePreMOSSRecognitionModels()
            }
            statusText = String(localized: "Ready")
        }

        func addDefaultLane() async throws {
            let recognitionModelID = preferences.realtimeRecognitionModelID
            guard let translationProvider = RealtimeTranslationProvider.availableCases.first(where: { provider in
                let key = RealtimeLaneConfiguration(recognitionModelID: recognitionModelID, translationProvider: provider)
                    .combinationKey
                return !provider.requiresPremium && !laneConfigurations.contains { $0.combinationKey == key }
            }) else {
                throw RealtimePipelineError.duplicateLane
            }
            try await addLane(
                recognitionModelID: recognitionModelID,
                translationProvider: translationProvider
            )
        }

        func addLane(
            recognitionModelID: String,
            translationProvider: RealtimeTranslationProvider
        ) async throws {
            guard laneConfigurations.count < RealtimePipelineCoordinator.maximumLaneCount else {
                throw RealtimePipelineError.maximumLaneCount
            }
            let model = RecognitionModelStore.selectableDescriptor(forModelID: recognitionModelID)
            let configuration = RealtimeLaneConfiguration(
                recognitionModelID: model.id,
                translationProvider: translationProvider
            )
            guard !realtimeMemoryPressureLevel.isCritical || configuration.runsOutsideAppMemory else {
                throw RealtimePipelineError.memoryPressure
            }
            guard !laneConfigurations.contains(where: { $0.combinationKey == configuration.combinationKey }) else {
                throw RealtimePipelineError.duplicateLane
            }
            if !translationProvider.streamsSpeechTranslation {
                guard !model.isOfflineOnly || hasImportedAudio,
                      model.supports(sourceLanguage: preferences.realtimeSourceLanguage)
                else {
                    throw RealtimeRecognizerError.unsupportedModel(model.id)
                }
                guard await RecognitionModelStore.shared.isModelCached(model) else {
                    throw RealtimePipelineError.modelNotDownloaded(model.title)
                }
            }
            _ = try RealtimePipelineCoordinator.validated(laneConfigurations + [configuration])
            if isRunning {
                try await ensureAppleTranslateLanguagesInstalledIfNeeded(providers: [translationProvider])
                try await realtimePipelineCoordinator.addLane(configuration)
                if configuration.usesGeminiTranscribe, geminiTranscribeIdleTask == nil, importedAudioURL == nil {
                    startGeminiTranscribeIdleWatch()
                }
            }
            laneConfigurations.append(configuration)
            laneSnapshots.append(RealtimeLaneSnapshot(
                configuration: configuration,
                phase: isRunning ? .loading : .ready
            ))
            if isRunning {
                applyLaneSnapshots(realtimePipelineCoordinator.snapshots)
            }
            persistLaneConfiguration()
        }

        func removeLane(id: UUID) async {
            guard laneConfigurations.count > 1,
                  laneConfigurations.contains(where: { $0.id == id })
            else {
                return
            }
            // Remove before suspending so a concurrent removal sees the updated count.
            laneConfigurations.removeAll { $0.id == id }
            laneSnapshots.removeAll { $0.id == id }
            if isRunning {
                await realtimePipelineCoordinator.removeLane(id: id)
                if !laneConfigurations.contains(where: \.usesGeminiTranscribe) {
                    stopGeminiTranscribeIdleWatch()
                }
            }
            if primaryLaneID == id, let first = laneConfigurations.first {
                primaryLaneID = first.id
                realtimePipelineCoordinator.setPrimaryLaneID(first.id)
            }
            persistLaneConfiguration()
            projectPrimaryLane()
        }

        func setPrimaryLane(id: UUID) {
            guard laneConfigurations.contains(where: { $0.id == id }) else { return }
            primaryLaneID = id
            realtimePipelineCoordinator.setPrimaryLaneID(id)
            if let configuration = primaryLaneConfiguration {
                if !configuration.recognitionModel.isOfflineOnly {
                    preferences.setRealtimeRecognitionModelID(configuration.recognitionModelID)
                }
                preferences.setRealtimeTranslationProvider(configuration.translationProvider)
            }
            persistLaneConfiguration()
            projectPrimaryLane()
        }

        func updateLane(
            id: UUID,
            recognitionModelID: String,
            translationProvider: RealtimeTranslationProvider
        ) {
            guard !isRealtimeSessionBusy,
                  let index = laneConfigurations.firstIndex(where: { $0.id == id })
            else {
                return
            }
            let model = RecognitionModelStore.selectableDescriptor(forModelID: recognitionModelID)
            guard translationProvider.streamsSpeechTranslation ||
                (!model.isOfflineOnly || hasImportedAudio) &&
                model.supports(sourceLanguage: preferences.realtimeSourceLanguage) else { return }
            let combinationKey = RealtimeLaneConfiguration(recognitionModelID: model.id, translationProvider: translationProvider)
                .combinationKey
            let duplicate = laneConfigurations.contains {
                $0.id != id && $0.combinationKey == combinationKey
            }
            guard !duplicate else { return }
            let previousModelID = laneConfigurations[index].recognitionModelID
            if model.isOfflineOnly,
               previousModelID != model.id
            {
                preMOSSRecognitionModelIDs[id] = previousModelID
            } else if !model.isOfflineOnly {
                preMOSSRecognitionModelIDs[id] = nil
            }
            laneConfigurations[index].recognitionModelID = model.id
            laneConfigurations[index].translationProvider = translationProvider
            laneSnapshots[index] = RealtimeLaneSnapshot(configuration: laneConfigurations[index])
            if id == primaryLaneID {
                if !model.isOfflineOnly {
                    preferences.setRealtimeRecognitionModelID(model.id)
                }
                preferences.setRealtimeTranslationProvider(translationProvider)
            }
            persistLaneConfiguration()
            projectPrimaryLane()
        }

        internal var isRealtimeSessionBusy: Bool {
            isRunning || isStarting || isStopping
        }

        internal func persistLaneConfiguration() {
            let persistentConfigurations = laneConfigurations.map { configuration in
                guard configuration.recognitionModel.isOfflineOnly else {
                    return configuration
                }
                var restored = configuration
                restored.recognitionModelID =
                    preMOSSRecognitionModelIDs[configuration.id] ??
                    RecognitionModelDescriptor.appleSpeech.id
                return restored
            }
            RealtimeLaneConfigurationPersistence.save(
                configurations: persistentConfigurations,
                primaryLaneID: primaryLaneID,
                defaults: .standard
            )
        }

        internal func restorePreMOSSRecognitionModels() {
            guard !preMOSSRecognitionModelIDs.isEmpty else { return }
            for index in laneConfigurations.indices {
                guard laneConfigurations[index].recognitionModel.isOfflineOnly else { continue }
                laneConfigurations[index].recognitionModelID =
                    preMOSSRecognitionModelIDs[laneConfigurations[index].id] ??
                    RecognitionModelDescriptor.appleSpeech.id
                laneSnapshots[index].configuration = laneConfigurations[index]
            }
            preMOSSRecognitionModelIDs.removeAll()
            persistLaneConfiguration()
            projectPrimaryLane()
        }

        internal func applyLaneSnapshots(_ snapshots: [RealtimeLaneSnapshot]) {
            var snapshotsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
            laneSnapshots = laneConfigurations.compactMap { configuration in
                snapshotsByID.removeValue(forKey: configuration.id) ??
                    laneSnapshots.first(where: { $0.id == configuration.id }) ??
                    RealtimeLaneSnapshot(configuration: configuration)
            }
            projectPrimaryLane()
            autosaveRealtimeHistoryIfNeeded()
        }

        internal func projectPrimaryLane() {
            guard let lane = laneSnapshots.first(where: { $0.id == primaryLaneID }) ?? laneSnapshots.first else {
                return
            }
            assignIfChanged(&sourceText, lane.sourceText)
            assignIfChanged(&translatedText, lane.translatedText)
            assignIfChanged(&pendingSourceText, lane.pendingSourceText)
            assignIfChanged(&pendingTranslatedText, lane.pendingTranslatedText)
            assignIfChanged(&sentencePairs, lane.sentencePairs)
            assignIfChanged(&captionLines, lane.captionLines)
            translationSourceText = lane.sentencePairs.map(\.original).joined(separator: "\n\n")
            presentationSourceSegments = lane.sentencePairs.map(\.original)
            historySessionBuilder.sync(
                pairs: realtimeHistoryPairs(),
                at: Date()
            )
            if isRunning {
                statusText = lane.phase == .paused
                    ? String(localized: "Paused")
                    : String(localized: "Listening to \(inputSource.title)")
            }
        }

        internal func applyLaneSnapshotFixture(
            _ snapshots: [RealtimeLaneSnapshot],
            primaryLaneID: UUID
        ) {
            laneConfigurations = snapshots.map(\.configuration)
            laneSnapshots = snapshots
            self.primaryLaneID = primaryLaneID
            refreshInactiveLaneCaptionPresentation()
            projectPrimaryLane()
        }

        internal func refreshInactiveLaneCaptionPresentation() {
            let activeLaneIDs = Set(realtimePipelineCoordinator.snapshots.map(\.id))
            laneSnapshots = laneSnapshots.map { snapshot in
                guard !activeLaneIDs.contains(snapshot.id) else { return snapshot }
                var updated = snapshot
                updated.captionLines = RealtimeCaptionDisplay.displayWindow(
                    RealtimeCaptionDisplay.resolvedLines(
                        pairs: snapshot.sentencePairs,
                        translatedSource: snapshot.sentencePairs.map(\.original).joined(separator: "\n\n"),
                        translatedText: snapshot.translatedText,
                        pendingSource: snapshot.pendingSourceText,
                        pendingTranslation: snapshot.pendingTranslatedText,
                        sourceText: snapshot.sourceText,
                        mode: snapshot.configuration.translationProvider.performsTranslation
                            ? captionDisplayMode : .sourceOnly
                    ),
                    limit: Self.captionLineDisplayLimit
                )
                return updated
            }
        }
    }
#endif
