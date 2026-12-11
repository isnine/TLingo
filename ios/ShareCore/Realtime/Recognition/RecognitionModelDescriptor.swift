import Foundation
import Speech

public enum RecognitionModelRuntime: String, Equatable, Sendable {
    case appleSpeech
    case coreML
    case fluidAudio
    case mossOffline
    case onnx
    case geminiTranscribeLive
}

public enum RecognitionModelPlatform: String, Equatable, Hashable, Sendable {
    case iOS
    case macOS
}

public struct RecognitionModelDirectDownload: Equatable, Sendable {
    public let url: URL
    public let sha256: String
    public let expectedByteCount: Int64?

    public init(url: URL, sha256: String, expectedByteCount: Int64? = nil) {
        self.url = url
        self.sha256 = sha256
        self.expectedByteCount = expectedByteCount
    }
}

public enum RecognitionFluidAudioModel: String, Equatable, Sendable {
    case cohereTranscribe2Nano
}

public enum RecognitionModelDownloadSource: Equatable, Sendable {
    case apple
    case huggingFace

    public var title: String {
        switch self {
        case .apple: String(localized: "Accelerated CDN")
        case .huggingFace: "Hugging Face"
        }
    }
}

public enum RecognitionModelDownload: Equatable, Sendable {
    case directFile(RecognitionModelDirectDownload)
    case fluidAudio(RecognitionFluidAudioModel)
    case huggingFace(repoID: String)
}

public struct RecognitionModelDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let runtime: RecognitionModelRuntime
    public let supportedPlatforms: Set<RecognitionModelPlatform>
    public let supportedLanguageIDs: [String]
    public let sampleRate: Int
    public let sizeDisplayName: String
    public let isExperimental: Bool
    public let requiresAppleSilicon: Bool
    public let download: RecognitionModelDownload?
    public let license: String?

    public init(
        id: String,
        title: String,
        subtitle: String,
        runtime: RecognitionModelRuntime,
        supportedPlatforms: Set<RecognitionModelPlatform>,
        supportedLanguageIDs: [String],
        sampleRate: Int,
        sizeDisplayName: String,
        isExperimental: Bool = false,
        requiresAppleSilicon: Bool = false,
        download: RecognitionModelDownload?,
        license: String?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.runtime = runtime
        self.supportedPlatforms = supportedPlatforms
        self.supportedLanguageIDs = supportedLanguageIDs
        self.sampleRate = sampleRate
        self.sizeDisplayName = sizeDisplayName
        self.isExperimental = isExperimental
        self.requiresAppleSilicon = requiresAppleSilicon
        self.download = download
        self.license = license
    }

    public var isOfflineOnly: Bool {
        runtime == .mossOffline
    }

    public var isAvailableOnCurrentPlatform: Bool {
        supportedPlatforms.contains(.current)
    }

    public var isSupportedOnCurrentDevice: Bool {
        isAvailableOnCurrentPlatform && (!requiresAppleSilicon || RecognitionModelPlatform.isAppleSilicon)
    }

    public var languageSummary: String {
        if supportedLanguageIDs.isEmpty {
            return String(localized: "System languages")
        }
        if supportedLanguageIDs.count == 1, let languageID = supportedLanguageIDs.first {
            return String(localized: "\(Self.localizedLanguageName(for: languageID)) only")
        }
        return String(localized: "\(supportedLanguageIDs.count) languages")
    }

    public var recommendationText: String {
        switch id {
        case Self.appleSpeech.id:
            return String(localized: "Use for system-default recognition.")
        case Self.cohereTranscribe2Nano.id:
            return String(
                localized: "Use for accurate on-device captions, voice input, and history improvement across 14 languages."
            )
        default:
            return subtitle
        }
    }

    public var isRecommended: Bool {
        id == Self.cohereTranscribe2Nano.id
    }

    public var limitsText: String {
        "\(languageSummary) · \(sizeDisplayName)"
    }

    public static func unsupportedSourceLanguageMessage(modelTitle: String, languageName: String) -> String {
        String(localized: "\(modelTitle) does not support \(languageName). Choose another model or change the source language.")
    }

    public func supports(sourceLanguage: SourceLanguageOption) -> Bool {
        sourceLanguage == .auto || supports(languageID: sourceLanguage.rawValue)
    }

    public func supports(languageID: String) -> Bool {
        let supported: Set<String> = if !supportedLanguageIDs.isEmpty {
            Set(supportedLanguageIDs.map(Self.normalizedLanguageID))
        } else if runtime == .appleSpeech || runtime == .geminiTranscribeLive {
            Self.commonLanguageIDs.union(Self.appleSpeechLanguageIDs)
        } else {
            // Unlisted models were validated against the common list before the full catalog existed.
            Self.commonLanguageIDs
        }
        let normalized = Self.normalizedLanguageID(languageID)
        guard !supported.contains(normalized) else { return true }
        guard let base = normalized.split(separator: "-").first.map(String.init) else {
            return false
        }
        return supported.contains(base)
    }

    /// Languages `SFSpeechRecognizer` adds beyond the common list; Apple Speech falls back to it.
    private static let appleSpeechLanguageIDs: Set<String> = Set(
        SFSpeechRecognizer.supportedLocales().compactMap { $0.language.languageCode?.identifier }
    )

    private static let commonLanguageIDs = Set(LanguageCatalog.commonCodes.map(normalizedLanguageID))

    private static func normalizedLanguageID(_ languageID: String) -> String {
        languageID.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func localizedLanguageName(for languageID: String) -> String {
        Locale.current.localizedString(forIdentifier: normalizedLanguageID(languageID)) ?? languageID
    }
}

