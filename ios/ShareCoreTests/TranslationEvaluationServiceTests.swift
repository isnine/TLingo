import CoreGraphics
import Foundation
import os
@testable import ShareCore
import Testing

@Suite("TranslationEvaluationService", .serialized)
struct TranslationEvaluationServiceTests {
    @Test("Sends HMAC-signed POST /translate/evaluate request and decodes response")
    func evaluatesCandidatesWithSignedRequest() async throws {
        EvaluationMockURLProtocol.reset(statusCode: 200, responseData: Self.sampleEvaluationJSON)
        let session = URLSession(configuration: EvaluationMockURLProtocol.configuration)
        defer { session.invalidateAndCancel() }
        let service = TranslationEvaluationService(session: session)

        let response = try await service.evaluate(
            sourceText: "Break a leg tonight!",
            sourceLanguage: "English",
            targetLanguage: "简体中文 (Simplified Chinese)",
            candidates: [
                TranslationEvaluationCandidate(id: "m1", text: "今晚断条腿！"),
                TranslationEvaluationCandidate(id: "m2", text: "祝你今晚演出顺利！"),
            ]
        )

        let request = try #require(EvaluationMockURLProtocol.request)
        let bodyData = try #require(EvaluationMockURLProtocol.requestBody)
        #expect(request.httpMethod == "POST")
        #expect(request.url == CloudServiceConstants.endpoint.appendingPathComponent("translate/evaluate"))
        let timestamp = try #require(request.value(forHTTPHeaderField: "X-Timestamp"))
        #expect(request.value(forHTTPHeaderField: "X-Signature") == CloudAuthHelper.generateSignature(
            timestamp: timestamp, path: "/translate/evaluate"
        ))

        let decodedBody = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(decodedBody["sourceText"] as? String == "Break a leg tonight!")
        #expect(decodedBody["sourceLanguage"] as? String == "English")
        #expect(decodedBody["targetLanguage"] as? String == "简体中文 (Simplified Chinese)")

        #expect(response.recommendedId == "m2")
        #expect(response.confidence == 0.91)
        #expect(response.results.count == 2)
        #expect(response.results.first?.id == "m2")
    }

    @MainActor
    @Test("HomeViewModel evaluates distinct translation results and skips identical outputs")
    func homeViewModelEvaluatesDistinctResults() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let setup = harness.makeViewModel()
        let (viewModel, modelA, modelB) = (setup.viewModel, setup.modelA, setup.modelB)

        let counter = EvaluationCallCounter()
        viewModel.translationEvaluator = { _, _, _, candidates in
            counter.increment()
            return TranslationEvaluationResponse(
                recommendedId: "model-b",
                confidence: 0.90,
                results: candidates.map { candidate in
                    TranslationCandidateEvaluation(
                        id: candidate.id,
                        score: candidate.id == "model-b" ? 0.93 : 0.68,
                        accuracy: 0.9,
                        naturalness: candidate.id == "model-b" ? 0.95 : 0.6,
                        choiceProbability: candidate.id == "model-b" ? 0.88 : 0.12,
                        defectProbability: 0.01,
                        isDefective: false
                    )
                }
            )
        }

        let seeded = try harness.seedPendingRun(on: viewModel, models: [modelA, modelB])
        let (context, tokenA, tokenB) = (seeded.context, seeded.tokenA, seeded.tokenB)
        viewModel.apply(modelA, "加油！", duration: 0.5, context: context, token: tokenA)
        viewModel.apply(modelB, "加油！", duration: 0.6, context: context, token: tokenB)
        try await Task.sleep(for: .milliseconds(30))
        #expect(counter.calls == 0)

        viewModel.apply(modelB, "祝你今晚顺利！", duration: 0.6, context: context, token: tokenB)
        for _ in 0 ..< 50 where viewModel.modelRuns.first(where: { $0.id == modelB.id })?.evaluation == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(counter.calls == 1)
        #expect(viewModel.modelRuns.first(where: { $0.id == modelB.id })?.evaluation?.isRecommended == true)
        #expect(viewModel.modelRuns.first(where: { $0.id == modelA.id })?.evaluation?.isRecommended == false)
        #expect(viewModel.displayedModelRuns.first?.id == modelB.id)
    }

    @MainActor
    @Test("HomeViewModel evaluates incrementally at 2, 3, and 4 results")
    func homeViewModelEvaluatesIncrementally() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let models = (1 ... 4).map { ModelConfig(id: "model-\($0)", displayName: "Model \($0)") }
        let viewModel = harness.makeViewModel(models: models, isPro: true)
        viewModel.evaluationDebounceDuration = .milliseconds(20)

        let counts = EvaluationCandidateCountLog()
        viewModel.translationEvaluator = { _, _, _, candidates in
            counts.record(candidates.count)
            let best = candidates.last?.id
            return TranslationEvaluationResponse(
                recommendedId: best,
                confidence: 0.9,
                results: candidates.map { candidate in
                    TranslationCandidateEvaluation(
                        id: candidate.id,
                        score: candidate.id == best ? 0.95 : 0.7,
                        accuracy: 0.9,
                        naturalness: 0.9,
                        choiceProbability: candidate.id == best ? 0.8 : 0.2,
                        defectProbability: 0.01,
                        isDefective: false
                    )
                }
            )
        }

        let seeded = try harness.seedPendingRuns(on: viewModel, models: models)
        let (context, tokens) = (seeded.context, seeded.tokens)

        viewModel.apply(models[0], "结果一", duration: 0.1, context: context, token: tokens[0])
        try await Task.sleep(for: .milliseconds(40))
        #expect(counts.values.isEmpty)

        viewModel.apply(models[1], "结果二", duration: 0.2, context: context, token: tokens[1])
        for _ in 0 ..< 50 where counts.values.count < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(counts.values == [2])

        viewModel.apply(models[2], "结果三", duration: 0.3, context: context, token: tokens[2])
        for _ in 0 ..< 50 where counts.values.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(counts.values == [2, 3])

        viewModel.apply(models[3], "结果四", duration: 0.4, context: context, token: tokens[3])
        for _ in 0 ..< 50 where counts.values.count < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(counts.values == [2, 3, 4])
        #expect(viewModel.displayedModelRuns.first?.id == models[3].id)
    }

    @MainActor
    @Test("HomeViewModel skips evaluation and falls back from bestResultFirst without Pro")
    func homeViewModelGatesEvaluationAndOrderForNonPro() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let setup = harness.makeViewModel(isPro: false)
        let (viewModel, modelA, modelB) = (setup.viewModel, setup.modelA, setup.modelB)
        #expect(viewModel.effectiveModelResultOrder == .firstCompletedFirst)

        let counter = EvaluationCallCounter()
        viewModel.translationEvaluator = { _, _, _, candidates in
            counter.increment()
            return TranslationEvaluationResponse(recommendedId: candidates.first?.id, confidence: 0.9, results: [])
        }

        let seeded = try harness.seedPendingRun(on: viewModel, models: [modelA, modelB])
        viewModel.apply(modelA, "结果一", duration: 0.2, context: seeded.context, token: seeded.tokenA)
        viewModel.apply(modelB, "结果二", duration: 0.3, context: seeded.context, token: seeded.tokenB)
        try await Task.sleep(for: .milliseconds(40))
        #expect(counter.calls == 0)
    }

    @MainActor
    @Test("HomeViewModel resets stale evaluations on retry and ignores evaluator errors silently")
    func homeViewModelResetsOnRetryAndHandlesErrorsSilently() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let setup = harness.makeViewModel()
        let (viewModel, modelA, modelB) = (setup.viewModel, setup.modelA, setup.modelB)
        let seeded = try harness.seedPendingRun(on: viewModel, models: [modelA, modelB])
        let (context, tokenA, tokenB) = (seeded.context, seeded.tokenA, seeded.tokenB)

        viewModel.translationEvaluator = { _, _, _, candidates in
            TranslationEvaluationResponse(
                recommendedId: "model-b",
                confidence: 0.90,
                results: candidates.map { candidate in
                    TranslationCandidateEvaluation(
                        id: candidate.id, score: candidate.id == "model-b" ? 0.93 : 0.68,
                        accuracy: 0.9, naturalness: 0.9, choiceProbability: 0.8, defectProbability: 0.01, isDefective: false
                    )
                }
            )
        }
        viewModel.apply(modelA, "加油！", duration: 0.5, context: context, token: tokenA)
        viewModel.apply(modelB, "祝你今晚顺利！", duration: 0.6, context: context, token: tokenB)
        for _ in 0 ..< 50 where viewModel.modelRuns.first(where: { $0.id == modelB.id })?.evaluation == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        viewModel.startSingleRun(at: 0, context: context)
        viewModel.perRunTasks[modelA.id]?.cancel()
        #expect(viewModel.modelRuns.allSatisfy { $0.evaluation == nil })

        viewModel.translationEvaluator = { _, _, _, _ in throw URLError(.timedOut) }
        let retryToken = viewModel.requestGenerationTracker.runTokens[modelA.id] ?? tokenA
        viewModel.apply(modelA, "断条腿", duration: 0.4, context: context, token: retryToken)
        try await Task.sleep(for: .milliseconds(30))
        #expect(viewModel.modelRuns.allSatisfy { $0.evaluation == nil })
        #expect(viewModel.displayedModelRuns.map(\.id) == [modelB.id, modelA.id])
    }

    @MainActor
    @Test("Ranking debounces burst completions and sends only the first twelve candidates")
    func boundedCandidatesDebounceBurstCompletions() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let viewModel = harness.makeViewModel().viewModel
        let models = (1 ... 13).map { ModelConfig(id: "m-\($0)", displayName: "Model \($0)") }
        let context = try harness.seedPendingRun(on: viewModel, models: models).context
        let counter = EvaluationCallCounter()
        viewModel.translationEvaluator = { _, _, _, candidates in
            counter.increment()
            #expect(candidates.map(\.id) == models.prefix(12).map(\.id))
            // An incomplete response must leave all thirteen displayed results untouched.
            let item = TranslationCandidateEvaluation(
                id: "m-12", score: 1, accuracy: 1, naturalness: 1, choiceProbability: 1, defectProbability: 0, isDefective: false
            )
            return TranslationEvaluationResponse(recommendedId: item.id, confidence: 1, results: [item])
        }
        for (index, model) in models.enumerated() {
            let token = UUID()
            viewModel.requestGenerationTracker.retry(runID: model.id, token: token)
            viewModel.apply(model, model.displayName, duration: 1, context: context, token: token)
            if index == 11 {
                #expect(counter.calls == 0)
            }
        }
        await viewModel.evaluationTask?.value
        #expect(counter.calls == 1)
        #expect(viewModel.displayedModelRuns.map(\.id) == models.map(\.id))
        #expect(viewModel.modelRuns.allSatisfy { $0.evaluation == nil })
    }

    @MainActor
    @Test("Translation submission rejects an attached image even when text is present")
    func translationRejectsMixedInput() async throws {
        let harness = try EvaluationViewModelHarness()
        defer { harness.cleanup() }
        let setup = harness.makeViewModel()
        let viewModel = setup.viewModel
        let image = ImageAttachment(imageData: Data(), originalSize: .zero)
        viewModel.inputText = "Translate this sentence."
        #expect(viewModel.canSend)
        viewModel.addImage(image)
        #expect(!viewModel.canSend)
        viewModel.performSelectedAction(refreshEntitlement: false)
        await viewModel.currentRequestTask?.value
        #expect(!viewModel.modelRuns.isEmpty)
        for run in viewModel.modelRuns {
            guard case let .failure(message, _, _, _) = run.status else {
                Issue.record("Expected image translation to be rejected")
                continue
            }
            #expect(message == LLMServiceError.imageTranslationDisabled.localizedDescription)
        }
        #expect(viewModel.attachedImages.count == 1)
        viewModel.removeImage(id: image.id)
        #expect(viewModel.canSend)
    }

    private static let sampleEvaluationJSON = Data(
        """
        {
          "recommendedId": "m2",
          "confidence": 0.91,
          "results": [
            {
              "id": "m2", "score": 0.92, "accuracy": 0.95, "naturalness": 0.90,
              "choiceProbability": 0.88, "defectProbability": 0.02, "isDefective": false
            },
            {
              "id": "m1", "score": 0.61, "accuracy": 0.70, "naturalness": 0.55,
              "choiceProbability": 0.12, "defectProbability": 0.05, "isDefective": false
            }
          ]
        }
        """.utf8
    )
}

