//
//  AppConfigurationStore.swift
//  ShareCore
//
//  Created by Codex on 2025/10/19.
//

import Combine
import Foundation
import os

private let logger = os.Logger(category: "ConfigStore")

@MainActor
public final class AppConfigurationStore: ObservableObject {
    public static let shared = AppConfigurationStore()

    /// Snapshot-only store: avoids file IO / observers so it can be rendered offscreen reliably.
    public static func makeSnapshotStore() -> AppConfigurationStore {
        AppConfigurationStore(snapshot: true)
    }

    public nonisolated static var builtInActions: [ActionConfig] {
        BuiltInActionCatalog.actions
    }

    public nonisolated static func customActions(from actions: [ActionConfig]) -> [ActionConfig] {
        BuiltInActionCatalog.customActions(from: actions)
    }

    public nonisolated static func selectionToolbarActions(from actions: [ActionConfig]) -> [ActionConfig] {
        BuiltInActionCatalog.selectionToolbarActions(from: actions)
    }

    public nonisolated static func displayName(forActionName name: String) -> String {
        BuiltInActionCatalog.displayName(forActionName: name)
    }

    @Published public private(set) var actions: [ActionConfig] = []
    @Published public private(set) var customActions: [ActionConfig] = []
    /// Names saved as the configuration's `actionBar`; `nil` shows every action in the default order.
    @Published public private(set) var actionBarNames: [String]?
    /// Actions shown in the action bar, in order.
    @Published public private(set) var barActions: [ActionConfig] = []
    @Published public private(set) var currentConfigurationName: String?

    /// Timestamp of last file modification we initiated
    private var lastSaveTimestamp: Date?

    /// Debounce interval for file change events (to avoid duplicate reloads)
    private static let fileChangeDebounceInterval: TimeInterval = 0.5

    private let preferences: AppPreferences
    private let configFileManager: ConfigurationFileManager
    private var cancellables: Set<AnyCancellable> = []

    public var defaultAction: ActionConfig? {
        barActions.first
    }

    /// Actions that are kept out of the action bar.
    public var moreActions: [ActionConfig] {
        actions.filter { !isInActionBar($0) }
    }

    init(
        snapshot: Bool = false,
        preferences: AppPreferences = .shared,
        configFileManager: ConfigurationFileManager = .shared
    ) {
        self.preferences = preferences
        self.configFileManager = configFileManager
        preferences.refreshFromDefaults()
        if snapshot {
            // Minimal, deterministic data for screenshots. No file IO, no observers, no autosave.
            rebuildActions()
            currentConfigurationName = "Snapshot"
            return
        }
        loadConfiguration()
        setupFileChangeObserver()
    }

    // MARK: - File Change Observer

