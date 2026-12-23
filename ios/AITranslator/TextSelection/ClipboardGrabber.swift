//
//  ClipboardGrabber.swift
//  TLingo
//
//  Text selection via clipboard simulation (Tier 3).
//

#if os(macOS) && TLINGO_HELPER
    import AppKit
    import os

    enum ClipboardGrabber {
        private static let isGrabbing = OSAllocatedUnfairLock(initialState: false)

        /// Tag applied to synthetic CGEvents to distinguish from real user keypresses.
        private static let syntheticEventTag: Int64 = 0x544C_696E // "TLin"
        private static let restoredPasteboardType = NSPasteboard.PasteboardType(
            "com.zanderwang.AITranslator.restoredPasteboard"
        )
        private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

        /// Grab selected text by simulating Cmd+C (or pressing the app's Copy menu item) and reading the clipboard.
        /// Saves and restores previous clipboard content unless externally modified.
        @MainActor static func grabViaClipboard(usingMenuCopy: Bool = false) async -> String? {
            // Unstructured so that cancelling the caller can't skip restoring the clipboard.
            let text = await Task { await copyAndRestore(usingMenuCopy: usingMenuCopy) }.value
            return Task.isCancelled ? nil : text
        }

        @MainActor private static func copyAndRestore(usingMenuCopy: Bool) async -> String? {
            guard isGrabbing.withLock({ isGrabbing in
                let wasGrabbing = isGrabbing
                isGrabbing = true
                return !wasGrabbing
            }) else { return nil }
            defer { isGrabbing.withLock { $0 = false } }

            let pasteboard = NSPasteboard.general
            let previousCount = pasteboard.changeCount

            // Save current clipboard contents with full type fidelity
            let savedItems: [[(NSPasteboard.PasteboardType, Data)]]? = pasteboard.pasteboardItems?.compactMap { item in
                let pairs = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                    guard let data = item.data(forType: type) else { return nil }
                    return (type, data)
                }
                return pairs.isEmpty ? nil : pairs
            }

            // Detect real user Cmd+C during grab window
            let userCopied = OSAllocatedUnfairLock(initialState: false)
            let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                if event.modifierFlags.contains(.command),
                   event.keyCode == 0x08, // 'c'
                   event.cgEvent?.getIntegerValueField(.eventSourceUserData) != syntheticEventTag
                {
                    userCopied.withLock { $0 = true }
                }
            }
            defer {
                if let keyMonitor {
                    NSEvent.removeMonitor(keyMonitor)
                }
            }

            if usingMenuCopy {
                guard pressMenuBarCopy() else { return nil }
            } else {
                postCommandKey(0x08) // 'c'
            }

            // Wait for clipboard to update (max 300ms)
            let deadline = Date().addingTimeInterval(0.3)
            while pasteboard.changeCount == previousCount, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }

            guard pasteboard.changeCount != previousCount else {
                return nil
            }

            let postCopyCount = pasteboard.changeCount

            // Filter file URL selections
            let isFileSelection = pasteboard.canReadObject(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            )

            let text = isFileSelection ? nil : pasteboard.string(forType: .string)

            // Grace period for external Cmd+C
            try? await Task.sleep(for: .milliseconds(30))

            let externalModification = pasteboard.changeCount != postCopyCount || userCopied.withLock { $0 }

            // Restore previous clipboard only if no external modification
            if !externalModification {
                restorePasteboard(savedItems)
            }
            return text?.isEmpty == false ? text : nil
        }

        static func simulatePaste() {
            postCommandKey(0x09) // 'v'
        }

        private static func postCommandKey(_ key: CGKeyCode) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown)
                event?.flags = .maskCommand
                event?.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
                event?.post(tap: .cgSessionEventTap)
            }
        }

        /// Presses the enabled Copy item (⌘C without extra modifiers) in the frontmost app's menu bar.
        private static func pressMenuBarCopy() -> Bool {
            _ = AccessibilityGrabber.configureMessagingTimeout
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  let menuBar: AXUIElement = attribute(kAXMenuBarAttribute, of: AXUIElementCreateApplication(pid))
            else { return false }

            // Copy lives in the Edit menu near the front; scanning every menu (History,
            // Bookmarks) cost hundreds of AX round trips.
            for barItem in children(of: menuBar).prefix(6) {
                for menu in children(of: barItem) {
                    for item in children(of: menu) {
                        guard attribute(kAXMenuItemCmdCharAttribute, of: item) as String? == "C",
                              attribute(kAXMenuItemCmdModifiersAttribute, of: item) as Int? == 0
                        else { continue }
                        guard attribute(kAXEnabledAttribute, of: item) as Bool? == true else { return false }
                        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                    }
                }
            }
            return false
        }

        private static func children(of element: AXUIElement) -> [AXUIElement] {
            attribute(kAXChildrenAttribute, of: element) ?? []
        }

        private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value as? T
        }

        private static func restorePasteboard(
            _ savedItems: [[(NSPasteboard.PasteboardType, Data)]]?
        ) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard let savedItems, !savedItems.isEmpty else {
                let marker = NSPasteboardItem()
                marker.setData(Data([1]), forType: transientPasteboardType)
                marker.setData(Data([1]), forType: restoredPasteboardType)
                pasteboard.writeObjects([marker])
                return
            }
            let items = savedItems.enumerated().map { index, itemTypes -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in itemTypes {
                    item.setData(data, forType: type)
                }
                if index == 0 {
                    item.setData(Data([1]), forType: restoredPasteboardType)
                }
                return item
            }
            pasteboard.writeObjects(items)
        }
    }
#endif
