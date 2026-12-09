#if os(macOS) && DEBUG
    import AppKit
    import CoreImage
    import ShareCore

    /// Renders the floating caption window with mock captions to a PNG, without audio.
    /// Set TLINGO_FLOATING_CAPTION_SNAPSHOT to the output path; TLINGO_FLOATING_CAPTION_BACKDROP
    /// optionally names an image composited behind the panel the way the blur material shows it.
    @MainActor
    enum RealtimeFloatingCaptionSnapshot {
        private static let environment = ProcessInfo.processInfo.environment

        static func runIfRequested(store: RealtimeSessionStore) {
            guard let outputPath = environment["TLINGO_FLOATING_CAPTION_SNAPSHOT"] else { return }
            store.applySnapshotFixture(SnapshotFixtureData.floatingCaptionPreview())
            store.showCaptions = true
            RealtimeFloatingCaptionWindowController.open(store: store)
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard let view = RealtimeFloatingCaptionWindowController.contentView else { return }
                view.window?.setContentSize(NSSize(width: 712, height: 254))
                view.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .seconds(1))
                write(view, to: URL(fileURLWithPath: outputPath))
                NSApp.terminate(nil)
            }
        }

        private static func write(_ view: NSView, to url: URL) {
            let size = view.bounds.size
            let scale: CGFloat = 2
            guard let captionRep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width * scale),
                pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return }
            captionRep.size = size
            view.cacheDisplay(in: view.bounds, to: captionRep)
            guard let output = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: captionRep.pixelsWide,
                pixelsHigh: captionRep.pixelsHigh,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return }
            output.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
            let bounds = NSRect(origin: .zero, size: size)
            if let backdrop = environment["TLINGO_FLOATING_CAPTION_BACKDROP"].flatMap(NSImage.init(contentsOfFile:)) {
                backdrop.draw(in: bounds)
                let panel = NSBezierPath(roundedRect: bounds.insetBy(dx: 16, dy: 12), xRadius: 18, yRadius: 18)
                NSGraphicsContext.saveGraphicsState()
                panel.addClip()
                blurred(backdrop, size: size, scale: scale)?.draw(in: bounds)
                NSColor(white: 0.12, alpha: 0.55).setFill()
                bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            captionRep.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            try? output.representation(using: .png, properties: [:])?.write(to: url)
        }

        private static func blurred(_ image: NSImage, size: NSSize, scale: CGFloat) -> NSImage? {
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let input = CIImage(cgImage: cgImage)
            guard let output = input.clampedToExtent()
                .applyingGaussianBlur(sigma: 24 * Double(scale))
                .cropped(to: input.extent) as CIImage?,
                let result = CIContext().createCGImage(output, from: input.extent)
            else { return nil }
            return NSImage(cgImage: result, size: size)
        }
    }
#endif
