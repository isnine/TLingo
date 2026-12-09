//
//  HomeViewModelLanguageResolutionTests.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

@Suite("HomeViewModel target language resolution")
struct HomeViewModelLanguageResolutionTests {
    private let japaneseText = "2時まで仕事してその後準備して6時に山中湖ってあたまおかしすぎるって"

    private func resolve(
        _ text: String,
        source: SourceLanguageOption = .auto,
        preferred: TargetLanguageOption = .appLanguage,
        override: TargetLanguageOption? = nil,
        candidates: [TargetLanguageOption] = [.simplifiedChinese, .english]
    ) -> HomeViewModel.LanguageResolution {
        HomeViewModel.resolveLanguages(
            text: text,
            sourcePreference: source,
            preferredTarget: preferred,
            override: override,
            matchCandidates: candidates
        )
    }

    @Test("Automatic target preferences do not exclude Japanese source text", arguments: [false, true])
    func automaticTargetDetectsJapanese(usesOverride: Bool) {
        let result = resolve(
            japaneseText,
            preferred: usesOverride ? .english : .appLanguage,
            override: usesOverride ? .appLanguage : nil,
            candidates: [.simplifiedChinese, .englishUnitedStates]
        )

        #expect(result.sourceCode == "ja")
        #expect(result.displaySource == .japanese)
        #expect(result.target == .simplifiedChinese)
        #expect(result.isMatchFallback == false)
    }

    @Test("A manually selected source still wins over detection")
    func manualSourceWinsOverDetection() throws {
        let source = try #require(SourceLanguageOption(rawValue: "en"))
        let result = resolve(japaneseText, source: source, candidates: [.simplifiedChinese, .englishUnitedStates])

        #expect(result.sourceCode == "en")
        #expect(result.displaySource == source)
        #expect(result.target == .simplifiedChinese)
    }

    @Test("Manual targets are not redirected, Match resolves away from the source, and a manual override wins")
    func resolvesTargetLanguage() {
        let cases: [(
            preferred: TargetLanguageOption,
            override: TargetLanguageOption?,
            sourceCode: String,
            candidates: [TargetLanguageOption],
            target: TargetLanguageOption,
            displayTarget: TargetLanguageOption?
        )] = [
            // Manual target is not marked as redirected even when it matches the source.
            (.english, nil, "en", [.english, .simplifiedChinese], .english, nil),
            (.appLanguage, nil, "zh-Hans", [.simplifiedChinese, .english], .english, .english),
            (.appLanguage, .japanese, "ja", [.japanese, .english], .japanese, .japanese),
        ]
        for (preferred, override, sourceCode, candidates, target, displayTarget) in cases {
            let result = HomeViewModel.resolveTargetLanguage(
                preferred: preferred,
                override: override,
                sourceCode: sourceCode,
                matchCandidates: candidates
            )

            #expect(result.target == target, "\(sourceCode)")
            #expect(result.displayTarget == displayTarget, "\(sourceCode)")
        }
    }

    @Test("Automatic target flags fallback only when the first language is skipped, never for a manual override")
    func automaticTargetFlagsFallbackWhenFirstLanguageIsSkipped() throws {
        let chinese = try #require(SourceLanguageOption(rawValue: "zh-Hans"))
        let english = try #require(SourceLanguageOption(rawValue: "en"))

        let fallback = resolve("会议改到周四下午了", source: chinese)
        #expect(fallback.target == .english)
        #expect(fallback.isMatchFallback)

        let primary = resolve("The meeting moved to Thursday", source: english)
        #expect(primary.target == .simplifiedChinese)
        #expect(!primary.isMatchFallback)

        let overridden = resolve("会议改到周四下午了", source: chinese, override: .japanese)
        #expect(overridden.target == .japanese)
        #expect(!overridden.isMatchFallback)
    }

    @Test("Minimal Chinese detection code maps to Simplified Chinese source")
    func minimalChineseCodeMapsToSimplifiedChinese() {
        let result = resolve("会议改到周四下午了，请大家准时参加")
        #expect(result.displaySource == SourceLanguageOption(rawValue: "zh-Hans"))
        #expect(result.target == .english)
    }

