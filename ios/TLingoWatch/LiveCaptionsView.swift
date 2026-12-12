import SwiftUI

struct LiveCaptionsView: View {
    let session: WatchRealtimeSession

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var showsControls = false

    var body: some View {
        ZStack {
            if rows.isEmpty {
                VStack(spacing: 12) {
                    if session.phase == .starting {
                        Image(systemName: "hourglass")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(WatchPalette.accent)
                            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !isLuminanceReduced)
                    } else {
                        InputLevelView(levels: session.inputLevels, isActive: session.phase == .running)
                    }
                    Text(session.phase == .starting ? "Connecting…" : "Listening…")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(WatchPalette.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .onTapGesture { showsControls = true }
                .accessibilityAddTraits(.isButton)
            } else {
                CaptionListView(rows: rows, isDimmed: session.isReconnecting)
                    .onTapGesture { showsControls = true }
                    .accessibilityAction(named: "Controls") { showsControls = true }
            }
            if showsControls, !isLuminanceReduced {
                controls
            }
        }
        .overlay(alignment: .topLeading) {
            if !isLuminanceReduced {
                status
            }
        }
        .ignoresSafeArea()
    }

    /// The pending caption keeps its index when it is committed, so its row stays in place.
    private var rows: [CaptionRow] {
        var rows = session.pairs.enumerated().map {
            CaptionRow(id: $0.offset, source: $0.element.source, translation: $0.element.translation, isPending: false)
        }
        if !session.pendingSource.isEmpty || !session.pendingTranslation.isEmpty {
            rows.append(CaptionRow(
                id: rows.count,
                source: session.pendingSource,
                translation: session.pendingTranslation,
                isPending: true
            ))
        }
        return rows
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
}

/// The microphone level as bars that scroll in from the right.
private struct InputLevelView: View {
    let levels: [Float]
    let isActive: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(isActive ? WatchPalette.accent : WatchPalette.secondary)
                    .frame(width: 4, height: 4 + CGFloat(isActive ? level : 0) * 32)
            }
        }
        .frame(height: 36)
        .animation(.linear(duration: 0.1), value: levels)
        .accessibilityHidden(true)
    }
}

private struct CaptionRow: Identifiable {
    let id: Int
    let source: String
    let translation: String
    let isPending: Bool
}

private struct CaptionRowView: View {
    let row: CaptionRow
    let isDimmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !row.source.isEmpty {
                Text(row.source)
                    .font(.system(size: 13))
                    .foregroundStyle(WatchPalette.secondary)
            }
            if !row.translation.isEmpty {
                Text(row.translation)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isDimmed ? WatchPalette.secondary : row.isPending ? WatchPalette.accent : .white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CaptionListView: View {
    private struct Geometry: Equatable {
        var offset: CGFloat
        var contentHeight: CGFloat
        var containerHeight: CGFloat

        var isAtBottom: Bool {
            contentHeight - containerHeight - offset < 8
        }
    }

    private static let returnDelay: TimeInterval = 5

    let rows: [CaptionRow]
    let isDimmed: Bool

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isFollowing = true
    @State private var lastScroll = Date.distantPast

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { row in
                    CaptionRowView(row: row, isDimmed: isDimmed)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 22)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Geometry.self) {
            Geometry(
                offset: $0.contentOffset.y,
                contentHeight: $0.contentSize.height,
                containerHeight: $0.containerSize.height
            )
        } action: { old, new in
            handleScroll(from: old, to: new)
        }
        .onChange(of: rows.count) { old, new in
            guard new > old, !isFollowing, Date.now.timeIntervalSince(lastScroll) >= Self.returnDelay else { return }
            scrollToLatest()
        }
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
        .contentShape(.rect)
        .overlay(alignment: .bottom) {
            if !isFollowing {
                Button(action: scrollToLatest) {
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

    /// Only the user moves the list up without changing its size.
    private func handleScroll(from old: Geometry, to new: Geometry) {
        if old.contentHeight != new.contentHeight || old.containerHeight != new.containerHeight {
            if isFollowing {
                position.scrollTo(edge: .bottom)
            }
        } else if new.isAtBottom {
            isFollowing = true
        } else if new.offset < old.offset || !isFollowing {
            isFollowing = false
            lastScroll = .now
        }
    }

    private func scrollToLatest() {
        isFollowing = true
        withAnimation {
            position.scrollTo(edge: .bottom)
        }
    }
}
