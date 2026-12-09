import Foundation
@testable import ShareCore
import Testing

@MainActor
struct ModelResultOrderTests {
    private let premium = ModelConfig(id: "premium", displayName: "Premium", isPremium: true)
    private let free = ModelConfig(id: "free", displayName: "Free")

    private func completed(_ model: ModelConfig, at time: TimeInterval) -> HomeViewModel.ModelRunViewState {
        var run = HomeViewModel.ModelRunViewState(
            model: model,
            status: .success(.init(text: "Result", copyText: "Result", duration: 1))
        )
        run.firstOutputAt = Date(timeIntervalSince1970: time)
        return run
    }

    private func sortedIDs(
        _ runs: [HomeViewModel.ModelRunViewState],
        _ order: ModelResultOrder,
        _ catalog: [ModelConfig]
    ) -> [String] {
        HomeViewModel.sortModelRuns(runs, order: order, catalog: catalog).map(\.id)
    }

    @Test func completionOrderUsesArrivalNotDurationOrCatalog() {
        let runs = [completed(premium, at: 20), completed(free, at: 10)]
        #expect(sortedIDs(runs, .firstCompletedFirst, [premium, free]) == [free.id, premium.id])
        #expect(sortedIDs(runs, .modelList, [premium, free]) == [premium.id, free.id])
    }

