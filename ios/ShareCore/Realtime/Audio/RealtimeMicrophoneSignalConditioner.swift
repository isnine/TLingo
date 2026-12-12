import AVFoundation
import Foundation

/// Conditions mono Float32 microphone speech before Int16 quantization:
/// 80 Hz high-pass filtering, noise-floor-gated smooth AGC, and soft peak limiting.
final class RealtimeMicrophoneSignalConditioner: @unchecked Sendable {
    struct Configuration: Sendable {
        var highPassCutoffHz: Double = 80
        var targetSpeechRMS: Float = 0.12
        var maxGain: Float = 16.0
        var minGain: Float = 1.0
        var initialNoiseFloorRMS: Float = 0.00056
        var minimumNoiseFloorRMS: Float = 0.0002
        var maximumNoiseFloorRMS: Float = 0.02
        var absoluteSpeechFloorRMS: Float = 0.00045
        var speechOverNoiseRatio: Float = 1.8
        var boostTimeConstant: Double = 0.06
        var attackTimeConstant: Double = 0.025
        var releaseTimeConstant: Double = 1.8
        var limiterThreshold: Float = 0.85

        init() {}
    }

    private static let noiseMinWindowDuration: Double = 2.0

    let sampleRate: Double
    let configuration: Configuration

    private(set) var currentGain: Float
    private(set) var noiseFloorRMS: Float
    private(set) var lastInputDecibels: Float = -160

    private let b0: Double
    private let b1: Double
    private let b2: Double
    private let a1: Double
    private let a2: Double
    private var z1: Double = 0
    private var z2: Double = 0
    private var windowMinRMS: Float = .greatestFiniteMagnitude
    private var windowElapsed: Double = 0

    init(sampleRate: Double = 16000, configuration: Configuration = Configuration()) {
        let safeSampleRate = max(sampleRate, 1000)
        self.sampleRate = safeSampleRate
        self.configuration = configuration
        self.currentGain = configuration.minGain
        self.noiseFloorRMS = min(
            configuration.maximumNoiseFloorRMS,
            max(configuration.minimumNoiseFloorRMS, configuration.initialNoiseFloorRMS)
        )

        let clampedCutoff = min(max(configuration.highPassCutoffHz, 1), safeSampleRate * 0.45)
        let omega = 2.0 * Double.pi * clampedCutoff / safeSampleRate
        let cosW = cos(omega)
        let sinW = sin(omega)
        // 2nd-order Butterworth Q = 1 / sqrt(2)
        let alpha = sinW / sqrt(2.0)
        let a0 = 1.0 + alpha

        b0 = ((1.0 + cosW) * 0.5) / a0
        b1 = -(1.0 + cosW) / a0
        b2 = ((1.0 + cosW) * 0.5) / a0
        a1 = (-2.0 * cosW) / a0
        a2 = (1.0 - alpha) / a0
    }

    func process(_ samples: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }

        var sumSquares: Double = 0
        for index in 0 ..< count {
            let raw = samples[index]
            let x = raw.isFinite ? Double(raw) : 0
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            let filtered = Float(y)
            samples[index] = filtered
            sumSquares += y * y
        }

        let rms = Float(sqrt(sumSquares / Double(count)))
        lastInputDecibels = Float(20.0 * log10(max(Double(rms), 0.000_001)))
        let dt = Double(count) / sampleRate

        if rms < noiseFloorRMS {
            let alpha = Float(1.0 - exp(-dt / 0.3))
            noiseFloorRMS += alpha * (rms - noiseFloorRMS)
        } else if rms < noiseFloorRMS * configuration.speechOverNoiseRatio {
            let alpha = Float(1.0 - exp(-dt / 4.0))
            noiseFloorRMS += alpha * (rms - noiseFloorRMS)
        }

        // Minimum-statistics tracking prevents noiseFloorRMS from stalling below elevated ambient noise.
        windowMinRMS = min(windowMinRMS, rms)
        windowElapsed += dt
        if windowElapsed >= Self.noiseMinWindowDuration {
            if windowMinRMS > noiseFloorRMS {
                noiseFloorRMS += 0.65 * (windowMinRMS - noiseFloorRMS)
            }
            windowMinRMS = .greatestFiniteMagnitude
            windowElapsed = 0
        }

        noiseFloorRMS = min(
            configuration.maximumNoiseFloorRMS,
            max(configuration.minimumNoiseFloorRMS, noiseFloorRMS)
        )

