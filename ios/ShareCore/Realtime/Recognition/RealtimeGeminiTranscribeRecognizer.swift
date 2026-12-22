import AVFoundation
import CoreMedia
import DeviceCheck
import Foundation

protocol RealtimeGeminiTranscribeRecognizerDelegate: AnyObject {
    func realtimeGeminiTranscribeRecognizer(
        _ recognizer: RealtimeGeminiTranscribeRecognizer,
        sessionID: UUID,
        didRecognize result: RealtimeRecognitionResult
    )
    func realtimeGeminiTranscribeRecognizer(
        _ recognizer: RealtimeGeminiTranscribeRecognizer,
        sessionID: UUID,
        didFail error: Error
    )
}

/// Server content of a Gemini Live Transcribe session.
struct RealtimeGeminiTranscribeContent: Decodable {
    let inputTranscription: RealtimeGeminiTranscription?
    let interimInputTranscription: RealtimeGeminiTranscription?
}

/// Streams microphone audio to Gemini Live Transcribe over a single-use token minted by the Worker.
final class RealtimeGeminiTranscribeRecognizer: RealtimeGeminiSocketClient<RealtimeGeminiTranscribeContent>,
    RealtimeRecognizer, @unchecked Sendable
{
    private struct TokenRequest: Encodable {
        let sourceLanguageCode: String?
        let customVocabulary: [String]?
    }

    private struct TokenResponse: Decodable {
        let token: String
        let websocketURL: URL
        let model: String
    }

    private weak var delegate: RealtimeGeminiTranscribeRecognizerDelegate?
    private var finalTexts: [String] = []
    private var interimText = ""
    /// Guarded by `lock`.
    private var sourceLanguageCode: String?

    init(delegate: RealtimeGeminiTranscribeRecognizerDelegate) {
        self.delegate = delegate
        super.init(logTag: "gemini-transcribe")
    }

    func start(model _: RecognitionModelDescriptor, locale: Locale, sessionID: UUID) async throws {
        try await startStreaming(sessionID: sessionID) {
            finalTexts.removeAll()
            interimText = ""
            sourceLanguageCode = locale.identifier(.bcp47)
        }
    }

    func stop() async {
        if let socket = stopStreaming() {
            send(Self.audioStreamEndMessage, on: socket)
            try? await Task.sleep(for: .milliseconds(300))
            socket.cancel(with: .normalClosure, reason: nil)
        }
    }

    override func handle(_ content: RealtimeGeminiTranscribeContent, sessionID: UUID) {
        let interim = content.interimInputTranscription?.text
        let final = content.inputTranscription?.text
        guard interim?.isEmpty == false || final?.isEmpty == false else { return }
        // Interim text is a sliding window that rewrites earlier words, so the caption is sent as a
        // snapshot of the finals plus the latest window instead of a growing partial.
        let snapshot = lock.withLock { () -> RealtimeRecognitionSnapshot in
            if let final, !final.isEmpty {
                finalTexts.append(final)
                interimText = ""
            } else if let interim {
                interimText = interim
            }
            return RealtimeRecognitionSnapshot(
                stableText: finalTexts.joined(separator: "\n\n"),
                volatileText: interimText
            )
        }
        delegate?.realtimeGeminiTranscribeRecognizer(
            self,
            sessionID: sessionID,
            didRecognize: RealtimeRecognitionResult(snapshot: snapshot, confidence: 1)
        )
    }

    override func reportFailure(_ error: Error, sessionID: UUID) {
        delegate?.realtimeGeminiTranscribeRecognizer(self, sessionID: sessionID, didFail: error)
    }

    override func fetchConnection() async throws -> Connection {
        let customWords = RealtimeCustomWords.load()
        let sourceLanguageCode = lock.withLock { self.sourceLanguageCode }
        #if DEBUG
            if let key = ProcessInfo.processInfo.environment["TLINGO_DEBUG_GEMINI_API_KEY"], !key.isEmpty,
               var components = URLComponents(
                   string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
               )
            {
                components.queryItems = [URLQueryItem(name: "key", value: key)]
                if let url = components.url {
                    let model = "models/gemini-transcribe-live-1"
                    return Connection(
                        url: url,
                        model: model,
                        setup: [
                            "model": model,
                            "generationConfig": ["responseModalities": ["TEXT"]],
                            "inputAudioTranscription": [
                                "languageCodes": [sourceLanguageCode].compactMap(\.self),
                                "customVocabulary": customWords,
                            ],
                        ]
                    )
                }
            }
        #endif
        let body = try JSONEncoder().encode(TokenRequest(
            sourceLanguageCode: sourceLanguageCode,
            customVocabulary: customWords.isEmpty ? nil : customWords
        ))
        let data = try await Self.requestToken(path: "/realtime/gemini-transcribe/token", body: body)
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        let url = try Self.socketURL(token.websocketURL, token: token.token)
        return Connection(url: url, model: token.model, setup: ["model": token.model])
    }
}
