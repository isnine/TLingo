import Foundation

public struct OnboardingFeature: Decodable, Sendable, Identifiable {
    public let id: String
    public let models: [String]
}

public enum OnboardingFeaturesService {
    private struct Response: Decodable {
        let features: [OnboardingFeature]
    }

    public static func fetch(urlSession: URLSession = NetworkSession.shared) async throws -> [OnboardingFeature] {
        let url = CloudServiceConstants.endpoint.appendingPathComponent("onboarding/features")
        let (data, response) = try await urlSession.data(from: url)
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Response.self, from: data).features
    }
}
