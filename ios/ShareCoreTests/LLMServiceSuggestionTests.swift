//
//  LLMServiceSuggestionTests.swift
//  ShareCoreTests
//

import Foundation
import os
import Testing

@testable import ShareCore

private let testModel = ModelConfig(id: "gpt-test", displayName: "GPT Test")

/// Resets the mock and returns a service whose requests it answers.
private func makeService() -> LLMService {
    MockLLMURLProtocol.reset()
    return LLMService(urlSession: URLSession(configuration: MockLLMURLProtocol.configuration))
}

/// Queues one server-sent-events response.
private func stubSSE(_ events: [[String: Any]], appendDone: Bool = true) throws {
    MockLLMURLProtocol.responseBody = try sseResponse(events, appendDone: appendDone)
    MockLLMURLProtocol.responseContentType = "text/event-stream"
}

private func contentDelta(_ content: String) -> [String: Any] {
    ["choices": [["delta": ["content": content]]]]
}

private func chatResponse(content: String, reasoning: String? = nil) throws -> Data {
    var message: [String: Any] = ["content": content]
    if let reasoning {
        message["reasoning_content"] = reasoning
    }
    return try JSONSerialization.data(withJSONObject: [
        "choices": [
            [
                "message": message,
            ],
        ],
    ])
}

private func toolCallResponse(targetID: UUID, markdown: String) throws -> Data {
    let argumentsData = try JSONSerialization.data(withJSONObject: [
        "target_id": targetID.uuidString,
        "markdown": markdown,
    ])
    let arguments = String(data: argumentsData, encoding: .utf8) ?? "{}"
    let toolCall: [String: Any] = [
        "id": "call_annotation",
        "type": "function",
        "function": [
            "name": "save_history_annotation",
            "arguments": arguments,
        ],
    ]
    return try JSONSerialization.data(withJSONObject: [
        "choices": [
            [
                "message": [
                    "content": NSNull(),
                    "tool_calls": [toolCall],
                ],
            ],
        ],
    ])
}

private func sseResponse(_ events: [[String: Any]], appendDone: Bool = true) throws -> Data {
    var response = ""
    for event in events {
        let data = try JSONSerialization.data(withJSONObject: event)
        response += "data: \(String(decoding: data, as: UTF8.self))\n\n"
    }
    if appendDone {
        response += "data: [DONE]\n\n"
    }
    return Data(response.utf8)
}

private extension LLMService {
    /// Runs a one-model action and returns its results.
    func perform(
        _ text: String,
        prompt: String,
        outputType: OutputType = .markdown,
        targetLanguage: String = "Simplified Chinese",
        partialHandler: (@Sendable (String, StreamingUpdate) -> Void)? = nil
    ) async -> [ModelExecutionResult] {
        await perform(
            text: text,
            with: ActionConfig(
                name: outputType == .grammarCheck ? "Grammar" : "Rewrite",
                prompt: prompt,
                outputType: outputType,
                category: .general
            ),
            models: [testModel],
            targetLanguageDescriptor: targetLanguage,
            sourceLanguageDescriptor: "English",
            partialHandler: partialHandler
        )
    }

    /// Sends one user message as a streaming continuation, recording every partial response.
    func reply(_ content: String, into capture: ConversationResponseCapture) async throws -> ConversationResponse {
        try await sendContinuation(
            messages: [.init(role: "user", content: content)],
            model: testModel,
            partialHandler: { capture.values.append($0) }
        )
    }
}

@Suite("LLMService suggestions", .serialized)
struct LLMServiceSuggestionTests {
    @Test("Plain action prompts do not request follow-up suggestions")
    func plainActionPromptDoesNotRequestSuggestions() async throws {
        let service = makeService()
        MockLLMURLProtocol.responseBody = try chatResponse(content: "Translated text")
        _ = await service.perform("Hello", prompt: "Rewrite in {{targetLanguage}}: {{text}}")
        let payload = try #require(MockLLMURLProtocol.capturedBodyString)
        #expect(!payload.contains("[SUGGESTIONS:"))
        #expect(!payload.localizedCaseInsensitiveContains("suggestion"))
    }

    @Test("Legacy suggestion markers are not converted into follow-up actions")
    func legacySuggestionMarkersAreNotConvertedIntoActions() async throws {
        let service = makeService()
        MockLLMURLProtocol.responseBody = try chatResponse(
            content: "Translated text\n[SUGGESTIONS: Make formal | Shorten | Explain]"
        )
        let results = await service.perform("Hello", prompt: "Rewrite: {{text}}")
        let result = try #require(results.first)
        #expect(result.suggestedActions.isEmpty)
    }

