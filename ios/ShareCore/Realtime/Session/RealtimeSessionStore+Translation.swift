import Foundation
import Translation

/// Text translation of recognized segments, and Apple language downloads.
extension RealtimeSessionStore {
    func ensureAppleTranslateLanguagesInstalledIfNeeded(
        providers requestedProviders: Set<RealtimeTranslationProvider>? = nil
    ) async throws {
        let allowsDownloadPrompt = allowsAppleTranslationDownloadPromptOnNextStart
        allowsAppleTranslationDownloadPromptOnNextStart = false
        let providers: Set<RealtimeTranslationProvider> = {
            if let requestedProviders {
                return requestedProviders
            }
            #if os(macOS)
                return Set(laneConfigurations.map(\.translationProvider))
            #else
                return [preferences.realtimeTranslationProvider]
            #endif
        }()
        let appleProviders = providers.filter(\.usesAppleTextTranslation)
        guard !appleProviders.isEmpty,
              let source = preferences.realtimeSourceLanguage.localeLanguage
        else {
            return
        }

        let targetOption = preferences.realtimeTargetLanguage
        let target = targetOption.localeLanguage
        guard !RealtimeLanguageMatcher.matches(source, target) else { return }

        guard AppleTranslationService.shared.isAvailable else {
            throw LocalProviderError.notAvailable(AppleTranslationService.shared.availabilityStatus)
        }

        statusText = String(localized: "Checking Apple Translate languages...")
        let languagePair = AppleTranslationErrorFormatter.languagePairDescription(
            source: source,
            target: targetOption
        )
        let strategies: Set<AppleTranslationAvailabilityStrategy> = Set(appleProviders.map {
            $0 == .appleTranslationRealtime ? .lowLatency : .automatic
        })
        for strategy in strategies {
            var status = try await AppleTranslationService.shared.languageAvailabilityStatus(
                source: source,
                target: target,
                strategy: strategy
            )
            if status == .supported,
               await AppleTranslationService.shared.canTranslateWithInstalledSession(
                   source: source,
                   target: target,
                   strategy: strategy
               )
            {
                logRealtime("apple translate reported supported but installed session works strategy=\(strategy)")
                status = .installed
            }
            if status == .supported, allowsDownloadPrompt {
                await requestAppleTranslationLanguageDownload(source: source, target: target, strategy: strategy)
                status = try await AppleTranslationService.shared.languageAvailabilityStatus(
                    source: source,
                    target: target,
                    strategy: strategy
                )
                // iOS keeps downloading after its prompt is dismissed and won't prompt again
                // meanwhile, so offering Download again would loop without visible effect.
                if status == .supported {
                    let message = NSLocalizedString(
                        "iOS is downloading this language pair in the background. Try again in a moment.",
                        comment: "Shown when realtime Apple Translate is still waiting for a language pack download"
                    )
                    throw LocalProviderError.translationFailed(
                        AppleTranslationErrorFormatter.withLanguagePair(message, languagePair: languagePair)
                    )
                }
            }
            if let error = Self.appleTranslateLanguagePreflightFailure(
                status: status,
                languagePair: languagePair
            ) {
                throw error
            }
        }
    }

