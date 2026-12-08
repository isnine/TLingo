//
//  RealtimeMicrophoneSignalConditionerTests.swift
//  ShareCoreTests
//

import AVFoundation
import Foundation
import Testing

@testable import ShareCore

@Suite("RealtimeMicrophoneSignalConditioner")
struct RealtimeMicrophoneSignalConditionerTests {
    private let sampleRate: Double = 16000
    private let chunkSize = 512

    @Test("Boosts quiet speech, and ultra-quiet -50 dBFS speech by at least 18 dB, without clipping")
    func boostsQuietSpeechWithoutClipping() {
        let quiet = boostedTail(inputRMS: 0.01) // -40 dBFS

        #expect(quiet.gainDB >= 12.0)
        #expect(quiet.conditioner.currentGain > 5.0)
        #expect(quiet.conditioner.lastInputDecibels > -42.0 && quiet.conditioner.lastInputDecibels < -38.0)
        #expect(quiet.peak < 1.0)

        let ultraQuiet = boostedTail(inputRMS: pow(10.0, -50.0 / 20.0)) // ~0.00316

        #expect(ultraQuiet.gainDB >= 18.0)
        #expect(ultraQuiet.conditioner.currentGain > 10.0)
        #expect(ultraQuiet.peak < 1.0)
    }

    @Test("Attenuates low-frequency rumble below high-pass cutoff")
    func attenuatesLowFrequencyRumble() {
        let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
        // -48 dBFS 30 Hz rumble falls below the speech gate after 80 Hz HPF, so AGC stays at unity.
        let inputRMS: Float = pow(10.0, -48.0 / 20.0)
        var samples = makeSineWave(frequency: 30, rms: inputRMS, duration: 1.0)

        let steadyStart = Int(sampleRate * 0.25)
        let measuredInputRMS = rms(of: samples[steadyStart...])
        processInChunks(conditioner, samples: &samples)
        let outputRMS = rms(of: samples[steadyStart...])

        let attenuationDB = 20 * log10(measuredInputRMS / max(outputRMS, 1e-9))
        #expect(attenuationDB >= 12.0)
        #expect(conditioner.currentGain <= 1.05)
    }

    @Test("Does not amplify room noise below speech threshold")
    func doesNotAmplifyRoomNoise() {
        let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
        let noiseRMS: Float = pow(10.0, -65.0 / 20.0)
        var samples = makeDeterministicNoise(rms: noiseRMS, duration: 2.0)

        processInChunks(conditioner, samples: &samples)

        #expect(conditioner.currentGain <= 1.05)
    }

    @Test("Converges to elevated stationary noise floor without staying stuck at max gain")
    func convergesToHigherStationaryNoiseFloor() {
        for (decibels, expectedMinFloor) in [(-50.0 as Float, 0.002 as Float), (-45.0 as Float, 0.004 as Float)] {
            let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
            let noiseRMS: Float = pow(10.0, decibels / 20.0)
            var samples = makeDeterministicNoise(rms: noiseRMS, duration: 12.0)

            processInChunks(conditioner, samples: &samples)

            #expect(conditioner.noiseFloorRMS > expectedMinFloor)
            #expect(conditioner.currentGain < 1.15)
        }
    }

    @Test("Soft-limits loud and overdriven signals within [-1, 1]")
    func softLimitsLoudAndOverdrivenSignals() {
        let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
        var normalLoud = makeSineWave(frequency: 440, rms: 0.5, duration: 0.5)
        processInChunks(conditioner, samples: &normalLoud)
        #expect(abs(conditioner.currentGain - 1.0) < 0.01)

        var overdriven = makeSineWave(frequency: 440, rms: 1.4, duration: 0.5)
        processInChunks(conditioner, samples: &overdriven)

        #expect(overdriven.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        #expect(abs(conditioner.currentGain - 1.0) < 0.01)
    }

    @Test("Quickly pulls gain back down when loud speech follows quiet speech")
    func quicklyAttacksOnQuietToLoudTransition() {
        let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
        var quietSamples = makeSineWave(frequency: 440, rms: 0.01, duration: 1.5)
        processInChunks(conditioner, samples: &quietSamples)
        #expect(conditioner.currentGain > 5.0)

        var loudSamples = makeSineWave(frequency: 440, rms: 0.5, duration: 0.12)
        processInChunks(conditioner, samples: &loudSamples)

        #expect(conditioner.currentGain < 1.3)
        #expect(loudSamples.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
    }