    private func setupFileChangeObserver() {
        configFileManager.fileChangePublisher
            .debounce(for: .seconds(Self.fileChangeDebounceInterval), scheduler: DispatchQueue.main)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }
                Task { @MainActor in
                    await self.handleFileChange(event)
                }
            }
            .store(in: &cancellables)
    }

    private func handleFileChange(_ event: ConfigurationFileChangeEvent) async {
        // Only process changes to the current configuration
        guard event.name == currentConfigurationName else { return }

        // Ignore changes we initiated ourselves (within debounce window)
        if let lastSave = lastSaveTimestamp,
           event.timestamp.timeIntervalSince(lastSave) < Self.fileChangeDebounceInterval
        {
            logger.debug("Ignoring file change - self-initiated save")
            return
        }

        switch event.changeType {
        case .modified:
            logger.debug("External file modification detected, reloading...")
            reloadCurrentConfiguration()

        case .deleted:
            logger.warning("Configuration file deleted externally")
            // Try to reload from bundled default
            _ = tryLoadConfiguration(named: "Configuration")

        case .renamed:
            logger.warning("Configuration file renamed externally")
            // Try to find the file under a new name or reload
            reloadCurrentConfiguration()
        }
    }

    // MARK: - Public Methods

    @discardableResult
    public func updateActionBar(
        _ actions: [ActionConfig]
    ) -> Result<ConfigurationValidationResult?, ConfigurationError> {
        commit(customActions: customActions, actionBarNames: actions.map(\.name))
    }

    /// Adds or replaces a custom action, keeping the action bar in step with its name.
    @discardableResult
    public func saveCustomAction(
        _ action: ActionConfig,
        replacing actionID: ActionConfig.ID?,
        showsInActionBar: Bool
    ) -> Result<ConfigurationValidationResult?, ConfigurationError> {
        var updatedActions = customActions
        var barNames = barActions.map(\.name)
        let index = actionID.flatMap { id in updatedActions.firstIndex { $0.id == id } }
        let barIndex = index.flatMap { barNames.firstIndex(of: updatedActions[$0].name) }
        if let index {
            updatedActions[index] = action
        } else {
            updatedActions.append(action)
        }
        switch (barIndex, showsInActionBar) {
        case let (barIndex?, true): barNames[barIndex] = action.name
        case let (barIndex?, false): barNames.remove(at: barIndex)
        case (nil, true): barNames.append(action.name)
        case (nil, false): break
        }
        return commit(customActions: updatedActions, actionBarNames: barNames)
    }

    @discardableResult
    public func deleteCustomAction(
        id: ActionConfig.ID
    ) -> Result<ConfigurationValidationResult?, ConfigurationError> {
        commit(
            customActions: customActions.filter { $0.id != id },
            actionBarNames: barActions.filter { $0.id != id }.map(\.name)
        )
    }

    public func isInActionBar(_ action: ActionConfig) -> Bool {
        barActions.contains { $0.id == action.id }
    }

    /// Whether a custom action can use this name: names are unique, ignoring case, across all actions.
    public func isActionNameAvailable(_ name: String, excluding actionID: ActionConfig.ID?) -> Bool {
        let key = BuiltInActionCatalog.nameKey(name)
        guard !key.isEmpty, !BuiltInActionCatalog.reservedNameKeys.contains(key) else { return false }
        return !customActions.contains { $0.id != actionID && BuiltInActionCatalog.nameKey($0.name) == key }
    }

    private func commit(
        customActions newCustomActions: [ActionConfig],
        actionBarNames newBarNames: [String]?
    ) -> Result<ConfigurationValidationResult?, ConfigurationError> {
        let adjusted = Self.uniquelyNamed(Self.customActions(from: newCustomActions))
        let validationResult = ConfigurationValidator.shared.validateInMemory(
            actions: adjusted
        )
        // Apply changes even with warnings, but log them
        for warning in validationResult.warnings {
            logger.warning("Validation warning: \(warning.message, privacy: .private)")
        }
        guard !validationResult.hasErrors else {
            return .failure(.validationFailed(validationResult))
        }

        let previousCustomActions = customActions
        let previousBarNames = actionBarNames
        customActions = adjusted
        actionBarNames = Self.normalizedActionBar(newBarNames, customActions: adjusted)
        rebuildActions()
        if case let .failure(error) = saveConfiguration() {
            customActions = previousCustomActions
            actionBarNames = previousBarNames
            rebuildActions()
            return .failure(error)
        }

        return .success(validationResult.issues.isEmpty ? nil : validationResult)
    }

    public func isBuiltInAction(_ action: ActionConfig) -> Bool {
        BuiltInActionCatalog.isBuiltInAction(action)
    }

    /// The current actions in the form that is saved, exported and shown in the editor.
    public var configuration: AppConfiguration {
        AppConfiguration(
            version: AppConfiguration.currentVersion,
            actionBar: actionBarNames,
            actions: customActions.map(AppConfiguration.ActionEntry.from)
        )
    }

    /// Makes the configuration saved as `name` the current one. Returns `false` when there is no such file.
    @discardableResult
    public func switchConfiguration(to name: String) -> Bool {
        guard name != currentConfigurationName else { return true }
        guard configFileManager.configurationExists(named: name) else {
            logger.warning("Ignoring switch to a configuration that does not exist")
            return false
        }
        if let currentConfigurationName {
            configFileManager.stopMonitoring(configurationNamed: currentConfigurationName)
        }
        currentConfigurationName = name
        preferences.setCurrentConfigName(name)
        configFileManager.startMonitoring(configurationNamed: name)
        return true
    }

    /// Saves an imported or edited configuration as `name` and makes it current.
    public func adopt(_ config: AppConfiguration, named name: String) throws {
        try configFileManager.saveConfiguration(config, name: name)
        lastSaveTimestamp = Date()
        switchConfiguration(to: name)
        applyActions(config.actions.map { $0.toActionConfig() }, actionBar: config.actionBar)
    }

    /// Shows the actions without saving them, as part of a load.
    func applyActions(_ actions: [ActionConfig], actionBar: [String]?) {
        customActions = Self.uniquelyNamed(Self.customActions(from: actions))
        actionBarNames = Self.normalizedActionBar(actionBar, customActions: customActions)
        rebuildActions()
    }

    /// Reload the current configuration from disk
    public func reloadCurrentConfiguration() {
        guard let name = currentConfigurationName else { return }

        if tryLoadConfiguration(named: name) {
            logger.info("Reloaded '\(name, privacy: .private(mask: .hash))' — \(self.actions.count, privacy: .public) actions")
        } else {
            logger.error("Failed to reload '\(name, privacy: .private(mask: .hash))'")
        }
    }

    // MARK: - Persistence using ConfigurationFileManager

    private func loadConfiguration() {
        // Copy bundled default to App Group if needed
        configFileManager.copyBundledDefaultIfNeeded(to: "Configuration")

        let savedName = preferences.currentConfigName.flatMap { name in
            name != "Configuration" && configFileManager.configurationExists(named: name) ? name : nil
        }
        if let savedName, tryLoadConfiguration(named: savedName) {
            logger.info("Restored active configuration '\(savedName, privacy: .private(mask: .hash))'")
            return
        }

        if tryLoadConfiguration(named: "Configuration") {
            logger.info("Loaded configuration — \(self.customActions.count, privacy: .public) custom actions")
            if let savedName {
                // The person's file is still there; try it again on the next launch unless they save another one.
                preferences.setCurrentConfigName(savedName)
            }
        } else {
            logger.error("Failed to load configuration, starting without custom actions")
            startEmptyConfiguration()
        }
    }

    private func tryLoadConfiguration(named name: String) -> Bool {
        do {
            let config = try configFileManager.loadConfiguration(named: name)
            let validationResult = ConfigurationValidator.shared.validate(config)

            if validationResult.hasErrors {
                logger.error("Configuration '\(name, privacy: .private(mask: .hash))' has validation errors:")
                for error in validationResult.errors {
                    logger.error("  - \(error.message, privacy: .private)")
                }
                // Still load with warnings, but fail on errors
                return false
            }

            if validationResult.hasWarnings {
                logger.warning("Configuration '\(name, privacy: .private(mask: .hash))' has validation warnings:")
                for warning in validationResult.warnings {
                    logger.warning("  - \(warning.message, privacy: .private)")
                }
            }

            applyActions(config.actions.map { $0.toActionConfig() }, actionBar: config.actionBar)
            currentConfigurationName = name
            preferences.setCurrentConfigName(name)
            configFileManager.startMonitoring(configurationNamed: name)
            return true
        } catch {
            logger.error("Failed to load config '\(name, privacy: .private(mask: .hash))': \(error, privacy: .public)")
            return false
        }
    }

    /// Starts without custom actions but leaves the file that failed to load, and the saved name, alone:
    /// a file that was only temporarily unreadable is picked up again on the next launch.
    private func startEmptyConfiguration() {
        applyActions([], actionBar: nil)
        currentConfigurationName = "New Configuration"
    }

    private func saveConfiguration() -> Result<Void, ConfigurationError> {
        guard let configName = currentConfigurationName else {
            logger.error("No current configuration name set, skipping save")
            return .failure(.noActiveConfiguration)
        }

        do {
            try configFileManager.saveConfiguration(configuration, name: configName)
            lastSaveTimestamp = Date()
            preferences.setCurrentConfigName(configName)
            logger.info("Saved configuration to '\(configName, privacy: .private(mask: .hash)).json'")
            return .success(())
        } catch {
            logger.error("Failed to save configuration: \(error, privacy: .public)")
            return .failure(.fileWriteFailed(error))
        }
    }

    private func rebuildActions() {
        actions = Self.builtInActions + customActions
        let listed = (actionBarNames ?? []).compactMap { name in actions.first { $0.name == name } }
        barActions = listed.isEmpty ? actions : listed
    }

    /// Older configurations allowed repeated names; later copies get a numeric suffix so names stay unique.
    nonisolated static func uniquelyNamed(_ customActions: [ActionConfig]) -> [ActionConfig] {
        var takenKeys = BuiltInActionCatalog.reservedNameKeys
        return customActions.map { action in
            let baseName = action.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var name = baseName
            var suffix = 2
            while !takenKeys.insert(BuiltInActionCatalog.nameKey(name)).inserted {
                name = "\(baseName) \(suffix)"
                suffix += 1
            }
            return ActionConfig(
                id: ActionConfig.customActionID(forName: name),
                name: name,
                prompt: action.prompt,
                outputType: action.outputType,
                category: action.category
            )
        }
    }

    /// Drops unknown names, and stores `nil` while the bar matches the default order.
    private nonisolated static func normalizedActionBar(
        _ names: [String]?,
        customActions: [ActionConfig]
    ) -> [String]? {
        guard let names else { return nil }
        let defaultNames = (builtInActions + customActions).map(\.name)
        let known = names.filter(defaultNames.contains)
        return known == defaultNames ? nil : known
    }
}