    @Test("Translation equality preserves Chinese script")
    func translationEqualityPreservesChineseScript() {
        #expect(SourceLanguageDetector.languagesAreSame("zh-Hans", "zh-Hant") == false)
        #expect(SourceLanguageDetector.languagesAreSame("zh-Hant", "zh-Hans") == false)
        #expect(SourceLanguageDetector.languagesAreSame("zh-Hans", "zh-CN"))
        #expect(SourceLanguageDetector.languagesAreSame("en-US", "en"))
        #expect(SourceLanguageDetector.languagesAreSame("ja", "en") == false)
    }
}

@Suite("HomeViewModel request generation")
struct HomeViewModelRequestGenerationTests {
    @Test("A new generation rejects delayed retry work")
    func newGenerationRejectsDelayedRetry() {
        let firstGeneration = UUID()
        let firstToken = UUID()
        let retryToken = UUID()
        let secondGeneration = UUID()
        let secondToken = UUID()
        var tracker = HomeViewModel.RequestGenerationTracker()

        tracker.begin(generation: firstGeneration, runTokens: ["model": firstToken])
        tracker.retry(runID: "model", token: retryToken)
        #expect(tracker.accepts(generation: firstGeneration, runID: "model", token: retryToken))

        tracker.begin(generation: secondGeneration, runTokens: ["model": secondToken])

        #expect(tracker.accepts(generation: firstGeneration, runID: "model", token: retryToken) == false)
        #expect(tracker.accepts(generation: secondGeneration, runID: "model", token: secondToken))
    }

    @Test("Apple retry token is accepted only for its run")
    func appleRetryTokenIsRunScoped() {
        let generation = UUID()
        let appleToken = UUID()
        let cloudToken = UUID()
        let retryToken = UUID()
        var tracker = HomeViewModel.RequestGenerationTracker()

        tracker.begin(generation: generation, runTokens: [
            ModelConfig.appleTranslateID: appleToken,
            "cloud": cloudToken,
        ])
        tracker.retry(runID: ModelConfig.appleTranslateID, token: retryToken)

        #expect(tracker.accepts(
            generation: generation,
            runID: ModelConfig.appleTranslateID,
            token: retryToken
        ))
        #expect(tracker.accepts(
            generation: generation,
            runID: ModelConfig.appleTranslateID,
            token: appleToken
        ) == false)
        #expect(tracker.accepts(
            generation: generation,
            runID: "cloud",
            token: retryToken
        ) == false)
    }

    @Test("Cancellation rejects every provider run")
    func cancellationRejectsEveryRun() {
        let generation = UUID()
        let appleToken = UUID()
        let microsoftToken = UUID()
        var tracker = HomeViewModel.RequestGenerationTracker()

        tracker.begin(generation: generation, runTokens: [
            ModelConfig.appleTranslateID: appleToken,
            ModelConfig.microsoftTranslateID: microsoftToken,
        ])
        tracker.cancel()

        #expect(tracker.accepts(
            generation: generation,
            runID: ModelConfig.appleTranslateID,
            token: appleToken
        ) == false)
        #expect(tracker.accepts(
            generation: generation,
            runID: ModelConfig.microsoftTranslateID,
            token: microsoftToken
        ) == false)
    }

    @Test("Retry completion clears only its retry task")
    func retryCompletionDoesNotOwnPrimaryTask() {
        let runToken = UUID()
        let primary = HomeViewModel.RequestTaskOwner.primary
        let retry = HomeViewModel.RequestTaskOwner.retry(runID: "model", runToken: runToken)

        #expect(HomeViewModel.taskCleanup(
            for: primary,
            generationMatches: true,
            retryMatches: false
        ) == .primary)
        #expect(HomeViewModel.taskCleanup(
            for: retry,
            generationMatches: true,
            retryMatches: true
        ) == .retry(runID: "model"))
        #expect(HomeViewModel.taskCleanup(
            for: retry,
            generationMatches: true,
            retryMatches: false
        ) == .none)
    }
}
