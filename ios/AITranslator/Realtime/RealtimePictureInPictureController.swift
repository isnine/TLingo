#if os(iOS)
    import AVFoundation
    import AVKit
    import Combine
    import os
    import ShareCore
    import SwiftUI
    import Synchronization
    import UIKit

    private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "RealtimePiP")

    /// Mirrors realtime captions into a Picture in Picture window when the app moves to the background.
    /// PiP only shows video, so each caption change is drawn into a frame and enqueued on a sample buffer layer.
    /// Frames reuse the in-app caption text and palette, so both surfaces show the same captions.
    @MainActor
    final class RealtimePictureInPictureController: NSObject, ObservableObject {
        /// Lines beyond what fits are clipped at the top, matching the bottom-pinned in-app list.
        private static let captionLineLimit = 12
        private static let renderScale: CGFloat = 3
        /// Caps the canvas on iPad so captions stay legible in the small PiP window.
        private static let maxRenderWidth: CGFloat = 430

        let displayView = SampleBufferDisplayView()
        private let store: RealtimeSessionStore
        private let preferences: AppPreferences
        private var pictureInPictureController: AVPictureInPictureController?
        private var cancellables: Set<AnyCancellable> = []
        private let isPlaybackPaused = Atomic<Bool>(true)
        /// iPhone Audio is captured by the broadcast extension, so the host plays nothing and would be suspended
        /// in the background, freezing the captions it polls. A silent, mixable engine keeps it running.
        private var backgroundKeepAliveEngine: AVAudioEngine?
        private var keepAliveCancellables: Set<AnyCancellable> = []
        private var pixelBufferPool: CVPixelBufferPool?
        private var pixelBufferPoolSize: (width: Int, height: Int) = (0, 0)

        init(store: RealtimeSessionStore, preferences: AppPreferences = .shared) {
            self.store = store
            self.preferences = preferences
            super.init()
            guard AVPictureInPictureController.isPictureInPictureSupported() else { return }

            let contentSource = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayView.sampleBufferDisplayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: contentSource)
            controller.delegate = self
            controller.requiresLinearPlayback = true
            pictureInPictureController = controller

            displayView.onAttachedToWindow = { [weak self] in
                guard let self else { return }
                renderCurrent(force: true)
                pictureInPictureController?.invalidatePlaybackState()
            }

            store.$captionLines
                .combineLatest(
                    store.$isRunning,
                    store.$inputSource,
                    preferences.$accentTheme.combineLatest(
                        preferences.$realtimePictureInPictureSize,
                        preferences.$realtimeCaptionAppearance,
                        preferences.$realtimeSentenceBySentenceEnabled
                    )
                )
                .receive(on: RunLoop.main)
                .sink { [weak self] lines, isRunning, inputSource, _ in
                    self?.render(lines: lines, isRunning: isRunning, inputSource: inputSource)
                }
                .store(in: &cancellables)

            displayView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: SampleBufferDisplayView, _) in
                self?.renderCurrent(force: false)
            }

            // Keep AVKit's playback state and automatic-start eligibility in sync on both pause and resume.
            store.$isRunning
                .combineLatest(store.$isPaused, store.$inputSource, preferences.$realtimePictureInPictureEnabled)
                .sink { [weak self] isRunning, isPaused, inputSource, isEnabled in
                    guard let self else { return }
                    isPlaybackPaused.store(isPaused || !isRunning, ordering: .relaxed)
                    pictureInPictureController?.invalidatePlaybackState()
                    let isAvailable = isEnabled && isRunning
                    pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline =
                        isAvailable && !isPaused
                    // Independent of the PiP setting: the host must keep polling (and recognizing relayed
                    // audio) for captions, History and the Live Activity.
                    setBackgroundKeepAliveActive(isRunning && inputSource == .iphoneAudio)
                    // Pausing from the PiP window keeps it open.
                    if !isAvailable {
                        stopPictureInPicture()
                    }
                }
                .store(in: &cancellables)

            // Returning to the app by any route other than the PiP restore button leaves PiP open.
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in
                    guard let self else { return }
                    stopPictureInPicture()
                    renderCurrent(force: true)
                }
                .store(in: &cancellables)

            NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
                .sink { [weak self] _ in
                    guard let self else { return }
                    renderCurrent(force: true)
                    let layer = displayView.sampleBufferDisplayLayer
                    logger.info("""
                    PiP background attached=\(displayView.window != nil) ready=\(layer.isReadyForDisplay) \
                    possible=\(pictureInPictureController?.isPictureInPicturePossible == true)
                    """)
                }
                .store(in: &cancellables)
        }

        private func stopPictureInPicture() {
            guard let pictureInPictureController, pictureInPictureController.isPictureInPictureActive else { return }
            pictureInPictureController.stopPictureInPicture()
        }

        private func setBackgroundKeepAliveActive(_ isActive: Bool) {
            if isActive {
                guard backgroundKeepAliveEngine == nil else { return }
                startBackgroundKeepAlive()
                observeKeepAliveInterruptions()
            } else {
                keepAliveCancellables.removeAll()
                guard let engine = backgroundKeepAliveEngine else { return }
                engine.stop()
                backgroundKeepAliveEngine = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }

        private func startBackgroundKeepAlive() {
            do {
                let audioSession = AVAudioSession.sharedInstance()
                // Mixing keeps the audio the broadcast is capturing playing.
                try audioSession.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try audioSession.setActive(true)
                let engine = backgroundKeepAliveEngine ?? AVAudioEngine()
                _ = engine.mainMixerNode
                try engine.start()
                backgroundKeepAliveEngine = engine
            } catch {
                logger.error("PiP keep-alive failed to start: \(error.localizedDescription, privacy: .public)")
            }
        }

        /// A call or a non-mixable app stops the silent engine, and the host would then be suspended
        /// and hand recognition to the extension. Restart it whenever the system lets audio run again.
        private func observeKeepAliveInterruptions() {
            guard keepAliveCancellables.isEmpty else { return }
            let center = NotificationCenter.default
            keepAliveCancellables = [
                center.publisher(for: AVAudioSession.interruptionNotification)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
                        guard AVAudioSession.InterruptionType(rawValue: typeValue) == .ended else { return }
                        MainActor.assumeIsolated {
                            self?.restartBackgroundKeepAliveIfNeeded(reason: "interruptionEnded")
                        }
                    },
                center.publisher(for: .AVAudioEngineConfigurationChange)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] notification in
                        MainActor.assumeIsolated {
                            guard let self,
                                  notification.object as? AVAudioEngine === self.backgroundKeepAliveEngine else { return }
                            self.restartBackgroundKeepAliveIfNeeded(reason: "configurationChange")
                        }
                    },
                center.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, self.backgroundKeepAliveEngine != nil else { return }
                            // The reset invalidated the engine; build a new one.
                            self.backgroundKeepAliveEngine = AVAudioEngine()
                            logger.info("PiP keep-alive restarting reason=mediaServicesReset")
                            self.startBackgroundKeepAlive()
                        }
                    },
            ]
        }

        private func restartBackgroundKeepAliveIfNeeded(reason: String) {
            guard let engine = backgroundKeepAliveEngine, !engine.isRunning else { return }
            logger.info("PiP keep-alive restarting reason=\(reason, privacy: .public)")
            startBackgroundKeepAlive()
        }

        private func renderCurrent(force: Bool) {
            render(lines: store.captionLines, isRunning: store.isRunning, inputSource: store.inputSource, force: force)
        }

        private func render(
            lines: [RealtimeCaptionLine],
            isRunning: Bool,
            inputSource: RealtimeAudioInputSource,
            force: Bool = false
        ) {
            guard displayView.window != nil else { return }
            let isPictureInPictureActive = pictureInPictureController?.isPictureInPictureActive == true
            guard force || (isRunning && preferences.realtimePictureInPictureEnabled) || isPictureInPictureActive
            else { return }
            let colorScheme: ColorScheme = displayView.traitCollection.userInterfaceStyle == .dark ? .dark : .light
            let palette = AppColors.palette(for: colorScheme)
            let splitsColumns = store.splitsSourceAndTranslationCaptions
            var style = RealtimeCaptionTextView.Style(
                palette: palette,
                appearance: preferences.realtimeCaptionAppearance,
                mode: store.resolvedCaptionDisplayMode
            )
            if splitsColumns {
                style.flowsIntoParagraphs = true
                style.translationFont = style.sourceFont
                style.translationLineSpacing = style.sourceLineSpacing
            }
            let isCompact = preferences.realtimePictureInPictureSize == .compact
            let visibleLines = isCompact ? RealtimeCaptionDisplay.latestCaptionGroup(lines) : lines
            let visibleCount = isCompact ? visibleLines.count : Self.captionLineLimit
            let rows = splitsColumns
                ? Array(Self.sideBySideRows(visibleLines, style: style).suffix(max(1, visibleCount / 2)))
                : [[RealtimeCaptionTextView.attributedText(for: visibleLines, style: style, visibleCount: visibleCount)]]
            let width = min(displayView.window?.bounds.width ?? 393, Self.maxRenderWidth)
            // PiP sizes its window from the frame's aspect ratio.
            var height = switch preferences.realtimePictureInPictureSize {
            case .compact: width / 4
            case .standard: width / 2
            case .large: width * 3 / 4
            }
            if isCompact, splitsColumns || !style.flowsIntoParagraphs, visibleLines.count > 1 {
                let textWidth = max(1, width - 2 * RealtimeCaptionTextView.horizontalPadding)
                let textHeight = Self.rowLayout(rows, textWidth: textWidth, rowGap: style.paragraphGap).totalHeight
                    + RealtimeCaptionTextView.topPadding + RealtimeCaptionTextView.bottomPadding
                height = min(width, max(height, textHeight))
            }
            let frame = Frame(
                size: CGSize(width: width, height: height.rounded()),
                background: UIColor(preferences.realtimeCaptionAppearance.captionBackgroundColor(fallback: palette.background)),
                rows: rows,
                rowGap: style.paragraphGap,
                fillsFromTop: splitsColumns,
                placeholder: visibleLines.isEmpty
                    ? Self.placeholderText(
                        Self.emptyPlaceholderText(isRunning: isRunning, inputSource: inputSource),
                        style: style
                    )
                    : nil
            )
            guard let pool = pixelBufferPool(for: frame.size),
                  let sampleBuffer = Self.makeSampleBuffer(frame: frame, pool: pool)
            else { return }
            let renderer = displayView.sampleBufferDisplayLayer.sampleBufferRenderer
            if renderer.status == .failed {
                renderer.flush()
            }
            renderer.enqueue(sampleBuffer)
        }

        /// Reuses frame memory instead of allocating a multi-megabyte buffer for every caption update.
        private func pixelBufferPool(for size: CGSize) -> CVPixelBufferPool? {
            let width = Int(size.width * Self.renderScale)
            let height = Int(size.height * Self.renderScale)
            if let pixelBufferPool, pixelBufferPoolSize == (width, height) {
                return pixelBufferPool
            }
            let attributes = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ] as CFDictionary
            var pool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool) == kCVReturnSuccess else {
                return nil
            }
            pixelBufferPool = pool
            pixelBufferPoolSize = (width, height)
            return pool
        }

        private struct Frame {
            /// Canvas size in points; drawn at `renderScale`.
            var size: CGSize
            var background: UIColor
            /// Each row holds one cell, or source and translation side by side so a paragraph pair starts on the same line.
            var rows: [[NSAttributedString]]
            var rowGap: CGFloat
            /// Side by side captions grow down from the top until they overflow.
            var fillsFromTop: Bool
            var placeholder: NSAttributedString?
        }

        /// The PiP window is viewed from another app, so name the audio it is waiting for instead of a generic "Listening".
        private static func emptyPlaceholderText(isRunning: Bool, inputSource: RealtimeAudioInputSource) -> String {
            guard isRunning else { return RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: false) }
            return switch inputSource {
            case .microphone: String(localized: "Waiting for someone to speak...")
            case .iphoneAudio: String(localized: "Waiting for audio to play...")
            }
        }

        private static func placeholderText(_ text: String, style: RealtimeCaptionTextView.Style) -> NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            return NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: style.sourceColor,
                .paragraphStyle: paragraph,
            ])
        }
    }

    extension RealtimePictureInPictureController {
        private static let drawOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

        private static let columnGap: CGFloat = 20

        /// A side by side row breaks before the next sentence once its source reaches this many characters.
        private static let rowCharacterLimit = 80

        private static func rowLayout(
            _ rows: [[NSAttributedString]],
            textWidth: CGFloat,
            rowGap: CGFloat
        ) -> RowLayout {
            let count = CGFloat(rows.map(\.count).max() ?? 1)
            let columnWidth = max(1, (textWidth - columnGap * (count - 1)) / count)
            let rowHeights = rows.map { row in row.map { textHeight($0, width: columnWidth) }.max() ?? 0 }
            let totalHeight = rowHeights.reduce(0, +) + rowGap * CGFloat(max(0, rowHeights.count - 1))
            return RowLayout(columnWidth: columnWidth, rowHeights: rowHeights, totalHeight: totalHeight)
        }

        private struct RowLayout {
            var columnWidth: CGFloat
            var rowHeights: [CGFloat]
            var totalHeight: CGFloat
        }

        /// Pairs each source paragraph with the translation of the same sentences.
        private static func sideBySideRows(
            _ lines: [RealtimeCaptionLine],
            style: RealtimeCaptionTextView.Style
        ) -> [[NSAttributedString]] {
            let layouts = RealtimeCaptionTextView.layouts(for: lines, style: style)
            var rows: [(source: NSMutableAttributedString, translation: NSMutableAttributedString)] = []
            for (line, layout) in zip(lines, layouts) {
                if rows.last == nil || (line.kind == .source && rows[rows.count - 1].source.length >= rowCharacterLimit) {
                    rows.append((NSMutableAttributedString(), NSMutableAttributedString()))
                }
                let cell = line.kind == .source ? rows[rows.count - 1].source : rows[rows.count - 1].translation
                if let last = cell.string.last {
                    let joiner = RealtimeCaptionTextView.isCJK(last) ? "" : " "
                    cell.append(NSAttributedString(string: joiner, attributes: layout.attributes))
                }
                cell.append(NSAttributedString(string: line.text, attributes: layout.attributes))
            }
            return rows.map { [$0.source, $0.translation] }
        }

        private static func textHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
            text.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: drawOptions,
                context: nil
            ).height.rounded(.up)
        }

        private static func makeSampleBuffer(frame: Frame, pool: CVPixelBufferPool) -> CMSampleBuffer? {
            let pixelWidth = Int(frame.size.width * renderScale)
            let pixelHeight = Int(frame.size.height * renderScale)
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
                  let pixelBuffer
            else {
                return nil
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixelBuffer),
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else {
                return nil
            }

            // UIKit text drawing expects a top-left origin in points.
            context.translateBy(x: 0, y: CGFloat(pixelHeight))
            context.scaleBy(x: renderScale, y: -renderScale)
            UIGraphicsPushContext(context)
            let bounds = CGRect(origin: .zero, size: frame.size)
            frame.background.setFill()
            context.fill(bounds)

            if let placeholder = frame.placeholder {
                let textBounds = bounds.insetBy(dx: RealtimeCaptionTextView.horizontalPadding, dy: 0)
                let height = Self.textHeight(placeholder, width: textBounds.width)
                placeholder.draw(
                    with: CGRect(x: textBounds.minX, y: textBounds.midY - height / 2, width: textBounds.width, height: height),
                    options: drawOptions,
                    context: nil
                )
            } else {
                // Same insets as the in-app list. Once the text overflows, the newest caption sits at the bottom
                // and older lines clip off the top.
                let textRect = bounds.inset(by: UIEdgeInsets(
                    top: RealtimeCaptionTextView.topPadding,
                    left: RealtimeCaptionTextView.horizontalPadding,
                    bottom: RealtimeCaptionTextView.bottomPadding,
                    right: RealtimeCaptionTextView.horizontalPadding
                ))
                let layout = Self.rowLayout(frame.rows, textWidth: textRect.width, rowGap: frame.rowGap)
                var rowTop = frame.fillsFromTop && layout.totalHeight <= textRect.height
                    ? textRect.minY
                    : textRect.maxY - layout.totalHeight
                context.clip(to: textRect)
                for (row, rowHeight) in zip(frame.rows, layout.rowHeights) {
                    for (index, cell) in row.enumerated() {
                        cell.draw(
                            with: CGRect(
                                x: textRect.minX + CGFloat(index) * (layout.columnWidth + columnGap),
                                y: rowTop,
                                width: layout.columnWidth,
                                height: rowHeight
                            ),
                            options: drawOptions,
                            context: nil
                        )
                    }
                    rowTop += rowHeight + frame.rowGap
                }
            }
            UIGraphicsPopContext()

            var formatDescription: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &formatDescription
            ) == noErr, let formatDescription else {
                return nil
            }
            var timing = CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                decodeTimeStamp: .invalid
            )
            var sampleBuffer: CMSampleBuffer?
            guard CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescription: formatDescription,
                sampleTiming: &timing,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer else {
                return nil
            }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
               CFArrayGetCount(attachments) > 0
            {
                let attachment = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                CFDictionarySetValue(
                    attachment,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
            return sampleBuffer
        }
    }

    extension RealtimePictureInPictureController: AVPictureInPictureControllerDelegate {
        nonisolated func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
            MainActor.assumeIsolated {
                renderCurrent(force: true)
            }
        }

        nonisolated func pictureInPictureController(
            _: AVPictureInPictureController,
            failedToStartPictureInPictureWithError error: Error
        ) {
            MainActor.assumeIsolated {
                logger.error("PiP failed to start: \(error.localizedDescription, privacy: .public)")
            }
        }

        nonisolated func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
            MainActor.assumeIsolated {
                // Closing the PiP window from another app ends the session instead of recording invisibly.
                guard UIApplication.shared.applicationState == .background, store.isRunning else { return }
                Task { await store.stop() }
            }
        }
    }

    extension RealtimePictureInPictureController: AVPictureInPictureSampleBufferPlaybackDelegate {
        nonisolated func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
            Task { @MainActor in
                guard store.isRunning, store.isPaused == playing else { return }
                store.togglePaused()
                // iPhone Audio cannot pause; snap the PiP button back to the real state.
                pictureInPictureController?.invalidatePlaybackState()
            }
        }

        nonisolated func pictureInPictureControllerTimeRangeForPlayback(_: AVPictureInPictureController) -> CMTimeRange {
            // An infinite range presents the content as live, without a scrubber.
            CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }

        nonisolated func pictureInPictureControllerIsPlaybackPaused(_: AVPictureInPictureController) -> Bool {
            isPlaybackPaused.load(ordering: .relaxed)
        }

        nonisolated func pictureInPictureController(
            _: AVPictureInPictureController,
            didTransitionToRenderSize _: CMVideoDimensions
        ) {}

        nonisolated func pictureInPictureController(
            _: AVPictureInPictureController,
            skipByInterval _: CMTime,
            completion completionHandler: @escaping () -> Void
        ) {
            completionHandler()
        }
    }

    final class SampleBufferDisplayView: UIView {
        var onAttachedToWindow: (() -> Void)?

        override class var layerClass: AnyClass {
            AVSampleBufferDisplayLayer.self
        }

        var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
            layer as! AVSampleBufferDisplayLayer
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            onAttachedToWindow?()
        }
    }

    /// Hosts the PiP source layer inline; PiP can only start from a layer that is in the window hierarchy.
    struct RealtimePictureInPictureSourceView: UIViewRepresentable {
        let controller: RealtimePictureInPictureController

        func makeUIView(context _: Context) -> SampleBufferDisplayView {
            controller.displayView
        }

        func updateUIView(_: SampleBufferDisplayView, context _: Context) {}
    }
#endif
