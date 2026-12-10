#if os(macOS)
    import ShareCore
    import SwiftUI

    struct RealtimeSetupPromptView: View {
        @ObservedObject var store: RealtimeSessionStore
        @ObservedObject var preferences: AppPreferences
        @ObservedObject var permissionManager: RealtimePermissionManager
        @State private var downloadStatuses: [String: RecognitionModelDownloadStatus] = [:]
        @State private var memoryStatus: RealtimeMemoryStatus?

        let inspectorTrailingPadding: CGFloat
        let startBlocker: RealtimeStartBlocker?
        let onImportAudio: () -> Void

        var body: some View {
            if !SnapshotLaunchArguments.isSnapshotMode(), !notices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(notices) { notice in
                        RealtimeNoticeBanner(notice: notice)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, inspectorTrailingPadding)
                .padding(.top, 16)
                .padding(.bottom, 8)
                .task(id: store.modelDownloads.map(\.id)) {
                    while !Task.isCancelled, !store.modelDownloads.isEmpty {
                        var statuses: [String: RecognitionModelDownloadStatus] = [:]
                        for download in store.modelDownloads {
                            guard let model = RecognitionModelStore.descriptor(forModelID: download.id) else { continue }
                            statuses[download.id] = await RecognitionModelStore.shared.downloadStatus(for: model)
                        }
                        downloadStatuses = statuses
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                .task(id: store.realtimeMemoryPressureLevel) {
                    guard store.realtimeMemoryPressureLevel.isElevated else {
                        memoryStatus = nil
                        return
                    }
                    while !Task.isCancelled {
                        store.refreshRealtimeMemoryPressure()
                        memoryStatus = store.realtimeMemoryPressureLevel.isElevated ? .current() : nil
                        guard store.realtimeMemoryPressureLevel.isElevated else { break }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
                .onDisappear {
                    memoryStatus = nil
                }
            }
        }

        private var notices: [RealtimeNotice] {
            var notices = store.modelDownloads.map {
                RealtimeNotice(
                    id: "model-download-\($0.id)",
                    systemImage: "arrow.down.circle.fill",
                    title: Text(verbatim: $0.title),
                    message: Text(verbatim: downloadMessage(for: $0.id)),
                    progress: $0.progress,
                    action: nil
                )
            }
            if let setupNotice {
                notices.insert(setupNotice, at: 0)
            }
            return notices
        }

        private func downloadMessage(for modelID: String) -> String {
            guard let status = downloadStatuses[modelID] else { return String(localized: "Downloading model") }
            return [status.source?.title, status.phaseDescription, status.transferDescription, status.remainingDescription]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }

        private var setupNotice: RealtimeNotice? {
            if let missingPermissionKind {
                return RealtimeNotice(
                    id: "missing-permission-\(missingPermissionKind)",
                    systemImage: permissionSystemImage(for: missingPermissionKind),
                    title: Text(permissionTitle(for: missingPermissionKind)),
                    message: Text(permissionMessage(for: missingPermissionKind)),
                    action: RealtimeNotice.Action(
                        title: "Set Up",
                        systemImage: "gearshape",
                        perform: handleMissingPermission
                    )
                )
            }
            if setupRequirement == .languageSelection {
                return RealtimeNotice(
                    id: "language-selection",
                    systemImage: "globe",
                    title: Text("Choose Languages"),
                    message: Text(languagePromptText),
                    action: nil
                )
            }
            if !store.isRunning, let startBlocker, let message = startBlocker.errorDescription {
                switch startBlocker {
                case .starting, .stopping:
                    return nil
                default:
                    return RealtimeNotice(
                        id: "start-blocker",
                        systemImage: startBlockerSystemImage(for: startBlocker),
                        title: Text("Can’t Start Realtime Translation"),
                        message: Text(verbatim: startBlocker == .memoryPressure ? memoryPressureMessage(message) : message),
                        action: startBlockerAction(for: startBlocker)
                    )
                }
            }
            if let memoryWarningNotice {
                return memoryWarningNotice
            }
            return nil
        }

        private var memoryWarningNotice: RealtimeNotice? {
            guard !store.isRunning,
                  store.realtimeMemoryPressureLevel == .warning,
                  store.laneConfigurations.contains(where: { !$0.runsOutsideAppMemory })
            else {
                return nil
            }
            let advice = String(localized: "You can still start, or choose a lighter model if performance drops.")
            return RealtimeNotice(
                id: "memory-pressure-warning",
                systemImage: "memorychip",
                title: Text("High Memory Pressure"),
                message: Text(verbatim: memoryPressureMessage(advice)),
                action: refreshMemoryAction
            )
        }

        private var missingPermissionKind: RealtimePermissionKind? {
            switch store.inputSource {
            case .microphone where !permissionManager.microphone.isGranted:
                return .microphone
            default:
                break
            }
            let needsSpeechRecognitionPermission = store.laneConfigurations.contains {
                $0.recognitionModel.runtime == .appleSpeech
            }
            guard needsSpeechRecognitionPermission, !permissionManager.speechRecognition.isGranted else { return nil }
            return .speechRecognition
        }

        private var setupRequirement: RealtimeSetupPromptRequirement {
            RealtimeSetupPromptRequirement.evaluate(
                hasMissingPermission: missingPermissionKind != nil,
                sourceLanguage: preferences.realtimeSourceLanguage,
                targetLanguage: preferences.realtimeTargetLanguage,
                requiresTargetLanguage: store.primaryLaneConfiguration?.translationProvider.performsTranslation ?? true
            )
        }

        private var languagePromptText: LocalizedStringKey {
            store.primaryLaneConfiguration?.translationProvider.performsTranslation == false
                ? "Choose source language before starting realtime translation."
                : "Choose source and target languages before starting realtime translation."
        }

        private func handleMissingPermission() {
            Task { await permissionManager.requestInitialPermissionsIfNeeded() }
        }

        private func permissionTitle(for kind: RealtimePermissionKind) -> LocalizedStringKey {
            switch kind {
            case .speechRecognition: "Speech Recognition Permission Required"
            case .microphone: "Microphone Permission Required"
            }
        }

        private func permissionMessage(for kind: RealtimePermissionKind) -> LocalizedStringKey {
            switch kind {
            case .speechRecognition: "Realtime captions need Speech Recognition access to transcribe audio."
            case .microphone: "Microphone input needs microphone access before realtime captions can start."
            }
        }

        private func permissionSystemImage(for kind: RealtimePermissionKind) -> String {
            switch kind {
            case .speechRecognition: "captions.bubble"
            case .microphone: "mic.fill"
            }
        }

        private func startBlockerSystemImage(for blocker: RealtimeStartBlocker) -> String {
            switch blocker {
            case .importedAudioRequired: "waveform.badge.plus"
            case .memoryPressure, .tooManyLocalRecognitionModels: "memorychip"
            case .missingLanguageSelection: "globe"
            default: "exclamationmark.triangle.fill"
            }
        }

        private func startBlockerAction(for blocker: RealtimeStartBlocker) -> RealtimeNotice.Action? {
            switch blocker {
            case .importedAudioRequired:
                return RealtimeNotice.Action(
                    title: "Import Audio",
                    systemImage: "square.and.arrow.down",
                    perform: onImportAudio
                )
            case .memoryPressure:
                return refreshMemoryAction
            default:
                return nil
            }
        }

        private var refreshMemoryAction: RealtimeNotice.Action {
            RealtimeNotice.Action(title: "Refresh", systemImage: "arrow.clockwise") {
                store.refreshRealtimeMemoryPressure()
                memoryStatus = store.realtimeMemoryPressureLevel.isElevated ? .current() : nil
            }
        }

        private func memoryPressureMessage(_ advice: String) -> String {
            var parts = [advice]
            if let status = memoryStatus ?? .current() {
                let available = Int64(status.availableBytes).formatted(.byteCount(style: .memory))
                let total = Int64(status.totalBytes).formatted(.byteCount(style: .memory))
                parts.append(String(localized: "\(available) of \(total) memory available."))
            }
            var seen = Set<String>()
            let sizes = store.laneConfigurations
                .filter { !$0.runsOutsideAppMemory }
                .map(\.recognitionModel)
                .filter { !$0.sizeDisplayName.isEmpty && seen.insert($0.id).inserted }
                .map(\.sizeDisplayName)
            if !sizes.isEmpty {
                parts.append(String(localized: "The selected models need about \(sizes.joined(separator: " + "))."))
            }
            return parts.joined(separator: " ")
        }
    }

    struct RealtimeNotice: Identifiable {
        struct Action {
            let title: LocalizedStringKey
            let systemImage: String
            let perform: () -> Void
        }

        let id: String
        let systemImage: String
        let title: Text
        let message: Text
        var progress: Double?
        let action: Action?
    }

    /// Shared inline notice for realtime setup, permission, and start-blocker states.
    struct RealtimeNoticeBanner: View {
        @Environment(\.colorScheme) private var colorScheme

        let notice: RealtimeNotice

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: notice.systemImage)
                    .font(.headline)
                    .foregroundStyle(.orange)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    notice.title
                        .font(.caption.bold())
                        .foregroundStyle(.primary)
                    notice.message
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 12)

                if let progress = notice.progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .frame(width: 84)
                        Text(progress, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.monospacedDigit())
                            .contentTransition(.numericText(value: progress))
                            .animation(.default, value: progress)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                } else if let action = notice.action {
                    Button(action: action.perform) {
                        Label(action.title, systemImage: action.systemImage)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .layoutPriority(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .tlingoGlassSurface(
                cornerRadius: 12,
                tint: Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10)
            )
        }
    }
#endif