        let snrRatio = rms / max(noiseFloorRMS, 1e-9)
        let rampFloor: Float = 1.3
        let snrSpan = max(configuration.speechOverNoiseRatio - rampFloor, 0.01)
        let snrFactor: Float = if rms > configuration.absoluteSpeechFloorRMS {
            min(1.0, max(0.0, (snrRatio - rampFloor) / snrSpan))
        } else {
            0.0
        }
        let isSpeechActive = snrFactor > 0
        let desiredGain: Float
        if isSpeechActive {
            let targetGain = min(
                configuration.maxGain,
                max(configuration.minGain, configuration.targetSpeechRMS / rms)
            )
            desiredGain = configuration.minGain + snrFactor * (targetGain - configuration.minGain)
        } else {
            desiredGain = configuration.minGain
        }

        let tau: Double = if desiredGain < currentGain {
            isSpeechActive ? configuration.attackTimeConstant : configuration.releaseTimeConstant
        } else {
            configuration.boostTimeConstant
        }
        let sampleAlpha = Float(1.0 - exp(-1.0 / (sampleRate * max(tau, 1e-6))))
        let threshold = configuration.limiterThreshold

        for index in 0 ..< count {
            currentGain += sampleAlpha * (desiredGain - currentGain)
            let scaled = samples[index] * currentGain
            samples[index] = Self.softLimit(scaled, threshold: threshold)
        }
    }

    static func quantizeFloatToInt16(
        _ source: AVAudioPCMBuffer,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frameCount = source.frameLength
        guard frameCount > 0,
              let destination = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCount)
        else {
            return nil
        }
        guard quantizeFloatToInt16(source, into: destination) else {
            return nil
        }
        return destination
    }

    static func quantizeFloatToInt16(
        _ source: AVAudioPCMBuffer,
        into destination: AVAudioPCMBuffer
    ) -> Bool {
        let frameCount = source.frameLength
        guard frameCount > 0,
              frameCount <= destination.frameCapacity,
              let floatSamples = source.floatChannelData?[0],
              let int16Samples = destination.int16ChannelData?[0]
        else {
            return false
        }

        destination.frameLength = frameCount
        let scale = Float(Int16.max)
        for index in 0 ..< Int(frameCount) {
            let sample = floatSamples[index]
            let clamped = sample.isFinite ? min(1.0, max(-1.0, sample)) : 0
            int16Samples[index] = Int16((clamped * scale).rounded())
        }
        return true
    }

    private static func softLimit(_ sample: Float, threshold: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let magnitude = abs(sample)
        guard magnitude > threshold else { return sample }
        let headroom = max(1.0 - threshold, 1e-4)
        let compressed = threshold + headroom * tanh((magnitude - threshold) / headroom)
        return sample >= 0 ? compressed : -compressed
    }
}

#if os(iOS)
    /// Gives audio recorded on Apple Watch the same conditioning as the iPhone microphone.
    final class RealtimeWatchAudioConditioner: @unchecked Sendable {
        private static let levelLogInterval = 50

        private let lock = NSLock()
        private var conditioner = RealtimeMicrophoneSignalConditioner()
        private var bufferCount = 0

        func reset() {
            lock.withLock {
                conditioner = RealtimeMicrophoneSignalConditioner()
                bufferCount = 0
            }
        }

        func process(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0,
                  let int16Samples = buffer.int16ChannelData?[0],
                  let floatFormat = AVAudioFormat(
                      commonFormat: .pcmFormatFloat32,
                      sampleRate: buffer.format.sampleRate,
                      channels: 1,
                      interleaved: false
                  ),
                  let floatBuffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: buffer.frameLength),
                  let floatSamples = floatBuffer.floatChannelData?[0]
            else {
                return nil
            }
            floatBuffer.frameLength = buffer.frameLength
            let scale = 1 / Float(Int16.max)
            for index in 0 ..< frameCount {
                floatSamples[index] = Float(int16Samples[index]) * scale
            }
            let (inputDecibels, gain, count) = lock.withLock {
                conditioner.process(floatSamples, count: frameCount)
                bufferCount += 1
                return (conditioner.lastInputDecibels, conditioner.currentGain, bufferCount)
            }
            if count % Self.levelLogInterval == 1 {
                RealtimeLog.log("audio", "watch input=\(Int(inputDecibels))dB gain=\(String(format: "%.1f", gain))")
            }
            return RealtimeMicrophoneSignalConditioner.quantizeFloatToInt16(floatBuffer, targetFormat: buffer.format)
        }
    }
#endif
