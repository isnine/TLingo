//
//  ModelSelectionPolicyTests.swift
//  ShareCoreTests
//

import ShareCore
import Testing

struct ModelSelectionPolicyTests {
    private typealias Outcome = ModelSelectionPolicy.ToggleResult

    private let firstFree = ModelConfig(id: "gpt-5-nano", displayName: "GPT-5 Nano", isDefault: true)
    private let secondFree = ModelConfig(id: "gemini-3.5-flash", displayName: "Gemini 3.5 Flash")
    private let thirdFree = ModelConfig(id: "kimi-k2.6", displayName: "Kimi K2.6")
    private let premium = ModelConfig(id: "gpt-5.4", displayName: "GPT-5.4", isPremium: true)
    private let custom = ModelConfig(id: "custom-endpoint:my-model", displayName: "My Model")

    private var freeTrio: [ModelConfig] { [firstFree, secondFree, thirdFree] }

    private func toggle(
        _ model: ModelConfig,
        _ enabled: Set<String>,
        _ catalog: [ModelConfig],
        isPro: Bool = false
    ) -> Outcome {
        ModelSelectionPolicy.toggle(model, enabledIDs: enabled, availableModels: catalog, isPro: isPro)
    }

    private func effective(_ enabled: Set<String>, _ catalog: [ModelConfig], isPro: Bool = false) -> Set<String> {
        ModelSelectionPolicy.effectiveEnabledIDs(enabledIDs: enabled, availableModels: catalog, isPro: isPro)
    }

    private func callable(_ enabled: Set<String>, _ catalog: [ModelConfig], isPro: Bool = false) -> String? {
        ModelSelectionPolicy.firstCallableCloudModelID(enabledIDs: enabled, availableModels: catalog, isPro: isPro)
    }

    @Test("Free users switch cloud models by selecting another free model")
    func freeUsersSwitchCloudModels() {
        let result = toggle(secondFree, [firstFree.id], freeTrio)
        #expect(result == Outcome(enabledIDs: [secondFree.id]))
        #expect(toggle(firstFree, result.enabledIDs, freeTrio) == Outcome(enabledIDs: [firstFree.id]))
    }

    @Test("Free users can switch after trying to deselect their last model")
    func freeUsersCanSwitchAfterKeepingLastModel() {
        let kept = toggle(firstFree, [firstFree.id], [firstFree, secondFree])
        #expect(kept == Outcome(enabledIDs: [firstFree.id], reason: .keptDefaultModel))
        #expect(toggle(secondFree, kept.enabledIDs, [firstFree, secondFree]) == Outcome(enabledIDs: [secondFree.id]))
    }

    @Test("Switching free cloud models preserves other selections")
    func switchingFreeCloudModelsPreservesOtherSelections() {
        let preservedIDs: Set<String> = [
            ModelConfig.appleTranslateID,
            ModelConfig.microsoftTranslateID,
            ModelConfig.foundationModelID,
            ModelConfig.privateCloudModelID,
            custom.id,
            premium.id,
            "removed-model",
        ]
        let catalog = [
            firstFree, secondFree, premium, custom,
            ModelConfig.appleTranslate, ModelConfig.microsoftTranslate,
            ModelConfig.foundationModel, ModelConfig.privateCloudModel,
        ]
        let result = toggle(secondFree, preservedIDs.union([firstFree.id]), catalog)
        #expect(result == Outcome(enabledIDs: preservedIDs.union([secondFree.id])))
    }

    @Test("Switching replaces all free cloud models for free users; Pro users can enable more than two")
    func switchingReplacesMultipleFreeCloudModelsUnlessPro() {
        let selected: Set<String> = [firstFree.id, secondFree.id]
        #expect(toggle(thirdFree, selected, freeTrio) == Outcome(enabledIDs: [thirdFree.id]))
        #expect(toggle(thirdFree, selected, freeTrio, isPro: true) == Outcome(enabledIDs: selected.union([thirdFree.id])))
    }

    @Test("Direct translation services and Foundation Model do not count toward the free cloud model limit")
    func directTranslationServicesDoNotCountTowardFreeLimit() {
        let microsoft = toggle(ModelConfig.microsoftTranslate, [firstFree.id], [firstFree, secondFree, .microsoftTranslate])
        #expect(microsoft == Outcome(enabledIDs: [firstFree.id, ModelConfig.microsoftTranslateID]))

        let apple = toggle(
            ModelConfig.appleTranslate,
            microsoft.enabledIDs,
            [firstFree, secondFree, ModelConfig.microsoftTranslate, ModelConfig.appleTranslate]
        )
        let expectedIDs: Set<String> = [firstFree.id, ModelConfig.microsoftTranslateID, ModelConfig.appleTranslateID]
        #expect(apple == Outcome(enabledIDs: expectedIDs))

        let foundation = toggle(ModelConfig.foundationModel, [firstFree.id], [firstFree, secondFree, .foundationModel])
        #expect(foundation == Outcome(enabledIDs: [firstFree.id, ModelConfig.foundationModelID]))
    }