    @Test func catalogPreservesOrderWithinEachGroup() {
        let secondPremium = ModelConfig(id: "premium-2", displayName: "Premium 2", isPremium: true)
        let catalog = ModelListSections.resultOrder(cloudModels: [free, premium, secondPremium], isPro: false)
        #expect(catalog.map(\.id) == [free.id, premium.id, secondPremium.id]
            + ModelConfig.translationServices.map(\.id)
            + ModelConfig.appleIntelligenceModels.map(\.id))
        let proCatalog = ModelListSections.resultOrder(cloudModels: [free, premium, secondPremium], isPro: true)
        #expect(proCatalog.map(\.id) == [premium.id, secondPremium.id, free.id]
            + ModelConfig.translationServices.map(\.id)
            + ModelConfig.appleIntelligenceModels.map(\.id))
    }

    @Test func customGroupAndModelOrderControlsResults() {
        let secondPremium = ModelConfig(id: "premium-2", displayName: "Premium 2", isPremium: true)
        var order = ModelListOrder()
        order.sections = [.ai, .translation, .appleIntelligence]
        order.modelIDsBySection[ModelListSection.ai.rawValue] = [secondPremium.id, premium.id, free.id]
        order.modelIDsBySection[ModelListSection.translation.rawValue] = [
            ModelConfig.microsoftTranslateID, ModelConfig.appleTranslateID,
        ]
        let catalog = ModelListSections.resultOrder(
            cloudModels: [free, premium, secondPremium], order: order, isPro: false
        )
        #expect(catalog.map(\.id) == [secondPremium.id, premium.id, free.id]
            + [ModelConfig.microsoftTranslateID, ModelConfig.appleTranslateID]
            + ModelConfig.appleIntelligenceModels.map(\.id))
        let runs = [completed(free, at: 10), completed(premium, at: 20), completed(secondPremium, at: 30)]
        #expect(sortedIDs(runs, .modelList, catalog)
            == [secondPremium.id, premium.id, free.id])
        #expect(sortedIDs(runs, .firstCompletedFirst, catalog)
            == [free.id, premium.id, secondPremium.id])
    }

    @Test func catalogChangesKeepSavedOrderAndAppendNewModels() {
        let newModel = ModelConfig(id: "new-free", displayName: "New Free")
        var order = ModelListOrder()
        order.sections = [.ai, .ai]
        order.modelIDsBySection[ModelListSection.ai.rawValue] = ["removed", free.id, free.id]
        #expect(order.orderedSections == [.ai, .translation, .appleIntelligence, .customEndpoint])
        #expect(order.models(in: .ai, cloudModels: [newModel, premium, free], isPro: false).map(\.id)
            == [free.id, newModel.id, premium.id])
    }

    @Test func listOrderPersistsAndRefreshesAcrossPreferenceInstances() throws {
        try withTemporaryDefaults("ModelListOrderTests") { defaults in
            let preferences = AppPreferences(defaults: defaults)
            #expect(preferences.modelListOrder == ModelListOrder())
            var order = ModelListOrder()
            order.sections = [.ai, .appleIntelligence, .translation]
            order.modelIDsBySection[ModelListSection.ai.rawValue] = [premium.id]
            preferences.setModelListOrder(order)
            let other = AppPreferences(defaults: defaults)
            #expect(other.modelListOrder == order)
            order.modelIDsBySection[ModelListSection.ai.rawValue] = [free.id, premium.id]
            other.setModelListOrder(order)
            preferences.refreshFromDefaults()
            #expect(preferences.modelListOrder == order)
            defaults.set(Data("invalid".utf8), forKey: "model_list_order")
            preferences.refreshFromDefaults()
            #expect(preferences.modelListOrder == ModelListOrder())
        }
    }

    @Test func pendingAndFailuresRemainBelowResultsForArrivalOrders() {
        let pending = HomeViewModel.ModelRunViewState(model: premium, status: .running(start: Date()))
        let failed = HomeViewModel.ModelRunViewState(
            model: ModelConfig.appleTranslate,
            status: .failure(message: "Failed", duration: 0)
        )
        let runs = [failed, pending, completed(free, at: 10)]
        #expect(sortedIDs(runs, .firstCompletedFirst, [premium, free, ModelConfig.appleTranslate])
            == [free.id, premium.id, ModelConfig.appleTranslateID])
        #expect(sortedIDs(runs, .modelList, [ModelConfig.appleTranslate, premium, free])
            == [premium.id, free.id, ModelConfig.appleTranslateID])
    }

    @Test func equalTimesAndUnknownModelsHaveStableOrder() {
        let runs = [completed(free, at: 10), completed(premium, at: 10)]
        #expect(sortedIDs(runs, .firstCompletedFirst, []) == runs.map(\.id))
        #expect(sortedIDs(runs, .modelList, [premium, free]) == [premium.id, free.id])
    }

    @Test func retryUsesNewCompletionTime() {
        var retried = completed(free, at: 10)
        retried.status = .running(start: Date())
        retried.firstOutputAt = nil
        let other = completed(premium, at: 20)
        #expect(sortedIDs([retried, other], .firstCompletedFirst, [free, premium]) == [premium.id, free.id])
        retried = completed(free, at: 30)
        #expect(sortedIDs([retried, other], .firstCompletedFirst, [free, premium]) == [premium.id, free.id])
    }

    @Test func preferenceDefaultsPersistsAndRefreshes() throws {
        try withTemporaryDefaults("ModelResultOrderTests") { defaults in
            let preferences = AppPreferences(defaults: defaults)
            #expect(preferences.modelResultOrder == .firstCompletedFirst)
            for order in ModelResultOrder.allCases {
                preferences.setModelResultOrder(order)
                #expect(AppPreferences(defaults: defaults).modelResultOrder == order)
            }
            // A retired value and an invalid one both fall back to the default.
            for stored in ["lastCompletedFirst", "invalid"] {
                preferences.setModelResultOrder(.modelList)
                defaults.set(stored, forKey: "model_result_order")
                preferences.refreshFromDefaults()
                #expect(preferences.modelResultOrder == .firstCompletedFirst, "\(stored)")
            }
        }
    }

    @Test func bestResultFirstOrdersByRecommendedScoreDefectiveAndFailures() {
        let modelA = ModelConfig(id: "model-a", displayName: "Model A")
        let modelB = ModelConfig(id: "model-b", displayName: "Model B")
        let modelC = ModelConfig(id: "model-c", displayName: "Model C")
        let modelD = ModelConfig(id: "model-d", displayName: "Model D")
        let modelE = ModelConfig(id: "model-e", displayName: "Model E")
        let catalog = [modelA, modelB, modelC, modelD, modelE]

        var runA = completed(modelA, at: 10)
        var runB = completed(modelB, at: 20)
        var runC = completed(modelC, at: 30)
        let pendingD = HomeViewModel.ModelRunViewState(model: modelD, status: .running(start: Date()))
        let failedE = HomeViewModel.ModelRunViewState(
            model: modelE,
            status: .failure(message: "Error", duration: 1)
        )

        // Pre-evaluation fallback matches arrival order (A, B, C, pending D, failed E).
        let arrivalOrder = [modelA.id, modelB.id, modelC.id, modelD.id, modelE.id]
        #expect(sortedIDs([failedE, pendingD, runC, runB, runA], .bestResultFirst, catalog) == arrivalOrder)

        // Post-evaluation: C recommended (even if score tie/lower), B healthy higher score, A defective.
        runA.evaluation = ModelRunEvaluation(
            isRecommended: false, isDefective: true, score: 0.2,
            accuracy: 0.2, naturalness: 0.4, choiceProbability: 0.05, defectProbability: 0.85
        )
        runB.evaluation = ModelRunEvaluation(
            isRecommended: false, isDefective: false, score: 0.78,
            accuracy: 0.8, naturalness: 0.8, choiceProbability: 0.25, defectProbability: 0.05
        )
        runC.evaluation = ModelRunEvaluation(
            isRecommended: true, isDefective: false, score: 0.91,
            accuracy: 0.95, naturalness: 0.9, choiceProbability: 0.70, defectProbability: 0.02
        )

        #expect(sortedIDs([failedE, pendingD, runA, runB, runC], .bestResultFirst, catalog)
            == [modelC.id, modelB.id, modelD.id, modelA.id, modelE.id])

        // When recommendedId is nil, evaluated higher-score results still sort above unevaluated or lower-score runs.
        var unevaluatedF = completed(modelA, at: 5)
        unevaluatedF.evaluation = nil
        var higherScoreB = runB
        higherScoreB.evaluation = ModelRunEvaluation(
            isRecommended: false, isDefective: false, score: 0.85,
            accuracy: 0.9, naturalness: 0.9, choiceProbability: 0.45, defectProbability: 0.02
        )
        var lowerScoreC = runC
        lowerScoreC.evaluation = ModelRunEvaluation(
            isRecommended: false, isDefective: false, score: 0.72,
            accuracy: 0.8, naturalness: 0.7, choiceProbability: 0.35, defectProbability: 0.02
        )
        #expect(HomeViewModel.sortModelRuns(
            [unevaluatedF, lowerScoreC, higherScoreB],
            order: .bestResultFirst,
            catalog: catalog
        ).map(\.id) == [modelB.id, modelC.id, modelA.id])

        // Other orderings remain unaffected by evaluation.
        for order: ModelResultOrder in [.firstCompletedFirst, .modelList] {
            #expect(sortedIDs([failedE, pendingD, runC, runB, runA], order, catalog) == arrivalOrder, "\(order)")
        }
    }
}
