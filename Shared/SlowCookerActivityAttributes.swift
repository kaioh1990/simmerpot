import ActivityKit
import Foundation

/// The Live Activity content for the Lock Screen countdown. Shared between the
/// app (which starts and updates the activity) and the widget extension (which
/// renders it).
struct SlowCookerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Plain English mode name, from `CookerStatus.modeName`.
        var modeName: String
        /// When the reading was taken; the countdown's start.
        var timerStart: Date
        /// The expected timer end; the countdown's end and the stale date.
        var timerEnd: Date
    }
}