    @Test("Free users cannot enable premium cloud models")
    func freeUsersCannotEnablePremiumCloudModels() {
        #expect(toggle(premium, [firstFree.id], [firstFree, premium]) == Outcome(
            enabledIDs: [firstFree.id], reason: .requiresPro
        ))
    }

    @Test("Disabling the last model falls back to the default available model")
    func disablingLastModelFallsBackToDefaultAvailableModel() {
        #expect(toggle(secondFree, [secondFree.id], [firstFree, secondFree]) == Outcome(
            enabledIDs: [firstFree.id], reason: .keptDefaultModel
        ))
    }

    @Test("Callable cloud selection skips direct and disabled models")
    func callableCloudSelectionSkipsDirectAndDisabledModels() {
        let enabled: Set<String> = [
            ModelConfig.appleTranslateID,
            ModelConfig.microsoftTranslateID,
            ModelConfig.foundationModelID,
            secondFree.id,
        ]
        let catalog = [
            firstFree,
            ModelConfig.appleTranslate,
            ModelConfig.microsoftTranslate,
            ModelConfig.foundationModel,
            secondFree,
        ]
        #expect(callable(enabled, catalog) == secondFree.id)
    }

    @Test("Callable cloud selection respects premium access")
    func callableCloudSelectionRespectsPremiumAccess() {
        #expect(callable([premium.id], [premium]) == nil)
        #expect(callable([premium.id], [premium], isPro: true) == premium.id)
    }

    @Test("Lapsed members keep a built-in translator and fall back to the default free model")
    func lapsedMemberWithBuiltInAndPremiumFallsBackToDefaultFreeModel() {
        let catalog = [secondFree, firstFree, premium, ModelConfig.microsoftTranslate]
        let enabled: Set<String> = [ModelConfig.microsoftTranslateID, premium.id]
        #expect(effective(enabled, catalog) == [ModelConfig.microsoftTranslateID, firstFree.id])
    }

    @Test("Lapsed members with only a premium model fall back to the default free model")
    func lapsedMemberWithOnlyPremiumFallsBackToDefaultFreeModel() {
        #expect(effective([premium.id], [secondFree, firstFree, premium]) == [firstFree.id])
        #expect(effective([premium.id], [secondFree, thirdFree, premium]) == [secondFree.id])
    }

    @Test("Non-members keep one free cloud model, preferring the default")
    func nonMembersKeepOneFreeCloudModel() {
        let catalog = [secondFree, firstFree, thirdFree]
        #expect(effective([secondFree.id, firstFree.id, thirdFree.id], catalog) == [firstFree.id])
        #expect(effective([thirdFree.id, secondFree.id], catalog) == [secondFree.id])
    }

    @Test("Built-in selections never gain an AI model")
    func builtInSelectionsNeverGainAIModel() {
        let stored: Set<String> = [
            ModelConfig.appleTranslateID,
            ModelConfig.microsoftTranslateID,
            ModelConfig.foundationModelID,
            ModelConfig.privateCloudModelID,
            custom.id,
        ]
        #expect(effective(stored, [firstFree, premium, custom]) == stored)
    }

    @Test("Members keep the stored selection unchanged")
    func membersKeepStoredSelection() {
        let stored: Set<String> = [firstFree.id, secondFree.id, premium.id, ModelConfig.microsoftTranslateID]
        #expect(effective(stored, [firstFree, secondFree, premium], isPro: true) == stored)
    }

    @Test("Toggling for a lapsed member keeps locked premium selections, also past the last-model guard")
    func togglingKeepsLockedPremiumSelections() {
        let catalog = [firstFree, secondFree, premium]
        #expect(toggle(secondFree, [premium.id], catalog) == Outcome(enabledIDs: [premium.id, secondFree.id]))
        #expect(toggle(firstFree, [premium.id], catalog) == Outcome(
            enabledIDs: [premium.id, firstFree.id], reason: .keptDefaultModel
        ))
    }

    @Test("A lapsed member can deselect the last AI model while a built-in translator stays")
    func lapsedMemberCanDeselectLastAIModel() {
        let catalog = [firstFree, secondFree, premium]
        let fallback = toggle(firstFree, [ModelConfig.microsoftTranslateID, premium.id], catalog)
        let chosen = toggle(secondFree, [ModelConfig.microsoftTranslateID, premium.id, secondFree.id], catalog)
        #expect(fallback.enabledIDs == [ModelConfig.microsoftTranslateID])
        #expect(chosen.enabledIDs == [ModelConfig.microsoftTranslateID])
        #expect(fallback.reason == nil)
    }

    @Test("Callable cloud selection falls back to the free model for lapsed members")
    func callableCloudSelectionFallsBackForLapsedMembers() {
        let catalog = [premium, firstFree, ModelConfig.microsoftTranslate]
        #expect(callable([ModelConfig.microsoftTranslateID, premium.id], catalog) == firstFree.id)
        #expect(callable([ModelConfig.microsoftTranslateID], catalog) == nil)
    }

    @Test("First run enables Microsoft Translate and the first free AI model")
    func firstRunDefaultsUseFirstFreeAIModel() {
        let catalog = [premium, secondFree, firstFree, ModelConfig.microsoftTranslate]
        #expect(ModelConfig.defaultEnabledModelIDs(cloudModels: catalog) == [secondFree.id, ModelConfig.microsoftTranslateID])
        #expect(ModelConfig.defaultEnabledModelIDs(cloudModels: [premium]) == [ModelConfig.microsoftTranslateID])
    }
}
