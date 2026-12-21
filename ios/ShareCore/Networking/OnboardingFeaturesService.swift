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
        return try await JSONDecoder().decode(
            Response.self,
            from: urlSession.successfulData(for: URLRequest(url: url))
        ).features
    }
}
