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

    @Test func completionOrderUsesArrivalNotDurationOrCatalog() {
        let runs = [completed(premium, at: 20), completed(free, at: 10)]
        #expect(HomeViewModel.sortModelRuns(
            runs, order: .firstCompletedFirst, catalog: [premium, free]
        ).map(\.id) == [free.id, premium.id])
        #expect(HomeViewModel.sortModelRuns(
            runs, order: .modelList, catalog: [premium, free]
        ).map(\.id) == [premium.id, free.id])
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
        #expect(HomeViewModel.sortModelRuns(runs, order: .modelList, catalog: catalog).map(\.id)
            == [secondPremium.id, premium.id, free.id])
        #expect(HomeViewModel.sortModelRuns(runs, order: .firstCompletedFirst, catalog: catalog).map(\.id)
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
        let suite = "ModelListOrderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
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

    @Test func pendingAndFailuresRemainBelowResultsForArrivalOrders() {
        let pending = HomeViewModel.ModelRunViewState(model: premium, status: .running(start: Date()))
        let failed = HomeViewModel.ModelRunViewState(
            model: ModelConfig.appleTranslate,
            status: .failure(message: "Failed", duration: 0)
        )
        #expect(HomeViewModel.sortModelRuns(
            [failed, pending, completed(free, at: 10)],
            order: .firstCompletedFirst,
            catalog: [premium, free, ModelConfig.appleTranslate]
        ).map(\.id) == [free.id, premium.id, ModelConfig.appleTranslateID])
        #expect(HomeViewModel.sortModelRuns(
            [failed, pending, completed(free, at: 10)],
            order: .modelList, catalog: [ModelConfig.appleTranslate, premium, free]
        ).map(\.id) == [premium.id, free.id, ModelConfig.appleTranslateID])
    }

    @Test func equalTimesAndUnknownModelsHaveStableOrder() {
        let runs = [completed(free, at: 10), completed(premium, at: 10)]
        #expect(HomeViewModel.sortModelRuns(
            runs, order: .firstCompletedFirst, catalog: []
        ).map(\.id) == runs.map(\.id))
        #expect(HomeViewModel.sortModelRuns(
            runs, order: .modelList, catalog: [premium, free]
        ).map(\.id) == [premium.id, free.id])
    }

    @Test func retryUsesNewCompletionTime() {
        var retried = completed(free, at: 10)
        retried.status = .running(start: Date())
        retried.firstOutputAt = nil
        let other = completed(premium, at: 20)
        #expect(HomeViewModel.sortModelRuns(
            [retried, other], order: .firstCompletedFirst, catalog: [free, premium]
        ).map(\.id) == [premium.id, free.id])
        retried = completed(free, at: 30)
        #expect(HomeViewModel.sortModelRuns(
            [retried, other], order: .firstCompletedFirst, catalog: [free, premium]
        ).map(\.id) == [premium.id, free.id])
    }

    @Test func preferenceDefaultsPersistsAndRefreshes() throws {
        let suite = "ModelResultOrderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        #expect(preferences.modelResultOrder == .firstCompletedFirst)
        for order in ModelResultOrder.allCases {
            preferences.setModelResultOrder(order)
            #expect(AppPreferences(defaults: defaults).modelResultOrder == order)
        }
        preferences.setModelResultOrder(.modelList)
        defaults.set("lastCompletedFirst", forKey: "model_result_order")
        preferences.refreshFromDefaults()
        #expect(preferences.modelResultOrder == .firstCompletedFirst)
        preferences.setModelResultOrder(.modelList)
        defaults.set("invalid", forKey: "model_result_order")
        preferences.refreshFromDefaults()
        #expect(preferences.modelResultOrder == .firstCompletedFirst)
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
        #expect(HomeViewModel.sortModelRuns(
            [failedE, pendingD, runC, runB, runA],
            order: .bestResultFirst,
            catalog: catalog
        ).map(\.id) == [modelA.id, modelB.id, modelC.id, modelD.id, modelE.id])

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

        #expect(HomeViewModel.sortModelRuns(
            [failedE, pendingD, runA, runB, runC],
            order: .bestResultFirst,
            catalog: catalog
        ).map(\.id) == [modelC.id, modelB.id, modelD.id, modelA.id, modelE.id])

        // Other orderings remain unaffected by evaluation.
        #expect(HomeViewModel.sortModelRuns(
            [failedE, pendingD, runC, runB, runA],
            order: .firstCompletedFirst,
            catalog: catalog
        ).map(\.id) == [modelA.id, modelB.id, modelC.id, modelD.id, modelE.id])
        #expect(HomeViewModel.sortModelRuns(
            [failedE, pendingD, runC, runB, runA],
            order: .modelList,
            catalog: catalog
        ).map(\.id) == [modelA.id, modelB.id, modelC.id, modelD.id, modelE.id])
    }
}
