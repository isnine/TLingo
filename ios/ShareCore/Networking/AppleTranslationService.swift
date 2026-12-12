//
//  AppleTranslationService.swift
//  ShareCore
//
//  Created by Codex on 2025/01/05.
//

import Foundation
import os
import SwiftUI
import Translation

private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "AppleTranslation")

public enum AppleTranslationAvailabilityStrategy: Hashable, Sendable {
    case automatic
    case lowLatency
}

private final class AppleTranslationTimeoutState<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var operationTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var isResolved = false

    func setContinuation(_ continuation: CheckedContinuation<T, Error>) {
        let resolved = lock.withLock {
            if !isResolved {
                self.continuation = continuation
            }
            return isResolved
        }
        if resolved {
            continuation.resume(throwing: CancellationError())
        }
    }

    func setOperationTask(_ task: Task<Void, Never>) {
        if !storeIfUnresolved({ operationTask = task }) {
            task.cancel()
        }
    }

    func setTimeoutTask(_ task: Task<Void, Never>) {
        if !storeIfUnresolved({ timeoutTask = task }) {
            task.cancel()
        }
    }

    /// Runs `store` unless already resolved; returns whether it ran.
    private func storeIfUnresolved(_ store: () -> Void) -> Bool {
        lock.withLock {
            guard !isResolved else { return false }
            store()
            return true
        }
    }

    /// Marks the state resolved and hands back what was pending, or nil if it was already resolved.
    private func takePending() -> (
        continuation: CheckedContinuation<T, Error>?,
        operation: Task<Void, Never>?,
        timeout: Task<Void, Never>?
    )? {
        lock.withLock {
            guard !isResolved else { return nil }
            isResolved = true
            defer {
                continuation = nil
                operationTask = nil
                timeoutTask = nil
            }
            return (continuation, operationTask, timeoutTask)
        }
    }

    @discardableResult
    func resolve(with result: Result<T, Error>) -> Bool {
        guard let pending = takePending() else { return false }
        pending.timeout?.cancel()
        pending.continuation?.resume(with: result)
        return true
    }

    func cancel() {
        guard let pending = takePending() else { return }
        pending.operation?.cancel()
        pending.timeout?.cancel()
        pending.continuation?.resume(throwing: CancellationError())
    }
}

/// Service for using Apple's system Translation API
/// Note: TranslationSession can only be obtained via SwiftUI's .translationTask() modifier
public final class AppleTranslationService: @unchecked Sendable {
    public static let shared = AppleTranslationService()

    public static let operationTimeoutSeconds = 60

    private init() {}

    // MARK: - Availability

    /// Check if Apple Translation is available on this device
    public var isAvailable: Bool {
        true
    }

    /// Returns the availability status message
    public var availabilityStatus: String {
        isAvailable
            ? NSLocalizedString("Ready to use", comment: "Apple Translation available status")
            : NSLocalizedString("Requires iOS 17.4+ or macOS 14.4+", comment: "Apple Translation unavailable status")
    }

    // MARK: - Language Availability

