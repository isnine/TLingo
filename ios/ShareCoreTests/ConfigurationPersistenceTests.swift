//
//  ConfigurationPersistenceTests.swift
//  ShareCoreTests
//

import Combine
import Foundation
@testable import ShareCore
import Testing

@Suite("Configuration persistence")
struct ConfigurationPersistenceTests {
    @MainActor
    @Test("Store restores the persisted active configuration")
    func restoresPersistedActiveConfiguration() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }

        try harness.save("Configuration", actions: [.init(name: "Fallback Action", prompt: "Fallback")])
        try harness.save("Work", actions: [.init(name: "Restored Action", prompt: "Restored")])
        harness.preferences.setCurrentConfigName("Work")

        let store = harness.makeStore()

        #expect(store.currentConfigurationName == "Work")
        #expect(store.customActions.map(\.name) == ["Restored Action"])
    }

    @MainActor
    @Test("Store safely falls back when the persisted configuration is missing")
    func fallsBackWhenPersistedConfigurationIsMissing() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }

        try harness.save("Configuration", actions: [.init(name: "Fallback Action", prompt: "Fallback")])
        harness.preferences.setCurrentConfigName("Missing")

        let store = harness.makeStore()

        #expect(store.currentConfigurationName == "Configuration")
        #expect(store.customActions.map(\.name) == ["Fallback Action"])
        #expect(harness.preferences.currentConfigName == "Configuration")
    }

    @MainActor
    @Test("An unreadable configuration is left alone and picked up again once it can be read")
    func unreadableConfigurationIsNotReplaced() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        let fileURL = harness.manager.configurationURL(forName: "Configuration")
        let broken = Data("{ not json".utf8)
        try broken.write(to: fileURL)

        let store = harness.makeStore()
        #expect(store.customActions.isEmpty)
        #expect(try Data(contentsOf: fileURL) == broken)

        try harness.save("Configuration", actions: [.init(name: "Recovered", prompt: "Prompt")])
        #expect(harness.makeStore().customActions.map(\.name) == ["Recovered"])
    }

    @MainActor
    @Test("A selected configuration that cannot be read stays selected for the next launch")
    func unreadableSelectionStaysSelected() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        try harness.save("Configuration", actions: [.init(name: "Fallback Action", prompt: "Fallback")])
        try Data("{ not json".utf8).write(to: harness.manager.configurationURL(forName: "Work"))
        harness.preferences.setCurrentConfigName("Work")

        #expect(harness.makeStore().customActions.map(\.name) == ["Fallback Action"])

        try harness.save("Work", actions: [.init(name: "Recovered", prompt: "Prompt")])
        #expect(harness.makeStore().customActions.map(\.name) == ["Recovered"])
    }

    @MainActor
    @Test("Actions added after a failed load are kept on the next launch")
    func actionsAddedAfterFailedLoadPersist() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        try Data("{ not json".utf8).write(to: harness.manager.configurationURL(forName: "Configuration"))

        let store = harness.makeStore()
        _ = try store.saveCustomAction(
            ActionConfig(name: "Added", prompt: "Prompt"),
            replacing: nil,
            showsInActionBar: false
        ).get()

        #expect(harness.makeStore().customActions.map(\.name) == ["Added"])
    }

    @MainActor
    @Test("A link cannot switch to a configuration that does not exist")
    func switchingToMissingConfigurationIsIgnored() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        try harness.save("Configuration", actions: [.init(name: "Mine", prompt: "Prompt")])
        let store = harness.makeStore()

        #expect(!store.switchConfiguration(to: "Missing"))
        #expect(store.currentConfigurationName == "Configuration")
        #expect(harness.preferences.currentConfigName == "Configuration")
    }

    @Test("Configuration files round-trip through an atomic save")
    func configurationFilesRoundTripAtomically() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        try harness.save("Atomic", actions: [.init(name: "Custom", prompt: "Prompt")])
        let loaded = try harness.manager.loadConfiguration(named: "Atomic")

        #expect(loaded.actions.map(\.name) == ["Custom"])
        #expect(loaded.actions.map(\.prompt) == ["Prompt"])
    }

    @Test("Monitoring survives repeated atomic configuration saves")
    func monitoringSurvivesAtomicSaves() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        let events = FileChangeEvents()
        let subscription = harness.manager.fileChangePublisher.sink { events.append($0) }
        defer { subscription.cancel() }

        try harness.save("Atomic")
        harness.manager.startMonitoring(configurationNamed: "Atomic")

        for index in 0 ..< 3 {
            try harness.save("Atomic", actions: [.init(name: "Action \(index)", prompt: "Prompt")])
            let event = try #require(events.next())
            #expect(event.name == "Atomic")
            #expect(harness.isMonitoring("Atomic"))
            guard case .modified = event.changeType else {
                Issue.record("Atomic replacement must be reported as modification")
                return
            }
        }
    }

    @Test("Deleting a monitored configuration releases its watcher")
    func deletionReleasesWatcher() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        let events = FileChangeEvents()
        let subscription = harness.manager.fileChangePublisher.sink { events.append($0) }
        defer { subscription.cancel() }

        try harness.save("Deleted")
        harness.manager.startMonitoring(configurationNamed: "Deleted")
        try harness.manager.deleteConfiguration(named: "Deleted")
        let event = try #require(events.next())
        guard case .deleted = event.changeType else {
            Issue.record("Removing the path must be reported as deletion")
            return
        }
        #expect(!harness.isMonitoring("Deleted"))

        try harness.save("Deleted")
        harness.manager.startMonitoring(configurationNamed: "Deleted")
        try harness.save("Deleted")
        let replacement = try #require(events.next())
        guard case .modified = replacement.changeType else {
            Issue.record("A recreated configuration must support a new watcher")
            return
        }
    }

    @Test("Stopping during atomic replacement does not resurrect a watcher")
    func stoppingDuringReplacementKeepsMonitoringStopped() throws {
        let harness = try TestHarness()
        defer { harness.cleanup() }
        let events = FileChangeEvents()
        let subscription = harness.manager.fileChangePublisher.sink { events.append($0) }
        defer { subscription.cancel() }

        try harness.save("Stopped")
        harness.manager.startMonitoring(configurationNamed: "Stopped")
        try harness.save("Stopped")
        harness.manager.stopMonitoring(configurationNamed: "Stopped")

        // Let an already accepted event finish before checking future writes.
        while events.next(timeout: 0.2) != nil {}
        #expect(!harness.isMonitoring("Stopped"))
        try harness.save("Stopped")
        #expect(events.next(timeout: 0.3) == nil)
    }

    @MainActor
    @Test("Store reports configuration save failures")
    func reportsSaveFailure() throws {
        let harness = try TestHarness(blockDirectory: true)
        defer { harness.cleanup() }
        let store = harness.makeStore()

        let action = ActionConfig(name: "Unsaved", prompt: "Prompt")
        switch store.saveCustomAction(action, replacing: nil, showsInActionBar: false) {
        case .success:
            Issue.record("Expected the action update to report the save failure")
        case let .failure(error):
            guard case .fileWriteFailed = error else {
                Issue.record("Expected fileWriteFailed, got \(error)")
                return
            }
            #expect(store.customActions.isEmpty)
        }
    }
}

