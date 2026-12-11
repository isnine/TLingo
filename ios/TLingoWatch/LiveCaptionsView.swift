import SwiftUI

enum WatchCaptionLayout: String, CaseIterable {
    case split, translationFirst, translationOnly

    var next: Self {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }

    func translationSize(for text: String) -> CGFloat {
        // Latin letters are about half as wide as CJK characters.
        let width = text.unicodeScalars.reduce(0.0) { $0 + ($1.value < 0x2E80 ? 0.5 : 1) }
        let tier = width <= 16 ? 0 : width <= 26 ? 1 : 2
        return switch self {
        case .split: [18, 17, 15][tier]
        case .translationFirst: [30, 26, 20][tier]
        case .translationOnly: [36, 30, 24][tier]
        }
    }
}

struct LiveCaptionsView: View {
    let session: WatchRealtimeSession

    @AppStorage("captionLayout") private var layout = WatchCaptionLayout.split
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var showsControls = false
    @State private var showsHistory = false
    @State private var crown = 0.0
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            if showsHistory {
                CaptionHistoryView(pairs: session.pairs) { showsHistory = false }
            } else {
                captions
                    .padding(.horizontal, 12)
                    .padding(.top, 34)
                    .padding(.bottom, 22)
                    .contentShape(.rect)
                    .onTapGesture { showsControls = true }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { showsControls = true }
                    .focusable(!showsControls)
                    .focused($isFocused)
                    .digitalCrownRotation($crown)
                    .onChange(of: crown) { _, value in
                        guard abs(value) > 10 else { return }
                        crown = 0
                        showsHistory = !session.pairs.isEmpty
                    }
                    .onAppear { isFocused = true }
            }
            if showsControls, !isLuminanceReduced {
                controls
            }
        }
        .overlay(alignment: .topLeading) {
            if !isLuminanceReduced, !showsHistory {
                status
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Captions

    private var source: String {
        joined(session.pairs.last?.source, session.pendingSource)
    }

    private var translation: String {
        joined(session.pairs.last?.translation, session.pendingTranslation)
    }

    private var isDimmed: Bool {
        isLuminanceReduced || session.isReconnecting
    }

    @ViewBuilder
    private var captions: some View {
        if source.isEmpty, translation.isEmpty {
            Text(session.phase == .starting ? "Connecting…" : "Listening…")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(WatchPalette.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if translation.isEmpty {
            CaptionTail(text: sourceText)
        } else if isLuminanceReduced || layout == .translationOnly {
            CaptionTail(text: translationText, alignment: .center)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                CaptionTail(text: sourceText)
                    .frame(maxHeight: layout == .split ? .infinity : 40)
                CaptionTail(text: translationText)
            }
        }
    }

    private var sourceText: Text {
        Text(source)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(WatchPalette.secondary)
    }

    private var translationText: Text {
        let committed = session.pairs.last?.translation ?? ""
        let pending = session.pendingTranslation
        let separator = committed.isEmpty || pending.isEmpty ? "" : " "
        return Text(
            "\(Text(committed + separator).foregroundStyle(isDimmed ? WatchPalette.secondary : .white))\(Text(pending).foregroundStyle(isDimmed ? WatchPalette.secondary : WatchPalette.accent))"
        )
        .font(.system(size: layout.translationSize(for: translation), weight: .semibold))
    }

    private func joined(_ committed: String?, _ pending: String) -> String {
        [committed ?? "", pending].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var status: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(session.isReconnecting ? WatchPalette.error
                    : session.phase == .paused ? WatchPalette.secondary : WatchPalette.accent)
                .frame(width: 8, height: 8)
            if session.isReconnecting {
                Text("Reconnecting")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(WatchPalette.error)
            }
        }
        .padding(.leading, 22)
        .frame(height: 34)
        .accessibilityHidden(!session.isReconnecting)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 20) {
                circleButton(
                    session.phase == .paused ? "Resume" : "Pause",
                    systemImage: session.phase == .paused ? "play.fill" : "pause.fill",
                    foreground: .white,
                    background: WatchPalette.accentFill
                ) {
                    if session.phase == .paused {
                        session.resume()
                    } else {
                        session.pause()
                    }
                }
                circleButton("Stop", systemImage: "stop.fill", foreground: .black, background: WatchPalette.error) {
                    session.stop()
                }
            }
            HStack(spacing: 8) {
                capsuleButton("Layout", systemImage: "rectangle.split.1x2") { layout = layout.next }
                capsuleButton("History", systemImage: "clock.arrow.circlepath") { showsHistory = !session.pairs.isEmpty }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color.black.opacity(0.84)
                .onTapGesture { showsControls = false }
        }
    }

    private func circleButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            showsControls = false
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 30))
                .foregroundStyle(foreground)
                .frame(width: 74, height: 74)
                .background(background, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func capsuleButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            showsControls = false
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleOnly)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .frame(width: 84, height: 46)
                .background(.white.opacity(0.16), in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// Keeps the end of long text visible; the cut-off top line fades out.
private struct CaptionTail: View {
    let text: Text
    var alignment: TextAlignment = .leading

    @State private var overflows = false

    var body: some View {
        ScrollView {
            text
                .multilineTextAlignment(alignment)
                .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
        }
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(alignment == .center ? .center : .top, for: .alignment)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentSize.height > $0.containerSize.height + 1
        } action: { _, newValue in
            overflows = newValue
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [.init(color: overflows ? .clear : .black, location: 0.4), .init(color: .black, location: 1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 20)
                Color.black
            }
        }
        .allowsHitTesting(false)
    }
}

struct CaptionHistoryView: View {
    let pairs: [WatchRealtimeReply.Pair]
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.source)
                            .font(.system(size: 13))
                            .foregroundStyle(WatchPalette.secondary)
                        Text(pair.translation)
                            .font(.system(size: 18, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 64)
        }
        .defaultScrollAnchor(.bottom)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.6), .init(color: .black, location: 1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 44)
                Color.black
            }
        }
        .overlay(alignment: .bottom) {
            Button(action: onClose) {
                Label("Latest", systemImage: "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(WatchPalette.accentFill, in: .capsule)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 14)
        }
    }
}
