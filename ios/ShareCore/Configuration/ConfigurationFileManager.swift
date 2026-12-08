//
//  ConfigurationFileManager.swift
//  ShareCore
//
//  Created by AI Assistant on 2025/12/31.
//

import Combine
import Foundation
import os

/// Notification posted when a configuration file changes externally
public extension Notification.Name {
    static let configurationFileDidChange = Notification.Name("configurationFileDidChange")
}

private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "ConfigFileManager")

/// Manages multiple configuration files stored in Application Support (or iCloud)
public final class ConfigurationFileManager: @unchecked Sendable {
    public static let shared = ConfigurationFileManager()

    private let fileManager: FileManager
    private let configurationsDirectoryOverride: URL?

    /// Tracks directories we've already verified exist to avoid repeated filesystem checks
    private var ensuredDirectories: Set<String> = []

    /// App Group identifier for shared container
    private static let appGroupIdentifier = AppPreferences.appGroupSuiteName

    /// File monitoring sources keyed by file URL
    private var fileSources: [URL: DispatchSourceFileSystemObject] = [:]

    /// Lock for thread-safe access to fileSources
    private let sourcesLock = NSLock()

    /// Publisher for file change events
    public let fileChangePublisher = PassthroughSubject<ConfigurationFileChangeEvent, Never>()