@MainActor
private struct EvaluationViewModelHarness {
    let suite = "TranslationEvaluationTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let preferences: AppPreferences
    let session: URLSession

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        preferences = AppPreferences(defaults: defaults, preferredLanguages: ["en"])
        preferences.setHasAcceptedDataSharing(true)
        preferences.setSourceLanguage(.english)
        preferences.setTargetLanguage(.simplifiedChinese)
        preferences.setModelResultOrder(.bestResultFirst)
        session = URLSession(configuration: EvaluationBlockedURLProtocol.configuration)
    }

    struct SeededRun {
        let context: HomeViewModel.RequestContext
        let tokenA: UUID
        let tokenB: UUID
    }

    struct ViewModelSetup {
        let viewModel: HomeViewModel
        let modelA: ModelConfig
        let modelB: ModelConfig
    }

    func makeViewModel(isPro: Bool = true) -> ViewModelSetup {
        let modelA = ModelConfig(id: "model-a", displayName: "Model A")
        let modelB = ModelConfig(id: "model-b", displayName: "Model B")
        let viewModel = makeViewModel(models: [modelA, modelB], isPro: isPro)
        return ViewModelSetup(viewModel: viewModel, modelA: modelA, modelB: modelB)
    }

    func makeViewModel(models: [ModelConfig], isPro: Bool = true) -> HomeViewModel {
        preferences.setEnabledModelIDs(Set(models.map(\.id)))
        return HomeViewModel(
            configurationStore: AppConfigurationStore(snapshot: true, preferences: preferences),
            llmService: LLMService(urlSession: session),
            preferences: preferences,
            supportsAppleTranslate: false,
            initialModels: models,
            premiumAccess: { isPro }
        )
    }

    struct SeededRuns {
        let context: HomeViewModel.RequestContext
        let tokens: [UUID]
    }

    func seedPendingRuns(
        on viewModel: HomeViewModel,
        models: [ModelConfig]
    ) throws -> SeededRuns {
        viewModel.inputText = "Break a leg!"
        let action = try #require(viewModel.selectedAction)
        let generation = UUID()
        let tokens = models.map { _ in UUID() }
        let context = HomeViewModel.RequestContext(
            generation: generation,
            historyRequestID: generation,
            text: "Break a leg!",
            images: [],
            action: action,
            languages: .init(target: .simplifiedChinese, sourceCode: "en"),
            showsDiff: false,
            refreshEntitlement: false,
            cachedIsPremium: true
        )
        viewModel.activeRequestContext = context
        viewModel.requestGenerationTracker.begin(
            generation: generation,
            runTokens: Dictionary(uniqueKeysWithValues: zip(models.map(\.id), tokens))
        )
        viewModel.modelRuns = models.map {
            HomeViewModel.ModelRunViewState(model: $0, status: .running(start: Date()))
        }
        return SeededRuns(context: context, tokens: tokens)
    }

    func seedPendingRun(
        on viewModel: HomeViewModel,
        models: [ModelConfig]
    ) throws -> SeededRun {
        viewModel.inputText = "Break a leg!"
        let action = try #require(viewModel.selectedAction)
        let generation = UUID()
        let tokenA = UUID()
        let tokenB = UUID()
        let context = HomeViewModel.RequestContext(
            generation: generation,
            historyRequestID: generation,
            text: "Break a leg!",
            images: [],
            action: action,
            languages: .init(target: .simplifiedChinese, sourceCode: "en"),
            showsDiff: false,
            refreshEntitlement: false,
            cachedIsPremium: false
        )
        viewModel.activeRequestContext = context
        viewModel.requestGenerationTracker.begin(
            generation: generation,
            runTokens: [models[0].id: tokenA, models[1].id: tokenB]
        )
        viewModel.modelRuns = models.map {
            HomeViewModel.ModelRunViewState(model: $0, status: .running(start: Date()))
        }
        return SeededRun(context: context, tokenA: tokenA, tokenB: tokenB)
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        session.invalidateAndCancel()
    }
}

