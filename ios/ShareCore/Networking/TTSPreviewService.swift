//
//  TTSPreviewService.swift
//  ShareCore
//
//  Created by AI Assistant on 2025/02/02.
//

import AVFoundation
import Combine
import Foundation
import os

private let logger = os.Logger(category: "TTSPreviewService")

/// Service for playing TTS voice previews from the Worker API
public final class TTSPreviewService: NSObject, ObservableObject, AVAudioPlayerDelegate {
    public static let shared = TTSPreviewService()

    /// Fixed preview text for voice samples
    public static let previewText = "Hello, this is a sample voice preview."

    /// TTS model to use for preview
    private static let ttsModel = "gpt-4o-mini-tts"

    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentVoiceID: String?
    /// ID of the text currently being spoken (for tracking which result is playing)
    @Published public private(set) var currentTextID: String?

    private let urlSession: URLSession
    private var audioPlayer: AVAudioPlayer?
    private var playbackContinuation: CheckedContinuation<Void, Never>?
    /// Bumped by `stopPlayback()` so a download that finishes after stop or a newer request is dropped.
    private var playbackGeneration = 0
    #if os(iOS)
        /// Whether playback took the audio session from nobody else in the app.
        private var ownsAudioSession = false
    #endif

    public init(urlSession: URLSession = NetworkSession.shared) {
        self.urlSession = urlSession
        super.init()
    }

    /// Speaks the given text using the user's selected voice
    /// - Parameters:
    ///   - text: The text to speak
    ///   - textID: Optional identifier to track which text is being spoken (e.g., runID)
    @MainActor
    public func speak(text: String, textID: String? = nil) async {
        await play(text: text, voiceID: AppPreferences.shared.selectedVoiceID, textID: textID)
    }

    /// Plays a TTS preview for the specified voice
    /// - Parameter voiceID: The voice ID to preview (e.g., "alloy")
    @MainActor
    public func playPreview(voiceID: String) async {
        await play(text: Self.previewText, voiceID: voiceID, textID: nil)
    }

    @MainActor
    private func play(text: String, voiceID: String, textID: String?) async {
        resetPlayback()
        let generation = playbackGeneration
        isPlaying = true
        currentVoiceID = voiceID
        currentTextID = textID

        do {
            let audioData = try await fetchTTSAudio(text: text, voiceID: voiceID)
            guard generation == playbackGeneration else { return }
            try await playAudio(data: audioData)
        } catch {
            logger.error("Playback failed voice=\(voiceID, privacy: .public) \(error.logSummary, privacy: .public)")
        }

        guard generation == playbackGeneration else { return }
        stopPlayback()
    }

    /// Stops any current audio playback
    @MainActor
    public func stopPlayback() {
        resetPlayback()
        releaseAudioSession()
    }

    @MainActor
    private func resetPlayback() {
        playbackGeneration += 1
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        currentVoiceID = nil
        currentTextID = nil
        playbackContinuation?.resume()
        playbackContinuation = nil
    }

    /// Check if currently speaking a specific text ID
    public func isSpeaking(textID: String) -> Bool {
        isPlaying && currentTextID == textID
    }

    // MARK: - AVAudioPlayerDelegate

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
        finishPlayback(of: player)
    }

    /// Without this a clip that stops decoding would leave the speaker button playing forever.
    public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        logger.error("Playback stopped decoding: \(error?.logSummary ?? "unknown", privacy: .public)")
        finishPlayback(of: player)
    }

    private func finishPlayback(of player: AVAudioPlayer) {
        // A callback from a clip that was already replaced must not end the new one.
        guard player === audioPlayer else { return }
        playbackContinuation?.resume()
        playbackContinuation = nil
    }

    // MARK: - Private Methods

    private func fetchTTSAudio(text: String, voiceID: String) async throws -> Data {
        var request = URLRequest.cloudWorker("/tts")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")

        let body: [String: Any] = [
            "model": Self.ttsModel,
            "input": text,
            "voice": voiceID,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        logger.debug("Requesting TTS for voice: \(voiceID, privacy: .public), text length: \(text.count, privacy: .public)")

        let data = try await urlSession.successfulData(for: request)
        logger.debug("Received \(data.count, privacy: .public) bytes of audio data")
        return data
    }

    @MainActor
    private func playAudio(data: Data) async throws {
        #if os(iOS)
            let audioSession = AVAudioSession.sharedInstance()
            // Realtime capture and its background keep-alive hold the session with other settings;
            // ending it for them would cut the captions off.
            ownsAudioSession = audioSession.category == .soloAmbient
                || (audioSession.category == .playback && audioSession.categoryOptions.isEmpty)
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)
        #endif

        audioPlayer = try AVAudioPlayer(data: data)
        audioPlayer?.delegate = self
        audioPlayer?.prepareToPlay()
        guard audioPlayer?.play() == true else {
            throw TTSPreviewError.playbackFailed
        }

        await withCheckedContinuation { continuation in
            playbackContinuation = continuation
        }
    }
}

private extension TTSPreviewService {
    /// Hands the audio session back so music that speech interrupted can resume.
    @MainActor
    func releaseAudioSession() {
        #if os(iOS)
            guard ownsAudioSession else { return }
            ownsAudioSession = false
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                logger.warning("Audio session not released: \(error.logSummary, privacy: .public)")
            }
        #endif
    }
}

private enum TTSPreviewError: Error {
    case playbackFailed
}
