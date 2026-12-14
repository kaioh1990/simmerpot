import Foundation

/// Formats a number of minutes as "45 min", "1 h", or "2 h 30 min". Shared so
/// Siri and the dial can say the same thing.
enum TimeLeftText {
    static func minutes(_ minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        if remainder == 0 {
            return "\(hours) h"
        }
        return "\(hours) h \(remainder) min"
    }
}