private final class EvaluationCallCounter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: 0)

    var calls: Int {
        lock.withLock { $0 }
    }

    func increment() {
        lock.withLock { $0 += 1 }
    }
}

private final class EvaluationMockURLProtocol: StubURLProtocol {
    private struct State: @unchecked Sendable {
        var request: URLRequest?
        var requestBody: Data?
        var statusCode: Int = 200
        var responseData = Data()
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var request: URLRequest? {
        state.withLock(\.request)
    }

    static var requestBody: Data? {
        state.withLock(\.requestBody)
    }

    static func reset(statusCode: Int, responseData: Data) {
        state.withLock {
            $0 = State(statusCode: statusCode, responseData: responseData)
        }
    }

    override func startLoading() {
        let capturedRequest = request
        let capturedBody = requestBodyData()
        let (statusCode, responseData) = Self.state.withLock { state in
            state.request = capturedRequest
            state.requestBody = capturedBody
            return (state.statusCode, state.responseData)
        }
        respond(statusCode: statusCode, body: responseData)
    }
}

private final class EvaluationBlockedURLProtocol: StubURLProtocol {
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

private final class EvaluationCandidateCountLog: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [Int]())

    var values: [Int] {
        state.withLock { $0 }
    }

    func record(_ count: Int) {
        state.withLock { $0.append(count) }
    }
}

@MainActor
private extension HomeViewModel {
    func apply(_ model: ModelConfig, _ text: String, duration: TimeInterval, context: RequestContext, token: UUID) {
        apply(
            result: ModelExecutionResult(modelID: model.id, duration: duration, response: .success(text)),
            context: context, runToken: token, allowDiff: false
        )
    }
}