private final class FileChangeEvents: @unchecked Sendable {
    private let lock = NSLock()
    private let available = DispatchSemaphore(value: 0)
    private var events: [ConfigurationFileChangeEvent] = []

    func append(_ event: ConfigurationFileChangeEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
        available.signal()
    }

    func next(timeout: TimeInterval = 3) -> ConfigurationFileChangeEvent? {
        guard available.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return events.removeFirst()
    }
}

private final class TestHarness {
    let rootURL: URL
    let defaultsName: String
    let preferences: AppPreferences
    let manager: ConfigurationFileManager

    init(blockDirectory: Bool = false) throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigurationPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        defaultsName = "ConfigurationPersistenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        preferences = AppPreferences(defaults: defaults)

        if blockDirectory {
            try Data("blocked".utf8).write(to: rootURL)
        } else {
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        }
        manager = ConfigurationFileManager(configurationsDirectory: rootURL)
    }

    func save(_ name: String, actions: [AppConfiguration.ActionEntry] = []) throws {
        try manager.saveConfiguration(AppConfiguration(actions: actions), name: name)
    }

    func isMonitoring(_ name: String) -> Bool {
        manager.isMonitoring(url: manager.configurationURL(forName: name))
    }

    @MainActor
    func makeStore() -> AppConfigurationStore {
        AppConfigurationStore(preferences: preferences, configFileManager: manager)
    }

    func cleanup() {
        manager.stopAllMonitoring()
        try? FileManager.default.removeItem(at: rootURL)
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }
}
