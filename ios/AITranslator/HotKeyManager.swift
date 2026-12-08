//
//  HotKeyManager.swift
//  TLingo
//
//  Created by AI Assistant on 2025/12/31.
//

#if os(macOS)
    import AppKit
    import Carbon
    import Combine
    import os
    import ShareCore

    private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "HotKey")

    extension HotKeyConfiguration {
        /// Returns the display string for modifier keys
        var modifiersDisplayString: String {
            var result = ""
            if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
            if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
            if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
            if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
            return result
        }

        /// Returns the display string for the key
        var keyDisplayString: String {
            keyCodeToString(keyCode)
        }

        /// Returns the full shortcut display string
        var displayString: String {
            if isEmpty { return String(localized: "Click to set") }
            return modifiersDisplayString + keyDisplayString
        }
    }

    /// Type of hotkey action
    enum HotKeyType: Int, CaseIterable {
        case mainApp = 1
        case quickTranslate = 2
        case selectionTranslate = 3
        case screenshotTranslate = 4
        case screenshotOCR = 5
        case clipboardTranslate = 6
        case quickPanel = 7

        fileprivate static var configurableCases: [Self] {
            allCases.filter { $0 != .screenshotOCR && $0 != .selectionTranslate }
        }

        static var availableCases: [Self] {
            configurableCases.filter { $0 != .screenshotTranslate || ImageTranslation.isEnabled }
        }

        var displayName: String {
            switch self {
            case .mainApp: return String(localized: "Main App")
            case .quickTranslate: return String(localized: "Quick Translate")
            case .selectionTranslate: return String(localized: "Translate Selection")
            case .screenshotTranslate: return String(localized: "Screenshot Translate")
            case .screenshotOCR: return String(localized: "Screenshot OCR")
            case .clipboardTranslate: return String(localized: "Clipboard Translate")
            case .quickPanel: return String(localized: "Quick Panel")
            }
        }

        var description: String {
            switch self {
            case .mainApp: return String(localized: "Show/hide the main application window.")
            case .quickTranslate: return String(localized: "Show/hide the menu bar quick translate popover.")
            case .selectionTranslate: return String(localized: "Translate the text selected in any app.")
            case .screenshotTranslate: return String(localized: "Select a screen area and translate its text.")
            case .screenshotOCR: return String(localized: "Select a screen area and copy its text.")
            case .clipboardTranslate:
                return ImageTranslation.isEnabled
                    ? String(localized: "Translate the text or image on the clipboard.")
                    : String(localized: "Translate the text on the clipboard.")
            case .quickPanel: return String(localized: "Show/hide the translation panel in the center of the screen.")
            }
        }

        var iconName: String {
            switch self {
            case .mainApp: return "macwindow"
            case .quickTranslate: return "bolt.fill"
            case .selectionTranslate: return "text.cursor"
            case .screenshotTranslate: return "text.viewfinder"
            case .screenshotOCR: return "doc.viewfinder"
            case .clipboardTranslate: return "doc.on.clipboard"
            case .quickPanel: return "rectangle.and.text.magnifyingglass"
            }
        }

        /// Name in the legacy App Group keys `hotkey_<name>_keycode` and `hotkey_<name>_modifiers`.
        fileprivate var legacyKeyName: String {
            switch self {
            case .mainApp: "main"
            case .quickTranslate: "quick"
            default: "\(rawValue)"
            }
        }

        fileprivate var signature: String {
            switch self {
            case .mainApp: return "AITM"
            case .quickTranslate: return "AITQ"
            default: return "AIT\(rawValue)"
            }
        }
    }

    /// Singleton class for managing global hotkeys.
    /// Supports independent hotkeys for the main app, quick translate, and translation actions.
    final class HotKeyManager: ObservableObject {
        static let shared = HotKeyManager()

        /// Stored per app in standard defaults, not the App Group, so builds sharing the group do not share hotkeys.
        /// Debug builds use their own key because they share the Direct build's bundle ID and preferences file.
        #if DEBUG
            private static let storageKey = "hotKeys.debug"
        #else
            private static let storageKey = "hotKeys"
        #endif

        private var eventHandler: EventHandlerRef?
        private var registeredHotKeys: [HotKeyType: EventHotKeyRef] = [:]
        /// While true, no hotkey is registered so the shortcut recorder receives every key press.
        private var isSuspended = false

        /// Configured hotkeys; unset types have no entry.
        @Published private(set) var configurations: [HotKeyType: HotKeyConfiguration]
        /// Hotkeys the system refused to register, usually because another app already uses them.
        @Published private(set) var unavailableHotKeys: Set<HotKeyType> = []

        private init() {
            configurations = Self.loadConfigurations()
        }

        private static func loadConfigurations() -> [HotKeyType: HotKeyConfiguration] {
            if let data = UserDefaults.standard.data(forKey: storageKey),
               let stored = try? JSONDecoder().decode([String: HotKeyConfiguration].self, from: data)
            {
                var result: [HotKeyType: HotKeyConfiguration] = [:]
                for (key, configuration) in stored {
                    if let rawValue = Int(key), let type = HotKeyType(rawValue: rawValue), !configuration.isEmpty {
                        result[type] = configuration
                    }
                }
                return result
            }

            #if DEBUG
                return [:]
            #else
                // One-time migration from the per-field App Group keys. They are left in place so other
                // installed builds can migrate their own copy.
                var migrated: [HotKeyType: HotKeyConfiguration] = [:]
                for type in HotKeyType.configurableCases {
                    let configuration = HotKeyConfiguration.load(
                        from: AppPreferences.sharedDefaults,
                        keyCodeKey: "hotkey_\(type.legacyKeyName)_keycode",
                        modifiersKey: "hotkey_\(type.legacyKeyName)_modifiers"
                    )
                    if !configuration.isEmpty {
                        migrated[type] = configuration
                    }
                }
                save(migrated)
                return migrated
            #endif
        }

        private static func save(_ configurations: [HotKeyType: HotKeyConfiguration]) {
            let stored = Dictionary(uniqueKeysWithValues: configurations.map { (String($0.key.rawValue), $0.value) })
            guard let data = try? JSONEncoder().encode(stored) else { return }
            UserDefaults.standard.set(data, forKey: storageKey)
        }

        /// Returns the configuration for a specific hotkey type
        func configuration(for type: HotKeyType) -> HotKeyConfiguration {
            configurations[type] ?? .empty
        }

        /// Returns another hotkey type already using the given shortcut.
        func conflictingType(for configuration: HotKeyConfiguration, excluding type: HotKeyType) -> HotKeyType? {
            HotKeyType.availableCases.first { $0 != type && self.configuration(for: $0) == configuration }
        }

        /// Updates the hotkey configuration for a specific type
        func updateConfiguration(_ newConfiguration: HotKeyConfiguration, for type: HotKeyType) {
            guard configuration(for: type) != newConfiguration else { return }

            unregisterHotKey(for: type)
            configurations[type] = newConfiguration.isEmpty ? nil : newConfiguration
            Self.save(configurations)
            registerHotKey(for: type)
        }

        /// Clears the hotkey configuration for a specific type
        func clearConfiguration(for type: HotKeyType) {
            updateConfiguration(.empty, for: type)
        }

        /// Temporarily releases all hotkeys while a shortcut is being recorded.
        func setSuspended(_ suspended: Bool) {
            guard isSuspended != suspended else { return }
            isSuspended = suspended
            for type in HotKeyType.availableCases {
                if suspended {
                    unregisterHotKey(for: type)
                } else {
                    registerHotKey(for: type)
                }
            }
        }

        /// Registers all global hotkeys
        func register() {
            guard eventHandler == nil else { return }

            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )

            // Install event handler
            let handlerResult = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ -> OSStatus in
                    HotKeyManager.shared.handleHotKeyEvent(event)
                    return noErr
                },
                1,
                &eventType,
                nil,
                &eventHandler
            )

            guard handlerResult == noErr else {
                logger.error("Failed to install event handler: \(handlerResult, privacy: .public)")
                return
            }

            for type in HotKeyType.availableCases {
                registerHotKey(for: type)
            }
        }

        /// Registers a specific hotkey with the system
        private func registerHotKey(for type: HotKeyType) {
            guard eventHandler != nil, !isSuspended, HotKeyType.availableCases.contains(type) else { return }
            guard registeredHotKeys[type] == nil else { return }

            let config = configuration(for: type)
            guard !config.isEmpty else { return }

            var hotKeyID = EventHotKeyID()
            hotKeyID.signature = OSType(type.signature.fourCharCodeValue)
            hotKeyID.id = UInt32(type.rawValue)

            var hotKeyRef: EventHotKeyRef?
            let registerResult = RegisterEventHotKey(
                config.keyCode,
                config.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )

            if registerResult == noErr, let ref = hotKeyRef {
                registeredHotKeys[type] = ref
                unavailableHotKeys.remove(type)
            } else {
                unavailableHotKeys.insert(type)
                logger
                    .error(
                        "Failed to register hotkey for \(String(describing: type), privacy: .public): \(registerResult, privacy: .public)"
                    )
            }
        }

        /// Unregisters a specific hotkey from the system
        private func unregisterHotKey(for type: HotKeyType) {
            if let hotKey = registeredHotKeys[type] {
                UnregisterEventHotKey(hotKey)
                registeredHotKeys[type] = nil
            }
            unavailableHotKeys.remove(type)
        }

        /// Unregisters all global hotkeys and removes event handler
        func unregister() {
            for type in HotKeyType.allCases {
                unregisterHotKey(for: type)
            }
            if let handler = eventHandler {
                RemoveEventHandler(handler)
                eventHandler = nil
            }
        }

        /// Handles the hotkey event
        private func handleHotKeyEvent(_ event: EventRef?) {
            guard let event else { return }
            var hotKeyID = EventHotKeyID()
            let result = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard result == noErr else { return }

            DispatchQueue.main.async {
                if let type = HotKeyType(rawValue: Int(hotKeyID.id)) {
                    self.executeAction(for: type)
                }
            }
        }

        /// Executes the action for a specific hotkey type
        private func executeAction(for type: HotKeyType) {
            switch type {
            case .mainApp:
                toggleMainAppVisibility()
            case .quickTranslate:
                NotificationCenter.default.post(name: .toggleMenuBarPopover, object: nil)
            case .selectionTranslate:
                break
            case .screenshotTranslate:
                MainActor.assumeIsolated { AppDelegate.shared?.translateScreenshot() }
            case .screenshotOCR:
                MainActor.assumeIsolated { AppDelegate.shared?.copyScreenshotText() }
            case .clipboardTranslate:
                MainActor.assumeIsolated { AppDelegate.shared?.translateClipboard() }
            case .quickPanel:
                MainActor.assumeIsolated { QuickPanelController.shared.toggle() }
            }
        }

        /// Toggles the main app window visibility
        private func toggleMainAppVisibility() {
            let hasVisibleWindow = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain }
            if NSApp.isActive && hasVisibleWindow {
                NSApp.hide(nil)
            } else {
                AppDelegate.shared?.openMainWindow()
            }
        }
    }

    // MARK: - Notification Extension

    extension Notification.Name {
        static let toggleMenuBarPopover = Notification.Name("toggleMenuBarPopover")
    }

    // MARK: - String Extension

    private extension String {
        /// Converts a 4-character string to OSType
        var fourCharCodeValue: FourCharCode {
            guard count == 4 else { return 0 }
            return utf16.reduce(0) { ($0 << 8) + FourCharCode($1) }
        }
    }

    /// Display strings for the key codes a shortcut can use.
    private let keyCodeNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G",
        kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N",
        kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U",
        kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1",
        kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
        kVK_ANSI_9: "9", kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// Converts a keyCode to a displayable string
    private func keyCodeToString(_ keyCode: UInt32) -> String {
        keyCodeNames[Int(keyCode)] ?? "?"
    }
#endif
