import SwiftUI

struct RealtimeWatchView: View {
    let session: WatchRealtimeSession

    @Environment(\.scenePhase) private var scenePhase
    @State private var showsModels = false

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
        let buttonSize: CGFloat = errorMessage == nil ? 92 : 64
        return VStack(spacing: 10) {
            Text(errorMessage ?? session.languages)
                .font(.system(size: errorMessage == nil ? 15 : 13, weight: .medium))
                .foregroundStyle(errorMessage == nil ? WatchPalette.secondary : WatchPalette.error)
                .multilineTextAlignment(.center)
                .lineLimit(errorMessage == nil ? 2 : 3)
                .padding(.horizontal, 8)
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
            if !session.modelTitle.isEmpty {
                Button {
                    showsModels = true
                } label: {
                    HStack(spacing: 4) {
                        Text(session.modelTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .imageScale(.small)
                    }
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(.white.opacity(0.16), in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .accessibilityLabel("Model")
                .accessibilityValue(session.modelTitle)
            }
        }
        .sheet(isPresented: $showsModels) {
            WatchModelView(session: session)
                .presentationBackground(.black)
        }
    }
}

private struct WatchModelView: View {
    let session: WatchRealtimeSession

    var body: some View {
        NavigationStack {
            Group {
                if let models = session.models {
                    List {
                        section("Translation", options: models.translation, selectedID: models.translationID) {
                            await session.selectModel(translationID: $0)
                        }
                        section("Recognition", options: models.recognition, selectedID: models.recognitionID) {
                            await session.selectModel(recognitionID: $0)
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Model")
        }
        .task {
            // Picks up downloads finished on the iPhone while the list is open.
            while !Task.isCancelled {
                await session.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder
    private func section(
        _ title: LocalizedStringKey,
        options: [WatchRealtimeModels.Option],
        selectedID: String,
        select: @escaping (String) async -> Void
    ) -> some View {
        if !options.isEmpty {
            Section(title) {
                ForEach(options) { option in
                    Button {
                        Task { await select(option.id) }
                    } label: {
                        HStack {
                            Text(option.title)
                            Spacer()
                            if option.id == selectedID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(WatchPalette.accent)
                            }
                        }
                    }
                    .accessibilityAddTraits(option.id == selectedID ? .isSelected : [])
                }
            }
        }
    }
}

enum WatchPalette {
    static let accent = Color(red: 0x52 / 255, green: 0x79 / 255, blue: 0xF8 / 255)
    static let accentFill = Color(red: 0x3C / 255, green: 0x68 / 255, blue: 0xF7 / 255)
    static let error = Color(red: 0xEE / 255, green: 0x6E / 255, blue: 0x73 / 255)
    static let secondary = Color(red: 0xA6 / 255, green: 0xA6 / 255, blue: 0xA6 / 255)
}
