import Foundation
import os
@testable import ShareCore
import Testing

@Suite("MicrosoftTranslateService", .serialized)
struct MicrosoftTranslateServiceTests {
    @Test("Sends user text in POST body instead of URL")
    func sendsUserTextInPostBodyInsteadOfURL() async throws {
        let sensitiveText = "private phrase / ? &"
        MicrosoftTranslateURLProtocol.reset()
        let service = MicrosoftTranslateService(
            session: URLSession(configuration: MicrosoftTranslateURLProtocol.configuration)
        )

        let result = await service.translate(
            text: sensitiveText,
            sourceCode: "en",
            targetCode: "es"
        )

        let request = try #require(MicrosoftTranslateURLProtocol.request)
        let body = try #require(MicrosoftTranslateURLProtocol.requestBody)

        #expect(request.httpMethod == "POST")
        #expect(request.url?.query == nil)
        #expect(request.url == CloudServiceConstants.endpoint.appendingPathComponent("translate/microsoft"))
        let timestamp = try #require(request.value(forHTTPHeaderField: "X-Timestamp"))
        #expect(request.value(forHTTPHeaderField: "X-Signature") == CloudAuthHelper.generateSignature(
            timestamp: timestamp, path: "/translate/microsoft"
        ))
        #expect(result.modelID == ModelConfig.microsoftTranslateID)
        #expect(try !(#require(request.url?.absoluteString.contains(sensitiveText))))
        #expect(try JSONDecoder().decode([String: String].self, from: body)["text"] == sensitiveText)

        guard case let .success(translated) = result.response else {
            Issue.record("Expected a successful translation response")
            return
        }
        #expect(translated == "Hola")
    }

    @Test("Normalizes Chinese locale variants to Microsoft translator codes")
    func normalizesChineseLocaleVariants() {
        for (code, expected) in [
            ("zh", "zh-Hans"),
            ("zh-CN", "zh-Hans"),
            ("zh-SG", "zh-Hans"),
            ("zh-TW", "zh-Hant"),
            ("zh-HK", "zh-Hant"),
            ("zh-MO", "zh-Hant"),
        ] {
            #expect(MicrosoftTranslateService.translatorCode(for: code) == expected, "\(code)")
        }
    }
}

private final class MicrosoftTranslateURLProtocol: StubURLProtocol {
    private struct State: @unchecked Sendable {
        var request: URLRequest?
        var requestBody: Data?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var request: URLRequest? {
        state.withLock(\.request)
    }

    static var requestBody: Data? {
        state.withLock(\.requestBody)
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override func startLoading() {
        let capturedRequest = request
        let capturedBody = requestBodyData()
        Self.state.withLock {
            $0.request = capturedRequest
            $0.requestBody = capturedBody
        }

        respond(body: Data(#"{"text":"Hola"}"#.utf8))
    }
}
