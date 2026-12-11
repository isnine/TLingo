import BackgroundAssets
import Foundation
import System

/// A recognition model hosted by Apple as a Background Assets asset pack.
/// `scripts/build_asset_packs.sh` packages the same IDs and directory layout.
public struct RecognitionAssetPack: Sendable, Equatable {
    public let id: String
    /// Relative directory inside the shared asset-pack namespace that holds the model files.
    public let directory: String

    /// The FluidAudio q8 files, laid out as `Repo.cohereTranscribe2NanoCoreml.folderName`.
    public static let cohereTranscribe2Nano = RecognitionAssetPack(
        id: "CohereTranscribe2Nano",
        directory: "cohere-transcribe-2.0-nano/q8"
    )

    /// The offline diarizer files, laid out as `Repo.diarizer.folderName`.
    public static let speakerDiarization = RecognitionAssetPack(
        id: "SpeakerDiarization",
        directory: "speaker-diarization"
    )

    /// `AssetPackManager` traps in a process without a team ID, such as a bare unit-test runner.
    private static var isHosted: Bool {
        Bundle.main.object(forInfoDictionaryKey: "BAUsesAppleHosting") as? Bool == true
    }

    public var isAvailableLocally: Bool {
        guard Self.isHosted else { return false }
        if #available(iOS 26.4, macOS 26.4, *) {
            return AssetPackManager.shared.assetPackIsAvailableLocally(withID: id)
        }
        guard let url = try? directoryURL() else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public var localDirectoryURL: URL? {
        isAvailableLocally ? try? directoryURL() : nil
    }

    public func directoryURL() throws -> URL {
        try AssetPackManager.shared.url(for: FilePath(directory))
    }

    /// Downloads the pack if needed, reporting the system download progress.
    public func ensureLocalAvailability(
        progress: @escaping @Sendable (_ fraction: Double, _ bytes: Int64, _ totalBytes: Int64) -> Void
    ) async throws {
        guard Self.isHosted else { throw CocoaError(.featureUnsupported) }
        let manager = AssetPackManager.shared
        let assetPack = try await manager.assetPack(withID: id)
        let activeProgress = ActiveProgress()
        let updates = Task {
            for await update in manager.statusUpdates(forAssetPackWithID: id) {
                guard case let .downloading(_, downloadProgress) = update else { continue }
                activeProgress.set(downloadProgress)
                progress(
                    downloadProgress.fractionCompleted,
                    downloadProgress.completedUnitCount,
                    downloadProgress.totalUnitCount
                )
            }
        }
        defer { updates.cancel() }
        try await withTaskCancellationHandler {
            try await manager.ensureLocalAvailability(of: assetPack)
        } onCancel: {
            activeProgress.cancel()
        }
    }

    public func remove() async throws {
        try await AssetPackManager.shared.remove(assetPackWithID: id)
    }
}

/// Background Assets cancels a download through the `Progress` it reports, not task cancellation.
private final class ActiveProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: Progress?
    private var isCancelled = false

    func set(_ progress: Progress) {
        let shouldCancel = lock.withLock {
            self.progress = progress
            return isCancelled
        }
        if shouldCancel {
            progress.cancel()
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            return progress
        }?.cancel()
    }
}
