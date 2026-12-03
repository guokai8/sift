import SwiftUI

/// The colours macOS gives the Finder tags.
///
/// The names are the ones the system uses, so that a tag the app puts
/// on a file is the same tag that is shown in Finder.
enum TagColor {
    /// The colour of a tag with the given name.
    ///
    /// A tag with a name the system does not know has no colour of its
    /// own, and is shown in the accent colour of the app.
    static func color(for name: String) -> Color {
        switch name.lowercased() {
        case "red": return Color(red: 1.00, green: 0.23, blue: 0.19)
        case "orange": return Color(red: 1.00, green: 0.58, blue: 0.00)
        case "yellow": return Color(red: 1.00, green: 0.80, blue: 0.00)
        case "green": return Color(red: 0.16, green: 0.75, blue: 0.32)
        case "blue": return Color(red: 0.00, green: 0.48, blue: 1.00)
        case "purple": return Color(red: 0.62, green: 0.32, blue: 0.93)
        case "gray", "grey": return Color(red: 0.55, green: 0.55, blue: 0.57)
        default: return .accentColor
        }
    }

    /// The names of the tags the system knows.
    ///
    /// The order is the order the system shows them in.
    static let standardNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]
}
