//
//  OnboardingTypewriterText.swift
//  ShareCore
//

import Foundation

/// What the first onboarding pages print for a reader of a given language.
public enum OnboardingTypewriterText {
    /// A greeting in a language the reader does not read, with ready-made translations so the page never waits for a network.
    public struct Greeting: Equatable, Sendable {
        public let text: String
        public let languageCode: String
        public let translations: [String]
    }

    /// A sentence to select on the trial page, in a language the reader does not read.
    public struct Practice: Equatable, Sendable {
        public let text: String
        /// The first words of `text`, which the selection hint runs over.
        public let phrase: String
        public let languageCode: String
    }

    public static func greeting(for language: TargetLanguageOption) -> Greeting {
        let code = readerCode(language)
        let translations = greetings[code]
            ?? greetings[baseLanguage(code)]
            ?? (baseLanguage(code) == "zh" ? greetings["zh-Hant"] : nil)
        guard let translations else {
            return Greeting(text: "Hola, ¿cómo estás?", languageCode: "es", translations: englishGreetings)
        }
        return baseLanguage(code) == "es"
            ? Greeting(text: "Hi, how are you?", languageCode: "en", translations: translations)
            : Greeting(text: "Hola, ¿cómo estás?", languageCode: "es", translations: translations)
    }

    public static func practice(for language: TargetLanguageOption) -> Practice {
        baseLanguage(readerCode(language)) == "en"
            ? Practice(
                text: "La mejor manera de aprender un idioma es usarlo en momentos reales.",
                phrase: "La mejor manera",
                languageCode: "es"
            )
            : Practice(
                text: "The quickest way to learn a language is to use it in real moments.",
                phrase: "The quickest way",
                languageCode: "en"
            )
    }

    private static func readerCode(_ language: TargetLanguageOption) -> String {
        language == .appLanguage ? TargetLanguageOption.appLanguageIdentifier : language.rawValue
    }

    private static func baseLanguage(_ code: String) -> String {
        code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
    }

    private static let englishGreetings = ["Hi, how are you?", "Hey, how's it going?", "Hello, how have you been?"]

    private static let greetings: [String: [String]] = [
        "en": englishGreetings,
        "zh-Hans": ["你好，最近怎么样？", "嗨，你还好吗？", "哈喽，近来可好？"],
        "zh-Hant": ["你好，最近怎麼樣？", "嗨，你好嗎？", "哈囉，近來可好？"],
        "ja": ["こんにちは、お元気ですか？", "やあ、元気？", "調子はどう？"],
        "ko": ["안녕하세요, 잘 지내세요?", "안녕, 어떻게 지내?", "안녕, 잘 지냈어?"],
        "es": ["Hola, ¿cómo estás?", "Hola, ¿qué tal?", "¡Buenas! ¿Cómo te va?"],
        "fr": ["Bonjour, comment vas-tu ?", "Salut, ça va ?", "Coucou, tu vas bien ?"],
        "de": ["Hallo, wie geht es dir?", "Hi, wie geht's?", "Na, alles gut bei dir?"],
        "it": ["Ciao, come stai?", "Ehi, come va?", "Ciao, tutto bene?"],
        "pt": ["Olá, como você está?", "Oi, tudo bem?", "E aí, como vai?"],
        "nl": ["Hallo, hoe gaat het?", "Hoi, alles goed?", "Hé, hoe is het met je?"],
        "da": ["Hej, hvordan har du det?", "Hej, hvordan går det?", "Hejsa, går det godt?"],
        "sv": ["Hej, hur mår du?", "Hej, hur är läget?", "Tjena, allt bra?"],
        "nb": ["Hei, hvordan har du det?", "Hei, hvordan går det?", "Heisann, går det bra?"],
        "pl": ["Cześć, jak się masz?", "Hej, co słychać?", "Cześć, jak leci?"],
        "tr": ["Merhaba, nasılsın?", "Selam, naber?", "Merhaba, nasıl gidiyor?"],
        "id": ["Halo, apa kabar?", "Hai, kabarmu gimana?", "Halo, bagaimana kabarmu?"],
        "ms": ["Helo, apa khabar?", "Hai, awak sihat?", "Helo, macam mana keadaan awak?"],
        "ar": ["مرحبًا، كيف حالك؟", "أهلًا، كيف الحال؟", "مرحبًا، كيف تسير الأمور؟"],
    ]
}
