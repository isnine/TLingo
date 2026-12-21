import Foundation

/// A response with a status outside 2xx.
public struct HTTPStatusError: LocalizedError {
    /// A proxy can answer with a whole HTML page; alerts and result cards show only the start of it.
    private static let displayedBodyLimit = 300

    public let statusCode: Int
    public let body: String

    init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = String(decoding: body, as: UTF8.self)
    }

    public var errorDescription: String? {
        switch workerCode {
        case "Premium required" where statusCode == 403:
            return String(localized: "Your selected model requires Premium. Choose a free model or renew your subscription.")
        case "trial_exhausted":
            return String(
                localized: "You've used all free trial requests on this device. Upgrade to Premium to keep using premium models."
            )
        case "trial_not_registered", "trial_unavailable":
            return LLMServiceError.trialUnavailable.errorDescription
        default:
            let text = body.whitespaceTrimmed
            guard !text.isEmpty else { return String(localized: "HTTP error \(statusCode)") }
            let isLong = text.count > Self.displayedBodyLimit
            let excerpt = isLong ? String(text.prefix(Self.displayedBodyLimit)) + "…" : text
            return String(localized: "HTTP error \(statusCode): \(excerpt)")
        }
    }

    /// The Worker's JSON error code, e.g. `{"error":"trial_exhausted"}`.
    private var workerCode: String? {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])?["error"] as? String
    }
}

extension URLResponse {
    /// Casts to `HTTPURLResponse`, which every http(s) response is.
    func asHTTP() throws -> HTTPURLResponse {
        guard let http = self as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http
    }
}

extension HTTPURLResponse {
    var isSuccess: Bool { (200 ... 299).contains(statusCode) }
}

extension URLSession {
    /// The body of a 2xx response; any other status throws `HTTPStatusError`.
    func successfulData(for request: URLRequest) async throws -> Data {
        let (data, response) = try await data(for: request)
        let http = try response.asHTTP()
        guard http.isSuccess else { throw HTTPStatusError(statusCode: http.statusCode, body: data) }
        return data
    }
}

public extension Error {
    /// Domain, code and HTTP status for logs. Server bodies and descriptions stay out: they can repeat what the user typed.
    var logSummary: String {
        if let http = self as? HTTPStatusError { return "HTTP \(http.statusCode)" }
        let error = self as NSError
        return "\(error.domain) \(error.code)"
    }
}