    func requestAppleTranslationLanguageDownload(
        source: Locale.Language,
        target: Locale.Language,
        strategy: AppleTranslationAvailabilityStrategy
    ) async {
        finishAppleTranslationLanguageDownload(requestID: appleTranslationDownloadRequestID)
        var configuration: TranslationSession.Configuration
        if #available(iOS 26.4, macOS 26.4, *), strategy == .lowLatency {
            configuration = .init(source: source, target: target, preferredStrategy: .lowLatency)
        } else {
            configuration = .init(source: source, target: target)
        }
        if var previous = appleTranslationDownloadConfiguration,
           previous.source == configuration.source,
           previous.target == configuration.target,
           Self.hasSameStrategy(previous, configuration)
        {
            previous.invalidate()
            configuration = previous
        }
        let requestID = UUID()
        logRealtime("apple translate download requested strategy=\(strategy)")
        await withCheckedContinuation { continuation in
            appleTranslationDownloadRequestID = requestID
            isAppleTranslationDownloadPromptPresented = false
            appleTranslationDownloadContinuation = continuation
            appleTranslationDownloadConfiguration = configuration
            // Starts outside the realtime view (e.g. the floating caption window) have no
            // `.translationTask` host; fail the preflight instead of waiting forever.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self,
                      self.appleTranslationDownloadRequestID == requestID,
                      !self.isAppleTranslationDownloadPromptPresented
                else {
                    return
                }
                self.logRealtime("apple translate download prompt not presented")
                self.finishAppleTranslationLanguageDownload(requestID: requestID)
            }
        }
    }

    /// Called from a realtime view's `.translationTask` with the session for
    /// `appleTranslationDownloadConfiguration`.
    public func prepareAppleTranslationLanguageDownload(using session: TranslationSession) async {
        guard let requestID = appleTranslationDownloadRequestID else { return }
        // Keeps the prompt timeout from firing while the user decides.
        isAppleTranslationDownloadPromptPresented = true
        do {
            try await session.prepareTranslation()
            logRealtime("apple translate download prepared")
        } catch {
            logRealtime("apple translate download failed error=\(Self.describe(error))")
        }
        finishAppleTranslationLanguageDownload(requestID: requestID)
    }

    static func hasSameStrategy(
        _ lhs: TranslationSession.Configuration,
        _ rhs: TranslationSession.Configuration
    ) -> Bool {
        guard #available(iOS 26.4, macOS 26.4, *) else { return true }
        return lhs.preferredStrategy == rhs.preferredStrategy
    }

    func finishAppleTranslationLanguageDownload(requestID: UUID?) {
        guard let requestID, requestID == appleTranslationDownloadRequestID else { return }
        appleTranslationDownloadRequestID = nil
        appleTranslationDownloadContinuation?.resume()
        appleTranslationDownloadContinuation = nil
    }

    func scheduleTranslation() {
        let provider = preferences.realtimeTranslationProvider
        guard !provider.streamsSpeechTranslation else { return }
        guard provider.performsTranslation else {
            cancelTranslationWork()
            translationState.resetTranslationResults()
            syncTranslationStatePresentation()
            updateStatusAfterTranslationActivity()
            return
        }
        let stableSourceText = translationState.translationSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let partialSourceText = translationState.pendingSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stableSourceText.isEmpty || !partialSourceText.isEmpty else {
            cancelTranslationWork()
            translationState.clearStableTranslation()
            syncTranslationStatePresentation()
            return
        }

        guard hasRequiredLanguageSelection else {
            logRealtime("missingLanguage clearsTranslation=true", stage: "tx")
            cancelTranslationWork()
            translationState.resetTranslationResults()
            syncTranslationStatePresentation()
            statusText = String(localized: "Choose source and target languages to start")
            return
        }

        let sourceLanguage = preferences.realtimeSourceLanguage
        let source = sourceLanguage.localeLanguage
        let targetOption = preferences.realtimeTargetLanguage
        let target = targetOption.localeLanguage
        let languagePair = AppleTranslationErrorFormatter.languagePairDescription(
            source: source,
            target: targetOption
        )

        if let source, RealtimeLanguageMatcher.matches(source, target) {
            logRealtime("sameLanguage provider=\(provider.rawValue) skipsTranslation=true", stage: "tx")
            cancelTranslationWork()
            translationState.applySameLanguageTranslation()
            syncTranslationStatePresentation()
            statusText = String(localized: "Source and target are the same (\(languagePair))")
            return
        }

        if stableSourceText.isEmpty {
            translationState.clearStableTranslation()
            syncTranslationStatePresentation()
        } else {
            translationState.updateCachedSentencePairs(
                provider: provider,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetOption
            )
            syncTranslationStatePresentation()
            enqueueFinalTranslationRequests(
                provider: provider,
                sourceLanguage: sourceLanguage,
                source: source,
                targetLanguage: targetOption
            )
        }
        schedulePartialTranslation(
            provider: provider,
            sourceLanguage: sourceLanguage,
            source: source,
            targetLanguage: targetOption
        )
        updateStatusAfterTranslationActivity()
    }

    func configureTranslationScheduler() {
        translationScheduler.handlers = .init(
            translate: { try await RealtimeTranslationService.translate($0) },
            finalResult: { [weak self] request, result in
                self?.applyFinalTranslationResult(result, request: request)
            },
            finalFailure: { [weak self] request, error in
                self?.handleTranslationError(error, request: request, kind: "final")
            },
            partialResult: { [weak self] request, result in
                self?.applyPartialTranslationResult(result, request: request)
            },
            partialFailure: { [weak self] request, error in
                self?.handleTranslationError(error, request: request, kind: "partial")
            },
            finalIdle: { [weak self] in
                guard let self else { return }
                updateStatusAfterTranslationActivity()
                if isPaused {
                    saveRealtimeHistoryIfPossible()
                }
            },
            partialIdle: { [weak self] in self?.updateStatusAfterTranslationActivity() }
        )
    }

    func handleTranslationError(_ error: Error, request: RealtimeTextTranslationRequest, kind: String) {
        if kind == "final" {
            translationState.finishFinalTranslationRequest(request)
            syncTranslationStatePresentation()
        }
        let message = Self.translationErrorMessage(
            error,
            source: request.source,
            target: request.targetLanguage,
            provider: request.provider
        )
        RealtimeLog.warn("tx", "\(kind) error src=\(RealtimeLog.text(request.translationText)) error=\(message)")
        handleErrorMessage(message)
    }

    func updateTranslationSources() {
        translationState.updateSources(from: transcriptAccumulator)
    }

    func enqueueFinalTranslationRequests(
        provider: RealtimeTranslationProvider,
        sourceLanguage: SourceLanguageOption,
        source: Locale.Language?,
        targetLanguage: TargetLanguageOption
    ) {
        let requests = translationState.makeFinalTranslationRequests(
            provider: provider,
            sourceLanguage: sourceLanguage,
            source: source,
            targetLanguage: targetLanguage
        )
        guard !requests.isEmpty else { return }
        translationScheduler.enqueueFinal(requests)

        RealtimeLog.log(
            "tx",
            """
            enqueue final +\(requests.count) queued=\(translationScheduler.queuedFinal.count) \
            segs=\(translationState.sourceSegments.count) src=\(RealtimeLog.segments(requests.map(\.translationText)))
            """
        )
    }

    func schedulePartialTranslation(
        provider: RealtimeTranslationProvider,
        sourceLanguage: SourceLanguageOption,
        source: Locale.Language?,
        targetLanguage: TargetLanguageOption
    ) {
        guard let request = translationState.makePartialTranslationRequest(
            provider: provider,
            sourceLanguage: sourceLanguage,
            source: source,
            targetLanguage: targetLanguage
        ) else {
            if translationState.pendingSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cancelPartialTranslationWork()
                if !pendingTranslatedText.isEmpty {
                    syncTranslationStatePresentation()
                }
            }
            return
        }

        translationScheduler.submitPartial(request)
    }

    func applyFinalTranslationResult(
        _ result: ModelExecutionResult,
        request: RealtimeTextTranslationRequest
    ) {
        beginCaptionTrace("txf", "src=\(RealtimeLog.text(request.translationText))")
        defer { captionUpdateCause = "-" }
        guard requestMatchesCurrentConfiguration(request) else {
            RealtimeLog.warn(
                "tx",
                "final discarded reason=configChanged src=\(RealtimeLog.text(request.translationText))"
            )
            translationState.finishFinalTranslationRequest(request)
            syncTranslationStatePresentation()
            return
        }

        switch result.response {
        case let .success(text):
            let applied = translationState.applyFinalTranslationSuccess(result, request: request)
            #if os(iOS)
                if applied {
                    latency.noteTranslation(of: request)
                }
            #endif
            let segmentCount = translationState.sourceSegments.count
            let pairCount = translationState.sentencePairs.count
            let isStillDisplayed = translationState.sentencePairs.contains { $0.original == request.translationText }
            RealtimeLog.log(
                "tx",
                """
                final ok \(Int(result.duration * 1000))ms src=\(RealtimeLog.text(request.translationText)) \
                -> tr=\(RealtimeLog.text(text)) modelPairs=\(result.sentencePairs.count) applied=\(applied) \
                displayed=\(isStillDisplayed) pairs=\(pairCount)/\(segmentCount)
                """
            )
            if !isStillDisplayed {
                // The segment was revised while its translation was in flight; the caption keeps
                // the new text untranslated until the next request finishes.
                RealtimeLog.warn(
                    "align",
                    """
                    final result has no matching segment src=\(RealtimeLog.text(request.translationText)) \
                    segs=\(RealtimeLog.segments(translationState.sourceSegments))
                    """
                )
            }
            syncTranslationStatePresentation()
        case let .failure(error):
            let message = Self.translationErrorMessage(
                error,
                source: request.source,
                target: request.targetLanguage,
                provider: request.provider
            )
            RealtimeLog.warn("tx", "final failure src=\(RealtimeLog.text(request.translationText)) error=\(message)")
            translationState.finishFinalTranslationRequest(request)
            syncTranslationStatePresentation()
            handleErrorMessage(message)
        }
    }

    func applyPartialTranslationResult(
        _ result: ModelExecutionResult,
        request: RealtimeTextTranslationRequest
    ) {
        beginCaptionTrace("txp", "src=\(RealtimeLog.text(request.translationText))")
        defer { captionUpdateCause = "-" }
        guard requestMatchesCurrentConfiguration(request) else {
            RealtimeLog.warn(
                "tx",
                "partial discarded reason=configChanged src=\(RealtimeLog.text(request.translationText))"
            )
            return
        }

        switch result.response {
        case let .success(text):
            if translationState.applyPartialTranslationSuccess(result, request: request) {
                RealtimeLog.log(
                    "tx",
                    """
                    partial ok \(Int(result.duration * 1000))ms src=\(RealtimeLog.text(request.translationText)) \
                    -> tr=\(RealtimeLog.text(text))
                    """
                )
                syncTranslationStatePresentation()
                updateStatusAfterTranslationActivity()
            } else {
                RealtimeLog.log(
                    "tx",
                    """
                    partial stale \(Int(result.duration * 1000))ms src=\(RealtimeLog.text(request.translationText)) \
                    pendingNow=\(RealtimeLog.text(translationState.pendingSourceText))
                    """
                )
            }
        case let .failure(error):
            let message = Self.translationErrorMessage(
                error,
                source: request.source,
                target: request.targetLanguage,
                provider: request.provider
            )
            RealtimeLog.warn("tx", "partial failure src=\(RealtimeLog.text(request.translationText)) error=\(message)")
            handleErrorMessage(message)
        }
    }

    func syncTranslationStatePresentation() {
        assignIfChanged(&translationSourceText, translationState.translationSourceText)
        assignIfChanged(&pendingSourceText, translationState.pendingSourceText)
        assignIfChanged(&translatedText, translationState.translatedText)
        assignIfChanged(&sentencePairs, translationState.sentencePairs)
        assignIfChanged(&pendingTranslatedText, translationState.pendingTranslatedText)
        presentationSourceSegments = translationState.sourceSegments
        autosaveRealtimeHistoryIfNeeded()
        refreshCaptionLines(event: "syncTranslationStatePresentation")
    }

    func requestMatchesCurrentConfiguration(_ request: RealtimeTextTranslationRequest) -> Bool {
        request.provider == preferences.realtimeTranslationProvider &&
            request.sourceLanguage == preferences.realtimeSourceLanguage &&
            request.targetLanguage == preferences.realtimeTargetLanguage
    }

    func updateStatusAfterTranslationActivity() {
        let hasTranslationWork = translationScheduler.hasWork
        statusText = hasTranslationWork
            ? String(localized: "Translating")
            :
            (
                isRunning ?
                    (isPaused ? String(localized: "Paused") : String(localized: "Listening to \(inputSource.title)")) :
                    String(localized: "Stopped")
            )
    }

    func cancelTranslationWork() {
        if translationScheduler.hasWork {
            RealtimeLog.log(
                "tx",
                """
                cancel finalTask=\(translationScheduler.finalTask != nil) \
                partialTask=\(translationScheduler.partialTask != nil) \
                queuedFinal=\(translationScheduler.queuedFinal.count) \
                latestPartial=\(translationScheduler.latestPartial != nil)
                """
            )
        }
        translationScheduler.cancelAll()
        translationState.cancelQueuedFinalTranslationRequests()
    }

    func cancelPartialTranslationWork() {
        translationScheduler.cancelPartial()
    }
}
