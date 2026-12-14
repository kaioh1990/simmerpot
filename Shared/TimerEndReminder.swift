import Foundation

/// The decision behind the "Timer should have ended" local notification,
/// separated from `UNUserNotificationCenter` so it can be tested without it.
enum TimerEndReminderAction: Equatable {
    case schedule(Date)
    case cancel
}

enum TimerEndReminder {
    /// Schedules a reminder at the expected end time only when the reminder is
    /// enabled and there is a live heat timer to remind about. Every other case
    /// cancels, including a confirmed Off/Idle reading, a reading with no timer,
    /// an expected end that has already passed,
    /// and forgetting the cooker (a nil status).
    static func action(for status: CookerStatus?, isEnabled: Bool, now: Date = .now) -> TimerEndReminderAction {
        guard isEnabled else { return .cancel }
        guard let status, status.isHeat, let timerEnd = status.timerEnd, timerEnd > now else { return .cancel }
        return .schedule(timerEnd)
    }
}
