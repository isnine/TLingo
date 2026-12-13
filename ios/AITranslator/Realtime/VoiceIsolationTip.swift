#if os(iOS)
    import AVFoundation
    import SwiftUI
    import TipKit

    /// Apps cannot select Voice Isolation themselves; the system remembers the user's choice per app.
    struct VoiceIsolationTip: Tip {
        @Parameter static var isEligible: Bool = false

        static let openMicrophoneModesActionID = "openMicrophoneModes"

        var title: Text {
            Text("Turn On Voice Isolation")
        }

        var message: Text? {
            Text("Clearer captions in noisy places.")
        }

        var image: Image? {
            Image(systemName: "person.wave.2")
        }

        var rules: [Rule] {
            #Rule(Self.$isEligible) { $0 == true }
        }

        var actions: [Action] {
            Action(id: Self.openMicrophoneModesActionID, title: String(localized: "Microphone Mode"))
        }

        static func updateEligibility() {
            isEligible = AVCaptureDevice.preferredMicrophoneMode != .voiceIsolation
        }
    }
#endif
