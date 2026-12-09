//
//  CopyButton.swift
//  ShareCore
//

import SwiftUI

/// Copies text, then briefly swaps its icon to a checkmark with a success haptic.
public struct CopyButton: View {
    private let title: LocalizedStringKey
    private let text: String
    private let action: (String) -> Void

    @State private var copyCount = 0
    @State private var showsConfirmation = false

    public init(
        _ title: LocalizedStringKey = "Copy",
        text: String,
        action: @escaping (String) -> Void = PasteboardHelper.copy
    ) {
        self.title = title
        self.text = text
        self.action = action
    }

    public var body: some View {
        Button {
            action(text)
            showsConfirmation = true
            copyCount += 1
        } label: {
            Label(title, systemImage: showsConfirmation ? "checkmark" : "doc.on.doc")
                .labelStyle(.iconOnly)
                .contentTransition(.symbolEffect(.replace))
        }
        .help(title)
        .sensoryFeedback(.success, trigger: copyCount)
        .task(id: copyCount) {
            guard showsConfirmation else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            showsConfirmation = false
        }
    }
}
