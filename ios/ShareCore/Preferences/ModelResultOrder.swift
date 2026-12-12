import Foundation

public enum ModelResultOrder: String, CaseIterable, Sendable {
    case bestResultFirst
    case firstCompletedFirst
    case modelList

    public var requiresPremium: Bool {
        self == .bestResultFirst
    }

    public var title: String {
        switch self {
        case .bestResultFirst:
            String(localized: "Best Result First")
        case .firstCompletedFirst:
            String(localized: "First Result First")
        case .modelList:
            String(localized: "Model List Order")
        }
    }
}
