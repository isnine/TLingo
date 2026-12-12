import Foundation

public struct TranslationEvaluationCandidate: Codable, Equatable, Sendable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public struct TranslationCandidateEvaluation: Codable, Equatable, Sendable {
    public let id: String
    public let score: Double
    public let accuracy: Double
    public let naturalness: Double
    public let choiceProbability: Double
    public let defectProbability: Double
    public let isDefective: Bool

    public init(
        id: String,
        score: Double,
        accuracy: Double,
        naturalness: Double,
        choiceProbability: Double,
        defectProbability: Double,
        isDefective: Bool
    ) {
        self.id = id
        self.score = score
        self.accuracy = accuracy
        self.naturalness = naturalness
        self.choiceProbability = choiceProbability
        self.defectProbability = defectProbability
        self.isDefective = isDefective
    }
}

public struct TranslationEvaluationResponse: Codable, Equatable, Sendable {
    public let recommendedId: String?
    public let confidence: Double
    public let results: [TranslationCandidateEvaluation]

    public init(
        recommendedId: String?,
        confidence: Double,
        results: [TranslationCandidateEvaluation]
    ) {
        self.recommendedId = recommendedId
        self.confidence = confidence
        self.results = results
    }
}

public struct ModelRunEvaluation: Equatable, Sendable {
    public let isRecommended: Bool
    public let isDefective: Bool
    public let score: Double
    public let accuracy: Double
    public let naturalness: Double
    public let choiceProbability: Double
    public let defectProbability: Double
    public let confidence: Double
    public let choiceMargin: Double
    public let comparedCount: Int
    public let allOthersDefective: Bool

    public var hasClearLead: Bool {
        isRecommended && (allOthersDefective || choiceMargin >= 0.25)
    }

    public init(
        isRecommended: Bool,
        isDefective: Bool,
        score: Double,
        accuracy: Double,
        naturalness: Double,
        choiceProbability: Double,
        defectProbability: Double,
        confidence: Double = 0,
        choiceMargin: Double = 0,
        comparedCount: Int = 0,
        allOthersDefective: Bool = false
    ) {
        self.isRecommended = isRecommended
        self.isDefective = isDefective
        self.score = score
        self.accuracy = accuracy
        self.naturalness = naturalness
        self.choiceProbability = choiceProbability
        self.defectProbability = defectProbability
        self.confidence = confidence
        self.choiceMargin = choiceMargin
        self.comparedCount = comparedCount
        self.allOthersDefective = allOthersDefective
    }
}

public final class TranslationEvaluationService: Sendable {
    public static let shared = TranslationEvaluationService()
    private let session: URLSession

    public init(session: URLSession = NetworkSession.shared) {
        self.session = session
    }

    public func evaluate(
        sourceText: String,
        sourceLanguage: String?,
        targetLanguage: String,
        candidates: [TranslationEvaluationCandidate]
    ) async throws -> TranslationEvaluationResponse {
        var request = URLRequest(
            url: CloudServiceConstants.endpoint.appendingPathComponent("translate/evaluate")
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        CloudAuthHelper.applyAuth(to: &request, path: "/translate/evaluate")

        let body = RequestBody(
            sourceText: sourceText,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            candidates: candidates
        )
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        let http = try response.asHTTP(or: URLError(.badServerResponse))
        guard http.statusCode == 200 else {
            let bodyText = String(data: data, encoding: .utf8)
            throw ModelsServiceError.httpError(statusCode: http.statusCode, body: bodyText)
        }
        return try JSONDecoder().decode(TranslationEvaluationResponse.self, from: data)
    }

    private struct RequestBody: Encodable {
        let sourceText: String
        let sourceLanguage: String?
        let targetLanguage: String
        let candidates: [TranslationEvaluationCandidate]
    }
}
