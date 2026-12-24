//
//  OnboardingLiveTranslator.swift
//  ShareCore
//

import Foundation

/// Translates one sentence with the free models for the typewriter on the first onboarding page.
public enum OnboardingLiveTranslator {
    public struct Languages: Equatable, Sendable {
        public let sourceCode: String?
        public let target: TargetLanguageOption
    }

    /// Foreign text goes to the reader's language. Text already in that language goes to `foreignCode`,
    /// the language on the previous sheet, so typing one's own language never prints the same sentence back.
    public static func languages(
        of text: String,
        preferredTarget: TargetLanguageOption,
        foreignCode: String,
        appLanguageIdentifier: String = TargetLanguageOption.appLanguageIdentifier,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Languages {
        let sourceCode = SourceLanguageDetector.resolveAutoSourceCode(
            text: text, targetCode: nil, preferredLanguages: preferredLanguages
        )
        let reader = preferredTarget == .appLanguage
            ? TargetLanguageOption.matchCandidates(
                appLanguageIdentifier: appLanguageIdentifier, preferredLanguages: []
            ).first ?? .english
            : preferredTarget
        if let sourceCode, SourceLanguageDetector.detectionLanguagesAreEquivalent(sourceCode, reader.rawValue),
           let foreign = TargetLanguageOption(rawValue: foreignCode)
        {
            return Languages(sourceCode: sourceCode, target: foreign)
        }
        return Languages(sourceCode: sourceCode, target: reader)
    }

    /// Reports the text so far for each model, then its result. Cancel the surrounding task to stop.
    public static func translate(
        _ text: String,
        languages: Languages,
        models: [ModelConfig],
        onPartial: @escaping @Sendable (_ modelID: String, _ text: String) -> Void,
        onResult: @escaping @MainActor @Sendable (ModelExecutionResult) -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            if models.contains(.microsoftTranslate),
               let targetCode = MicrosoftTranslateService.translatorCode(for: languages.target.rawValue)
            {
                group.addTask {
                    let result = await MicrosoftTranslateService.shared.translate(
                        text: text,
                        sourceCode: languages.sourceCode.flatMap(MicrosoftTranslateService.translatorCode(for:)),
                        targetCode: targetCode
                    )
                    guard !Task.isCancelled else { return }
                    await onResult(result)
                }
            }
            let cloudModels = models.filter(\.isCloudModel)
            if !cloudModels.isEmpty,
               let action = BuiltInActionCatalog.actions.first(where: { $0.id == BuiltInActionCatalog.translateActionID })
            {
                group.addTask {
                    _ = await LLMService.shared.perform(
                        text: text,
                        with: action,
                        models: cloudModels,
                        targetLanguageDescriptor: languages.target.promptDescriptor,
                        sourceLanguageDescriptor: languages.sourceCode
                            .flatMap(SourceLanguageOption.init(rawValue:))?.promptDescriptor ?? "",
                        partialHandler: { modelID, update in
                            if case let .text(partial) = update {
                                onPartial(modelID, partial)
                            }
                        },
                        completionHandler: onResult
                    )
                }
            }
        }
    }
}
