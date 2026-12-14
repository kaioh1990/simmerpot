import ActivityKit
import Foundation
import WidgetKit

/// The Live Activity that shows a Lock Screen countdown while the cooker is
/// heating with a timer. At most one activity exists; an existing one is
/// adopted instead of a second being started, and it ends immediately on a
/// confirmed Off/Idle reading, a reading with no timer, or forgetting the
/// cooker.
@MainActor
final class LiveActivityController {
    private var liveActivity: Activity<SlowCookerActivityAttributes>? {
        Activity<SlowCookerActivityAttributes>.activities.first {
            $0.activityState == .active || $0.activityState == .stale
        }
    }

    func update(for status: CookerStatus, isForeground: Bool) {
        guard status.isHeat, let timerEnd = status.timerEnd else {
            end()
            return
        }

        let state = SlowCookerActivityAttributes.ContentState(
            modeName: status.modeName,
            timerStart: status.readDate,
            timerEnd: timerEnd
        )
        let content = ActivityContent(state: state, staleDate: timerEnd)

        // Adopt any existing activity (for example one started before the app
        // was relaunched) and update it, so there is never a second one.
        // One that iOS or the user has already ended can't be updated.
        if let existing = liveActivity {
            Task { await existing.update(content) }
            return
        }

        // Start only from the foreground, and only when the user hasn't turned
        // Live Activities off. If unavailable, the widget and reminder still
        // cover the cook, so nothing is surfaced.
        guard isForeground, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            _ = try Activity.request(
                attributes: SlowCookerActivityAttributes(),
                content: content
            )
        } catch {
            // Nothing to show; the widget and reminder still work.
        }
    }

    func end() {
        for activity in Activity<SlowCookerActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}

/// The real `CookerStatusObserving` implementation. It fans a confirmed reading
/// out to the Home Screen widget, the Live Activity and the timer reminder.
///
/// Minutes are whole numbers, so `timerEnd` jitters by up to a minute or so
/// between polls: the widget, activity and reminder are only updated when the
/// mode changes, the timer appears/disappears, or `timerEnd` moves by more than
/// two minutes. The widget's reading time is also refreshed at most every 15
/// minutes.
@MainActor
final class AppStatus: CookerStatusObserving {
    static let shared = AppStatus()

    /// Set by the app's scene so the Live Activity only starts in the
    /// foreground.
    var isForeground = false

    private let store = StatusStore()
    private let scheduler: any NotificationScheduling
    private let activityController = LiveActivityController()
    private var lastWidgetReadingRefresh: Date?
    /// The last reading the widget, activity and reminder were updated from.
    /// Compared against instead of the previous poll so slow drift adds up, and
    /// nil after launch so the first reading always brings everything in line.
    private var lastApplied: CookerStatus?

    init(scheduler: any NotificationScheduling = UNNotificationScheduler.shared) {
        self.scheduler = scheduler
    }

    func cookerDidRead(_ status: CookerStatus) {
        store.save(status)

        if status.needsSignificantUpdate(from: lastApplied) {
            lastApplied = status
            WidgetCenter.shared.reloadAllTimelines()
            activityController.update(for: status, isForeground: isForeground)
            applyReminder(for: status)
            lastWidgetReadingRefresh = Date()
        } else {
            let now = Date()
            if lastWidgetReadingRefresh == nil
                || now.timeIntervalSince(lastWidgetReadingRefresh!) >= 15 * 60 {
                WidgetCenter.shared.reloadAllTimelines()
                lastWidgetReadingRefresh = now
            }
        }
    }

    func cookerForgotten() {
        store.clear()
        WidgetCenter.shared.reloadAllTimelines()
        activityController.end()
        scheduler.cancel()
        lastApplied = nil
        lastWidgetReadingRefresh = nil
    }

    /// Called by Settings when the "Remind me" switch changes, so a live timer
    /// is scheduled (or cancelled) at once.
    func applyReminderNow() {
        applyReminder(for: lastApplied ?? store.load())
    }

    func cancelReminder() {
        scheduler.cancel()
    }

    private func applyReminder(for status: CookerStatus?) {
        switch TimerEndReminder.action(for: status, isEnabled: ReminderPreferences.isEnabled()) {
        case .schedule(let date):
            scheduler.schedule(at: date)
        case .cancel:
            scheduler.cancel()
        }
    }
}
