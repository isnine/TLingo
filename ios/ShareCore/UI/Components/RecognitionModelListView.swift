import SwiftUI

/// Picker page for the realtime recognition model, meant to be pushed from a settings row.
public struct RecognitionModelListView: View {
    @ObservedObject private var preferences: AppPreferences
    private let models: [RecognitionModelDescriptor]
    private let isDisabled: Bool
    private let offersGeminiLive: Bool
    private let onPremiumRequired: (() -> Void)?

    @State private var cachedModelIDs: Set<String> = []
    @State private var downloadSources: [String: RecognitionModelDownloadSource] = [:]
    @State private var downloadStatuses: [String: RecognitionModelDownloadStatus] = [:]
    @State private var downloadErrors: [String: String] = [:]
    @State private var downloadTasks: [String: Task<Void, Never>] = [:]
    @State private var pendingDownload: RecognitionModelDescriptor?
    @State private var unsupportedLanguageMessage = ""
    @State private var isUnsupportedLanguageAlertPresented = false
    @State private var geminiTranscribeStatus = RealtimeGeminiTranscribeStatus.latest
    @ThemeColors private var colors: AppColorPalette

    public init(
        preferences: AppPreferences = .shared,
        models: [RecognitionModelDescriptor],
        isDisabled: Bool,
        offersGeminiLive: Bool = false,
        onPremiumRequired: (() -> Void)? = nil
    ) {
        self.preferences = preferences
        self.models = models
        self.isDisabled = isDisabled
        self.offersGeminiLive = offersGeminiLive
        self.onPremiumRequired = onPremiumRequired
    }

