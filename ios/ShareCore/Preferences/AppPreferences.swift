//
//  AppPreferences.swift
//  ShareCore
//
//  Created by Codex on 2025/10/27.
//

import Combine
import Foundation
import os

private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "Preferences")

public final class AppPreferences: ObservableObject {
    public static let appGroupSuiteName = "group.com.zanderwang.AITranslator"
    private static let sharedDefaultsInstance: UserDefaults = AppPreferences.resolveSharedDefaults()

    public static var sharedDefaults: UserDefaults {
        sharedDefaultsInstance
    }

    public static let shared = AppPreferences()

    @Published public private(set) var targetLanguage: TargetLanguageOption
    @Published public private(set) var sourceLanguage: SourceLanguageOption
    @Published public private(set) var currentConfigName: String?
    @Published public private(set) var useICloudForConfig: Bool
    @Published public private(set) var voiceActionHintDismissed: Bool
    @Published public private(set) var enabledModelIDs: Set<String>
    @Published public private(set) var modelResultOrder: ModelResultOrder
    @Published public private(set) var modelListOrder: ModelListOrder
    /// Translating a single word or short phrase returns a dictionary-style entry.
    @Published public private(set) var wordLookupEnabled: Bool
    /// AI translation results open as sentence pairs instead of one block.
    @Published public private(set) var defaultsToSentencePairs: Bool
    @Published public private(set) var chatModelID: String?
    @Published public private(set) var selectedVoiceID: String
    @Published public private(set) var isPremium: Bool
    @Published public private(set) var hasAcceptedDataSharing: Bool
    @Published public private(set) var hasSeenIOSPaywallOnboarding: Bool
    @Published public private(set) var hasSeenDefaultTranslationOnboarding: Bool
    @Published public private(set) var hasCompletedDefaultTranslationTrial: Bool
    @Published public private(set) var lastDefaultTranslationTrialAt: Date?
    @Published public private(set) var accentTheme: AccentTheme
    @Published public private(set) var appleTranslateInstalledLanguages: Set<String>
    #if os(macOS)
        /// Shared storage stays compatible; only Direct observes this value to start capture.
        @Published public private(set) var textSelectionTranslationEnabled: Bool
        /// User-resizable height for the menu bar quick translate popover.
        /// Height defaults to 420pt and can grow up to 80% of the active
        /// screen's visible height via the bottom drag handle in
        /// `MenuBarPopoverView`.
        @Published public private(set) var menuBarPopoverHeight: CGFloat
        public static let menuBarPopoverDefaultHeight: CGFloat = 420
        public static let menuBarPopoverMinHeight: CGFloat = 420

        /// User-resizable width for the menu bar quick translate popover.
        /// Width defaults to 360pt and can grow up to 80% of the active
        /// screen's visible width via the right-edge drag handle in
        /// `MenuBarPopoverView`.
        @Published public private(set) var menuBarPopoverWidth: CGFloat
        public static let menuBarPopoverDefaultWidth: CGFloat = 360
        public static let menuBarPopoverMinWidth: CGFloat = 360

        /// User-resizable size for the accessibility text-selection
        /// translation popup. Persisted so each new selection reuses the
        /// last size instead of resetting to the default.
        @Published public private(set) var selectionPopupWidth: CGFloat
        @Published public private(set) var selectionPopupHeight: CGFloat
        /// Last user-selected origin for the accessibility text-selection popup.
        @Published public private(set) var selectionPopupOrigin: CGPoint?
        public static let selectionPopupDefaultSize = CGSize(width: 400, height: 320)
        public static let selectionPopupMinSize = CGSize(width: 320, height: 200)
        public static let selectionPopupMaxSize = CGSize(width: 900, height: 800)
        @Published public private(set) var realtimeCaptionWindowMode: RealtimeCaptionWindowMode
        @Published public private(set) var realtimeCaptionPrivacyModeEnabled: Bool
    #endif

    @Published public private(set) var realtimeTargetLanguage: TargetLanguageOption
    @Published public private(set) var realtimeSourceLanguage: SourceLanguageOption
    @Published public private(set) var realtimeTranslationProvider: RealtimeTranslationProvider
    @Published public private(set) var realtimeRecognitionEngine: RealtimeRecognitionEngine
    @Published public private(set) var realtimeRecognitionModelID: String
    @Published public private(set) var realtimeShowCaptions: Bool
    @Published public private(set) var realtimeDualInputHistoryRecordingEnabled: Bool
    @Published public private(set) var realtimeCaptionDisplayMode: RealtimeCaptionDisplayMode
    @Published public private(set) var realtimeSentenceBySentenceEnabled: Bool
    @Published public private(set) var realtimeCaptionAppearance: RealtimeCaptionAppearance
    #if os(iOS)
        @Published public private(set) var realtimePictureInPictureEnabled: Bool
        @Published public private(set) var realtimePictureInPictureSize: RealtimePictureInPictureSize
        @Published public private(set) var realtimeSpeechPlaybackEnabled: Bool
    #endif

    private let defaults: UserDefaults
    private var notificationObserver: NSObjectProtocol?
    private var isRefreshing = false
    private let writingDefaultsDepth = OSAllocatedUnfairLock(initialState: 0)