    @Test("History annotation tool call executes before final response")
    func historyAnnotationToolCallExecutesBeforeFinalResponse() async throws {
        let targetID = fixtureID(101)
        let capture = AnnotationToolCapture()
        let service = makeService()
        MockLLMURLProtocol.responseBodies = try [
            toolCallResponse(targetID: targetID, markdown: "**Key point**"),
            chatResponse(content: "Annotation saved."),
        ]
        let finalText = try await service.sendContinuation(
            messages: [.init(role: "user", content: "Annotate this.")],
            model: testModel,
            annotationToolHandler: { request in
                capture.requests.append(request)
                return .init(success: true, message: "Saved")
            },
            partialHandler: { _ in }
        )

        #expect(finalText.content == "Annotation saved.")
        #expect(capture.requests.count == 1)
        #expect(capture.requests.first?.targetID == targetID.uuidString)
        #expect(capture.requests.first?.markdown == "**Key point**")

        let payloads = try MockLLMURLProtocol.capturedBodyStrings.prefix(2).map { body in
            try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        }
        try #require(payloads.count == 2)
        #expect(payloads[0]["tools"] != nil)
        let messages = try #require(payloads[1]["messages"] as? [[String: Any]])
        #expect(messages.contains { $0["role"] as? String == "tool" })
    }

    @Test("History annotation continuation streams text when no tool is called")
    func historyAnnotationContinuationStreamsText() async throws {
        let partials = TextCapture()
        let service = makeService()
        try stubSSE([
            contentDelta("Hello"),
            contentDelta(" world"),
        ])
        let finalText = try await service.sendContinuation(
            messages: [.init(role: "user", content: "Reply.")],
            model: testModel,
            annotationToolHandler: { _ in .init(success: true, message: "Saved") },
            partialHandler: { partials.values.append($0.content) }
        )

        #expect(finalText.content == "Hello world")
        #expect(partials.values == ["Hello", "Hello world"])
        let payload = try #require(MockLLMURLProtocol.capturedBodyString)
        #expect(payload.contains("\"stream\":true"))
        #expect(payload.contains("\"tools\""))
    }

    @Test("History annotation tool calls and final text both stream")
    func historyAnnotationToolCallStreamsFinalText() async throws {
        let targetID = fixtureID(102)
        let toolCapture = AnnotationToolCapture()
        let textCapture = TextCapture()
        let arguments = #"{"target_id":"\#(targetID.uuidString)","markdown":"**Streamed**"}"#
        let splitIndex = arguments.index(arguments.startIndex, offsetBy: arguments.count / 2)
        let toolDelta = { (call: [String: Any]) -> [String: Any] in
            ["choices": [["delta": ["tool_calls": [call]]]]]
        }
        let service = makeService()
        MockLLMURLProtocol.responseBodies = try [
            sseResponse([
                toolDelta([
                    "index": 0,
                    "id": "call_streamed_annotation",
                    "type": "function",
                    "function": [
                        "name": "save_history_annotation",
                        "arguments": String(arguments[..<splitIndex]),
                    ],
                ]),
                toolDelta([
                    "index": 0,
                    "function": [
                        "arguments": String(arguments[splitIndex...]),
                    ],
                ]),
            ]),
            sseResponse([
                contentDelta("Annotation"),
                contentDelta(" saved."),
            ]),
        ]
        MockLLMURLProtocol.responseContentTypes = ["text/event-stream", "text/event-stream"]
        let finalText = try await service.sendContinuation(
            messages: [.init(role: "user", content: "Annotate this.")],
            model: testModel,
            annotationToolHandler: { request in
                toolCapture.requests.append(request)
                return .init(success: true, message: "Saved")
            },
            partialHandler: { textCapture.values.append($0.content) }
        )

        #expect(finalText.content == "Annotation saved.")
        #expect(textCapture.values == ["Annotation", "Annotation saved."])
        #expect(toolCapture.requests.first?.targetID == targetID.uuidString)
        #expect(toolCapture.requests.first?.markdown == "**Streamed**")
    }

    @Test("Continuation separates streamed reasoning content")
    func continuationSeparatesStreamedReasoningContent() async throws {
        let capture = ConversationResponseCapture()
        let service = makeService()
        try stubSSE([
            ["choices": [["delta": ["reasoning_content": "Check"]]]],
            ["choices": [["delta": ["reasoning_content": " details."]]]],
            contentDelta("Final answer."),
        ])
        let response = try await service.reply("Reply.", into: capture)
        #expect(response == .init(reasoning: "Check details.", content: "Final answer."))
        #expect(capture.values.last == response)
    }

    @Test("Continuation separates think tags split across chunks")
    func continuationSeparatesSplitThinkTags() async throws {
        let capture = ConversationResponseCapture()
        let service = makeService()
        try stubSSE([
            contentDelta("<thi"),
            contentDelta("nk>Check details."),
            contentDelta("</think>Final answer."),
        ])
        let response = try await service.reply("Reply.", into: capture)
        #expect(response == .init(reasoning: "Check details.", content: "Final answer."))
        #expect(capture.values.first == .init(reasoning: "Check details.", content: ""))
        #expect(capture.values.last == response)
    }

    @Test("Continuation separates non-streaming reasoning content")
    func continuationSeparatesNonStreamingReasoningContent() async throws {
        let capture = ConversationResponseCapture()
        let service = makeService()
        MockLLMURLProtocol.responseBody = try chatResponse(
            content: "Final answer.",
            reasoning: "Check details."
        )
        let response = try await service.reply("Reply.", into: capture)
        #expect(response == .init(reasoning: "Check details.", content: "Final answer."))
        #expect(capture.values.allSatisfy { $0.reasoning == "Check details." })
        #expect(capture.values.last == response)
    }

