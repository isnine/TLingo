import Foundation
import os

/// Translates recognized history segments one by one, keeping the ones that fail untranslated.
enum RealtimeHistoryTranscriptTranslator {
    private static let attemptLimit = 2
    private static let retryDelay: Duration = .milliseconds(300)
    private static let logger = Logger(category: "RealtimeHistory")

    /// `translateText` defaults to the installed Apple translation languages.
    static func translate(
        _ segments: [RealtimeHistoryTranscriptSegment],
        sourceLanguage: SourceLanguageOption,
        targetLanguage: TargetLanguageOption,
        translateText: ((String) async throws -> String)? = nil,
        onSegmentTranslated: (RealtimeHistoryTranscriptSegment) async -> Void = { _ in }
    ) async throws -> [RealtimeHistoryTranscriptSegment] {
        try Task.checkCancellation()
        let isSameLanguage = sourceLanguage.rawValue == targetLanguage.rawValue
        let translateText = translateText ?? { text in
            try await AppleTranslationService.shared.translateRealtimeSentencesWithInstalledLanguages(
                text: text,
                source: sourceLanguage.localeLanguage,
                target: targetLanguage.localeLanguage
            ).response.get()
        }

        var translated: [RealtimeHistoryTranscriptSegment] = []
        for segment in segments {
            try Task.checkCancellation()
            var segment = segment
            var lastError: Error?
            if isSameLanguage {
                segment.translatedText = segment.text
            }
            for attempt in 1 ... attemptLimit where !isSameLanguage {
                do {
                    segment.translatedText = try await translateText(segment.text).whitespaceTrimmed
                    try Task.checkCancellation()
                    lastError = nil
                    break
                } catch let error as CancellationError {
                    throw error
                } catch {
                    lastError = error
                    if attempt < attemptLimit {
                        try await Task.sleep(for: retryDelay)
                    }
                }
            }
            if let lastError {
                logger.warning(
                    """
                    Translation skipped segment=\(segment.id.uuidString, privacy: .public) \
                    attempts=\(attemptLimit, privacy: .public) \
                    error=\(String(describing: lastError), privacy: .public)
                    """
                )
            }
            try Task.checkCancellation()
            translated.append(segment)
            await onSegmentTranslated(segment)
        }
        return translated
    }
}
