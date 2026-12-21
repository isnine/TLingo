//
//  ConfigurationDocument.swift
//  ShareCore
//
//  Created by AI Assistant on 2025/12/31.
//

import SwiftUI
import UniformTypeIdentifiers

/// A document type for exporting configuration as JSON
public struct ConfigurationDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.json] }

    private let configuration: AppConfiguration

    public init(configuration: AppConfiguration) {
        self.configuration = configuration
    }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.configuration = try AppConfiguration(importing: data)
    }

    public func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(regularFileWithContents: configuration.jsonData())
    }
}
