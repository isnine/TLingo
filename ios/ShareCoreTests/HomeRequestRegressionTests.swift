import Foundation
import os
@testable import ShareCore
import Testing

@MainActor
struct HomeRequestRegressionTests {
    @Test("Suggested languages apply to the current text without changing preferences")
    func suggestedLanguagesAreScopedToCurrentText() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setSourceLanguage(.auto)
        harness.preferences.setTargetLanguage(.appLanguage)
        let model = harness.makeModel(models: [])
        model.inputText = "这个请求失败了，The request timed out after the server disconnected."
        model.refreshLanguagePreview()
        model.selectSuggestedSource(.english)
        #expect(model.detectedSourceLanguage == .english)
        #expect(harness.preferences.sourceLanguage == .auto)
        model.selectAlternativeTarget(.english)
        #expect(model.resolvedTargetLanguage == .english)
        #expect(harness.preferences.targetLanguage == .appLanguage)
        #expect(model.consumeResolvedTarget(for: model.inputText).target == .english)
        #expect(model.consumeResolvedTarget(for: model.inputText).target == .english)
        model.inputText = ""
        model.refreshLanguagePreview()
        #expect(model.currentTextTarget == nil)
        #expect(model.sourceLanguageOverride == nil)
    }

    @Test("Apple Chinese script conversion completes and retries without a session or download", arguments: [false, true])
    func appleScriptConversionUsesLocalPath(supportsAppleTranslate: Bool) async throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setHasAcceptedDataSharing(true)
        harness.preferences.setEnabledModelIDs([ModelConfig.appleTranslateID])
        harness.preferences.setSourceLanguage(.auto)
        harness.preferences.setTargetLanguage(.simplifiedChinese)
        let model = harness.makeModel(models: [], supportsAppleTranslate: supportsAppleTranslate)
        model.appleTranslationRequestHandler = { _, _ in
            Issue.record("Local conversion must not request a TranslationSession")
        }
        model.inputText = "為什麼我是好的\n為什麼在大陸都是好的.."
        model.performSelectedAction(refreshEntitlement: false)

        for isRetry in [false, true] {
            if isRetry {
                model.retryRun(runID: ModelConfig.appleTranslateID)
            }
            for _ in 0 ..< 100 {
                if model.modelRuns.first?.isRunning == false {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let run = try #require(model.modelRuns.first)
            guard case let .success(result) = run.status else {
                Issue.record("Expected a successful local conversion, got \(run.status)")
                return
            }
            #expect(result.text == "为什么我是好的\n为什么在大陆都是好的..")
            #expect(run.modelDisplayName == String(localized: "Local Chinese script conversion"))
            #expect(model.appleTranslateNeedsLanguageDownload == false)
        }
    }

    @Test("Trial setup failures deliver one terminal result per model")
    func trialSetupFailuresAreTerminal() async {
        let session = URLSession(configuration: CoreBlockedURLProtocol.configuration)
        defer { session.invalidateAndCancel() }
        let service = LLMService(urlSession: session, trialDeviceID: { _ in
            throw LLMServiceError.trialUnavailable
        })
        let models = [
            ModelConfig(id: "trial-a", displayName: "A", isPremium: true),
            ModelConfig(id: "trial-b", displayName: "B", isPremium: true),
        ]
        var completed: [ModelExecutionResult] = []
        let results = await service.perform(
            text: "Check this sentence.",
            with: ActionConfig(name: "Check", prompt: "{{text}}"),
            models: models,
            targetLanguageDescriptor: "English",
            onboardingTrial: true,
            refreshEntitlement: false,
            cachedIsPremium: false,
            completionHandler: { completed.append($0) }
        )
        for ids in [results.map(\.modelID), completed.map(\.modelID)] {
            #expect(ids.count == models.count && Set(ids) == Set(models.map(\.id)))
        }
        for result in results {
            guard case let .failure(error) = result.response else {
                Issue.record("Trial setup unexpectedly succeeded")
                continue
            }
            guard case .trialUnavailable = error as? LLMServiceError else {
                Issue.record("Expected the original trial registration error, got \(error)")
                continue
            }
        }
    }

    @Test("Cancelled trial setup does not publish a failure")
    func cancelledTrialSetupStaysSilent() async {
        let session = URLSession(configuration: CoreBlockedURLProtocol.configuration)
        defer { session.invalidateAndCancel() }
        let service = LLMService(urlSession: session, trialDeviceID: { _ in throw CancellationError() })
        let results = await service.perform(
            text: "Hello", with: ActionConfig(name: "Check", prompt: "{{text}}"),
            models: [.init(id: "trial", displayName: "Trial", isPremium: true)],
            targetLanguageDescriptor: "English", onboardingTrial: true,
            completionHandler: { _ in Issue.record("Cancellation published a completion") }
        )
        #expect(results.isEmpty)
    }

    @Test("Extension chat skips enabled direct translators")
    func contextChatUsesChatModel() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        let cloud = ModelConfig(id: "chat", displayName: "Chat", isDefault: true)
        harness.preferences.setEnabledModelIDs([ModelConfig.microsoftTranslateID, cloud.id])
        let model = harness.makeModel(models: [cloud])
        let conversation = try #require(model.createContextConversation(contextText: "Selected text"))
        #expect(conversation.model.id == cloud.id)
        #expect(conversation.availableModels.allSatisfy { $0.isDirectTranslation == false })
        #expect(conversation.messages.first?.content.contains("Selected text") == true)
    }

    @Test("Extension chat without an enabled AI model reports failure instead of opening a direct model")
    func contextChatWithoutAIReportsFailure() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setEnabledModelIDs([ModelConfig.microsoftTranslateID])
        let model = harness.makeModel(models: [])
        #expect(model.createContextConversation(contextText: "Selected text") == nil)
        #expect(model.modelRuns.contains { run in
            if case .failure = run.status {
                true
            } else {
                false
            }
        })
    }

    @Test("Keyboard swap uses the same fixed-target detection as requests", arguments: [
        "会议改到周四下午了，请大家准时参加",
        "A reunião foi transferida para quinta-feira à tarde, por favor cheguem a horas.",
    ])
    func swapPreservesDetectedSource(text: String) throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setSourceLanguage(.auto)
        harness.preferences.setTargetLanguage(.japanese)
        let model = harness.makeModel(models: [])
        model.inputText = text
        let resolution = HomeViewModel.resolveLanguages(
            text: text, sourcePreference: .auto, preferredTarget: .japanese, override: nil
        )
        let source = try #require(resolution.displaySource)
        model.swapInputLanguages()
        #expect(harness.preferences.sourceLanguage == .japanese)
        #expect(harness.preferences.targetLanguage.rawValue == source.rawValue)
    }

    @Test("Minimal detected identifiers retain source descriptors", arguments: [
        ("zh", SourceLanguageOption.simplifiedChinese),
        ("zh-TW", .traditionalChinese),
        ("pt", SourceLanguageOption(rawValue: "pt")!),
    ])
    func minimalSourceDescriptors(code: String, source: SourceLanguageOption) {
        let pair = HomeViewModel.ResolvedLanguagePair(target: .japanese, sourceCode: code)
        #expect(pair.sourceLanguageDescriptor == source.promptDescriptor)
    }

    @Test("Continuation keeps request languages after preferences and preview change")
    func continuationKeepsOriginatingLanguages() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setSourceLanguage(.english)
        harness.preferences.setTargetLanguage(.simplifiedChinese)
        harness.preferences.setHasAcceptedDataSharing(true)
        let cloud = ModelConfig(id: "trial", displayName: "Trial")
        let model = harness.makeModel(models: [cloud], trialModels: [cloud])
        model.inputText = "The meeting has moved to Thursday afternoon."
        let action = try #require(model.selectedAction)
        let original = action.promptMessages(
            text: model.inputText, targetLanguage: TargetLanguageOption.simplifiedChinese.promptDescriptor,
            sourceLanguage: SourceLanguageOption.english.promptDescriptor
        )
        model.performSelectedAction(refreshEntitlement: false)
        harness.preferences.setTargetLanguage(.japanese)
        harness.preferences.setSourceLanguage(.french)
        model.clearDetectedSourceLanguage()
        let run = HomeViewModel.ModelRunViewState(
            model: cloud, status: .success(.init(text: "译文", copyText: "译文", duration: 1))
        )
        let conversation = try #require(model.createConversation(from: run))
        #expect(conversation.messages.first { $0.role == "system" }?.content == original.system)
        #expect(conversation.messages.first { $0.role == "user" }?.content == original.user)
        #expect(conversation.messages.last?.content == "译文")
    }

    @Test("A fresh install requests the first free AI model and Microsoft Translate")
    func freshInstallUsesFirstFreeAIModelAndMicrosoft() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setHasAcceptedDataSharing(true)
        let premium = ModelConfig(id: "premium", displayName: "Premium", isPremium: true)
        let firstFree = ModelConfig(id: "free-first", displayName: "Free First", isDefault: true)
        let secondFree = ModelConfig(id: "free-second", displayName: "Free Second")
        let model = harness.makeModel(models: [premium, firstFree, secondFree])
        #expect(model.selectedDisplayModels(enabledIDs: [], isPro: false).map(\.id)
            == [firstFree.id, ModelConfig.microsoftTranslateID])
        model.inputText = "Hello"
        model.performSelectedAction(refreshEntitlement: false)
        #expect(Set(model.modelRuns.map(\.model.id)) == [ModelConfig.microsoftTranslateID, firstFree.id])
    }

    @Test("A lapsed member's locked premium selection still runs the free AI model")
    func lapsedMemberRunsFreeAIModelForLockedSelection() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setHasAcceptedDataSharing(true)
        let premium = ModelConfig(id: "premium", displayName: "Premium", isPremium: true)
        let free = ModelConfig(id: "free-default", displayName: "Free Default", isDefault: true)
        harness.preferences.setEnabledModelIDs([ModelConfig.microsoftTranslateID, premium.id])
        let model = harness.makeModel(models: [premium, free])
        let expected: Set = [ModelConfig.microsoftTranslateID, free.id]
        #expect(Set(model.selectedDisplayModels(enabledIDs: harness.preferences.enabledModelIDs, isPro: false).map(\.id))
            == expected)
        model.inputText = "Hello"
        model.performSelectedAction(refreshEntitlement: false)
        #expect(Set(model.modelRuns.map(\.model.id)) == expected)
        #expect(harness.preferences.enabledModelIDs == [ModelConfig.microsoftTranslateID, premium.id])
    }

    @Test("A handed-off result retains its originating languages")
    func handedOffContinuationKeepsOriginatingLanguages() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        harness.preferences.setSourceLanguage(.english)
        harness.preferences.setTargetLanguage(.simplifiedChinese)
        harness.preferences.setHasAcceptedDataSharing(true)
        let cloud = ModelConfig(id: "trial", displayName: "Trial")
        let originalModel = harness.makeModel(models: [cloud], trialModels: [cloud])
        originalModel.inputText = "The meeting has moved to Thursday afternoon."
        let action = try #require(originalModel.selectedAction)
        originalModel.performSelectedAction(refreshEntitlement: false)
        let snapshot = originalModel.captureStateSnapshot()
        var run = try #require(snapshot.modelRuns.first)
        run.status = .success(.init(text: "译文", copyText: "译文", duration: 1))
        harness.preferences.setSourceLanguage(.french)
        harness.preferences.setTargetLanguage(.japanese)
        let destination = harness.makeModel(models: [cloud])
        destination.adoptStateSnapshot(.init(
            inputText: snapshot.inputText,
            currentRequestInputText: snapshot.currentRequestInputText,
            selectedActionID: snapshot.selectedActionID,
            modelRuns: [run]
        ))
        let conversation = try #require(destination.createConversation(from: run))
        let expected = action.promptMessages(
            text: snapshot.currentRequestInputText,
            targetLanguage: TargetLanguageOption.simplifiedChinese.promptDescriptor,
            sourceLanguage: SourceLanguageOption.english.promptDescriptor
        )
        #expect(conversation.messages.first { $0.role == "system" }?.content == expected.system)
    }

    @Test("Pruning retired free cloud models migrates the selection to the unified free model")
    func pruningRetiredFreeCloudModelsMigratesToUnifiedFreeModel() throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }
        let freeModel = ModelConfig(id: "free-model", displayName: "Free Model", isDefault: true)
        let premiumModel = ModelConfig(id: "gemini-4-hydrogen", displayName: "Gemini 4 Hydrogen", isPremium: true)

        harness.preferences.setEnabledModelIDs([ModelConfig.microsoftTranslateID, "gpt-5-mini"])
        let model = harness.makeModel(models: [freeModel, premiumModel])
        model.hasFetchedModels = true
        model.updateEnabledModels(prunesMissing: true)
        #expect(harness.preferences.enabledModelIDs == [ModelConfig.microsoftTranslateID, freeModel.id])

        // Direct-only selections stay untouched when no retired free cloud model was enabled.
        harness.preferences.setEnabledModelIDs([ModelConfig.microsoftTranslateID])
        model.updateEnabledModels(prunesMissing: true)
        #expect(harness.preferences.enabledModelIDs == [ModelConfig.microsoftTranslateID])
    }

    @Test("Syncs cloud catalog after initial fetch failure so selected models run")
    func syncsCloudCatalogAfterInitialFetchFailure() async throws {
        let harness = try HomeRequestHarness()
        defer { harness.cleanup() }

        RecoveryModelsURLProtocol.configure(failCount: 1)
        let modelsSession = URLSession(configuration: RecoveryModelsURLProtocol.configuration)
        defer { modelsSession.invalidateAndCancel() }
        let modelsService = ModelsService(
            urlSession: modelsSession,
            usesDiskCache: false,
            monitorsConnectivity: false
        )

        let viewModel = HomeViewModel(
            configurationStore: AppConfigurationStore(snapshot: true, preferences: harness.preferences),
            llmService: LLMService(urlSession: harness.session, trialDeviceID: { _ in
                throw LLMServiceError.trialUnavailable
            }),
            modelsService: modelsService,
            preferences: harness.preferences,
            supportsAppleTranslate: false,
            initialModels: nil,
            premiumAccess: { true }
        )

        try await waitUntil { RecoveryModelsURLProtocol.requestCount >= 1 && !viewModel.isLoadingModels }
        #expect(viewModel.models.isEmpty)
        #expect(!viewModel.hasFetchedModels)

        // Another screen (e.g. ModelSelectionList) fetches models once network access is allowed,
        // and the user enables Pro models alongside Microsoft Translate.
        harness.preferences.setEnabledModelIDs([
            ModelConfig.microsoftTranslateID,
            "gemini-4-hydrogen",
            "gpt-5.6",
        ])
        _ = try await modelsService.fetchModels(forceRefresh: true)

        try await waitUntil { viewModel.hasFetchedModels && viewModel.models.contains(where: \.isCloudModel) }

        let selectedIDs = Set(viewModel.getEnabledModels(cachedIsPremium: true).map(\.id))
        #expect(selectedIDs == [ModelConfig.microsoftTranslateID, "gemini-4-hydrogen", "gpt-5.6"])
    }

    private func waitUntil(
        timeout: Duration = .seconds(10),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@MainActor
private struct HomeRequestHarness {
    let defaults: UserDefaults
    let suite = "HomeRequestRegressionTests.\(UUID().uuidString)"
    let preferences: AppPreferences
    let session: URLSession

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        preferences = AppPreferences(defaults: defaults, preferredLanguages: ["en"])
        session = URLSession(configuration: CoreBlockedURLProtocol.configuration)
    }

    func makeModel(
        models: [ModelConfig],
        trialModels: [ModelConfig] = [],
        supportsAppleTranslate: Bool = false
    ) -> HomeViewModel {
        HomeViewModel(
            configurationStore: AppConfigurationStore(snapshot: true, preferences: preferences),
            llmService: LLMService(urlSession: session, trialDeviceID: { _ in
                throw LLMServiceError.trialUnavailable
            }),
            preferences: preferences,
            supportsAppleTranslate: supportsAppleTranslate,
            onboardingTrialModels: trialModels,
            initialModels: models,
            premiumAccess: { false }
        )
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        session.invalidateAndCancel()
    }
}

private final class CoreBlockedURLProtocol: StubURLProtocol {
    override func startLoading() {
        Issue.record("Unexpected network request in isolated core regression")
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

private final class RecoveryModelsURLProtocol: StubURLProtocol {
    private static let state = OSAllocatedUnfairLock(initialState: (remainingFailures: 0, requestCount: 0))

    static var requestCount: Int {
        state.withLock(\.requestCount)
    }

    static func configure(failCount: Int) {
        state.withLock {
            $0.remainingFailures = failCount
            $0.requestCount = 0
        }
    }

    override func startLoading() {
        let shouldFail = Self.state.withLock { state -> Bool in
            state.requestCount += 1
            guard state.remainingFailures > 0 else { return false }
            state.remainingFailures -= 1
            return true
        }
        if shouldFail {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        respond(body: Data(
            """
            {"models":[
                {"id":"free-model","displayName":"Free Model","isDefault":true,"isPremium":false},
                {"id":"gemini-4-hydrogen","displayName":"Gemini 4 Hydrogen","isDefault":false,"isPremium":true},
                {"id":"gpt-5.6","displayName":"GPT-5.6","isDefault":false,"isPremium":true}
            ]}
            """.utf8
        ))
    }
}
