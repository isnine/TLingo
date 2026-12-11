//
//  AppPreferencesRealtimeRecognitionModelTests.swift
//  ShareCoreTests
//

import Foundation
@testable import ShareCore
import Testing

@Suite("AppPreferences recognition model")
struct AppPreferencesRecognitionModelTests {
    @Test("Defaults to the preferred realtime model")
    func defaultsToPreferredRealtimeModel() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.realtimeRecognitionModelID == RecognitionModelStore.defaultRealtimeModel.id)
    }

    @Test("Falls back from unknown model IDs")
    func fallsBackFromUnknownModelIDs() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("missing-model", forKey: "realtime_recognition_model_id")

        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.realtimeRecognitionModelID == RecognitionModelDescriptor.appleSpeech.id)
    }

    @Test("Migrates retired TDT model IDs")
    func migratesRetiredTDTModelIDs() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("parakeet-tdt-0.6b-v3", forKey: "realtime_recognition_model_id")

        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.realtimeRecognitionModelID == RecognitionModelStore.defaultRealtimeModel.id)
    }

    @Test("Migrates retired Parakeet Flash")
    func migratesRetiredParakeetFlash() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("parakeet-flash", forKey: "realtime_recognition_model_id")

        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.realtimeRecognitionModelID == RecognitionModelStore.defaultRealtimeModel.id)
    }

    @Test("Migrates retired Qwen model")
    func migratesRetiredQwen() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("qwen3-asr-int8", forKey: "realtime_recognition_model_id")

        let preferences = AppPreferences(defaults: defaults)

        #expect(preferences.realtimeRecognitionModelID == RecognitionModelStore.defaultRealtimeModel.id)
    }

    @Test("Migrates retired Parakeet, Nemotron, and Confucius models")
    func migratesRetiredStreamingModels() throws {
        for modelID in [
            "parakeet-unified-en-1120ms",
            "nemotron-streaming-1120ms",
            "nemotron-multilingual-2240ms",
            "confucius4-r2t2-8bit",
        ] {
            let (defaults, suiteName) = try makeDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set(modelID, forKey: "realtime_recognition_model_id")

            let preferences = AppPreferences(defaults: defaults)
            #expect(preferences.realtimeRecognitionModelID == RecognitionModelStore.defaultRealtimeModel.id)
        }
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "AppPreferencesRealtimeRecognitionModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}
