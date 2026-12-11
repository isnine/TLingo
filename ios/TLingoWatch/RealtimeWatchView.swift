import SwiftUI

struct RealtimeWatchView: View {
    let session: WatchRealtimeSession

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if session.isActive {
                LiveCaptionsView(session: session)
            } else {
                idle
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active, !session.isActive {
                Task { await session.refresh() }
            }
        }
    }

    private var idle: some View {
        let errorMessage = session.errorMessage
        let buttonSize: CGFloat = errorMessage == nil ? 104 : 74
        return VStack(spacing: 10) {
            if errorMessage == nil {
                Text(session.languages)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(WatchPalette.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            Button {
                Task { await session.start() }
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: buttonSize * 0.42))
                    .frame(width: buttonSize, height: buttonSize)
                    .background(WatchPalette.accentFill, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start")
            Text(errorMessage ?? String(localized: "Start"))
                .font(.system(size: errorMessage == nil ? 15 : 13))
                .foregroundStyle(errorMessage == nil ? Color.white : WatchPalette.error)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 8)
        }
    }
}

enum WatchPalette {
    static let accent = Color(red: 0x52 / 255, green: 0x79 / 255, blue: 0xF8 / 255)
    static let accentFill = Color(red: 0x3C / 255, green: 0x68 / 255, blue: 0xF7 / 255)
    static let error = Color(red: 0xEE / 255, green: 0x6E / 255, blue: 0x73 / 255)
    static let secondary = Color(red: 0xA6 / 255, green: 0xA6 / 255, blue: 0xA6 / 255)
}