    /// Check whether a specific language pair is available for translation.
    public func languageAvailabilityStatus(
        source: Locale.Language?,
        target: Locale.Language,
        strategy: AppleTranslationAvailabilityStrategy = .automatic
    ) async throws -> LanguageAvailability.Status {
        if ChineseScriptConverter(source: source, target: target) != nil {
            return .installed
        }
        let availability: LanguageAvailability
        if #available(iOS 26.4, macOS 26.4, *), strategy == .lowLatency {
            availability = LanguageAvailability(preferredStrategy: .lowLatency)
        } else {
            availability = LanguageAvailability()
        }
        let sourceDesc = source?.minimalIdentifier ?? "auto"
        let targetDesc = target.minimalIdentifier
        if let source {
            let status = try await Self.withOperationTimeout(operationName: "languageAvailabilityStatus") {
                await availability.status(from: source, to: target)
            }
            if status != .installed && status != .supported {
                logger
                    .error(
                        """
                        languageAvailabilityStatus: \(sourceDesc, privacy: .public) → \
                        \(targetDesc, privacy: .public) = \(String(describing: status), privacy: .public)
                        """
                    )
            }
            return status
        }
        // When source is nil we rely on auto-detection; just check the target is in supported languages.
        let supported = try await Self.withOperationTimeout(operationName: "supportedLanguages") {
            await availability.supportedLanguages
        }
        if supported.contains(where: {
            SourceLanguageDetector.languagesAreSame($0.minimalIdentifier, target.minimalIdentifier)
        }) {
            return .supported
        }
        logger.error("languageAvailabilityStatus: target \(targetDesc, privacy: .public) not in supported list (auto source)")
        return .unsupported
    }

    /// `LanguageAvailability` can transiently report an installed pair as `.supported` on macOS;
    /// a short translation through an installed session tells the two apart without a download prompt.
    public func canTranslateWithInstalledSession(
        source: Locale.Language,
        target: Locale.Language,
        strategy: AppleTranslationAvailabilityStrategy
    ) async -> Bool {
        do {
            _ = try await Self.withOperationTimeout(operationName: "installedSessionProbe") {
                let session = if #available(iOS 26.4, macOS 26.4, *), strategy == .lowLatency {
                    TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency)
                } else {
                    TranslationSession(installedSource: source, target: target)
                }
                _ = try await session.translate("OK")
            }
            return true
        } catch {
            logger.error("installedSessionProbe failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    // MARK: - Installed Languages

    /// Returns the set of `TargetLanguageOption`s whose translation language packs
    /// are installed on this device (checked as pairs with English).
    public func refreshInstalledLanguages() async -> Set<TargetLanguageOption> {
        do {
            return try await Self.withOperationTimeout(operationName: "refreshInstalledLanguages") {
                await self.refreshInstalledLanguagesWithoutTimeout()
            }
        } catch is CancellationError {
            return []
        } catch {
            logger.error("refreshInstalledLanguages failed: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private func refreshInstalledLanguagesWithoutTimeout() async -> Set<TargetLanguageOption> {
        let availability = LanguageAvailability()
        let english = Locale.Language(identifier: "en")
        var installed: Set<TargetLanguageOption> = []
        let supported = await availability.supportedLanguages

        for option in TargetLanguageOption.allCases where option != .appLanguage {
            let target = option.localeLanguage
            guard supported.contains(where: { $0.isEquivalent(to: target) }) else { continue }
            // Check en → target
            let forwardStatus = await availability.status(from: english, to: target)
            if forwardStatus == .installed {
                installed.insert(option)
            }
            // Check target → en (covers bidirectional use)
            let reverseStatus = await availability.status(from: target, to: english)
            if reverseStatus == .installed {
                installed.insert(option)
                installed.insert(.english)
            }
        }

        logger.debug("refreshInstalledLanguages: \(installed.map(\.rawValue), privacy: .public)")
        return installed
    }

    // MARK: - Translation (direct, no SwiftUI required)

    /// Translate using a directly-initialized session from installed language packs.
    /// Does NOT require `.translationTask()` — safe to call from extension contexts.
    /// Throws `TranslationError.notInstalled` if the language pack is not installed.
    public func translateWithInstalledLanguages(
        text: String,
        source: Locale.Language?,
        target: Locale.Language
    ) async throws -> ModelExecutionResult {
        try await translateWithInstalledSession(text: text, source: source, target: target, sentencePairs: false)
    }

    /// Translate sentence pairs using a directly-initialized session from installed language packs.
    public func translateSentencesWithInstalledLanguages(
        text: String,
        source: Locale.Language?,
        target: Locale.Language
    ) async throws -> ModelExecutionResult {
        try await translateWithInstalledSession(text: text, source: source, target: target, sentencePairs: true)
    }

    /// Sentence pairs with the low-latency strategy where the OS offers it (iOS/macOS 26.4).
    public func translateRealtimeSentencesWithInstalledLanguages(
        text: String,
        source: Locale.Language?,
        target: Locale.Language
    ) async throws -> ModelExecutionResult {
        try await translateWithInstalledSession(
            text: text,
            source: source,
            target: target,
            sentencePairs: true,
            strategy: .lowLatency
        )
    }

    private func translateWithInstalledSession(
        text: String,
        source: Locale.Language?,
        target: Locale.Language,
        sentencePairs: Bool,
        strategy: AppleTranslationAvailabilityStrategy = .automatic
    ) async throws -> ModelExecutionResult {
        let resolvedSource = Self.resolveInstalledSource(text: text, source: source, target: target)
        if let result = try localChineseScriptResult(
            text: text, source: resolvedSource, target: target, sentencePairs: sentencePairs
        ) {
            return result
        }
        return try await runWithInstalledSession(
            source: resolvedSource,
            target: target,
            strategy: strategy,
            makeSession: {
                if #available(iOS 26.4, macOS 26.4, *), strategy == .lowLatency {
                    return TranslationSession(
                        installedSource: resolvedSource,
                        target: target,
                        preferredStrategy: .lowLatency
                    )
                }
                return TranslationSession(installedSource: resolvedSource, target: target)
            },
            operation: { session in
                if sentencePairs {
                    return try await self.translateSentences(text: text, using: session, requestsDownload: false)
                }
                return try await self.translate(text: text, using: session, requestsDownload: false)
            }
        )
    }

    private static func resolveInstalledSource(
        text: String,
        source: Locale.Language?,
        target: Locale.Language
    ) -> Locale.Language {
        source
            ?? SourceLanguageDetector.detectLocaleLanguage(of: text, excludingTargetCode: target.minimalIdentifier)
            ?? SourceLanguageDetector.fallbackSourceLanguage(excludingTarget: target)
    }

    private func localChineseScriptResult(
        text: String,
        source: Locale.Language,
        target: Locale.Language,
        sentencePairs: Bool
    ) throws -> ModelExecutionResult? {
        guard let converter = ChineseScriptConverter(source: source, target: target) else { return nil }
        try Task.checkCancellation()
        let start = Date()
        let pairs = try sentencePairs ? splitIntoSentences(text).map {
            try SentencePair(original: $0, translation: converter.convert($0))
        } : []
        let translated = try sentencePairs
            ? pairs.map(\.translation).joined(separator: "\n")
            : converter.convert(text)
        return ModelExecutionResult(
            modelID: ModelConfig.appleTranslateID,
            duration: Date().timeIntervalSince(start),
            response: .success(translated),
            sentencePairs: pairs,
            providerDisplayName: String(localized: "Local Chinese script conversion")
        )
    }

    /// `TranslationSession(installedSource:)` can report `notInstalled` transiently even when
    /// `LanguageAvailability` says the pair is installed. Re-check the status and retry once with a
    /// fresh session; a pair that is genuinely missing still surfaces the original error.
    private func runWithInstalledSession(
        source: Locale.Language,
        target: Locale.Language,
        strategy: AppleTranslationAvailabilityStrategy,
        makeSession: () -> TranslationSession,
        operation: (TranslationSession) async throws -> ModelExecutionResult
    ) async throws -> ModelExecutionResult {
        do {
            return try await operation(makeSession())
        } catch where AppleTranslationErrorFormatter.isNotInstalledError(error) {
            let status = try? await languageAvailabilityStatus(source: source, target: target, strategy: strategy)
            guard status == .installed else { throw error }
            logger.error(
                """
                installed session reported notInstalled but pair is installed                 (\(source.minimalIdentifier, privacy: .public) → \(target.minimalIdentifier, privacy: .public)), retrying once
                """
            )
            try await Task.sleep(for: .milliseconds(400))
            do {
                return try await operation(makeSession())
            } catch where AppleTranslationErrorFormatter.isNotInstalledError(error) {
                throw LocalProviderError.translationFailed(AppleTranslationErrorFormatter.describeGeneric(error))
            }
        }
    }

    // MARK: - Translation

    /// Translate a single text string using the provided TranslationSession.
    public func translate(
        text: String,
        using session: TranslationSession,
        requestsDownload: Bool = true
    ) async throws -> ModelExecutionResult {
        try await Self.withOperationTimeout(operationName: "translate") {
            try await self.translateWithoutTimeout(text: text, using: session, requestsDownload: requestsDownload)
        }
    }

    private func translateWithoutTimeout(
        text: String,
        using session: TranslationSession,
        requestsDownload: Bool
    ) async throws -> ModelExecutionResult {
        let start = Date()
        logger.debug("translate called, text length: \(text.count, privacy: .public)")
        try await prepare(session, requestsDownload: requestsDownload, operationName: "translate")

        let response: TranslationSession.Response
        do {
            response = try await session.translate(text)
        } catch {
            logger.error("translate: session.translate failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        let duration = Date().timeIntervalSince(start)

        logger.debug("translate success, duration: \(duration, privacy: .public)s")
        return ModelExecutionResult(
            modelID: ModelConfig.appleTranslateID,
            duration: duration,
            response: .success(response.targetText)
        )
    }

    /// Translate text as sentence pairs using the provided TranslationSession.
    public func translateSentences(
        text: String,
        using session: TranslationSession,
        requestsDownload: Bool = true
    ) async throws -> ModelExecutionResult {
        try await Self.withOperationTimeout(operationName: "translateSentences") {
            try await self.translateSentencesWithoutTimeout(
                text: text,
                using: session,
                requestsDownload: requestsDownload
            )
        }
    }

    private func translateSentencesWithoutTimeout(
        text: String,
        using session: TranslationSession,
        requestsDownload: Bool
    ) async throws -> ModelExecutionResult {
        let start = Date()
        try await prepare(session, requestsDownload: requestsDownload, operationName: "translateSentences")

        let sentences = splitIntoSentences(text)
        logger.debug("translateSentences: \(sentences.count, privacy: .public) sentences")

        let requests = sentences.enumerated().map { index, sentence in
            TranslationSession.Request(sourceText: sentence, clientIdentifier: "\(index)")
        }

        let responses: [TranslationSession.Response]
        do {
            responses = try await session.translations(from: requests)
        } catch {
            logger.error("translateSentences: session.translations failed: \(String(describing: error), privacy: .public)")
            throw error
        }

        // Map responses back by clientIdentifier to maintain order.
        let translatedByIndex = Dictionary(
            responses.compactMap { response in
                response.clientIdentifier.flatMap { Int($0) }.map { ($0, response.targetText) }
            },
            uniquingKeysWith: { _, last in last }
        )
        let pairs = sentences.enumerated().map { index, original in
            SentencePair(original: original, translation: translatedByIndex[index] ?? "")
        }

        let duration = Date().timeIntervalSince(start)
        logger.debug("translateSentences success, duration: \(duration, privacy: .public)s")
        return ModelExecutionResult(
            modelID: ModelConfig.appleTranslateID,
            duration: duration,
            response: .success(pairs.map(\.translation).joined(separator: "\n")),
            sentencePairs: pairs
        )
    }

    /// prepareTranslation() triggers the system download UI if the language pack is not yet
    /// installed (.supported status). No-op if already installed (.installed). Sessions from
    /// `installedSource:` cannot request downloads, so they skip this.
    private func prepare(_ session: TranslationSession, requestsDownload: Bool, operationName: String) async throws {
        guard requestsDownload else { return }
        #if os(macOS)
            defer {
                NotificationCenter.default.post(name: .appleTranslationPrepareCompleted, object: nil)
            }
        #endif
        do {
            try await session.prepareTranslation()
        } catch {
            logger.error(
                "\(operationName, privacy: .public): prepareTranslation failed: \(String(describing: error), privacy: .public)"
            )
            throw error
        }
    }

    private static func withOperationTimeout<T>(
        operationName: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let state = AppleTranslationTimeoutState<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setContinuation(continuation)

                let operationTask = Task {
                    do {
                        let result = try await operation()
                        state.resolve(with: .success(result))
                    } catch {
                        state.resolve(with: .failure(error))
                    }
                }
                state.setOperationTask(operationTask)

                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: .seconds(operationTimeoutSeconds))
                    } catch {
                        return
                    }

                    let didTimeOut = state.resolve(
                        with: .failure(LocalProviderError.operationTimedOut(seconds: operationTimeoutSeconds))
                    )
                    if didTimeOut {
                        logger.error(
                            "\(operationName, privacy: .public) timed out after \(operationTimeoutSeconds, privacy: .public)s"
                        )
                        operationTask.cancel()
                    }
                }
                state.setTimeoutTask(timeoutTask)
            }
        } onCancel: {
            state.cancel()
        }
    }

    // MARK: - Sentence Splitting (Public utility)

    /// Split text into sentences for translation
    public func splitIntoSentences(_ text: String) -> [String] {
        var sentences: [String] = []

        let tagger = NSLinguisticTagger(tagSchemes: [.tokenType], options: 0)
        tagger.string = text

        let range = NSRange(location: 0, length: text.utf16.count)

        tagger.enumerateTags(in: range, unit: .sentence, scheme: .tokenType, options: []) { _, tokenRange, _ in
            if let swiftRange = Range(tokenRange, in: text) {
                let sentence = text[swiftRange].whitespaceTrimmed
                if !sentence.isEmpty {
                    sentences.append(sentence)
                }
            }
        }

        // Fallback if no sentences found
        if sentences.isEmpty, !text.isEmpty {
            // Simple fallback: split by common sentence terminators
            let pattern = "(?<=[.!?。！？])\\s+"
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let splits = regex.stringByReplacingMatches(
                    in: text,
                    options: [],
                    range: range,
                    withTemplate: "\n<<<SPLIT>>>\n"
                ).components(separatedBy: "<<<SPLIT>>>")

                sentences = splits.map(\.whitespaceTrimmed).filter { !$0.isEmpty }
            }

            // If still empty, treat whole text as one sentence
            if sentences.isEmpty {
                sentences = [text.whitespaceTrimmed]
            }
        }
        return sentences
    }
}

