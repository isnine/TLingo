#if arch(arm64) && canImport(FluidAudio)
    import Foundation

    /// Detects speaker pauses from processed audio energy. Levels are relative to recent speech so
    /// quiet microphones and loud media both work without a fixed threshold.
    struct RealtimeSpeechPauseDetector {
        static let minimumPauseDuration: TimeInterval = 0.6
        private static let silenceFloorRMS: Float = 0.002
        private static let relativeSilenceRatio: Float = 0.2
        private static let speechLevelHalfLife: TimeInterval = 3

        private var speechLevel: Float = 0
        private var silenceStartOffset: TimeInterval?
        private var hasReportedCurrentPause = false

        /// Returns true once per silence run, after the run outlasts both the minimum pause and the
        /// model's decode latency so words spoken before the pause have been emitted.
        mutating func process(
            rms: Float,
            startOffset: TimeInterval,
            endOffset: TimeInterval,
            decodeLatency: TimeInterval
        ) -> Bool {
            let decay = Float(pow(0.5, max(0, endOffset - startOffset) / Self.speechLevelHalfLife))
            speechLevel = max(rms, speechLevel * decay)
            guard rms < max(Self.silenceFloorRMS, speechLevel * Self.relativeSilenceRatio) else {
                silenceStartOffset = nil
                hasReportedCurrentPause = false
                return false
            }
            let silenceStart = silenceStartOffset ?? startOffset
            silenceStartOffset = silenceStart
            guard !hasReportedCurrentPause,
                  endOffset - silenceStart >= max(Self.minimumPauseDuration, decodeLatency)
            else {
                return false
            }
            hasReportedCurrentPause = true
            return true
        }
    }

    /// Segments continuous audio into utterance windows for Cohere Transcribe 2 Nano pseudo-streaming.
    struct CoherePseudoStreamingBuffer: Sendable {
        enum Action: Equatable {
            case commit(samples: [Float], endOffset: TimeInterval, reason: RealtimeRecognitionBoundaryReason)
        }

        static let sampleRate = 16000
        static let frameSampleCount = 1600
        static let preRollSampleCount = 4800
        static let speechStartFloorRMS: Float = 0.004
        static let minimumDraftSamples = 16000
        static let draftRefreshIntervalSamples = 24000
        static let minimumCommitSamples = 4000
        static let softWindowCutSamples = 20 * 16000
        static let hardWindowCutSamples = 28 * 16000
        static let dipSearchTrailingWindowFrames = 40
        static let dipMinTrailingKeepFrames = 6
        static let briefDipRatio: Float = 0.30
        static let minimumSoftCutDipFrames = 2
        static let speechLevelHalfLife: TimeInterval = 3

        private var preRollFrames: [[Float]] = []
        private var preRollFrameRMS: [Float] = []
        private var preRollTotalSamples = 0
        private var utteranceSamples: [Float] = []
        private var utteranceFrameRMS: [Float] = []
        private var utteranceFrameLengths: [Int] = []
        private var utteranceStartSample = 0
        private var totalProcessedSamples = 0
        private var hasSpeechInUtterance = false
        private var samplesAtLastDraft = 0
        private var pauseDetector = RealtimeSpeechPauseDetector()
        private var recentSpeechLevel: Float = 0
        private var pendingResidualSamples: [Float] = []
        private var consecutiveDipFrames = 0

        var currentAudioOffset: TimeInterval {
            Double(totalProcessedSamples + pendingResidualSamples.count) / Double(Self.sampleRate)
        }

        mutating func appendSamples(_ samples: [Float]) -> [Action] {
            guard !samples.isEmpty else { return [] }
            pendingResidualSamples.append(contentsOf: samples)
            var actions: [Action] = []
            var offset = 0
            while pendingResidualSamples.count - offset >= Self.frameSampleCount {
                let end = offset + Self.frameSampleCount
                let frame = Array(pendingResidualSamples[offset ..< end])
                offset = end
                if let action = appendFrame(frame) {
                    actions.append(action)
                }
            }
            if offset > 0 {
                pendingResidualSamples.removeFirst(offset)
            }
            return actions
        }

        mutating func appendFrame(_ frame: [Float]) -> Action? {
            guard !frame.isEmpty else { return nil }
            let rms = Self.rms(of: frame)
            let frameDuration = Double(frame.count) / Double(Self.sampleRate)
            let decay = Float(pow(0.5, max(0, frameDuration) / Self.speechLevelHalfLife))
            recentSpeechLevel = max(rms, recentSpeechLevel * decay)

            let frameStart = Double(totalProcessedSamples) / Double(Self.sampleRate)
            totalProcessedSamples += frame.count
            let frameEnd = Double(totalProcessedSamples) / Double(Self.sampleRate)

            guard hasSpeechInUtterance else {
                appendPreRollFrame(frame, rms: rms, frameStart: frameStart, frameEnd: frameEnd)
                return nil
            }

            utteranceSamples.append(contentsOf: frame)
            utteranceFrameRMS.append(rms)
            utteranceFrameLengths.append(frame.count)

            let isPause = pauseDetector.process(
                rms: rms,
                startOffset: frameStart,
                endOffset: frameEnd,
                decodeLatency: 0
            )
            if isPause {
                let committed = utteranceSamples
                clearUtterance(seedingPreRollWith: frame, rms: rms)
                guard committed.count >= Self.minimumCommitSamples else { return nil }
                return .commit(samples: committed, endOffset: frameEnd, reason: .pause)
            }

            let isDip = rms < max(Self.speechStartFloorRMS, recentSpeechLevel * Self.briefDipRatio)
            consecutiveDipFrames = isDip ? consecutiveDipFrames + 1 : 0
            if utteranceSamples.count >= Self.softWindowCutSamples,
               consecutiveDipFrames >= Self.minimumSoftCutDipFrames
            {
                let committed = utteranceSamples
                clearUtterance(seedingPreRollWith: frame, rms: rms)
                guard committed.count >= Self.minimumCommitSamples else { return nil }
                return .commit(samples: committed, endOffset: frameEnd, reason: .lengthFallback)
            }

            if utteranceSamples.count >= Self.hardWindowCutSamples {
                return splitAtLowestEnergyDip(fallbackEndOffset: frameEnd)
            }

            return nil
        }

        mutating func takeDraftIfDue() -> (samples: [Float], endOffset: TimeInterval)? {
            let newSamples = utteranceSamples.count - samplesAtLastDraft
            guard hasSpeechInUtterance,
                  utteranceSamples.count >= Self.minimumDraftSamples,
                  samplesAtLastDraft == 0 || newSamples >= Self.draftRefreshIntervalSamples
            else {
                return nil
            }
            samplesAtLastDraft = utteranceSamples.count
            let endOffset = Double(utteranceStartSample + utteranceSamples.count) / Double(Self.sampleRate)
            return (utteranceSamples, endOffset)
        }

        mutating func finish() -> Action? {
            if !pendingResidualSamples.isEmpty {
                let residual = pendingResidualSamples
                pendingResidualSamples.removeAll()
                let rms = Self.rms(of: residual)
                totalProcessedSamples += residual.count
                if hasSpeechInUtterance {
                    utteranceSamples.append(contentsOf: residual)
                    utteranceFrameRMS.append(rms)
                    utteranceFrameLengths.append(residual.count)
                } else if rms >= max(Self.speechStartFloorRMS, recentSpeechLevel * 0.2) {
                    hasSpeechInUtterance = true
                    utteranceSamples = preRollFrames.flatMap { $0 } + residual
                    utteranceStartSample = max(0, totalProcessedSamples - utteranceSamples.count)
                }
            }
            defer {
                clearUtterance(seedingPreRollWith: nil, rms: 0)
            }
            guard hasSpeechInUtterance, utteranceSamples.count >= Self.minimumCommitSamples else {
                return nil
            }
            let endOffset = Double(utteranceStartSample + utteranceSamples.count) / Double(Self.sampleRate)
            return .commit(samples: utteranceSamples, endOffset: endOffset, reason: .terminal)
        }

        private mutating func appendPreRollFrame(
            _ frame: [Float],
            rms: Float,
            frameStart: TimeInterval,
            frameEnd: TimeInterval
        ) {
            preRollFrames.append(frame)
            preRollFrameRMS.append(rms)
            preRollTotalSamples += frame.count
            while preRollTotalSamples > Self.preRollSampleCount, preRollFrames.count > 1 {
                let removed = preRollFrames.removeFirst()
                preRollFrameRMS.removeFirst()
                preRollTotalSamples -= removed.count
            }
            guard rms >= max(Self.speechStartFloorRMS, recentSpeechLevel * 0.2) else {
                return
            }
            hasSpeechInUtterance = true
            utteranceSamples = preRollFrames.flatMap { $0 }
            utteranceFrameRMS = preRollFrameRMS
            utteranceFrameLengths = preRollFrames.map(\.count)
            utteranceStartSample = max(0, totalProcessedSamples - utteranceSamples.count)
            preRollFrames.removeAll(keepingCapacity: true)
            preRollFrameRMS.removeAll(keepingCapacity: true)
            preRollTotalSamples = 0
            samplesAtLastDraft = 0
            consecutiveDipFrames = 0
            pauseDetector = RealtimeSpeechPauseDetector()
            _ = pauseDetector.process(rms: rms, startOffset: frameStart, endOffset: frameEnd, decodeLatency: 0)
        }

        private mutating func clearUtterance(seedingPreRollWith frame: [Float]?, rms: Float) {
            utteranceSamples.removeAll(keepingCapacity: true)
            utteranceFrameRMS.removeAll(keepingCapacity: true)
            utteranceFrameLengths.removeAll(keepingCapacity: true)
            hasSpeechInUtterance = false
            samplesAtLastDraft = 0
            consecutiveDipFrames = 0
            pauseDetector = RealtimeSpeechPauseDetector()
            if let frame {
                preRollFrames = [frame]
                preRollFrameRMS = [rms]
                preRollTotalSamples = frame.count
            } else {
                preRollFrames.removeAll(keepingCapacity: true)
                preRollFrameRMS.removeAll(keepingCapacity: true)
                preRollTotalSamples = 0
            }
        }

        private mutating func splitAtLowestEnergyDip(fallbackEndOffset: TimeInterval) -> Action? {
            let totalFrames = utteranceFrameRMS.count
            let searchStart = max(1, totalFrames - Self.dipSearchTrailingWindowFrames)
            let searchEnd = max(searchStart + 1, totalFrames - Self.dipMinTrailingKeepFrames)
            var bestFrame = searchStart
            var lowestRMS = Float.greatestFiniteMagnitude
            if searchStart < searchEnd, searchEnd <= totalFrames {
                for index in searchStart ..< searchEnd where utteranceFrameRMS[index] < lowestRMS {
                    lowestRMS = utteranceFrameRMS[index]
                    bestFrame = index
                }
            }
            let cutSampleCount = utteranceFrameLengths.prefix(bestFrame).reduce(0, +)
            guard cutSampleCount >= Self.minimumCommitSamples, cutSampleCount < utteranceSamples.count else {
                let committed = utteranceSamples
                clearUtterance(seedingPreRollWith: nil, rms: 0)
                guard committed.count >= Self.minimumCommitSamples else { return nil }
                return .commit(samples: committed, endOffset: fallbackEndOffset, reason: .lengthFallback)
            }

            let prefix = Array(utteranceSamples[..<cutSampleCount])
            let suffix = Array(utteranceSamples[cutSampleCount...])
            let cutOffset = Double(utteranceStartSample + cutSampleCount) / Double(Self.sampleRate)

            utteranceSamples = suffix
            utteranceFrameRMS = Array(utteranceFrameRMS.dropFirst(bestFrame))
            utteranceFrameLengths = Array(utteranceFrameLengths.dropFirst(bestFrame))
            utteranceStartSample += cutSampleCount
            hasSpeechInUtterance = !suffix.isEmpty
            samplesAtLastDraft = 0
            consecutiveDipFrames = 0
            pauseDetector = RealtimeSpeechPauseDetector()

            return .commit(samples: prefix, endOffset: cutOffset, reason: .lengthFallback)
        }

        private static func rms(of samples: [Float]) -> Float {
            guard !samples.isEmpty else { return 0 }
            let squareSum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
            return Float(sqrt(squareSum / Double(samples.count)))
        }
    }
#endif
