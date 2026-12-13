import Foundation

public struct HistoryAnnotationContext: Hashable, Sendable {
    public let recordID: UUID
    public let targets: [String: UUID]

    public init(
        recordID: UUID,
        targets: [String: UUID]
    ) {
        self.recordID = recordID
        self.targets = targets
    }
}

public struct ConversationSession: Identifiable {
    public let id: UUID
    public let model: ModelConfig
    public let action: ActionConfig
    public let availableModels: [ModelConfig]
    public var messages: [ChatMessage]
    public var isStreaming: Bool
    public var streamingText: String
    /// Pre-filled user input to send immediately when the conversation opens.
    public var pendingInput: String?
    public var annotationContext: HistoryAnnotationContext?
    /// False opens on `model` instead of the last model picked in any chat.
    public var restoresChatModel: Bool

    public init(
        id: UUID = UUID(),
        model: ModelConfig,
        action: ActionConfig,
        availableModels: [ModelConfig] = [],
        messages: [ChatMessage],
        isStreaming: Bool = false,
        streamingText: String = "",
        pendingInput: String? = nil,
        annotationContext: HistoryAnnotationContext? = nil,
        restoresChatModel: Bool = true
    ) {
        self.id = id
        self.model = model
        self.action = action
        self.availableModels = availableModels
        self.messages = messages
        self.isStreaming = isStreaming
        self.streamingText = streamingText
        self.pendingInput = pendingInput
        self.annotationContext = annotationContext
        self.restoresChatModel = restoresChatModel
    }
}
