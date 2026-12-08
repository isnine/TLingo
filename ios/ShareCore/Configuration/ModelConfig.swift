//
//  ModelConfig.swift
//  ShareCore
//
//  Created by Codex on 2025/01/27.
//

import Foundation

public struct ModelTagStyle: Hashable, Codable, Sendable {
    public let textColor: String?
    public let backgroundColor: String?

    public init(textColor: String? = nil, backgroundColor: String? = nil) {
        self.textColor = textColor
        self.backgroundColor = backgroundColor
    }
}

/// Represents a single model available from the cloud API
public struct ModelConfig: Identifiable, Hashable, Codable, Sendable {
    /// Unique model identifier (e.g., "gpt-4.1-nano")
    public let id: String

    /// Human-readable display name (e.g., "GPT-4.1 Nano")
    public let displayName: String

    /// Whether this model is the default selection
    public let isDefault: Bool

    /// Whether this model requires a premium subscription
    public let isPremium: Bool

    /// Whether this model supports vision (image input)
    public let supportsVision: Bool

    /// Optional tags from server (e.g., "latest")
    public let tags: [String]

    public let tagStyles: [String: ModelTagStyle]

    /// Whether this model is hidden by default (collapsed in UI)
    public let hidden: Bool

    private enum CodingKeys: String, CodingKey {
        case id, displayName, isDefault, isPremium, supportsVision, tags, tagStyles, hidden
    }

    public init(
        id: String,
        displayName: String,
        isDefault: Bool = false,
        isPremium: Bool = false,
        supportsVision: Bool = true,
        tags: [String] = [],
        tagStyles: [String: ModelTagStyle] = [:],
        hidden: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.isDefault = isDefault
        self.isPremium = isPremium
        self.supportsVision = supportsVision
        self.tags = tags
        self.tagStyles = tagStyles
        self.hidden = hidden
    }

    /// Well-known identifier for the on-device Apple Translate model.
    public static let appleTranslateID = "apple-translate"

    public static let microsoftTranslateID = "microsoft-translate"

    /// Well-known identifier for the free GPT-5 Nano model.
    public static let nanoModelID = "gpt-5-nano"

    /// Legacy free cloud model IDs merged into the unified `free-model` catalog entry.
    public static let retiredFreeCloudModelIDs: Set<String> = [
        "gpt-5-mini",
        "gemini-3.8-flash",
    ]

    /// Well-known identifier for the on-device Apple Foundation Model.
    public static let foundationModelID = "apple-foundation-model"

    /// Well-known identifier for Apple Private Cloud Compute.
    public static let privateCloudModelID = "apple-private-cloud"

    /// Pre-built ModelConfig for Apple Translate.
    public static let appleTranslate = ModelConfig(
        id: appleTranslateID,
        displayName: "Apple Translate",
        isDefault: false,
        isPremium: false,
        supportsVision: false,
        tags: ["on-device"],
        hidden: false
    )

    public static let microsoftTranslate = ModelConfig(
        id: microsoftTranslateID,
        displayName: String(localized: "Microsoft Translate"),
        supportsVision: false
    )

    /// Pre-built ModelConfig for GPT-5 Nano, the fallback chat model when no cached model applies.
    public static let nanoModel = ModelConfig(
        id: nanoModelID,
        displayName: "GPT-5 Nano",
        isDefault: true,
        isPremium: false
    )

    /// Pre-built ModelConfig for Apple Foundation Model.
    public static let foundationModel = ModelConfig(
        id: foundationModelID,
        displayName: "Apple Foundation Model",
        isDefault: false,
        isPremium: false,
        supportsVision: false,
        tags: ["on-device"],
        hidden: false
    )

    /// Pre-built ModelConfig for Apple Private Cloud Compute.
    public static let privateCloudModel = ModelConfig(
        id: privateCloudModelID,
        displayName: "Apple Private Cloud",
        isDefault: false,
        isPremium: false,
        supportsVision: false,
        tags: ["private-cloud"],
        hidden: false
    )

    public static var appleIntelligenceModels: [ModelConfig] {
        [foundationModel, privateCloudModel]
    }

    /// Built-in direct translation services, in display order. Apple Translate is
    /// included only when the platform supports it.
    public static var translationServices: [ModelConfig] {
        var services = [microsoftTranslate]
        if AppleTranslationService.shared.isAvailable {
            services.insert(appleTranslate, at: 0)
        }
        return services
    }

