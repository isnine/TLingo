//
//  HomeViewModel+Execution.swift
//  ShareCore
//

import Combine
import Foundation
import os
import SwiftUI
import Translation
#if canImport(UIKit)
    import UIKit
#endif
#if canImport(AppKit)
    import AppKit
#endif

private let logger = os.Logger(category: "HomeViewModel")

@MainActor
extension HomeViewModel {
    /// If user chose source==target (or auto-detected source matches target), Apple Translate
    /// physically can't translate — return a localized error result instead of calling the API.
    func sameSourceAndTargetResult(
        sourceCode: String?,
        target: TargetLanguageOption,
        modelID: String = ModelConfig.appleTranslateID
    ) -> ModelExecutionResult? {
        let targetCode = target == .appLanguage ? TargetLanguageOption.appLanguageIdentifier : target.rawValue
        guard let sourceCode,
              SourceLanguageDetector.languagesAreSame(sourceCode, targetCode)
        else {
            return nil
        }
        logger.error("\(modelID, privacy: .public): source==target (\(sourceCode, privacy: .public)), short-circuiting")
        return ModelExecutionResult(
            modelID: modelID,
            duration: 0,
            response: .failure(LocalProviderError.sameSourceAndTarget(
                language: target.englishName,
                languagePair: AppleTranslationErrorFormatter.languagePairDescription(sourceCode: sourceCode, target: target)
            ))
        )
    }

    func isRunStillValid(_ context: RequestContext, runID: String, runToken: UUID) -> Bool {
        requestGenerationTracker.accepts(
            generation: context.generation,
            runID: runID,
            token: runToken
        )
    }

    func executeRequest(
        context: RequestContext,
        models: [ModelConfig],
        runTokens: [String: UUID],
        taskOwner: RequestTaskOwner
    ) async {
        defer {
            finishRequestTask(taskOwner, context: context)
        }
        guard !Task.isCancelled else { return }

        if !context.images.isEmpty, !context.action.allowsImageInput {
            for model in models {
                guard let token = runTokens[model.id] else { continue }
                let result = ModelExecutionResult(
                    modelID: model.id, duration: 0, response: .failure(LLMServiceError.imageTranslationDisabled)
                )
                apply(result: result, context: context, runToken: token, allowDiff: false)
            }
            return
        }

        // Separate direct translation services from cloud LLM models.
        let cloudModels = models.filter { !$0.isDirectTranslation }
        let hasAppleTranslate = models.contains { $0.id == ModelConfig.appleTranslateID }
        let microsoftModels = models.filter { $0.id == ModelConfig.microsoftTranslateID }
        logger
            .debug(
                "executeRequest: \(models.count, privacy: .public) models, apple=\(hasAppleTranslate, privacy: .public)"
            )

        await withTaskGroup(of: Void.self) { group in
            if hasAppleTranslate, runTokens[ModelConfig.appleTranslateID] != nil {
                group.addTask { @MainActor [weak self] in
                    await self?.runAppleTranslate(context: context, runTokens: runTokens)
                }
            }
            for model in microsoftModels {
                group.addTask { @MainActor [weak self] in
                    await self?.runMicrosoftTranslate(model: model, context: context, runTokens: runTokens)
                }
            }
            if !cloudModels.isEmpty {
                group.addTask { @MainActor [weak self] in
                    await self?.runCloudModels(cloudModels, context: context, runTokens: runTokens)
                }
            }
        }
    }

    func clearPendingAppleTranslate() {
        appleTranslateWatchdogTask?.cancel()
        appleTranslateWatchdogTask = nil
        pendingAppleTranslateText = nil
        pendingAppleTranslateAction = nil
        pendingAppleTranslateRequestID = nil
        pendingAppleTranslateResolvedTarget = nil
        pendingAppleTranslateContext = nil
        pendingAppleTranslateRunToken = nil
        appleTranslateSourceLanguage = nil
        appleTranslateTargetLanguage = nil
    }

