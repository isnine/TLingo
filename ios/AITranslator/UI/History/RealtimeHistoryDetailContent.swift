//
//  RealtimeHistoryDetailContent.swift
//  TLingo
//

#if arch(arm64) && canImport(FluidAudio)
    import FluidAudio
#endif
import AVFoundation
import os
import ShareCore
import SwiftUI
import UniformTypeIdentifiers

func primaryRealtimeCaptionSource(for session: RealtimeHistorySession) -> RealtimeHistoryAudioSource {
    session.primaryAudioSource
}

let mossRealtimeHistoryModelID = "moss-transcribe-diarize"
let cohereRealtimeHistoryModelID = RecognitionModelDescriptor.cohereTranscribe2Nano.id
let speakerRealtimeHistoryModelID = RealtimeHistorySpeakerIdentifier.modelID

// MARK: - Realtime Detail

struct RealtimeHistoryDetailContent: View {
    private enum TrackDisplayMode: String, CaseIterable, Identifiable {
        case compare
        case single

        var id: String {
            rawValue
        }
    }

    let record: TranslationRecord
    let session: RealtimeHistorySession

    @Environment(\.colorScheme) private var colorScheme
    @State private var currentSession: RealtimeHistorySession
    @Binding private var visibleCaptionSource: RealtimeHistoryAudioSource
    @State private var exportDocument: RealtimeHistoryExportDocument?
    @State private var isExportPresented = false
    @State private var exportError: String?
    @State private var trackDisplayMode: TrackDisplayMode
    @State private var selectedTrackID: UUID?
    @State private var playbackTime: TimeInterval = 0
    @State private var isPlaying = false
    @State private var scrollTargetSegmentID: UUID?
    #if os(macOS) && arch(arm64)
        @State private var reconstructionProgress: RealtimeHistoryMOSSProgress?
        @State private var reconstructionTask: Task<Void, Never>?
        @State private var pendingReconstructionSource: RealtimeHistoryAudioSource?
        @State private var showMOSSDownloadConfirmation = false
    #endif
    #if arch(arm64) && canImport(FluidAudio)
        @State private var cohereProgress: RealtimeHistoryCohereProgress?
        @State private var cohereTask: Task<Void, Never>?
        @State private var pendingCohereSource: RealtimeHistoryAudioSource?
        @State private var showCohereDownloadConfirmation = false
    #endif
    #if os(macOS) || (os(iOS) && arch(arm64))
        @State private var reconstructionMessage: String?
    #endif
    #if os(iOS) && arch(arm64)
        @ObservedObject private var storeManager = StoreManager.shared
        @State private var speakerProgress: RealtimeHistorySpeakerProgress?
        @State private var speakerTask: Task<Void, Never>?
        @State private var isSpeakerPaywallPresented = false
        @State private var isSpeakerRenamePresented = false
        @State private var renamingSpeakerID = ""
        @State private var speakerNameDraft = ""
    #endif
    #if os(macOS)
        @State private var isSpeakerEditorPresented = false
        @State private var speakerNameDrafts: [String: String] = [:]
        @State private var speakerEditorTrackID: UUID?
        @State private var pendingSpeakerFocusID: String?
    #endif

