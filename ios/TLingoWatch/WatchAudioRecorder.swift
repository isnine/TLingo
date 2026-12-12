import AVFoundation

/// Records the watch microphone as 16 kHz mono Int16 chunks.
final nonisolated class WatchAudioRecorder {
    private let engine = AVAudioEngine()

    func start(onChunk: @escaping @Sendable (Data) -> Void, onLevel: @escaping @Sendable (Float) -> Void) throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record)
        try audioSession.setActive(true)

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: WatchRealtimeAudio.sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CocoaError(.featureUnsupported)
        }

        var pending = Data()
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                let count = Int(buffer.frameLength)
                let sum = (0 ..< count).reduce(Float(0)) { $0 + samples[$1] * samples[$1] }
                onLevel((sum / Float(count)).squareRoot())
            }
            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var isConsumed = false
            converter.convert(to: output, error: nil) { _, status in
                status.pointee = isConsumed ? .noDataNow : .haveData
                isConsumed = true
                return buffer
            }
            guard let samples = output.int16ChannelData?[0] else { return }
            pending.append(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
            while pending.count >= WatchRealtimeAudio.chunkByteCount {
                onChunk(Data(pending.prefix(WatchRealtimeAudio.chunkByteCount)))
                pending = Data(pending.dropFirst(WatchRealtimeAudio.chunkByteCount))
            }
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
