import CoreGraphics
import Foundation
import Testing

@testable import ShareCore

@MainActor
@Suite("Conversation model selection")
struct ConversationModelSelectionTests {
    private let freeModel = ModelConfig(id: "free", displayName: "Free")
    private let premiumModel = ModelConfig(id: "premium", displayName: "Premium", isPremium: true)

    @Test("Chat model preference persists and refreshes")
    func chatModelPreferencePersistsAndRefreshes() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.chatModelID == nil)

        preferences.setChatModelID(premiumModel.id)
        #expect(AppPreferences(defaults: defaults).chatModelID == premiumModel.id)

        defaults.set(freeModel.id, forKey: "chat_model_id")
        preferences.refreshFromDefaults()
        #expect(preferences.chatModelID == freeModel.id)
    }

    @Test("Stored available model overrides the session model")
    func storedAvailableModelOverridesSessionModel() throws {
        let (preferences, cleanup) = try makePreferences(chatModelID: premiumModel.id)
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, isPro: true)

        #expect(viewModel.model == premiumModel)
    }

    @Test("Unusable stored premium model falls back to the session model")
    func unusableStoredPremiumModelFallsBackToSessionModel() throws {
        let (preferences, cleanup) = try makePreferences(chatModelID: premiumModel.id)
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, isPro: false)

        #expect(viewModel.model == freeModel)
        #expect(preferences.chatModelID == premiumModel.id)
    }

    @Test("Unusable stored and session models fall back to the first usable model")
    func unusableStoredAndSessionModelsFallBackToFirstUsableModel() throws {
        let (preferences, cleanup) = try makePreferences(chatModelID: premiumModel.id)
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, sessionModel: premiumModel, isPro: false)

        #expect(viewModel.model == freeModel)
    }

    @Test("Missing stored model falls back without clearing the preference")
    func missingStoredModelFallsBackWithoutClearingPreference() throws {
        let (preferences, cleanup) = try makePreferences(chatModelID: "missing")
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, isPro: false)

        #expect(viewModel.model == freeModel)
        #expect(preferences.chatModelID == "missing")
    }

    @Test("Changing model updates the preference")
    func changingModelUpdatesPreference() throws {
        let (preferences, cleanup) = try makePreferences()
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, isPro: true)

        viewModel.model = premiumModel

        #expect(preferences.chatModelID == premiumModel.id)
    }

    @Test("Premium access gates the selected model")
    func premiumAccessGatesSelectedModel() throws {
        let (preferences, cleanup) = try makePreferences(chatModelID: premiumModel.id)
        defer { cleanup() }
        let viewModel = makeViewModel(preferences: preferences, isPro: true)

        #expect(!viewModel.canUseSelectedModel(isPro: false))
        #expect(viewModel.canUseSelectedModel(isPro: true))
    }

    @Test("Translation follow-ups keep image-bearing drafts and history out of text requests")
    func translationFollowUpWithImages() throws {
        let (preferences, cleanup) = try makePreferences()
        defer { cleanup() }
        let image = ImageAttachment(imageData: Data(), originalSize: .zero)
        let viewModel = ConversationViewModel(
            session: ConversationSession(
                model: freeModel, action: ActionConfig(name: "Translate", prompt: "", category: .translation),
                availableModels: [freeModel], messages: []
            ),
            llmService: .shared, preferences: preferences, isPro: false
        )
        viewModel.inputText = "Translate this sentence."
        viewModel.addImage(image)
        #expect(!viewModel.canSend)
        viewModel.send()
        #expect(viewModel.messages.isEmpty)
        #expect(viewModel.attachedImages.count == 1)
        #expect(viewModel.inputText == "Translate this sentence.")
        viewModel.clearImages()
        #expect(viewModel.canSend)
        viewModel.messages = [ChatMessage(role: "user", content: "", images: [image])]
        #expect(!viewModel.canSend)
        viewModel.send()
        #expect(viewModel.messages.count == 1)
        #expect(!viewModel.isStreaming)
    }

    private func makeViewModel(
        preferences: AppPreferences,
        sessionModel: ModelConfig? = nil,
        isPro: Bool
    ) -> ConversationViewModel {
        ConversationViewModel(
            session: ConversationSession(
                model: sessionModel ?? freeModel,
                action: ActionConfig(name: "Chat", prompt: ""),
                availableModels: [freeModel, premiumModel],
                messages: []
            ),
            llmService: .shared,
            preferences: preferences,
            isPro: isPro
        )
    }

    private func makePreferences(chatModelID: String? = nil) throws -> (AppPreferences, () -> Void) {
        let (defaults, suiteName) = try makeDefaults()
        if let chatModelID {
            defaults.set(chatModelID, forKey: "chat_model_id")
        }
        return (AppPreferences(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "ConversationModelSelectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}
