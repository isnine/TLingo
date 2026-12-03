#if os(iOS)
    import AVFoundation
    import Foundation

    extension RealtimeSessionStore {
        /// Pause after which open source and translation text is paired.
        static let geminiLiveSettleDelay: Duration = .seconds(2)
        /// Extra wait for a translation that stopped mid-sentence, since its tail can lag the source.
        static let geminiLiveUnfinishedSettleDelay: Duration = .seconds(3)

        var playsGeminiLiveSpeech: Bool {
            preferences.realtimeTranslationProvider.streamsSpeechTranslation && preferences.realtimeSpeechPlaybackEnabled
        }

        func startGeminiLiveTranslation(sessionID: UUID) async throws -> Int {
            guard StoreManager.shared.isPremium else {
                throw RealtimeGeminiLiveError.premiumRequired
            }
            resetGeminiLiveTranscript()
            let translator = RealtimeGeminiLiveTranslator(
                targetLanguageCode: preferences.realtimeTargetLanguage.rawValue,
                playsSpeech: playsGeminiLiveSpeech,
                delegate: self
            )
            statusText = String(localized: "Connecting to Gemini Live Translate...")
            try await translator.start(sessionID: sessionID)
            activeRecognizer.set(translator)
            return translator.sampleRate
        }

        func resetGeminiLiveTranscript() {
            geminiLiveSettleTask?.cancel()
            geminiLiveSettleTask = nil
            geminiLiveTranscript.reset()
        }

        func settleGeminiLiveTranscript() {
            geminiLiveSettleTask?.cancel()
            geminiLiveSettleTask = nil
            geminiLiveTranscript.settle()
            applyGeminiLiveTranscript()
        }

        func handleGeminiLiveSource(_ text: String) {
            beginCaptionTrace("gls", "text=\(RealtimeLog.text(text))")
            defer { captionUpdateCause = "-" }
            geminiLiveTranscript.appendSource(sourceScriptConverter.flatMap { try? $0.convert(text) } ?? text)
            applyGeminiLiveTranscript()
            scheduleGeminiLiveSettle()
        }

        func handleGeminiLiveTranslation(_ text: String) {
            beginCaptionTrace("glt", "text=\(RealtimeLog.text(text))")
            defer { captionUpdateCause = "-" }
            geminiLiveTranscript.appendTranslation(text)
            applyGeminiLiveTranscript()
            scheduleGeminiLiveSettle()
        }

        /// The input transcript does not follow the chosen Chinese script.
        private var sourceScriptConverter: ChineseScriptConverter? {
            guard let source = preferences.realtimeSourceLanguage.localeLanguage,
                  source.languageCode?.identifier == "zh",
                  let script = source.script?.identifier
            else { return nil }
            let opposite = script == "Hans" ? "zh-Hant" : "zh-Hans"
            return ChineseScriptConverter(source: Locale.Language(identifier: opposite), target: source)
        }

        private func scheduleGeminiLiveSettle() {
            geminiLiveSettleTask?.cancel()
            geminiLiveSettleTask = Task { [weak self] in
                try? await Task.sleep(for: Self.geminiLiveSettleDelay)
                if self?.geminiLiveTranscript.pendingTranslationEndsSentence == false {
                    try? await Task.sleep(for: Self.geminiLiveUnfinishedSettleDelay)
                }
                guard !Task.isCancelled else { return }
                self?.settleGeminiLiveTranscript()
            }
        }

        private func applyGeminiLiveTranscript() {
            let transcript = geminiLiveTranscript
            assignIfChanged(&sourceText, transcript.sourceText)
            assignIfChanged(&translationSourceText, transcript.committedSource)
            assignIfChanged(&pendingSourceText, transcript.pendingSource)
            // Captions expect one committed translation per line to match each pair.
            assignIfChanged(&translatedText, transcript.pairs.map(\.translation).joined(separator: "\n"))
            assignIfChanged(&pendingTranslatedText, transcript.pendingTranslation)
            assignIfChanged(&sentencePairs, transcript.pairs)
            presentationSourceSegments = transcript.pairs.map(\.original)
            if usesRealtimeSessionHistory {
                historySessionBuilder.noteSource(
                    committedCount: transcript.pairs.count,
                    hasText: !transcript.pendingSource.isEmpty
                )
            }
            if isRunning {
                statusText = transcript.pendingTranslation.isEmpty && transcript.pendingSource.isEmpty
                    ? (isPaused ? String(localized: "Paused") : String(localized: "Listening to \(inputSource.title)"))
                    : String(localized: "Translating")
            }
            autosaveRealtimeHistoryIfNeeded()
            refreshCaptionLines(event: "geminiLive")
        }
    }

    extension RealtimeSessionStore: RealtimeGeminiLiveTranslatorDelegate {
        nonisolated func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveSource text: String
        ) {
            let callbackDrain = callbackDrain
            callbackDrain.enter()
            Task { @MainActor [weak self] in
                defer { callbackDrain.leave() }
                guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
                handleGeminiLiveSource(text)
            }
        }

        nonisolated func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveTranslation text: String
        ) {
            let callbackDrain = callbackDrain
            callbackDrain.enter()
            Task { @MainActor [weak self] in
                defer { callbackDrain.leave() }
                guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
                handleGeminiLiveTranslation(text)
            }
        }

        nonisolated func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didReceiveSpeech buffer: AVAudioPCMBuffer
        ) {
            Task { @MainActor [weak self] in
                guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID), !isPaused else { return }
                microphoneAudioCapture.play(buffer)
            }
        }

        nonisolated func realtimeGeminiLiveTranslator(
            _: RealtimeGeminiLiveTranslator,
            sessionID: UUID,
            didFail error: Error
        ) {
            let callbackDrain = callbackDrain
            callbackDrain.untrackedMainActorTask { [weak self] in
                guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
                await handleRuntimeFailure(error, context: "gemini")
            }
        }
    }
#endif
