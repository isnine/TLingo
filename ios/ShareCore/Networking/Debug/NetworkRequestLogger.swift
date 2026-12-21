import Combine
import Foundation
import os

private let logger = os.Logger(category: "NetworkRequestLogger")

/// Keeps the most recent requests of the app and its extension for the debug screens and the feedback log.
@MainActor
public final class NetworkRequestLogger: ObservableObject {
    public static let shared = NetworkRequestLogger()
    @Published public private(set) var records: [NetworkRequestRecord] = []

    private nonisolated static let maxRecords = 500
    /// Serial, so clearing and reloading can wait for writes that are still queued.
    private nonisolated static let fileQueue = DispatchQueue(label: "com.tlingo.network-request-log", qos: .utility)
    private let directory: URL?

    private convenience init() {
        self.init(directory: Self.defaultDirectory)
    }

    init(directory: URL?) {
        self.directory = directory
    }

    private nonisolated static var defaultDirectory: URL? {
        #if os(iOS)
            if let group = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: AppPreferences.appGroupSuiteName
            ) {
                return group.appendingPathComponent("Library/Caches/NetworkDebug", isDirectory: true)
            }
        #endif
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NetworkDebug", isDirectory: true)
    }

    /// Requests finish at the busiest moment of a translation, so everything but publishing stays off the main thread.
    public nonisolated static func addRecord(_ record: NetworkRequestRecord) {
        fileQueue.async {
            let sanitized = record.sanitizedForDebug()
            persist(sanitized, in: defaultDirectory)
            Task { @MainActor in shared.insert(sanitized) }
        }
    }

    func store(_ record: NetworkRequestRecord) {
        let sanitized = record.sanitizedForDebug()
        insert(sanitized)
        Self.persist(sanitized, in: directory)
    }

    private func insert(_ record: NetworkRequestRecord) {
        var updated = records.filter { $0.id != record.id }
        updated.append(record)
        updated.sort { $0.timestamp > $1.timestamp }
        records = Array(updated.prefix(Self.maxRecords))
    }

    private nonisolated static func persist(_ record: NetworkRequestRecord, in directory: URL?) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            // Independent atomic files prevent the app and extension from overwriting each other.
            let name = String(format: "%020.3f", record.timestamp.timeIntervalSince1970) + "-\(record.id).json"
            try encoder.encode(record).write(to: directory.appendingPathComponent(name), options: .atomic)
            for file in try recordFiles(in: directory).dropFirst(maxRecords) {
                try? FileManager.default.removeItem(at: file)
            }
            // The readable log is regenerated on export; rebuilding it here re-decoded every record per request.
        } catch {
            logger.error("Failed to write network record: \(error, privacy: .public)")
        }
    }

    public func reloadFromFile() {
        guard let directory else { return }
        Self.fileQueue.sync {}
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            records = try Self.recordFiles(in: directory).prefix(Self.maxRecords).compactMap { file in
                guard let data = try? Data(contentsOf: file),
                      let record = try? decoder.decode(NetworkRequestRecord.self, from: data) else { return nil }
                return record.sanitizedForDebug()
            }.sorted { $0.timestamp > $1.timestamp }
        } catch {
            logger.error("Failed to read network records: \(error, privacy: .public)")
        }
    }

    /// Regenerate the readable log from persisted records, including extension requests.
    @discardableResult
    public func writeLocalLog() throws -> URL {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reloadFromFile()
        let fileURL = directory.appendingPathComponent("tlingo-local.log")
        let log = FeedbackLogFormatter.makeLog(records: records, metricKitLines: MetricKitReporter.shared.logLines())
        try log.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    public func clearAll() {
        records.removeAll()
        Self.fileQueue.sync {}
        do {
            if let directory {
                for file in try Self.recordFiles(in: directory) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            try writeLocalLog()
        } catch {
            logger.error("Failed to clear local log: \(error, privacy: .public)")
        }
    }

    private nonisolated static func recordFiles(in directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
