import Foundation

/// Whether the Worker offers Gemini Transcribe Live; the server can switch it off.
public struct RealtimeGeminiTranscribeStatus: Decodable, Equatable, Sendable {
    public let enabled: Bool

    private static let path = "/realtime/gemini-transcribe/status"
    /// Last answer this launch, so the picker does not wait for the network to show the row.
    @MainActor public private(set) static var latest: RealtimeGeminiTranscribeStatus?

    @MainActor public static func refresh() async -> RealtimeGeminiTranscribeStatus? {
        var request = URLRequest.cloudWorker(path, method: "GET")
        request.timeoutInterval = 10
        do {
            let data = try await NetworkSession.shared.successfulData(for: request)
            latest = try JSONDecoder().decode(Self.self, from: data)
        } catch {
            RealtimeLog.warn("gemini", "transcribe status unavailable error=\(error.logSummary)")
        }
        return latest
    }
}