    func applyDirectFailure(
        _ error: LocalProviderError,
        modelID: String = ModelConfig.appleTranslateID,
        duration: TimeInterval = 0,
        context: RequestContext,
        runToken: UUID
    ) {
        let result = ModelExecutionResult(modelID: modelID, duration: duration, response: .failure(error))
        apply(result: result, context: context, runToken: runToken, allowDiff: false)
    }

    /// Translates with the installed language packs (no SwiftUI session) and records the result.
    func translateWithInstalledPack(
        context: RequestContext,
        source: Locale.Language?,
        target: Locale.Language,
        runToken: UUID
    ) async throws {
        let service = AppleTranslationService.shared
        let result: ModelExecutionResult = if context.action.outputType == .sentencePairs {
            try await service.translateSentencesWithInstalledLanguages(
                text: context.text, source: source, target: target
            )
        } else {
            try await service.translateWithInstalledLanguages(
                text: context.text, source: source, target: target
            )
        }
        guard isRunStillValid(context, runID: result.modelID, runToken: runToken) else { return }
        apply(result: result, context: context, runToken: runToken, allowDiff: false)
        saveHistoryIfSuccessful(result, context: context, runToken: runToken)
    }

    func failAppleTranslate(
        _ error: Error,
        label: String,
        context: RequestContext,
        source: Locale.Language?,
        runToken: UUID
    ) {
        let resolvedTarget = context.languages.target
        logger
            .error(
                "\(label, privacy: .public) failed: \(String(describing: error), privacy: .public), source=\(source?.minimalIdentifier ?? "auto", privacy: .public), target=\(resolvedTarget.localeLanguage.minimalIdentifier, privacy: .public)"
            )
        guard isRunStillValid(context, runID: ModelConfig.appleTranslateID, runToken: runToken) else { return }
        applyDirectFailure(
            .translationFailed(AppleTranslationErrorFormatter.describe(error, source: source, target: resolvedTarget)),
            context: context,
            runToken: runToken
        )
    }

    func runAppleTranslate(context: RequestContext, runTokens: [String: UUID]) async {
        guard let runToken = runTokens[ModelConfig.appleTranslateID] else { return }
        let action = context.action
        let resolved = context.languages
        let resolvedTarget = resolved.target
        let allowsDownloadPrompt = allowsAppleTranslateDownloadPrompt
        allowsAppleTranslateDownloadPrompt = false
        appleTranslateNeedsLanguageDownload = false

        guard action.supportsAppleTranslate else {
            // Unsupported action — show inline error immediately.
            logger.error("Apple Translate: action '\(action.logName, privacy: .public)' does not support Apple Translate")
            applyDirectFailure(.unsupportedAction, context: context, runToken: runToken)
            return
        }
        if let shortCircuit = sameSourceAndTargetResult(sourceCode: resolved.sourceCode, target: resolvedTarget) {
            apply(result: shortCircuit, context: context, runToken: runToken, allowDiff: false)
            return
        }

        let sourceLocale: Locale.Language? = resolved.sourceCode.map { Locale.Language(identifier: $0) }
        let targetLocale = resolvedTarget.localeLanguage

        guard supportsAppleTranslate else {
            // Non-SwiftUI context (e.g. extension): use TranslationSession(installedSource:target:)
            // directly. Only works if language packs are already installed.
            do {
                try await translateWithInstalledPack(
                    context: context, source: sourceLocale, target: targetLocale, runToken: runToken
                )
            } catch {
                failAppleTranslate(
                    error,
                    label: "Apple Translate (non-SwiftUI path)",
                    context: context,
                    source: sourceLocale,
                    runToken: runToken
                )
            }
            return
        }

        // SwiftUI context: prefer the direct TranslationSession(installedSource:target:) path when the
        // language pack is already installed (or auto-source with supported target); fall back to
        // .translationTask() only for a download.
        do {
            let status = try await AppleTranslationService.shared.languageAvailabilityStatus(
                source: sourceLocale, target: targetLocale
            )
            guard !Task.isCancelled,
                  isRunStillValid(context, runID: ModelConfig.appleTranslateID, runToken: runToken)
            else { return }
            if status == .installed || (sourceLocale == nil && status == .supported) {
                // Language pack already on device (or auto-detected source with supported target) — skip SwiftUI bridge.
                do {
                    try await translateWithInstalledPack(
                        context: context, source: sourceLocale, target: targetLocale, runToken: runToken
                    )
                } catch TranslationError.notInstalled where sourceLocale == nil {
                    guard !Task.isCancelled,
                          isRunStillValid(context, runID: ModelConfig.appleTranslateID, runToken: runToken)
                    else { return }
                    if !allowsDownloadPrompt {
                        markAppleTranslateNeedsDownload(
                            source: sourceLocale, target: resolvedTarget, context: context, runToken: runToken
                        )
                    } else {
                        requestAppleTranslationDownload(
                            context: context, source: sourceLocale, status: status, runToken: runToken
                        )
                    }
                }
            } else if status == .supported, !allowsDownloadPrompt {
                markAppleTranslateNeedsDownload(
                    source: sourceLocale, target: resolvedTarget, context: context, runToken: runToken
                )
            } else if status == .unsupported {
                // No download can fix this; .translationTask would only wait out the watchdog.
                applyDirectFailure(
                    .unsupportedLanguage(
                        AppleTranslationErrorFormatter.withLanguagePair(
                            String(localized: "Apple Translate does not support the selected language pair."),
                            source: sourceLocale,
                            target: resolvedTarget
                        )
                    ),
                    context: context,
                    runToken: runToken
                )
            } else {
                requestAppleTranslationDownload(
                    context: context,
                    source: sourceLocale,
                    status: status,
                    runToken: runToken
                )
            }
        } catch {
            failAppleTranslate(
                error,
                label: "Apple Translate",
                context: context,
                source: sourceLocale,
                runToken: runToken
            )
        }
    }

