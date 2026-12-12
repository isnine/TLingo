import Foundation

/// Messages between the watch app and the iPhone app, compiled into both targets.
nonisolated struct WatchRealtimeRequest: Codable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case status, start, audio, pause, resume, stop, selectModel
    }

    var kind: Kind
    var sessionID: UUID?
    var sequence = 0
    var audio = Data()
    var knownPairCount = 0
    var recognitionID: String?
    var translationID: String?

    init(
        kind: Kind,
        sessionID: UUID? = nil,
        sequence: Int = 0,
        audio: Data = Data(),
        knownPairCount: Int = 0,
        recognitionID: String? = nil,
        translationID: String? = nil
    ) {
        self.kind = kind
        self.sessionID = sessionID
        self.sequence = sequence
        self.audio = audio
        self.knownPairCount = knownPairCount
        self.recognitionID = recognitionID
        self.translationID = translationID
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
    var modelTitle = ""
    /// Increases with every reply, so the watch can drop one that arrives after a newer one.
    var revision = 0
    /// Sent only outside a session.
    var models: WatchRealtimeModels?

    init() {}

    init(data: Data) throws {
        self = try PropertyListDecoder().decode(Self.self, from: data)
    }

    func encoded() throws -> Data {
        try WatchRealtimeCoding.encode(self)
    }
}

/// The models the iPhone can use right now.
nonisolated struct WatchRealtimeModels: Codable, Equatable, Sendable {
    nonisolated struct Option: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var title: String
    }

    var recognitionID: String
    var translationID: String
    /// Empty when the translation model also recognizes speech.
    var recognition: [Option]
    var translation: [Option]
}

/// 16 kHz mono Int16, sent in 100 ms chunks.
nonisolated enum WatchRealtimeAudio {
    static let sampleRate: Double = 16000
    static let chunkByteCount = 3200
    /// A backlog is sent several chunks at a time, below the 64 KB message limit.
    static let maximumChunksPerMessage = 16
}

private nonisolated enum WatchRealtimeCoding {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }
}
