#if (DEBUG || TLINGO_LOCAL_DEVICE_BENCHMARK) && os(iOS) && arch(arm64) && canImport(FluidAudio)
    import AVFoundation
    import CoreML
    import Darwin
    import FluidAudio
    import Foundation
    import QuartzCore

    enum DeviceRealtimeBenchmark {
        struct Sample: Encodable {
            let wallSeconds: Double
            let inputAudioSeconds: Double
            let processedAudioSeconds: Double
            let pendingChunks: Int
            let footprintMiB: Double?
            let neuralMiB: Double?
            let transcriptCharacters: Int
            let stableSegments: Int
            let thermalState: Int
        }

        struct Report: Encodable {
            let modelID: String
            let modelWasCached: Bool
            let downloadMs: Double?
            let engineLoadMs: Double
            let audioFileSeconds: Double
            let audioSeconds: Double
            let firstNonemptyRecognitionMs: Double
            let maxBacklogSeconds: Double
            let maxPendingChunks: Int
            let drainMs: Double
            let finalizeMs: Double
            let finalTranscriptCharacters: Int
            let finalTranscript: String
            let footprintBeforeLoadMiB: Double?
            let peakFootprintMiB: Double?
            let diarizer: DiarizerReport?
            let footprintAfterStopMiB: Double?
            let samples: [Sample]
        }

        struct DiarizerReport: Encodable {
            struct Segment: Encodable {
                let speaker: String
                let start: Double
                let end: Double
            }

            let loadMs: Double
            let processMs: [Double]
            let segments: [Segment]
        }

        struct OfflineDiarizerReport: Encodable {
            let footprintBeforeMiB: Double?
            let footprintAfterLoadMiB: Double?
            let peakFootprintMiB: Double?
            let footprintAfterMiB: Double?
            let diarizer: DiarizerReport
        }

        struct LifecycleReport: Encodable {
            let footprintBeforeLoadMiB: Double?
            let initial: Report
            let restart: Report
            let footprintAfterPurgeMiB: Double?
        }

        static func runLifecycle(modelID: String, seconds: Int, allowsDownload: Bool) async throws -> LifecycleReport {
            let baseline = footprintMiB()
            let initial = try await run(modelID: modelID, seconds: seconds, allowsDownload: allowsDownload)
            let restart = try await run(modelID: modelID, seconds: seconds, allowsDownload: false)
            await CohereTranscribeService.shared.purge(reason: "benchmark")
            try await Task.sleep(for: .seconds(2))
            return LifecycleReport(
                footprintBeforeLoadMiB: baseline, initial: initial, restart: restart,
                footprintAfterPurgeMiB: footprintMiB()
            )
        }

        static func run(modelID: String, seconds: Int, allowsDownload: Bool) async throws -> Report {
            let sampleRate = 16000.0
            let baseline = footprintMiB()
            let url = URL.documentsDirectory.appendingPathComponent("debug-realtime-fixture.wav")
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
            guard file.processingFormat.sampleRate == sampleRate, file.processingFormat.channelCount == 1, file.length > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 5120)
            else {
                throw DevicePerformanceError("Use a nonempty mono 16 kHz WAV file.")
            }
            guard let model = RecognitionModelStore.availableModels
                .first(where: { $0.id == modelID && $0.runtime == .fluidAudio })
            else {
                throw DevicePerformanceError("Choose a supported FluidAudio realtime model.")
            }
            let store = RecognitionModelStore.shared
            let cached = await store.isModelCached(model)
            var downloadMs: Double?
            if !cached {
                guard allowsDownload else { throw DevicePerformanceError("Model is not cached; download was not enabled.") }
                let downloadStart = CACurrentMediaTime()
                try await withTaskCancellationHandler {
                    try await store.downloadModel(model)
                } onCancel: {
                    Task { await store.cancelDownload(model) }
                }
                downloadMs = (CACurrentMediaTime() - downloadStart) * 1000
            }
            let collector = Collector()
            let recognizer = RealtimeFluidAudioRecognizer(delegate: collector)
            let loadStart = CACurrentMediaTime()
            try await recognizer.start(model: model, locale: Locale(identifier: "en-US"), sessionID: UUID())
            let loadMs = (CACurrentMediaTime() - loadStart) * 1000
            let diarizer = ProcessInfo.processInfo.arguments.contains("-TLingoDebugDiarizer") ? try await LiveDiarizer() : nil
            let clock = ContinuousClock()
            let audioStart = clock.now
            let wallStart = CACurrentMediaTime()
            var samples = [sample(recognizer, collector: collector, since: wallStart)]
            var suppliedFrames: AVAudioFramePosition = 0
            var maxBacklog = 0.0
            var maxPending = 0
            var nextSample = 15.0
            let totalFrames = AVAudioFramePosition(Double(seconds) * sampleRate)
            let drainMs: Double
            do {
                while suppliedFrames < totalFrames {
                    try Task.checkCancellation()
                    try collector.checkError()
                    if file.framePosition == file.length {
                        file.framePosition = 0
                    }
                    let remaining = min(totalFrames - suppliedFrames, file.length - file.framePosition)
                    try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 5120)))
                    guard buffer.frameLength > 0 else { throw DevicePerformanceError("Audio fixture stopped producing samples.") }
                    suppliedFrames += AVAudioFramePosition(buffer.frameLength)
                    let elapsed = Double(suppliedFrames) / sampleRate
                    try await clock.sleep(until: audioStart.advanced(by: .seconds(elapsed)))
                    recognizer.append(buffer)
                    diarizer?.append(buffer)
                    let diagnostics = recognizer.diagnostics
                    maxBacklog = max(maxBacklog, diagnostics.inputAudioOffset - diagnostics.processedAudioOffset)
                    maxPending = max(maxPending, diagnostics.pendingChunkCount)
                    if elapsed >= nextSample {
                        samples.append(sample(recognizer, collector: collector, since: wallStart))
                        nextSample += 15
                    }
                }
                let drainStart = CACurrentMediaTime()
                while recognizer.diagnostics.processedAudioOffset < Double(seconds) {
                    try collector.checkError()
                    guard CACurrentMediaTime() - drainStart < 30 else {
                        throw DevicePerformanceError("Timed out draining recognition audio.")
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
                drainMs = (CACurrentMediaTime() - drainStart) * 1000
                samples.append(sample(recognizer, collector: collector, since: wallStart))
            } catch {
                await recognizer.stop()
                throw error
            }
            let finalizeStart = CACurrentMediaTime()
            await recognizer.stop()
            let finalizeMs = (CACurrentMediaTime() - finalizeStart) * 1000
            try collector.checkError()
            let final = collector.snapshot
            let diarizerReport = await diarizer?.finish()
            guard let firstText = final.firstTextAt else { throw DevicePerformanceError("No nonempty speech result.") }
            return Report(
                modelID: model.id, modelWasCached: cached, downloadMs: downloadMs, engineLoadMs: loadMs,
                audioFileSeconds: Double(file.length) / sampleRate, audioSeconds: Double(seconds),
                firstNonemptyRecognitionMs: (firstText - wallStart) * 1000,
                maxBacklogSeconds: maxBacklog, maxPendingChunks: maxPending,
                drainMs: drainMs, finalizeMs: finalizeMs,
                finalTranscriptCharacters: final.latest?.visibleText.count ?? 0,
                finalTranscript: final.latest?.visibleText ?? "",
                footprintBeforeLoadMiB: baseline, peakFootprintMiB: footprintMiB(\.ledger_phys_footprint_peak),
                diarizer: diarizerReport,
                footprintAfterStopMiB: footprintMiB(), samples: samples
            )
        }

        private static func sample(
            _ recognizer: RealtimeFluidAudioRecognizer, collector: Collector, since start: Double
        ) -> Sample {
            let diagnostics = recognizer.diagnostics
            let latest = collector.snapshot.latest
            return Sample(
                wallSeconds: CACurrentMediaTime() - start,
                inputAudioSeconds: diagnostics.inputAudioOffset, processedAudioSeconds: diagnostics.processedAudioOffset,
                pendingChunks: diagnostics.pendingChunkCount, footprintMiB: footprintMiB(),
                neuralMiB: footprintMiB(\.ledger_tag_neural_nofootprint),
                transcriptCharacters: latest?.visibleText.count ?? 0, stableSegments: latest?.stableSegments.count ?? 0,
                thermalState: ProcessInfo.processInfo.thermalState.rawValue
            )
        }

        static func runOfflineDiarizer(seconds: Int) async throws -> OfflineDiarizerReport {
            let file = try AVAudioFile(
                forReading: URL.documentsDirectory.appendingPathComponent("debug-realtime-fixture.wav"),
                commonFormat: .pcmFormatFloat32, interleaved: false
            )
            let frames = AVAudioFrameCount(min(file.length, AVAudioFramePosition(seconds * 16000)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
                throw DevicePerformanceError("Could not allocate the audio buffer.")
            }
            try file.read(into: buffer, frameCount: frames)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let before = footprintMiB()
            let configuration = MLModelConfiguration()
            configuration.computeUnits = ProcessInfo.processInfo.arguments.contains("-TLingoDebugDiarizerAll") ? .all : .cpuAndNeuralEngine
            let manager = OfflineDiarizerManager()
            let loadStart = CACurrentMediaTime()
            try await manager.prepareModels(configuration: configuration)
            let loadMs = (CACurrentMediaTime() - loadStart) * 1000
            let loaded = footprintMiB()
            let start = CACurrentMediaTime()
            let result = try await manager.process(audio: samples)
            return OfflineDiarizerReport(
                footprintBeforeMiB: before, footprintAfterLoadMiB: loaded,
                peakFootprintMiB: footprintMiB(\.ledger_phys_footprint_peak), footprintAfterMiB: footprintMiB(),
                diarizer: DiarizerReport(
                    loadMs: loadMs, processMs: [(CACurrentMediaTime() - start) * 1000],
                    segments: result.segments.map {
                        .init(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
                    }
                )
            )
        }

        private final class LiveDiarizer {
            private let input: AsyncStream<[Float]>.Continuation
            private let task: Task<DiarizerReport?, Never>

            init() async throws {
                guard let config = Nemotron3Config.preset(named: "fast32-split-w8a8") else {
                    throw DevicePerformanceError("Missing diarizer preset.")
                }
                let start = CACurrentMediaTime()
                let models = try await Nemotron3Models.loadFromHuggingFace(config: config, computeUnits: .cpuAndNeuralEngine)
                let loadMs = (CACurrentMediaTime() - start) * 1000
                nonisolated(unsafe) let diarizer = Nemotron3Diarizer(config: config, models: models)
                let (stream, continuation) = AsyncStream<[Float]>.makeStream()
                input = continuation
                task = Task.detached(priority: .utility) {
                    do {
                        var probabilities: [Float] = []
                        var processMs: [Double] = []
                        for await samples in stream {
                            diarizer.appendAudio(samples)
                            let start = CACurrentMediaTime()
                            let chunks = try diarizer.processBufferedAudio()
                            guard !chunks.isEmpty else { continue }
                            processMs.append((CACurrentMediaTime() - start) * 1000)
                            probabilities += chunks.flatMap(\.probabilities)
                        }
                        probabilities += try diarizer.finishStream().flatMap(\.probabilities)
                        let segments = Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: probabilities.count / 8)
                        return DiarizerReport(loadMs: loadMs, processMs: processMs, segments: segments.map {
                            .init(speaker: "\($0.speakerIndex)", start: Double($0.startSeconds), end: Double($0.endSeconds))
                        })
                    } catch {
                        return nil
                    }
                }
            }

            func append(_ buffer: AVAudioPCMBuffer) {
                guard let data = buffer.int16ChannelData else { return }
                input.yield(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)).map { Float($0) / 32768 })
            }

            func finish() async -> DiarizerReport? {
                input.finish()
                return await task.value
            }
        }

        private static func footprintMiB(_ field: KeyPath<task_vm_info_data_t, Int64>) -> Double? {
            vmInfo().map { Double($0[keyPath: field]) / 1_048_576 }
        }

        private static func footprintMiB() -> Double? {
            vmInfo().map { Double($0.phys_footprint) / 1_048_576 }
        }

        private static func vmInfo() -> task_vm_info_data_t? {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return result == KERN_SUCCESS ? info : nil
        }

        private final class Collector: RealtimeFluidAudioRecognizerDelegate, @unchecked Sendable {
            private let lock = NSLock()
            private var latest: RealtimeRecognitionSnapshot?
            private var firstTextAt: Double?
            private var failure: Error?

            var snapshot: (latest: RealtimeRecognitionSnapshot?, firstTextAt: Double?) {
                lock.withLock { (latest, firstTextAt) }
            }

            func checkError() throws {
                if let error = lock.withLock({ failure }) {
                    throw error
                }
            }

            func realtimeFluidAudioRecognizer(
                _: RealtimeFluidAudioRecognizer, sessionID _: UUID, didRecognize result: RealtimeRecognitionResult
            ) {
                guard let snapshot = result.snapshot else { return }
                lock.withLock {
                    latest = snapshot
                    if firstTextAt == nil, !snapshot.stableText.isEmpty || !snapshot.volatileText.isEmpty {
                        firstTextAt = CACurrentMediaTime()
                    }
                }
            }

            func realtimeFluidAudioRecognizer(_: RealtimeFluidAudioRecognizer, sessionID _: UUID, didFail error: Error) {
                lock.withLock { failure = error }
            }
        }
    }
#endif
