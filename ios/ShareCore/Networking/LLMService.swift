//
//  LLMService.swift
//  ShareCore
//
//  Created by Codex on 2025/10/19.
//
import Foundation
import os

private let logger = os.Logger(category: "LLMService")

/// Represents a streaming update that can be either plain text or sentence pairs.
public enum StreamingUpdate: Sendable {
    case text(String)
    case sentencePairs([SentencePair])
}

public struct ConversationResponse: Sendable, Equatable {
    public let reasoning: String
    public let content: String

    public init(reasoning: String = "", content: String) {
        self.reasoning = reasoning
        self.content = content
    }
}

public struct HistoryAnnotationToolRequest: Sendable {
    public let targetID: String
    public let markdown: String
}

public struct HistoryAnnotationToolResult: Sendable {
    public let success: Bool
    public let message: String
}

public final class LLMService {
    public static let shared = LLMService()

    private let urlSession: URLSession
    private let foundationModelService: FoundationModelService
    private let trialDeviceID: @MainActor @Sendable (URLSession) async throws -> String

    private static let lowLatencyReasoningModelIDs: Set<String> = [
        "gpt-5",
        "gpt-5-mini",
        "gpt-5-nano",
        "gpt-5.4",
        "gpt-5.4-mini",
        "gpt-5.4-nano",
    ]

    private static func reasoningEffort(for model: ModelConfig, action: ActionConfig) -> String? {
        lowLatencyReasoningModelIDs.contains(model.id.lowercased()) && action.category == .translation
            ? "minimal"
            : nil
    }

    public convenience init(
        urlSession: URLSession = NetworkSession.shared,
        foundationModelService: FoundationModelService = .shared
    ) {
        self.init(
            urlSession: urlSession,
            foundationModelService: foundationModelService,
            trialDeviceID: { try await OnboardingTrialService.deviceID(using: $0) }
        )
    }

    init(
        urlSession: URLSession,
        foundationModelService: FoundationModelService = .shared,
        trialDeviceID: @escaping @MainActor @Sendable (URLSession) async throws -> String
    ) {
        self.urlSession = urlSession
        self.foundationModelService = foundationModelService
        self.trialDeviceID = trialDeviceID
    }

    private static let suggestionsRegex: NSRegularExpression = {
        do {
            return try NSRegularExpression(
                pattern: #"\[SUGGESTIONS:\s*(.+?)\]"#,
                options: [.caseInsensitive]
            )
        } catch {
            preconditionFailure("Invalid suggestions regex: \(error)")
        }
    }()

    /// Removes legacy suggestion markers from response text without exposing them as actions.
    static func strippingSuggestionMarkers(from text: String) -> String {
        let fullRange = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = suggestionsRegex.firstMatch(in: text, options: [], range: fullRange),
              let matchRange = Range(match.range, in: text)
        else {
            return text
        }
        return text.replacingCharacters(in: matchRange, with: "").whitespaceTrimmed
    }

