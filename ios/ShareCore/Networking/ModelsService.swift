//
//  ModelsService.swift
//  ShareCore
//
//  Created by Codex on 2025/01/27.
//

import CryptoKit
import Foundation
import Network

public extension Notification.Name {
    static let modelsCatalogDidUpdate = Notification.Name("com.zanderwang.AITranslator.modelsCatalogDidUpdate")
}

public final class ModelsService: Sendable {
    public static let shared = ModelsService(
        urlSession: NetworkSession.shared,
        usesDiskCache: true,
        monitorsConnectivity: true
    )

    private let urlSession: URLSession
    private let usesDiskCache: Bool
    private let monitorsConnectivity: Bool

    // MARK: - Cache

    /// In-memory cache of the most recently fetched models list.
    ///
    /// This is used to avoid a blank UI when navigating to the Models screen.
    private var cachedModels: [ModelConfig]?
    private var inFlightTask: Task<[ModelConfig], Error>?
    private var pathMonitor: NWPathMonitor?
    private var lastObservedPathStatus: NWPath.Status?
    private let lock = NSLock()

    // MARK: - Disk cache

    private struct DiskCachePayload: Codable {
        let models: [ModelConfig]
    }

    private var diskCacheURL: URL? {
        let fileManager = FileManager.default
        #if os(iOS)
            if let sharedDir = fileManager.containerURL(
                forSecurityApplicationGroupIdentifier: AppPreferences.appGroupSuiteName
            ) {
                let cacheDir = sharedDir.appendingPathComponent("Library/Caches", isDirectory: true)
                try? fileManager.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                return cacheDir.appendingPathComponent("models-cache.json")
            }
        #endif

        do {
            let dir = try fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            return dir.appendingPathComponent("models-cache.json")
        } catch {
            return nil
        }
    }

    public convenience init(urlSession: URLSession = NetworkSession.shared) {
        self.init(urlSession: urlSession, usesDiskCache: true, monitorsConnectivity: false)
    }

    init(urlSession: URLSession, usesDiskCache: Bool, monitorsConnectivity: Bool) {
        self.urlSession = urlSession
        self.usesDiskCache = usesDiskCache
        self.monitorsConnectivity = monitorsConnectivity

        // Best-effort: hydrate memory cache from disk so first launch can show something immediately.
        if usesDiskCache {
            loadDiskCacheIntoMemoryIfNeeded()
        }
    }

    deinit {
        pathMonitor?.cancel()
    }

    /// Returns the cached models list if available (memory-first, then disk).
    public func getCachedModels() -> [ModelConfig]? {
        let customModels = CustomEndpointService.shared.modelConfigs
        guard let cloudModels = getCachedCloudModels() else {
            return customModels.isEmpty ? nil : customModels
        }
        return cloudModels + customModels
    }

    public func getCachedCloudModels() -> [ModelConfig]? {
        lock.lock()
        let inMemory = cachedModels
        lock.unlock()
        if let inMemory, !inMemory.isEmpty {
            return inMemory
        }

        if usesDiskCache {
            loadDiskCacheIntoMemoryIfNeeded()
        }

        lock.lock()
        defer { lock.unlock() }
        return cachedModels
    }

    private func loadDiskCacheIntoMemoryIfNeeded() {
        lock.lock()
        let alreadyLoaded = cachedModels != nil
        lock.unlock()
        guard !alreadyLoaded, let url = diskCacheURL, let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(DiskCachePayload.self, from: data),
              let models = try? Self.validatedModels(payload.models)
        else {
            return
        }

        lock.lock()
        if cachedModels == nil {
            cachedModels = models
        }
        lock.unlock()
    }

