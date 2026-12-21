import Foundation
@testable import ShareCore
import Testing

@Suite("HTTP status errors")
struct HTTPStatusErrorTests {
    @Test("A long error page is shortened for display")
    func longBodyIsShortened() throws {
        let page = Data(String(repeating: "x", count: 5000).utf8)
        let description = try #require(HTTPStatusError(statusCode: 502, body: page).errorDescription)
        #expect(description.contains("502"))
        #expect(description.count < 400)
    }

    @Test("Logs carry the status but never the server's answer")
    func logSummaryOmitsBody() {
        let error: Error = HTTPStatusError(statusCode: 400, body: Data(#"{"error":"cannot translate: my secret text"}"#.utf8))
        #expect(error.logSummary == "HTTP 400")
    }

    @Test("Logs of a network failure leave out the address")
    func logSummaryOmitsURL() throws {
        let url = try #require(URL(string: "wss://example.com/live?access_token=secret"))
        let error: Error = URLError(.networkConnectionLost, userInfo: [NSURLErrorFailingURLErrorKey: url])
        #expect(error.logSummary == "NSURLErrorDomain -1005")
    }

    @Test("Cancelled work is told apart from a failure")
    func cancellation() {
        #expect((CancellationError() as Error).isCancellation)
        #expect((URLError(.cancelled) as Error).isCancellation)
        #expect(!(URLError(.timedOut) as Error).isCancellation)
    }
}
