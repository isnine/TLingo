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

extension Error {
    /// Whether work was cancelled rather than failed. URLSession reports that as `URLError.cancelled`.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        let error = self as NSError
        return error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
    }
}