    func markAppleTranslateNeedsDownload(
        source sourceLocale: Locale.Language?,
        target resolvedTarget: TargetLanguageOption,
        context: RequestContext,
        runToken: UUID
    ) {
        // Ask in the result card before the system download sheet appears.
        appleTranslateNeedsLanguageDownload = true
        applyDirectFailure(
            .translationFailed(
                AppleTranslationErrorFormatter.withLanguagePair(
                    String(localized: "Apple Translate needs to download this language pair before translating."),
                    source: sourceLocale,
                    target: resolvedTarget
                )
            ),
            context: context,
            runToken: runToken
        )
    }

    /// Language pack not installed: hand off to `.translationTask()` (which shows the download UI)
    /// and fail the run if it never responds.
    func requestAppleTranslationDownload(
        context: RequestContext,
        source sourceLocale: Locale.Language?,
        status: LanguageAvailability.Status,
        runToken: UUID
    ) {
        let resolvedTarget = context.languages.target
        pendingAppleTranslateText = context.text
        pendingAppleTranslateAction = context.action
        pendingAppleTranslateRequestID = context.historyRequestID
        pendingAppleTranslateResolvedTarget = resolvedTarget
        pendingAppleTranslateContext = context
        pendingAppleTranslateRunToken = runToken
        appleTranslateSourceLanguage = sourceLocale
        appleTranslateTargetLanguage = resolvedTarget
        logger
            .debug(
                "Apple Translate: published target=\(resolvedTarget.englishName, privacy: .public), starting \(AppleTranslationService.operationTimeoutSeconds, privacy: .public)s timeout watchdog"
            )
        appleTranslationRequestHandler?(sourceLocale, resolvedTarget)

        appleTranslateWatchdogTask?.cancel()
        appleTranslateWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AppleTranslationService.operationTimeoutSeconds))
            guard let self,
                  !Task.isCancelled,
                  self.pendingAppleTranslateContext?.generation == context.generation,
                  self.pendingAppleTranslateRunToken == runToken
            else { return }
            logger
                .error(
                    "Apple Translate watchdog fired — .translationTask() did not respond in \(AppleTranslationService.operationTimeoutSeconds, privacy: .public)s, source=\(sourceLocale?.minimalIdentifier ?? "auto", privacy: .public), target=\(resolvedTarget.rawValue, privacy: .public), status=\(String(describing: status), privacy: .public)"
                )
            self.clearPendingAppleTranslate()
            guard self.isRunStillValid(context, runID: ModelConfig.appleTranslateID, runToken: runToken) else { return }
            self.applyDirectFailure(
                .translationFailed(
                    AppleTranslationErrorFormatter.withLanguagePair(
                        String(
                            localized: """
                            Apple Translate timed out after \(AppleTranslationService.operationTimeoutSeconds) seconds. \
                            Language pack may not be available.
                            """
                        ),
                        source: sourceLocale,
                        target: resolvedTarget
                    )
                ),
                duration: TimeInterval(AppleTranslationService.operationTimeoutSeconds),
                context: context,
                runToken: runToken
            )
        }
    }

    func runMicrosoftTranslate(model: ModelConfig, context: RequestContext, runTokens: [String: UUID]) async {
        guard let runToken = runTokens[model.id] else { return }
        let resolved = context.languages
        let resolvedTarget = resolved.target
        guard context.action.supportsAppleTranslate else {
            applyDirectFailure(.unsupportedAction, modelID: model.id, context: context, runToken: runToken)
            return
        }
        if let shortCircuit = sameSourceAndTargetResult(
            sourceCode: resolved.sourceCode,
            target: resolvedTarget,
            modelID: model.id
        ) {
            apply(result: shortCircuit, context: context, runToken: runToken, allowDiff: false)
            return
        }
        guard let targetCode = MicrosoftTranslateService.translatorCode(for: resolvedTarget.rawValue) else {
            applyDirectFailure(
                .unsupportedLanguage(
                    AppleTranslationErrorFormatter.withLanguagePair(
                        String(localized: "Microsoft Translate does not support the selected language."),
                        sourceCode: resolved.sourceCode,
                        target: resolvedTarget
                    )
                ),
                modelID: model.id,
                context: context,
                runToken: runToken
            )
            return
        }
        // An unsupported source is left to Microsoft's own detection.
        let sourceCode: String? = resolved.sourceCode.flatMap(MicrosoftTranslateService.translatorCode(for:))
        let timingTrace = modelRuns.first { $0.id == model.id }?.timingTrace
        let coalescer = makeStreamingCoalescers([model], context: context, runTokens: runTokens)[model.id]
        defer { coalescer?.cancel() }
        let result = await MicrosoftTranslateService.shared.translate(
            text: context.text, sourceCode: sourceCode, targetCode: targetCode, timingTrace: timingTrace,
            partialHandler: { coalescer?.append(.text($0)) }
        )
        guard !Task.isCancelled,
              isRunStillValid(context, runID: result.modelID, runToken: runToken)
        else { return }
        finishStreamingRun(result, coalescer: coalescer, context: context, runToken: runToken)
        saveHistoryIfSuccessful(result, context: context, runToken: runToken)
    }

    func makeStreamingCoalescers(
        _ cloudModels: [ModelConfig],
        context: RequestContext,
        runTokens: [String: UUID]
    ) -> [String: StreamingUpdateCoalescer] {
        let streamSources = Dictionary(uniqueKeysWithValues: modelRuns.map { ($0.id, $0.markdownStreamSource) })
        let streamPreviews = Dictionary(uniqueKeysWithValues: modelRuns.map { ($0.id, $0.streamPreview) })
        return Dictionary(uniqueKeysWithValues: cloudModels.map { model in
            let modelID = model.id
            let streamSource = streamSources[modelID]
            let streamPreview = streamPreviews[modelID]
            let runToken = runTokens[modelID]
            return (modelID, StreamingUpdateCoalescer { [weak self] update in
                switch update {
                case let .text(text):
                    streamSource?.yield(text)
                    let preview = MarkdownPreviewText.plainStreamingPreview(from: text)
                    Task { @MainActor [weak self] in
                        guard let self, let token = runToken,
                              self.isRunStillValid(context, runID: modelID, runToken: token),
                              let index = self.modelRuns.firstIndex(where: { $0.id == modelID })
                        else { return }
                        streamPreview?.update(preview)
                        switch self.modelRuns[index].status {
                        case .idle, .running:
                            let now = Date()
                            var run = self.modelRuns[index]
                            run.timingTrace?.mark(.firstUIUpdate)
                            run.firstOutputAt = run.firstOutputAt ?? now
                            run.status = .streaming(text: text, start: run.startDate ?? now)
                            self.modelRuns[index] = run
                        case .streaming, .streamingSentencePairs, .success, .failure:
                            break
                        }
                    }
                case let .sentencePairs(pairs):
                    Task { @MainActor [weak self] in
                        guard let self, let token = runToken,
                              self.isRunStillValid(context, runID: modelID, runToken: token),
                              let index = self.modelRuns.firstIndex(where: { $0.id == modelID })
                        else { return }
                        var run = self.modelRuns[index]
                        switch run.status {
                        case .success, .failure: return
                        case .idle, .running, .streaming, .streamingSentencePairs: break
                        }
                        let now = Date()
                        run.timingTrace?.mark(.firstUIUpdate)
                        run.firstOutputAt = run.firstOutputAt ?? now
                        run.status = .streamingSentencePairs(pairs: pairs, start: run.startDate ?? now)
                        self.modelRuns[index] = run
                    }
                }
            })
        })
    }

    func finishStreamingRun(
        _ result: ModelExecutionResult,
        coalescer: StreamingUpdateCoalescer?,
        context: RequestContext,
        runToken: UUID
    ) {
        coalescer?.cancel()
        modelRuns.first { $0.id == result.modelID }?.markdownStreamSource.finish()
        apply(result: result, context: context, runToken: runToken, allowDiff: context.showsDiff)
    }

    /// Runs cloud LLM models through `LLMService`, streaming partial output into their runs.
    func runCloudModels(
        _ cloudModels: [ModelConfig],
        context: RequestContext,
        runTokens: [String: UUID]
    ) async {
        let text = context.text
        let action = context.action
        let resolved = context.languages
        let coalescers = makeStreamingCoalescers(cloudModels, context: context, runTokens: runTokens)
        defer { coalescers.values.forEach { $0.cancel() } }

        _ = await llmService.perform(
            text: text,
            with: action,
            models: cloudModels,
            images: context.images,
            targetLanguageDescriptor: resolved.targetLanguageDescriptor,
            sourceLanguageDescriptor: resolved.sourceLanguageDescriptor,
            onboardingTrial: onboardingTrialModels.contains(where: \.isPremium),
            refreshEntitlement: context.refreshEntitlement,
            cachedIsPremium: context.cachedIsPremium,
            cachedUsageSubject: context.usageSubject,
            timingTraces: Dictionary(uniqueKeysWithValues: modelRuns.compactMap { run in
                run.timingTrace.map { (run.id, $0) }
            }),
            partialHandler: { modelID, update in
                coalescers[modelID]?.append(update)
            },
            completionHandler: { [weak self] result in
                guard let self,
                      let runToken = runTokens[result.modelID],
                      self.isRunStillValid(context, runID: result.modelID, runToken: runToken)
                else { return }
                self.finishStreamingRun(
                    result,
                    coalescer: coalescers[result.modelID],
                    context: context,
                    runToken: runToken
                )
                self.saveHistoryIfSuccessful(result, context: context, runToken: runToken)
            }
        )
    }

    func recordTranslationOutcomeIfReady(for generation: UUID) {
        guard lastRecordedOutcomeGeneration != generation,
              activeRequestContext?.generation == generation,
              !modelRuns.isEmpty
        else { return }

        var hasSuccess = false
        var hasFailure = false
        for run in modelRuns {
            switch run.status {
            case .success:
                hasSuccess = true
            case .failure:
                hasFailure = true
            case .idle, .running, .streaming, .streamingSentencePairs:
                return
            }
        }

        lastRecordedOutcomeGeneration = generation
        let shouldRequestReview = preferences.recordTranslationOutcomeForReview(succeeded: !hasFailure)
        if hasSuccess {
            successfulTranslationCount += 1
            if shouldRequestReview {
                // Skip the custom prompt so two review surfaces never stack.
                preferences.markSatisfactionPromptResponded()
                requestSystemReview = true
            } else if preferences.shouldShowSatisfactionPrompt {
                showSatisfactionPrompt = true
            }
        }
    }

    var conversationModels: [ModelConfig] {
        ModelConfig.appleIntelligenceModels.filter {
            FoundationModelService.availability(for: $0).isAvailable
        } + models
    }

    func finishRequestTask(_ owner: RequestTaskOwner, context: RequestContext) {
        let generationMatches = activeRequestContext?.generation == context.generation
        let retryMatches: Bool = if case let .retry(runID, runToken) = owner {
            requestGenerationTracker.accepts(
                generation: context.generation,
                runID: runID,
                token: runToken
            )
        } else {
            false
        }

        switch Self.taskCleanup(
            for: owner,
            generationMatches: generationMatches,
            retryMatches: retryMatches
        ) {
        case .none:
            break
        case .primary:
            currentRequestTask = nil
        case let .retry(runID):
            perRunTasks[runID] = nil
        }
    }

    public func cancelActiveRequest(clearResults: Bool, resetsLanguages: Bool = true) {
        currentRequestTask?.cancel()
        currentRequestTask = nil
        evaluationTask?.cancel()
        evaluationTask = nil
        lastEvaluatedSignature = nil
        perRunTasks.values.forEach { $0.cancel() }
        perRunTasks.removeAll()
        activeRequestContext = nil
        requestGenerationTracker.cancel()
        clearPendingAppleTranslate()
        if resetsLanguages {
            setDetectedSourceLanguage(nil, reason: "Active request cancelled")
        }
        if clearResults {
            if !modelRuns.isEmpty {
                modelRuns = []
            }
            if resetsLanguages {
                setTargetLanguageOverride(nil, reason: "Active request cancelled and results cleared")
                sourceLanguageOverride = nil
                currentTextTarget = nil
            }
        }
    }

    // MARK: - Apple Translation Execution

    /// Called from HomeView's `.translationTask()` callback once a TranslationSession is available.
    public func executeAppleTranslation(session: TranslationSession) async {
        logger
            .debug(
                "executeAppleTranslation: hasText=\(self.pendingAppleTranslateText != nil, privacy: .public), hasAction=\(self.pendingAppleTranslateAction != nil, privacy: .public)"
            )
        guard let text = pendingAppleTranslateText,
              let action = pendingAppleTranslateAction,
              let context = pendingAppleTranslateContext,
              let runToken = pendingAppleTranslateRunToken
        else {
            logger
                .error(
                    "executeAppleTranslation: missing pending state, aborting (text=\(self.pendingAppleTranslateText != nil, privacy: .public), action=\(self.pendingAppleTranslateAction != nil, privacy: .public), requestID=\(self.pendingAppleTranslateRequestID != nil, privacy: .public))"
                )
            return
        }

        // Clear pending state.
        let resolvedTarget = pendingAppleTranslateResolvedTarget ?? preferences.targetLanguage
        let sourceLocale = appleTranslateSourceLanguage
        clearPendingAppleTranslate()

        // The session is only valid inside the `.translationTask` closure, so run inline.
        do {
            let result: ModelExecutionResult = if action.outputType == .sentencePairs {
                try await AppleTranslationService.shared.translateSentences(
                    text: text, using: session
                )
            } else {
                try await AppleTranslationService.shared.translate(
                    text: text, using: session
                )
            }
            guard isRunStillValid(
                context,
                runID: result.modelID,
                runToken: runToken
            ) else { return }
            apply(result: result, context: context, runToken: runToken, allowDiff: false)
            saveHistoryIfSuccessful(result, context: context, runToken: runToken)
        } catch {
            logger.error("executeAppleTranslation failed: \(String(describing: error), privacy: .public)")
            guard isRunStillValid(
                context,
                runID: ModelConfig.appleTranslateID,
                runToken: runToken
            ) else { return }
            let message = AppleTranslationErrorFormatter.describe(error, source: sourceLocale, target: resolvedTarget)
            applyDirectFailure(.translationFailed(message), context: context, runToken: runToken)
        }
    }

    func saveHistoryIfSuccessful(
        _ result: ModelExecutionResult,
        context: RequestContext,
        runToken: UUID
    ) {
        guard onboardingTrialModels.isEmpty,
              isRunStillValid(context, runID: result.modelID, runToken: runToken),
              case let .success(message) = result.response,
              let run = modelRuns.first(where: { $0.id == result.modelID })
        else {
            return
        }

        TranslationHistoryService.shared.save(
            requestID: context.historyRequestID,
            sourceText: context.text,
            resultText: message,
            actionName: context.action.name,
            targetLanguage: context.languages.target.englishName,
            modelID: result.modelID,
            modelDisplayName: run.modelDisplayName,
            duration: result.duration
        )
    }

    func apply(
        result: ModelExecutionResult,
        context: RequestContext,
        runToken: UUID,
        allowDiff: Bool
    ) {
        guard isRunStillValid(context, runID: result.modelID, runToken: runToken),
              let index = modelRuns.firstIndex(where: { $0.id == result.modelID })
        else {
            return
        }

        let latencyBreakdown: ModelRunViewState.LatencyBreakdown?
        if let upstream = result.upstreamTTFB, let clientAzure = result.clientToAzureLatency {
            latencyBreakdown = .init(upstreamTTFB: upstream, clientToAzure: clientAzure, networkMetrics: result.networkMetrics)
        } else {
            latencyBreakdown = nil
        }

        switch result.response {
        case let .success(message):
            var run = modelRuns[index]
            run.firstOutputAt = run.firstOutputAt ?? Date()
            let diffTarget = result.diffSource ?? message
            run.status = .success(ModelRunViewState.SuccessResult(
                text: message,
                copyText: diffTarget,
                duration: result.duration,
                diff: nil,
                supplementalTexts: result.supplementalTexts,
                sentencePairs: result.sentencePairs,
                latencyBreakdown: latencyBreakdown,
                suggestedActions: result.suggestedActions,
                providerDisplayName: result.providerDisplayName
            ))
            modelRuns[index] = run
            run.timingTrace?.mark(.resultApplied)
            if allowDiff, context.text != diffTarget {
                Task { [weak self] in
                    let diff = await Task.detached(priority: .userInitiated) {
                        TextDiffBuilder.build(original: context.text, revised: diffTarget)
                    }.value
                    guard let self,
                          self.isRunStillValid(
                              context,
                              runID: result.modelID,
                              runToken: runToken
                          ),
                          let currentIndex = self.modelRuns.firstIndex(where: { $0.id == result.modelID }),
                          case var .success(existing) = self.modelRuns[currentIndex].status,
                          existing.text == message
                    else { return }
                    existing.diff = diff
                    self.modelRuns[currentIndex].status = .success(existing)
                    self.modelRuns[currentIndex].timingTrace?.mark(.diffComputed)
                }
            }

        case let .failure(error):
            let isUnsupported = if case .unsupportedLanguage = error as? LocalProviderError {
                true
            } else {
                false
            }
            modelRuns[index].status = .failure(
                message: error.localizedDescription,
                duration: result.duration,
                responseBody: (error as? HTTPStatusError)?.body,
                isUnsupported: isUnsupported
            )
            modelRuns[index].timingTrace?.mark(.resultApplied)
            let failedRun = modelRuns.remove(at: index)
            modelRuns.append(failedRun)
        }

        recordTranslationOutcomeIfReady(for: context.generation)
        evaluateTranslationResultsIfReady(for: context)
    }

    func evaluateTranslationResultsIfReady(for context: RequestContext) {
        guard activeRequestContext?.generation == context.generation,
              premiumAccess() || Self.isSnapshotMode,
              context.action.category == .translation,
              !context.isWordLookup,
              let collected = collectEvaluationCandidates()
        else { return }
        let candidates = collected.candidates
        let hasPendingRuns = collected.hasPendingRuns

        let sourceText = context.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLanguage = context.languages.targetLanguageDescriptor
        guard !sourceText.isEmpty, sourceText.count <= 50000, !targetLanguage.isEmpty else { return }

        let signature = ([context.generation.uuidString] + candidates
            .sorted { $0.id < $1.id }
            .map { "\($0.id)=\($0.text)" })
            .joined(separator: "\u{1F}")
        guard lastEvaluatedSignature != signature else { return }
        lastEvaluatedSignature = signature

        let sourceDescriptor = context.languages.sourceLanguageDescriptor
        let sourceLanguage = sourceDescriptor.isEmpty ? nil : sourceDescriptor
        let evaluator = translationEvaluator
        let debounceDuration = hasPendingRuns ? evaluationDebounceDuration : .zero

        evaluationTask?.cancel()
        evaluationTask = Task { @MainActor [weak self] in
            do {
                if debounceDuration > .zero {
                    try await Task.sleep(for: debounceDuration)
                }
                let response = try await evaluator(sourceText, sourceLanguage, targetLanguage, candidates)
                self?.applyEvaluationResponse(response, for: context, signature: signature, candidates: candidates)
            } catch is CancellationError {
                return
            } catch {
                logger.error("Translation evaluation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func collectEvaluationCandidates() -> (candidates: [TranslationEvaluationCandidate], hasPendingRuns: Bool)? {
        var candidates: [TranslationEvaluationCandidate] = []
        var hasPendingRuns = false
        for run in modelRuns {
            switch run.status {
            case let .success(result):
                let trimmed = result.copyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if candidates.count < 12, !trimmed.isEmpty {
                    candidates.append(TranslationEvaluationCandidate(id: run.id, text: trimmed))
                }
            case .failure:
                break
            case .idle, .running, .streaming, .streamingSentencePairs:
                hasPendingRuns = true
            }
        }
        guard candidates.count >= 2, Set(candidates.map(\.text)).count >= 2 else { return nil }
        return (candidates, hasPendingRuns)
    }

    private func applyEvaluationResponse(
        _ response: TranslationEvaluationResponse,
        for context: RequestContext,
        signature: String,
        candidates: [TranslationEvaluationCandidate]
    ) {
        guard !Task.isCancelled,
              activeRequestContext?.generation == context.generation,
              lastEvaluatedSignature == signature
        else { return }

        let candidateIDs = Set(candidates.map(\.id))
        guard response.results.count == candidateIDs.count,
              response.recommendedId.map(candidateIDs.contains) ?? true
        else { return }

        var byID: [String: TranslationCandidateEvaluation] = [:]
        for item in response.results {
            guard candidateIDs.contains(item.id), byID.updateValue(item, forKey: item.id) == nil else { return }
        }
        let comparedCount = candidates.count
        for index in modelRuns.indices {
            let runID = modelRuns[index].id
            guard let item = byID[runID] else {
                modelRuns[index].evaluation = nil
                continue
            }
            let others = response.results.filter { $0.id != item.id }
            let runnerUpChoiceProbability = others.map(\.choiceProbability).max() ?? 0
            let choiceMargin = max(0, item.choiceProbability - runnerUpChoiceProbability)
            let allOthersDefective = !others.isEmpty && others.allSatisfy(\.isDefective)
            modelRuns[index].evaluation = ModelRunEvaluation(
                isRecommended: response.recommendedId == item.id,
                isDefective: item.isDefective,
                score: item.score,
                accuracy: item.accuracy,
                naturalness: item.naturalness,
                choiceProbability: item.choiceProbability,
                defectProbability: item.defectProbability,
                confidence: response.confidence,
                choiceMargin: choiceMargin,
                comparedCount: comparedCount,
                allOthersDefective: allOthersDefective
            )
        }
        let topScore = response.results.first?.score ?? 0
        logger.info(
            "Translation evaluation applied: candidates=\(candidates.count, privacy: .public), recommended=\(response.recommendedId ?? "none", privacy: .public), topScore=\(topScore, privacy: .public)"
        )
    }

    func refreshActions() {
        actions = allActions
        logger.debug("refreshActions() — \(self.allActions.count, privacy: .public) total")

        if !allActions.contains(where: { $0.id == selectedActionID }) {
            selectedActionID = allActions.first?.id
        }
    }
}
