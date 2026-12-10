import SwiftUI

public struct RealtimeCaptionModeMenu: View {
    @ObservedObject var store: RealtimeSessionStore
    private let onAppearance: () -> Void

    public init(store: RealtimeSessionStore, onAppearance: @escaping () -> Void) {
        self.store = store
        self.onAppearance = onAppearance
    }

    public var body: some View {
        MenuContent(
            storeID: ObjectIdentifier(store),
            mode: store.resolvedCaptionDisplayMode,
            isTranslationAvailable: store.captionTranslationAvailable,
            onSelectMode: { store.captionDisplayMode = $0 },
            onAppearance: onAppearance
        )
        .equatable()
    }

    /// Isolates the menu from high-frequency caption updates so AppKit does not rebuild it mid-tracking.
    private struct MenuContent: View, Equatable {
        let storeID: ObjectIdentifier
        let mode: RealtimeCaptionDisplayMode
        let isTranslationAvailable: Bool
        let onSelectMode: (RealtimeCaptionDisplayMode) -> Void
        let onAppearance: () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.storeID == rhs.storeID
                && lhs.mode == rhs.mode
                && lhs.isTranslationAvailable == rhs.isTranslationAvailable
        }

        var body: some View {
            Menu {
                Picker("Display", selection: Binding(
                    get: { mode },
                    set: onSelectMode
                )) {
                    ForEach([RealtimeCaptionDisplayMode.bilingual, .translationOnly, .sourceOnly]) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .disabled(!isTranslationAvailable)
                .accessibilityIdentifier("realtime_caption_mode_picker")
                Divider()
                Button("Caption Appearance…", systemImage: "textformat.size", action: onAppearance)
            } label: {
                #if os(iOS)
                    HStack(spacing: 4) {
                        Text(mode.title)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                #else
                    Text(mode.title)
                #endif
            }
            .accessibilityLabel(Text("Caption Display"))
            .accessibilityValue(Text(mode.title))
            .accessibilityIdentifier("realtime_caption_mode_menu")
        }
    }
}
