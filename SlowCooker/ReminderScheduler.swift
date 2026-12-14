import Foundation
import UserNotifications

/// The local-notification operations the timer reminder needs. Kept behind a
/// protocol so the scheduling decisions can be tested without
/// `UNUserNotificationCenter`.
protocol NotificationScheduling: AnyObject {
    func schedule(at date: Date)
    func cancel()
}

/// Schedules the single "Timer should have ended" local notification, and shows
/// it even when the app is open.
final class UNNotificationScheduler: NSObject, NotificationScheduling, UNUserNotificationCenterDelegate {
    static let shared = UNNotificationScheduler()
    static let identifier = "TimerShouldHaveEnded"

    func schedule(at date: Date) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Timer should have ended")
        content.body = String(localized: "Check your slow cooker. It may still be hot.")
        content.sound = .default
        // An interval keeps the seconds, so it can't fire before the timer ends.
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        let request = UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.identifier])
    }
}

/// Asks for notification permission once, when the reminder is turned on.
enum NotificationPermission {
    static func request() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }
}

/// The "Remind me" switch, stored in standard UserDefaults (a personal device
/// preference, not shared status).
enum ReminderPreferences {
    static let key = "TimerEndReminderEnabled"

    static func isEnabled() -> Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: key)
    }
}