    init(
        defaults: UserDefaults = AppPreferences.resolveSharedDefaults(),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) {
        self.defaults = defaults

        RetiredRealtimeAzureMigration.cleanup(defaults: defaults)

        targetLanguage = AppPreferences.readTargetLanguage(from: defaults)
        sourceLanguage = AppPreferences.readSourceLanguage(from: defaults)
        currentConfigName = defaults.string(forKey: StorageKeys.currentConfigName)
        useICloudForConfig = defaults.bool(forKey: StorageKeys.useICloudForConfig)
        voiceActionHintDismissed = defaults.bool(forKey: StorageKeys.voiceActionHintDismissed)
        enabledModelIDs = AppPreferences.readEnabledModelIDs(from: defaults)
        modelResultOrder = AppPreferences.readModelResultOrder(from: defaults)
        modelListOrder = AppPreferences.readModelListOrder(from: defaults)
        wordLookupEnabled = defaults.object(forKey: StorageKeys.wordLookupEnabled) as? Bool ?? true
        defaultsToSentencePairs = defaults.bool(forKey: StorageKeys.defaultsToSentencePairs)
        chatModelID = defaults.string(forKey: StorageKeys.chatModelID)
        selectedVoiceID = defaults.string(forKey: StorageKeys.selectedVoiceID) ?? VoiceConfig.defaultVoiceID
        isPremium = defaults.bool(forKey: StorageKeys.isPremium)
        hasAcceptedDataSharing = defaults.bool(forKey: StorageKeys.hasAcceptedDataSharing)
        hasSeenIOSPaywallOnboarding = defaults.bool(forKey: StorageKeys.hasSeenIOSPaywallOnboarding)
        hasSeenDefaultTranslationOnboarding = defaults.bool(forKey: StorageKeys.hasSeenDefaultTranslationOnboarding)
        hasCompletedDefaultTranslationTrial = defaults.bool(forKey: StorageKeys.hasCompletedDefaultTranslationTrial)
        lastDefaultTranslationTrialAt = defaults.object(forKey: StorageKeys.lastDefaultTranslationTrialAt) as? Date
        accentTheme = AppPreferences.readAccentTheme(from: defaults)
        appleTranslateInstalledLanguages = AppPreferences.readInstalledLanguages(from: defaults)

        // Clean up stale custom directory bookmark data from previous versions
        defaults.removeObject(forKey: "custom_config_directory")

        #if os(macOS)
            textSelectionTranslationEnabled = defaults.bool(forKey: StorageKeys.textSelectionTranslationEnabled)
            menuBarPopoverHeight = AppPreferences.readMenuBarPopoverHeight(from: defaults)
            menuBarPopoverWidth = AppPreferences.readMenuBarPopoverWidth(from: defaults)
            let storedSelectionSize = AppPreferences.readSelectionPopupSize(from: defaults)
            selectionPopupWidth = storedSelectionSize.width
            selectionPopupHeight = storedSelectionSize.height
            selectionPopupOrigin = AppPreferences.readSelectionPopupOrigin(from: defaults)
            realtimeCaptionWindowMode = AppPreferences.readRealtimeCaptionWindowMode(from: defaults)
            realtimeCaptionPrivacyModeEnabled = AppPreferences.readRealtimeCaptionPrivacyModeEnabled(from: defaults)
        #endif

        realtimeTargetLanguage = AppPreferences.readRealtimeTargetLanguage(
            from: defaults,
            preferredLanguages: preferredLanguages
        )
        realtimeSourceLanguage = AppPreferences.readRealtimeSourceLanguage(from: defaults)
        realtimeTranslationProvider = AppPreferences.readRealtimeTranslationProvider(from: defaults)
        realtimeRecognitionEngine = AppPreferences.readRealtimeRecognitionEngine(from: defaults)
        realtimeRecognitionModelID = AppPreferences.readRealtimeRecognitionModelID(from: defaults)
        realtimeShowCaptions = AppPreferences.readRealtimeShowCaptions(from: defaults)
        realtimeDualInputHistoryRecordingEnabled = defaults.bool(
            forKey: StorageKeys.realtimeDualInputHistoryRecordingEnabled
        )
        realtimeCaptionDisplayMode = defaults.string(forKey: StorageKeys.realtimeCaptionDisplayMode)
            .flatMap(RealtimeCaptionDisplayMode.init(rawValue:)) ?? .bilingual
        realtimeSentenceBySentenceEnabled = AppPreferences.readRealtimeSentenceBySentenceEnabled(from: defaults)
        realtimeCaptionAppearance = AppPreferences.readRealtimeCaptionAppearance(from: defaults)
        #if os(iOS)
            realtimePictureInPictureEnabled = defaults
                .object(forKey: StorageKeys.realtimePictureInPictureEnabled) as? Bool ?? true
            realtimePictureInPictureSize = defaults.string(forKey: StorageKeys.realtimePictureInPictureSize)
                .flatMap(RealtimePictureInPictureSize.init(rawValue:)) ?? .standard
            realtimeSpeechPlaybackEnabled = defaults.bool(forKey: StorageKeys.realtimeSpeechPlaybackEnabled)
        #endif

        notificationObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { [weak self] _ in
            guard let self, writingDefaultsDepth.withLock({ $0 }) == 0 else { return }
            DispatchQueue.main.async {
                self.refreshFromDefaults()
            }
        }
    }

    deinit {
        if let notificationObserver {
            NotificationCenter.default.removeObserver(notificationObserver)
        }
    }

    func withDefaultsWrite(_ block: () -> Void) {
        writingDefaultsDepth.withLock { $0 += 1 }
        defer { writingDefaultsDepth.withLock { $0 -= 1 } }
        block()
    }

