import AVFoundation
import CoreMedia
import Foundation

/// Recognizer and capture callbacks arrive on their own threads and are handed to the main actor here.
extension RealtimeSessionStore {
    nonisolated static func shouldAcceptRealtimeCallback(
        sessionID: UUID,
        activeSessionID: UUID,
        isStopping: Bool
    ) -> Bool {
        !isStopping && sessionID == activeSessionID
    }

    nonisolated static func shouldAcceptRealtimeCallbackDuringDrain(
        sessionID: UUID,
        activeSessionID: UUID,
        isStopping: Bool,
        drainingSessionID: UUID?
    ) -> Bool {
        sessionID == activeSessionID && (!isStopping || sessionID == drainingSessionID)
    }

    func shouldAcceptRealtimeCallback(sessionID: UUID) -> Bool {
        Self.shouldAcceptRealtimeCallbackDuringDrain(
            sessionID: sessionID,
            activeSessionID: activeSessionID,
            isStopping: isStopping,
            drainingSessionID: drainingSessionID
        )
    }

    /// Runs `handle` on the main actor for a callback of the current session; `stop()` drains these first.
    nonisolated func deliverCallback(
        sessionID: UUID,
        _ handle: @escaping @MainActor @Sendable (RealtimeSessionStore) -> Void
    ) {
        let callbackDrain = callbackDrain
        callbackDrain.enter()
        Task { @MainActor [weak self] in
            defer { callbackDrain.leave() }
            guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
            handle(self)
        }
    }

    nonisolated func deliverRecognitionFailure(_ error: Error, sessionID: UUID, context: String) {
        let callbackDrain = callbackDrain
        callbackDrain.untrackedMainActorTask { [weak self] in
            guard let self, shouldAcceptRealtimeCallback(sessionID: sessionID) else { return }
            await handleRuntimeFailure(error, context: context)
        }
    }

    nonisolated func autosaveHistoryIfSegmentCompleted(_ completedAudioSegment: Bool) {
        guard completedAudioSegment else { return }
        Task { @MainActor [weak self] in
            self?.autosaveRealtimeHistoryIfNeeded()
        }
    }
}

extension RealtimeSessionStore: RealtimeLiveSpeechTranscriberDelegate {
    nonisolated func realtimeLiveSpeechTranscriber(
        _: RealtimeLiveSpeechTranscriber,
        sessionID: UUID,
        didRecognize result: RealtimeRecognitionResult
    ) {
        deliverCallback(sessionID: sessionID) { $0.handleRecognized(result) }
    }

    nonisolated func realtimeLiveSpeechTranscriber(
        _: RealtimeLiveSpeechTranscriber,
        sessionID: UUID,
        didFail error: Error
    ) {
        deliverRecognitionFailure(error, sessionID: sessionID, context: "speech")
    }
}

#if os(iOS)
    extension RealtimeSessionStore: RealtimeGeminiTranscribeRecognizerDelegate {
        nonisolated func realtimeGeminiTranscribeRecognizer(
            _: RealtimeGeminiTranscribeRecognizer,
            sessionID: UUID,
            didRecognize result: RealtimeRecognitionResult
        ) {
            deliverCallback(sessionID: sessionID) {
                $0.noteGeminiTranscribeSpeech()
                $0.handleRecognized(result)
            }
        }

        nonisolated func realtimeGeminiTranscribeRecognizer(
            _: RealtimeGeminiTranscribeRecognizer,
            sessionID: UUID,
            didFail error: Error
        ) {
            deliverRecognitionFailure(error, sessionID: sessionID, context: "geminiTranscribe")
        }
    }
#endif

#if arch(arm64) && canImport(FluidAudio)
    extension RealtimeSessionStore: RealtimeFluidAudioRecognizerDelegate {
        nonisolated func realtimeFluidAudioRecognizer(
            _: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didRecognize result: RealtimeRecognitionResult
        ) {
            deliverCallback(sessionID: sessionID) { $0.handleRecognized(result) }
        }

        nonisolated func realtimeFluidAudioRecognizer(
            _: RealtimeFluidAudioRecognizer,
            sessionID: UUID,
            didFail error: Error
        ) {
            deliverRecognitionFailure(error, sessionID: sessionID, context: "fluidAudio")
        }
    }
#endif

