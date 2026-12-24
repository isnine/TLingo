import Foundation
import os

private let logger = os.Logger(category: "MicrosoftTranslate")

public final class MicrosoftTranslateService: Sendable {
    public static let shared = MicrosoftTranslateService()
    private let session: URLSession

    public init(session: URLSession = NetworkSession.shared) {
        self.session = session
    }

    /// Microsoft Translator code for an app language code, or nil when Microsoft does not support it.
    public static func translatorCode(for code: String) -> String? {
        let mapped: String = switch code {
        case "en-GB", "en-US": "en"
        case "pt-BR": "pt"
        case "zh", "zh-CN", "zh-SG": "zh-Hans"
        case "zh-TW", "zh-HK", "zh-MO": "zh-Hant"
        case "sr": "sr-Cyrl"
        case "mn": "mn-Cyrl"
        case "ckb": "ku"
        case "ku": "kmr"
        case "ny": "nya"
        case "rn": "run"
        case "lg": "lug"
        case "kok": "gom"
        case "hmn": "mww"
        default: code
        }
        return supportedCodes.contains(mapped) ? mapped : nil
    }

    /// From https://api.cognitive.microsofttranslator.com/languages?api-version=3.0&scope=translation
    private static let supportedCodes: Set<String> = [
        "af", "am", "ar", "as", "az", "ba", "be", "bg", "bho", "bn", "bo", "brx", "bs", "ca", "cs", "cy",
        "da", "de", "doi", "dsb", "dv", "el", "en", "es", "es-MX", "et", "eu", "fa", "fi", "fil", "fj",
        "fo", "fr", "fr-CA", "ga", "gl", "gom", "gu", "ha", "he", "hi", "hne", "hr", "hsb", "ht", "hu",
        "hy", "id", "ig", "ikt", "is", "it", "iu", "iu-Latn", "ja", "ka", "kk", "km", "kmr", "kn", "ko",
        "ks", "ku", "ky", "lb", "ln", "lo", "lt", "lug", "lv", "lzh", "mai", "mg", "mi", "mk", "ml",
        "mn-Cyrl", "mn-Mong", "mni", "mr", "ms", "mt", "mww", "my", "nb", "ne", "nl", "nso", "nya", "or",
        "otq", "pa", "pl", "prs", "ps", "pt", "pt-PT", "ro", "ru", "run", "rw", "sd", "si", "sk", "sl",
        "sm", "sn", "so", "sq", "sr-Cyrl", "sr-Latn", "st", "sv", "sw", "ta", "te", "th", "ti", "tk",
        "tlh-Latn", "tlh-Piqd", "tn", "to", "tr", "tt", "ty", "ug", "uk", "ur", "uz", "vi", "xh", "yo",
        "yua", "yue", "zh-Hans", "zh-Hant", "zu",
    ]

    /// The Worker rejects longer text.
    private static let maximumLength = 50000

    /// `partialHandler` gets the text translated so far when the source is long enough to need several requests.
    public func translate(
        text: String, sourceCode: String?, targetCode: String,
        timingTrace: TranslationTimingTrace? = nil,
        partialHandler: (@Sendable (String) -> Void)? = nil
    ) async -> ModelExecutionResult {
        let start = Date()
        do {
            let segments = text.utf16.count <= Self.maximumLength ? SegmentedTranslation.segments(of: text) : []
            let translated = if segments.count > 1 {
                try await SegmentedTranslation.translate(segments, onPartial: partialHandler) { index, segment, _ in
                    try await self.requestTranslation(
                        of: segment, sourceCode: sourceCode, targetCode: targetCode,
                        timingTrace: index == 0 ? timingTrace : nil
                    )
                }
            } else {
                try await requestTranslation(
                    of: text, sourceCode: sourceCode, targetCode: targetCode, timingTrace: timingTrace
                )
            }
            timingTrace?.recordOutputCharacters(translated.count)
            return ModelExecutionResult(
                modelID: ModelConfig.microsoftTranslateID,
                duration: Date().timeIntervalSince(start), response: .success(translated),
                upstreamTTFB: timingTrace?.snapshot().upstreamHeaderMilliseconds.map { $0 / 1000.0 },
                clientToAzureLatency: timingTrace?.clientHeaderOverhead
            )
        } catch {
            if !Task.isCancelled {
                logger.error("Translation failed: \(error.logSummary, privacy: .public)")
            }
            return ModelExecutionResult(
                modelID: ModelConfig.microsoftTranslateID,
                duration: Date().timeIntervalSince(start), response: .failure(error)
            )
        }
    }

    private func requestTranslation(
        of text: String, sourceCode: String?, targetCode: String, timingTrace: TranslationTimingTrace?
    ) async throws -> String {
        var request = URLRequest.cloudWorker("/translate/microsoft")
        request.timeoutInterval = 20
        if let timingTrace {
            request.setValue(timingTrace.requestID, forHTTPHeaderField: "X-Request-ID")
        }
        var body = ["text": text, "targetCode": targetCode]
        body["sourceCode"] = sourceCode
        request.httpBody = try JSONEncoder().encode(body)
        timingTrace?.mark(.requestPrepared)
        let (data, response) = try await session.data(for: request)
        let http = try response.asHTTP()
        timingTrace?.receiveHeaders(http)
        timingTrace?.mark(.streamFinished)
        guard http.isSuccess else { throw HTTPStatusError(statusCode: http.statusCode, body: data) }
        let translated = try JSONDecoder().decode(TranslationResponse.self, from: data).text
        guard !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        timingTrace?.receiveContent()
        timingTrace?.mark(.firstUsefulContent)
        return translated
    }

    private struct TranslationResponse: Decodable {
        let text: String
    }
}
