#if os(iOS)
    import AVFoundation
    import AVKit
    import Combine
    import os
    import ShareCore
    import SwiftUI
    import Synchronization
    import UIKit

    private let logger = os.Logger(category: "RealtimePiP")

    /// Mirrors realtime captions into a Picture in Picture window when the app moves to the background.
    /// PiP only shows video, so each caption change is drawn into a frame and enqueued on a sample buffer layer.
    /// Frames reuse the in-app caption text and palette, so both surfaces show the same captions.
    @MainActor
    final class RealtimePictureInPictureController: NSObject, ObservableObject {
        /// Lines beyond what fits are clipped at the top, matching the bottom-pinned in-app list.
        private static let captionLineLimit = 12
        private static let portraitCaptionLineLimit = 24
        private static let renderScale: CGFloat = 3
        /// Caps the canvas on iPad so captions stay legible in the small PiP window.
        private static let maxRenderWidth: CGFloat = 430
        /// Close to the on-screen width of a portrait PiP window, so captions are not scaled down much.
        private static let portraitRenderWidth: CGFloat = 280

        let displayView = SampleBufferDisplayView()
        private let store: RealtimeSessionStore
        private let preferences: AppPreferences
        private var pictureInPictureController: AVPictureInPictureController?
        private var cancellables: Set<AnyCancellable> = []
        private let isPlaybackPaused = Atomic<Bool>(true)
        private var allowsAutomaticStart = false
        private let backgroundKeepAlive = BackgroundAudioKeepAlive()
        private var pixelBufferPool: CVPixelBufferPool?
        private var pixelBufferPoolSize: (width: Int, height: Int) = (0, 0)
        /// Captions without the status bar, so the waveform can animate without laying out text again.
        private var captionPixelBuffer: CVPixelBuffer?
        private var drawnStatus: Status?
        private var statusTimer: AnyCancellable?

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

            displayView.onWindowChange = { [weak self] in
                guard let self else { return }
                updateAutomaticStart()
                guard displayView.window != nil else { return }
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

            store.$statusText
                .combineLatest(store.$isStarting)
                .receive(on: RunLoop.main)
                .sink { [weak self] _, isStarting in
                    guard isStarting else { return }
                    self?.renderCurrent(force: false)
                }
                .store(in: &cancellables)

            displayView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: SampleBufferDisplayView, _) in
                self?.renderCurrent(force: false)
            }

            // Keep AVKit's playback state and automatic-start eligibility in sync on both pause and resume.
            store.$isRunning
                .combineLatest(store.$isStarting)
                .combineLatest(store.$isPaused, store.$inputSource, preferences.$realtimePictureInPictureEnabled)
                .sink { [weak self] activity, isPaused, inputSource, isEnabled in
                    guard let self else { return }
                    let (isRunning, isStarting) = activity
                    let isLive = isRunning || (isStarting && inputSource != .iphoneAudio)
                    isPlaybackPaused.store(isPaused || !isLive, ordering: .relaxed)
                    pictureInPictureController?.invalidatePlaybackState()
                    let isAvailable = isEnabled && isLive
                    allowsAutomaticStart = isAvailable && !isPaused
                    updateAutomaticStart()
                    // Independent of the PiP setting: the host must keep polling (and recognizing relayed
                    // audio) for captions, History and the Live Activity.
                    backgroundKeepAlive.setActive(isRunning && inputSource == .iphoneAudio)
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

        /// AVKit reads the window scene when this turns on and not again, so turning it on before the
        /// source view is attached leaves the system unable to match the app that enters the background.
        private func updateAutomaticStart() {
            pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline =
                allowsAutomaticStart && displayView.window != nil
        }

        private func stopPictureInPicture() {
            guard let pictureInPictureController, pictureInPictureController.isPictureInPictureActive else { return }
            pictureInPictureController.stopPictureInPicture()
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
            let isLive = isRunning || store.isPreparingCapture
            guard force || (isLive && preferences.realtimePictureInPictureEnabled) || isPictureInPictureActive
            else { return }
            let colorScheme: ColorScheme = displayView.traitCollection.userInterfaceStyle == .dark ? .dark : .light
            let palette = AppColors.palette(for: colorScheme)
            let isPortrait = preferences.realtimePictureInPictureSize == .portrait
            let splitsColumns = store.splitsSourceAndTranslationCaptions && !isPortrait
            var style = RealtimeCaptionTextView.Style(
                palette: palette,
                appearance: preferences.realtimeCaptionAppearance,
                mode: store.resolvedCaptionDisplayMode
            )
            if splitsColumns {
                style.flowIntoColumns()
            }
            let isCompact = preferences.realtimePictureInPictureSize == .compact
            let visibleLines = isCompact ? RealtimeCaptionDisplay.latestCaptionGroup(lines) : lines
            let lineLimit = isPortrait ? Self.portraitCaptionLineLimit : Self.captionLineLimit
            let visibleCount = isCompact ? visibleLines.count : lineLimit
            let rows = splitsColumns
                ? Array(Self.sideBySideRows(visibleLines, style: style).suffix(max(1, visibleCount / 2)))
                : [[RealtimeCaptionTextView.attributedText(for: visibleLines, style: style, visibleCount: visibleCount)]]
            let width = isPortrait
                ? Self.portraitRenderWidth
                : min(displayView.window?.bounds.width ?? 393, Self.maxRenderWidth)
            // PiP sizes its window from the frame's aspect ratio.
            var height = switch preferences.realtimePictureInPictureSize {
            case .compact: width / 4
            case .standard: width / 2
            case .large: width * 3 / 4
            case .portrait: width * 3 / 2
            }
            if isCompact, splitsColumns || !style.flowsIntoParagraphs, visibleLines.count > 1 {
                let textWidth = max(1, width - 2 * RealtimeCaptionTextView.horizontalPadding)
                let textHeight = Self.rowLayout(rows, textWidth: textWidth, rowGap: style.paragraphGap).totalHeight
                    + RealtimeCaptionTextView.topPadding + RealtimeCaptionTextView.bottomPadding
                height = min(width, max(height, textHeight))
            }
            let bottomPadding = isPortrait
                ? RealtimeCaptionTextView.horizontalPadding
                : RealtimeCaptionTextView.bottomPadding
            let frame = Frame(
                size: CGSize(width: width, height: height.rounded()),
                background: UIColor(preferences.realtimeCaptionAppearance.captionBackgroundColor(fallback: palette.background)),
                rows: rows,
                rowGap: style.paragraphGap,
                fillsFromTop: splitsColumns || isPortrait,
                topPadding: isPortrait ? RealtimeCaptionTextView.horizontalPadding : RealtimeCaptionTextView.topPadding,
                bottomPadding: isCompact ? bottomPadding : bottomPadding + Self.statusBarHeight,
                placeholder: visibleLines.isEmpty
                    ? Self.placeholderText(
                        store.isPreparingCapture
                            ? store.statusText
                            : Self.emptyPlaceholderText(isRunning: isRunning, inputSource: inputSource),
                        style: style
                    )
                    : nil
            )
            guard let pool = pixelBufferPool(for: frame.size),
                  let pixelBuffer = Self.makePixelBuffer(pool: pool)
            else { return }
            Self.draw(in: pixelBuffer) { Self.drawCaptions(frame, in: $0) }
            captionPixelBuffer = pixelBuffer
            enqueueFrame(status: isCompact ? nil : currentStatus(palette: palette, style: style, bottomPadding: bottomPadding))
        }

        private func currentStatus(
            palette: AppColorPalette,
            style: RealtimeCaptionTextView.Style,
            bottomPadding: CGFloat
        ) -> Status {
            Status(
                textColor: style.sourceColor,
                waveformColor: UIColor(palette.accent),
                bottomPadding: bottomPadding
            ).updated(from: store)
        }

        private func startStatusUpdates() {
            statusTimer = Timer.publish(every: 1 / 15, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in
                    guard let self, let drawnStatus else { return }
                    let status = drawnStatus.updated(from: store)
                    if status != drawnStatus {
                        enqueueFrame(status: status)
                    }
                }
        }

        private func enqueueFrame(status: Status?) {
            guard let captionPixelBuffer else { return }
            var pixelBuffer = captionPixelBuffer
            if let status {
                guard let pixelBufferPool,
                      let copy = Self.makePixelBuffer(pool: pixelBufferPool)
                else { return }
                Self.copyPixels(from: captionPixelBuffer, to: copy)
                Self.draw(in: copy) { Self.drawStatus(status, in: $0) }
                pixelBuffer = copy
            }
            drawnStatus = status
            guard let sampleBuffer = Self.makeSampleBuffer(pixelBuffer: pixelBuffer) else { return }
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
            /// Side by side and portrait captions grow down from the top until they overflow.
            var fillsFromTop: Bool
            var topPadding: CGFloat
            var bottomPadding: CGFloat
            var placeholder: NSAttributedString?
        }

        /// Recording state and latency at the bottom left, recent input levels at the bottom right.
        private struct Status: Equatable {
            var textColor: UIColor
            var waveformColor: UIColor
            var bottomPadding: CGFloat
            var isRecording = false
            var isPreparing = false
            var latencyMilliseconds: Int?
            /// Newest first.
            var levels: [Double] = []

            @MainActor
            func updated(from store: RealtimeSessionStore) -> Status {
                var status = self
                status.isRecording = store.isRunning && !store.isPaused
                status.isPreparing = store.isPreparingCapture
                status.latencyMilliseconds = store.resolvedCaptionDisplayMode == .sourceOnly
                    ? store.latency.recognitionMilliseconds
                    : store.latency.translationMilliseconds
                status.levels = store.inputLevel.history
                return status
            }
        }

        /// The PiP window is viewed from another app, so name the audio it is waiting for instead of a generic "Listening".
        private static func emptyPlaceholderText(isRunning: Bool, inputSource: RealtimeAudioInputSource) -> String {
            guard isRunning else { return RealtimeCaptionDisplay.emptyPlaceholderText(isRunning: false) }
            return switch inputSource {
            case .microphone, .appleWatch: String(localized: "Waiting for someone to speak...")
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
        private static let statusBarHeight: CGFloat = 24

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
        static func sideBySideRows(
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
                    let joiner = RealtimeCaptionTextView.joiner(after: last, style: style)
                    cell.append(NSAttributedString(string: joiner, attributes: layout.attributes))
                }
                cell.append(NSAttributedString(
                    string: RealtimeCaptionTextView.displayText(for: line, style: style),
                    attributes: layout.attributes
                ))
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

        private static func makePixelBuffer(pool: CVPixelBufferPool) -> CVPixelBuffer? {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            return pixelBuffer
        }

        /// Both buffers come from the same pool, so their row layouts match.
        private static func copyPixels(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
            CVPixelBufferLockBaseAddress(source, .readOnly)
            CVPixelBufferLockBaseAddress(destination, [])
            defer {
                CVPixelBufferUnlockBaseAddress(destination, [])
                CVPixelBufferUnlockBaseAddress(source, .readOnly)
            }
            guard let sourceBytes = CVPixelBufferGetBaseAddress(source),
                  let destinationBytes = CVPixelBufferGetBaseAddress(destination)
            else { return }
            memcpy(destinationBytes, sourceBytes, CVPixelBufferGetBytesPerRow(source) * CVPixelBufferGetHeight(source))
        }

        private static func draw(in pixelBuffer: CVPixelBuffer, _ body: (CGContext) -> Void) {
            let pixelHeight = CVPixelBufferGetHeight(pixelBuffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixelBuffer),
                width: CVPixelBufferGetWidth(pixelBuffer),
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return }

            // UIKit text drawing expects a top-left origin in points.
            context.translateBy(x: 0, y: CGFloat(pixelHeight))
            context.scaleBy(x: renderScale, y: -renderScale)
            UIGraphicsPushContext(context)
            body(context)
            UIGraphicsPopContext()
        }

        private static func drawStatus(_ status: Status, in context: CGContext) {
            let size = CGSize(width: CGFloat(context.width) / renderScale, height: CGFloat(context.height) / renderScale)
            let padding = RealtimeCaptionTextView.horizontalPadding
            let midY = size.height - status.bottomPadding - 6

            var textX = padding
            if status.isRecording {
                let diameter: CGFloat = 8
                UIColor.systemRed.setFill()
                context.fillEllipse(in: CGRect(x: padding, y: midY - diameter / 2, width: diameter, height: diameter))
                textX += diameter + 6
            }
            let text: String? = if status.isPreparing {
                nil
            } else if status.isRecording {
                status.latencyMilliseconds.map { "\($0) ms" }
            } else {
                String(localized: "Paused")
            }
            if let text {
                let label = NSAttributedString(string: text, attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: status.textColor,
                ])
                label.draw(at: CGPoint(x: textX, y: midY - label.size().height / 2))
            }

            let barWidth: CGFloat = 2.5
            let barStep: CGFloat = 4.5
            let barCount = 30
            let waveformX = size.width - padding - barStep * CGFloat(barCount - 1) - barWidth
            status.waveformColor.withAlphaComponent(status.isRecording ? 1 : 0.4).setFill()
            for index in 0 ..< barCount {
                let level = index < status.levels.count ? status.levels[index] : 0
                let height = barWidth + (20 - barWidth) * level
                let bar = CGRect(x: waveformX + barStep * CGFloat(index), y: midY - height / 2, width: barWidth, height: height)
                UIBezierPath(roundedRect: bar, cornerRadius: barWidth / 2).fill()
            }
        }

        private static func drawCaptions(_ frame: Frame, in context: CGContext) {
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
                // Once the text overflows, the newest caption sits at the bottom
                // and older lines clip off the top.
                let textRect = bounds.inset(by: UIEdgeInsets(
                    top: frame.topPadding,
                    left: RealtimeCaptionTextView.horizontalPadding,
                    bottom: frame.bottomPadding,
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
        }

        private static func makeSampleBuffer(pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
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
                startStatusUpdates()
            }
        }

        nonisolated func pictureInPictureController(
            _: AVPictureInPictureController,
            failedToStartPictureInPictureWithError error: Error
        ) {
            MainActor.assumeIsolated {
                statusTimer = nil
                logger.error("PiP failed to start: \(error.localizedDescription, privacy: .public)")
            }
        }

        nonisolated func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
            MainActor.assumeIsolated {
                statusTimer = nil
                // Closing the PiP window from another app ends the session instead of recording invisibly.
                guard UIApplication.shared.applicationState == .background,
                      store.isRunning || store.isPreparingCapture
                else { return }
                Task { await store.stop() }
            }
        }
    }

    extension RealtimePictureInPictureController: AVPictureInPictureSampleBufferPlaybackDelegate {
        nonisolated func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
            Task { @MainActor in
                if store.isRunning, store.isPaused == playing {
                    store.togglePaused()
                }
                // iPhone Audio and a session that is still starting cannot pause; snap the PiP button back to the real state.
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
        var onWindowChange: (() -> Void)?

        override class var layerClass: AnyClass {
            AVSampleBufferDisplayLayer.self
        }

        var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
            layer as! AVSampleBufferDisplayLayer
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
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
