import Foundation
import os

/// Realtime conversation diagnostics. Every line starts with `[RT][<stage>]` so Console and
/// Xcode can filter the whole pipeline with `[RT]`, or one stage such as `[RT][tx]`.
///
/// Stages: session, audio, asr, cohere, gemini, model, src, tx, align, caption, broadcast, relay.
/// Debug builds add ui, layout, trace, view and scroll, which follow every caption change on screen.
public enum RealtimeLog {
    private static let logger = Logger(category: "Realtime")

    public static func log(_ stage: String, _ message: String) {
        logger.notice("[RT][\(stage, privacy: .public)] \(message, privacy: .public)")
    }

    public static func warn(_ stage: String, _ message: String) {
        logger.warning("[RT][\(stage, privacy: .public)] WARN \(message, privacy: .public)")
    }

    /// For lines that repeat with every caption update. Release builds skip them, and the work of building them:
    /// they run several times a second over the whole transcript and push everything else out of the system log.
    public static func trace(_ stage: String, _ message: @autoclosure () -> String) {
        #if DEBUG
            log(stage, message())
        #endif
    }

    /// Quoted preview plus length. Release builds record only the length so speech content
    /// does not leave the device through sysdiagnose.
    static func text(_ text: String, limit: Int = 48) -> String {
        #if DEBUG
            let window = text.prefix(max(limit * 4, 256))
            let normalized = window.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let preview = normalized.count > limit ? "\(normalized.prefix(limit))…" : normalized
            return "\"\(preview)\"(\(text.count))"
        #else
            return "(\(text.utf8.count))"
        #endif
    }

    /// Tail of a segment list, e.g. `[3]"foo" [4]"bar"`.
    static func segments(_ segments: [String], tail: Int = 3) -> String {
        guard !segments.isEmpty else { return "[]" }
        let start = max(0, segments.count - tail)
        return segments[start...].enumerated()
            .map { "[\(start + $0.offset)]\(text($0.element, limit: 32))" }
            .joined(separator: " ")
    }
}

/// Counts failures that repeat with every audio buffer, and picks the few worth a log line.
struct RealtimeFailureCounter {
    private(set) var count = 0

    /// Counts one failure; `true` for the first one and every 50th after it.
    mutating func recordFailure() -> Bool {
        count += 1
        return count == 1 || count.isMultiple(of: 50)
    }
}
