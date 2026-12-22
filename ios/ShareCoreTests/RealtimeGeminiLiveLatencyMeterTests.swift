import Foundation
import Testing

@testable import ShareCore

@Suite("RealtimeGeminiLiveLatencyMeter")
struct RealtimeGeminiLiveLatencyMeterTests {
    private func send(_ chunkCount: Int, to meter: inout RealtimeGeminiLiveLatencyMeter, from start: TimeInterval) {
        for index in 1 ... chunkCount {
            meter.noteSent(duration: 0.1, at: start + Double(index) * 0.1)
        }
    }

    @Test("Measures sent audio the server has not answered")
    func measuresUnansweredAudio() {
        var meter = RealtimeGeminiLiveLatencyMeter()
        send(14, to: &meter, from: 0)
        meter.noteSource(at: 1.42)
        send(1, to: &meter, from: 1.4)
        meter.noteProcessed(audioTokenCount: 25)
        #expect(meter.latency.recognitionMilliseconds == 420)
        send(3, to: &meter, from: 1.5)
        meter.noteTranslation(at: 1.82)
        #expect(meter.latency.translationMilliseconds == 820)
    }

    @Test("A pause in the upload is not delay")
    func ignoresUploadPause() {
        var meter = RealtimeGeminiLiveLatencyMeter()
        send(13, to: &meter, from: 0)
        meter.noteProcessed(audioTokenCount: 25)
        send(11, to: &meter, from: 60)
        meter.noteSource(at: 61.1)
        meter.noteProcessed(audioTokenCount: 25)
        #expect(meter.latency.recognitionMilliseconds == 400)
    }

    @Test("A reconnect restarts the audio offsets and keeps the last value")
    func restartsAfterReconnect() {
        var meter = RealtimeGeminiLiveLatencyMeter()
        send(18, to: &meter, from: 0)
        meter.noteProcessed(audioTokenCount: 25)
        meter.noteTranslation(at: 1.8)
        meter.beginConnection()
        meter.noteTranslation(at: 9)
        #expect(meter.latency.translationMilliseconds == 800)
        send(16, to: &meter, from: 10)
        meter.noteProcessed(audioTokenCount: 25)
        meter.noteTranslation(at: 11.6)
        #expect(meter.latency.translationMilliseconds == 600)
    }
}