    @Test("Single continuation explicitly disables streaming")
    func singleContinuationDisablesStreaming() async throws {
        let service = makeService()
        MockLLMURLProtocol.responseBody = try chatResponse(content: "Title")
        let finalText = try await service.sendContinuationOnce(
            messages: [.init(role: "user", content: "Summarize.")],
            model: testModel
        )

        #expect(finalText == "Title")
        let payload = try #require(MockLLMURLProtocol.capturedBodyString)
        #expect(payload.contains("\"stream\":false"))
    }

    @Test("Non-streaming fallback publishes the complete response once without a typewriter delay")
    func fallbackPublishesCompleteResponse() async throws {
        let capture = ConversationResponseCapture()
        let service = makeService()
        let text = String(repeating: "Translated paragraph. ", count: 200)
        MockLLMURLProtocol.responseBody = try chatResponse(content: text)
        let response = try await service.reply("Reply.", into: capture)
        #expect(capture.values == [response])
        #expect(response.content == text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test("SSE stream preserves JSON containing U+2028 and U+2029 line separators")
    func sseStreamPreservesUnicodeLineSeparators() async throws {
        let service = makeService()
        try stubSSE([
            contentDelta("First\u{2028}Second\u{2029}End"),
        ])
        let response = try await service.reply("Reply.", into: ConversationResponseCapture())
        #expect(response.content == "First\u{2028}Second\u{2029}End")
    }

    @Test("Unwraps think tags and code fences from structured JSON responses")
    func unwrapsThinkAndCodeFencesForStructuredJSON() async throws {
        let service = makeService()
        try stubSSE([
            [
                "choices": [[
                    "delta": [
                        "content": "<think>reasoning</think>\n```json\n"
                            + "{\"revised_text\":\"Fixed.\",\"additional_text\":\"Note.\"}\n```",
                    ],
                    "finish_reason": "stop",
                ]],
            ],
        ])
        let results = await service.perform(
            "Fix",
            prompt: "Fix: {{text}}",
            outputType: .grammarCheck,
            targetLanguage: "English",
            partialHandler: { _, _ in }
        )
        let result = try #require(results.first)
        guard case let .success(text) = result.response else {
            Issue.record("Expected parsed structured JSON response")
            return
        }
        #expect(text == "Fixed.\n\nNote.")
        #expect(result.diffSource == "Fixed.")
    }

    @Test("Fails truncated structured JSON stream instead of returning raw JSON as success")
    func failsTruncatedStructuredJSONStream() async throws {
        let service = makeService()
        try stubSSE([
            contentDelta("{\"revised_text\":\"Partial"),
        ], appendDone: false)
        let results = await service.perform(
            "Partial",
            prompt: "Fix: {{text}}",
            outputType: .grammarCheck,
            targetLanguage: "English",
            partialHandler: { _, _ in }
        )
        let result = try #require(results.first)
        if case .success = result.response {
            Issue.record("Truncated JSON must not succeed")
        }
    }
}

private final class AnnotationToolCapture: @unchecked Sendable {
    var requests: [HistoryAnnotationToolRequest] = []
}

private final class TextCapture: @unchecked Sendable {
    var values: [String] = []
}

private final class ConversationResponseCapture: @unchecked Sendable {
    var values: [ConversationResponse] = []
}

private final class MockLLMURLProtocol: StubURLProtocol {
    private struct State {
        var responseBody = Data()
        var responseBodies: [Data] = []
        var responseContentType = "application/json"
        var responseContentTypes: [String] = []
        var capturedBodyString: String?
        var capturedBodyStrings: [String] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var responseBody: Data {
        get { state.withLock(\.responseBody) }
        set { state.withLock { $0.responseBody = newValue } }
    }

    static var responseBodies: [Data] {
        get { state.withLock(\.responseBodies) }
        set { state.withLock { $0.responseBodies = newValue } }
    }

    static var responseContentType: String {
        get { state.withLock(\.responseContentType) }
        set { state.withLock { $0.responseContentType = newValue } }
    }

    static var responseContentTypes: [String] {
        get { state.withLock(\.responseContentTypes) }
        set { state.withLock { $0.responseContentTypes = newValue } }
    }

    static var capturedBodyString: String? {
        state.withLock(\.capturedBodyString)
    }

    static var capturedBodyStrings: [String] {
        state.withLock(\.capturedBodyStrings)
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override func startLoading() {
        let bodyString = requestBodyData().flatMap { String(data: $0, encoding: .utf8) }
        let (contentType, body) = Self.state.withLock { state -> (String, Data) in
            state.capturedBodyString = bodyString
            if let bodyString {
                state.capturedBodyStrings.append(bodyString)
            }
            let type = state.responseContentTypes.isEmpty
                ? state.responseContentType
                : state.responseContentTypes.removeFirst()
            let responseData = state.responseBodies.isEmpty
                ? state.responseBody
                : state.responseBodies.removeFirst()
            return (type, responseData)
        }
        respond(contentType: contentType, body: body)
    }
}
