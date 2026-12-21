import Foundation
import Translation

/// Turns errors into what the user reads.
extension RealtimeSessionStore {
    func handleErrorMessage(_ message: String) {
        logRealtime("errorMessage \(message)")
        errorMessage = message
        statusText = String(localized: "Error")
    }

    func handleStartFailure(_ error: Error) {
        handleErrorMessage(Self.describe(error))
        startFailureAlert = Self.startFailureAlert(for: error)
    }

    func handleRuntimeFailure(_ error: Error, context: String) async {
        guard !error.isCancellation else { return }
        if isStarting, !isStopping {
            // start() surfaces it before marking the session running.
            pendingStartFailure = pendingStartFailure ?? error
            logRealtime("runtimeFailure deferred to start context=\(context)")
            return
        }
        guard isRunning, !isStopping else {
            logRealtime(
                "runtimeFailure ignored context=\(context) running=\(isRunning) stopping=\(isStopping)"
            )
            return
        }

        let alert = Self.startFailureAlert(for: error)
        logRealtime("runtimeFailure context=\(context) \(alert.message)")
        await stop()
        handleErrorMessage(alert.message)
        startFailureAlert = alert
    }

    nonisolated static func startFailureAlertMessage(for error: Error) -> String {
        describe(error)
    }

    public nonisolated static func realtimeErrorDescription(for error: Error) -> String {
        describe(error)
    }

    nonisolated static func startFailureAlert(for error: Error) -> RealtimeStartFailureAlert {
        RealtimeStartFailureAlert(
            title: String(localized: "Realtime Failed"),
            message: startFailureAlertMessage(for: error),
            offersAppleTranslationDownload: {
                if case .languagePackNotInstalled? = error as? LocalProviderError {
                    return true
                }
                return false
            }()
        )
    }

    nonisolated static func appleTranslateLanguagePreflightFailure(
        status: LanguageAvailability.Status,
        languagePair: String
    ) -> LocalProviderError? {
        switch status {
        case .installed:
            return nil
        case .supported:
            return .languagePackNotInstalled(languagePair: languagePair)
        case .unsupported:
            return .translationFailed(AppleTranslationErrorFormatter.withLanguagePair(
                "Apple Translate does not support this language pair.",
                languagePair: languagePair
            ))
        @unknown default:
            return .translationFailed(AppleTranslationErrorFormatter.withLanguagePair(
                "Apple Translate could not confirm this language pair is installed.",
                languagePair: languagePair
            ))
        }
    }

    static func translationErrorMessage(
        _ error: Error,
        source: Locale.Language?,
        target: TargetLanguageOption,
        provider: RealtimeTranslationProvider
    ) -> String {
        switch provider {
        case .appleTranslator, .appleTranslationRealtime:
            return AppleTranslationErrorFormatter.describe(error, source: source, target: target)
        case .transcriptionOnly, .geminiLiveTranslate:
            return describe(error)
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == "kLSRErrorDomain", nsError.code == 300 {
            return appendNSErrorDetails(to: """
            Apple Speech failed to initialize the recognizer. \
            Restart the device or change the source language.
            """, nsError: nsError)
        }
        if nsError.domain == "SFSpeechErrorDomain", nsError.code == 4 {
            return appendNSErrorDetails(
                to: "Apple Speech could not load the recognition model for the selected source language.",
                nsError: nsError
            )
        }
        let baseMessage: String
        if let localized = error as? LocalizedError {
            let description = localized.errorDescription ?? ""
            if !description.isEmpty {
                baseMessage = description
            } else {
                baseMessage = error.localizedDescription
            }
        } else {
            baseMessage = error.localizedDescription
        }

        guard !(error is LocalizedError) else { return baseMessage }
        return appendNSErrorDetails(to: baseMessage, nsError: nsError)
    }

    nonisolated static func appendNSErrorDetails(to message: String, nsError: NSError) -> String {
        var details: [String] = []
        if !nsError.domain.isEmpty, !message.contains(nsError.domain) {
            details.append("Error: \(nsError.domain) \(nsError.code)")
        }
        if let reason = nsError.localizedFailureReason, !reason.isEmpty, !message.contains(reason) {
            details.append("Reason: \(reason)")
        }
        if let suggestion = nsError.localizedRecoverySuggestion, !suggestion.isEmpty, !message.contains(suggestion) {
            details.append("Suggestion: \(suggestion)")
        }
        guard !details.isEmpty else { return message }
        return ([message] + details).joined(separator: "\n\n")
    }
}
