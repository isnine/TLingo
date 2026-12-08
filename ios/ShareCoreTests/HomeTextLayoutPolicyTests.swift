//
//  HomeTextLayoutPolicyTests.swift
//  ShareCoreTests
//

import CoreGraphics
import Testing

@testable import ShareCore

@Suite("Home text layout policy")
struct HomeTextLayoutPolicyTests {
    private typealias Policy = HomeTextLayoutPolicy

    @Test("Every idiom uses the bottom composer outside the extension; the extension keeps the stacked layout")
    func bottomComposerOutsideExtensionOnly() {
        for idiom: HomeTextLayoutIdiom in [.mac, .pad, .phone] {
            #expect(Policy.usesBottomComposerLayout(openFromExtension: false, idiom: idiom), "\(idiom)")
            #expect(!Policy.usesBottomComposerLayout(openFromExtension: true, idiom: idiom), "\(idiom)")
        }
    }

    @Test("Language selector sits inside the input, in its own iPhone bar, or above a stacked simplified input")
    func languageSelectorPlacement() {
        let cases: [(bottomComposer: Bool, simplified: Bool, idiom: HomeTextLayoutIdiom, HomeLanguageSelectorPlacement)] = [
            (true, true, .mac, .insideInput),
            (true, true, .phone, .languageBar),
            (false, true, .phone, .aboveInput),
            // Extension layout.
            (false, false, .phone, .insideInput),
        ]
        for (bottomComposer, simplified, idiom, expected) in cases {
            let placement = Policy.languageSelectorPlacement(
                usesBottomComposerLayout: bottomComposer,
                usesSimplifiedTextLayout: simplified,
                idiom: idiom
            )
            #expect(placement == expected, "bottom composer \(bottomComposer), simplified \(simplified), \(idiom)")
        }
    }

    @Test("Bottom composer centers on an empty Mac screen and docks on iPhone, with content or outside its layout")
    func bottomComposerPlacement() {
        let cases: [(
            bottomComposer: Bool,
            results: Bool,
            attachments: Bool,
            HomeTextLayoutIdiom,
            HomeBottomComposerPlacement
        )] = [
            (true, false, false, .phone, .bottomDock),
            // Empty text input, and text that is still being composed.
            (true, false, false, .mac, .centeredEmptyState),
            (true, false, true, .mac, .bottomDock),
            (true, true, false, .mac, .bottomDock),
            (false, false, false, .mac, .bottomDock),
        ]
        for (bottomComposer, results, attachments, idiom, expected) in cases {
            let placement = Policy.bottomComposerPlacement(
                usesBottomComposerLayout: bottomComposer,
                hasResults: results,
                hasAttachments: attachments,
                idiom: idiom
            )
            #expect(placement == expected, "bottom composer \(bottomComposer), results \(results), \(attachments), \(idiom)")
        }
    }

    @Test("Satisfaction prompt is inline with results, hidden or an overlay otherwise, and always an overlay in the extension")
    func satisfactionPromptPlacement() {
        let cases: [(bottomComposer: Bool, results: Bool, fromExtension: Bool, HomeSatisfactionPromptPlacement)] = [
            (true, true, false, .inlineWithResults),
            (true, false, false, .hidden),
            (false, false, false, .overlay),
            (false, true, false, .inlineWithResults),
            (false, true, true, .overlay),
        ]
        for (bottomComposer, results, fromExtension, expected) in cases {
            let placement = Policy.satisfactionPromptPlacement(
                usesBottomComposerLayout: bottomComposer,
                hasResults: results,
                openFromExtension: fromExtension
            )
            #expect(placement == expected, "bottom composer \(bottomComposer), results \(results), extension \(fromExtension)")
        }
    }

    @Test("Inline satisfaction prompt uses result cell chrome")
    func inlineSatisfactionPromptUsesResultCellChrome() {
        #expect(Policy.satisfactionPromptChrome(for: .inlineWithResults) == .resultCell)
        #expect(Policy.satisfactionPromptChrome(for: .overlay) == .toast)
        #expect(Policy.satisfactionPromptChrome(for: .hidden) == .none)
    }

    @Test("Bottom composer stays compact, grows with text, caps the dock to a third, and keeps the compact input")
    func bottomComposerHeights() {
        let cases: [(
            available: CGFloat,
            chrome: CGFloat,
            measured: CGFloat,
            input: CGFloat,
            editor: CGFloat,
            dock: CGFloat
        )] = [
            (900, 120, 40, 112, 44, 232),
            (1200, 120, 120, 176, 120, 296),
            (900, 120, 500, 180, 124, 300),
            (300, 140, 500, 112, 56, 252),
        ]
        for item in cases {
            let heights = Policy.bottomComposerHeights(
                availableHeight: item.available,
                chromeHeight: item.chrome,
                compactInputHeight: 112,
                compactEditorMinHeight: 44,
                compactEditorMaxHeight: 56,
                measuredEditorContentHeight: item.measured
            )
            let label = "available \(item.available), chrome \(item.chrome), measured \(item.measured)"
            #expect(heights.inputHeight == item.input, "\(label)")
            #expect(heights.editorHeight == item.editor, "\(label)")
            #expect(heights.dockHeight == item.dock, "\(label)")
        }
    }
}
