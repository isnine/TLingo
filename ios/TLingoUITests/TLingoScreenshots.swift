import XCTest

@MainActor
final class TLingoScreenshots: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if os(iOS)
            XCUIDevice.shared.press(.home)
        #endif
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    func test01MultiModelTranslation() {
        launchSnapshot(fixture: "multi-model-translation")
        assertHomeLocalized()
        snapshot("01_MultiModelTranslation")
    }

    func test02TranslateAnywhere() {
        launchSnapshot(
            fixture: "multi-model-translation",
            additionalArguments: ["-SNAPSHOT_EXTENSION_PREVIEW"]
        )
        assertExtensionLocalized()
        snapshot("02_TranslateAnywhere")
    }

    func test03OfflineRealtimeTranslation() {
        launchSnapshot(fixture: "realtime-bilingual-live", tab: "realtime")
        assertRealtimeLocalized()
        app.buttons["realtime_options_button"].tap()
        sleep(1)
        snapshot("03_OfflineRealtime")
    }

    func test04BilingualCaptions() {
        launchSnapshot(fixture: "realtime-bilingual-live", tab: "realtime")
        assertRealtimeLocalized()
        snapshot("04_BilingualCaptions")
    }

    func test05WritingTools() {
        launchSnapshot(fixture: "multi-model-translation", action: "polish")
        assertHomeLocalized()
        snapshot("05_WritingTools")
    }

    func test06GrammarCheck() {
        launchSnapshot(fixture: "multi-model-translation", action: "grammar")
        assertHomeLocalized()
        snapshot("06_GrammarCheck")
    }

    func test07CustomActions() {
        launchSnapshot(fixture: "multi-model-translation")
        assertHomeLocalized()
        app.buttons["home_more_menu"].tap()
        app.buttons["home_manage_actions_button"].tap()
        sleep(1)
        snapshot("07_CustomActions")
    }

    func testNativeHomeToolbarNavigation() {
        launchSnapshot(fixture: "multi-model-translation")
        let history = app.navigationBars.buttons["home_history_button"]
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        app.swipeUp()
        XCTAssertTrue(history.isHittable)
        let models = app.buttons["home_model_picker"]
        XCTAssertTrue(models.isHittable)
        models.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        snapshot("08_NativeModelsSheet")
        app.buttons["Done"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        snapshot("09_NativeHomeToolbar")
    }

    func testNativeRealtimeToolbar() {
        launchSnapshot(fixture: "realtime-bilingual-live", tab: "realtime")
        let options = app.navigationBars.buttons["realtime_options_button"]
        XCTAssertTrue(options.waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars.buttons["realtime_source_language_menu"].exists)
        XCTAssertTrue(app.buttons["realtime_source_language_menu"].isHittable)
        XCTAssertTrue(app.buttons["realtime_target_language_menu"].isHittable)
        XCTAssertFalse(app.navigationBars.buttons["realtime_start_button"].exists)
        XCTAssertTrue(app.buttons["realtime_session_control_button"].isHittable)
        snapshot("10_NativeRealtimeToolbar")
        let optionsTitle = options.label
        options.tap()
        XCTAssertTrue(app.navigationBars[optionsTitle].waitForExistence(timeout: 5))
        snapshot("11_NativeRealtimeOptions")
    }

    private func launchSnapshot(
        fixture: String,
        tab: String? = nil,
        action: String? = nil,
        additionalArguments: [String] = []
    ) {
        setupSnapshot(app)
        app.launchArguments += [
            "-FASTLANE_SNAPSHOT",
            "-SNAPSHOT_FIXTURE",
            fixture,
            "-SNAPSHOT_LOCALE",
            snapshotLanguageID,
        ]
        if let tab {
            app.launchArguments.append(contentsOf: ["-SNAPSHOT_TAB", tab])
        }
        if let action {
            app.launchArguments.append(contentsOf: ["-SNAPSHOT_ACTION", action])
        }
        app.launchArguments.append(contentsOf: additionalArguments)
        app.launch()
    }

    private func assertHomeLocalized() {
        let modelPicker = app.buttons["home_model_picker"]
        XCTAssertTrue(modelPicker.waitForExistence(timeout: 8))
        XCTAssertEqual(modelPicker.label, localizedLabels.models)
    }

    private func assertExtensionLocalized() {
        XCTAssertTrue(app.staticTexts[localizedLabels.extensionTitle].waitForExistence(timeout: 8))
    }

    private func assertRealtimeLocalized() {
        XCTAssertTrue(app.staticTexts[localizedLabels.realtime].waitForExistence(timeout: 8))
    }

    private var snapshotLanguageID: String {
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("zh-Hant") || preferred.contains("TW") { return "zh-Hant" }
        let prefixes = [
            ("zh", "zh-Hans"),
            ("de", "de-DE"),
            ("fr", "fr-FR"),
            ("es", "es-ES"),
            ("pt", "pt-BR"),
            ("ar", "ar-SA"),
            ("nb", "no"),
            ("nl", "nl-NL"),
            ("en", "en-US"),
        ]
        if let match = prefixes.first(where: { preferred.hasPrefix($0.0) }) { return match.1 }
        return preferred.split(separator: "-").first.map(String.init) ?? "en-US"
    }

    /// The expected home model button label, extension title and realtime title; English for other locales.
    private var localizedLabels: (models: String, extensionTitle: String, realtime: String) {
        let labels: [String: (String, String, String)] = [
            "zh-Hans": ("模型", "使用 TLingo 翻译", "实时"),
            "zh-Hant": ("模型", "使用 TLingo 翻譯", "即時"),
            "ja": ("モデル", "TLingoで翻訳", "リアルタイム"),
            "ko": ("모델", "TLingo로 번역", "실시간"),
            "de-DE": ("Modelle", "Mit TLingo übersetzen", "Echtzeit"),
            "fr-FR": ("Modèles", "Traduire avec TLingo", "Temps réel"),
            "es-ES": ("Modelos", "Traducir con TLingo", "En tiempo real"),
            "it": ("Modelli", "Traduci con TLingo", "In tempo reale"),
            "pt-BR": ("Modelos", "Traduzir com TLingo", "Em tempo real"),
            "ar-SA": ("النماذج", "الترجمة باستخدام TLingo", "في الوقت الحقيقي"),
            "da": ("Modeller", "Oversæt med TLingo", "Realtid"),
            "no": ("Modeller", "Oversett med TLingo", "Sanntid"),
            "nl-NL": ("Modellen", "Vertalen met TLingo", "Realtime"),
            "sv": ("Modeller", "Översätt med TLingo", "Realtid"),
            "tr": ("Modeller", "TLingo ile çevir", "Gerçek zamanlı"),
            "id": ("Model", "Terjemahkan dengan TLingo", "Waktu nyata"),
        ]
        return labels[snapshotLanguageID] ?? ("Models", "Translate with TLingo", "Realtime")
    }

    private func setupSnapshot(_ app: XCUIApplication) {
        let cacheDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Caches/tools.fastlane", isDirectory: true)
        let environment = ProcessInfo.processInfo.environment
        let extraArguments = readLaunchArguments(from: cacheDirectory.appendingPathComponent("snapshot-launch_arguments.txt"))

        if let language = environment["SNAPSHOT_APPLE_LANGUAGE"] {
            app.launchArguments.append(contentsOf: ["-AppleLanguages", "(\(language))"])
        }
        if let locale = environment["SNAPSHOT_APPLE_LOCALE"] {
            app.launchArguments.append(contentsOf: ["-AppleLocale", locale])
        }
        if let snapshotLocale = environment["SNAPSHOT_LOCALE"] {
            app.launchArguments.append(contentsOf: ["-SNAPSHOT_LOCALE", snapshotLocale])
        }
        app.launchArguments.append(contentsOf: extraArguments)
    }

    private func snapshot(_ name: String) {
        let screenshotsDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Caches/tools.fastlane/screenshots", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: screenshotsDirectory, withIntermediateDirectories: true)
            let deviceName = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "Simulator"
            let url = screenshotsDirectory.appendingPathComponent("\(deviceName)-\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url, options: .atomic)
        } catch {
            XCTFail("Failed to save snapshot \(name): \(error)")
        }
    }

    private func readLaunchArguments(from url: URL) -> [String] {
        guard let value = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return value
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
