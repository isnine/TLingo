//
//  RealtimeAudioInputSourceTests.swift
//  ShareCoreTests
//

import Testing

@testable import ShareCore

@Suite("RealtimeAudioInputSource")
struct RealtimeAudioInputSourceTests {
    @Test("Defines platform-specific input sources")
    func definesPlatformSpecificInputSources() {
        #if os(iOS)
            #expect(RealtimeAudioInputSource.default == .microphone)
            #expect(RealtimeAudioInputSource.allCases == [.microphone, .iphoneAudio])
            #expect(RealtimeAudioInputSource.iphoneAudio.title == "iPhone Audio")
        #elseif os(macOS)
            #expect(RealtimeAudioInputSource.default == .macAudio)
            #expect(RealtimeAudioInputSource.allCases == [.macAudio, .microphone])
        #endif
    }

    @Test("Defines supported realtime options for each input source")
    func definesSupportedRealtimeOptions() {
        #if os(iOS)
            #expect(
                RealtimeAudioInputSource.microphone.supportedTranslationProviders == RealtimeTranslationProvider
                    .availableCases
            )
            #expect(RealtimeAudioInputSource.microphone.supportedRecognitionModels == RecognitionModelStore.availableModels)
            #expect(RealtimeAudioInputSource.iphoneAudio.supportedTranslationProviders == [
                .appleTranslator,
                .transcriptionOnly,
                .geminiLiveTranslate,
            ])
            #expect(
                RealtimeAudioInputSource.iphoneAudio.supportedRecognitionModels
                    == RecognitionModelStore.availableModels.filter {
                        $0.runtime == .appleSpeech || $0.runtime == .fluidAudio
                    }
            )
        #elseif os(macOS)
            #expect(
                RealtimeAudioInputSource.macAudio.supportedTranslationProviders == RealtimeTranslationProvider
                    .availableCases
            )
            #expect(RealtimeAudioInputSource.macAudio.supportedRecognitionModels == RecognitionModelStore.availableModels)
            #expect(
                RealtimeAudioInputSource.microphone.supportedTranslationProviders == RealtimeTranslationProvider
                    .availableCases
            )
            #expect(RealtimeAudioInputSource.microphone.supportedRecognitionModels == RecognitionModelStore.availableModels)
        #endif
    }
}