    public var body: some View {
        Form {
            Group {
                if isDisabled {
                    Section {
                        Label("Stop realtime to change the recognition model.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                }

                if offersGeminiLive {
                    Section("Cloud") {
                        geminiLiveRow
                        if offersGeminiTranscribe {
                            geminiTranscribeRow
                        }
                    }
                }

                modelSection("On This Device", models: models.filter { isAvailable($0) && isCached($0) })
                modelSection("Available to Download", models: models.filter { isAvailable($0) && !isCached($0) })
                modelSection("Unavailable", models: models.filter { !isAvailable($0) })
            }
            .listRowBackground(colors.cardBackground)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.accent)
        .navigationTitle("Recognition Model")
        .task {
            guard offersGeminiLive, RecognitionModelStore.isRuntimeSupported(.geminiTranscribeLive) else { return }
            geminiTranscribeStatus = await RealtimeGeminiTranscribeStatus.refresh()
        }
        .task {
            await refreshModelState()
            while !Task.isCancelled {
                let isDownloading = downloadStatuses.values.contains(where: \.isActive) || !downloadTasks.isEmpty
                try? await Task.sleep(for: isDownloading ? .milliseconds(250) : .seconds(1))
                await refreshModelState()
            }
        }
        .alert(Text("Source Language Not Supported"), isPresented: $isUnsupportedLanguageAlertPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(unsupportedLanguageMessage)
        }
        .alert("Download model?", isPresented: Binding(
            get: { pendingDownload != nil },
            set: {
                if !$0 {
                    pendingDownload = nil
                }
            }
        )) {
            if let model = pendingDownload {
                Button("Download") {
                    download(model)
                    pendingDownload = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingDownload = nil }
        } message: {
            if let model = pendingDownload {
                Text(verbatim: "\(model.title) · \(model.sizeDisplayName)\n\n" + String(
                    localized: "Use Wi-Fi for large downloads. Interrupted downloads can be retried without losing saved files."
                ))
            }
        }
    }

    @ViewBuilder
    private func modelSection(_ title: LocalizedStringKey, models: [RecognitionModelDescriptor]) -> some View {
        if !models.isEmpty {
            Section {
                ForEach(models) { model in
                    modelRow(model)
                }
            } header: {
                Text(title)
            } footer: {
                if models.contains(where: isDownloading) {
                    #if os(iOS)
                        if models.contains(where: { downloadStatuses[$0.id]?.requiresForeground == true }) {
                            Text("Keep TLingo open until this download finishes.")
                        } else {
                            Text(
                                "You can leave this page. Follow download progress in the Dynamic Island or on the Lock Screen."
                            )
                        }
                    #endif
                }
            }
        }
    }

    private func limitsText(for model: RecognitionModelDescriptor) -> String {
        guard let source = downloadSources[model.id] else { return model.limitsText }
        return "\(model.limitsText) · \(source.title)"
    }

    private func modelRow(_ model: RecognitionModelDescriptor) -> some View {
        Button {
            primaryAction(for: model)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    modelTitle(model)

                    Text(model.recommendationText)
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(limitsText(for: model))
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)

                    if let status = statusText(for: model) {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                    }

                    if let status = downloadStatuses[model.id], status.isActive {
                        RecognitionModelDownloadProgressView(status: status)
                            .padding(.top, 6)
                    }

                    if let error = downloadErrors[model.id] ?? downloadStatuses[model.id]?.errorMessage {
                        Text(verbatim: error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Spacer(minLength: 8)

                accessory(for: model)
            }
            .contentShape(Rectangle())
        }
        .disabled(isDisabled)
        .swipeActions(edge: .trailing) {
            if canDelete(model) {
                Button("Delete", role: .destructive) {
                    delete(model)
                }
            }
        }
        .contextMenu {
            if canDelete(model) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    delete(model)
                }
            }
        }
        .accessibilityAddTraits(isSelected(model) && !usesGeminiLive ? .isSelected : [])
    }

    private func modelTitle(_ model: RecognitionModelDescriptor) -> some View {
        HStack(spacing: 6) {
            Text(model.title)
                .foregroundStyle(isAvailable(model) ? Color.primary : Color.secondary)

            if model.isRecommended {
                RecommendedModelTag()
            }
        }
    }

    /// Gemini Live recognizes and translates in one cloud model, replacing the local recognizer and translator.
    private var geminiLiveRow: some View {
        cloudRow(
            RealtimeTranslationProvider.geminiLiveTranslate.title,
            isSelected: usesGeminiLive,
            action: selectGeminiLive
        )
    }

    private var geminiTranscribeRow: some View {
        let model = RecognitionModelDescriptor.geminiTranscribeLive
        return cloudRow(model.title, isSelected: isSelected(model) && !usesGeminiLive) {
            guard StoreManager.shared.isPremium else {
                onPremiumRequired?()
                return
            }
            use(model)
        }
    }

    private func cloudRow(_ title: String, isSelected: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(Color.primary)
                Image(systemName: "crown.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(isDisabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The server can switch the model off; a saved selection stays visible so it can be changed.
    private var offersGeminiTranscribe: Bool {
        RecognitionModelStore.isRuntimeSupported(.geminiTranscribeLive)
            && (geminiTranscribeStatus?.enabled == true || isSelected(.geminiTranscribeLive))
    }

    private var usesGeminiLive: Bool {
        preferences.realtimeTranslationProvider.streamsSpeechTranslation
    }

    private func selectGeminiLive() {
        let provider = RealtimeTranslationProvider.geminiLiveTranslate
        guard !provider.requiresPremium || StoreManager.shared.isPremium else {
            onPremiumRequired?()
            return
        }
        preferences.setRealtimeTranslationProvider(provider)
        RealtimeSessionStore.shared.languageSelectionDidChange()
    }

    @ViewBuilder
    private func accessory(for model: RecognitionModelDescriptor) -> some View {
        if isDownloading(model) {
            downloadProgressRing(progress: downloadStatuses[model.id]?.fractionCompleted)
        } else if isSelected(model), !usesGeminiLive {
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
        } else if isAvailable(model), !isCached(model) {
            Label(
                hasDownloadError(model) ? "Retry" : "Download",
                systemImage: hasDownloadError(model) ? "arrow.clockwise" : "arrow.down"
            )
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(.tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.tint.opacity(0.15), in: Capsule())
            .opacity(isDisabled ? 0.5 : 1)
        }
    }

    /// App Store style ring with a stop glyph; the whole row cancels the download.
    private func downloadProgressRing(progress: Double?) -> some View {
        ZStack {
            Circle()
                .stroke(.tint.opacity(0.2), lineWidth: 3)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(progress, 0.02))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: progress)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(.tint)
                .frame(width: 9, height: 9)
                .opacity(progress == nil ? 0 : 1)
        }
        .frame(width: 30, height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cancel")
        .accessibilityValue(progress.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text(""))
    }

    private func primaryAction(for model: RecognitionModelDescriptor) {
        guard isAvailable(model) else { return }
        if isDownloading(model) {
            cancelDownload(model)
        } else if isCached(model) {
            use(model)
        } else if hasDownloadError(model) {
            download(model)
        } else {
            pendingDownload = model
        }
    }

    private func statusText(for model: RecognitionModelDescriptor) -> String? {
        if !model.isSupportedOnCurrentDevice {
            return String(localized: "Unavailable on this device")
        }
        if !RecognitionModelStore.isSelectable(model) {
            return isCached(model) ?
                String(localized: "Downloaded. Runtime unavailable.") :
                String(localized: "Runtime unavailable")
        }
        return nil
    }

    private func hasDownloadError(_ model: RecognitionModelDescriptor) -> Bool {
        downloadErrors[model.id] != nil || downloadStatuses[model.id]?.phase == .failed
    }

    private func isAvailable(_ model: RecognitionModelDescriptor) -> Bool {
        model.isSupportedOnCurrentDevice && RecognitionModelStore.isSelectable(model)
    }

    private func isSelected(_ model: RecognitionModelDescriptor) -> Bool {
        RecognitionModelStore
            .selectableDescriptor(forModelID: preferences.realtimeRecognitionModelID)
            .id == model.id
    }

    private func isCached(_ model: RecognitionModelDescriptor) -> Bool {
        model.download == nil || cachedModelIDs.contains(model.id)
    }

    private func isDownloading(_ model: RecognitionModelDescriptor) -> Bool {
        downloadTasks[model.id] != nil || downloadStatuses[model.id]?.isActive == true
    }

    private func canDelete(_ model: RecognitionModelDescriptor) -> Bool {
        model.download != nil && cachedModelIDs.contains(model.id) && !isSelected(model) && !isDownloading(model)
    }

    private func use(_ model: RecognitionModelDescriptor) {
        guard model.supports(sourceLanguage: preferences.realtimeSourceLanguage) else {
            let sourceName = preferences.realtimeSourceLanguage.primaryLabel
            unsupportedLanguageMessage = String(
                localized: "\(model.title) does not support \(sourceName). Choose a supported source language."
            )
            isUnsupportedLanguageAlertPresented = true
            return
        }
        preferences.setRealtimeRecognitionModelID(model.id)
        if usesGeminiLive {
            preferences.setRealtimeTranslationProvider(.default)
            RealtimeSessionStore.shared.languageSelectionDidChange()
        }
    }

    private func refreshModelState() async {
        var cachedIDs = Set<String>()
        var statuses: [String: RecognitionModelDownloadStatus] = [:]
        var sources: [String: RecognitionModelDownloadSource] = [:]
        for model in models {
            if await RecognitionModelStore.shared.isModelCached(model) {
                cachedIDs.insert(model.id)
            }
            sources[model.id] = await RecognitionModelStore.shared.downloadSource(for: model)
            if let value = await RecognitionModelStore.shared.downloadStatus(for: model) {
                statuses[model.id] = value
            }
        }
        cachedModelIDs = cachedIDs
        downloadSources = sources
        downloadStatuses = statuses
    }

    private func download(_ model: RecognitionModelDescriptor) {
        downloadErrors[model.id] = nil
        downloadStatuses[model.id] = RecognitionModelDownloadStatus()
        downloadTasks[model.id] = Task {
            do {
                try await RecognitionModelStore.shared.downloadModel(model)
            } catch {
                if !RealtimeSessionStore.isCancellationError(error) {
                    downloadErrors[model.id] = RecognitionModelDownloadStatus.failureMessage(for: error)
                }
            }
            downloadTasks[model.id] = nil
            await refreshModelState()
        }
    }

    private func cancelDownload(_ model: RecognitionModelDescriptor) {
        downloadTasks[model.id]?.cancel()
        Task { await RecognitionModelStore.shared.cancelDownload(model) }
    }

    private func delete(_ model: RecognitionModelDescriptor) {
        Task {
            do {
                try await RecognitionModelStore.shared.deleteModel(model)
                await refreshModelState()
            } catch {
                downloadErrors[model.id] = Self.shortErrorDescription(error)
            }
        }
    }

    private static func shortErrorDescription(_ error: Error) -> String {
        if case RecognitionModelStoreError.checksumMismatch = error {
            return String(localized: "Checksum mismatch")
        }
        if case RecognitionModelStoreError.missingDownload = error {
            return String(localized: "No downloadable artifact")
        }
        return String(localized: "Download failed")
    }
}

struct RecommendedModelTag: View {
    var body: some View {
        Text("Recommended")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.15), in: Capsule())
            .fixedSize()
    }
}