    public func perform(
        text: String,
        with action: ActionConfig,
        models: [ModelConfig],
        images: [ImageAttachment] = [],
        targetLanguageDescriptor: String,
        sourceLanguageDescriptor: String = "",
        onboardingTrial: Bool = false,
        refreshEntitlement: Bool = true,
        cachedIsPremium: Bool? = nil,
        cachedUsageSubject: UsageSubject? = nil,
        timingTraces: [String: TranslationTimingTrace] = [:],
        partialHandler: (@Sendable (String, StreamingUpdate) -> Void)? = nil,
        completionHandler: (@MainActor @Sendable (ModelExecutionResult) -> Void)? = nil
    ) async -> [ModelExecutionResult] {
        let hasImages = !images.isEmpty
        if hasImages, !action.allowsImageInput {
            let results = models.map {
                ModelExecutionResult(modelID: $0.id, duration: 0, response: .failure(LLMServiceError.imageTranslationDisabled))
            }
            if let completionHandler {
                for result in results {
                    await completionHandler(result)
                }
            }
            return results
        }
        let resolvedIsPremium = onboardingTrial
            ? false
            : await hasPremiumEntitlement(
                refresh: refreshEntitlement,
                cachedIsPremium: cachedIsPremium
            )
        let resolvedUsageSubject: UsageSubject? = if let cachedUsageSubject {
            cachedUsageSubject
        } else {
            await UsageSubjectProvider.current()
        }
        return await withTaskGroup(of: ModelExecutionResult?.self) { group in
            for model in models {
                group.addTask { [weak self] in
                    guard let self else { return nil }

                    // Skip models that don't support vision when images are attached
                    if hasImages, !model.supportsVision {
                        return ModelExecutionResult(
                            modelID: model.id,
                            duration: 0,
                            response: .failure(LLMServiceError.visionNotSupported(modelName: model.displayName))
                        )
                    }

                    if model.isFoundationModel {
                        let result = await self.foundationModelService.perform(
                            model: model,
                            text: text,
                            action: action,
                            images: images,
                            targetLanguageDescriptor: targetLanguageDescriptor,
                            sourceLanguageDescriptor: sourceLanguageDescriptor,
                            partialHandler: partialHandler
                        )
                        return Task.isCancelled ? nil : result
                    }

                    let start = Date()
                    do {
                        return try await self.sendSegmentedModelRequest(
                            text: text,
                            action: action,
                            model: model,
                            images: images,
                            targetLanguageDescriptor: targetLanguageDescriptor,
                            sourceLanguageDescriptor: sourceLanguageDescriptor,
                            onboardingTrial: onboardingTrial,
                            isPremium: resolvedIsPremium,
                            usageSubject: resolvedUsageSubject,
                            timingTrace: timingTraces[model.id] ?? TranslationTimingTrace(),
                            partialHandler: partialHandler
                        )
                    } catch {
                        // URLSession reports a cancelled task as URLError.cancelled, not CancellationError.
                        guard !Task.isCancelled, !(error is CancellationError) else { return nil }
                        logger.error(
                            """
                            Request failed model=\(model.id, privacy: .public) \
                            action=\(action.logName, privacy: .public) \(error.logSummary, privacy: .public)
                            """
                        )
                        return ModelExecutionResult(
                            modelID: model.id,
                            duration: Date().timeIntervalSince(start),
                            response: .failure(error)
                        )
                    }
                }
            }

            var results: [ModelExecutionResult] = []
            for await item in group {
                guard let item else { continue }
                if let completionHandler {
                    await MainActor.run {
                        completionHandler(item)
                    }
                }
                results.append(item)
            }
            return results
        }
    }

    /// A signed POST to the cloud Worker's chat completions route for `model`.
    private static func makeCloudChatRequest(model: ModelConfig) -> URLRequest {
        .cloudWorker("/\(model.id)/chat/completions")
    }

    /// Sends a long plain translation as several requests and anything else as one.
    private func sendSegmentedModelRequest(
        text: String,
        action: ActionConfig,
        model: ModelConfig,
        images: [ImageAttachment],
        targetLanguageDescriptor: String,
        sourceLanguageDescriptor: String,
        onboardingTrial: Bool,
        isPremium: Bool,
        usageSubject: UsageSubject?,
        timingTrace: TranslationTimingTrace,
        partialHandler: (@Sendable (String, StreamingUpdate) -> Void)?
    ) async throws -> ModelExecutionResult {
        @Sendable func send(
            _ text: String,
            timingTrace: TranslationTimingTrace,
            partialHandler: (@Sendable (String, StreamingUpdate) -> Void)?
        ) async throws -> ModelExecutionResult {
            try await sendModelRequest(
                text: text,
                action: action,
                model: model,
                images: images,
                targetLanguageDescriptor: targetLanguageDescriptor,
                sourceLanguageDescriptor: sourceLanguageDescriptor,
                onboardingTrial: onboardingTrial,
                isPremium: isPremium,
                usageSubject: usageSubject,
                timingTrace: timingTrace,
                partialHandler: partialHandler
            )
        }

        // Each onboarding trial request spends quota, and a custom endpoint may not take parallel requests.
        let canSplit = action.isPlainTranslation && images.isEmpty && !onboardingTrial && !model.isCustomEndpoint
        let segments = canSplit ? SegmentedTranslation.segments(of: text) : []
        guard segments.count > 1 else {
            return try await send(text, timingTrace: timingTrace, partialHandler: partialHandler)
        }

        @Sendable func translateSegment(
            index: Int, segment: String, onPartial: @escaping @Sendable (String) -> Void
        ) async throws -> String {
            var segmentHandler: (@Sendable (String, StreamingUpdate) -> Void)?
            if partialHandler != nil {
                segmentHandler = { _, update in
                    if case let .text(partial) = update {
                        onPartial(partial)
                    }
                }
            }
            let result = try await send(
                segment,
                timingTrace: index == 0 ? timingTrace : TranslationTimingTrace(),
                partialHandler: segmentHandler
            )
            return try result.response.get()
        }

        let start = Date()
        let translated = try await SegmentedTranslation.translate(
            segments,
            onPartial: { partialHandler?(model.id, .text($0)) },
            request: translateSegment
        )
        timingTrace.recordOutputCharacters(translated.count)
        return ModelExecutionResult(
            modelID: model.id,
            duration: Date().timeIntervalSince(start),
            response: .success(translated),
            upstreamTTFB: timingTrace.snapshot().upstreamHeaderMilliseconds.map { $0 / 1000.0 },
            clientToAzureLatency: timingTrace.clientHeaderOverhead
        )
    }

