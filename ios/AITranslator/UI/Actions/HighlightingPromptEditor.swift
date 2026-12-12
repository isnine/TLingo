//
//  HighlightingPromptEditor.swift
//  TLingo
//
//  A multi-line text editor that live-highlights prompt placeholder tokens
//  ({text}, {sourceLanguage}, {targetLanguage}, {appLanguage} and their {{...}} variants).
//

import SwiftUI

#if canImport(AppKit)
    import AppKit
#endif
#if canImport(UIKit)
    import UIKit
#endif

/// Matches the supported placeholder tokens, preferring the double-brace form.
/// Mirrors the tokens handled in `PromptSubstitution`.
private let placeholderRegex: NSRegularExpression = {
    let tokens = "text|sourceLanguage|targetLanguage|appLanguage"
    do {
        return try NSRegularExpression(
            pattern: "\\{\\{(?:\(tokens))\\}\\}|\\{(?:\(tokens))\\}"
        )
    } catch {
        preconditionFailure("Invalid placeholder regex: \(error)")
    }
}()

/// A token to insert at the caret; a new value is inserted once.
struct PromptInsertion: Equatable {
    let id = UUID()
    let token: String
}

#if os(macOS)
    typealias PlatformFont = NSFont
    typealias PlatformColor = NSColor
#else
    typealias PlatformFont = UIFont
    typealias PlatformColor = UIColor
#endif

/// Applies base styling to the whole string, then highlights every placeholder range.
private func applyHighlighting(
    to storage: NSTextStorage,
    fontSize: CGFloat,
    textColor: PlatformColor,
    highlightColor: PlatformColor
) {
    let fullRange = NSRange(location: 0, length: storage.length)
    let baseFont = PlatformFont.systemFont(ofSize: fontSize)
    let highlightFont = PlatformFont.systemFont(ofSize: fontSize, weight: .semibold)

    storage.beginEditing()
    storage.setAttributes([.font: baseFont, .foregroundColor: textColor], range: fullRange)
    for match in placeholderRegex.matches(in: storage.string, range: fullRange) {
        storage.addAttributes(
            [
                .font: highlightFont,
                .foregroundColor: highlightColor,
                .backgroundColor: highlightColor.withAlphaComponent(0.12),
            ],
            range: match.range
        )
    }
    storage.endEditing()
}

#if os(macOS)
    struct HighlightingPromptEditor: NSViewRepresentable {
        @Binding var text: String
        var fontSize: CGFloat = 15
        var textColor: Color
        var highlightColor: Color
        var isEditable: Bool = true
        var insertion: PromptInsertion?

        func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        func makeNSView(context: Context) -> NSScrollView {
            let textView = NSTextView()
            textView.delegate = context.coordinator
            textView.isRichText = false
            textView.drawsBackground = false
            textView.isEditable = isEditable
            textView.textContainerInset = NSSize(width: 0, height: 0)
            textView.textContainer?.lineFragmentPadding = 0
            textView.isHorizontallyResizable = false
            textView.textContainer?.widthTracksTextView = true
            textView.string = text
            context.coordinator.applyHighlight(textView)

            let scrollView = NSScrollView()
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.contentView.drawsBackground = false
            scrollView.documentView = textView
            return scrollView
        }

        func updateNSView(_ nsView: NSScrollView, context: Context) {
            context.coordinator.parent = self
            guard let textView = nsView.documentView as? NSTextView else { return }
            textView.isEditable = isEditable
            guard !textView.hasMarkedText() else { return }
            if textView.string != text {
                textView.string = text
                context.coordinator.applyHighlight(textView)
            }
            if let insertion, insertion != context.coordinator.handledInsertion {
                context.coordinator.handledInsertion = insertion
                DispatchQueue.main.async {
                    textView.window?.makeFirstResponder(textView)
                    textView.insertText(insertion.token, replacementRange: textView.selectedRange())
                }
            }
        }

        final class Coordinator: NSObject, NSTextViewDelegate {
            var parent: HighlightingPromptEditor
            var handledInsertion: PromptInsertion?

            init(parent: HighlightingPromptEditor) {
                self.parent = parent
            }

            func applyHighlight(_ textView: NSTextView) {
                guard let storage = textView.textStorage else { return }
                applyHighlighting(
                    to: storage,
                    fontSize: parent.fontSize,
                    textColor: NSColor(parent.textColor),
                    highlightColor: NSColor(parent.highlightColor)
                )
                textView.typingAttributes = [
                    .font: NSFont.systemFont(ofSize: parent.fontSize),
                    .foregroundColor: NSColor(parent.textColor),
                ]
            }

            func textDidChange(_ notification: Notification) {
                guard let textView = notification.object as? NSTextView,
                      !textView.hasMarkedText()
                else { return }
                if parent.text != textView.string {
                    parent.text = textView.string
                }
                applyHighlight(textView)
            }
        }
    }

#else
    struct HighlightingPromptEditor: UIViewRepresentable {
        @Binding var text: String
        var fontSize: CGFloat = 15
        var textColor: Color
        var highlightColor: Color
        var isEditable: Bool = true
        var insertion: PromptInsertion?

        func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        func makeUIView(context: Context) -> UITextView {
            let textView = UITextView()
            textView.delegate = context.coordinator
            textView.backgroundColor = .clear
            textView.isEditable = isEditable
            textView.isScrollEnabled = false
            textView.textContainerInset = .zero
            textView.textContainer.lineFragmentPadding = 0
            textView.smartDashesType = .no
            textView.smartQuotesType = .no
            textView.text = text
            context.coordinator.applyHighlight(textView)
            return textView
        }

        func updateUIView(_ uiView: UITextView, context: Context) {
            context.coordinator.parent = self
            uiView.isEditable = isEditable
            guard uiView.markedTextRange == nil else { return }
            if uiView.text != text {
                uiView.text = text
                context.coordinator.applyHighlight(uiView)
            }
            if let insertion, insertion != context.coordinator.handledInsertion {
                context.coordinator.handledInsertion = insertion
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                    uiView.insertText(insertion.token)
                }
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context _: Context) -> CGSize? {
            guard let width = proposal.width else { return nil }
            let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            // Fill the offered height so taps anywhere in the editor's box focus it.
            return CGSize(width: fitted.width, height: max(fitted.height, proposal.height ?? 0))
        }

        final class Coordinator: NSObject, UITextViewDelegate {
            var parent: HighlightingPromptEditor
            var handledInsertion: PromptInsertion?

            init(parent: HighlightingPromptEditor) {
                self.parent = parent
            }

            func applyHighlight(_ textView: UITextView) {
                let selection = textView.selectedRange
                applyHighlighting(
                    to: textView.textStorage,
                    fontSize: parent.fontSize,
                    textColor: UIColor(parent.textColor),
                    highlightColor: UIColor(parent.highlightColor)
                )
                textView.selectedRange = selection
                textView.typingAttributes = [
                    .font: UIFont.systemFont(ofSize: parent.fontSize),
                    .foregroundColor: UIColor(parent.textColor),
                ]
            }

            func textViewDidChange(_ textView: UITextView) {
                guard textView.markedTextRange == nil else { return }
                let updated = textView.text ?? ""
                if parent.text != updated {
                    parent.text = updated
                }
                applyHighlight(textView)
            }
        }
    }
#endif
