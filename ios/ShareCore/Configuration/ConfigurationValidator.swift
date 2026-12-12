//
//  ConfigurationValidator.swift
//  ShareCore
//
//  Created by AI Assistant on 2026/01/01.
//

import Foundation

/// Validates configuration integrity and compatibility
public struct ConfigurationValidator: Sendable {
    public static let shared = ConfigurationValidator()

    /// Supported major version range (inclusive)
    public static let supportedVersionRange = 1 ... 1

    private init() {}

    // MARK: - Full Configuration Validation

    /// Validate an AppConfiguration and return all issues found
    public func validate(_ config: AppConfiguration) -> ConfigurationValidationResult {
        ConfigurationValidationResult(
            issues: validateVersion(config.version) + validateActions(config.actions) + validateActionBar(config)
        )
    }

    /// Validate in-memory configuration (actions only)
    @MainActor
    public func validateInMemory(
        actions: [ActionConfig]
    ) -> ConfigurationValidationResult {
        var issues: [ConfigurationValidationIssue] = []
        for action in actions {
            if action.name.whitespaceTrimmed.isEmpty {
                issues.append(.emptyActionName)
            }
            if action.prompt.whitespaceTrimmed.isEmpty {
                issues.append(.emptyActionPrompt(actionName: action.name))
            }
        }
        return ConfigurationValidationResult(issues: issues + duplicateNameIssues(actions.map(\.name)))
    }

    // MARK: - Version Validation

    private func validateVersion(_ version: String) -> [ConfigurationValidationIssue] {
        let components = version.split(separator: ".").compactMap { Int($0) }
        guard components.count >= 2 else {
            return [.invalidVersionFormat(version: version)]
        }
        let range = Self.supportedVersionRange
        guard range.contains(components[0]) else {
            return [
                .unsupportedVersion(
                    version: version,
                    supportedRange: "\(range.lowerBound).x.x - \(range.upperBound).x.x"
                ),
            ]
        }
        return []
    }

    // MARK: - Action Validation

    private func validateActions(
        _ actions: [AppConfiguration.ActionEntry]
    ) -> [ConfigurationValidationIssue] {
        var issues: [ConfigurationValidationIssue] = []
        for action in actions {
            if action.name.isEmpty {
                issues.append(.emptyActionName)
            }
            if action.prompt.isEmpty {
                issues.append(.emptyActionPrompt(actionName: action.name))
            }
            if let outputType = action.outputType,
               OutputType(rawValue: outputType) == nil
            {
                issues.append(.invalidOutputType(actionName: action.name, outputType: outputType))
            }
        }
        return issues + duplicateNameIssues(actions.map(\.name))
    }

    private func validateActionBar(_ config: AppConfiguration) -> [ConfigurationValidationIssue] {
        let knownNames = Set(BuiltInActionCatalog.actions.map(\.name) + config.actions.map(\.name))
        return (config.actionBar ?? []).filter { !knownNames.contains($0) }.map { .unknownActionBarName(actionName: $0) }
    }

    /// One issue for every action whose name already appeared earlier in the list, ignoring case.
    private func duplicateNameIssues(_ names: [String]) -> [ConfigurationValidationIssue] {
        var seenNames: Set<String> = []
        return names.compactMap {
            seenNames.insert(BuiltInActionCatalog.nameKey($0)).inserted ? nil : .duplicateActionName(actionName: $0)
        }
    }
}

// MARK: - Validation Result

public struct ConfigurationValidationResult: Sendable {
    public let issues: [ConfigurationValidationIssue]

    public var isValid: Bool {
        !hasErrors
    }

    public var hasErrors: Bool {
        issues.contains { $0.severity == .error }
    }

    public var hasWarnings: Bool {
        issues.contains { $0.severity == .warning }
    }

    public var errors: [ConfigurationValidationIssue] {
        issues.filter { $0.severity == .error }
    }

    public var warnings: [ConfigurationValidationIssue] {
        issues.filter { $0.severity == .warning }
    }

    public init(issues: [ConfigurationValidationIssue]) {
        self.issues = issues
    }

    /// Empty result with no issues
    public static let valid = ConfigurationValidationResult(issues: [])
}

// MARK: - Validation Issue

public enum ConfigurationValidationIssue: Sendable, Equatable {
    // Version issues
    case invalidVersionFormat(version: String)
    case unsupportedVersion(version: String, supportedRange: String)

    // Action issues
    case emptyActionName
    case emptyActionPrompt(actionName: String)
    case invalidOutputType(actionName: String, outputType: String)
    case duplicateActionName(actionName: String)
    case unknownActionBarName(actionName: String)

    /// Severity level of the issue
    public var severity: ValidationSeverity {
        switch self {
        // Errors - prevent saving or loading
        case .invalidVersionFormat,
             .unsupportedVersion,
             .invalidOutputType:
            return .error

        // Warnings - allow saving but notify user
        case .emptyActionName,
             .emptyActionPrompt,
             .duplicateActionName,
             .unknownActionBarName:
            return .warning
        }
    }

    /// Human-readable description
    public var message: String {
        switch self {
        case let .invalidVersionFormat(version):
            return String(localized: "Invalid version format: '\(version)'. Expected format: X.Y.Z")
        case let .unsupportedVersion(version, supportedRange):
            return String(localized: "Version '\(version)' is not supported. Supported range: \(supportedRange)")
        case .emptyActionName:
            return String(localized: "Action has empty name")
        case let .emptyActionPrompt(actionName):
            return String(localized: "Action '\(actionName)' has empty prompt")
        case let .invalidOutputType(actionName, outputType):
            return String(localized: "Action '\(actionName)' has invalid output type: '\(outputType)'")
        case let .duplicateActionName(actionName):
            return String(localized: "Duplicate action name: '\(actionName)'")
        case let .unknownActionBarName(actionName):
            return String(localized: "Action bar lists an unknown action: '\(actionName)'")
        }
    }
}

// MARK: - Severity

public enum ValidationSeverity: String, Sendable {
    case error
    case warning
}
