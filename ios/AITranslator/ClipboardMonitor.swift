//
//  ClipboardMonitor.swift
//  TLingo
//
//  Created by AI Assistant on 2026/01/08.
//

#if os(macOS)
    import AppKit
    import Foundation
    import ShareCore

    /// Monitors clipboard changes and tracks when content was last updated.
    /// Used to determine if clipboard content is "fresh" (recently copied).
    final class ClipboardMonitor {
        static let shared = ClipboardMonitor()

        private static let restoredPasteboardType = NSPasteboard.PasteboardType(
            "com.zanderwang.AITranslator.restoredPasteboard"
        )

        /// Seconds between clipboard checks.
        private let checkInterval: TimeInterval = 1.0
        private var timer: Timer?
        /// Last known changeCount from NSPasteboard.
        private var lastChangeCount: Int = 0
        /// When the clipboard content last changed.
        private var lastChangeTime: Date?
        private(set) var isMonitoring: Bool = false
        private var notificationObserver: NSObjectProtocol?

        private init() {
            lastChangeCount = NSPasteboard.general.changeCount
            notificationObserver = NotificationCenter.default.addObserver(
                forName: .didCopyFromApp,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.recordInternalCopy()
            }
        }

        deinit {
            if let notificationObserver {
                NotificationCenter.default.removeObserver(notificationObserver)
            }
        }

        /// Starts monitoring clipboard changes.
        /// Call this once at app launch.
        func startMonitoring() {
            guard !isMonitoring else { return }
            isMonitoring = true
            lastChangeCount = NSPasteboard.general.changeCount
            let timer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { [weak self] _ in
                self?.checkClipboardChange()
            }
            timer.tolerance = 0.3
            self.timer = timer
            // Ensure timer fires even when UI is tracking
            RunLoop.main.add(timer, forMode: .common)
        }

        /// Stops monitoring clipboard changes.
        func stopMonitoring() {
            timer?.invalidate()
            timer = nil
            isMonitoring = false
        }

        /// Checks if the clipboard has content that was updated within the specified time interval.
        /// - Parameter seconds: The time window in seconds (e.g., 5 means "within last 5 seconds")
        /// - Returns: `true` if clipboard content was updated within the specified time window
        func hasRecentContent(within seconds: TimeInterval) -> Bool {
            checkClipboardChange()
            guard let lastChangeTime else { return false }
            return Date().timeIntervalSince(lastChangeTime) <= seconds
        }

        // MARK: - Private

        /// Advances `lastChangeCount` to the current pasteboard state so the
        /// next timer tick won't treat this copy as an external change.
        /// Also clears `lastChangeTime` so `hasRecentContent` returns false,
        /// even if the timer already detected the change before this call.
        func recordInternalCopy() {
            lastChangeCount = NSPasteboard.general.changeCount
            lastChangeTime = nil
        }

        private func checkClipboardChange() {
            let pasteboard = NSPasteboard.general
            let changeCount = pasteboard.changeCount
            guard changeCount != lastChangeCount else { return }
            lastChangeCount = changeCount
            if pasteboard.types?.contains(Self.restoredPasteboardType) != true {
                lastChangeTime = Date()
            }
        }
    }
#endif
