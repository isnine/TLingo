#if os(iOS)
    import AVFoundation
    import Combine
    import os

    private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "KeepAlive")

    /// iPhone Audio and Apple Watch audio are captured outside this process, so the host plays nothing and would be
    /// suspended in the background, freezing captions. A silent, mixable engine keeps it running.
    @MainActor
    final class BackgroundAudioKeepAlive {
        private var engine: AVAudioEngine?
        private var cancellables: Set<AnyCancellable> = []

        func setActive(_ isActive: Bool) {
            if isActive {
                guard engine == nil else { return }
                start()
                observeInterruptions()
            } else {
                cancellables.removeAll()
                guard let engine = engine else { return }
                engine.stop()
                self.engine = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }

        private func start() {
            do {
                let audioSession = AVAudioSession.sharedInstance()
                // Mixing keeps the audio the broadcast is capturing playing.
                try audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try audioSession.setActive(true)
                let engine = self.engine ?? AVAudioEngine()
                _ = engine.mainMixerNode
                try engine.start()
                self.engine = engine
            } catch {
                logger.error("Keep-alive failed to start: \(error.localizedDescription, privacy: .public)")
            }
        }

        /// A call or a non-mixable app stops the silent engine, and the host would then be suspended
        /// and hand recognition to the extension. Restart it whenever the system lets audio run again.
        private func observeInterruptions() {
            guard cancellables.isEmpty else { return }
            let center = NotificationCenter.default
            cancellables = [
                center.publisher(for: AVAudioSession.interruptionNotification)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
                        guard AVAudioSession.InterruptionType(rawValue: typeValue) == .ended else { return }
                        MainActor.assumeIsolated {
                            self?.restartIfNeeded(reason: "interruptionEnded")
                        }
                    },
                center.publisher(for: .AVAudioEngineConfigurationChange)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        MainActor.assumeIsolated {
                            guard let self,
                                  notification.object as? AVAudioEngine === self.engine else { return }
                            self.restartIfNeeded(reason: "configurationChange")
                        }
                    },
                center.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, self.engine != nil else { return }
                            // The reset invalidated the engine; build a new one.
                            self.engine = AVAudioEngine()
                            logger.info("Keep-alive restarting reason=mediaServicesReset")
                            self.start()
                        }
                    },
            ]
        }

        private func restartIfNeeded(reason: String) {
            guard let engine = engine, !engine.isRunning else { return }
            logger.info("Keep-alive restarting reason=\(reason, privacy: .public)")
            start()
        }
    }
#endif
