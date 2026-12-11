import Foundation

/// Messages between the watch app and the iPhone app, compiled into both targets.
nonisolated struct WatchRealtimeRequest: Codable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case status, start, audio, pause, resume, stop
    }

    var kind: Kind
    var sessionID: UUID?
    var sequence = 0
    var audio = Data()
    var knownPairCount = 0

    init(kind: Kind, sessionID: UUID? = nil, sequence: Int = 0, audio: Data = Data(), knownPairCount: Int = 0) {
        self.kind = kind
        self.sessionID = sessionID
        self.sequence = sequence
        self.audio = audio
        self.knownPairCount = knownPairCount
    }

    init(data: Data) throws {
        self = try PropertyListDecoder().decode(Self.self, from: data)
    }

    func encoded() throws -> Data {
        try WatchRealtimeCoding.encode(self)
    }
}

nonisolated struct WatchRealtimeReply: Codable, Sendable {
    nonisolated enum Phase: String, Codable, Sendable {
        case idle, starting, running, paused
    }

    nonisolated struct Pair: Codable, Equatable, Sendable {
        var source: String
        var translation: String
    }

    var sessionID: UUID?
    var phase = Phase.idle
    var sourceLanguage = ""
    var targetLanguage = ""
    /// Index of the first element of `pairs` in the whole session.
    var pairOffset = 0
    var pairs: [Pair] = []
    var pendingSource = ""
    var pendingTranslation = ""
    var errorMessage: String?

    init() {}

    init(data: Data) throws {
        self = try PropertyListDecoder().decode(Self.self, from: data)
    }

    func encoded() throws -> Data {
        try WatchRealtimeCoding.encode(self)
    }
}

/// 16 kHz mono Int16, sent in 200 ms chunks.
nonisolated enum WatchRealtimeAudio {
    static let sampleRate: Double = 16000
    static let chunkByteCount = 6400
    /// A backlog is sent several chunks at a time, below the 64 KB message limit.
    static let maximumChunksPerMessage = 8
}

private nonisolated enum WatchRealtimeCoding {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }
}
