//
//  SnapshotLocaleCatalog.swift
//  ShareCore
//

import Foundation

public struct SnapshotLocaleConfiguration {
    public let id: String
    public let appleLanguage: String
    public let appleLocale: String
    public let targetLanguage: TargetLanguageOption
    public let targetLanguageLabel: String
    public let grammarExplanation: String
    public let documentTitle: String
    public let extensionTitle: String
    public let realtimeTranslations: [String]
    fileprivate let translations: [String: String]
    fileprivate let extensionTranslations: [String: String]?

    public var sourceText: String {
        sourceTextOverride ?? SnapshotLocaleCatalog.sourceText
    }

    public var extensionSourceText: String {
        extensionSourceTextOverride ?? sourceText
    }

    fileprivate let sourceTextOverride: String?
    fileprivate let extensionSourceTextOverride: String?

    public func translation(for modelID: String, extensionPreview: Bool = false) -> String {
        let values = extensionPreview ? (extensionTranslations ?? translations) : translations
        guard let translation = values[modelID], !translation.isEmpty else {
            preconditionFailure("Missing snapshot translation for \(id) / \(modelID)")
        }
        return translation
    }
}

public struct SnapshotChatMessageFixture: Decodable {
    public let role: String
    public let content: String
}

public struct SnapshotMacRealtimeSegmentFixture: Decodable {
    public let source: String
    public let translation: String
}

public struct SnapshotMacRealtimeLaneFixture: Decodable {
    public let recognitionModelID: String
    public let translationProviderID: String
    public let segments: [SnapshotMacRealtimeSegmentFixture]
    public let pendingSource: String
    public let pendingTranslation: String
}

public struct SnapshotMacConversationFixture: Decodable {
    public let messages: [SnapshotChatMessageFixture]
}

public struct SnapshotMacHistoryFixture: Decodable {
    public let sourceText: String
    public let actionName: String
    public let targetLanguage: String
    public let modelID: String
    public let modelDisplayName: String
    public let resultText: String
    public let annotation: String
    public let chatMessages: [SnapshotChatMessageFixture]
    public let sidebarRecords: [SnapshotMacHistoryRecordFixture]
}

public struct SnapshotMacHistoryRecordFixture: Decodable {
    public let kind: String
    public let sourceText: String
    public let actionName: String
    public let targetLanguage: String
    public let modelID: String
    public let modelDisplayName: String
    public let resultText: String
}

public struct SnapshotMacSceneConfiguration: Decodable {
    public let realtimeLanes: [SnapshotMacRealtimeLaneFixture]
    public let conversation: SnapshotMacConversationFixture
    public let history: SnapshotMacHistoryFixture
}

public enum SnapshotLocaleCatalog {
    public static var supportedIDs: [String] { document.localeOrder }
    public static var sourceText: String { document.sourceText }
    public static var writingPolishedText: String { document.writingPolishedText }
    public static var writingPolishedResults: [String: String] { document.writingPolishedResults }
    public static var realtimeSourceTexts: [String] { document.realtimeSourceTexts }
    public static var grammarSourceText: String { document.grammar.sourceText }
    public static var grammarCorrectedText: String { document.grammar.correctedText }

    public static func macScenes(for localeID: String? = nil) -> SnapshotMacSceneConfiguration {
        let id = localeID ?? current().id
        guard let scenes = document.macScenes[id] else {
            preconditionFailure("Missing macOS snapshot scenes for \(id)")
        }
        return scenes
    }

