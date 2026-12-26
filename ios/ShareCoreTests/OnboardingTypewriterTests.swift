//
//  OnboardingTypewriterTests.swift
//  ShareCoreTests
//

@testable import ShareCore
import Testing

@Suite("Onboarding typewriter")
struct OnboardingTypewriterTests {
    @Test("The greeting is foreign to every reader")
    func greetingIsForeign() {
        for language in TargetLanguageOption.allCases where language != .appLanguage {
            let greeting = OnboardingTypewriterText.greeting(for: language)
            #expect(!language.rawValue.hasPrefix(greeting.languageCode))
            #expect(greeting.translations.count == 3)
        }
    }

    @Test("The practice sentence is foreign and starts with the hinted phrase")
    func practiceIsForeign() {
        for language in TargetLanguageOption.allCases where language != .appLanguage {
            let practice = OnboardingTypewriterText.practice(for: language)
            #expect(!language.rawValue.hasPrefix(practice.languageCode))
            #expect(practice.text.hasPrefix(practice.phrase))
        }
    }

    @Test("Foreign text goes to the reader's language")
    func foreignText() {
        let languages = OnboardingLiveTranslator.languages(
            of: "本日のおすすめは炙りサーモン丼です。", preferredTarget: .appLanguage, foreignCode: "es",
            appLanguageIdentifier: "en", preferredLanguages: ["en-US"]
        )
        #expect(languages.sourceCode == "ja")
        #expect(languages.target == .english)
    }

    @Test("Text in the reader's language goes to the previous foreign language")
    func ownText() {
        let languages = OnboardingLiveTranslator.languages(
            of: "Where can I find good coffee near here?", preferredTarget: .appLanguage, foreignCode: "ja",
            appLanguageIdentifier: "en", preferredLanguages: ["en-US"]
        )
        #expect(languages.sourceCode == "en")
        #expect(languages.target == .japanese)
    }
}
