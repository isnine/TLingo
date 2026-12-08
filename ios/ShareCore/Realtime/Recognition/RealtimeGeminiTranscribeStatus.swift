import Foundation

/// Whether the Worker offers Gemini Transcribe Live; the server can switch it off.
public struct RealtimeGeminiTranscribeStatus: Decodable, Equatable, Sendable {
    public let enabled: Bool

    private static let path = "/realtime/gemini-transcribe/status"
    /// Last answer this launch, so the picker does not wait for the network to show the row.
    public private(set) static var latest: RealtimeGeminiTranscribeStatus?

    public static func refresh() async -> RealtimeGeminiTranscribeStatus? {
        var request = URLRequest(url: CloudServiceConstants.endpoint.appendingPathComponent("realtime/gemini-transcribe/status"))
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        CloudAuthHelper.applyAuth(to: &request, path: path)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let status = try? JSONDecoder().decode(Self.self, from: data)
        else { return latest }
        latest = status
        return status
    }
}
