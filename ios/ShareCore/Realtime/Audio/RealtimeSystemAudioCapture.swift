#if os(macOS)
    import AVFoundation
    import CoreAudio

    protocol RealtimeSystemAudioCaptureDelegate: AnyObject {
        func realtimeSystemAudioCapture(_ capture: RealtimeSystemAudioCapture, didOutput buffer: AVAudioPCMBuffer)
        func realtimeSystemAudioCapture(
            _ capture: RealtimeSystemAudioCapture,
            didReceiveAudioSampleCount count: Int,
            level: Float?
        )
        func realtimeSystemAudioCapture(_ capture: RealtimeSystemAudioCapture, didFail error: Error)
    }

    /// Captures everything the Mac plays except TLingo itself through a Core Audio process tap,
    /// which needs only System Audio Recording access instead of Screen Recording.
    final class RealtimeSystemAudioCapture: NSObject, @unchecked Sendable {
        private static let audioLevelReportInterval = 8

        weak var delegate: RealtimeSystemAudioCaptureDelegate?

        private var tapID = AudioObjectID(kAudioObjectUnknown)
        private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        private var ioProcID: AudioDeviceIOProcID?
        private var aliveListener: AudioObjectPropertyListenerBlock?
        private var converter: RealtimePCMBufferConverter?
        private var tapFormat: AVAudioFormat?
        private var audioSampleCount = 0
        private var conversionFailures = RealtimeFailureCounter()
        private let sampleQueue = DispatchQueue(label: "TLingo.RealtimeSystemAudioCapture.sampleQueue")
        private let controlQueue = DispatchQueue(label: "TLingo.RealtimeSystemAudioCapture.controlQueue")

        /// AudioDeviceStart blocks until the user answers the System Audio Recording prompt.
        func start(sampleRate: Int = 16000) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                controlQueue.async {
                    do {
                        try self.startTap(sampleRate: sampleRate)
                        continuation.resume()
                    } catch {
                        self.tearDown()
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        func stop() async {
            await withCheckedContinuation { continuation in
                controlQueue.async {
                    self.tearDown()
                    continuation.resume()
                }
            }
        }

        private func tearDown() {
            if aggregateDeviceID != kAudioObjectUnknown {
                if let aliveListener {
                    var address = Self.aliveAddress
                    AudioObjectRemovePropertyListenerBlock(aggregateDeviceID, &address, sampleQueue, aliveListener)
                }
                if let ioProcID {
                    AudioDeviceStop(aggregateDeviceID, ioProcID)
                    AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
                }
                AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            }
            if tapID != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tapID)
            }
            aliveListener = nil
            ioProcID = nil
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        private func startTap(sampleRate: Int) throws {
            let tapDescription = CATapDescription(monoGlobalTapButExcludeProcesses: [])
            if let bundleID = Bundle.main.bundleIdentifier {
                tapDescription.bundleIDs = [bundleID]
                tapDescription.isProcessRestoreEnabled = true
            }
            tapDescription.isPrivate = true
            try Self.check(AudioHardwareCreateProcessTap(tapDescription, &tapID))

            var streamDescription = try Self.streamDescription(of: tapID)
            guard let tapFormat = AVAudioFormat(streamDescription: &streamDescription),
                  let converter = RealtimePCMBufferConverter(
                      sampleRate: Double(sampleRate),
                      commonFormat: .pcmFormatFloat32
                  )
            else {
                throw Self.error(kAudioHardwareUnsupportedOperationError)
            }
            self.tapFormat = tapFormat
            self.converter = converter

            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceNameKey: "TLingo System Audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                        kAudioSubTapDriftCompensationKey: true,
                    ],
                ],
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateDeviceID))

            let ioBlock: AudioDeviceIOBlock = { [weak self] _, inputData, _, _, _ in
                self?.handleInput(inputData)
            }
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateDeviceID, sampleQueue, ioBlock))

            let deviceID = aggregateDeviceID
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, !Self.isAlive(deviceID) else { return }
                self.delegate?.realtimeSystemAudioCapture(self, didFail: RealtimeCaptureError.systemAudioCaptureStopped)
            }
            var aliveAddress = Self.aliveAddress
            try Self.check(AudioObjectAddPropertyListenerBlock(aggregateDeviceID, &aliveAddress, sampleQueue, listener))
            aliveListener = listener

            audioSampleCount = 0
            conversionFailures = RealtimeFailureCounter()
            try Self.check(AudioDeviceStart(aggregateDeviceID, ioProcID))
        }

        private func handleInput(_ inputData: UnsafePointer<AudioBufferList>) {
            guard let tapFormat,
                  let converter,
                  let sourceBuffer = AVAudioPCMBuffer(pcmFormat: tapFormat, bufferListNoCopy: inputData),
                  sourceBuffer.frameLength > 0
            else {
                return
            }
            guard let converted = converter.pcmBuffer(from: sourceBuffer),
                  // The source wraps Core Audio's IO memory, so it must not outlive this callback.
                  let convertedBuffer = converted === sourceBuffer ? Self.copy(sourceBuffer) : converted
            else {
                if conversionFailures.recordFailure() {
                    RealtimeLog.warn("audio", "Mac audio conversion failed count=\(conversionFailures.count) input=\(tapFormat)")
                }
                return
            }

            audioSampleCount += 1
            delegate?.realtimeSystemAudioCapture(self, didOutput: convertedBuffer)
            if audioSampleCount == 1 || audioSampleCount % Self.audioLevelReportInterval == 0 {
                delegate?.realtimeSystemAudioCapture(
                    self,
                    didReceiveAudioSampleCount: audioSampleCount,
                    level: realtimeAudioLevel(from: convertedBuffer)
                )
            }
        }

        private static let aliveAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        private static func streamDescription(of tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
            var streamDescription = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &streamDescription))
            return streamDescription
        }

        private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
                return nil
            }
            copy.frameLength = buffer.frameLength
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
            let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (sourceBuffer, destinationBuffer) in zip(source, destination) {
                guard let sourceData = sourceBuffer.mData, let destinationData = destinationBuffer.mData else { continue }
                memcpy(
                    destinationData,
                    sourceData,
                    Int(min(sourceBuffer.mDataByteSize, destinationBuffer.mDataByteSize))
                )
            }
            return copy
        }

        private static func isAlive(_ deviceID: AudioObjectID) -> Bool {
            var isAlive: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var address = aliveAddress
            let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isAlive)
            return status == noErr && isAlive != 0
        }

        private static func check(_ status: OSStatus) throws {
            guard status != noErr else { return }
            throw error(status)
        }

        private static func error(_ status: OSStatus) -> NSError {
            NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
#endif