    public static func current(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> SnapshotLocaleConfiguration {
        if let explicit = SnapshotLaunchArguments.value(after: "-SNAPSHOT_LOCALE", in: arguments) {
            return configuration(for: explicit)
        }

        let preferred = Locale.preferredLanguages.first ?? ""
        if document.locales[preferred] != nil {
            return configuration(for: preferred)
        }
        if preferred.hasPrefix("zh-Hant") {
            return configuration(for: "zh-Hant")
        }
        if preferred.hasPrefix("zh") {
            return configuration(for: "zh-Hans")
        }

        let languageCode = preferred.split(separator: "-").first.map(String.init) ?? preferred
        if let id = document.localeOrder.first(where: {
            document.locales[$0]?.appleLanguage == languageCode
        }) {
            return configuration(for: id)
        }
        return configuration(for: "en-US")
    }

    public static func configuration(for id: String?) -> SnapshotLocaleConfiguration {
        let resolvedID: String
        if let id {
            guard document.locales[id] != nil else {
                preconditionFailure("Missing snapshot locale configuration: \(id)")
            }
            resolvedID = id
        } else {
            resolvedID = "en-US"
        }
        guard let fixture = document.locales[resolvedID],
              let targetLanguage = TargetLanguageOption(rawValue: fixture.targetLanguage)
        else {
            preconditionFailure("Invalid snapshot locale configuration: \(resolvedID)")
        }
        return SnapshotLocaleConfiguration(
            id: resolvedID,
            appleLanguage: fixture.appleLanguage,
            appleLocale: fixture.appleLocale,
            targetLanguage: targetLanguage,
            targetLanguageLabel: fixture.targetLanguageLabel,
            grammarExplanation: fixture.grammarExplanation,
            documentTitle: fixture.documentTitle,
            extensionTitle: fixture.extensionTitle,
            realtimeTranslations: fixture.realtimeTranslations,
            translations: fixture.translations,
            extensionTranslations: fixture.extensionTranslations,
            sourceTextOverride: fixture.sourceText,
            extensionSourceTextOverride: fixture.extensionSourceText
        )
    }

    public static func validate() throws {
        let expectedModels = Set(document.modelOrder)
        guard document.localeOrder.count == 19 else {
            throw SnapshotCatalogError.invalidLocaleCount(document.localeOrder.count)
        }
        guard document.realtimeSourceTexts.count == 3 else {
            throw SnapshotCatalogError.invalidRealtimeTranslations("source")
        }
        for (id, scenes) in document.macScenes {
            guard document.locales[id] != nil else {
                throw SnapshotCatalogError.missingLocale(id)
            }
            try validateMacScenes(scenes, locale: id)
        }
        for id in document.localeOrder {
            guard let locale = document.locales[id] else {
                throw SnapshotCatalogError.missingLocale(id)
            }
            try validateModels(Set(locale.translations.keys), expected: expectedModels, locale: id)
            guard !locale.translations.values.contains(where: isBlank) else {
                throw SnapshotCatalogError.emptyTranslation(id)
            }
            guard Set(locale.translations.values).count == expectedModels.count else {
                throw SnapshotCatalogError.duplicateTranslations(id)
            }
            if let extensionTranslations = locale.extensionTranslations {
                let extensionID = "\(id)/extension"
                try validateModels(Set(extensionTranslations.keys), expected: expectedModels, locale: extensionID)
                guard !extensionTranslations.values.contains(where: isBlank),
                      Set(extensionTranslations.values).count == expectedModels.count
                else {
                    throw SnapshotCatalogError.duplicateTranslations(extensionID)
                }
                try validateRequired(
                    terms: locale.extensionRequiredTerms ?? [],
                    concepts: locale.extensionRequiredConcepts ?? [],
                    in: extensionTranslations.values,
                    locale: extensionID
                )
            }
            guard !isBlank(locale.grammarExplanation) else {
                throw SnapshotCatalogError.emptyGrammarExplanation(id)
            }
            guard locale.realtimeTranslations.count == 3,
                  !locale.realtimeTranslations.contains(where: isBlank)
            else {
                throw SnapshotCatalogError.invalidRealtimeTranslations(id)
            }
            try validateRequired(
                terms: locale.requiredTerms,
                concepts: locale.requiredConcepts,
                in: locale.translations.values,
                locale: id
            )
        }
    }

    private static func isBlank(_ text: String) -> Bool {
        text.whitespaceTrimmed.isEmpty
    }

    private static func validateModels(_ actual: Set<String>, expected: Set<String>, locale: String) throws {
        guard actual == expected else {
            throw SnapshotCatalogError.invalidModels(
                locale: locale,
                missing: expected.subtracting(actual).sorted(),
                unexpected: actual.subtracting(expected).sorted()
            )
        }
    }

    private static func validateRequired(
        terms: [String],
        concepts: [[String]],
        in translations: Dictionary<String, String>.Values,
        locale: String
    ) throws {
        for translation in translations {
            guard terms.allSatisfy(translation.contains) else {
                throw SnapshotCatalogError.missingRequiredTerm(locale: locale, translation: translation)
            }
            guard concepts.allSatisfy({ $0.contains(where: translation.contains) }) else {
                throw SnapshotCatalogError.missingRequiredConcept(locale: locale, translation: translation)
            }
        }
    }

    private static func validateMacScenes(_ scenes: SnapshotMacSceneConfiguration, locale: String) throws {
        let realtime = RealtimeTranslationProvider.appleTranslationRealtime.rawValue
        let firstProvider = locale == "ms" ? realtime : RealtimeTranslationProvider.appleTranslator.rawValue
        let expectedLanes = [
            (RecognitionModelDescriptor.appleSpeech.id, firstProvider),
            (RecognitionModelDescriptor.nemotronStreaming1120.id, realtime),
            (RecognitionModelDescriptor.nemotronStreaming560.id, realtime),
        ]
        let actualLanes = scenes.realtimeLanes.map { ($0.recognitionModelID, $0.translationProviderID) }
        guard actualLanes.elementsEqual(expectedLanes, by: { $0.0 == $1.0 && $0.1 == $1.1 }),
              scenes.realtimeLanes.allSatisfy({
                  !$0.segments.isEmpty &&
                      $0.segments.allSatisfy { !isBlank($0.source) && !isBlank($0.translation) }
              })
        else {
            throw SnapshotCatalogError.invalidMacRealtimeLanes(locale)
        }
        guard scenes.conversation.messages.contains(where: { $0.role == "user" }),
              scenes.conversation.messages.contains(where: { $0.role == "assistant" })
        else {
            throw SnapshotCatalogError.invalidMacConversation(locale)
        }
        let history = scenes.history
        guard !isBlank(history.sourceText),
              !isBlank(history.resultText),
              !isBlank(history.annotation),
              !history.sidebarRecords.isEmpty,
              history.sidebarRecords.allSatisfy({ !isBlank($0.sourceText) && !isBlank($0.resultText) }),
              history.chatMessages.contains(where: { $0.role == "user" }),
              history.chatMessages.contains(where: { $0.role == "assistant" })
        else {
            throw SnapshotCatalogError.invalidMacHistory(locale)
        }
    }

    private static let document: SnapshotCatalogDocument = {
        for bundle in [Bundle(for: SnapshotBundleToken.self), Bundle.main] {
            if let url = bundle.url(forResource: "SnapshotTranslations", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(SnapshotCatalogDocument.self, from: data)
            {
                return decoded
            }
        }
        preconditionFailure("SnapshotTranslations.json is missing from the app bundle")
    }()
}

public enum SnapshotCatalogError: Error, Equatable {
    case invalidLocaleCount(Int)
    case missingLocale(String)
    case invalidModels(locale: String, missing: [String], unexpected: [String])
    case emptyTranslation(String)
    case duplicateTranslations(String)
    case emptyGrammarExplanation(String)
    case invalidRealtimeTranslations(String)
    case missingRequiredTerm(locale: String, translation: String)
    case missingRequiredConcept(locale: String, translation: String)
    case missingMacScenes(String)
    case invalidMacRealtimeLanes(String)
    case invalidMacConversation(String)
    case invalidMacHistory(String)
}

private final class SnapshotBundleToken {}

private struct SnapshotCatalogDocument: Decodable {
    let version: Int
    let sourceText: String
    let writingPolishedText: String
    let writingPolishedResults: [String: String]
    let realtimeSourceTexts: [String]
    let modelOrder: [String]
    let localeOrder: [String]
    let grammar: SnapshotGrammarFixture
    let macScenes: [String: SnapshotMacSceneConfiguration]
    let locales: [String: SnapshotLocaleFixture]
}

private struct SnapshotGrammarFixture: Decodable {
    let sourceText: String
    let correctedText: String
}

private struct SnapshotLocaleFixture: Decodable {
    let appleLanguage: String
    let appleLocale: String
    let targetLanguage: String
    let targetLanguageLabel: String
    let documentTitle: String
    let extensionTitle: String
    let grammarExplanation: String
    let realtimeTranslations: [String]
    let sourceText: String?
    let extensionSourceText: String?
    let requiredTerms: [String]
    let requiredConcepts: [[String]]
    let extensionRequiredTerms: [String]?
    let extensionRequiredConcepts: [[String]]?
    let translations: [String: String]
    let extensionTranslations: [String: String]?
}