// MARK: - Error Formatting

public enum AppleTranslationErrorFormatter {
    /// Build a human-readable description that always includes the underlying
    /// NSError domain + code so users can see *why* Apple Translation failed,
    /// rather than the generic localized "Translation could not be completed".
    public static func describe(_ error: Error) -> String {
        // Detect "language pack must be downloaded on device" failures from the
        // system Translation framework and surface a friendlier instruction.
        if isLanguagePackMissing(error) {
            return NSLocalizedString(
                "Please try translating in the main window and wait for the system prompt to download the target language.",
                comment: "Shown when Apple Translate cannot translate because the language pack is not installed on device"
            )
        }
        return describeGeneric(error)
    }

    /// Like `describe`, but never maps the error to the "download the language pack" guidance.
    public static func describeGeneric(_ error: Error) -> String {
        let ns = error as NSError

        var parts: [String] = []

        // Prefer the framework's localized message when it's actually informative.
        let localized = error.localizedDescription
        if !localized.isEmpty {
            parts.append(localized)
        }

        // Append failure reason / recovery suggestion if distinct.
        if let reason = ns.localizedFailureReason, !reason.isEmpty, !parts.contains(reason) {
            parts.append(reason)
        }
        if let suggestion = ns.localizedRecoverySuggestion, !suggestion.isEmpty, !parts.contains(suggestion) {
            parts.append(suggestion)
        }

        // Underlying NSError chain (often holds the real cause).
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            let underlyingDesc = underlying.localizedDescription
            if !underlyingDesc.isEmpty, !parts.contains(underlyingDesc) {
                parts.append("Underlying: \(underlyingDesc)")
            }
            parts.append("(underlying \(underlying.domain) \(underlying.code))")
        }