    private func sendModelRequest(
        text: String,
        action: ActionConfig,
        model: ModelConfig,
        images: [ImageAttachment],
        targetLanguageDescriptor: String,
        sourceLanguageDescriptor: String,
        onboardingTrial: Bool,
        isPremium: Bool,
        usageSubject: UsageSubject?,
        timingTrace: TranslationTimingTrace,
        partialHandler: (@Sendable (String, StreamingUpdate) -> Void)?
    ) async throws -> ModelExecutionResult {
        let start = Date()

        var request: URLRequest
        if model.isCustomEndpoint {
            request = try CustomEndpointService.shared.makeChatRequest()
        } else {
            request = Self.makeCloudChatRequest(model: model)
            request.setValue(action.logName, forHTTPHeaderField: "X-TLingo-Action")
            if onboardingTrial, model.isPremium {
                // The Worker spends this device's trial quota instead of checking
                // premium. Skip premium proof so the trial path is unambiguous in logs.
                let deviceID = try await trialDeviceID(urlSession)
                request.setValue(deviceID, forHTTPHeaderField: "X-Onboarding-Device")
            } else if isPremium {
                CloudAuthHelper.applyPremiumProof(to: &request)
            }
            applyUsageSubject(usageSubject, to: &request)
        }
        request.setValue(timingTrace.requestID, forHTTPHeaderField: "X-Request-ID")

        let structuredOutputConfig = action.structuredOutput
        let enableStreaming = partialHandler != nil
        if enableStreaming {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }

        let promptMessages = action.promptMessages(
            text: text,
            targetLanguage: targetLanguageDescriptor,
            sourceLanguage: sourceLanguageDescriptor
        )
        let userMessage = LLMRequestPayload.Message(
            role: "user",
            text: promptMessages.user,
            imageDataURLs: images.map { $0.base64DataURL }
        )
        let messages = promptMessages.system.map {
            [LLMRequestPayload.Message(role: "system", content: $0), userMessage]
        } ?? [userMessage]

        let payload = LLMRequestPayload(
            messages: messages,
            stream: enableStreaming ? true : nil,
            reasoningEffort: Self.reasoningEffort(for: model, action: action)
        )
        var payloadData = try JSONEncoder().encode(payload)
        if let rawSchema = structuredOutputConfig?.validatedRawJSONSchema, payloadData.last == 0x7D {
            // Preserve exact schema property order (e.g. revised_text before additional_text).
            payloadData.removeLast()
            payloadData.append(Data(#","response_format":{"type":"json_schema","json_schema":"#.utf8))
            payloadData.append(Data(rawSchema.utf8))
            payloadData.append(Data("}}".utf8))
        }

        request.httpBody = try CustomEndpointService.requestBody(payloadData, for: model)
        DebugNetworkProtocol.preserveBodyForDebug(in: &request)

        logger.debug(
            """
            Request: model=\(model.displayName, privacy: .public) \
            url=\(request.url?.path ?? "", privacy: .public) \
            action=\(action.logName, privacy: .public) \
            bytes=\(payloadData.count, privacy: .public)
            """
        )

        try Task.checkCancellation()
        timingTrace.mark(.requestPrepared)

        if let partialHandler {
            return try await handleModelStreamingRequest(
                start: start,
                request: request,
                model: model,
                structuredOutputConfig: structuredOutputConfig,
                timingTrace: timingTrace,
                partialHandler: partialHandler
            )
        }
        let (data, response) = try await urlSession.data(for: request)

        let httpResponse = try response.asHTTP()
        timingTrace.receiveHeaders(httpResponse)
        timingTrace.mark(.streamFinished)

        logger.debug("Response from \(model.displayName, privacy: .public): bytes=\(data.count, privacy: .public)")

        guard httpResponse.isSuccess else {
            throw HTTPStatusError(statusCode: httpResponse.statusCode, body: data)
        }

        let parsed = try parseResponsePayload(
            data: data,
            structuredOutput: structuredOutputConfig
        )
        let trimmed = parsed.message.whitespaceTrimmed
        guard !trimmed.isEmpty else { throw LLMServiceError.emptyContent }
        let cleanedText = Self.strippingSuggestionMarkers(from: trimmed)
        timingTrace.receiveContent()
        timingTrace.mark(.firstUsefulContent)
        timingTrace.recordOutputCharacters(cleanedText.count)
        let duration = Date().timeIntervalSince(start)
        let upstreamTTFB: TimeInterval? = httpResponse.value(forHTTPHeaderField: "X-Upstream-TTFB")
            .flatMap { Double($0) }
            .flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil }
        return ModelExecutionResult(
            modelID: model.id,
            duration: duration,
            response: .success(cleanedText),
            diffSource: parsed.diffSource?.whitespaceTrimmed,
            supplementalTexts: parsed.supplementalTexts,
            sentencePairs: parsed.sentencePairs,
            upstreamTTFB: upstreamTTFB
        )
    }

    private func handleModelStreamingRequest(
        start: Date,
        request: URLRequest,
        model: ModelConfig,
        structuredOutputConfig: ActionConfig.StructuredOutputConfig?,
        timingTrace: TranslationTimingTrace,
        partialHandler: @escaping @Sendable (String, StreamingUpdate) -> Void
    ) async throws -> ModelExecutionResult {
        let (bytes, response) = try await urlSession.bytes(for: request)

        try Task.checkCancellation()

        let httpResponse = try response.asHTTP()
        timingTrace.receiveHeaders(httpResponse)

        let upstreamTTFB = timingTrace.snapshot().upstreamHeaderMilliseconds.map { $0 / 1000.0 }

        guard httpResponse.isSuccess else {
            throw try await HTTPStatusError(statusCode: httpResponse.statusCode, body: Self.collect(bytes))
        }

        func success(
            _ text: String,
            diffSource: String? = nil,
            supplementalTexts: [String] = [],
            sentencePairs: [SentencePair] = []
        ) -> ModelExecutionResult {
            let cleanedText = Self.strippingSuggestionMarkers(from: text)
            timingTrace.recordOutputCharacters(cleanedText.count)
            return ModelExecutionResult(
                modelID: model.id,
                duration: Date().timeIntervalSince(start),
                response: .success(cleanedText),
                diffSource: diffSource,
                supplementalTexts: supplementalTexts,
                sentencePairs: sentencePairs,
                upstreamTTFB: upstreamTTFB,
                clientToAzureLatency: timingTrace.clientHeaderOverhead
            )
        }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard contentType.contains("text/event-stream") else {
            let data = try await Self.collect(bytes, checkingCancellation: true)
            timingTrace.mark(.streamFinished)

            logger.debug("Non-stream response from \(model.displayName, privacy: .public): bytes=\(data.count, privacy: .public)")

            let parsed = try parseResponsePayload(data: data, structuredOutput: structuredOutputConfig)
            let trimmed = parsed.message.whitespaceTrimmed
            try Task.checkCancellation()
            guard !trimmed.isEmpty else { throw LLMServiceError.emptyContent }

            let cleanedText = Self.strippingSuggestionMarkers(from: trimmed)
            timingTrace.receiveContent()
            timingTrace.mark(.firstUsefulContent)
            timingTrace.recordOutputCharacters(cleanedText.count)

            if !parsed.sentencePairs.isEmpty {
                partialHandler(model.id, .sentencePairs(parsed.sentencePairs))
            } else {
                try Task.checkCancellation()
                partialHandler(model.id, .text(cleanedText))
                try Task.checkCancellation()
            }

            return ModelExecutionResult(
                modelID: model.id,
                duration: Date().timeIntervalSince(start),
                response: .success(cleanedText),
                diffSource: parsed.diffSource,
                supplementalTexts: parsed.supplementalTexts,
                sentencePairs: parsed.sentencePairs,
                upstreamTTFB: upstreamTTFB,
                clientToAzureLatency: timingTrace.clientHeaderOverhead
            )
        }

        let isSentencePairsMode = structuredOutputConfig?.primaryField
            == ActionConfig.StructuredOutputConfig.sentencePairsFieldName
        logger.debug("Streaming response from \(model.displayName, privacy: .public)")
        var aggregatedText = ""
        let sentencePairParser = isSentencePairsMode ? StreamingSentencePairParser() : nil
        let structuredParser = isSentencePairsMode
            ? nil
            : structuredOutputConfig.map { StreamingStructuredOutputParser(config: $0) }
        var emittedPairCount = 0
        var emittedTextLength = 0
        var sawStreamCompletion = false

        for try await line in Self.sseLines(from: bytes) {
            try Task.checkCancellation()
            guard let payload = Self.ssePayload(line) else { continue }
            if payload == "[DONE]" {
                sawStreamCompletion = true
                break
            }

            guard let data = payload.data(using: .utf8), !data.isEmpty else { continue }
            let chunk = try ChatCompletionsStreamChunk.decode(data, using: JSONDecoder.llmDecoder)
            if chunk.hasFinishReason {
                sawStreamCompletion = true
            }
            let deltaText = chunk.combinedText
            guard !deltaText.isEmpty else { continue }
            timingTrace.receiveContent()
            aggregatedText.append(deltaText)

            // Deltas that only extend JSON scaffolding leave the visible output unchanged.
            if let parser = sentencePairParser {
                let pairs = parser.append(deltaText)
                guard pairs.count != emittedPairCount else { continue }
                emittedPairCount = pairs.count
                timingTrace.mark(.firstUsefulContent)
                partialHandler(model.id, .sentencePairs(pairs))
            } else if let parser = structuredParser {
                let displayText = parser.append(deltaText)
                guard displayText.utf16.count != emittedTextLength else { continue }
                emittedTextLength = displayText.utf16.count
                timingTrace.mark(.firstUsefulContent)
                partialHandler(model.id, .text(displayText))
            } else {
                timingTrace.mark(.firstUsefulContent)
                partialHandler(model.id, .text(aggregatedText))
            }
        }
        timingTrace.mark(.streamFinished)

        let finalText = aggregatedText.whitespaceTrimmed
        try Task.checkCancellation()
        if !sawStreamCompletion {
            logger.warning("Stream from \(model.id, privacy: .public) ended without a finish signal; the text may be cut short")
        }
        guard !finalText.isEmpty else { throw LLMServiceError.emptyContent }

        logger
            .debug(
                "Final stream output from \(model.displayName, privacy: .public): chars=\(finalText.count, privacy: .public)"
            )

        // A JSON-looking or unfinished stream that failed to parse is an error, not plain text.
        func isUnparsableJSON() -> Bool {
            let unwrappedPayload = Self.unwrapJSONPayload(finalText)
            return !sawStreamCompletion || unwrappedPayload.hasPrefix("{") || unwrappedPayload.hasPrefix("[")
        }

        if isSentencePairsMode {
            let pairs = Self.parseSentencePairsFromJSON(finalText)
            if pairs.isEmpty, isUnparsableJSON() {
                throw URLError(.cannotParseResponse)
            }
            let combinedText = pairs.map { "\($0.original)\n\($0.translation)" }.joined(separator: "\n\n")
            return success(combinedText.isEmpty ? finalText : combinedText, sentencePairs: pairs)
        }

        if let config = structuredOutputConfig {
            if let parsed = Self.parseStructuredOutputFromJSON(finalText, config: config) {
                return success(
                    parsed.message,
                    diffSource: parsed.diffSource,
                    supplementalTexts: parsed.supplementalTexts
                )
            }
            if isUnparsableJSON() {
                throw URLError(.cannotParseResponse)
            }
        }

        return success(finalText)
    }

    // MARK: - Conversation Continuation

    /// Sends a continuation message in an ongoing conversation.
    /// Accepts a pre-built messages array (full conversation history) and streams the response.
    /// No structured output / response_format is used for follow-up conversation.
    public func sendContinuation(
        messages: [LLMRequestPayload.Message],
        model: ModelConfig,
        annotationToolHandler: (@MainActor @Sendable (HistoryAnnotationToolRequest) async -> HistoryAnnotationToolResult)? = nil,
        partialHandler: @escaping @MainActor @Sendable (ConversationResponse) -> Void
    ) async throws -> ConversationResponse {
        if model.isFoundationModel {
            guard annotationToolHandler == nil else {
                throw FoundationModelServiceError.annotationToolsNotSupported
            }
            let content = try await foundationModelService.continueConversation(
                messages: messages,
                model: model,
                partialHandler: { content in
                    partialHandler(.init(content: content))
                }
            )
            return .init(content: content)
        }

        if let annotationToolHandler {
            return try await sendToolEnabledContinuation(
                messages: messages,
                model: model,
                annotationToolHandler: annotationToolHandler,
                partialHandler: partialHandler
            )
        }

        let encodedBody = try JSONEncoder().encode(LLMRequestPayload(messages: messages, stream: true))

        logger
            .debug(
                "Continuation: model=\(model.displayName, privacy: .public) messages=\(messages.count, privacy: .public)"
            )

        let result = try await sendStreamingContinuationRequestBody(
            encodedBody,
            model: model,
            partialHandler: partialHandler
        )
        guard !result.response.content.isEmpty else { throw LLMServiceError.emptyContent }
        return result.response
    }

    public func sendContinuationOnce(
        messages: [LLMRequestPayload.Message],
        model: ModelConfig
    ) async throws -> String {
        if model.isFoundationModel {
            return try await foundationModelService.continueConversation(
                messages: messages,
                model: model,
                partialHandler: { _ in }
            )
        }
        var request = try await makeContinuationRequest(model: model, acceptsSSE: false)
        request.httpBody = try CustomEndpointService.requestBody(
            JSONEncoder().encode(LLMRequestPayload(messages: messages, stream: false)),
            for: model
        )
        DebugNetworkProtocol.preserveBodyForDebug(in: &request)
        return try await decodeConversationResponse(urlSession.successfulData(for: request)).content
    }

    private func makeContinuationRequest(model: ModelConfig, acceptsSSE: Bool) async throws -> URLRequest {
        var request: URLRequest
        if model.isCustomEndpoint {
            request = try CustomEndpointService.shared.makeChatRequest()
        } else {
            request = Self.makeCloudChatRequest(model: model)
            if await hasPremiumEntitlement(refresh: true) {
                CloudAuthHelper.applyPremiumProof(to: &request)
            }
            await applyUsageSubjectHeaders(to: &request)
        }
        if acceptsSSE {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        return request
    }

    private static func joinedReasoning(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func sendToolEnabledContinuation(
        messages: [LLMRequestPayload.Message],
        model: ModelConfig,
        annotationToolHandler: @MainActor @Sendable (HistoryAnnotationToolRequest) async -> HistoryAnnotationToolResult,
        partialHandler: @escaping @MainActor @Sendable (ConversationResponse) -> Void
    ) async throws -> ConversationResponse {
        var followUpMessages: [[String: Any]] = messages.map { $0.toDictionary() }
        let firstResponse = try await sendStreamingContinuationJSONBody(
            [
                "messages": followUpMessages,
                "tool_choice": "auto",
                "tools": [Self.saveHistoryAnnotationTool],
            ],
            model: model,
            partialHandler: partialHandler
        )

        guard !firstResponse.toolCalls.isEmpty else {
            guard !firstResponse.response.content.isEmpty else { throw LLMServiceError.emptyContent }
            return firstResponse.response
        }

        followUpMessages.append(Self.assistantToolCallMessageDictionary(toolCalls: firstResponse.toolCalls))
        for toolCall in firstResponse.toolCalls {
            let output = await runHistoryAnnotationTool(toolCall, handler: annotationToolHandler)
            followUpMessages.append([
                "role": "tool",
                "tool_call_id": toolCall.id,
                "content": output,
            ])
        }

        let firstReasoning = firstResponse.response.reasoning
        let finalResponse = try await sendStreamingContinuationJSONBody(
            ["messages": followUpMessages],
            model: model,
            partialHandler: { response in
                partialHandler(.init(
                    reasoning: Self.joinedReasoning(firstReasoning, response.reasoning),
                    content: response.content
                ))
            }
        )
        guard !finalResponse.response.content.isEmpty else { throw LLMServiceError.emptyContent }
        return .init(
            reasoning: Self.joinedReasoning(firstReasoning, finalResponse.response.reasoning),
            content: finalResponse.response.content
        )
    }

    private func sendStreamingContinuationJSONBody(
        _ body: [String: Any],
        model: ModelConfig,
        partialHandler: @escaping @MainActor @Sendable (ConversationResponse) -> Void
    ) async throws -> StreamingContinuationResult {
        var streamingBody = body
        streamingBody["stream"] = true
        return try await sendStreamingContinuationRequestBody(
            JSONSerialization.data(withJSONObject: streamingBody, options: []),
            model: model,
            partialHandler: partialHandler
        )
    }

    private func sendStreamingContinuationRequestBody(
        _ rawBody: Data,
        model: ModelConfig,
        partialHandler: @escaping @MainActor @Sendable (ConversationResponse) -> Void
    ) async throws -> StreamingContinuationResult {
        var request = try await makeContinuationRequest(model: model, acceptsSSE: true)
        request.httpBody = try CustomEndpointService.requestBody(rawBody, for: model)
        DebugNetworkProtocol.preserveBodyForDebug(in: &request)
        try Task.checkCancellation()
        let (bytes, response) = try await urlSession.bytes(for: request)
        try Task.checkCancellation()
        let httpResponse = try response.asHTTP()
        guard httpResponse.isSuccess else {
            throw try await HTTPStatusError(statusCode: httpResponse.statusCode, body: Self.collect(bytes))
        }

        let contentType = (httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard contentType.contains("text/event-stream") else {
            let message = try await Self.firstMessage(in: Self.collect(bytes))
            let conversationResponse = message.conversationResponse()
            if !conversationResponse.content.isEmpty {
                try Task.checkCancellation()
                await partialHandler(conversationResponse)
                try Task.checkCancellation()
            }
            return StreamingContinuationResult(
                response: conversationResponse,
                toolCalls: message.toolCalls ?? []
            )
        }

        var accumulator = ConversationResponseAccumulator()
        var toolCallAccumulator = StreamingToolCallAccumulator()
        for try await line in Self.sseLines(from: bytes) {
            try Task.checkCancellation()
            guard let payload = Self.ssePayload(line) else { continue }
            if payload == "[DONE]" {
                break
            }
            guard let data = payload.data(using: .utf8), !data.isEmpty else { continue }

            let chunk = try ChatCompletionsStreamChunk.decode(data, using: JSONDecoder.llmDecoder)
            toolCallAccumulator.append(chunk.toolCallDeltas)
            guard !chunk.combinedText.isEmpty || !chunk.combinedReasoning.isEmpty else { continue }
            let partial = accumulator.append(
                reasoning: chunk.combinedReasoning,
                content: chunk.combinedText
            )
            if !partial.reasoning.isEmpty || !partial.content.isEmpty {
                await partialHandler(partial)
            }
        }
        try Task.checkCancellation()

        return StreamingContinuationResult(
            response: accumulator.finalResponse(),
            toolCalls: toolCallAccumulator.toolCalls
        )
    }

    private func runHistoryAnnotationTool(
        _ toolCall: ChatCompletionsResponse.ToolCall,
        handler: @MainActor @Sendable (HistoryAnnotationToolRequest) async -> HistoryAnnotationToolResult
    ) async -> String {
        guard toolCall.function.name == Self.saveHistoryAnnotationToolName else {
            return Self.historyAnnotationToolOutput(.init(success: false, message: "Unknown tool."))
        }
        guard let data = toolCall.function.arguments.data(using: .utf8),
              let arguments = try? JSONDecoder.llmDecoder.decode(SaveHistoryAnnotationArguments.self, from: data)
        else {
            return Self.historyAnnotationToolOutput(.init(success: false, message: "Invalid tool arguments."))
        }
        let result = await handler(.init(targetID: arguments.targetId, markdown: arguments.markdown))
        return Self.historyAnnotationToolOutput(result)
    }

    /// Reads the whole response body.
    private static func collect(
        _ bytes: URLSession.AsyncBytes,
        checkingCancellation: Bool = false
    ) async throws -> Data {
        var buffer: [UInt8] = []
        for try await byte in bytes {
            if checkingCancellation {
                try Task.checkCancellation()
            }
            buffer.append(byte)
        }
        return Data(buffer)
    }

    /// The payload of an SSE `data:` line, or nil for any other line.
    private static func ssePayload(_ line: String) -> String? {
        let trimmedLine = line.whitespaceTrimmed
        guard trimmedLine.hasPrefix("data:") else { return nil }
        return trimmedLine.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
    }

    /// Splits SSE strictly on LF/CRLF so JSON U+2028/U+2029/U+0085 separators stay intact.
    private static func sseLines(from bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var buffer: [UInt8] = []
                    buffer.reserveCapacity(1024)
                    func yieldLine() {
                        if buffer.last == 0x0D {
                            buffer.removeLast()
                        }
                        continuation.yield(String(decoding: buffer, as: UTF8.self))
                        buffer.removeAll(keepingCapacity: true)
                    }
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if byte == 0x0A {
                            yieldLine()
                        } else {
                            buffer.append(byte)
                        }
                    }
                    if !buffer.isEmpty {
                        yieldLine()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    static func unwrapJSONPayload(_ rawText: String) -> String {
        var text = rawText.whitespaceTrimmed
        if text.hasPrefix("<think>"), let endThink = text.range(of: "</think>") {
            text = text[endThink.upperBound...].whitespaceTrimmed
        }
        if text.hasPrefix("```"), let firstNewline = text.firstIndex(of: "\n") {
            var inner = text[text.index(after: firstNewline)...]
            if let closingFence = inner.range(of: "```", options: .backwards) {
                inner = inner[..<closingFence.lowerBound]
            }
            text = inner.whitespaceTrimmed
        }
        return text
    }

    private static func jsonObject(from text: String) -> [String: Any]? {
        unwrapJSONPayload(text).data(using: .utf8).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
    }

    /// Parse sentence pairs from raw JSON string
    private static func parseSentencePairsFromJSON(_ jsonString: String) -> [SentencePair] {
        let fieldName = ActionConfig.StructuredOutputConfig.sentencePairsFieldName
        guard let pairsArray = jsonObject(from: jsonString)?[fieldName] as? [[String: Any]] else {
            return []
        }
        return pairsArray.compactMap { dict -> SentencePair? in
            guard let original = (dict["original"] as? String)?.whitespaceTrimmed,
                  let translation = (dict["translation"] as? String)?.whitespaceTrimmed,
                  !original.isEmpty, !translation.isEmpty
            else {
                return nil
            }
            return SentencePair(original: original, translation: translation)
        }
    }

    /// Parse structured output from raw JSON string (e.g., for grammar check)
    private static func parseStructuredOutputFromJSON(
        _ jsonString: String,
        config: ActionConfig.StructuredOutputConfig
    ) -> ParsedResponse? {
        guard let json = jsonObject(from: jsonString),
              let primary = (json[config.primaryField] as? String)?.whitespaceTrimmed,
              !primary.isEmpty
        else {
            return nil
        }
        let supplemental = config.additionalFields
            .compactMap { (json[$0] as? String)?.whitespaceTrimmed }
            .filter { !$0.isEmpty }
        return ParsedResponse(
            message: ([primary] + supplemental).joined(separator: "\n\n"),
            diffSource: primary,
            supplementalTexts: supplemental,
            sentencePairs: []
        )
    }
}
