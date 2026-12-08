//
//  PopupDismissMonitor.swift
//  TLingo
//
//  Monitors click-outside and Escape key to dismiss the translation popup.
//

#if os(macOS)
    import AppKit

    @MainActor
    final class PopupDismissMonitor {
        private let panel: NSPanel
        private let onDismiss: () -> Void
        private var globalClickMonitor: Any?
        private var localClickMonitor: Any?
        private var localKeyMonitor: Any?

        init(panel: NSPanel, onDismiss: @escaping () -> Void) {
            self.panel = panel
            self.onDismiss = onDismiss
        }

        func start() {
            let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
                Task { @MainActor in
                    self?.onDismiss()
                }
            }

            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                guard let self, !isPopupWindow(event.window) else {
                    return event
                }
                Task { @MainActor in
                    self.onDismiss()
                }
                return event
            }

            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Escape
                guard let self, event.keyCode == 53, event.window?.sheetParent !== panel else {
                    return event
                }
                Task { @MainActor in
                    self.onDismiss()
                }
                return nil
            }
        }

        func stop() {
            for monitor in [globalClickMonitor, localClickMonitor, localKeyMonitor].compactMap({ $0 }) {
                NSEvent.removeMonitor(monitor)
            }
            globalClickMonitor = nil
            localClickMonitor = nil
            localKeyMonitor = nil
        }

        private func isPopupWindow(_ window: NSWindow?) -> Bool {
            window === panel || window?.sheetParent === panel
        }
    }
#endif