    private func setPreference<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>,
        to newValue: Value,
        key: String,
        encode: (Value) -> Any? = { $0 }
    ) {
        guard self[keyPath: keyPath] != newValue else { return }
        self[keyPath: keyPath] = newValue
        withDefaultsWrite {
            if let encoded = encode(newValue) {
                defaults.set(encoded, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    private func setEncodedPreference<Value: Equatable & Encodable>(
        _ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>,
        to newValue: Value,
        key: String
    ) {
        guard self[keyPath: keyPath] != newValue, let data = try? JSONEncoder().encode(newValue) else { return }
        self[keyPath: keyPath] = newValue
        withDefaultsWrite {
            defaults.set(data, forKey: key)
        }
    }

    private func setLanguagePreference<Value: Equatable & RawRepresentable>(
        _ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>,
        to option: Value,
        key: String,
        field: String,
        reason: String
    ) where Value.RawValue == String {
        let oldValue = self[keyPath: keyPath]
        guard oldValue != option else { return }
        self[keyPath: keyPath] = option
        withDefaultsWrite {
            defaults.set(option.rawValue, forKey: key)
        }
        logLanguageChange(field: field, from: oldValue.rawValue, to: option.rawValue, reason: reason)
    }

    public func setTargetLanguage(
        _ option: TargetLanguageOption,
        reason: String = "AppPreferences.setTargetLanguage"
    ) {
        setLanguagePreference(
            \.targetLanguage,
            to: option,
            key: TargetLanguageOption.storageKey,
            field: "targetLanguage",
            reason: reason
        )
    }

    public func setSourceLanguage(
        _ option: SourceLanguageOption,
        reason: String = "AppPreferences.setSourceLanguage"
    ) {
        setLanguagePreference(
            \.sourceLanguage,
            to: option,
            key: SourceLanguageOption.storageKey,
            field: "sourceLanguage",
            reason: reason
        )
    }

    public func setModelResultOrder(_ order: ModelResultOrder) {
        setPreference(\.modelResultOrder, to: order, key: StorageKeys.modelResultOrder, encode: \.rawValue)
    }

    public func setWordLookupEnabled(_ enabled: Bool) {
        setPreference(\.wordLookupEnabled, to: enabled, key: StorageKeys.wordLookupEnabled)
    }

    public func setDefaultsToSentencePairs(_ enabled: Bool) {
        setPreference(\.defaultsToSentencePairs, to: enabled, key: StorageKeys.defaultsToSentencePairs)
    }

    public func setModelListOrder(_ order: ModelListOrder) {
        setEncodedPreference(\.modelListOrder, to: order, key: StorageKeys.modelListOrder)
    }

    private static func readModelListOrder(from defaults: UserDefaults) -> ModelListOrder {
        guard let data = defaults.data(forKey: StorageKeys.modelListOrder),
              let order = try? JSONDecoder().decode(ModelListOrder.self, from: data)
        else { return ModelListOrder() }
        return order
    }

    private static func readModelResultOrder(from defaults: UserDefaults) -> ModelResultOrder {
        guard let stored = defaults.string(forKey: StorageKeys.modelResultOrder) else {
            return .firstCompletedFirst
        }
        if stored == "lastCompletedFirst" {
            return .firstCompletedFirst
        }
        guard let order = ModelResultOrder(rawValue: stored) else {
            logger.error("Invalid model result order: \(stored, privacy: .public)")
            return .firstCompletedFirst
        }
        return order
    }

    public func setCurrentConfigName(_ name: String?) {
        setPreference(\.currentConfigName, to: name, key: StorageKeys.currentConfigName, encode: { $0 })
    }

    public func setVoiceActionHintDismissed(_ dismissed: Bool) {
        setPreference(\.voiceActionHintDismissed, to: dismissed, key: StorageKeys.voiceActionHintDismissed)
    }

    public func setHasSeenIOSPaywallOnboarding(_ seen: Bool) {
        setPreference(\.hasSeenIOSPaywallOnboarding, to: seen, key: StorageKeys.hasSeenIOSPaywallOnboarding)
    }

    public func setHasSeenDefaultTranslationOnboarding(_ seen: Bool) {
        setPreference(\.hasSeenDefaultTranslationOnboarding, to: seen, key: StorageKeys.hasSeenDefaultTranslationOnboarding)
    }

    public func recordDefaultTranslationTrialInvocation(date: Date = Date()) {
        hasCompletedDefaultTranslationTrial = true
        lastDefaultTranslationTrialAt = date
        withDefaultsWrite {
            defaults.set(true, forKey: StorageKeys.hasCompletedDefaultTranslationTrial)
            defaults.set(date, forKey: StorageKeys.lastDefaultTranslationTrialAt)
        }
        // Wake the main app immediately. UserDefaults cross-process reads are
        // eventually consistent, so the onboarding view also needs the Darwin
        // notification to refresh on the next runloop instead of waiting for
        // its 1s poll tick.
        DefaultTranslationTrialNotifier.post()
    }

    #if os(macOS)
        public func setMenuBarPopoverHeight(_ height: CGFloat, persist: Bool = true) {
            let clamped = max(AppPreferences.menuBarPopoverMinHeight, height.rounded())
            if menuBarPopoverHeight != clamped {
                menuBarPopoverHeight = clamped
            }
            if persist {
                withDefaultsWrite {
                    defaults.set(Double(clamped), forKey: StorageKeys.menuBarPopoverHeight)
                }
            }
        }

        public func setMenuBarPopoverWidth(_ width: CGFloat, persist: Bool = true) {
            let clamped = max(AppPreferences.menuBarPopoverMinWidth, width.rounded())
            if menuBarPopoverWidth != clamped {
                menuBarPopoverWidth = clamped
            }
            if persist {
                withDefaultsWrite {
                    defaults.set(Double(clamped), forKey: StorageKeys.menuBarPopoverWidth)
                }
            }
        }

        public var selectionPopupSize: CGSize {
            CGSize(width: selectionPopupWidth, height: selectionPopupHeight)
        }

        public func setSelectionPopupSize(_ size: CGSize) {
            let clamped = AppPreferences.clampSelectionPopupSize(size)
            let widthChanged = abs(selectionPopupWidth - clamped.width) > 0.5
            let heightChanged = abs(selectionPopupHeight - clamped.height) > 0.5
            guard widthChanged || heightChanged else { return }

            selectionPopupWidth = clamped.width
            selectionPopupHeight = clamped.height
            withDefaultsWrite {
                defaults.set(Double(clamped.width), forKey: StorageKeys.selectionPopupWidth)
                defaults.set(Double(clamped.height), forKey: StorageKeys.selectionPopupHeight)
            }
        }

        public func setSelectionPopupOrigin(_ origin: CGPoint?) {
            guard selectionPopupOrigin != origin else { return }

            selectionPopupOrigin = origin
            withDefaultsWrite {
                if let origin {
                    defaults.set(Double(origin.x), forKey: StorageKeys.selectionPopupOriginX)
                    defaults.set(Double(origin.y), forKey: StorageKeys.selectionPopupOriginY)
                } else {
                    defaults.removeObject(forKey: StorageKeys.selectionPopupOriginX)
                    defaults.removeObject(forKey: StorageKeys.selectionPopupOriginY)
                }
            }
        }

        public func setRealtimeCaptionWindowMode(_ mode: RealtimeCaptionWindowMode) {
            setPreference(\.realtimeCaptionWindowMode, to: mode, key: StorageKeys.realtimeCaptionWindowMode, encode: \.rawValue)
        }

        public func setRealtimeCaptionPrivacyModeEnabled(_ enabled: Bool) {
            setPreference(
                \.realtimeCaptionPrivacyModeEnabled,
                to: enabled,
                key: StorageKeys.realtimeCaptionPrivacyModeEnabled
            )
        }
    #endif

    public func setRealtimeTargetLanguage(
        _ option: TargetLanguageOption,
        reason: String = "AppPreferences.setRealtimeTargetLanguage"
    ) {
        setLanguagePreference(
            \.realtimeTargetLanguage,
            to: option,
            key: StorageKeys.realtimeTargetLanguage,
            field: "realtimeTargetLanguage",
            reason: reason
        )
    }

    public func setRealtimeSourceLanguage(
        _ option: SourceLanguageOption,
        reason: String = "AppPreferences.setRealtimeSourceLanguage"
    ) {
        setLanguagePreference(
            \.realtimeSourceLanguage,
            to: option,
            key: StorageKeys.realtimeSourceLanguage,
            field: "realtimeSourceLanguage",
            reason: reason
        )
    }

    public func setRealtimeTranslationProvider(_ provider: RealtimeTranslationProvider) {
        setPreference(
            \.realtimeTranslationProvider,
            to: provider,
            key: StorageKeys.realtimeTranslationProvider,
            encode: \.rawValue
        )
    }

    public func setRealtimeRecognitionEngine(_ engine: RealtimeRecognitionEngine) {
        guard realtimeRecognitionEngine != engine else { return }

        realtimeRecognitionEngine = engine
        withDefaultsWrite {
            defaults.set(engine.rawValue, forKey: StorageKeys.realtimeRecognitionEngine)
        }
        setRealtimeRecognitionModelID(RecognitionModelStore.descriptor(for: engine).id)
    }

    public func setRealtimeRecognitionModelID(_ modelID: String) {
        setPreference(
            \.realtimeRecognitionModelID,
            to: AppPreferences.validRealtimeRecognitionModelID(modelID),
            key: StorageKeys.realtimeRecognitionModelID
        )
    }

    public func setRealtimeShowCaptions(_ enabled: Bool) {
        setPreference(\.realtimeShowCaptions, to: enabled, key: StorageKeys.realtimeShowCaptions)
    }

    public func setRealtimeDualInputHistoryRecordingEnabled(_ enabled: Bool) {
        setPreference(
            \.realtimeDualInputHistoryRecordingEnabled,
            to: enabled,
            key: StorageKeys.realtimeDualInputHistoryRecordingEnabled
        )
    }

    public func setRealtimeCaptionDisplayMode(_ mode: RealtimeCaptionDisplayMode) {
        setPreference(
            \.realtimeCaptionDisplayMode,
            to: mode,
            key: StorageKeys.realtimeCaptionDisplayMode,
            encode: \.rawValue
        )
    }

    public func setRealtimeSentenceBySentenceEnabled(_ enabled: Bool) {
        setPreference(
            \.realtimeSentenceBySentenceEnabled,
            to: enabled,
            key: StorageKeys.realtimeSentenceBySentenceEnabled
        )
    }

    public func setRealtimeCaptionAppearance(_ appearance: RealtimeCaptionAppearance) {
        setEncodedPreference(\.realtimeCaptionAppearance, to: appearance, key: StorageKeys.realtimeCaptionAppearance)
    }

    private static func readRealtimeCaptionAppearance(from defaults: UserDefaults) -> RealtimeCaptionAppearance {
        guard let data = defaults.data(forKey: StorageKeys.realtimeCaptionAppearance),
              let appearance = try? JSONDecoder().decode(RealtimeCaptionAppearance.self, from: data)
        else { return RealtimeCaptionAppearance() }
        return appearance
    }

    #if os(iOS)
        public func setRealtimeSpeechPlaybackEnabled(_ enabled: Bool) {
            setPreference(
                \.realtimeSpeechPlaybackEnabled,
                to: enabled,
                key: StorageKeys.realtimeSpeechPlaybackEnabled
            )
        }

        public func setRealtimePictureInPictureEnabled(_ enabled: Bool) {
            setPreference(
                \.realtimePictureInPictureEnabled,
                to: enabled,
                key: StorageKeys.realtimePictureInPictureEnabled
            )
        }

        public func setRealtimePictureInPictureSize(_ size: RealtimePictureInPictureSize) {
            setPreference(
                \.realtimePictureInPictureSize,
                to: size,
                key: StorageKeys.realtimePictureInPictureSize,
                encode: \.rawValue
            )
        }

    #endif

    // MARK: - Enabled Models (flat model architecture)

    public func setEnabledModelIDs(_ ids: Set<String>) {
        setPreference(\.enabledModelIDs, to: ids, key: StorageKeys.enabledModels, encode: { Array($0) })
    }

    public func setChatModelID(_ modelID: String?) {
        setPreference(\.chatModelID, to: modelID, key: StorageKeys.chatModelID, encode: { $0 })
    }

    // MARK: - Apple Translate Installed Languages

    public func setAppleTranslateInstalledLanguages(_ languages: Set<String>) {
        setPreference(
            \.appleTranslateInstalledLanguages,
            to: languages,
            key: StorageKeys.appleTranslateInstalledLanguages,
            encode: { Array($0) }
        )
    }

    // MARK: - Voice Selection

    public func setSelectedVoiceID(_ voiceID: String) {
        setPreference(\.selectedVoiceID, to: voiceID, key: StorageKeys.selectedVoiceID)
    }

    // MARK: - Data Sharing Consent

    public func setHasAcceptedDataSharing(_ accepted: Bool) {
        setPreference(\.hasAcceptedDataSharing, to: accepted, key: StorageKeys.hasAcceptedDataSharing)
    }

    // MARK: - Accent Theme

    public func setAccentTheme(_ theme: AccentTheme) {
        setPreference(\.accentTheme, to: theme, key: StorageKeys.accentTheme, encode: \.rawValue)
    }

    // MARK: - Satisfaction Prompt

    public var shouldShowSatisfactionPrompt: Bool {
        let lastDate = defaults.object(forKey: StorageKeys.satisfactionPromptLastResponseDate) as? Date

        return lastDate.map { Date().timeIntervalSince($0) >= 7 * 24 * 3600 } ?? true
    }

    public func markSatisfactionPromptResponded() {
        withDefaultsWrite {
            defaults.set(Date(), forKey: StorageKeys.satisfactionPromptLastResponseDate)
        }
    }

    // MARK: - System Review Prompt

    static let systemReviewSuccessStreakThreshold = 3

    /// Records a finished translation request and returns `true` when the system review
    /// prompt should be requested: the latest consecutive requests all succeeded.
    public func recordTranslationOutcomeForReview(succeeded: Bool) -> Bool {
        guard succeeded else {
            withDefaultsWrite {
                defaults.set(0, forKey: StorageKeys.systemReviewSuccessStreak)
            }
            return false
        }
        let streak = defaults.integer(forKey: StorageKeys.systemReviewSuccessStreak) + 1
        guard streak >= Self.systemReviewSuccessStreakThreshold else {
            withDefaultsWrite {
                defaults.set(streak, forKey: StorageKeys.systemReviewSuccessStreak)
            }
            return false
        }
        // StoreKit caps actual display at three times per year; the 7-day gap and streak
        // reset avoid spending those slots back to back.
        if let lastDate = defaults.object(forKey: StorageKeys.systemReviewLastRequestDate) as? Date,
           Date().timeIntervalSince(lastDate) < 7 * 24 * 3600
        {
            withDefaultsWrite {
                defaults.set(streak, forKey: StorageKeys.systemReviewSuccessStreak)
            }
            return false
        }
        withDefaultsWrite {
            defaults.set(0, forKey: StorageKeys.systemReviewSuccessStreak)
            defaults.set(Date(), forKey: StorageKeys.systemReviewLastRequestDate)
        }
        return true
    }

    private static let iCloudDocumentsLock = NSLock()
    private nonisolated(unsafe) static var cachedICloudDocuments: (identity: (any NSObjectProtocol)?, url: URL?)?

    /// Returns the iCloud Documents directory URL if available
    /// Resolving the container can block, and every configuration file access asks for it,
    /// so the URL is cached until the iCloud account changes.
    public static var iCloudDocumentsURL: URL? {
        let identity: (any NSObjectProtocol)? = FileManager.default.ubiquityIdentityToken
        iCloudDocumentsLock.lock()
        defer { iCloudDocumentsLock.unlock() }
        if let cachedICloudDocuments,
           cachedICloudDocuments.identity?.isEqual(identity) ?? (identity == nil)
        {
            return cachedICloudDocuments.url
        }
        let url = identity == nil ? nil : FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true)
        cachedICloudDocuments = (identity, url)
        return url
    }

    public func refreshFromDefaults() {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let d = defaults
        sync(\.modelResultOrder, AppPreferences.readModelResultOrder(from: d))
        sync(\.modelListOrder, AppPreferences.readModelListOrder(from: d))
        sync(\.wordLookupEnabled, d.object(forKey: StorageKeys.wordLookupEnabled) as? Bool ?? true)
        sync(\.defaultsToSentencePairs, d.bool(forKey: StorageKeys.defaultsToSentencePairs))
        syncLanguage(\.targetLanguage, AppPreferences.readTargetLanguage(from: d), field: "targetLanguage")
        syncLanguage(\.sourceLanguage, AppPreferences.readSourceLanguage(from: d), field: "sourceLanguage")
        sync(\.currentConfigName, d.string(forKey: StorageKeys.currentConfigName))
        sync(\.useICloudForConfig, d.bool(forKey: StorageKeys.useICloudForConfig))

        #if os(macOS)
            sync(\.textSelectionTranslationEnabled, d.bool(forKey: StorageKeys.textSelectionTranslationEnabled))
            sync(\.menuBarPopoverHeight, AppPreferences.readMenuBarPopoverHeight(from: d))
            sync(\.menuBarPopoverWidth, AppPreferences.readMenuBarPopoverWidth(from: d))
            let storedSelectionSize = AppPreferences.readSelectionPopupSize(from: d)
            if abs(selectionPopupWidth - storedSelectionSize.width) > 0.5 {
                selectionPopupWidth = storedSelectionSize.width
            }
            if abs(selectionPopupHeight - storedSelectionSize.height) > 0.5 {
                selectionPopupHeight = storedSelectionSize.height
            }
            sync(\.selectionPopupOrigin, AppPreferences.readSelectionPopupOrigin(from: d))
            sync(\.realtimeCaptionWindowMode, AppPreferences.readRealtimeCaptionWindowMode(from: d))
            sync(
                \.realtimeCaptionPrivacyModeEnabled,
                AppPreferences.readRealtimeCaptionPrivacyModeEnabled(from: d)
            )
        #endif

        syncLanguage(
            \.realtimeTargetLanguage,
            AppPreferences.readRealtimeTargetLanguage(from: d, preferredLanguages: Locale.preferredLanguages),
            field: "realtimeTargetLanguage"
        )
        syncLanguage(
            \.realtimeSourceLanguage,
            AppPreferences.readRealtimeSourceLanguage(from: d),
            field: "realtimeSourceLanguage"
        )
        sync(\.realtimeTranslationProvider, AppPreferences.readRealtimeTranslationProvider(from: d))
        sync(\.realtimeRecognitionEngine, AppPreferences.readRealtimeRecognitionEngine(from: d))
        sync(\.realtimeRecognitionModelID, AppPreferences.readRealtimeRecognitionModelID(from: d))
        sync(\.realtimeShowCaptions, AppPreferences.readRealtimeShowCaptions(from: d))
        sync(
            \.realtimeDualInputHistoryRecordingEnabled,
            d.bool(forKey: StorageKeys.realtimeDualInputHistoryRecordingEnabled)
        )
        sync(
            \.realtimeCaptionDisplayMode,
            d.string(forKey: StorageKeys.realtimeCaptionDisplayMode)
                .flatMap(RealtimeCaptionDisplayMode.init(rawValue:)) ?? .bilingual
        )
        sync(
            \.realtimeSentenceBySentenceEnabled,
            AppPreferences.readRealtimeSentenceBySentenceEnabled(from: d)
        )
        sync(\.realtimeCaptionAppearance, AppPreferences.readRealtimeCaptionAppearance(from: d))
        #if os(iOS)
            sync(
                \.realtimePictureInPictureEnabled,
                d.object(forKey: StorageKeys.realtimePictureInPictureEnabled) as? Bool ?? true
            )
            sync(
                \.realtimePictureInPictureSize,
                d.string(forKey: StorageKeys.realtimePictureInPictureSize)
                    .flatMap(RealtimePictureInPictureSize.init(rawValue:)) ?? .standard
            )
            sync(\.realtimeSpeechPlaybackEnabled, d.bool(forKey: StorageKeys.realtimeSpeechPlaybackEnabled))
        #endif

        sync(\.enabledModelIDs, AppPreferences.readEnabledModelIDs(from: d))
        sync(\.chatModelID, d.string(forKey: StorageKeys.chatModelID))
        sync(\.selectedVoiceID, d.string(forKey: StorageKeys.selectedVoiceID) ?? VoiceConfig.defaultVoiceID)
        sync(\.isPremium, d.bool(forKey: StorageKeys.isPremium))
        sync(\.hasAcceptedDataSharing, d.bool(forKey: StorageKeys.hasAcceptedDataSharing))
        sync(\.hasSeenIOSPaywallOnboarding, d.bool(forKey: StorageKeys.hasSeenIOSPaywallOnboarding))
        sync(\.hasSeenDefaultTranslationOnboarding, d.bool(forKey: StorageKeys.hasSeenDefaultTranslationOnboarding))
        sync(\.hasCompletedDefaultTranslationTrial, d.bool(forKey: StorageKeys.hasCompletedDefaultTranslationTrial))
        sync(\.lastDefaultTranslationTrialAt, d.object(forKey: StorageKeys.lastDefaultTranslationTrialAt) as? Date)
        sync(\.accentTheme, AppPreferences.readAccentTheme(from: d))
        sync(\.voiceActionHintDismissed, d.bool(forKey: StorageKeys.voiceActionHintDismissed))
        sync(\.appleTranslateInstalledLanguages, AppPreferences.readInstalledLanguages(from: d))
    }

    /// Publishes `value` only when it differs, so unchanged keys do not re-render observers.
    private func sync<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    private func syncLanguage<Value: Equatable & RawRepresentable>(
        _ keyPath: ReferenceWritableKeyPath<AppPreferences, Value>,
        _ value: Value,
        field: String
    ) where Value.RawValue == String {
        let oldValue = self[keyPath: keyPath]
        guard oldValue != value else { return }
        self[keyPath: keyPath] = value
        logLanguageChange(field: field, from: oldValue.rawValue, to: value.rawValue, reason: "UserDefaults refresh")
    }

    private static func resolveSharedDefaults() -> UserDefaults {
        UserDefaults.standard.addSuite(named: appGroupSuiteName)

        guard let defaults = UserDefaults(suiteName: appGroupSuiteName) else {
            assertionFailure("App group defaults unavailable. Falling back to standard defaults.")
            return .standard
        }
        return defaults
    }

    private func logLanguageChange(field: String, from oldValue: String?, to newValue: String?, reason: String) {
        let message = LanguageChangeLog.message(
            scope: "Preferences",
            field: field,
            from: oldValue,
            to: newValue,
            reason: reason
        )
        logger.debug("\(message, privacy: .public)")
    }

    private static func readTargetLanguage(from defaults: UserDefaults) -> TargetLanguageOption {
        let stored = defaults.string(forKey: TargetLanguageOption.storageKey)
        return TargetLanguageOption(rawValue: stored ?? "") ?? .appLanguage
    }

    private static func readSourceLanguage(from defaults: UserDefaults) -> SourceLanguageOption {
        let stored = defaults.string(forKey: SourceLanguageOption.storageKey)
        return SourceLanguageOption(rawValue: stored ?? "") ?? .auto
    }

    private static func readAccentTheme(from defaults: UserDefaults) -> AccentTheme {
        AccentTheme(rawValue: defaults.string(forKey: StorageKeys.accentTheme) ?? "") ?? .default
    }

    private static func readEnabledModelIDs(from defaults: UserDefaults) -> Set<String> {
        guard let array = defaults.stringArray(forKey: StorageKeys.enabledModels) else {
            return []
        }
        return migratingRetiredModelIDs(Set(array))
    }

    /// Google Translate was removed. Users who relied on it alone move to Microsoft Translate;
    /// otherwise the retired ID is dropped so it cannot count as a selection.
    private static func migratingRetiredModelIDs(_ ids: Set<String>) -> Set<String> {
        let retiredGoogleTranslateID = "google-translate"
        guard ids.contains(retiredGoogleTranslateID) else { return ids }
        let remaining = ids.subtracting([retiredGoogleTranslateID])
        return remaining.isEmpty ? [ModelConfig.microsoftTranslateID] : remaining
    }

    private static func readInstalledLanguages(from defaults: UserDefaults) -> Set<String> {
        guard let array = defaults.stringArray(forKey: StorageKeys.appleTranslateInstalledLanguages) else {
            return []
        }
        return Set(array)
    }

    #if os(macOS)
        private static func readMenuBarPopoverHeight(from defaults: UserDefaults) -> CGFloat {
            let stored = defaults.double(forKey: StorageKeys.menuBarPopoverHeight)
            guard stored > 0 else { return menuBarPopoverDefaultHeight }
            return max(menuBarPopoverMinHeight, CGFloat(stored))
        }

        private static func readMenuBarPopoverWidth(from defaults: UserDefaults) -> CGFloat {
            let stored = defaults.double(forKey: StorageKeys.menuBarPopoverWidth)
            guard stored > 0 else { return menuBarPopoverDefaultWidth }
            return max(menuBarPopoverMinWidth, CGFloat(stored))
        }

        private static func readSelectionPopupSize(from defaults: UserDefaults) -> CGSize {
            let storedW = defaults.double(forKey: StorageKeys.selectionPopupWidth)
            let storedH = defaults.double(forKey: StorageKeys.selectionPopupHeight)
            let width = storedW > 0 ? CGFloat(storedW) : selectionPopupDefaultSize.width
            let height = storedH > 0 ? CGFloat(storedH) : selectionPopupDefaultSize.height
            return clampSelectionPopupSize(CGSize(width: width, height: height))
        }

        private static func readSelectionPopupOrigin(from defaults: UserDefaults) -> CGPoint? {
            guard defaults.object(forKey: StorageKeys.selectionPopupOriginX) != nil,
                  defaults.object(forKey: StorageKeys.selectionPopupOriginY) != nil
            else {
                return nil
            }
            return CGPoint(
                x: defaults.double(forKey: StorageKeys.selectionPopupOriginX),
                y: defaults.double(forKey: StorageKeys.selectionPopupOriginY)
            )
        }

        fileprivate static func clampSelectionPopupSize(_ size: CGSize) -> CGSize {
            let clampedWidth = min(max(selectionPopupMinSize.width, size.width.rounded()), selectionPopupMaxSize.width)
            let clampedHeight = min(max(selectionPopupMinSize.height, size.height.rounded()), selectionPopupMaxSize.height)
            return CGSize(width: clampedWidth, height: clampedHeight)
        }

        private static func readRealtimeCaptionWindowMode(from defaults: UserDefaults) -> RealtimeCaptionWindowMode {
            let stored = defaults.string(forKey: StorageKeys.realtimeCaptionWindowMode)
            return RealtimeCaptionWindowMode(rawValue: stored ?? "") ?? .floating
        }

        private static func readRealtimeCaptionPrivacyModeEnabled(from defaults: UserDefaults) -> Bool {
            guard defaults.object(forKey: StorageKeys.realtimeCaptionPrivacyModeEnabled) != nil else {
                return true
            }
            return defaults.bool(forKey: StorageKeys.realtimeCaptionPrivacyModeEnabled)
        }
    #endif

    private static func readRealtimeTargetLanguage(
        from defaults: UserDefaults,
        preferredLanguages: [String]
    ) -> TargetLanguageOption {
        let stored = defaults.string(forKey: StorageKeys.realtimeTargetLanguage)
        return TargetLanguageOption(rawValue: stored ?? "")
            ?? TargetLanguageOption.defaultRealtimeTargetLanguage(preferredLanguages: preferredLanguages)
    }

    private static func readRealtimeSourceLanguage(from defaults: UserDefaults) -> SourceLanguageOption {
        let stored = defaults.string(forKey: StorageKeys.realtimeSourceLanguage)
        return SourceLanguageOption(rawValue: stored ?? "") ?? .english
    }

    private static func readRealtimeTranslationProvider(from defaults: UserDefaults) -> RealtimeTranslationProvider {
        let stored = defaults.string(forKey: StorageKeys.realtimeTranslationProvider)
        let provider = RealtimeTranslationProvider(rawValue: stored ?? "") ?? .default
        return provider.isAvailableOnCurrentOS ? provider : .default
    }

    private static func readRealtimeRecognitionEngine(from defaults: UserDefaults) -> RealtimeRecognitionEngine {
        let stored = defaults.string(forKey: StorageKeys.realtimeRecognitionEngine)
        return RealtimeRecognitionEngine(rawValue: stored ?? "") ?? .default
    }

    private static func readRealtimeRecognitionModelID(from defaults: UserDefaults) -> String {
        validRealtimeRecognitionModelID(defaults.string(forKey: StorageKeys.realtimeRecognitionModelID))
    }

    private static func validRealtimeRecognitionModelID(_ modelID: String?) -> String {
        guard let modelID else {
            return RecognitionModelStore.defaultRealtimeModel.id
        }
        return RecognitionModelStore.selectableDescriptor(forModelID: modelID).id
    }

    /// Floating captions default to visible; only an explicit user opt-out is persisted.
    private static func readRealtimeShowCaptions(from defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: StorageKeys.realtimeShowCaptions) != nil else {
            return true
        }
        return defaults.bool(forKey: StorageKeys.realtimeShowCaptions)
    }

    private static func readRealtimeSentenceBySentenceEnabled(from defaults: UserDefaults) -> Bool {
        defaults.object(forKey: StorageKeys.realtimeSentenceBySentenceEnabled) as? Bool ?? false
    }
}

private enum StorageKeys {
    static let modelResultOrder = "model_result_order"
    static let modelListOrder = "model_list_order"
    static let wordLookupEnabled = "word_lookup_enabled"
    static let defaultsToSentencePairs = "defaults_to_sentence_pairs"
    static let currentConfigName = "current_config_name"
    static let useICloudForConfig = "use_icloud_for_config"
    static let voiceActionHintDismissed = "voice_action_hint_dismissed"
    /// Key for enabled model IDs (flat model architecture)
    static let enabledModels = "enabled_models"
    static let chatModelID = "chat_model_id"
    /// Key for selected TTS voice ID
    static let selectedVoiceID = "selected_voice_id"
    /// Key for premium subscription status
    static let isPremium = "is_premium_subscriber"
    // Require fresh consent after expanding the disclosure beyond Azure.
    static let hasAcceptedDataSharing = "has_accepted_data_sharing_v2"
    /// Key for one-time iOS first-run paywall onboarding presentation
    static let hasSeenIOSPaywallOnboarding = "has_seen_ios_paywall_onboarding"
    static let hasSeenDefaultTranslationOnboarding = "ios_default_translation_onboarding_seen"
    static let hasCompletedDefaultTranslationTrial = "ios_default_translation_trial_completed"
    static let lastDefaultTranslationTrialAt = "ios_default_translation_trial_last_invoked_at"
    /// Key for accent theme preference
    static let accentTheme = "accent_theme"
    /// Key for Apple Translate installed language codes
    static let appleTranslateInstalledLanguages = "apple_translate_installed_languages"
    #if os(macOS)
        static let textSelectionTranslationEnabled = "text_selection_translation_enabled"
        static let menuBarPopoverHeight = "menu_bar_popover_height"
        static let menuBarPopoverWidth = "menu_bar_popover_width"
        static let selectionPopupWidth = "selection_popup_width"
        static let selectionPopupHeight = "selection_popup_height"
        static let selectionPopupOriginX = "selection_popup_origin_x"
        static let selectionPopupOriginY = "selection_popup_origin_y"
        static let realtimeCaptionWindowMode = "realtime_caption_window_mode"
        static let realtimeCaptionPrivacyModeEnabled = "realtime_caption_privacy_mode_enabled"
    #endif
    static let realtimeTargetLanguage = "realtime_target_language_code"
    static let realtimeSourceLanguage = "realtime_source_language_code"
    static let realtimeTranslationProvider = "realtime_translation_provider"
    static let realtimeRecognitionEngine = "realtime_recognition_engine"
    static let realtimeRecognitionModelID = "realtime_recognition_model_id"
    static let realtimeShowCaptions = "realtime_show_captions"
    static let realtimeDualInputHistoryRecordingEnabled = "realtime_dual_input_history_recording_enabled"
    static let realtimeCaptionDisplayMode = "realtime_caption_display_mode"
    static let realtimeSentenceBySentenceEnabled = "realtime_sentence_by_sentence_enabled"
    static let realtimeCaptionAppearance = "realtime_caption_appearance"
    #if os(iOS)
        static let realtimePictureInPictureEnabled = "realtime_picture_in_picture_enabled"
        static let realtimePictureInPictureSize = "realtime_picture_in_picture_size"
        static let realtimeSpeechPlaybackEnabled = "realtime_speech_playback_enabled"
    #endif
    static let satisfactionPromptLastResponseDate = "satisfaction_prompt_last_response_date"
    static let systemReviewSuccessStreak = "system_review_success_streak"
    static let systemReviewLastRequestDate = "system_review_last_request_date"
}

#if os(iOS)
    public enum RealtimePictureInPictureSize: String, CaseIterable, Identifiable, Sendable {
        case standard
        /// A short strip showing only the latest captions.
        case compact

        public var id: String {
            rawValue
        }
    }
#endif
