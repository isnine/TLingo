//
//  TestSupport.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

/// Returns the fixed UUID `00000000-0000-0000-0000-<n>` (n written as twelve decimal digits).
func fixtureID(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
}

/// Builds an English → Spanish realtime history session that starts at 100 s since 1970.
func makeHistorySession(
    requestID: UUID = UUID(),
    duration: TimeInterval = 20,
    inputSource: String = RealtimeHistoryAudioSource.macAudio.title,
    inputSourceID: RealtimeHistoryInputSource? = nil,
    modelID: String = "apple-translate",
    modelDisplayName: String = "Apple Translate",
    segments: [RealtimeHistorySegment] = [],
    audioRecording: RealtimeHistoryAudioRecording? = nil,
    audioRecordings: [RealtimeHistoryAudioRecording] = [],
    delayedTranscriptSegments: [RealtimeHistoryTranscriptSegment] = [],
    delayedConversationItems: [RealtimeHistoryConversationItem] = [],
    tracks: [RealtimeHistoryTrack] = [],
    primaryTrackID: UUID? = nil
) -> RealtimeHistorySession {
    RealtimeHistorySession(
        requestID: requestID,
        startedAt: Date(timeIntervalSince1970: 100),
        endedAt: Date(timeIntervalSince1970: 100 + duration),
        duration: duration,
        inputSource: inputSource,
        inputSourceID: inputSourceID,
        sourceLanguage: "English",
        targetLanguage: "Spanish",
        modelID: modelID,
        modelDisplayName: modelDisplayName,
        segments: segments,
        audioRecording: audioRecording,
        audioRecordings: audioRecordings,
        delayedTranscriptSegments: delayedTranscriptSegments,
        delayedConversationItems: delayedConversationItems,
        tracks: tracks,
        primaryTrackID: primaryTrackID
    )
}

/// Runs `body` with a throwaway `UserDefaults` suite that is removed afterwards.
func withTemporaryDefaults<T>(
    _ prefix: String = "ShareCoreTests",
    _ body: (UserDefaults) throws -> T
) throws -> T {
    let suiteName = "\(prefix).\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    return try body(defaults)
}

/// Base for in-process URL loading stubs: accepts every request; subclasses answer in `startLoading()`.
class StubURLProtocol: URLProtocol {
    /// An ephemeral configuration that routes every request to the receiving subclass.
    class var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [self]
        return configuration
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {}

    /// Sends an HTTP response with `body` and finishes loading.
    func respond(statusCode: Int = 200, contentType: String = "application/json", body: Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// The request body, read from `httpBodyStream` when URLSession moved it there; nil when empty.
    func requestBodyData() -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let bytesRead = stream.read(&buffer, maxLength: buffer.count)
            guard bytesRead > 0 else { break }
            data.append(contentsOf: buffer[0 ..< bytesRead])
        }
        return data.isEmpty ? nil : data
    }
}
