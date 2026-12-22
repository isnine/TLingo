//
//  ProviderResultCardView.swift
//  ShareCore
//
//  Shared provider result card component used by HomeView, MenuBarPopoverView, and ExtensionCompactView
//

import SwiftStreamingMarkdown
import SwiftUI

// MARK: - Provider Result Card View

/// A reusable card component for displaying provider execution results
public struct ProviderResultCardView: View {
    let run: HomeViewModel.ModelRunViewState
    let showModelName: Bool
    let viewModel: HomeViewModel
    let onCopy: (String) -> Void
    let onReplace: ((String) -> Void)?
    let onChat: (() -> Void)?
    let onSuggestedAction: ((String) -> Void)?
    let onInspectRequest: (() -> Void)?
    let usesCompactSnapshotMetrics: Bool

    @ThemeColors private var colors: AppColorPalette

    public init(
        run: HomeViewModel.ModelRunViewState,
        showModelName: Bool,
        viewModel: HomeViewModel,
        onCopy: @escaping (String) -> Void,
        onReplace: ((String) -> Void)? = nil,
        onChat: (() -> Void)? = nil,
        onSuggestedAction: ((String) -> Void)? = nil,
        onInspectRequest: (() -> Void)? = nil,
        usesCompactSnapshotMetrics: Bool = false
    ) {
        self.run = run
        self.showModelName = showModelName
        self.viewModel = viewModel
        self.onCopy = onCopy
        self.onReplace = onReplace
        self.onChat = onChat
        self.onSuggestedAction = onSuggestedAction
        self.onInspectRequest = onInspectRequest
        self.usesCompactSnapshotMetrics = usesCompactSnapshotMetrics
    }

    public var body: some View {
        let hasDiff = viewModel.hasDiff(for: run.id)
        let isShowingDiff = viewModel.isDiffShown(for: run.id)
        let isSpeaking = viewModel.isSpeaking(runID: run.id)
        let offersLanguageDownload = run.id == ModelConfig.appleTranslateID && viewModel.appleTranslateNeedsLanguageDownload
        let copyText: String = {
            if case let .success(result) = run.status {
                return result.copyText
            }
            return ""
        }()

        VStack(alignment: .leading, spacing: usesCompactSnapshotMetrics ? 5 : 10) {
            ResultContentView(
                run: run,
                hasDiff: hasDiff,
                isShowingDiff: isShowingDiff,
                onToggleDiff: { viewModel.toggleDiffDisplay(for: run.id) },
                isSpeaking: isSpeaking,
                onSpeak: { viewModel.speakResult(copyText, runID: run.id) },
                onStopSpeaking: { viewModel.stopSpeaking() },
                onCopy: onCopy,
                onReplace: onReplace,
                onChat: onChat,
                onSuggestedAction: onSuggestedAction,
                onInspectRequest: onInspectRequest
            )
            ResultBottomInfoBar(
                run: run,
                showModelName: showModelName,
                hasDiff: hasDiff,
                isShowingDiff: isShowingDiff,
                onToggleDiff: { viewModel.toggleDiffDisplay(for: run.id) },
                isSpeaking: isSpeaking,
                onSpeak: { viewModel.speakResult(copyText, runID: run.id) },
                onStopSpeaking: { viewModel.stopSpeaking() },
                onRetry: {
                    if offersLanguageDownload {
                        viewModel.downloadAppleTranslateLanguage(runID: run.id)
                    } else {
                        viewModel.retryRun(runID: run.id)
                    }
                },
                onCopy: onCopy,
                onReplace: onReplace,
                onChat: onChat,
                offersLanguageDownload: offersLanguageDownload
            )
        }
        .padding(usesCompactSnapshotMetrics ? TLingoSpacing.xs : TLingoSpacing.md)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: TLingoRadius.medium, style: .continuous)
        return shape
            .fill(colors.cardBackground)
            .overlay(shape.stroke(colors.divider, lineWidth: 1))
    }
}

// MARK: - Result Content View

/// Displays the main content of a provider result based on its status
struct ResultContentView: View {
    @ObservedObject private var fontLibrary = ResultFontLibrary.shared
    @State private var showingErrorDetails = false

