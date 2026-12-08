//
//  DefaultConfigurationTests.swift
//  ShareCoreTests
//

import Foundation
@testable import ShareCore
import Testing

@Suite("DefaultConfiguration")
struct DefaultConfigurationTests {
    @Test("Bundled default configuration is an empty user template")
    func bundledDefaultConfigurationIsEmptyUserTemplate() throws {
        let url = try #require(ConfigurationFileManager.bundledDefaultConfigURL())
        let data = try Data(contentsOf: url)
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: data)

        #expect(configuration.version == AppConfiguration.currentVersion)
        #expect(configuration.actions.isEmpty)
    }

    @Test("Built-in actions include current managed defaults")
    func builtInActionsIncludeCurrentManagedDefaults() throws {
        let builtInActions = AppConfigurationStore.builtInActions
        let names = builtInActions.map(\.name)

        #expect(names == [
            "Translate",
            "Simplify",
            "Grammar Check",
            "Polish",
            "Sentence Analysis",
        ])

        for action in builtInActions {
            #expect(!PromptSubstitution.containsTextPlaceholder(action.prompt), "\(action.name) should use system prompt mode")
        }

        let grammarCheck = try #require(builtInActions.first { $0.name == "Grammar Check" })
        #expect(grammarCheck.outputType == .grammarCheck)
        expectPrompt(of: grammarCheck, mentions: ["revised_text", "additional_text"])
        #expect(grammarCheck.prompt.contains("{appLanguage}"))
        #expect(!grammarCheck.prompt.contains("{{targetLanguage}}"))
        #expect(grammarCheck.languageDependencies.usesAppLanguage)
        #expect(!grammarCheck.languageDependencies.usesTargetLanguage)

        let polish = try #require(builtInActions.first { $0.name == "Polish" })
        #expect(polish.outputType == .diff)
        expectPrompt(of: polish, mentions: ["preserve the input language", "return only the polished text"])
        #expect(!polish.languageDependencies.usesAnyLanguage)

        let simplify = try #require(builtInActions.first { $0.name == "Simplify" })
        #expect(simplify.outputType == .markdown)
        #expect(simplify.category == .general)
        #expect(!simplify.languageDependencies.usesAnyLanguage)
        expectPrompt(of: simplify, mentions: [
            "preserve the input language",
            "Do NOT translate",
            "preserve the original meaning",
            "simpler and more concise",
            "natural, coherent, and grammatically correct",
        ])

        let sentenceAnalysis = try #require(builtInActions.first { $0.name == "Sentence Analysis" })
        #expect(sentenceAnalysis.prompt.contains("{{appLanguage}}"))
        #expect(sentenceAnalysis.languageDependencies.usesAppLanguage)
        #expect(!sentenceAnalysis.languageDependencies.usesTargetLanguage)
        #expect(sentenceAnalysis.prompt.localizedCaseInsensitiveContains("output format"))
    }

    @Test("Built-in action display names do not change stored names")
    func builtInActionDisplayNamesDoNotChangeStoredNames() {
        for action in AppConfigurationStore.builtInActions {
            #expect(action.displayName == NSLocalizedString(action.name, comment: "Built-in action name"))
            #expect(
                AppConfigurationStore.displayName(forActionName: action.name) ==
                    NSLocalizedString(action.name, comment: "Built-in action name")
            )
        }

        let customCollision = ActionConfig(name: "Polish", prompt: "Use my custom prompt")
        #expect(customCollision.displayName == customCollision.name)
        #expect(!BuiltInActionCatalog.isBuiltInAction(customCollision))
        #expect(AppConfigurationStore.displayName(forActionName: "Custom") == "Custom")
    }

    @Test("Built-in translation prompts include source and target languages")
    func builtInTranslationPromptsIncludeSourceAndTargetLanguages() throws {
        let builtInActions = AppConfigurationStore.builtInActions

        let translate = try #require(builtInActions.first { $0.name == "Translate" })
        let sentenceTranslate = BuiltInActionCatalog.sentenceTranslateAction
        let cases = [
            (translate, "return only the translated text"),
            (sentenceTranslate, "return original-translation pairs only"),
        ]
        for (action, instruction) in cases {
            #expect(action.prompt.contains("{{sourceLanguage}}"), "\(action.name)")
            #expect(action.prompt.contains("{{targetLanguage}}"), "\(action.name)")
            #expect(action.languageDependencies.usesSourceLanguage, "\(action.name)")
            #expect(action.languageDependencies.usesTargetLanguage, "\(action.name)")
            expectPrompt(of: action, mentions: [instruction])
        }
    }

    @Test("Custom actions preserve display-name collisions")
    func customActionsPreserveBuiltInNameCollisions() {
        let builtIn = AppConfigurationStore.builtInActions[0]
        let collision = ActionConfig(name: "Translate", prompt: "User edited translate", outputType: .markdown)
        let actions = [
            builtIn,
            collision,
            ActionConfig(name: "Custom Rewrite", prompt: "Rewrite this", outputType: .diff),
        ]

        let customActions = AppConfigurationStore.customActions(from: actions)

        #expect(customActions.map(\.name) == ["Translate", "Custom Rewrite"])
        #expect(customActions[0].id == collision.id)
        #expect(customActions[0].prompt == "User edited translate")
        #expect(customActions[1].outputType == .diff)
    }

    @Test("Import preserves a custom action named like a built-in")
    func importPreservesBuiltInNameCollision() throws {
        let config = AppConfiguration(actions: [
            .init(name: "Translate", prompt: "Use my custom translation prompt"),
        ])
        let data = try JSONEncoder().encode(config)

        let imported = try ConfigurationService.shared.importConfiguration(from: data).get()

        #expect(imported.actions.count == 1)
        #expect(imported.actions[0].name == "Translate")
        #expect(imported.actions[0].prompt == "Use my custom translation prompt")
    }

    @Test("Action identity survives configuration round-trip")
    func actionIdentitySurvivesRoundTrip() throws {
        let action = ActionConfig(name: "Custom", prompt: "Prompt")
        let config = AppConfiguration(actions: [.from(action)])

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: data)
        let entry = try #require(decoded.actions.first)
        let restored = entry.toActionConfig()

        #expect(restored.id == action.id)
    }

    @MainActor
    @Test("Export writes only custom actions")
    func exportWritesOnlyCustomActions() throws {
        let store = AppConfigurationStore.makeSnapshotStore()
        let builtIn = try #require(AppConfigurationStore.builtInActions.first { $0.name == "Translate" })
        let collision = ActionConfig(name: "Translate", prompt: "User edited translate", outputType: .markdown)
        let customAction = ActionConfig(name: "Custom Rewrite", prompt: "Rewrite this", outputType: .diff)

        store.applyActionsDirectly([
            builtIn,
            collision,
            customAction,
        ])

        let data = try #require(ConfigurationService.shared.exportConfiguration(from: store, preferences: .shared))
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: data)

        #expect(configuration.actions.map(\.name) == ["Translate", "Custom Rewrite"])
        #expect(configuration.actions[0].prompt == "User edited translate")
        #expect(configuration.actions[1].prompt == "Rewrite this")
        #expect(store.customActions.map(\.id) == [collision.id, customAction.id])
        #expect(store.isBuiltInAction(builtIn))
        #expect(store.isBuiltInAction(collision) == false)
    }

    private func expectPrompt(
        of action: ActionConfig,
        mentions phrases: [String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for phrase in phrases {
            #expect(
                action.prompt.localizedCaseInsensitiveContains(phrase),
                "\(action.name) should mention \(phrase)",
                sourceLocation: sourceLocation
            )
        }
    }
}
