import Foundation

/// How the results are shown.
///
/// The list shows the groups one by one. The organize mode shows the
/// groups in buckets, so that the user can pick a whole folder or a
/// whole kind of file at a time, and can see at a glance how much
/// there is to clear away.
enum ResultsMode: String, CaseIterable, Identifiable, Sendable {
    case groups
    case organize

    /// The id of the mode.
    var id: String { rawValue }

    /// The name shown in the picker.
    var title: String {
        switch self {
        case .groups: return String(localized: "Groups")
        case .organize: return String(localized: "Organize")
        }
    }

    /// The symbol that stands for the mode.
    var symbol: String {
        switch self {
        case .groups: return "list.bullet"
        case .organize: return "square.grid.2x2"
        }
    }

    /// The line under the name in the picker.
    var explanation: String {
        switch self {
        case .groups:
            return String(localized: "Shows the duplicate groups one by one.")
        case .organize:
            return String(localized: "Groups the duplicates so you can pick and clear them in bulk.")
        }
    }
}