    @Test("Quantizes conditioned Float32 buffer to Int16 with clamping")
    func quantizesFloatToInt16() throws {
        func monoFormat(_ commonFormat: AVAudioCommonFormat) throws -> AVAudioFormat {
            try #require(AVAudioFormat(
                commonFormat: commonFormat,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false
            ))
        }
        let floatFormat = try monoFormat(.pcmFormatFloat32)
        let int16Format = try monoFormat(.pcmFormatInt16)
        let source = try #require(AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: 4))
        source.frameLength = 4
        let ptr = try #require(source.floatChannelData?[0])
        for (index, value) in [Float(0.0), 0.5, 1.5, -1.5].enumerated() {
            ptr[index] = value
        }

        let quantized = try #require(
            RealtimeMicrophoneSignalConditioner.quantizeFloatToInt16(source, targetFormat: int16Format)
        )
        let out = try #require(quantized.int16ChannelData?[0])
        #expect(out[0] == 0)
        #expect(abs(Int(out[1]) - Int(Int16.max / 2)) <= 1)
        #expect(out[2] == Int16.max)
        #expect(out[3] == -Int16.max)
    }

    /// Conditions 1.5 s of a 440 Hz tone and measures the gain over its last 0.5 s and the overall peak.
    private func boostedTail(
        inputRMS: Float
    ) -> (conditioner: RealtimeMicrophoneSignalConditioner, gainDB: Float, peak: Float) {
        let conditioner = RealtimeMicrophoneSignalConditioner(sampleRate: sampleRate)
        var samples = makeSineWave(frequency: 440, rms: inputRMS, duration: 1.5)
        let tailStart = samples.count - Int(sampleRate * 0.5)
        processInChunks(conditioner, samples: &samples)
        let gainDB = 20 * log10(rms(of: samples[tailStart...]) / inputRMS)
        return (conditioner, gainDB, samples.map { abs($0) }.max() ?? 0)
    }

    private func processInChunks(_ conditioner: RealtimeMicrophoneSignalConditioner, samples: inout [Float]) {
        samples.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = min(chunkSize, buffer.count - offset)
                conditioner.process(baseAddress.advanced(by: offset), count: count)
                offset += count
            }
        }
    }

    private func makeSineWave(frequency: Double, rms targetRMS: Float, duration: TimeInterval) -> [Float] {
        let count = Int(sampleRate * duration)
        let amplitude = targetRMS * sqrt(2.0)
        return (0 ..< count).map { index in
            let phase = 2.0 * Double.pi * frequency * Double(index) / sampleRate
            return amplitude * Float(sin(phase))
        }
    }

    private func makeDeterministicNoise(rms targetRMS: Float, duration: TimeInterval) -> [Float] {
        let count = Int(sampleRate * duration)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var raw: [Float] = []
        raw.reserveCapacity(count)
        for _ in 0 ..< count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let unit = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: state >> 32))) / Float(Int32.max)
            raw.append(unit)
        }
        let currentRMS = rms(of: raw[...])
        let scale = targetRMS / max(currentRMS, 1e-9)
        return raw.map { $0 * scale }
    }

    private func rms(of slice: ArraySlice<Float>) -> Float {
        guard !slice.isEmpty else { return 0 }
        let sumSquares = slice.reduce(0.0) { $0 + Double($1) * Double($1) }
        return Float(sqrt(sumSquares / Double(slice.count)))
    }
}

@MainActor
@Suite("RealtimeInputLevel")
struct RealtimeInputLevelTests {
    @Test("AGC boost does not mask faint-speech hint when pre-AGC level is provided")
    func agcDoesNotMaskFaintHint() {
        let level = RealtimeInputLevel()
        let start = Date()

        for step in 0 ... 8 {
            let now = start.addingTimeInterval(Double(step) * 0.5)
            level.update(decibels: -20, now: now)
            level.updateFaintLevel(decibels: -48, now: now)
        }

        #expect(level.fraction > 0.8)
        #expect(level.isFaint == true)

        level.update(decibels: -18, now: start.addingTimeInterval(4.5))
        level.updateFaintLevel(decibels: -30, now: start.addingTimeInterval(4.5))
        #expect(level.isFaint == false)
    }

    @Test("Triggers faint hint down to -55 dBFS but stays off for -65 dBFS silence")
    func triggersDownToMinus55ButIgnoresSilence() {
        let level = RealtimeInputLevel()
        let start = Date()

        let phases: [(decibels: Float, start: TimeInterval, faint: Bool)] = [
            (-65, 0, false),
            (-55, 5, true),
        ]
        for (decibels, phaseStart, faint) in phases {
            for step in 0 ... 8 {
                let now = start.addingTimeInterval(phaseStart + Double(step) * 0.5)
                level.updateFaintLevel(decibels: decibels, now: now)
            }
            #expect(level.isFaint == faint, "\(decibels) dBFS")
        }
    }
}
