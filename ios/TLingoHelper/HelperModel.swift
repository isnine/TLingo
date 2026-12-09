import AppKit
import Combine
import os
import ServiceManagement

@MainActor
final class HelperModel: ObservableObject {
    enum State {
        case paused
        case needsAccessibility
        case ready

        var title: String {
            switch self {
            case .paused: String(localized: "Paused")
            case .needsAccessibility: String(localized: "Needs Accessibility Access")
            case .ready: String(localized: "Ready in other apps")
            }
        }

        var symbol: String {
            switch self {
            case .paused: "pause.circle"
            case .needsAccessibility: "exclamationmark.circle"
            case .ready: "text.cursor"
            }
        }
    }

    @Published private(set) var isEnabled = UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true
    @Published private(set) var isAccessibilityGranted = AXIsProcessTrusted()
    @Published private(set) var tlingoStatus = TLingoLink.status()
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    let permissionManager = AccessibilityPermissionManager()
    private let selectionMonitor = SelectionMonitor()
    private let triggerIconController = TriggerIconController()
    private let notice = HelperNotice()
    private let logger = Logger(subsystem: "com.zanderwang.TLingoHelper", category: "Selection")
    private var cancellables: Set<AnyCancellable> = []
    private var sendTask: Task<Void, Never>?
    private var openPopup: (id: UUID, application: NSRunningApplication)?
    private var escapeMonitor: Any?
    private var actionsTask: Task<Void, Never>?
    /// Outlives `openPopup`, which the click on Replace itself clears.
    private var pendingReplacement: (id: UUID, target: AccessibilityGrabber.ReplacementTarget)?

    private enum Keys {
        static let enabled = "selectionEnabled"
        static let actions = "popupActions"
    }

    var state: State {
        guard isEnabled else { return .paused }
        return isAccessibilityGranted ? .ready : .needsAccessibility
    }

    init() {
        selectionMonitor.ignoredApplications = [TLingoLink.bundleIdentifier, Bundle.main.bundleIdentifier ?? ""]
        // Cached so the toolbar can appear before TLingo is running.
        triggerIconController.actions = UserDefaults.standard.string(forKey: Keys.actions)
            .flatMap { try? TextPopupRequest.decodeActions($0) } ?? []
        selectionMonitor.onTextSelected = { [weak self] point in
            self?.triggerIconController.show(near: point)
            self?.refreshActions()
        }
        selectionMonitor.onMouseDown = { [weak self] _ in
            self?.notice.dismiss()
            self?.triggerIconController.dismissSilently()
            // A click elsewhere closes TLingo's popup on its own; a click inside makes it key.
            self?.forgetOpenPopup()
        }
        triggerIconController.onDismissed = { [weak self] in
            self?.selectionMonitor.suppressBriefly()
        }
        triggerIconController.onCaptureFailed = { [weak self] in
            self?.showUnavailableNotice(
                or: String(localized: "Couldn't read the selected text. Select it again and retry.")
            )
        }
        triggerIconController.onCaptureStarted = { [weak self] in
            self?.notice.show(String(localized: "Reading selected text…"), isProgress: true)
        }
        triggerIconController.onCaptureCancelled = { [weak self] in
            self?.showUnavailableNotice(
                or: String(localized: "Selection capture was cancelled. Select the text again and retry.")
            )
        }
        triggerIconController.onTranslateRequested = { [weak self] selection, actionID in
            self?.translate(selection, actionID: actionID)
        }
        DistributedNotificationCenter.default()
            .publisher(for: TextPopupRequest.replaceNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.replaceSelection(requestID: $0.object as? String) }
            .store(in: &cancellables)

        // AX trust has no change notification, and revocation must stop monitoring promptly.
        Timer.publish(every: 1.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refreshAccessibility() }
            .store(in: &cancellables)
        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge(
            workspace.publisher(for: NSWorkspace.didLaunchApplicationNotification),
            workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification)
        )
        .filter {
            ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier == TLingoLink.bundleIdentifier
        }
        .sink { [weak self] _ in self?.refreshTLingoStatus() }
        .store(in: &cancellables)