    /// How a model is executed. The single place that classifies a model ID.
    public enum Backend: Sendable {
        case appleTranslate, microsoftTranslate, foundationModel, privateCloud, customEndpoint, worker
    }

    public var backend: Backend { Self.backend(forID: id) }

    public static func backend(forID id: String) -> Backend {
        switch id {
        case appleTranslateID: .appleTranslate
        case microsoftTranslateID: .microsoftTranslate
        case foundationModelID: .foundationModel
        case privateCloudModelID: .privateCloud
        default: isCustomEndpointID(id) ? .customEndpoint : .worker
        }
    }

    /// Whether this is a non-LLM direct translation service.
    public var isDirectTranslation: Bool { Self.isDirectTranslationID(id) }

    /// Whether this model uses an Apple Foundation Model (on-device or Private Cloud Compute).
    public var isFoundationModel: Bool { Self.isFoundationModelID(id) }

    /// Whether this model uses Apple Private Cloud Compute.
    public var isPrivateCloudModel: Bool { backend == .privateCloud }

    /// Whether this model is executed through the cloud Worker.
    public var isCloudModel: Bool { backend == .worker }

    /// Namespaces discovered models so they cannot collide with cloud catalog IDs.
    static let customEndpointIDPrefix = "custom-endpoint:"

    public static func isCustomEndpointID(_ id: String) -> Bool {
        id.hasPrefix(customEndpointIDPrefix)
    }

    /// Whether this model is served by the user's own endpoint.
    public var isCustomEndpoint: Bool { backend == .customEndpoint }

    /// The identifier the serving endpoint knows this model by.
    public var upstreamID: String {
        isCustomEndpoint ? String(id.dropFirst(Self.customEndpointIDPrefix.count)) : id
    }

    /// The first free cloud model in catalog order, preferring models the AI section shows
    /// instead of collapsed ones.
    public static func firstFreeCloudModel(in cloudModels: [ModelConfig]) -> ModelConfig? {
        let freeModels = cloudModels.filter { $0.isCloudModel && !$0.isPremium }
        return freeModels.first(where: { !$0.hidden }) ?? freeModels.first
    }

    /// Server-controlled free cloud models for onboarding demos (`isDefault` on `/models`),
    /// falling back to the first visible free cloud model.
    public static func onboardingFreeCloudModels(in cloudModels: [ModelConfig]) -> [ModelConfig] {
        let freeModels = cloudModels.filter { $0.isCloudModel && !$0.isPremium && !$0.hidden }
        let defaults = freeModels.filter(\.isDefault)
        if !defaults.isEmpty {
            return defaults
        }
        return firstFreeCloudModel(in: cloudModels).map { [$0] } ?? []
    }

    /// First-run selection: Microsoft Translate plus the first free AI model.
    public static func defaultEnabledModelIDs(cloudModels: [ModelConfig]) -> Set<String> {
        var ids: Set<String> = [microsoftTranslateID]
        if let model = firstFreeCloudModel(in: cloudModels) {
            ids.insert(model.id)
        }
        return ids
    }

    /// Whether the given model ID refers to a non-LLM direct translation service.
    public static func isDirectTranslationID(_ id: String) -> Bool {
        switch backend(forID: id) {
        case .appleTranslate, .microsoftTranslate: true
        default: false
        }
    }

    /// Whether the given model ID refers to an Apple Foundation Model.
    public static func isFoundationModelID(_ id: String) -> Bool {
        switch backend(forID: id) {
        case .foundationModel, .privateCloud: true
        default: false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        isDefault = try container.decode(Bool.self, forKey: .isDefault)
        isPremium = try container.decode(Bool.self, forKey: .isPremium)
        supportsVision = try container.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? true
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        // Styling is cosmetic: malformed metadata must not hide the model list.
        tagStyles = (try? container.decode([String: ModelTagStyle].self, forKey: .tagStyles)) ?? [:]
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }
}

/// Response from /models API endpoint
public struct ModelsResponse: Codable, Sendable {
    public let models: [ModelConfig]

    public init(models: [ModelConfig]) {
        self.models = models
    }
}

// MARK: - Cloud Service Constants

public enum CloudServiceConstants {
    /// Cloud service endpoint (Cloudflare Worker)
    public static var endpoint: URL { AppSecrets.cloudEndpoint }

    /// Shared secret for HMAC signing
    public static var secret: String { AppSecrets.cloudSecret }

    /// API version parameter
    public static let apiVersion = AppSecrets.cloudAPIVersion
}
