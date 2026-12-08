//
//  FoundationHelpers.swift
//  ShareCore
//

import Foundation

extension KeyedDecodingContainer {
    /// Decodes `key` with `try?` semantics: a missing or malformed value yields `fallback`.
    func decode<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) -> T {
        (try? decode(T.self, forKey: key)) ?? fallback()
    }
}

extension StringProtocol {
    /// The text without leading and trailing whitespace and newlines.
    var whitespaceTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
