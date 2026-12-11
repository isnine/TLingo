#if os(iOS)
    import ShareCore
    import SwiftUI
    import TipKit

    /// Suggests the on-device Cohere Transcribe 2 Nano model when realtime uses another local recognizer.
    struct CohereTranscribeTip: Tip {
        @Parameter static var isEligible: Bool = false

        static let chooseModelActionID = "chooseModel"

        var title: Text {
            Text("Try \(RecognitionModelDescriptor.cohereTranscribe2Nano.title)")
        }

        var message: Text? {
            Text("More accurate captions with punctuation, recognized on this device.")
        }

        var image: Image? {
            Image(systemName: "waveform")
        }

        var rules: [Rule] {
            #Rule(Self.$isEligible) { $0 == true }
        }

        var actions: [Action] {
            Action(id: Self.chooseModelActionID, title: String(localized: "Choose Model"))
        }

        static func updateEligibility(source: SourceLanguageOption, modelID: String, usesCloudModel: Bool) {
            let model = RecognitionModelDescriptor.cohereTranscribe2Nano
            isEligible = !usesCloudModel
                && source != .auto
                && model.supports(sourceLanguage: source)
                && modelID != model.id
                && RecognitionModelStore.isSelectable(model)
        }
    }
#endif
