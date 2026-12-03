import Foundation
import os

public enum RealtimeTranslationProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case appleTranslator = "apple_translator"
    case appleTranslationRealtime = "apple_translation_realtime"
    case transcriptionOnly = "none"
    case geminiLiveTranslate = "gemini_live_translate"

    public static let `default`: RealtimeTranslationProvider = .appleTranslator

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .appleTranslator:
            return String(localized: "Apple Translator")
        case .appleTranslationRealtime:
            return String(localized: "Apple Translation Realtime")
        case .transcriptionOnly:
            return String(localized: "Transcription Only")
        case .geminiLiveTranslate:
            return "Gemini Live Translate"
        }
    }

    public var systemImage: String {
        switch self {
        case .appleTranslator:
            return "translate"
        case .appleTranslationRealtime:
            return "captions.bubble.fill"
        case .transcriptionOnly:
            return "text.alignleft"
        case .geminiLiveTranslate:
            return "waveform"
        }
    }

    public var usesAppleTextTranslation: Bool {
        switch self {
        case .appleTranslator, .appleTranslationRealtime:
            return true
        case .transcriptionOnly, .geminiLiveTranslate:
            return false
        }
    }

    /// Recognizes and translates the audio stream in one cloud session instead of translating text.
    public var streamsSpeechTranslation: Bool {
        self == .geminiLiveTranslate
    }

    public var requiresPremium: Bool {
        model.isPremium
    }

    public var performsTranslation: Bool {
        self != .transcriptionOnly
    }

    public var isAvailableOnCurrentOS: Bool {
        switch self {
        case .appleTranslationRealtime:
            // Retired from selection; the case stays so stored lanes and history still decode.
            return false
        case .appleTranslator, .transcriptionOnly:
            return true
        case .geminiLiveTranslate:
            #if os(iOS)
                return true
            #else
                return false
            #endif
        }
    }

    public static var availableCases: [RealtimeTranslationProvider] {
        allCases.filter(\.isAvailableOnCurrentOS)
    }

    public var modelID: String {
        model.id
    }

    public var model: ModelConfig {
        switch self {
        case .appleTranslator:
            return .appleTranslate
        case .appleTranslationRealtime:
            return ModelConfig(
                id: "apple-translation-realtime",
                displayName: "Apple Translation Realtime",
                isDefault: true,
                isPremium: false
            )
        case .transcriptionOnly:
            return ModelConfig(
                id: rawValue,
                displayName: "Transcription Only",
                isDefault: true,
                isPremium: false
            )
        case .geminiLiveTranslate:
            return ModelConfig(
                id: "gemini-4-live-translate",
                displayName: "Gemini 4 Live Translate",
                isDefault: false,
                isPremium: true
            )
        }
    }
}

enum RealtimeLanguageMatcher {
    static func matches(_ source: Locale.Language, _ target: Locale.Language) -> Bool {
        SourceLanguageDetector.languagesAreSame(
            source.maximalIdentifier,
            target.maximalIdentifier
        )
    }
}

enum RealtimeTranslationError: Error {
    case transcriptionOnly
    case streamsSpeechTranslation
}

enum RealtimeTranslationService {
    static func translate(_ request: RealtimeTextTranslationRequest) async throws -> ModelExecutionResult {
        let signposter = PerformanceSignposts.signposter
        let interval = signposter.beginInterval(
            "Realtime Translation",
            id: signposter.makeSignpostID(),
            "\(request.provider.rawValue, privacy: .public)"
        )
        defer { signposter.endInterval("Realtime Translation", interval) }
        switch request.provider {
        case .appleTranslator:
            return try await AppleTranslationService.shared.translateSentencesWithInstalledLanguages(
                text: request.translationText,
                source: request.source,
                target: request.targetLanguage.localeLanguage
            )
        case .appleTranslationRealtime:
            return try await AppleTranslationService.shared.translateRealtimeSentencesWithInstalledLanguages(
                text: request.translationText,
                source: request.source,
                target: request.targetLanguage.localeLanguage
            )
        case .transcriptionOnly:
            throw RealtimeTranslationError.transcriptionOnly
        case .geminiLiveTranslate:
            throw RealtimeTranslationError.streamsSpeechTranslation
        }
    }
}