    init(
        record: TranslationRecord,
        session: RealtimeHistorySession,
        visibleCaptionSource: Binding<RealtimeHistoryAudioSource>
    ) {
        self.record = record
        self.session = session
        _currentSession = State(initialValue: session)
        _visibleCaptionSource = visibleCaptionSource
        _trackDisplayMode = State(initialValue: .single)
        _selectedTrackID = State(
            initialValue: Self.preferredTrackID(
                in: session,
                source: primaryRealtimeCaptionSource(for: session)
            )
        )
    }

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    #if !os(macOS)
                        sessionHeader
                    #endif
                    #if os(macOS) || (os(iOS) && arch(arm64))
                        reconstructionError
                    #endif
                    #if os(macOS) && arch(arm64)
                        mossUpgradeBanner
                        #if canImport(FluidAudio)
                            cohereProgressBanner
                        #endif
                    #endif
                    #if os(iOS) && arch(arm64)
                        postProcessingBar
                    #endif
                    captionContent
                }
                .padding(20)
            }
            .onChange(of: scrollTargetSegmentID) { _, segmentID in
                guard let segmentID else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(segmentID, anchor: .center)
                }
            }
            .onChange(of: selectedTrack?.activeSegmentID(at: playbackTime)) { _, segmentID in
                guard isPlaying, let segmentID else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(segmentID, anchor: .center)
                }
            }
        }
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            pinnedHeader
        }
        #else
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasPlayableAudio {
                floatingAudioTimeline
            }
        }
        #endif
        .background(colors.background.ignoresSafeArea())
        .fileExporter(
            isPresented: $isExportPresented,
            document: exportDocument,
            contentType: .folder,
            defaultFilename: exportFilename
        ) { result in
            handleExport(result)
        }
        .alert(
            "Export Failed",
            isPresented: Binding(
                get: { exportError != nil },
                set: {
                    if !$0 {
                        exportError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "Unknown error")
        }
        #if os(macOS) && arch(arm64)
        .alert("Download MOSS Model?", isPresented: $showMOSSDownloadConfirmation) {
            Button("Download") {
                guard let source = pendingReconstructionSource else { return }
                startMOSSReconstruction(source: source)
            }
            Button("Cancel", role: .cancel) {
                pendingReconstructionSource = nil
            }
        } message: {
            Text("MOSS Diarization requires a \(RealtimeHistoryMOSSReconstructor.modelSizeDisplayName) download.")
        }
        #endif
        #if arch(arm64) && canImport(FluidAudio)
        .alert("Download Cohere 2 Nano?", isPresented: $showCohereDownloadConfirmation) {
            Button("Download") {
                guard let source = pendingCohereSource else { return }
                startCohereReconstruction(source: source)
            }
            Button("Cancel", role: .cancel) {
                pendingCohereSource = nil
            }
        } message: {
            Text(
                "Cohere Transcribe 2 Nano requires a \(RealtimeHistoryCohereReconstructor.modelSizeDisplayName) download."
            )
        }
        #endif
        #if os(macOS)
        .sheet(isPresented: $isSpeakerEditorPresented) {
            speakerEditor
                .id(pendingSpeakerFocusID)
        }
        #endif
        #if os(iOS) && arch(arm64)
        .sheet(isPresented: $isSpeakerPaywallPresented) {
            PaywallView(context: .featureLocked(.premiumModels))
        }
        .alert("Rename Speaker", isPresented: $isSpeakerRenamePresented) {
            TextField("Name", text: $speakerNameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: saveSpeakerName)
        }
        #endif
        #if os(iOS)
        .navigationTitle("Realtime")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: session) { _, updatedSession in
            currentSession = updatedSession
            if !displayTracks.contains(where: { $0.id == selectedTrackID }) {
                selectedTrackID = preferredTrackID
            }
        }
        .onDisappear {
            #if os(iOS) && arch(arm64)
                speakerTask?.cancel()
                speakerTask = nil
            #endif
            #if os(macOS) && arch(arm64)
                reconstructionTask?.cancel()
                reconstructionTask = nil
            #endif
            #if arch(arm64) && canImport(FluidAudio)
                cohereTask?.cancel()
                cohereTask = nil
            #endif
        }
        #if os(macOS) && arch(arm64)
        .task(id: currentSession.requestID) {
            reconstructionProgress = await RealtimeHistoryMOSSReconstructor.shared.progress(for: currentSession.requestID)
            while !Task.isCancelled, reconstructionProgress != nil {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                reconstructionProgress = await RealtimeHistoryMOSSReconstructor.shared.progress(for: currentSession.requestID)
            }
        }
        #endif
        #if arch(arm64) && canImport(FluidAudio)
        .task(id: "cohere-\(currentSession.requestID)") {
            cohereProgress = await RealtimeHistoryCohereReconstructor.shared.progress(for: currentSession.requestID)
            while !Task.isCancelled, cohereProgress != nil {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                cohereProgress = await RealtimeHistoryCohereReconstructor.shared.progress(for: currentSession.requestID)
            }
        }
        #endif
        .onChange(of: visibleCaptionSource) {
            selectedTrackID = preferredTrackID
            trackDisplayMode = .single
        }
    }

    private var sessionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HistoryMarkdownText(
                text: currentSession.displayTitle(fallback: record.sourceText),
                font: .system(size: 22, weight: .bold),
                foregroundColor: colors.textPrimary,
                lineLimit: 2
            )

            HStack(alignment: .center, spacing: 8) {
                Text(currentSession.metaLine)
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textSecondary)

                Spacer(minLength: 8)

                if !displayTracks.isEmpty {
                    versionMenu

                    #if os(macOS)
                        moreMenu
                    #endif
                }
            }
        }
    }

    private var versionMenu: some View {
        Menu {
            ForEach(displayTracks) { track in
                Button {
                    selectedTrackID = track.id
                    trackDisplayMode = .single
                } label: {
                    Label(
                        versionTitle(for: track),
                        systemImage: selectedTrack?.id == track.id && trackDisplayMode == .single
                            ? "checkmark"
                            : versionIcon(for: track)
                    )
                }
            }

            #if os(iOS) && arch(arm64)
                if hasPlayableAudioForVisibleSource, hasAvailablePostProcessingMethods {
                    Section("Improve") {
                        versionPostProcessingMethods
                    }
                    .disabled(isAnyReconstructionActive)
                }
                if trackDisplayMode == .single, let selectedTrack {
                    let speakers = TrackSpeakers(selectedTrack)
                    if speakers.ids.count > 1 {
                        Section("Speaker Names") {
                            ForEach(speakers.ids, id: \.self) { speakerID in
                                Button {
                                    presentSpeakerRename(for: speakerID)
                                } label: {
                                    Label(speakerName(for: speakerID, speakers: speakers) ?? speakerID, systemImage: "pencil")
                                }
                            }
                        }
                    }
                }
            #endif

            if displayTracks.count > 1 {
                Divider()
                Button {
                    trackDisplayMode = .compare
                } label: {
                    Label(
                        "Compare Versions",
                        systemImage: trackDisplayMode == .compare ? "checkmark" : "rectangle.split.2x1"
                    )
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedVersionIcon)
                Text(trackDisplayMode == .compare ? String(localized: "Compare Versions") : selectedVersionTitle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .opacity(0.65)
            }
            .font(.system(size: 12, weight: .semibold))
            #if os(iOS)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(colors.chipSecondaryBackground, in: .capsule)
            #else
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(colors.chipSecondaryBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            #endif
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    #if os(macOS)
        private var moreMenu: some View {
            Menu {
                if let selectedTrack {
                    Button {
                        PasteboardHelper.copy(copyText(for: selectedTrack))
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .disabled(!hasCopyableText(for: selectedTrack))

                    if selectedTrack.segments.contains(where: { $0.speakerID != nil }) {
                        Button {
                            presentSpeakerEditor(for: selectedTrack)
                        } label: {
                            Label("Edit Speaker Names", systemImage: "person.2")
                        }
                    }

                    Divider()
                }

                #if arch(arm64)
                    if hasPlayableAudioForVisibleSource {
                        Button(action: requestMOSSReconstruction) {
                            Label(hasBuiltCaptions ? "Rebuild" : "Build Caption", systemImage: "text.magnifyingglass")
                        }
                        .disabled(isAnyReconstructionActive)
                        #if canImport(FluidAudio)
                            if isCohereLanguageSupported {
                                Button(action: requestCohereReconstruction) {
                                    Label(
                                        hasBuiltCohereCaptions ? "Rebuild with Cohere 2 Nano" : "Improve with Cohere 2 Nano",
                                        systemImage: "waveform.badge.magnifyingglass"
                                    )
                                }
                                .disabled(isAnyReconstructionActive)
                            }
                        #endif
                    }
                #endif

                Button {
                    exportDocument = RealtimeHistoryExportDocument(session: currentSession)
                    isExportPresented = true
                } label: {
                    Label("Export Realtime History", systemImage: "square.and.arrow.up")
                }
                .disabled(!currentSession.audioRecordings.contains(where: \.hasPlayableAudio))
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .background(colors.chipSecondaryBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .help("More")
            .accessibilityLabel("More")
        }
    #endif

    private var exportFilename: String {
        let title = ConfigurationFileManager.sanitizeFilename(
            currentSession.displayTitle(fallback: record.sourceText)
        )
        let date = Self.exportDateFormatter.string(from: currentSession.startedAt)
        return "TLingo-Realtime-\(title)-\(date)"
    }

    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter
    }()

    private func handleExport(_ result: Result<URL, Error>) {
        if case let .failure(error) = result {
            exportError = error.localizedDescription
        }
    }

    private var primaryCaptionSource: RealtimeHistoryAudioSource {
        primaryRealtimeCaptionSource(for: currentSession)
    }

    private var hasPlayableAudio: Bool {
        currentSession.audioRecordings.contains(where: \.hasPlayableAudio)
    }

    private var hasPlayableAudioForVisibleSource: Bool {
        currentSession.audioRecordings.contains {
            $0.source == visibleCaptionSource && $0.hasPlayableAudio
        }
    }

    private var audioTimeline: some View {
        RealtimeHistoryAudioTimelineView(
            recordings: currentSession.audioRecordings.filter(\.hasPlayableAudio),
            selectedSource: $visibleCaptionSource,
            playbackTime: $playbackTime,
            isPlaying: $isPlaying,
            onScrub: scrollToPlaybackTime
        )
    }

    #if os(macOS)
        /// Title and player stay visible while the transcript scrolls underneath.
        private var pinnedHeader: some View {
            VStack(alignment: .leading, spacing: 14) {
                sessionHeader
                if hasPlayableAudio {
                    audioTimeline
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.cardBackground)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(colors.divider.opacity(0.6), lineWidth: 0.5)
                        }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background(colors.background)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(colors.divider.opacity(0.5))
                    .frame(height: 0.5)
            }
        }
    #endif

    private var floatingAudioTimeline: some View {
        audioTimeline
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
    }

    private func scrollToPlaybackTime(_ time: TimeInterval) {
        scrollTargetSegmentID = selectedTrack?.activeSegmentID(at: time) ?? selectedTrack?.closestSegmentID(to: time)
    }

    #if os(macOS) || (os(iOS) && arch(arm64))
        @ViewBuilder
        private var reconstructionError: some View {
            if let reconstructionMessage {
                Text(reconstructionMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textSecondary)
            }
        }
    #endif

    #if arch(arm64) && canImport(FluidAudio)
        private var isAnyReconstructionActive: Bool {
            #if os(macOS)
                return reconstructionProgress != nil || cohereProgress != nil
            #else
                return cohereProgress != nil || speakerProgress != nil
            #endif
        }

        private var hasBuiltCohereCaptions: Bool {
            currentSession.tracks.contains {
                $0.audioSource == visibleCaptionSource &&
                    $0.recognitionModelID == cohereRealtimeHistoryModelID
            }
        }

        private var isCohereLanguageSupported: Bool {
            guard let sourceLanguage = SourceLanguageOption.realtimeOption(englishName: currentSession.sourceLanguage)
            else {
                return false
            }
            return RecognitionModelDescriptor.cohereTranscribe2Nano.supports(sourceLanguage: sourceLanguage)
        }

        #if os(macOS)
            @ViewBuilder
            private var cohereProgressBanner: some View {
                if let cohereProgress {
                    HStack(spacing: 6) {
                        cohereProgressView(cohereProgress)
                        Text(cohereProgressTitle(cohereProgress))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(colors.chipSecondaryBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .help(cohereProgressTitle(cohereProgress))
                    .accessibilityLabel(cohereProgressTitle(cohereProgress))
                }
            }
        #endif

        @ViewBuilder
        private func cohereProgressView(_ progress: RealtimeHistoryCohereProgress) -> some View {
            switch progress {
            case let .downloading(fraction):
                ProgressView(value: fraction)
                    .frame(width: 72)
            case .loadingModel, .preparingAudio, .transcribing:
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 72)
            case let .translating(completed, total, _):
                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                    .frame(width: 72)
            }
        }

        private func cohereProgressTitle(_ progress: RealtimeHistoryCohereProgress) -> String {
            switch progress {
            case let .downloading(fraction):
                return String(localized: "Downloading \(Int((fraction * 100).rounded()))%")
            case .loadingModel:
                return String(localized: "Loading model")
            case .preparingAudio:
                return String(localized: "Preparing audio")
            case .transcribing:
                return String(localized: "Recognizing speech")
            case let .translating(completed, total, _):
                return String(localized: "Translating \(completed) of \(total)")
            }
        }

        private func requestCohereReconstruction() {
            guard !isAnyReconstructionActive else { return }
            reconstructionMessage = nil
            let source = visibleCaptionSource
            Task { @MainActor in
                if await RecognitionModelStore.shared.isModelCached(.cohereTranscribe2Nano) {
                    startCohereReconstruction(source: source)
                } else {
                    pendingCohereSource = source
                    showCohereDownloadConfirmation = true
                }
            }
        }

        private func startCohereReconstruction(source: RealtimeHistoryAudioSource) {
            pendingCohereSource = nil
            cohereProgress = .loadingModel
            reconstructionMessage = nil
            cohereTask = Task { @MainActor in
                defer {
                    cohereProgress = nil
                    cohereTask = nil
                }
                do {
                    let track = try await RealtimeHistoryCohereReconstructor.shared.reconstruct(
                        session: currentSession,
                        source: source
                    ) { progress in
                        cohereProgress = progress
                    }
                    try Task.checkCancellation()
                    currentSession = try TranslationHistoryService.shared.saveRealtimeTrack(
                        requestID: currentSession.requestID,
                        track: track
                    )
                    visibleCaptionSource = source
                    selectedTrackID = currentSession.tracks.first {
                        $0.audioSource == source &&
                            $0.recognitionModelID == cohereRealtimeHistoryModelID
                    }?.id
                    trackDisplayMode = .single
                } catch is CancellationError {
                    return
                } catch {
                    historyDetailLogger.error(
                        "Cohere reconstruction failed: \(String(describing: error), privacy: .public)"
                    )
                    reconstructionMessage = error.localizedDescription
                }
            }
        }
    #endif

    #if os(iOS) && arch(arm64)
        private var hasSeparatedSpeakers: Bool {
            currentSession.speakerTimelines.contains { $0.source == visibleCaptionSource }
        }

        private var hasIdentifiedSpeakers: Bool {
            currentSession.tracks.contains {
                $0.audioSource == visibleCaptionSource &&
                    $0.recognitionModelID == speakerRealtimeHistoryModelID
            }
        }

        private var hasAnyPostProcessing: Bool {
            #if canImport(FluidAudio)
                hasSeparatedSpeakers || hasIdentifiedSpeakers || hasBuiltCohereCaptions
            #else
                hasSeparatedSpeakers || hasIdentifiedSpeakers
            #endif
        }

        private var hasAvailablePostProcessingMethods: Bool {
            #if canImport(FluidAudio)
                !hasSeparatedSpeakers || !hasIdentifiedSpeakers || isCohereLanguageSupported
            #else
                !hasSeparatedSpeakers || !hasIdentifiedSpeakers
            #endif
        }

        @ViewBuilder
        private var postProcessingBar: some View {
            #if canImport(FluidAudio)
                if let cohereProgress {
                    postProcessingStatusRow(title: cohereProgressTitle(cohereProgress)) {
                        cohereProgressView(cohereProgress)
                    }
                } else if let speakerProgress {
                    postProcessingStatusRow(title: speakerProgressTitle(speakerProgress)) {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else if hasPlayableAudioForVisibleSource, !hasAnyPostProcessing {
                    postProcessingMenuButton
                }
            #else
                if let speakerProgress {
                    postProcessingStatusRow(title: speakerProgressTitle(speakerProgress)) {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else if hasPlayableAudioForVisibleSource, !hasAnyPostProcessing {
                    postProcessingMenuButton
                }
            #endif
        }

        private var postProcessingMenuButton: some View {
            Menu {
                Section("On This Device") {
                    if !hasSeparatedSpeakers {
                        Button("Identify Speakers", systemImage: "person.2.wave.2", action: separateSpeakers)
                    }
                    #if canImport(FluidAudio)
                        if isCohereLanguageSupported {
                            Button("Cohere 2 Nano", systemImage: "waveform", action: requestCohereReconstruction)
                        }
                    #endif
                }
                if !hasIdentifiedSpeakers {
                    Section("Cloud") {
                        geminiPostProcessingButton
                    }
                }
            } label: {
                Label("Improve", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 22)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(colors.accent)
            .disabled(isAnyReconstructionActive)
        }

        private func postProcessingStatusRow<Indicator: View>(
            title: String,
            @ViewBuilder indicator: () -> Indicator
        ) -> some View {
            HStack(spacing: 8) {
                indicator()
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(colors.chipSecondaryBackground, in: .capsule)
            .accessibilityLabel(title)
        }

        @ViewBuilder
        private var versionPostProcessingMethods: some View {
            if !hasSeparatedSpeakers {
                Button("Identify Speakers", systemImage: "person.2.wave.2", action: separateSpeakers)
            }
            #if canImport(FluidAudio)
                if isCohereLanguageSupported {
                    Button(action: requestCohereReconstruction) {
                        Label(
                            hasBuiltCohereCaptions ? "Rebuild with Cohere 2 Nano" : "Cohere 2 Nano",
                            systemImage: "waveform"
                        )
                    }
                }
            #endif
            if !hasIdentifiedSpeakers {
                geminiPostProcessingButton
            }
        }

        private var geminiPostProcessingButton: some View {
            Button {
                if storeManager.isPremium {
                    identifySpeakers()
                } else {
                    isSpeakerPaywallPresented = true
                }
            } label: {
                Label("Gemini", systemImage: "crown.fill")
            }
        }

        private func speakerProgressTitle(_ progress: RealtimeHistorySpeakerProgress) -> String {
            switch progress {
            case .preparingAudio:
                return String(localized: "Preparing audio")
            case .identifying:
                return String(localized: "Identifying speakers")
            case let .translating(completed, total):
                return String(localized: "Translating \(completed) of \(total)")
            }
        }

        private func separateSpeakers() {
            let source = visibleCaptionSource
            speakerProgress = .identifying
            reconstructionMessage = nil
            speakerTask = Task { @MainActor in
                defer {
                    speakerProgress = nil
                    speakerTask = nil
                }
                do {
                    let session = try await RealtimeHistorySpeakerSeparator.separate(currentSession)
                    try Task.checkCancellation()
                    currentSession = session
                    if speakerTurns(for: source).isEmpty {
                        reconstructionMessage = RealtimeHistorySpeakerIdentifierError.speechNotRecognized.localizedDescription
                        return
                    }
                    visibleCaptionSource = source
                    if selectedTrack?.recognitionModelID == speakerRealtimeHistoryModelID {
                        selectedTrackID = displayTracks.first { $0.recognitionModelID != speakerRealtimeHistoryModelID }?.id
                    }
                    trackDisplayMode = .single
                } catch is CancellationError {
                    return
                } catch {
                    historyDetailLogger.error(
                        "Speaker separation failed: \(String(describing: error), privacy: .public)"
                    )
                    reconstructionMessage = error.localizedDescription
                }
            }
        }

        private func identifySpeakers() {
            let source = visibleCaptionSource
            speakerProgress = .preparingAudio
            reconstructionMessage = nil
            speakerTask = Task { @MainActor in
                defer {
                    speakerProgress = nil
                    speakerTask = nil
                }
                do {
                    let track = try await RealtimeHistorySpeakerIdentifier.identify(
                        session: currentSession,
                        source: source
                    ) { progress in
                        speakerProgress = progress
                    }
                    try Task.checkCancellation()
                    currentSession = try TranslationHistoryService.shared.saveRealtimeTrack(
                        requestID: currentSession.requestID,
                        track: track
                    )
                    visibleCaptionSource = source
                    selectedTrackID = currentSession.tracks.first {
                        $0.audioSource == source &&
                            $0.recognitionModelID == speakerRealtimeHistoryModelID
                    }?.id
                    trackDisplayMode = .single
                } catch is CancellationError {
                    return
                } catch {
                    historyDetailLogger.error(
                        "Speaker identification failed: \(String(describing: error), privacy: .public)"
                    )
                    reconstructionMessage = error.localizedDescription
                }
            }
        }

        private func presentSpeakerRename(for speakerID: String) {
            renamingSpeakerID = speakerID
            speakerNameDraft = currentSession.speakerNames[speakerID] ?? ""
            isSpeakerRenamePresented = true
        }

        private func saveSpeakerName() {
            var names = currentSession.speakerNames
            names[renamingSpeakerID] = speakerNameDraft
            do {
                currentSession = try TranslationHistoryService.shared.updateRealtimeSpeakerNames(
                    requestID: currentSession.requestID,
                    names: names
                )
            } catch {
                reconstructionMessage = error.localizedDescription
            }
        }
    #endif

    #if os(macOS) && arch(arm64)
        private var hasBuiltCaptions: Bool {
            currentSession.tracks.contains {
                $0.audioSource == visibleCaptionSource &&
                    $0.recognitionModelID == mossRealtimeHistoryModelID
            }
        }

        @ViewBuilder
        private var mossUpgradeBanner: some View {
            if let reconstructionProgress {
                HStack(spacing: 6) {
                    progressView(reconstructionProgress)
                    Text(progressTitle(reconstructionProgress))
                        .font(.system(size: 12))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(colors.chipSecondaryBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .help(progressTitle(reconstructionProgress))
                .accessibilityLabel(progressTitle(reconstructionProgress))
            } else if !hasBuiltCaptions, hasPlayableAudioForVisibleSource {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Improve with MOSS")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.textPrimary)
                        Text("Create a more accurate transcript with speaker separation. Your realtime draft stays available.")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.textSecondary)
                    }

                    Spacer(minLength: 16)

                    Button(action: requestMOSSReconstruction) {
                        Label("Improve", systemImage: "text.magnifyingglass")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white)
                    .background(colors.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .padding(12)
                .background(colors.chipSecondaryBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }

        private var emptyCaptionPrompt: some View {
            Group {
                if reconstructionProgress == nil, hasPlayableAudioForVisibleSource {
                    Button(action: requestMOSSReconstruction) {
                        Label("Improve with MOSS", systemImage: "text.magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white)
                    .background(colors.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280)
        }

        @ViewBuilder
        private func progressView(_ progress: RealtimeHistoryMOSSProgress) -> some View {
            switch progress {
            case let .downloading(fraction):
                ProgressView(value: fraction)
                    .frame(width: 72)
            case .loadingModel, .preparingAudio, .transcribing:
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 72)
            case let .translating(completed, total, _):
                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                    .frame(width: 72)
            }
        }

        private func progressTitle(_ progress: RealtimeHistoryMOSSProgress) -> String {
            switch progress {
            case let .downloading(fraction):
                return String(localized: "Downloading \(Int((fraction * 100).rounded()))%")
            case .loadingModel:
                return String(localized: "Loading model")
            case .preparingAudio:
                return String(localized: "Preparing audio")
            case .transcribing:
                return String(localized: "Recognizing speech")
            case let .translating(completed, total, _):
                return String(localized: "Translating \(completed) of \(total)")
            }
        }

        private func requestMOSSReconstruction() {
            guard !isAnyReconstructionActive else { return }
            reconstructionMessage = nil
            let source = visibleCaptionSource
            Task { @MainActor in
                if await RealtimeHistoryMOSSReconstructor.shared.isModelCached() {
                    startMOSSReconstruction(source: source)
                } else {
                    pendingReconstructionSource = source
                    showMOSSDownloadConfirmation = true
                }
            }
        }

        private func startMOSSReconstruction(source: RealtimeHistoryAudioSource) {
            pendingReconstructionSource = nil
            reconstructionProgress = .downloading(fraction: 0)
            reconstructionMessage = nil
            reconstructionTask = Task { @MainActor in
                defer {
                    reconstructionProgress = nil
                    reconstructionTask = nil
                }
                do {
                    let track = try await RealtimeHistoryMOSSReconstructor.shared.reconstruct(
                        session: currentSession,
                        source: source
                    ) { progress in
                        reconstructionProgress = progress
                    }
                    try Task.checkCancellation()
                    currentSession = try TranslationHistoryService.shared.saveRealtimeTrack(
                        requestID: currentSession.requestID,
                        track: track
                    )
                    visibleCaptionSource = source
                    selectedTrackID = currentSession.tracks.first {
                        $0.audioSource == source &&
                            $0.recognitionModelID == mossRealtimeHistoryModelID
                    }?.id
                    trackDisplayMode = .single
                } catch is CancellationError {
                    return
                } catch {
                    historyDetailLogger.error(
                        "MOSS reconstruction failed: \(String(describing: error), privacy: .public)"
                    )
                    reconstructionMessage = error.localizedDescription
                }
            }
        }
    #endif

    @ViewBuilder
    private var captionContent: some View {
        #if os(macOS) && arch(arm64)
            if !reconstructionSegments.isEmpty {
                reconstructionTranscriptList
            } else if trackDisplayMode == .compare,
                      displayTracks.count > 1
            {
                compareTracks
            } else if selectedTrack?.segments.isEmpty != false {
                if reconstructionProgress == nil {
                    emptyCaptionPrompt
                }
            } else {
                transcriptList
            }
        #else
            if trackDisplayMode == .compare,
               displayTracks.count > 1
            {
                compareTracks
            } else if selectedTrack?.segments.isEmpty == false {
                transcriptList
            }
        #endif
    }

    #if os(macOS) && arch(arm64)
        private var reconstructionSegments: [RealtimeHistoryTrackSegment] {
            switch reconstructionProgress {
            case let .transcribing(segments), let .translating(_, _, segments):
                return segments
            case .downloading, .loadingModel, .preparingAudio, nil:
                return []
            }
        }

        private var reconstructionTranscriptList: some View {
            let previewTrack = RealtimeHistoryTrack(
                recognitionModelID: mossRealtimeHistoryModelID,
                recognitionModelDisplayName: RealtimeHistoryMOSSReconstructor.modelDisplayName,
                translationProviderID: ModelConfig.appleTranslateID,
                translationProviderDisplayName: ModelConfig.appleTranslate.displayName,
                segments: reconstructionSegments
            )
            let speakers = TrackSpeakers(previewTrack)
            return VStack(alignment: .leading, spacing: 10) {
                ForEach(reconstructionSegments) { segment in
                    RealtimeTranscriptRow(
                        segment: displaySegment(from: segment),
                        duration: segment.duration,
                        speakerID: segment.speakerID,
                        speakerName: speakerName(for: segment, track: previewTrack, speakers: speakers),
                        alignment: transcriptAlignment(for: segment, track: previewTrack, speakers: speakers),
                        isTwoSided: speakers.dominant != nil,
                        annotation: nil
                    )
                }
            }
        }

    #endif

    private var visibleTranscriptSegments: [RealtimeHistorySegment] {
        if !displayTracks.isEmpty {
            return selectedTrack?.segments.map(displaySegment(from:)) ?? currentSession.segments
        }
        return currentSession.delayedTranscriptSegments
            .filter { $0.source == visibleCaptionSource }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.offset < $1.offset }
            .map {
                RealtimeHistorySegment(
                    id: $0.id,
                    offset: $0.offset,
                    sourceText: $0.text,
                    translatedText: $0.translatedText
                )
            }
    }

    private var transcriptList: some View {
        let annotations = record.historyAnnotations
        return LazyVStack(alignment: .leading, spacing: 10) {
            if let selectedTrack {
                // Resolved once per playback tick instead of once per row.
                let activeSegmentID = selectedTrack.activeSegmentID(at: playbackTime)
                let speakers = TrackSpeakers(selectedTrack)
                #if os(iOS)
                    if speakers.ids.count == 1 {
                        Label("One Speaker", systemImage: "person")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(colors.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(colors.chipSecondaryBackground, in: .capsule)
                    }
                #endif
                ForEach(selectedTrack.segments) { segment in
                    transcriptRow(
                        segment,
                        track: selectedTrack,
                        activeSegmentID: activeSegmentID,
                        speakers: speakers,
                        annotation: annotations[segment.id.uuidString]
                    )
                    .id(segment.id)
                }
            } else {
                ForEach(visibleTranscriptSegments) { segment in
                    RealtimeTranscriptRow(
                        segment: segment,
                        annotation: annotations[segment.id.uuidString]
                    )
                }
            }
        }
    }

    private var compareTracks: some View {
        let annotations = record.historyAnnotations
        return ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(displayTracks) { track in
                    LazyVStack(alignment: .leading, spacing: 12) {
                        trackHeader(track)

                        let activeSegmentID = track.activeSegmentID(at: playbackTime)
                        let speakers = TrackSpeakers(track)
                        ForEach(track.segments) { segment in
                            transcriptRow(
                                segment,
                                track: track,
                                activeSegmentID: activeSegmentID,
                                speakers: speakers,
                                annotation: annotations[segment.id.uuidString]
                            )
                            .id(segment.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(width: 560, alignment: .topLeading)

                    if track.id != displayTracks.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func trackHeader(_ track: RealtimeHistoryTrack) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(versionTitle(for: track))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.textPrimary)
                .lineLimit(2)
                .help(track.title)

            CopyButton(text: copyText(for: track))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(colors.textSecondary)
                .buttonStyle(.plain)
                .disabled(!hasCopyableText(for: track))

            #if os(macOS)
                if track.segments.contains(where: { $0.speakerID != nil }) {
                    Button {
                        presentSpeakerEditor(for: track)
                    } label: {
                        Image(systemName: "person.2")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit Speaker Names")
                }
            #endif

            Spacer()
        }
    }

    private var displayTracks: [RealtimeHistoryTrack] {
        let turns = speakerTurns(for: visibleCaptionSource)
        return unlabeledTracks.map { $0.labelingSpeakers(with: turns) }
    }

    private func speakerTurns(for source: RealtimeHistoryAudioSource) -> [RealtimeHistorySpeakerTurn] {
        currentSession.speakerTimelines.first { $0.source == source }?.turns ?? []
    }

    private var unlabeledTracks: [RealtimeHistoryTrack] {
        let storedTracks = currentSession.tracks.filter {
            ($0.audioSource ?? primaryCaptionSource) == visibleCaptionSource
        }
        if visibleCaptionSource == primaryCaptionSource {
            if !storedTracks.isEmpty {
                return storedTracks
            }
            return [primaryFallbackTrack]
        }

        let sourceSegments = currentSession.delayedTranscriptSegments
            .filter { $0.source == visibleCaptionSource }
            .sorted { $0.offset < $1.offset }
        guard !sourceSegments.isEmpty else { return storedTracks }
        let fallback = RealtimeHistoryTrack(
            id: currentSession.requestID,
            audioSource: visibleCaptionSource,
            recognitionModelID: currentSession.transcriptionModel(for: visibleCaptionSource)?.modelID ??
                RecognitionModelDescriptor.appleSpeech.id,
            recognitionModelDisplayName: currentSession.transcriptionModel(for: visibleCaptionSource)?.modelDisplayName ??
                RecognitionModelDescriptor.appleSpeech.title,
            translationProviderID: currentSession.modelID,
            translationProviderDisplayName: currentSession.modelDisplayName,
            segments: sourceSegments.map {
                RealtimeHistoryTrackSegment(
                    id: $0.id,
                    offset: $0.offset,
                    duration: $0.duration,
                    sourceText: $0.text,
                    translatedText: $0.translatedText,
                    relation: $0.translatedText.isEmpty ? .sourceOnly : .paired
                )
            }
        )
        return [fallback] + storedTracks
    }

    private var primaryFallbackTrack: RealtimeHistoryTrack {
        RealtimeHistoryTrack(
            id: currentSession.primaryTrackID ?? currentSession.requestID,
            audioSource: primaryCaptionSource,
            recognitionModelID: currentSession.transcriptionModels.first?.modelID ??
                RecognitionModelDescriptor.appleSpeech.id,
            recognitionModelDisplayName: currentSession.transcriptionModels.first?.modelDisplayName ??
                RecognitionModelDescriptor.appleSpeech.title,
            translationProviderID: currentSession.modelID,
            translationProviderDisplayName: currentSession.modelDisplayName,
            segments: currentSession.segments.map {
                RealtimeHistoryTrackSegment(
                    id: $0.id,
                    offset: $0.offset,
                    sourceText: $0.sourceText,
                    translatedText: $0.translatedText,
                    relation: .paired
                )
            }
        )
    }

    private var selectedTrack: RealtimeHistoryTrack? {
        if let selectedTrackID,
           let track = displayTracks.first(where: { $0.id == selectedTrackID })
        {
            return track
        }
        return displayTracks.first(where: { $0.id == preferredTrackID }) ?? displayTracks.first
    }

    private var preferredTrackID: UUID? {
        Self.preferredTrackID(in: currentSession, source: visibleCaptionSource)
    }

    private static func preferredTrackID(
        in session: RealtimeHistorySession,
        source: RealtimeHistoryAudioSource
    ) -> UUID? {
        let tracks = session.tracks.filter {
            ($0.audioSource ?? session.primaryAudioSource) == source
        }
        return tracks.first(where: { $0.recognitionModelID == speakerRealtimeHistoryModelID })?.id
            ?? tracks.first(where: { $0.recognitionModelID == mossRealtimeHistoryModelID })?.id
            ?? tracks.first(where: { $0.recognitionModelID == cohereRealtimeHistoryModelID })?.id
            ?? tracks.first(where: { $0.id == session.primaryTrackID })?.id
            ?? tracks.first?.id
    }

    private var selectedVersionTitle: String {
        selectedTrack.map(versionTitle(for:)) ?? String(localized: "Transcript")
    }

    private var selectedVersionIcon: String {
        if trackDisplayMode == .compare {
            return "rectangle.split.2x1"
        }
        return selectedTrack.map(versionIcon(for:)) ?? "doc.text"
    }

    private func versionTitle(for track: RealtimeHistoryTrack) -> String {
        if track.recognitionModelID == speakerRealtimeHistoryModelID {
            return String(localized: "Speakers")
        }
        if track.recognitionModelID == mossRealtimeHistoryModelID {
            return String(localized: "MOSS Optimized")
        }
        if track.recognitionModelID == cohereRealtimeHistoryModelID {
            return String(localized: "Cohere 2 Nano")
        }
        let realtimeTracks = displayTracks.filter {
            $0.recognitionModelID != speakerRealtimeHistoryModelID &&
                $0.recognitionModelID != mossRealtimeHistoryModelID &&
                $0.recognitionModelID != cohereRealtimeHistoryModelID
        }
        if realtimeTracks.count > 1 {
            return String(localized: "Realtime Draft · \(track.recognitionModelDisplayName)")
        }
        return String(localized: "Realtime Draft")
    }

    private func versionIcon(for track: RealtimeHistoryTrack) -> String {
        if track.recognitionModelID == speakerRealtimeHistoryModelID {
            return "person.2"
        }
        let isOptimized = track.recognitionModelID == mossRealtimeHistoryModelID ||
            track.recognitionModelID == cohereRealtimeHistoryModelID
        return isOptimized ? "sparkles" : "waveform"
    }

    private func hasCopyableText(for track: RealtimeHistoryTrack) -> Bool {
        track.segments.contains {
            !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !$0.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func copyText(for track: RealtimeHistoryTrack) -> String {
        let hasTranslation = track.segments.contains {
            !$0.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return track.segments.compactMap { segment in
            let source = segment.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = segment.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty || !translation.isEmpty else { return nil }
            if hasTranslation {
                return ["[\(segment.offsetLabel)]", source, translation]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            }
            return "[\(segment.offsetLabel)] \(source)"
        }
        .joined(separator: hasTranslation ? "\n\n" : "\n")
    }

    private func displaySegment(from segment: RealtimeHistoryTrackSegment) -> RealtimeHistorySegment {
        RealtimeHistorySegment(
            id: segment.id,
            offset: segment.offset,
            sourceText: segment.sourceText,
            translatedText: segment.translatedText
        )
    }

    private func transcriptRow(
        _ segment: RealtimeHistoryTrackSegment,
        track: RealtimeHistoryTrack,
        activeSegmentID: UUID?,
        speakers: TrackSpeakers,
        annotation: String?
    ) -> some View {
        let isActive = activeSegmentID == segment.id
        let spokenWords = isActive ? spokenWords(for: segment, in: track) : nil
        let onSeek: ((TimeInterval) -> Void)? = { time in
            playbackTime = time
        }
        #if os(macOS)
            let onRenameSpeaker = segment.speakerID.map { speakerID in
                { presentSpeakerEditor(for: speakerID, track: track) }
            }
        #else
            let onRenameSpeaker: (() -> Void)? = nil
        #endif
        return RealtimeTranscriptRow(
            segment: displaySegment(from: segment),
            duration: segment.duration,
            speakerID: segment.speakerID,
            speakerName: speakerName(for: segment, track: track, speakers: speakers),
            alignment: transcriptAlignment(for: segment, track: track, speakers: speakers),
            isTwoSided: speakers.dominant != nil,
            isActive: isActive,
            spokenWords: spokenWords,
            // Only the active row reads the clock; the rest stay unchanged between ticks.
            playbackTime: isActive ? playbackTime : 0,
            annotation: annotation,
            onSeek: onSeek,
            onRenameSpeaker: onRenameSpeaker
        )
    }

    private func spokenWords(
        for segment: RealtimeHistoryTrackSegment,
        in track: RealtimeHistoryTrack
    ) -> RealtimeHistorySpokenWords {
        RealtimeHistorySpokenWords(
            text: segment.sourceText,
            offset: segment.offset,
            recordedDuration: segment.duration,
            nextOffset: track.segments.lazy.map(\.offset).filter { $0 > segment.offset }.min()
        )
    }

    private func transcriptAlignment(
        for segment: RealtimeHistoryTrackSegment,
        track: RealtimeHistoryTrack,
        speakers: TrackSpeakers
    ) -> RealtimeTranscriptRow.Alignment {
        guard let rawSpeakerID = segment.speakerID,
              let dominantSpeakers = speakers.dominant
        else {
            return .leading
        }
        let speakerID = track.conversationSpeakerID(for: rawSpeakerID)
        return speakerID == dominantSpeakers[1] ? .trailing : .leading
    }

    private func speakerName(
        for segment: RealtimeHistoryTrackSegment,
        track: RealtimeHistoryTrack,
        speakers: TrackSpeakers
    ) -> String? {
        guard let rawSpeakerID = segment.speakerID else { return nil }
        let groupedSpeakerID = track.conversationSpeakerID(for: rawSpeakerID)
        #if os(iOS)
            // Sides already tell two people apart, so only a name the user gave adds anything.
            if speakers.ids.count == 1 {
                return nil
            }
            if speakers.dominant?.contains(groupedSpeakerID) == true {
                return currentSession.speakerNames[groupedSpeakerID]
            }
        #endif
        return currentSession.speakerNames[rawSpeakerID] ?? speakerName(for: groupedSpeakerID, speakers: speakers)
    }

    private func speakerName(for speakerID: String, speakers: TrackSpeakers) -> String? {
        currentSession.speakerNames[speakerID] ?? speakers.defaultNames[speakerID]
    }

    /// Speaker grouping is O(segments), so it is resolved once per track per render
    /// rather than once per row on every playback tick.
    struct TrackSpeakers {
        /// In order of first appearance.
        let ids: [String]
        /// The second one's lines are aligned to the trailing edge.
        let dominant: [String]?
        let defaultNames: [String: String]

        init(_ track: RealtimeHistoryTrack) {
            let ids = track.segments.compactMap(\.speakerID).map(track.conversationSpeakerID(for:))
                .reduce(into: [String]()) { ids, id in
                    if !ids.contains(id) {
                        ids.append(id)
                    }
                }
            self.ids = ids
            #if os(iOS)
                let dominant = track.dominantConversationSpeakerIDs(minimumShare: 0.9).map { ids.filter($0.contains) }
            #else
                let dominant = track.dominantConversationSpeakerIDs
            #endif
            self.dominant = dominant
            defaultNames = RealtimeHistoryDetailContent.defaultSpeakerNames(for: track, ids: ids, dominant: dominant)
        }
    }

    private static func defaultSpeakerNames(
        for track: RealtimeHistoryTrack,
        ids: [String],
        dominant: [String]?
    ) -> [String: String] {
        let orderedSpeakerIDs: [String]
        // Speakers found on this device are numbered from L1.
        if track.recognitionModelID == speakerRealtimeHistoryModelID || ids.allSatisfy({ $0.hasPrefix("L") }) {
            orderedSpeakerIDs = ids
        } else if let dominant {
            orderedSpeakerIDs = dominant
        } else {
            guard track.recognitionModelID == mossRealtimeHistoryModelID else { return [:] }
            var durationBySpeaker: [String: TimeInterval] = [:]
            for segment in track.segments {
                guard let speakerID = segment.speakerID else { continue }
                let groupedSpeakerID = track.conversationSpeakerID(for: speakerID)
                durationBySpeaker[groupedSpeakerID, default: 0] += max(segment.duration, 0)
            }
            orderedSpeakerIDs = durationBySpeaker.sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }.map(\.key)
        }
        var names: [String: String] = [:]
        for (index, speakerID) in orderedSpeakerIDs.enumerated() {
            names[speakerID] = defaultSpeakerName(for: index)
        }
        return names
    }

    private static func defaultSpeakerName(for index: Int) -> String {
        var index = index
        var letters = ""
        repeat {
            letters = String(UnicodeScalar(65 + index % 26)!) + letters
            index = index / 26 - 1
        } while index >= 0
        return String(localized: "Person \(letters)")
    }

    #if os(macOS)
        private var speakerIDs: [String] {
            let track = displayTracks.first { $0.id == speakerEditorTrackID }
            return Array(Set(track?.segments.compactMap(\.speakerID) ?? [])).sorted()
        }

        private func presentSpeakerEditor(for track: RealtimeHistoryTrack) {
            speakerNameDrafts = currentSession.speakerNames
            speakerEditorTrackID = track.id
            pendingSpeakerFocusID = nil
            isSpeakerEditorPresented = true
        }

        private func presentSpeakerEditor(
            for speakerID: String,
            track: RealtimeHistoryTrack?
        ) {
            historyDetailLogger.debug(
                """
                Speaker rename tapped \
                id=\(speakerID, privacy: .public) \
                name=\(currentSession.speakerNames[speakerID] ?? "-", privacy: .public)
                """
            )
            speakerNameDrafts = currentSession.speakerNames
            speakerEditorTrackID = track?.id
            pendingSpeakerFocusID = speakerID
            isSpeakerEditorPresented = true
        }

        private var speakerEditor: some View {
            SpeakerNameEditor(
                speakerIDs: speakerIDs,
                names: $speakerNameDrafts,
                initialFocusID: pendingSpeakerFocusID,
                onCancel: {
                    isSpeakerEditorPresented = false
                },
                onSave: {
                    do {
                        currentSession = try TranslationHistoryService.shared.updateRealtimeSpeakerNames(
                            requestID: currentSession.requestID,
                            names: speakerNameDrafts
                        )
                        isSpeakerEditorPresented = false
                    } catch {
                        reconstructionMessage = error.localizedDescription
                    }
                }
            )
            .onDisappear {
                speakerEditorTrackID = nil
                pendingSpeakerFocusID = nil
            }
        }
    #endif
}

#if os(macOS)
    private struct SpeakerNameEditor: View {
        let speakerIDs: [String]
        @Binding var names: [String: String]
        let initialFocusID: String?
        let onCancel: () -> Void
        let onSave: () -> Void

        @Environment(\.colorScheme) private var colorScheme
        @FocusState private var focusedSpeakerID: String?

        @ThemeColors private var colors: AppColorPalette

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text("Speaker Names")
                    .font(.system(size: 17, weight: .semibold))

                ForEach(speakerIDs, id: \.self) { speakerID in
                    HStack {
                        Text("Speaker \(speakerID)")
                            .foregroundStyle(colors.textSecondary)
                            .frame(width: 100, alignment: .leading)
                        TextField(
                            "Name",
                            text: Binding(
                                get: { names[speakerID] ?? "" },
                                set: { names[speakerID] = $0 }
                            )
                        )
                        .focused($focusedSpeakerID, equals: speakerID)
                    }
                }

                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel, action: onCancel)
                    Button("Save", action: onSave)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380)
            .task {
                historyDetailLogger.debug(
                    "Speaker editor appeared target=\(initialFocusID ?? "nil", privacy: .public)"
                )
                try? await Task.sleep(for: .milliseconds(100))
                focusedSpeakerID = initialFocusID
                historyDetailLogger.debug(
                    "Speaker focus requested id=\(focusedSpeakerID ?? "nil", privacy: .public)"
                )
            }
            .onChange(of: focusedSpeakerID) { _, speakerID in
                historyDetailLogger.debug(
                    "Speaker focus changed id=\(speakerID ?? "nil", privacy: .public)"
                )
            }
            .onDisappear {
                historyDetailLogger.debug(
                    """
                    Speaker editor disappeared \
                    target=\(initialFocusID ?? "nil", privacy: .public) \
                    focus=\(focusedSpeakerID ?? "nil", privacy: .public)
                    """
                )
            }
        }
    }
#endif

private struct RealtimeTranscriptRow: View {
    enum Alignment {
        case leading
        case trailing
    }

    let segment: RealtimeHistorySegment
    let duration: TimeInterval
    let speakerID: String?
    let speakerName: String?
    let alignment: Alignment
    let isTwoSided: Bool
    let isActive: Bool
    let spokenWords: RealtimeHistorySpokenWords?
    let playbackTime: TimeInterval
    let annotation: String?
    let onSeek: ((TimeInterval) -> Void)?
    let onRenameSpeaker: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private static let seekScheme = "tlingo-seek"

    init(
        segment: RealtimeHistorySegment,
        duration: TimeInterval = 0,
        speakerID: String? = nil,
        speakerName: String? = nil,
        alignment: Alignment = .leading,
        isTwoSided: Bool = false,
        isActive: Bool = false,
        spokenWords: RealtimeHistorySpokenWords? = nil,
        playbackTime: TimeInterval = 0,
        annotation: String?,
        onSeek: ((TimeInterval) -> Void)? = nil,
        onRenameSpeaker: (() -> Void)? = nil
    ) {
        self.segment = segment
        self.duration = duration
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.alignment = alignment
        self.isTwoSided = isTwoSided
        self.isActive = isActive
        self.spokenWords = spokenWords
        self.playbackTime = playbackTime
        self.annotation = annotation
        self.onSeek = onSeek
        self.onRenameSpeaker = onRenameSpeaker
    }

    @ThemeColors private var colors: AppColorPalette

    /// Diarized conversations keep chat bubbles on the Mac; everything else reads as a timestamped list.
    private var isBubble: Bool {
        #if os(iOS)
            false
        #else
            speakerID != nil
        #endif
    }

    private var hasTranslation: Bool {
        !segment.translatedText.isEmpty
    }

    var body: some View {
        HStack(alignment: .top, spacing: isBubble ? 12 : 6) {
            if alignment == .trailing {
                Spacer(minLength: isBubble ? 120 : 0)
            } else {
                timestampButton
            }

            rowContent

            if alignment == .leading {
                Spacer(minLength: 0)
            } else {
                timestampButton
            }
        }
        // Keeps each side's text clear of the other side's timestamp column.
        .padding(alignment == .trailing ? .leading : .trailing, isTwoSided && !isBubble ? 42 : 0)
    }

    private var isTextTrailing: Bool {
        alignment == .trailing && !isBubble
    }

    private func textAlignment(for text: String) -> TextAlignment {
        isTextTrailing != BidiText.isRTLText(text) ? .trailing : .leading
    }

    private var rowContent: some View {
        VStack(alignment: isTextTrailing ? .trailing : .leading, spacing: 5) {
            if !isBubble, let speakerName {
                Text(speakerName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isActive ? colors.accent : colors.textSecondary)
            }
            sourceText
            if hasTranslation, isTextTrailing {
                // The Markdown view always fills its width from the leading edge.
                Text(segment.translatedText)
                    .font(.system(size: 15))
                    .foregroundStyle(colors.textPrimary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(textAlignment(for: segment.translatedText))
                    .contentDirectionAware(segment.translatedText)
            } else if hasTranslation {
                HistoryMarkdownText(
                    text: segment.translatedText,
                    font: .system(size: 15, weight: .medium),
                    foregroundColor: colors.textPrimary
                )
            }
            if let annotation {
                Rectangle()
                    .fill(colors.divider.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .padding(.vertical, 5)
                HistoryMarkdownText(
                    text: annotation,
                    font: .system(size: 12),
                    foregroundColor: colors.textSecondary,
                    emphasizesStructure: true
                )
            }
        }
        .padding(.horizontal, isBubble ? 14 : 10)
        .padding(.vertical, isBubble ? 13 : 8)
        .frame(maxWidth: isBubble ? 760 : .infinity, alignment: isTextTrailing ? .trailing : .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowFill)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            // The active row's words are seek links; a row tap would override their time.
            guard !isActive else { return }
            onSeek?(segment.offset)
        }
        .onHover { isHovered = $0 }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == Self.seekScheme, let time = TimeInterval(url.host() ?? "") else {
                return .systemAction
            }
            onSeek?(time)
            return .handled
        })
    }

    private var rowFill: Color {
        if isBubble {
            return isActive ? colors.accent.opacity(0.08) : colors.cardBackground
        }
        return isHovered && !isActive && onSeek != nil ? colors.textSecondary.opacity(0.07) : .clear
    }

    /// Spoken text; while playing, the word under the playhead takes the accent color.
    private var sourceText: some View {
        Text(highlightedSource)
            .font(.system(size: hasTranslation ? 13 : 15))
            .foregroundStyle(hasTranslation && !isActive ? colors.textSecondary : colors.textPrimary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(textAlignment(for: segment.sourceText))
            .contentDirectionAware(segment.sourceText)
    }

    private var highlightedSource: AttributedString {
        let text = segment.sourceText
        var attributed = AttributedString(text)
        guard isActive, let spokenWords else { return attributed }

        let activeIndex = spokenWords.wordIndex(at: playbackTime)
        for (index, word) in spokenWords.words.enumerated() {
            guard let range = Range(word.range, in: attributed) else { continue }
            if onSeek != nil {
                attributed[range].link = URL(string: "\(Self.seekScheme)://\(word.startTime)")
            }
            // Links default to the tint color; keep unspoken words in the row's text color.
            attributed[range].foregroundColor = index == activeIndex ? colors.accent : colors.textPrimary
            if index == activeIndex {
                attributed[range].underlineStyle = .single
            }
        }
        return attributed
    }

    private var timestampButton: some View {
        Button {
            if let onRenameSpeaker {
                onRenameSpeaker()
            } else {
                onSeek?(segment.offset)
            }
        } label: {
            sideLabelText
        }
        .buttonStyle(.plain)
        .disabled(onRenameSpeaker == nil && onSeek == nil)
        .accessibilityLabel(onRenameSpeaker == nil ? "Seek" : "Rename Speaker")
    }

    private var sideLabelText: some View {
        Text(sideLabel)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(isActive ? colors.accent : colors.textSecondary.opacity(isBubble ? 1 : 0.8))
            .frame(
                width: isBubble ? 82 : 42,
                alignment: alignment == .trailing ? .leading : .trailing
            )
            .padding(.top, isBubble ? 15 : 10)
    }

    private var sideLabel: String {
        guard isBubble, let speakerID else { return segment.offsetLabel }
        if let speakerName {
            return speakerName
        }
        return speakerID.hasPrefix("S") ? "SP\(speakerID.dropFirst())" : speakerID
    }
}
