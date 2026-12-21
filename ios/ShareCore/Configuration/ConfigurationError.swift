//
//  ConfigurationError.swift
//  ShareCore
//

import Foundation

public enum ConfigurationError: LocalizedError, Sendable {
    case decodingFailed(Error)
    case validationFailed(ConfigurationValidationResult)
    case fileWriteFailed(Error)
    case noActiveConfiguration

    public var errorDescription: String? {
        switch self {
        case let .decodingFailed(error):
            return String(localized: "Failed to decode configuration: \(error.localizedDescription)")
        case let .validationFailed(result):
            let errorMessages = result.errors.map(\.message).joined(separator: "; ")
            return String(localized: "Configuration validation failed: \(errorMessages)")
        case let .fileWriteFailed(error):
            return String(localized: "Failed to write configuration file: \(error.localizedDescription)")
        case .noActiveConfiguration:
            return String(localized: "No active configuration to save")
        }
    }
}
