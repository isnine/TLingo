#if arch(arm64) && canImport(FluidAudio)
    import AVFoundation
    import CoreMedia
    import FluidAudio
    import Foundation

    protocol RealtimeFluidAudioRecognizerDelegate: AnyObject {
        func realtimeFluidAudioRecognizer(
            _ recognizer: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didRecognize result: RealtimeRecognitionResult
        )
        func realtimeFluidAudioRecognizer(
            _ recognizer: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didFail error: Error
        )
    }

    struct RealtimeFluidAudioDiagnostics: Equatable, Sendable {
        let inputAudioOffset: TimeInterval
        let processedAudioOffset: TimeInterval
        let pendingChunkCount: Int
    }

    final class RealtimeFluidAudioRecognizer: @unchecked Sendable, RealtimeRecognizer {
        private struct StopResources {
            let processingTask: Task<Void, Never>?
            let loadedModels: CoherePipeline.LoadedModels?
            let cohereLanguage: CohereAsrConfig.Language?
            let convertsToTraditionalChinese: Bool
            let sessionID: UUID
        }

        private enum PendingWork {
            case commit(
                action: CoherePseudoStreamingBuffer.Action,
                models: CoherePipeline.LoadedModels,
                cohereLanguage: CohereAsrConfig.Language?,
                convertsToTraditionalChinese: Bool
            )
            case draft(
                samples: [Float],
                endOffset: TimeInterval,
                models: CoherePipeline.LoadedModels,
                cohereLanguage: CohereAsrConfig.Language?,
                convertsToTraditionalChinese: Bool
            )
            case idle
        }

        /// Startup replay can deliver up to 15 s at once, so the bound leaves room for
        /// the live audio that keeps arriving while recognition catches up.
        private static let maximumPendingAudioDuration: TimeInterval = 30
        private static let lagReportInterval: TimeInterval = 3
        private static let maximumEncoderWindowSamples = 35 * CoherePseudoStreamingBuffer.sampleRate

        nonisolated static func acceptsPendingAudio(
            pendingSampleCount: Int,
            incomingSampleCount: Int,
            sampleRate: Int
        ) -> Bool {
            pendingSampleCount + incomingSampleCount <=
                Int(maximumPendingAudioDuration * Double(sampleRate))
        }

        weak var delegate: RealtimeFluidAudioRecognizerDelegate?

        var sampleRate: Int {
            CoherePseudoStreamingBuffer.sampleRate
        }

        private let stateLock = NSLock()
        private let conversionLock = NSLock()
        private let converter = RealtimePCMBufferConverter(commonFormat: .pcmFormatFloat32)!

        private var model: RecognitionFluidAudioModel?
        private var loadedModels: CoherePipeline.LoadedModels?
        private var cohereLanguage: CohereAsrConfig.Language?
        private var convertsToTraditionalChinese = false
        private var pendingSampleChunks: [[Float]] = []
        private var pendingHeadOffset = 0
        private var processingTask: Task<Void, Never>?
        private var pseudoStreamingBuffer = CoherePseudoStreamingBuffer()
        private var transcriptState = RealtimeStreamingTranscriptState()
        private var totalSampleCount = 0
        private var processedSampleCount = 0
        private var maximumInputRMS: Float = 0
        private var maximumInputAmplitude: Float = 0
        private var partialCallbackCount = 0
        private var lastReportedLagBucket = 0
        private var isPaused = false
        private var isStopping = false
        private var hasReportedRuntimeFailure = false
        private var activeSessionID = UUID()

        init(delegate: RealtimeFluidAudioRecognizerDelegate?) {
            self.delegate = delegate
        }

        var diagnostics: RealtimeFluidAudioDiagnostics {
            stateLock.withLock {
                RealtimeFluidAudioDiagnostics(
                    inputAudioOffset: Double(totalSampleCount) / Double(sampleRate),
                    processedAudioOffset: Double(processedSampleCount) / Double(sampleRate),
                    pendingChunkCount: pendingSampleChunks.count
                )
            }
        }

        func start(model: RecognitionModelDescriptor, locale: Locale, sessionID: UUID) async throws {
            await stop()
            prepareForStart(sessionID: sessionID)

            guard case let .fluidAudio(fluidAudioModel) = model.download,
                  model.runtime == .fluidAudio,
                  fluidAudioModel == .cohereTranscribe2Nano
            else {
                throw RealtimeRecognizerError.unsupportedModel(model.id)
            }

            let waitStartedAt = Date()
            let loaded = try await CohereTranscribeService.shared.loadedModels(includeWordTimestamps: false)
            let language = CohereTranscribeHelpers.cohereLanguageCode(forLocaleIdentifier: locale.identifier)
                .flatMap(CohereAsrConfig.Language.init(rawValue:))
            let traditionalChinese = CohereTranscribeHelpers.isTraditionalChineseLocaleIdentifier(locale.identifier)

            let isCurrentSession = stateLock.withLock {
                guard activeSessionID == sessionID, !isStopping else { return false }
                self.model = fluidAudioModel
                loadedModels = loaded
                cohereLanguage = language
                convertsToTraditionalChinese = traditionalChinese
                return true
            }
            guard isCurrentSession else {
                throw CancellationError()
            }
            RealtimeLog.log(
                "cohere",
                """
                pseudo-stream ready model=\(fluidAudioModel.rawValue) locale=\(locale.identifier) \
                waitMs=\(Int(Date().timeIntervalSince(waitStartedAt) * 1000))
                """
            )
        }

        func append(_ sampleBuffer: CMSampleBuffer) {
            conversionLock.lock()
            let pcmBuffer = converter.pcmBuffer(from: sampleBuffer)
            conversionLock.unlock()
            guard let pcmBuffer, let samples = rawFloatSamples(from: pcmBuffer) else { return }
            append(samples)
        }

        func append(_ pcmBuffer: AVAudioPCMBuffer) {
            guard let samples = floatSamples(from: pcmBuffer) else { return }
            append(samples)
        }

        func append(_ audioSamples: [Float]) {
            guard !audioSamples.isEmpty else { return }
            var squareSum = 0.0
            var peak: Float = 0
            for sample in audioSamples {
                squareSum += Double(sample) * Double(sample)
                peak = max(peak, abs(sample))
            }
            let rms = Float(sqrt(squareSum / Double(audioSamples.count)))
            stateLock.lock()
            guard !isPaused, !isStopping, loadedModels != nil else {
                stateLock.unlock()
                return
            }
            let pendingSampleCount = totalSampleCount - processedSampleCount
            guard Self.acceptsPendingAudio(
                pendingSampleCount: pendingSampleCount,
                incomingSampleCount: audioSamples.count,
                sampleRate: sampleRate
            )
            else {
                isPaused = true
                let sessionID = activeSessionID
                stateLock.unlock()
                RealtimeLog.warn(
                    "cohere",
                    "audio backlog exceeded pendingSeconds=\(Double(pendingSampleCount) / Double(sampleRate)) recognizer paused"
                )
                reportRuntimeFailure(RealtimeRecognizerError.audioBacklogExceeded, sessionID: sessionID)
                return
            }
            pendingSampleChunks.append(audioSamples)
            totalSampleCount += audioSamples.count
            let lagSeconds = Double(totalSampleCount - processedSampleCount) / Double(sampleRate)
            let lagBucket = Int(lagSeconds / Self.lagReportInterval)
            if lagBucket > lastReportedLagBucket || (lagBucket == 0 && lastReportedLagBucket > 0) {
                lastReportedLagBucket = lagBucket
                RealtimeLog.warn(
                    "cohere",
                    "processing lag \(String(format: "%.1f", lagSeconds))s chunks=\(pendingSampleChunks.count)"
                )
            }
            maximumInputRMS = max(maximumInputRMS, rms)
            maximumInputAmplitude = max(maximumInputAmplitude, peak)
            if processingTask == nil {
                let sessionID = activeSessionID
                processingTask = Task { [weak self] in
                    await self?.processPendingAudio(sessionID: sessionID)
                }
            }
            stateLock.unlock()
        }

        func setPaused(_ isPaused: Bool) {
            stateLock.withLock {
                self.isPaused = isPaused
            }
        }

        func stop() async {
            let resources = stateLock.withLock {
                isStopping = true
                isPaused = true
                return StopResources(
                    processingTask: processingTask,
                    loadedModels: loadedModels,
                    cohereLanguage: cohereLanguage,
                    convertsToTraditionalChinese: convertsToTraditionalChinese,
                    sessionID: activeSessionID
                )
            }

            await resources.processingTask?.value

            var finalTextLength = 0
            do {
                if let models = resources.loadedModels {
                    while let action = stateLock.withLock({ nextPendingCommitLocked() }) {
                        if case let .commit(samples, endOffset, reason) = action {
                            let text = try await transcribeWindow(
                                samples: samples,
                                models: models,
                                language: resources.cohereLanguage,
                                convertsToTraditionalChinese: resources.convertsToTraditionalChinese
                            )
                            let committed = stateLock.withLock {
                                commitWindowTextLocked(
                                    text,
                                    reason: reason,
                                    audioOffset: endOffset
                                )
                            }
                            if committed {
                                publishCurrentSnapshot(sessionID: resources.sessionID)
                            }
                        }
                    }

                    let finalAction = stateLock.withLock { pseudoStreamingBuffer.finish() }
                    if case let .commit(samples, endOffset, reason) = finalAction {
                        let text = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: resources.cohereLanguage,
                            convertsToTraditionalChinese: resources.convertsToTraditionalChinese
                        )
                        finalTextLength = text.count
                        _ = stateLock.withLock {
                            commitWindowTextLocked(
                                text,
                                reason: reason,
                                audioOffset: endOffset
                            )
                        }
                    } else {
                        let endOffset = stateLock.withLock {
                            Double(processedSampleCount) / Double(sampleRate)
                        }
                        _ = stateLock.withLock {
                            transcriptState.commit(nil, boundaryReason: .terminal, audioOffset: endOffset)
                        }
                    }
                    publishCurrentSnapshot(isTerminal: true, sessionID: resources.sessionID)
                }
            } catch {
                reportRuntimeFailure(error, sessionID: resources.sessionID)
            }

            let finalDiagnostics = diagnostics
            let signal = stateLock.withLock {
                (model?.rawValue ?? "none", maximumInputRMS, maximumInputAmplitude, partialCallbackCount)
            }
            if finalDiagnostics.inputAudioOffset > 0 {
                RealtimeLog.log(
                    "cohere",
                    """
                    stopped model=\(signal.0) inputSeconds=\(finalDiagnostics.inputAudioOffset) \
                    processedSeconds=\(finalDiagnostics.processedAudioOffset) \
                    maxRMS=\(signal.1) peak=\(signal.2) partialCallbacks=\(signal.3) \
                    finalChars=\(finalTextLength) pendingChunks=\(finalDiagnostics.pendingChunkCount)
                    """
                )
            }
            stateLock.withLock {
                isStopping = true
                model = nil
                loadedModels = nil
                resetSessionStateLocked(sessionID: UUID())
            }
        }
    }

    private extension RealtimeFluidAudioRecognizer {
        func prepareForStart(sessionID: UUID) {
            stateLock.withLock {
                isStopping = false
                hasReportedRuntimeFailure = false
                resetSessionStateLocked(sessionID: sessionID)
            }
        }

        /// Clears per-session audio and transcript state; call with `stateLock` held.
        func resetSessionStateLocked(sessionID: UUID) {
            isPaused = false
            pendingSampleChunks.removeAll()
            pendingHeadOffset = 0
            processingTask = nil
            pseudoStreamingBuffer = CoherePseudoStreamingBuffer()
            transcriptState.reset()
            totalSampleCount = 0
            processedSampleCount = 0
            maximumInputRMS = 0
            maximumInputAmplitude = 0
            partialCallbackCount = 0
            lastReportedLagBucket = 0
            activeSessionID = sessionID
        }

        func processPendingAudio(sessionID: UUID) async {
            var releasedProcessingTask = false
            defer {
                stateLock.withLock {
                    if !releasedProcessingTask, sessionID == activeSessionID {
                        processingTask = nil
                    }
                }
            }
            while !Task.isCancelled {
                let work = stateLock.withLock { () -> PendingWork in
                    guard sessionID == activeSessionID, let models = loadedModels else {
                        if sessionID == activeSessionID {
                            processingTask = nil
                            releasedProcessingTask = true
                        }
                        return .idle
                    }
                    if let action = nextPendingCommitLocked() {
                        return .commit(
                            action: action,
                            models: models,
                            cohereLanguage: cohereLanguage,
                            convertsToTraditionalChinese: convertsToTraditionalChinese
                        )
                    }
                    if let draft = pseudoStreamingBuffer.takeDraftIfDue() {
                        return .draft(
                            samples: draft.samples,
                            endOffset: draft.endOffset,
                            models: models,
                            cohereLanguage: cohereLanguage,
                            convertsToTraditionalChinese: convertsToTraditionalChinese
                        )
                    }
                    // Release in the same critical section that saw the empty queue, so a
                    // concurrent append starts a new task instead of leaving its chunk queued.
                    processingTask = nil
                    releasedProcessingTask = true
                    return .idle
                }

                switch work {
                case .idle:
                    return
                case let .commit(action, models, language, traditionalChinese):
                    guard case let .commit(samples, endOffset, reason) = action else { continue }
                    do {
                        let text = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: language,
                            convertsToTraditionalChinese: traditionalChinese
                        )
                        let changed = stateLock.withLock {
                            guard sessionID == activeSessionID else { return false }
                            return commitWindowTextLocked(
                                text,
                                reason: reason,
                                audioOffset: endOffset
                            )
                        }
                        if changed {
                            RealtimeLog.log(
                                "cohere",
                                """
                                window commit reason=\(reason.rawValue) \
                                at=\(String(format: "%.1fs", endOffset)) text=\(RealtimeLog.text(text))
                                """
                            )
                            publishCurrentSnapshot(sessionID: sessionID)
                        }
                    } catch {
                        reportRuntimeFailure(error, sessionID: sessionID)
                        return
                    }
                case let .draft(samples, endOffset, models, language, traditionalChinese):
                    do {
                        let text = try await transcribeWindow(
                            samples: samples,
                            models: models,
                            language: language,
                            convertsToTraditionalChinese: traditionalChinese
                        )
                        let changed = stateLock.withLock {
                            guard sessionID == activeSessionID else { return false }
                            partialCallbackCount += 1
                            return transcriptState.updateLocalAgreementDraft(text, audioOffset: endOffset)
                        }
                        if changed {
                            publishCurrentSnapshot(sessionID: sessionID)
                        }
                    } catch {
                        reportRuntimeFailure(error, sessionID: sessionID)
                        return
                    }
                }
            }
        }

        /// Commits a window boundary and starts the next window's transcript.
        /// Must be called with `stateLock` held.
        func commitWindowTextLocked(
            _ text: String,
            reason: RealtimeRecognitionBoundaryReason,
            audioOffset: TimeInterval
        ) -> Bool {
            let committed = transcriptState.commit(text, boundaryReason: reason, audioOffset: audioOffset)
            transcriptState.beginEngineGeneration()
            return committed
        }

        /// Feeds queued audio in 100 ms frames into `pseudoStreamingBuffer` until a commit boundary
        /// fires or the queue empties. Must be called with `stateLock` held.
        func nextPendingCommitLocked() -> CoherePseudoStreamingBuffer.Action? {
            while !pendingSampleChunks.isEmpty {
                let chunk = pendingSampleChunks[0]
                let available = chunk.count - pendingHeadOffset
                if available <= 0 {
                    pendingSampleChunks.removeFirst()
                    pendingHeadOffset = 0
                    continue
                }
                let takeCount = min(available, CoherePseudoStreamingBuffer.frameSampleCount)
                let slice = Array(chunk[pendingHeadOffset ..< (pendingHeadOffset + takeCount)])
                pendingHeadOffset += takeCount
                processedSampleCount += takeCount
                if pendingHeadOffset >= chunk.count {
                    pendingSampleChunks.removeFirst()
                    pendingHeadOffset = 0
                }
                let actions = pseudoStreamingBuffer.appendSamples(slice)
                if let commit = actions.first {
                    return commit
                }
            }
            return nil
        }

        func transcribeWindow(
            samples: [Float],
            models: CoherePipeline.LoadedModels,
            language: CohereAsrConfig.Language?,
            convertsToTraditionalChinese: Bool
        ) async throws -> String {
            guard samples.count >= 400 else { return "" }
            let pipeline = CoherePipeline()
            let rawText: String
            if samples.count <= Self.maximumEncoderWindowSamples {
                rawText = try await pipeline.transcribe(
                    audio: samples,
                    models: models,
                    language: language,
                    transcriptMode: .clean
                ).text
            } else {
                rawText = try await pipeline.transcribeLong(
                    audio: samples,
                    models: models,
                    language: language,
                    transcriptMode: .clean,
                    chunking: language == nil ? .pauseAligned() : .automatic,
                    skipSilentWindows: true
                ).text
            }
            return CohereTranscribeHelpers.normalizeChineseScript(
                rawText.whitespaceTrimmed,
                convertsToTraditionalChinese: convertsToTraditionalChinese
            )
        }

        func publishCurrentSnapshot(
            isTerminal: Bool = false,
            sessionID: UUID
        ) {
            let snapshot: RealtimeRecognitionSnapshot? = stateLock.withLock {
                guard (!isStopping || isTerminal) && sessionID == activeSessionID,
                      !transcriptState.stableSegments.isEmpty || transcriptState.pendingSegment != nil
                else {
                    return nil
                }
                return transcriptState.makeSnapshot(
                    audioOffset: Double(processedSampleCount) / Double(sampleRate),
                    isTerminal: isTerminal
                )
            }
            guard let snapshot else { return }
            delegate?.realtimeFluidAudioRecognizer(
                self,
                sessionID: sessionID,
                didRecognize: RealtimeRecognitionResult(snapshot: snapshot)
            )
        }

        func reportRuntimeFailure(_ error: Error, sessionID: UUID) {
            guard !RealtimeSessionStore.isCancellationError(error) else { return }
            let shouldReport = stateLock.withLock { () -> Bool in
                let shouldReport = !isStopping &&
                    sessionID == activeSessionID &&
                    !hasReportedRuntimeFailure
                if shouldReport {
                    hasReportedRuntimeFailure = true
                }
                return shouldReport
            }
            guard shouldReport else { return }
            RealtimeLog.warn("cohere", "runtime failure error=\(String(describing: error))")
            delegate?.realtimeFluidAudioRecognizer(self, sessionID: sessionID, didFail: error)
        }

        func floatSamples(from pcmBuffer: AVAudioPCMBuffer) -> [Float]? {
            let format = pcmBuffer.format
            if format.sampleRate == 16000,
               format.channelCount == 1,
               format.commonFormat == .pcmFormatInt16,
               !format.isInterleaved,
               let channel = pcmBuffer.int16ChannelData?.pointee
            {
                return (0 ..< Int(pcmBuffer.frameLength)).map { Float(channel[$0]) / 32768 }
            }
            conversionLock.lock()
            let convertedBuffer = converter.pcmBuffer(from: pcmBuffer)
            conversionLock.unlock()
            guard let convertedBuffer else { return nil }
            return rawFloatSamples(from: convertedBuffer)
        }

        func rawFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
            guard let channelData = buffer.floatChannelData else { return nil }
            return Array(UnsafeBufferPointer(start: channelData[0], count: Int(buffer.frameLength)))
        }
    }
#endif