        updateMonitoring()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.enabled)
        updateMonitoring()
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            logger.error("Login item update failed: \(error.localizedDescription, privacy: .public)")
            showNotice(error.localizedDescription)
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            showNotice(String(localized: "Allow TLingoHelper in System Settings › General › Login Items."))
        }
    }

    func refreshTLingoStatus() {
        let status = TLingoLink.status()
        if status != tlingoStatus {
            tlingoStatus = status
        }
    }

    /// Keeps the cached list in step with TLingo's configuration; a TLingo that cannot answer leaves it unchanged.
    private func refreshActions() {
        guard actionsTask == nil else { return }
        actionsTask = Task {
            defer { actionsTask = nil }
            guard let actions = await TLingoLink.fetchActions(),
                  actions != triggerIconController.actions,
                  let payload = try? TextPopupRequest.encodeActions(actions)
            else { return }
            triggerIconController.actions = actions
            UserDefaults.standard.set(payload, forKey: Keys.actions)
        }
    }

    private func refreshAccessibility() {
        let granted = AXIsProcessTrusted()
        guard granted != isAccessibilityGranted else { return }
        isAccessibilityGranted = granted
        updateMonitoring()
    }

    private func updateMonitoring() {
        if state == .ready {
            selectionMonitor.start()
        } else {
            selectionMonitor.stop()
            triggerIconController.dismissSilently()
            forgetOpenPopup()
            pendingReplacement = nil
        }
    }

    // MARK: - Handoff

    private var unavailableMessage: String? {
        if !isEnabled {
            return String(localized: "Text selection translation is paused. Turn it on in TLingoHelper.")
        }
        if !AXIsProcessTrusted() {
            return String(localized: "Grant TLingoHelper Accessibility access, then try again.")
        }
        return nil
    }

    private func showUnavailableNotice(or fallback: String) {
        showNotice(unavailableMessage ?? fallback)
    }

    func openTLingo() {
        Task {
            do {
                try await TLingoLink.openTLingo()
            } catch {
                showNotice(error.localizedDescription)
            }
            refreshTLingoStatus()
        }
    }

    private func translate(_ selection: SelectionTextGrabber.Selection, actionID: String?) {
        let point = NSEvent.mouseLocation
        let request = TextPopupRequest.Translation(
            text: selection.text,
            screenX: point.x,
            screenY: point.y,
            actionID: actionID,
            allowsReplacement: selection.replacementTarget != nil
        )
        pendingReplacement = selection.replacementTarget.map { (request.id, $0) }
        let previous = sendTask
        notice.show(String(localized: "Opening TLingo and sending selected text…"), near: point, isProgress: true)
        let feedbackID = notice.presentationID
        sendTask = Task {
            await previous?.value
            defer { refreshTLingoStatus() }
            do {
                _ = try TextPopupRequest.url(for: .translate(request))
                if let message = unavailableMessage {
                    showNotice(message, near: point)
                    return
                }
                let application = try await TLingoLink.targetApplication()
                if let message = unavailableMessage {
                    showNotice(message, near: point)
                    return
                }
                try await TLingoLink.sendTranslation(request, to: application)
                if notice.presentationID == feedbackID {
                    notice.dismiss()
                }
                rememberOpenPopup(request.id, in: application)
            } catch {
                showNotice(error.localizedDescription, near: point)
            }
        }
    }

    /// The request ID proves the notification came from the popup this selection opened.
    private func replaceSelection(requestID: String?) {
        guard let pending = pendingReplacement, pending.id.uuidString == requestID else { return }
        pendingReplacement = nil
        forgetOpenPopup()
        guard AXIsProcessTrusted(), let text = NSPasteboard.general.string(forType: .string),
              pending.target.selectionIsUnchanged()
        else {
            showNotice(String(localized: "Couldn't replace the selected text. The result was copied instead."))
            return
        }
        if pending.target.replace(with: text) {
            return
        }
        // Some editable elements reject AX writes but accept a paste while their app is frontmost.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pending.target.processIdentifier,
           pending.target.selectionIsUnchanged()
        {
            ClipboardGrabber.simulatePaste()
        } else {
            showNotice(String(localized: "Couldn't replace the selected text. The result was copied instead."))
        }
    }

    private func rememberOpenPopup(_ id: UUID, in application: NSRunningApplication) {
        openPopup = (id, application)
        guard escapeMonitor == nil else { return }
        // TLingo's popup does not take focus, so Escape is only visible to this app.
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in self?.dismissOpenPopup() }
        }
    }

    private func dismissOpenPopup() {
        triggerIconController.dismissSilently()
        notice.dismiss()
        guard let openPopup else { return }
        forgetOpenPopup()
        do {
            try TLingoLink.send(.dismiss(openPopup.id), to: openPopup.application)
        } catch {
            showNotice(error.localizedDescription)
        }
    }

    private func forgetOpenPopup() {
        openPopup = nil
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    private func showNotice(_ message: String, near point: CGPoint = NSEvent.mouseLocation) {
        logger.error("Selection handoff failed: \(message, privacy: .public)")
        notice.show(message, near: point)
    }
}