    let run: HomeViewModel.ModelRunViewState
    let hasDiff: Bool
    let isShowingDiff: Bool
    let onToggleDiff: () -> Void
    let isSpeaking: Bool
    let onSpeak: () -> Void
    let onStopSpeaking: () -> Void
    let onCopy: (String) -> Void
    let onReplace: ((String) -> Void)?
    let onChat: (() -> Void)?
    let onSuggestedAction: ((String) -> Void)?
    let onInspectRequest: (() -> Void)?

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        switch run.status {
        case .idle, .running:
            SkeletonPlaceholder()

        case let .streaming(text, _):
            if text.isEmpty {
                SkeletonPlaceholder()
            } else {
                StreamedMarkdownView(
                    source: run.markdownStreamSource,
                    config: MarkdownTypography.renderConfig(
                        preset: .compact,
                        textColor: colors.textPrimary,
                        secondaryTextColor: colors.textSecondary,
                        accentColor: colors.accent,
                        animatesText: false,
                        readingStyle: fontLibrary.style
                    )
                )
                .id(fontLibrary.style)
                .contentDirectionAware(text)
            }

        case let .streamingSentencePairs(pairs, _):
            if pairs.isEmpty {
                SkeletonPlaceholder()
            } else {
                SentencePairsView(pairs: pairs)
            }

        case let .success(result):
            successContent(result)
            if run.model.isCloudModel, !SnapshotLaunchArguments.isSnapshotMode(), let onInspectRequest {
                Button("Request Detail", systemImage: "ladybug", action: onInspectRequest)
                    .font(.caption)
                    .accessibilityIdentifier("result_network_debug")
            }

        case let .failure(message, _, responseBody, isUnsupported):
            failureContent(message: message, responseBody: responseBody, isUnsupported: isUnsupported)
        }
    }

    private func failureContent(message: String, responseBody: String?, isUnsupported: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(isUnsupported ? String(localized: "Not Supported") : String(localized: "Request Failed"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isUnsupported ? colors.textSecondary : colors.error)

                if let onInspectRequest {
                    errorIconButton("Request Detail", action: onInspectRequest)
                } else if let responseBody {
                    errorIconButton("Error Details") {
                        showingErrorDetails.toggle()
                    }
                    #if os(macOS)
                    .popover(isPresented: $showingErrorDetails) {
                        ErrorDetailsPopover(responseBody: responseBody)
                    }
                    #else
                    .sheet(isPresented: $showingErrorDetails) {
                        ErrorDetailsSheet(responseBody: responseBody)
                    }
                    #endif
                }
            }
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(colors.textSecondary)
                .textSelection(.enabled)
        }
    }

    private func errorIconButton(_ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(colors.error)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func successContent(_ result: HomeViewModel.ModelRunViewState.SuccessResult) -> some View {
        let supplementalTexts = result.supplementalTexts
        let sentencePairs = result.sentencePairs
        return VStack(alignment: .leading, spacing: 10) {
            if !sentencePairs.isEmpty {
                SentencePairsView(pairs: sentencePairs)
            } else if let diff = result.diff, isShowingDiff {
                StyledDiffView(diff: diff)
            } else {
                let mainText = !supplementalTexts.isEmpty ? result.copyText : result.text
                CompactMarkdownContent(text: mainText, timingTrace: run.timingTrace)
            }

            // Suggested action chips
            if !result.suggestedActions.isEmpty, let onSuggestedAction {
                SuggestedActionChips(actions: result.suggestedActions, onTap: onSuggestedAction)
            }

            // Action buttons above divider (only when supplementalTexts exist)
            if sentencePairs.isEmpty && !supplementalTexts.isEmpty {
                HStack(spacing: 10) {
                    Spacer()
                    ResultActionButtons(
                        copyText: result.copyText,
                        hasDiff: hasDiff,
                        isShowingDiff: isShowingDiff,
                        onToggleDiff: onToggleDiff,
                        isSpeaking: isSpeaking,
                        onSpeak: onSpeak,
                        onStopSpeaking: onStopSpeaking,
                        onCopy: onCopy,
                        onReplace: onReplace,
                        onChat: onChat
                    )
                }
            }

            if !supplementalTexts.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(supplementalTexts.enumerated()), id: \.offset) { entry in
                        CompactMarkdownContent(text: entry.element, timingTrace: run.timingTrace)
                    }
                }
            }
        }
    }
}

// MARK: - Result Bottom Info Bar