        // Always show domain + code so we can diagnose unknown failures.
        parts.append("[\(ns.domain) \(ns.code)]")

        return parts.joined(separator: " — ")
    }

    public static func describe(_ error: Error, source: Locale.Language?, target: TargetLanguageOption) -> String {
        withLanguagePair(describe(error), source: source, target: target)
    }

    public static func describe(_ error: Error, sourceCode: String?, target: TargetLanguageOption) -> String {
        withLanguagePair(describe(error), sourceCode: sourceCode, target: target)
    }

    public static func withLanguagePair(_ message: String, source: Locale.Language?, target: TargetLanguageOption) -> String {
        withLanguagePair(message, languagePair: languagePairDescription(source: source, target: target))
    }

    public static func withLanguagePair(_ message: String, sourceCode: String?, target: TargetLanguageOption) -> String {
        withLanguagePair(message, languagePair: languagePairDescription(sourceCode: sourceCode, target: target))
    }

    public static func languagePairDescription(sourceCode: String?, target: TargetLanguageOption) -> String {
        "\(sourceLabel(for: sourceCode)) -> \(target.primaryLabel)"
    }

    public static func languagePairDescription(source: Locale.Language?, target: TargetLanguageOption) -> String {
        languagePairDescription(sourceCode: source?.minimalIdentifier, target: target)
    }

    public static func withLanguagePair(_ message: String, languagePair: String) -> String {
        let format = NSLocalizedString(
            "Language: %@\n%@",
            comment: "Apple Translate error prefix that shows current source and target languages"
        )
        return String(format: format, languagePair, message)
    }

    private static func sourceLabel(for sourceCode: String?) -> String {
        guard let sourceCode, !sourceCode.isEmpty else {
            return NSLocalizedString("Auto", comment: "Automatic source language label")
        }
        if let option = SourceLanguageOption(rawValue: sourceCode)
            ?? SourceLanguageOption(rawValue: String(sourceCode.prefix(2)))
        {
            return option.primaryLabel
        }
        let locale = Locale(identifier: sourceCode)
        return locale.localizedString(forIdentifier: sourceCode) ?? sourceCode
    }

    /// True when the Translation framework reports `TranslationError.notInstalled`.
    public static func isNotInstalledError(_ error: Error) -> Bool {
        TranslationError.notInstalled ~= error
    }

    /// Whether the failure means the language pack has to be downloaded. Prefers the structured
    /// `TranslationError.notInstalled`; the text match is only a fallback for wrapped errors, and
    /// stays narrow so unrelated errors that merely mention a "device" are not misreported.
    public static func isLanguagePackMissing(_ error: Error) -> Bool {
        if isNotInstalledError(error) {
            return true
        }
        // Already diagnosed as a non-download failure (e.g. a transient `notInstalled` retry).
        if case LocalProviderError.translationFailed = error {
            return false
        }
        return isLanguagePackMissing(error as NSError)
    }

    private static func isLanguagePackMissing(_ error: NSError) -> Bool {
        var messages: [String] = [error.localizedDescription]
        if let reason = error.localizedFailureReason {
            messages.append(reason)
        }
        if let suggestion = error.localizedRecoverySuggestion {
            messages.append(suggestion)
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            messages.append(underlying.localizedDescription)
            if let reason = underlying.localizedFailureReason {
                messages.append(reason)
            }
        }

        let needles = [
            "must be downloaded",
            "not installed",
            "notinstalled",
            "未安装",
            "尚未下载",
            "需要下载",
        ]
        let haystack = messages.joined(separator: " ").lowercased()
        return needles.contains { haystack.contains($0.lowercased()) }
    }
}