#if os(macOS)
    extension RealtimeSessionStore: RealtimeSystemAudioCaptureDelegate {
        nonisolated func realtimeSystemAudioCapture(
            _ capture: RealtimeSystemAudioCapture,
            didOutput buffer: AVAudioPCMBuffer
        ) {
            if capture === secondarySystemAudioCapture {
                autosaveHistoryIfSegmentCompleted(secondaryAudioHistoryRecorder.append(buffer))
                return
            }

            realtimePipelineAudioFanout.append(buffer)
            autosaveHistoryIfSegmentCompleted(audioHistoryRecorder.append(buffer))
        }

        nonisolated func realtimeSystemAudioCapture(
            _ capture: RealtimeSystemAudioCapture,
            didReceiveAudioSampleCount count: Int,
            level: Float?
        ) {
            guard capture === systemAudioCapture else { return }
            Task { @MainActor [weak self] in
                self?.updateAudioSampleCount(count, level: level)
            }
        }

        nonisolated func realtimeSystemAudioCapture(_ capture: RealtimeSystemAudioCapture, didFail error: Error) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if capture === self.secondarySystemAudioCapture {
                    await self.handleSecondaryAudioFailure(error, source: .macAudio)
                } else {
                    await self.handleRuntimeFailure(error, context: "systemAudio")
                }
            }
        }
    }
#endif

extension RealtimeSessionStore: RealtimeMicrophoneAudioCaptureDelegate {
    nonisolated func realtimeMicrophoneAudioCapture(
        _ capture: RealtimeMicrophoneAudioCapture,
        didOutput sampleBuffer: CMSampleBuffer
    ) {
        #if os(macOS)
            if capture === secondaryMicrophoneAudioCapture {
                autosaveHistoryIfSegmentCompleted(secondaryAudioHistoryRecorder.append(sampleBuffer))
                return
            }
            realtimePipelineAudioFanout.append(sampleBuffer)
        #else
            activeRecognizer.append(sampleBuffer)
        #endif
        autosaveHistoryIfSegmentCompleted(audioHistoryRecorder.append(sampleBuffer))
    }

    nonisolated func realtimeMicrophoneAudioCapture(
        _ capture: RealtimeMicrophoneAudioCapture,
        didOutput pcmBuffer: AVAudioPCMBuffer
    ) {
        // Recognition first; the capture tap delivers a fresh buffer, so AAC encoding can
        // run on the recorder's queue instead of the realtime audio thread.
        #if os(macOS)
            if capture === secondaryMicrophoneAudioCapture {
                autosaveHistoryIfSegmentCompleted(secondaryAudioHistoryRecorder.append(pcmBuffer))
                return
            }
            realtimePipelineAudioFanout.append(pcmBuffer)
        #else
            activeRecognizer.append(pcmBuffer)
        #endif
        audioHistoryRecorder.enqueue(pcmBuffer) { [weak self] in
            Task { @MainActor [weak self] in
                self?.autosaveRealtimeHistoryIfNeeded()
            }
        }
    }

    #if os(iOS)
        /// Feeds audio recorded on the watch into the running session.
        public nonisolated func appendAppleWatchAudio(_ rawBuffer: AVAudioPCMBuffer) {
            let pcmBuffer = appleWatchAudioConditioner.process(rawBuffer) ?? rawBuffer
            activeRecognizer.append(pcmBuffer)
            audioHistoryRecorder.enqueue(pcmBuffer) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.autosaveRealtimeHistoryIfNeeded()
                }
            }
        }
    #endif

    nonisolated func realtimeMicrophoneAudioCapture(
        _ capture: RealtimeMicrophoneAudioCapture,
        didReceiveAudioSampleCount count: Int,
        level: Float?,
        rawLevel: Float?
    ) {
        #if os(macOS)
            guard capture === microphoneAudioCapture else { return }
        #endif
        Task { @MainActor [weak self] in
            guard let self, self.isRunning, !self.isPaused else { return }
            if let rawLevel {
                self.inputLevel.updateFaintLevel(decibels: rawLevel)
            }
            self.updateAudioSampleCount(count, level: level)
        }
    }

    nonisolated func realtimeMicrophoneAudioCapture(_ capture: RealtimeMicrophoneAudioCapture, didFail error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            #if os(macOS)
                if capture === self.secondaryMicrophoneAudioCapture {
                    await self.handleSecondaryAudioFailure(error, source: .microphone)
                    return
                }
            #endif
            await self.handleRuntimeFailure(error, context: "microphone")
        }
    }
}
