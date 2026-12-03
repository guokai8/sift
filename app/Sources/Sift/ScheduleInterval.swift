import Foundation

/// How often the scheduled scan runs.
enum ScheduleInterval: String, CaseIterable, Identifiable, Sendable {
    case hourly
    case daily
    case weekly

    /// The id of the interval.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .hourly: return "Every Hour"
        case .daily: return "Every Day"
        case .weekly: return "Every Week"
        }
    }

    /// The name the core knows the interval by.
    var coreName: String { rawValue }

    /// The names of the days of the week, in the order launchd counts
    /// them.
    static let weekdayNames = [
        "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday",
    ]
}
