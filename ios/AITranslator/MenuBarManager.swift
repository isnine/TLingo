//
//  MenuBarManager.swift
//  TLingo
//
//  Created by AI Assistant on 2025/12/31.
//

#if os(macOS)
    import AppKit
    import Carbon
    import Combine
    import ShareCore
    import SwiftUI

    @MainActor
    enum MenuBarAction: Int, CaseIterable {
        case quickTranslate
        case openMainWindow
        case selectionTranslate
        case screenshotTranslate
        case screenshotOCR
        case clipboardTranslate
        case toggleRealtimeCaptions
        case quit

        static var availableCases: [Self] {
            allCases.filter { $0 != .selectionTranslate && ($0 != .screenshotTranslate || ImageTranslation.isEnabled) }
        }

        var title: String {
            switch self {
            case .openMainWindow:
                NSLocalizedString("Open Main Window", comment: "Status bar context menu item to open the main app window")
            case .toggleRealtimeCaptions:
                NSLocalizedString("Live Captions", comment: "Status bar context menu toggle for the floating live captions window")
            case .quit:
                NSLocalizedString("Quit TLingo", comment: "Status bar context menu item to quit the app")
            default:
                hotKeyType?.displayName ?? ""
            }
        }

        var systemImage: String {
            switch self {
            case .openMainWindow: "macwindow"
            case .toggleRealtimeCaptions: "captions.bubble"
            case .quit: "power"
            default: hotKeyType?.iconName ?? ""
            }
        }

        /// The global hotkey that triggers the same action, shown as the menu item's shortcut.
        var hotKeyType: HotKeyType? {
            switch self {
            case .quickTranslate: .quickTranslate
            case .openMainWindow: .mainApp
            case .selectionTranslate: .selectionTranslate
            case .screenshotTranslate: .screenshotTranslate
            case .screenshotOCR: .screenshotOCR
            case .clipboardTranslate: .clipboardTranslate
            case .toggleRealtimeCaptions, .quit: nil
            }
        }

        var isChecked: Bool {
            self == .toggleRealtimeCaptions && RealtimeFloatingCaptionWindowController.isOpen
        }

        /// Section title shown above this item, when it opens a titled section.
        var sectionTitle: String? {
            if self == Self.availableCases.first(where: { $0.isCaptureAction }) {
                return NSLocalizedString("Translate", comment: "Status bar context menu section of translation actions")
            }
            if self == .toggleRealtimeCaptions {
                return NSLocalizedString("Realtime", comment: "Status bar context menu section of realtime actions")
            }
            return nil
        }

        var startsSection: Bool {
            sectionTitle != nil || self == .quit
        }

        /// Actions grouped the way the context menu separates them.
        static func sections(excluding excluded: Set<Self> = []) -> [(title: String?, actions: [Self])] {
            var sections: [(title: String?, actions: [Self])] = []
            for action in availableCases where !excluded.contains(action) {
                if action.startsSection || sections.isEmpty {
                    sections.append((action.sectionTitle, []))
                }
                sections[sections.count - 1].actions.append(action)
            }
            return sections
        }

        private var isCaptureAction: Bool {
            switch self {
            case .selectionTranslate, .screenshotTranslate, .screenshotOCR, .clipboardTranslate: true
            default: false
            }
        }
    }

    /// Manages the menu bar status item with popover UI for quick action execution
    @MainActor
    final class MenuBarManager: NSObject, ObservableObject, NSPopoverDelegate {
        static let shared = MenuBarManager()

        private var statusItem: NSStatusItem?
        private var popover: NSPopover?
        private var popoverHostingController: NSHostingController<MenuBarPopoverView>?
        private var eventMonitor: Any?
        private var rightClickMonitor: Any?

        private let configurationStore: AppConfigurationStore

        override private init() {
            configurationStore = .shared
            super.init()

            // Listen for toggle popover notification from HotKeyManager
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleTogglePopover),
                name: .toggleMenuBarPopover,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func handleTogglePopover() {
            Task { @MainActor in
                togglePopover(nil)
            }
        }

        /// Setup the menu bar status item
        func setup() {
            guard statusItem == nil else { return }

            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

            if let button = statusItem?.button {
                button.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: "AI Translator")
                button.image?.isTemplate = true
                button.action = #selector(togglePopover(_:))
                button.target = self
            }

            setupPopover()
            setupRightClickMenu()
            AppleTranslationWindowManager.shared.setup()
        }

        /// Remove the menu bar status item
        func teardown() {
            closePopover()
            AppleTranslationWindowManager.shared.teardown()
            if let rightClickMonitor = rightClickMonitor {
                NSEvent.removeMonitor(rightClickMonitor)
                self.rightClickMonitor = nil
            }
            if let statusItem = statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
            }
            statusItem = nil
            popover = nil
            popoverHostingController = nil
        }

        private func setupPopover() {
            let contentView = MenuBarPopoverView { [weak self] in
                self?.closePopover()
            }

            let hostingController = NSHostingController(rootView: contentView)
            popoverHostingController = hostingController

            let popover = NSPopover()
            popover.contentSize = NSSize(
                width: AppPreferences.shared.menuBarPopoverWidth,
                height: AppPreferences.shared.menuBarPopoverHeight
            )
            popover.behavior = .transient
            popover.animates = true
            popover.delegate = self
            popover.contentViewController = hostingController

            self.popover = popover
        }

        // MARK: - Resize Support

        /// Maximum allowed popover height for the screen currently hosting the
        /// status item button. Falls back to the main screen, then to a sane
        /// constant if no screen is available.
        var maxPopoverHeight: CGFloat {
            let screen = statusItem?.button?.window?.screen ?? NSScreen.main
            let visible = screen?.visibleFrame.height ?? 900
            return max(AppPreferences.menuBarPopoverMinHeight, floor(visible * 0.8))
        }

        /// Maximum allowed popover width, clamped to 80% of the active
        /// screen's visible width so the popover never spills off the menu
        /// bar edge.
        var maxPopoverWidth: CGFloat {
            let screen = statusItem?.button?.window?.screen ?? NSScreen.main
            let visible = screen?.visibleFrame.width ?? 1440
            return max(AppPreferences.menuBarPopoverMinWidth, floor(visible * 0.8))
        }

        /// Called by the SwiftUI drag handle in `MenuBarPopoverView` to resize
        /// the popover live. Clamps to `[menuBarPopoverMinHeight, maxPopoverHeight]`.
        /// Pass `persist: true` only on gesture end — otherwise we'd hit
        /// `UserDefaults` synchronously on every drag pixel.
        func setPopoverHeight(_ requested: CGFloat, persist: Bool = true) {
            guard let popover else { return }
            let clamped = min(max(AppPreferences.menuBarPopoverMinHeight, requested), maxPopoverHeight)
            if abs(popover.contentSize.height - clamped) > 0.5 {
                popover.contentSize = NSSize(width: popover.contentSize.width, height: clamped)
            }
            AppPreferences.shared.setMenuBarPopoverHeight(clamped, persist: persist)
        }

        /// See `setPopoverHeight(_:persist:)` — same contract for width.
        func setPopoverWidth(_ requested: CGFloat, persist: Bool = true) {
            guard let popover else { return }
            let clamped = min(max(AppPreferences.menuBarPopoverMinWidth, requested), maxPopoverWidth)
            if abs(popover.contentSize.width - clamped) > 0.5 {
                popover.contentSize = NSSize(width: clamped, height: popover.contentSize.height)
            }
            AppPreferences.shared.setMenuBarPopoverWidth(clamped, persist: persist)
        }

        private func setupRightClickMenu() {
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self = self,
                      let button = self.statusItem?.button,
                      event.window == button.window
                else {
                    return event
                }

                self.closePopover()
                self.showContextMenu()
                return nil
            }
        }

        private func showContextMenu() {
            let menu = NSMenu()

            for action in MenuBarAction.availableCases {
                if action.startsSection {
                    menu.addItem(.separator())
                }
                if let sectionTitle = action.sectionTitle {
                    menu.addItem(.sectionHeader(title: sectionTitle))
                }

                let item = NSMenuItem(title: action.title, action: #selector(menuItemSelected(_:)), keyEquivalent: "")
                item.target = self
                item.tag = action.rawValue
                item.image = NSImage(systemSymbolName: action.systemImage, accessibilityDescription: nil)
                item.state = action.isChecked ? .on : .off
                applyKeyEquivalent(for: action, to: item)
                menu.addItem(item)
            }

            if let button = statusItem?.button {
                // Temporarily set the menu and trigger it
                statusItem?.menu = menu
                button.performClick(nil)
                statusItem?.menu = nil
            }
        }

        /// Shows the user's global hotkey beside the item; keys without a single-character equivalent stay unlabeled.
        private func applyKeyEquivalent(for action: MenuBarAction, to item: NSMenuItem) {
            if action == .quit {
                item.keyEquivalent = "q"
                item.keyEquivalentModifierMask = .command
                return
            }
            guard let type = action.hotKeyType else { return }
            let configuration = HotKeyManager.shared.configuration(for: type)
            let key = configuration.keyDisplayString
            guard !configuration.isEmpty, key.count == 1 else { return }

            var modifiers: NSEvent.ModifierFlags = []
            if configuration.modifiers & UInt32(controlKey) != 0 { modifiers.insert(.control) }
            if configuration.modifiers & UInt32(optionKey) != 0 { modifiers.insert(.option) }
            if configuration.modifiers & UInt32(shiftKey) != 0 { modifiers.insert(.shift) }
            if configuration.modifiers & UInt32(cmdKey) != 0 { modifiers.insert(.command) }
            item.keyEquivalent = key.lowercased()
            item.keyEquivalentModifierMask = modifiers
        }

        @objc private func menuItemSelected(_ sender: NSMenuItem) {
            guard let action = MenuBarAction(rawValue: sender.tag) else { return }
            perform(action)
        }

        func perform(_ action: MenuBarAction) {
            closePopover()

            switch action {
            case .quickTranslate:
                showPopover()
            case .openMainWindow:
                AppDelegate.shared?.openMainWindow()
            case .toggleRealtimeCaptions:
                let shouldShow = RealtimeCaptionVisibility.toggledValue(
                    isVisible: RealtimeFloatingCaptionWindowController.isOpen
                )
                setRealtimeCaptionsVisible(shouldShow)
            case .screenshotTranslate:
                AppDelegate.shared?.translateScreenshot()
            case .selectionTranslate:
                break
            case .screenshotOCR:
                AppDelegate.shared?.copyScreenshotText()
            case .clipboardTranslate:
                AppDelegate.shared?.translateClipboard()
            case .quit:
                NSApp.terminate(nil)
            }
        }

        private func setRealtimeCaptionsVisible(_ isVisible: Bool) {
            let store = RealtimeSessionStore.shared
            store.showCaptions = isVisible

            if isVisible {
                RealtimeFloatingCaptionWindowController.open(store: store)
            } else {
                RealtimeFloatingCaptionWindowController.close()
            }
        }

        @objc private func togglePopover(_: Any?) {
            if let popover = popover, popover.isShown {
                closePopover()
            } else {
                showPopover()
            }
        }

        private func showPopover() {
            guard let button = statusItem?.button,
                  let popover = popover else { return }

            // Re-apply the persisted height clamped to the active screen's
            // available space, and persist the clamped value so the SwiftUI
            // frame in `MenuBarPopoverView` stays in sync — otherwise moving
            // from a large to a smaller display would shrink the NSPopover
            // window while the SwiftUI content kept the larger height,
            // clipping the bottom grabber.
            let clampedHeight = min(
                max(AppPreferences.menuBarPopoverMinHeight, AppPreferences.shared.menuBarPopoverHeight),
                maxPopoverHeight
            )
            AppPreferences.shared.setMenuBarPopoverHeight(clampedHeight)
            let clampedWidth = min(
                max(AppPreferences.menuBarPopoverMinWidth, AppPreferences.shared.menuBarPopoverWidth),
                maxPopoverWidth
            )
            AppPreferences.shared.setMenuBarPopoverWidth(clampedWidth)
            popover.contentSize = NSSize(width: clampedWidth, height: clampedHeight)

            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

            // Ensure the popover window becomes key so keyboard events (Cmd+V) route here
            DispatchQueue.main.async {
                popover.contentViewController?.view.window?.makeKey()
            }

            // Notify that popover is now visible
            NotificationCenter.default.post(name: .menuBarPopoverDidShow, object: nil)

            // Setup event monitor to close popover when clicking outside
            if let existingMonitor = eventMonitor {
                NSEvent.removeMonitor(existingMonitor)
            }
            eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.closePopover()
            }
        }

        private func closePopover() {
            popover?.performClose(nil)
            cleanupAfterPopoverClose()
        }

        func popoverDidClose(_: Notification) {
            cleanupAfterPopoverClose()
        }

        private func cleanupAfterPopoverClose() {
            // Mark current clipboard state so any copies made while
            // the popover was open won't trigger auto-paste on reopen.
            ClipboardMonitor.shared.recordInternalCopy()

            if let eventMonitor = eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
        }
    }

    extension Notification.Name {
        static let menuBarPopoverDidShow = Notification.Name("menuBarPopoverDidShow")
    }
#endif
