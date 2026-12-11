#if DEBUG && os(iOS)
    import SwiftUI

    @MainActor
    public struct DebugRealtimeCompareView: View {
        public static let isEnabled = ProcessInfo.processInfo.arguments.contains("-TLingoDebugRealtimeCompare")

        @State private var summary = "Preparing…"

        public init() {}

        public var body: some View {
            VStack(spacing: 12) {
                Text("Realtime Compare").font(.headline)
                Text(verbatim: summary).font(.body.monospacedDigit())
            }
            .padding()
            .task { await run() }
        }

        private struct Sample: Encodable {
            let tMs: Int
            let source: String
            let translation: String
            let pendingSource: String
            let pendingTranslation: String
        }

        private struct Report: Encodable {
            var label = ""
            var provider = ""
            var model = ""
            var seconds = 0
            var startLatencyMs = 0
            var error: String?
            var pairs: [SentencePair] = []
            var finalSource = ""
            var finalTranslation = ""
            var samples: [Sample] = []
        }

        private func run() async {
            let arguments = ProcessInfo.processInfo.arguments
            func value(after flag: String) -> String? {
                guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
                return arguments[index + 1]
            }
            let label = value(after: "-TLingoDebugRealtimeCompare") ?? "run"
            let providerID = value(after: "-TLingoDebugCompareProvider") ?? RealtimeTranslationProvider.appleTranslationRealtime.rawValue
            let modelID = value(after: "-TLingoDebugCompareModel")
                ?? RecognitionModelDescriptor.cohereTranscribe2Nano.id
            let seconds = value(after: "-TLingoDebugCompareSeconds").flatMap(Int.init) ?? 240
            let leadIn = value(after: "-TLingoDebugCompareLeadIn").flatMap(Int.init) ?? 15
            let preferences = AppPreferences.shared
            let store = RealtimeSessionStore.shared
            var report = Report(label: label, provider: providerID, model: modelID, seconds: seconds)
            let url = URL.documentsDirectory.appendingPathComponent("debug-realtime-compare-\(label).json")
            try? FileManager.default.removeItem(at: url)

            if let provider = RealtimeTranslationProvider(rawValue: providerID) {
                preferences.setRealtimeTranslationProvider(provider)
            }
            preferences.setRealtimeRecognitionModelID(modelID)
            preferences.setRealtimeSourceLanguage(.englishUnitedStates)
            preferences.setRealtimeTargetLanguage(.simplifiedChinese)

            for remaining in stride(from: leadIn, to: 0, by: -1) {
                summary = "Starting in \(remaining)s"
                try? await Task.sleep(for: .seconds(1))
            }

            let clock = ContinuousClock()
            let startedAt = clock.now
            summary = "Starting…"
            await store.start()
            report.startLatencyMs = Self.milliseconds(startedAt.duration(to: clock.now))
            if let message = store.errorMessage { report.error = message }

            let listenStartedAt = clock.now
            while report.error == nil {
                let elapsed = Self.milliseconds(listenStartedAt.duration(to: clock.now))
                if elapsed >= seconds * 1000 { break }
                report.samples.append(Sample(
                    tMs: elapsed,
                    source: store.sourceText,
                    translation: store.translatedText,
                    pendingSource: store.pendingSourceText,
                    pendingTranslation: store.pendingTranslatedText
                ))
                summary = "Listening \(elapsed / 1000)/\(seconds)s"
                try? await Task.sleep(for: .milliseconds(250))
            }

            try? await Task.sleep(for: .seconds(5))
            report.pairs = store.sentencePairs
            report.finalSource = store.sourceText
            report.finalTranslation = store.translatedText
            if report.error == nil { report.error = store.errorMessage }
            await store.stop()

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                try encoder.encode(report).write(to: url, options: .atomic)
                summary = "Complete · saved"
            } catch {
                summary = error.localizedDescription
            }
        }

        private static func milliseconds(_ duration: Duration) -> Int {
            let parts = duration.components
            return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
        }
    }
#endif
