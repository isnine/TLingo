//
//  SnapshotFixture.swift
//  ShareCore
//

import Foundation

public enum SnapshotFixture: String, Sendable {
    case multiModelTranslation = "multi-model-translation"
    case realtimeBilingualLive = "realtime-bilingual-live"
    case realtimeAppleValidation = "realtime-apple-validation"
    case offlineAppleTranslation = "offline-apple-translation"
    case aiModels = "ai-models"
    case macRealtimeMultiLane = "mac-realtime-multi-lane"
    case macRichConversation = "mac-rich-conversation"
    case macHistoryChat = "mac-history-chat"
}

public enum SnapshotLaunchArguments {
    public static func isSnapshotMode(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains("-FASTLANE_SNAPSHOT")
    }

    public static func fixture(in arguments: [String] = ProcessInfo.processInfo.arguments) -> SnapshotFixture? {
        guard let value = value(after: "-SNAPSHOT_FIXTURE", in: arguments) else { return nil }
        return SnapshotFixture(rawValue: value)
    }

    public static func value(after flag: String, in arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

public struct SnapshotRealtimeBilingualLiveFixture {
    public let translationProvider: RealtimeTranslationProvider
    public let sourceLanguage: SourceLanguageOption
    public let targetLanguage: TargetLanguageOption
    public let captionDisplayMode: RealtimeCaptionDisplayMode
    public let sentencePairs: [SentencePair]
    public let pendingSource: String
    public let pendingTranslation: String
    public let sourceTextOverride: String?
    public let translatedTextOverride: String?

    public var sourceText: String {
        sourceTextOverride ?? sentencePairs.map(\.original).joined(separator: "\n\n")
    }

    public var translatedText: String {
        translatedTextOverride ?? sentencePairs.map(\.translation).joined(separator: "\n\n")
    }
}

public enum SnapshotFixtureData {
    private static let defaultTranslatePrompt = "Translate the following text"
    private static let directionalTranslatePrompt =
        [
            "Translate the text below from {{sourceLanguage}} to {{targetLanguage}}.",
            "",
            "Text:",
            "{{text}}",
            "",
            "Rules:",
            "- Preserve the original meaning, tone, and formatting.",
            "- Use natural, fluent {{targetLanguage}}.",
            "- Do NOT add explanations or alternatives.",
            "- Return only the translated text.",
        ].joined(separator: "\n")

    public static let cloudModels: [ModelConfig] = [
        ModelConfig(id: "gpt-5.4", displayName: "GPT-5.4", isPremium: true, tags: ["latest"]),
        ModelConfig(id: "gpt-5", displayName: "GPT-5", isPremium: true),
        ModelConfig(id: "gpt-4.1", displayName: "GPT-4.1", isDefault: true),
        ModelConfig(id: "gpt-5-nano", displayName: "GPT-5 Nano", isDefault: true),
        ModelConfig(id: "deepseek-v3", displayName: "DeepSeek V3"),
        ModelConfig(id: "deepseek-r1", displayName: "DeepSeek R1", isPremium: true),
        ModelConfig(id: "DeepSeek-V4-Pro", displayName: "DeepSeek V4 Pro", isPremium: true),
        ModelConfig(id: "Kimi-K2.6", displayName: "Kimi K2.6", isPremium: true),
    ]

    public static let extensionShowcaseModels: [ModelConfig] = [
        .appleTranslate,
        .microsoftTranslate,
        cloudModels[0],
        cloudModels[6],
        cloudModels[7],
    ]

    public static func cloudModels(for fixture: SnapshotFixture) -> [ModelConfig] {
        fixture == .offlineAppleTranslation ? [] : cloudModels
    }

    public static func translatePrompt(for fixture: SnapshotFixture) -> String {
        [.offlineAppleTranslation, .multiModelTranslation].contains(fixture)
            ? directionalTranslatePrompt
            : defaultTranslatePrompt
    }

    public static func resultModels(for fixture: SnapshotFixture) -> [ModelConfig] {
        switch fixture {
        case .multiModelTranslation, .macRichConversation:
            if SnapshotLocaleCatalog.current().id == "ms" {
                return extensionShowcaseModels.filter { $0.id != ModelConfig.appleTranslateID }
            }
            return extensionShowcaseModels
        case .offlineAppleTranslation:
            return [ModelConfig.appleTranslate]
        default:
            return []
        }
    }

    public static func enabledModelIDs(for fixture: SnapshotFixture) -> Set<String> {
        Set(resultModels(for: fixture).map(\.id))
    }

    public static var inputText: String {
        if let scene = SnapshotStoreScene.current { return scene.input }
        let locale = SnapshotLocaleCatalog.current()
        return SnapshotLaunchArguments.isExtensionPreview() ? locale.extensionSourceText : locale.sourceText
    }

    public static func resultText(for model: ModelConfig, fixture: SnapshotFixture) -> String {
        let locale = SnapshotLocaleCatalog.current()
        if let scene = SnapshotStoreScene.current, let text = scene.results[model.id] { return text }
        switch fixture {
        case .multiModelTranslation, .macRichConversation:
            return locale.translation(
                for: model.id,
                extensionPreview: SnapshotLaunchArguments.isExtensionPreview()
            )
        case .offlineAppleTranslation:
            return locale.translation(for: ModelConfig.appleTranslateID)
        default:
            return ""
        }
    }

    public static func realtimeFixture(for fixture: SnapshotFixture) -> SnapshotRealtimeBilingualLiveFixture? {
        switch fixture {
        case .realtimeBilingualLive:
            realtimeBilingualLive()
        case .realtimeAppleValidation:
            realtimeAppleValidation()
        default:
            nil
        }
    }

    public static func macRealtimeLaneSnapshots(
        localeID: String? = nil
    ) -> (snapshots: [RealtimeLaneSnapshot], primaryLaneID: UUID) {
        let lanes = SnapshotLocaleCatalog.macScenes(for: localeID).realtimeLanes.map { fixture in
            guard let provider = RealtimeTranslationProvider(rawValue: fixture.translationProviderID) else {
                preconditionFailure("Invalid snapshot realtime provider: \(fixture.translationProviderID)")
            }
            let pairs = fixture.segments.map {
                SentencePair(original: $0.source, translation: $0.translation)
            }
            let sourceText = pairs.map(\.original).joined(separator: "\n\n")
            let translatedText = pairs.map(\.translation).joined(separator: "\n\n")
            let captionLines = RealtimeCaptionDisplay.resolvedLines(
                pairs: pairs,
                translatedSource: sourceText,
                translatedText: translatedText,
                pendingSource: fixture.pendingSource,
                pendingTranslation: fixture.pendingTranslation,
                sourceText: sourceText,
                mode: .bilingual
            )
            return RealtimeLaneSnapshot(
                configuration: RealtimeLaneConfiguration(
                    recognitionModelID: fixture.recognitionModelID,
                    translationProvider: provider
                ),
                phase: .translating,
                sourceText: sourceText,
                translatedText: translatedText,
                pendingSourceText: fixture.pendingSource,
                pendingTranslatedText: fixture.pendingTranslation,
                sentencePairs: pairs,
                captionLines: captionLines
            )
        }
        guard let primaryLaneID = lanes.first?.id else {
            preconditionFailure("macOS realtime snapshot requires at least one lane")
        }
        return (lanes, primaryLaneID)
    }

    public static func macConversationMessages(localeID: String? = nil) -> [ChatMessage] {
        SnapshotLocaleCatalog.macScenes(for: localeID).conversation.messages.map {
            ChatMessage(role: $0.role, content: $0.content)
        }
    }

    public static func realtimeBilingualLive(localeID: String? = nil) -> SnapshotRealtimeBilingualLiveFixture {
        let locale = localeID.map(SnapshotLocaleCatalog.configuration(for:)) ?? SnapshotLocaleCatalog.current()
        var translations = locale.realtimeTranslations
        var sources = SnapshotLocaleCatalog.realtimeSourceTexts
        let scene = SnapshotLaunchArguments.value(after: "-SNAPSHOT_SCENE")
        let usesSpanishForEnglishStore = locale.id == "en-US" && scene != nil
        let isVideoFollowup = scene == "video"
            && SnapshotLaunchArguments.value(after: "-SNAPSHOT_VARIANT") == "video-followup"
        if locale.id == "es-ES" || locale.id == "zh-Hans" || usesSpanishForEnglishStore,
           let lines = isVideoFollowup ? Optional(videoFollowupLines) : scene.flatMap({ storeSceneLines[$0] })
        {
            sources = lines.english
            translations = locale.id == "zh-Hans" ? lines.chinese : lines.spanish
        }
        return SnapshotRealtimeBilingualLiveFixture(
            translationProvider: .appleTranslator,
            sourceLanguage: .english,
            targetLanguage: usesSpanishForEnglishStore ? .spanish : locale.targetLanguage,
            captionDisplayMode: .bilingual,
            sentencePairs: [
                SentencePair(
                    original: sources[0],
                    translation: translations[0]
                ),
                SentencePair(
                    original: sources[1],
                    translation: translations[1]
                ),
            ],
            pendingSource: sources[2],
            pendingTranslation: translations[2],
            sourceTextOverride: nil,
            translatedTextOverride: nil
        )
    }

    private typealias StoreSceneLines = (english: [String], chinese: [String], spanish: [String])

    private static let videoFollowupLines: StoreSceneLines = (
        [
            "The trail follows the river.",
            "We'll reach the village before sunset.",
            "Let's take a closer look.",
        ],
        [
            "这条小路沿着河流延伸。",
            "我们会在日落前到达村庄。",
            "让我们走近看看。",
        ],
        [
            "El sendero sigue el río.",
            "Llegaremos al pueblo antes del atardecer.",
            "Vamos a verlo más de cerca.",
        ]
    )

    private static let storeSceneLines: [String: StoreSceneLines] = [
        "video": (
            [
                "Wait for me by the old bridge.",
                "There's something I need to tell you.",
                "We'll find our way home.",
            ],
            [
                "在那座老桥边等我。",
                "我有话要告诉你。",
                "我们会找到回家的路。",
            ],
            [
                "Espérame junto al viejo puente.",
                "Hay algo que necesito decirte.",
                "Encontraremos el camino a casa.",
            ]
        ),
        "travel": (
            [
                "Where is the nearest train station?",
                "Does this train go to the city center?",
                "Thank you for your help.",
            ],
            [
                "最近的火车站在哪里？",
                "这趟火车到市中心吗？",
                "谢谢你的帮助。",
            ],
            [
                "¿Dónde está la estación de tren más cercana?",
                "¿Este tren va al centro de la ciudad?",
                "Gracias por tu ayuda.",
            ]
        ),
    ]

    #if DEBUG
        /// A podcast-like transcript long enough to overflow the floating caption window.
        public static func floatingCaptionPreview() -> SnapshotRealtimeBilingualLiveFixture {
            SnapshotRealtimeBilingualLiveFixture(
                translationProvider: .appleTranslator,
                sourceLanguage: .english,
                targetLanguage: .simplifiedChinese,
                captionDisplayMode: .bilingual,
                sentencePairs: [
                    SentencePair(
                        original: "Welcome to the Listening Time podcast.",
                        translation: "欢迎收听 Listening Time 播客。"
                    ),
                    SentencePair(
                        original: "Hey, English learners, this is Connor, and open your eyes and open your ears to.",
                        translation: "嗨，英语学习者们，我是 Connor，请睁开眼睛，竖起耳朵。"
                    ),
                    SentencePair(
                        original: "Difficult sound patterns, and it will help you start to become accustomed to fast English.",
                        translation: "难懂的声音模式，这会帮助你开始习惯快速的英语。"
                    ),
                    SentencePair(
                        original: "So that link is down below.",
                        translation: "那个链接就在下面。"
                    ),
                ],
                pendingSource: "Okay, let's talk about English and whether or not I find it beautiful",
                pendingTranslation: "好吧，我们来谈谈英语，以及我是否觉得它很美",
                sourceTextOverride: nil,
                translatedTextOverride: nil
            )
        }
    #endif

    public static func realtimeAppleValidation() -> SnapshotRealtimeBilingualLiveFixture {
        let source =
            "This validation recording keeps moving through a long English sentence without giving the caption renderer " +
            "a convenient newline boundary so the display layer has to wrap it while the transcript stays intact"
        let translation =
            "这段验证录音会持续输出一段很长的英文句子，不给字幕渲染器方便的换行边界，因此显示层必须自行换行，同时保持转录文本本身不被改写"
        return SnapshotRealtimeBilingualLiveFixture(
            translationProvider: .appleTranslator,
            sourceLanguage: .english,
            targetLanguage: .simplifiedChinese,
            captionDisplayMode: .bilingual,
            sentencePairs: [
                SentencePair(original: source, translation: translation),
            ],
            pendingSource: "The current partial recognition result is also deliberately long and does not contain punctuation",
            pendingTranslation: "当前的部分识别结果也故意很长并且没有标点",
            sourceTextOverride: nil,
            translatedTextOverride: nil
        )
    }
}

public struct SnapshotStoreScene {
    public let sourceLanguage: SourceLanguageOption
    public let targetLanguage: TargetLanguageOption
    public let input: String
    public let results: [String: String]

    public static var current: SnapshotStoreScene? {
        let locale = SnapshotLocaleCatalog.current()
        let scene = SnapshotLaunchArguments.value(after: "-SNAPSHOT_SCENE")
        guard locale.id == "en-US" else {
            guard let scene, let results = localizedResults[locale.id]?[scene] else { return nil }
            return SnapshotStoreScene(
                sourceLanguage: .english,
                targetLanguage: locale.targetLanguage,
                input: localizedInputs[scene] ?? "",
                results: Dictionary(uniqueKeysWithValues: zip(localizedModelOrder, results))
            )
        }
        let english: (input: String, results: [String])
        switch scene {
        case "compare":
            english = (
                "Los tacos de este sitio están de muerte. Tengo que volver sí o sí.",
                [
                    "The tacos of this place are to death. I have to return yes or yes.",
                    "The tacos at this site are deadly. I have to come back yes or yes.",
                    "The tacos here are to die for. I'm coming back no matter what.",
                    "This place's tacos are amazing. I have to come back for sure.",
                    "These tacos are killer. I'm definitely coming back.",
                ]
            )
        case "anywhere":
            english = (
                "Nuestro vuelo se ha retrasado, así que movamos la reunión al viernes por la mañana.",
                [
                    "Our flight has been delayed, so let's move the meeting to Friday morning.",
                    "Our flight is delayed, so let's move the meeting to Friday morning.",
                    "Our flight's been delayed, so let's push the meeting to Friday morning.",
                    "Our flight is delayed. Could we move the meeting to Friday morning?",
                    "Since our flight is delayed, let's move the meeting to Friday morning.",
                ]
            )
        default:
            return nil
        }
        return SnapshotStoreScene(
            sourceLanguage: .spanish,
            targetLanguage: .english,
            input: english.input,
            results: Dictionary(uniqueKeysWithValues: zip(localizedModelOrder, english.results))
        )
    }
}

private extension SnapshotStoreScene {
    static let localizedModelOrder = [
        ModelConfig.appleTranslateID, "microsoft-translate", "gpt-5.4", "DeepSeek-V4-Pro", "Kimi-K2.6",
    ]

    static let localizedInputs = [
        "compare": "Break a leg tonight! You've totally got this in the bag.",
        "anywhere": "Our flight has been delayed, so let's move the meeting to Friday morning.",
    ]

    static let localizedResults: [String: [String: [String]]] = [
        "zh-Hans": [
            "compare": [
                "今晚断一条腿！你完全把这个放在包里了。",
                "今晚摔断腿！你已经完全把它装进袋子里了。",
                "今晚演出顺利！你稳赢，没问题的。",
                "祝你今晚一切顺利！这事你稳操胜券。",
                "今晚加油！你肯定没问题。",
            ],
            "anywhere": [
                "我们的航班延误了，所以我们把会议改到周五上午吧。",
                "我们的航班延误了，所以让我们把会议移到星期五早上。",
                "航班延误了，会议改到周五上午吧。",
                "我们的航班延误了，能否把会议改到周五上午？",
                "由于航班延误，我们把会议挪到周五上午吧。",
            ],
        ],
        "ja": [
            "compare": [
                "今夜は足を折って！あなたは完全にこれをバッグに入れました。",
                "今夜は脚を骨折して！完全に袋の中に入っています。",
                "今夜はがんばって！絶対うまくいくよ。",
                "今夜の成功を祈ってる！もう勝ったも同然だよ。",
                "今夜は頑張って！君なら間違いなく大丈夫。",
            ],
            "anywhere": [
                "フライトが遅れているので、会議を金曜日の朝に移しましょう。",
                "私たちのフライトは遅れているので、会議を金曜日の朝に移動しましょう。",
                "フライトが遅れたので、会議は金曜の午前に変更しましょう。",
                "フライトが遅延しています。会議を金曜日の午前に変更できますか？",
                "フライトが遅延したため、会議を金曜の朝にずらしましょう。",
            ],
        ],
        "fr-FR": [
            "compare": [
                "Casse-toi une jambe ce soir ! Tu as totalement ça dans le sac.",
                "Brise une jambe ce soir ! Tu l'as complètement dans le sac.",
                "Merde pour ce soir ! C'est gagné d'avance.",
                "Bonne chance pour ce soir ! Tu vas assurer.",
                "Merde pour ce soir ! Tu vas cartonner, c'est sûr.",
            ],
            "anywhere": [
                "Notre vol a été retardé, alors déplaçons la réunion à vendredi matin.",
                "Notre vol est retardé, alors reportons la réunion à vendredi matin.",
                "Notre vol a du retard, décalons la réunion à vendredi matin.",
                "Notre vol est retardé. Pourrions-nous déplacer la réunion à vendredi matin ?",
                "Comme notre vol est retardé, déplaçons la réunion à vendredi matin.",
            ],
        ],
        "es-ES": [
            "compare": [
                "¡Rómpete una pierna esta noche! Totalmente tienes esto en la bolsa.",
                "¡Rompe una pierna esta noche! Lo tienes totalmente en la bolsa.",
                "¡Mucha mierda esta noche! Lo tienes ganado.",
                "¡Mucha suerte esta noche! Lo vas a bordar.",
                "¡Mucha suerte esta noche! Seguro que te sale genial.",
            ],
            "anywhere": [
                "Nuestro vuelo se ha retrasado, así que movamos la reunión al viernes por la mañana.",
                "Nuestro vuelo está retrasado, así que cambiemos la reunión al viernes por la mañana.",
                "Nuestro vuelo se retrasó; pasemos la reunión al viernes por la mañana.",
                "Nuestro vuelo está retrasado. ¿Podemos mover la reunión al viernes por la mañana?",
                "Como el vuelo se ha retrasado, movamos la reunión al viernes por la mañana.",
            ],
        ],
        "de-DE": [
            "compare": [
                "Brich dir heute Abend ein Bein! Du hast das total in der Tasche.",
                "Brechen Sie heute Abend ein Bein! Sie haben es völlig in der Tasche.",
                "Hals- und Beinbruch für heute Abend! Das hast du so gut wie in der Tasche.",
                "Viel Glück heute Abend! Du schaffst das locker.",
                "Toi, toi, toi für heute Abend! Das wird bestimmt super.",
            ],
            "anywhere": [
                "Unser Flug hat sich verspätet, also verschieben wir das Meeting auf Freitagmorgen.",
                "Unser Flug ist verspätet, also lass uns das Treffen auf Freitagmorgen verlegen.",
                "Unser Flug hat Verspätung – verschieben wir das Meeting auf Freitagvormittag.",
                "Unser Flug ist verspätet. Können wir das Meeting auf Freitagvormittag verschieben?",
                "Da sich unser Flug verspätet, verlegen wir das Meeting auf Freitagmorgen.",
            ],
        ],
        "tr": [
            "compare": [
                "Bu gece bir bacağını kır! Bunu tamamen çantaya aldın.",
                "Bu gece bacak kır! Tamamen çantada var.",
                "Bu akşam bol şans! Bu iş sende, hiç merak etme.",
                "Bu akşam başarılar! Bu iş çantada keklik.",
                "Bu akşam başarılar! Kesinlikle harika olacaksın.",
            ],
            "anywhere": [
                "Uçuşumuz ertelendi, bu yüzden toplantıyı cuma sabahına alalım.",
                "Uçuşumuz gecikti, bu yüzden toplantıyı cuma sabahına taşıyalım.",
                "Uçuşumuz rötar yaptı, toplantıyı cuma sabahına alalım.",
                "Uçuşumuz gecikti. Toplantıyı cuma sabahına alabilir miyiz?",
                "Uçuşumuz geciktiği için toplantıyı cuma sabahına erteleyelim.",
            ],
        ],
    ]
}

private extension SnapshotLaunchArguments {
    static func isExtensionPreview(
        in arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        arguments.contains("-SNAPSHOT_EXTENSION_PREVIEW")
    }
}