    private func persistToDisk(models: [ModelConfig]) {
        guard usesDiskCache, let url = diskCacheURL else { return }
        let payload = DiskCachePayload(models: models)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    /// Fetches models from the server, with optional cache usage.
    ///
    /// - Parameters:
    ///   - forceRefresh: If `false`, returns cached models when available and skips the network request.
    public func fetchModels(forceRefresh: Bool) async throws -> [ModelConfig] {
        // If we don't want to refresh, return the cache immediately when available.
        if !forceRefresh, let cached = getCachedCloudModels(), !cached.isEmpty {
            return cached + CustomEndpointService.shared.modelConfigs
        }

        // Check and register under one lock so concurrent callers coalesce onto one request.
        let task: Task<[ModelConfig], Error> = lock.withLock {
            if let inFlightTask {
                return inFlightTask
            }
            let task = makeFetchTask()
            inFlightTask = task
            return task
        }
        defer {
            lock.withLock {
                if inFlightTask == task {
                    inFlightTask = nil
                }
            }
        }
        return try await task.value + CustomEndpointService.shared.modelConfigs
    }

    private func makeFetchTask() -> Task<[ModelConfig], Error> {
        Task { [urlSession] in
            do {
                var url = CloudServiceConstants.endpoint.appendingPathComponent("models")
                url.append(queryItems: [URLQueryItem(name: "premium", value: "1")])
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue("application/json", forHTTPHeaderField: "Accept")

                let (data, response) = try await urlSession.data(for: request)

                let httpResponse = try response.asHTTP(or: ModelsServiceError.invalidResponse)

                guard (200 ... 299).contains(httpResponse.statusCode) else {
                    let body = String(data: data, encoding: .utf8)
                    throw ModelsServiceError.httpError(statusCode: httpResponse.statusCode, body: body)
                }

                let modelsResponse = try JSONDecoder().decode(ModelsResponse.self, from: data)
                let models = try Self.validatedModels(modelsResponse.models)

                let monitor: NWPathMonitor? = self.lock.withLock {
                    self.cachedModels = models
                    self.lastObservedPathStatus = nil
                    let active = self.pathMonitor
                    self.pathMonitor = nil
                    return active
                }
                monitor?.cancel()

                self.persistToDisk(models: models)
                NotificationCenter.default.post(name: .modelsCatalogDidUpdate, object: self)

                return models
            } catch {
                if !(error is CancellationError) {
                    self.startConnectivityRecoveryIfNeeded()
                }
                throw error
            }
        }
    }

    private func startConnectivityRecoveryIfNeeded() {
        guard monitorsConnectivity else { return }
        let monitor: NWPathMonitor? = lock.withLock {
            guard cachedModels == nil, pathMonitor == nil else { return nil }
            let monitor = NWPathMonitor()
            pathMonitor = monitor
            lastObservedPathStatus = nil
            return monitor
        }
        guard let monitor else { return }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let previous: NWPath.Status? = self.lock.withLock {
                let old = self.lastObservedPathStatus
                self.lastObservedPathStatus = path.status
                return old
            }
            guard path.status == .satisfied, previous == nil || previous != .satisfied else { return }
            self.retryFetchAfterConnectivityRecovery(delayed: previous == nil)
        }
        monitor.start(queue: DispatchQueue(label: "com.zanderwang.AITranslator.models-connectivity"))
    }

    private func retryFetchAfterConnectivityRecovery(delayed: Bool) {
        Task { [weak self] in
            if delayed {
                try? await Task.sleep(for: .seconds(1.5))
            }
            guard let self, self.getCachedCloudModels() == nil else { return }
            _ = try? await self.fetchModels(forceRefresh: true)
        }
    }

    /// Backwards-compatible entry point (always refresh).
    public func fetchModels() async throws -> [ModelConfig] {
        try await fetchModels(forceRefresh: true)
    }

    static func validatedModels(_ models: [ModelConfig]) throws -> [ModelConfig] {
        let reservedIDs = Set([
            ModelConfig.appleTranslateID,
            ModelConfig.microsoftTranslateID,
            ModelConfig.foundationModelID,
            ModelConfig.privateCloudModelID,
        ])
        var seen = Set<String>()

        // An empty list would replace a working cache with a catalog nothing can run on.
        guard !models.isEmpty else { throw ModelsServiceError.invalidCatalog }

        for model in models {
            let id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !reservedIDs.contains(id), seen.insert(id).inserted else {
                throw ModelsServiceError.invalidCatalog
            }
        }
        return models
    }
}

public enum ModelsServiceError: Error, LocalizedError {
    case invalidResponse
    case invalidCatalog
    case httpError(statusCode: Int, body: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return String(localized: "Invalid response from server")
        case .invalidCatalog:
            return String(localized: "Invalid model catalog")
        case let .httpError(statusCode, body):
            if let body {
                return String(localized: "HTTP \(statusCode): \(body)")
            }
            return String(localized: "HTTP error \(statusCode)")
        }
    }
}
