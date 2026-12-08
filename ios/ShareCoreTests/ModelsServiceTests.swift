import Foundation
import os
import Testing

@testable import ShareCore

@Suite("ModelsService", .serialized)
struct ModelsServiceTests {
    @Test("Force refresh always requests the network")
    func forceRefreshAlwaysRequestsNetwork() async throws {
        ModelsURLProtocol.reset()
        let service = ModelsService(urlSession: URLSession(configuration: ModelsURLProtocol.configuration))

        _ = try await service.fetchModels(forceRefresh: true)
        _ = try await service.fetchModels(forceRefresh: true)

        #expect(ModelsURLProtocol.requestCount == 2)
    }

    @Test("Rejects duplicate and reserved model IDs")
    func rejectsInvalidCatalogIDs() {
        let duplicate = ModelConfig(id: "gpt-test", displayName: "Duplicate")
        let catalogs: [[ModelConfig]] = [
            [duplicate, duplicate],
            [.appleTranslate],
            [ModelConfig(id: " ", displayName: "Blank")],
        ]

        for models in catalogs {
            #expect(throws: ModelsServiceError.self, "\(models.map(\.id))") {
                try ModelsService.validatedModels(models)
            }
        }
    }

    @Test("Rejects an empty catalog")
    func rejectsEmptyCatalog() {
        #expect(throws: ModelsServiceError.self) {
            try ModelsService.validatedModels([])
        }
    }
}

private final class ModelsURLProtocol: StubURLProtocol {
    private static let lock = OSAllocatedUnfairLock(initialState: 0)

    static var requestCount: Int {
        lock.withLock { $0 }
    }

    static func reset() {
        lock.withLock { $0 = 0 }
    }

    override func startLoading() {
        Self.lock.withLock { $0 += 1 }
        respond(body: Data(
            #"{"models":[{"id":"gpt-test","displayName":"GPT Test","isDefault":true,"isPremium":false}]}"#.utf8
        ))
    }
}
