import os

public extension Logger {
    /// Subsystem of the app and the extensions that link ShareCore; feedback exports filter on it.
    static let appSubsystem = "com.zanderwang.AITranslator"

    /// Never log what the user typed, said or named, nor keys: pass such values with `privacy: .private`.
    init(category: String) {
        self.init(subsystem: Self.appSubsystem, category: category)
    }
}