/// Displays status information and action buttons at the bottom of a result card
struct ResultBottomInfoBar: View {
    let run: HomeViewModel.ModelRunViewState
    let showModelName: Bool
    let hasDiff: Bool
    let isShowingDiff: Bool
    let onToggleDiff: () -> Void
    let isSpeaking: Bool
    let onSpeak: () -> Void
    let onStopSpeaking: () -> Void
    let onRetry: () -> Void
    let onCopy: (String) -> Void
    let onReplace: ((String) -> Void)?
    let onChat: (() -> Void)?
    /// Shows Download instead of Retry when Apple Translate is missing its language pack.
    var offersLanguageDownload = false

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        switch run.status {
        case .idle, .running:
            progressBar(start: nil)

        case let .streaming(_, start), let .streamingSentencePairs(_, start):
            progressBar(start: start)

        case let .success(result):
            statusBar {
                // Action buttons (only for plain text mode without supplementalTexts)
                if result.sentencePairs.isEmpty && result.supplementalTexts.isEmpty {
                    ResultActionButtons(
                        copyText: result.copyText,
                        hasDiff: hasDiff,
                        isShowingDiff: isShowingDiff,
                        onToggleDiff: onToggleDiff,
                        isSpeaking: isSpeaking,
                        onSpeak: onSpeak,
                        onStopSpeaking: onStopSpeaking,
                        onCopy: onCopy,
                        onReplace: onReplace,
                        onChat: onChat
                    )
                }
            }

        case .failure:
            let isUnsupported = run.status.isUnsupported
            statusBar(
                failureIcon: isUnsupported ? "nosign" : "exclamationmark.triangle.fill",
                iconColor: isUnsupported ? colors.textSecondary : colors.error
            ) {
                if !isUnsupported {
                    Button(action: onRetry) {
                        Group {
                            if offersLanguageDownload {
                                Label("Download", systemImage: "arrow.down.circle")
                            } else {
                                Label("Retry", systemImage: "arrow.clockwise")
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func progressBar(start: Date?) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .tint(colors.accent)
            if showModelName {
                Text(run.modelDisplayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colors.textSecondary)
            }
            AnimatedEllipsis()
                .font(.system(size: 12))
                .foregroundStyle(colors.textSecondary)
            Spacer()
            if let start {
                LiveTimer(start: start)
            }
        }
    }

    private func statusBar(
        failureIcon: String? = nil,
        iconColor: Color = .clear,
        @ViewBuilder trailing: () -> some View
    ) -> some View {
        HStack(spacing: 10) {
            if let failureIcon {
                Image(systemName: failureIcon)
                    .foregroundStyle(iconColor)
                    .font(.system(size: 13))

                if let duration = run.durationText {
                    caption(duration)
                        .fixedSize()
                }
            }

            if showModelName {
                caption(run.modelDisplayName)
            }

            if let evaluation = run.evaluation, evaluation.isRecommended {
                RecommendedResultBadge(evaluation: evaluation)
            }

            Spacer()

            trailing()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(colors.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

// MARK: - Result Action Buttons

/// A group of action buttons for result cards (diff toggle, speak, copy, replace).
/// Only the main one is tinted: Replace, or Copy where the host app does not allow replacing.
struct ResultActionButtons: View {
    let copyText: String
    let hasDiff: Bool
    let isShowingDiff: Bool
    let onToggleDiff: () -> Void
    let isSpeaking: Bool
    let onSpeak: () -> Void
    let onStopSpeaking: () -> Void
    let onCopy: (String) -> Void
    let onReplace: ((String) -> Void)?
    let onChat: (() -> Void)?

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        if hasDiff {
            iconButton(isShowingDiff ? "eye.slash" : "eye", action: onToggleDiff)
                .help(isShowingDiff ? "Hide changes" : "Show changes")
        }
        iconButton(
            isSpeaking ? "stop.fill" : "speaker.wave.2.fill",
            color: isSpeaking ? colors.error : colors.textSecondary,
            action: isSpeaking ? onStopSpeaking : onSpeak
        )
        .help(isSpeaking ? "Stop speaking" : "Speak text")
        CopyButton(text: copyText, action: onCopy)
            .font(.system(size: 13))
            .foregroundStyle(onReplace == nil ? colors.accent : colors.textSecondary)
            .buttonStyle(.plain)
        if let onReplace {
            Button {
                PasteboardHelper.copy(copyText)
                onReplace(copyText)
            } label: {
                Text("Replace")
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(colors.accent)
        }
        if let onChat {
            iconButton("text.bubble", action: onChat)
                .help("Continue conversation")
        }
    }

    private func iconButton(_ systemImage: String, color: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundStyle(color ?? colors.textSecondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Atomic Button Components

/// Interactive thumbs-up mark highlighting the top-ranked translation result with an explanation popover.
public struct RecommendedResultBadge: View {
    @ThemeColors private var colors: AppColorPalette
    @State private var isPresented = false
    private let evaluation: ModelRunEvaluation
    private let iconSize: CGFloat

    public init(evaluation: ModelRunEvaluation, iconSize: CGFloat = 12) {
        self.evaluation = evaluation
        self.iconSize = iconSize
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "hand.thumbsup.fill")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(colors.accent)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-6)
        .fixedSize()
        .accessibilityLabel(Text("Best Result"))
        .accessibilityIdentifier("home_recommended_badge")
        .popover(isPresented: $isPresented) {
            RecommendedResultPopoverContent(evaluation: evaluation)
                .presentationCompactAdaptation(.popover)
        }
        #if os(macOS)
        .help(Text("Best Result"))
        #endif
    }
}

private struct RecommendedResultPopoverContent: View {
    @ThemeColors private var colors: AppColorPalette
    let evaluation: ModelRunEvaluation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.thumbsup.fill")
                        .font(.subheadline)
                        .foregroundStyle(colors.accent)
                        .accessibilityHidden(true)
                    Text("Best Result")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                summaryText
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                scoreRow(title: "Accuracy", value: evaluation.accuracy)
                scoreRow(title: "Naturalness", value: evaluation.naturalness)
            }
        }
        .frame(width: 240, alignment: .leading)
        .padding(TLingoSpacing.md)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var summaryText: some View {
        if evaluation.comparedCount >= 2 {
            if evaluation.hasClearLead {
                Text("Clear top pick among \(evaluation.comparedCount) models.")
            } else {
                Text("Top pick among \(evaluation.comparedCount) models.")
            }
        } else {
            Text("Top pick for accuracy and naturalness.")
        }
    }

    private func scoreRow(title: LocalizedStringKey, value: Double) -> some View {
        let clamped = min(max(value, 0), 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(clamped, format: .percent.precision(.fractionLength(0)))
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            ProgressView(value: clamped)
                .progressViewStyle(.linear)
                .tint(colors.accent)
        }
    }
}

// MARK: - Shared UI Components

/// Displays a live updating timer
struct LiveTimer: View {
    let start: Date

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        TimelineView(.periodic(from: start, by: 1.0)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start)
            Text(String(format: "%.0fs", elapsed))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(colors.textSecondary)
                .contentTransition(.numericText(value: elapsed))
                .animation(.default, value: Int(elapsed))
        }
    }
}

/// Skeleton loading placeholder
struct SkeletonPlaceholder: View {
    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0 ..< 2, id: \.self) { index in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(colors.skeleton)
                    .frame(height: 8)
                    .frame(maxWidth: index == 1 ? 120 : .infinity)
            }
        }
    }
}

/// Horizontal row of suggested follow-up action chips
struct SuggestedActionChips: View {
    let actions: [String]
    let onTap: (String) -> Void

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(actions, id: \.self) { action in
                    Button {
                        onTap(action)
                    } label: {
                        Text(action)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(colors.accent)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(colors.accent.opacity(0.1))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(colors.accent.opacity(0.2), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Displays sentence pairs (original + translation)
struct SentencePairsView: View {
    @ObservedObject private var fontLibrary = ResultFontLibrary.shared

    let pairs: [SentencePair]

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                VStack(alignment: .leading, spacing: 6) {
                    Text(pair.original)
                        .font(fontLibrary.style.font(size: 12))
                        .foregroundStyle(colors.textSecondary)
                        .textSelection(.enabled)
                        .contentDirectionAware(pair.original)
                    Text(pair.translation)
                        .font(fontLibrary.style.font(size: 13))
                        .foregroundStyle(colors.textPrimary)
                        .textSelection(.enabled)
                        .contentDirectionAware(pair.translation)
                }
                .padding(.vertical, 6)

                if index < pairs.count - 1 {
                    Divider()
                }
            }
        }
    }
}

// MARK: - Error Details Views

#if os(macOS)
    struct ErrorDetailsPopover: View {
        let responseBody: String

        @ThemeColors private var colors: AppColorPalette

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Error Details")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)

                ScrollView {
                    Text(responseBody)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(colors.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(width: 400, height: 300)
        }
    }
#else
    struct ErrorDetailsSheet: View {
        @Environment(\.dismiss) private var dismiss
        let responseBody: String

        @ThemeColors private var colors: AppColorPalette

        var body: some View {
            NavigationStack {
                ScrollView {
                    Text(responseBody)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(colors.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .navigationTitle("Error Details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }
            }
        }
    }
#endif