    /// Directory where configuration files are stored
    /// Priority: iCloud > App Group (iOS) > Application Support > tmp
    public var configurationsDirectory: URL {
        if let configurationsDirectoryOverride {
            return ensuringDirectory(configurationsDirectoryOverride)
        }

        // 1. Check if iCloud is enabled and available
        if AppPreferences.shared.useICloudForConfig,
           let iCloudURL = AppPreferences.iCloudDocumentsURL
        {
            return ensuringDirectory(iCloudURL.appendingPathComponent("Tree2Lang", isDirectory: true))
        }

        // 2. [iOS] App Group shared container — both app and extension share this directory.
        //    On macOS we avoid containerURL() because it triggers the "Access Data from Other Apps" dialog.
        #if os(iOS)
            if let groupContainer = fileManager.containerURL(
                forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
            ) {
                return ensuringDirectory(groupContainer.appendingPathComponent("Configurations", isDirectory: true))
            }
        #endif

        // 3. Application Support (macOS primary, iOS fallback)
        guard let appSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            return ensuringDirectory(
                tempRoot.appendingPathComponent("AITranslator", isDirectory: true)
                    .appendingPathComponent("Configurations", isDirectory: true)
            )
        }
        return ensuringDirectory(appSupport.appendingPathComponent("Configurations", isDirectory: true))
    }

    private func ensuringDirectory(_ url: URL) -> URL {
        ensureDirectoryExists(url)
        return url
    }

    private func ensureDirectoryExists(_ url: URL) {
        let path = url.path
        guard !ensuredDirectories.contains(path) else { return }
        if !fileManager.fileExists(atPath: path) {
            try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        ensuredDirectories.insert(path)
    }

    /// Locates the bundled DefaultConfiguration.json, searching ShareCore's bundle first then main.
    public static func bundledDefaultConfigURL() -> URL? {
        [Bundle(for: ConfigurationFileManager.self), Bundle.main].lazy
            .compactMap { $0.url(forResource: "DefaultConfiguration", withExtension: "json") }
            .first
    }

    /// Copy the bundled default configuration to the configurations directory if it doesn't exist
    /// - Parameter name: The name for the configuration file (without .json extension)
    /// - Returns: true if configuration already exists or was successfully copied
    @discardableResult
    public func copyBundledDefaultIfNeeded(to name: String) -> Bool {
        guard !configurationExists(named: name) else {
            return true
        }

        guard let bundledURL = Self.bundledDefaultConfigURL() else {
            logger.error("Bundled default config not found in any bundle")
            return false
        }

        let targetURL = configurationURL(forName: name)
        do {
            ensureDirectoryExists(configurationsDirectory)
            try fileManager.copyItem(at: bundledURL, to: targetURL)
            logger.info("Copied bundled default to '\(name, privacy: .public).json'")
            return true
        } catch {
            logger.error("Failed to copy bundled config: \(error, privacy: .public)")
            return false
        }
    }

    init(
        fileManager: FileManager = .default,
        configurationsDirectory: URL? = nil
    ) {
        self.fileManager = fileManager
        configurationsDirectoryOverride = configurationsDirectory
    }

    /// Save a configuration with the given name
    public func saveConfiguration(
        _ config: AppConfiguration,
        name: String
    ) throws {
        let fileURL = configurationURL(forName: name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    /// Load a configuration from the given URL
    public func loadConfiguration(from url: URL) throws -> AppConfiguration {
        try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
    }

    /// Load a configuration by name
    public func loadConfiguration(named name: String) throws -> AppConfiguration {
        let fileURL = configurationURL(forName: name)
        logger
            .debug(
                "loadConfiguration(named: '\(name, privacy: .public)') → \(fileURL.path, privacy: .public), exists: \(self.fileManager.fileExists(atPath: fileURL.path), privacy: .public)"
            )
        return try loadConfiguration(from: fileURL)
    }

    /// Delete a configuration by name
    public func deleteConfiguration(named name: String) throws {
        try fileManager.removeItem(at: configurationURL(forName: name))
    }

    /// Sanitize a filename to remove invalid characters
    public static func sanitizeFilename(_ name: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        return name
            .components(separatedBy: invalidCharacters)
            .joined()
            .whitespaceTrimmed
    }
}

// MARK: - Configuration File Info

public struct ConfigurationFileInfo: Identifiable, Sendable {
    public let id: URL
    public let name: String
    public let url: URL
    public let modifiedDate: Date

    public init(name: String, url: URL, modifiedDate: Date) {
        id = url
        self.name = name
        self.url = url
        self.modifiedDate = modifiedDate
    }
}

// MARK: - File Change Event

/// Represents a file change event for configuration files
public struct ConfigurationFileChangeEvent: Sendable {
    public enum ChangeType: Sendable {
        case modified
        case deleted
        case renamed
    }

    public let name: String
    public let url: URL
    public let changeType: ChangeType
    public let timestamp: Date

    public init(name: String, url: URL, changeType: ChangeType, timestamp: Date = Date()) {
        self.name = name
        self.url = url
        self.changeType = changeType
        self.timestamp = timestamp
    }
}

// MARK: - File Monitoring Extension

public extension ConfigurationFileManager {
    /// Start monitoring a configuration file for external changes
    func startMonitoring(configurationNamed name: String) {
        startMonitoring(url: configurationURL(forName: name))
    }

    /// Start monitoring a file URL for changes
    func startMonitoring(url: URL) {
        sourcesLock.withLock { startMonitoringLocked(url: url) }
    }

    private func startMonitoringLocked(url: URL) {
        // Don't monitor if already monitoring
        guard fileSources[url] == nil else { return }

        let fileDescriptor = open(url.path, O_EVTONLY)
        guard fileDescriptor >= 0 else {
            logger.error("Failed to open file for monitoring: \(url.path, privacy: .public)")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .delete, .rename, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )

        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let flags = source.data
            let name = url.deletingPathExtension().lastPathComponent

            self.sourcesLock.lock()
            guard self.fileSources[url] === source else {
                self.sourcesLock.unlock()
                return
            }

            let changeType: ConfigurationFileChangeEvent.ChangeType
            if flags.contains(.delete) || flags.contains(.rename) {
                self.fileSources.removeValue(forKey: url)
                source.cancel()
                if self.fileManager.fileExists(atPath: url.path) {
                    // Atomic saves replace the inode while keeping the configuration path.
                    self.startMonitoringLocked(url: url)
                    changeType = .modified
                } else {
                    changeType = flags.contains(.delete) ? .deleted : .renamed
                }
            } else {
                changeType = .modified
            }
            self.sourcesLock.unlock()

            let event = ConfigurationFileChangeEvent(name: name, url: url, changeType: changeType)
            self.fileChangePublisher.send(event)

            // Also post a notification for backward compatibility
            NotificationCenter.default.post(
                name: .configurationFileDidChange,
                object: self,
                userInfo: ["event": event]
            )
        }

        source.setCancelHandler {
            close(fileDescriptor)
        }

        fileSources[url] = source
        source.resume()

        logger.debug("Started monitoring: \(url.lastPathComponent, privacy: .public)")
    }

    /// Stop monitoring a specific file
    func stopMonitoring(url: URL) {
        sourcesLock.lock()
        defer { sourcesLock.unlock() }
        if let source = fileSources.removeValue(forKey: url) {
            source.cancel()
            logger.debug("Stopped monitoring: \(url.lastPathComponent, privacy: .public)")
        }
    }

    /// Stop monitoring a configuration by name
    func stopMonitoring(configurationNamed name: String) {
        stopMonitoring(url: configurationURL(forName: name))
    }

    /// Stop all file monitoring
    func stopAllMonitoring() {
        sourcesLock.lock()
        defer { sourcesLock.unlock() }
        fileSources.values.forEach { $0.cancel() }
        fileSources.removeAll()
        logger.debug("Stopped all file monitoring")
    }

    /// Check if a file is being monitored
    func isMonitoring(url: URL) -> Bool {
        sourcesLock.withLock { fileSources[url] != nil }
    }

    /// Get the file URL for a configuration name
    func configurationURL(forName name: String) -> URL {
        configurationsDirectory.appendingPathComponent("\(Self.sanitizeFilename(name)).json")
    }

    /// Check if a configuration file exists
    func configurationExists(named name: String) -> Bool {
        fileManager.fileExists(atPath: configurationURL(forName: name).path)
    }

    /// Get the modification date of a configuration file
    func modificationDate(forName name: String) -> Date? {
        (try? fileManager.attributesOfItem(atPath: configurationURL(forName: name).path))?[.modificationDate] as? Date
    }
}