// MARK: - Local Provider Errors

public enum LocalProviderError: LocalizedError {
    case notAvailable(String)
    case translationFailed(String)
    case unsupportedAction
    case unsupportedLanguagePair
    /// The provider cannot translate the selected languages; shown as "Not Supported" rather than a failure.
    case unsupportedLanguage(String)
    case languagePackNotInstalled(languagePair: String)
    case sameSourceAndTarget(language: String, languagePair: String?)
    case operationTimedOut(seconds: Int)

    public var errorDescription: String? {
        switch self {
        case let .notAvailable(reason), let .translationFailed(reason), let .unsupportedLanguage(reason):
            return reason
        case .unsupportedAction:
            return NSLocalizedString("This action is not supported by the selected provider", comment: "Unsupported action error")
        case .unsupportedLanguagePair:
            return NSLocalizedString(
                "Please try translating in the main window and wait for the system prompt to download the target language.",
                comment: "Shown when Apple Translate cannot translate because the language pack is not installed on device"
            )
        case let .languagePackNotInstalled(languagePair):
            let message = NSLocalizedString(
                "Apple Translate needs to download this language pair before it can translate. Choose Download to get it now.",
                comment: "Shown when realtime Apple Translate starts without the required language pack"
            )
            return AppleTranslationErrorFormatter.withLanguagePair(message, languagePair: languagePair)
        case let .sameSourceAndTarget(language, languagePair):
            let format = NSLocalizedString(
                "Source and target are both %@. Pick a different target language.",
                comment: "Apple Translate refused to translate from a language to itself"
            )
            let message = String(format: format, language)
            guard let languagePair else { return message }
            return AppleTranslationErrorFormatter.withLanguagePair(message, languagePair: languagePair)
        case let .operationTimedOut(seconds):
            let format = NSLocalizedString(
                "Apple Translate timed out after %d seconds. Please try again.",
                comment: "Shown when Apple Translate does not finish before the timeout"
            )
            return String(format: format, seconds)
        }
    }
}

// MARK: - SourceLanguageOption Extension

public extension SourceLanguageOption {
    /// Convert to optional Locale.Language for Translation API (nil for .auto)
    var localeLanguage: Locale.Language? {
        self == .auto ? nil : Locale.Language(identifier: rawValue)
    }
}

// MARK: - TargetLanguageOption Extension

public extension TargetLanguageOption {
    /// Convert to Locale.Language for Translation API
    var localeLanguage: Locale.Language {
        Locale.Language(identifier: self == .appLanguage ? TargetLanguageOption.appLanguageIdentifier : rawValue)
    }
}

#if os(macOS)
    public extension Notification.Name {
        /// Posted after `TranslationSession.prepareTranslation()` completes (language pack
        /// downloaded or already installed). The macOS host app uses this to hide the
        /// auxiliary translation window after the download sheet is dismissed.
        static let appleTranslationPrepareCompleted = Notification.Name("appleTranslationPrepareCompleted")
    }
#endif
