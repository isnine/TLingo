//
//  LLMServiceError.swift
//  ShareCore
//
//  Created by Codex on 2025/10/19.
//

import Foundation

public enum LLMServiceError: LocalizedError {
    case emptyContent
    case visionNotSupported(modelName: String)
    case imageTranslationDisabled
    case trialUnavailable
    case streamError(message: String)

    public var errorDescription: String? {
        switch self {
        case .emptyContent:
            return String(localized: "No content returned from the model")
        case .imageTranslationDisabled:
            return String(localized: "Image translation is temporarily unavailable.")
        case .trialUnavailable:
            return String(localized: "The free trial isn't available on this device right now. Please try again later.")
        case let .visionNotSupported(modelName):
            return String(localized: "\(modelName) does not support image input")
        case let .streamError(message):
            return message.isEmpty
                ? String(localized: "The model stopped responding with an error")
                : message
        }
    }
}