public extension RecognitionModelRuntime {
    var isLocalStreamingRuntime: Bool {
        self == .fluidAudio
    }

    /// Runs outside TLingo's memory (system speech service or a cloud API), so memory pressure doesn't block it.
    var runsOutsideAppMemory: Bool {
        self == .appleSpeech || self == .geminiTranscribeLive
    }

    var title: String {
        switch self {
        case .appleSpeech:
            return "Apple"
        case .coreML:
            return "Core ML"
        case .fluidAudio:
            return "FluidAudio"
        case .mossOffline:
            return "MLX"
        case .onnx:
            return "ONNX"
        case .geminiTranscribeLive:
            return "Gemini"
        }
    }
}

public extension RecognitionModelPlatform {
    static var current: RecognitionModelPlatform {
        #if os(macOS)
            return .macOS
        #else
            return .iOS
        #endif
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
            return true
        #else
            return false
        #endif
    }
}

public extension RecognitionModelDescriptor {
    static let appleSpeech = RecognitionModelDescriptor(
        id: "apple-speech",
        title: String(localized: "Apple Speech"),
        subtitle: String(localized: "Built-in system recognizer"),
        runtime: .appleSpeech,
        supportedPlatforms: [.iOS, .macOS],
        supportedLanguageIDs: [],
        sampleRate: 16000,
        sizeDisplayName: String(localized: "Built-in"),
        download: nil,
        license: nil
    )

    static let mossTranscribeDiarize = RecognitionModelDescriptor(
        id: "moss-transcribe-diarize",
        title: "MOSS Diarization",
        subtitle: "Imported audio transcription with speaker separation.",
        runtime: .mossOffline,
        supportedPlatforms: [.macOS],
        supportedLanguageIDs: [],
        sampleRate: 16000,
        sizeDisplayName: "1.83 GB",
        isExperimental: true,
        requiresAppleSilicon: true,
        download: nil,
        license: nil
    )

    static let geminiTranscribeLive = RecognitionModelDescriptor(
        id: "gemini-3.5-transcribe-live",
        title: "Gemini Transcribe Live 1",
        subtitle: "Cloud streaming speech recognition for 85+ languages.",
        runtime: .geminiTranscribeLive,
        supportedPlatforms: [.iOS, .macOS],
        supportedLanguageIDs: [],
        sampleRate: 16000,
        sizeDisplayName: "",
        download: nil,
        license: nil
    )

    static let cohereTranscribe2Nano = RecognitionModelDescriptor(
        id: "cohere-transcribe-2.0-nano",
        title: "Cohere Transcribe 2 Nano",
        subtitle: "Accurate on-device multilingual ASR for 14 languages, powered by FluidAudio.",
        runtime: .fluidAudio,
        supportedPlatforms: [.iOS, .macOS],
        supportedLanguageIDs: ["en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko"],
        sampleRate: 16000,
        sizeDisplayName: "558.2 MiB",
        isExperimental: false,
        requiresAppleSilicon: true,
        download: .fluidAudio(.cohereTranscribe2Nano),
        license: "Apache-2.0"
    )
}
