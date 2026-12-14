import Foundation

/// A confirmed snapshot of the cooker, shared between the app and its widgets.
///
/// It is pure Foundation so it can live in the `Shared` folder and be compiled
/// into both the app and the widget extension. `mode` is the raw value from
/// `CookMode` (which stays in the app target); the helpers below give it a
/// name and the heat/off-or-idle checks the widgets need.
struct CookerStatus: Codable, Sendable, Equatable {
    /// Raw `CookMode` value: 0 Off, 1 Idle, 50 Warm, 51 Low, 52 High.
    let mode: Int
    /// When the timer is expected to end: the reading date plus minutes left.
    /// `nil` when there is no usable timer.
    let timerEnd: Date?
    /// When the cooker was actually read.
    let readDate: Date
    /// The cooker's reported name, or an empty string when none is known.
    let cookerName: String

    init(mode: Int, timerEnd: Date?, readDate: Date, cookerName: String) {
        self.mode = mode
        self.timerEnd = timerEnd
        self.readDate = readDate
        self.cookerName = cookerName
    }

    /// A plain English name matching `CookMode.displayName`. Kept here because
    /// the widget extension cannot see `CookMode` (it lives in the app target).
    var modeName: String {
        switch mode {
        case 0: return "Off"
        case 1: return "Idle"
        case 50: return "Warm"
        case 51: return "Low"
        case 52: return "High"
        default: return "Unknown"
        }
    }

    /// True for the three heat modes.
    var isHeat: Bool { mode == 50 || mode == 51 || mode == 52 }

    /// True for a reading that shows no heat (Off or Idle).
    var isOffOrIdle: Bool { mode == 0 || mode == 1 }

    /// Whether the timer's expected end time has already passed at `now`.
    /// This says only that the time we expected has passed; it never claims the
    /// cooker has turned itself off, because we do not know what it does then.
    func timerHasEnded(at now: Date = .now) -> Bool {
        guard let timerEnd else { return false }
        return now >= timerEnd
    }

    /// Whether the reading is at least 60 minutes old.
    func isReadingOld(at now: Date = .now) -> Bool {
        now.timeIntervalSince(readDate) >= Self.oldReadingThreshold
    }

    /// How long after a reading it is considered old (60 minutes).
    static let oldReadingThreshold: TimeInterval = 60 * 60

    /// The largest timer change that is still treated as ordinary poll jitter.
    /// Whole minutes jitter by up to a minute or so; anything bigger is a real
    /// change that should update the widget, activity and reminder.
    static let timerJitterTolerance: TimeInterval = 2 * 60

    /// Whether `self` differs from `old` enough that the widget, the Live
    /// Activity and the timer reminder must be updated: the mode changed, the
    /// timer appeared or disappeared, or the expected end time moved by more
    /// than two minutes. A mere reading-time refresh (or sub-two-minute timer
    /// jitter) returns false.
    func needsSignificantUpdate(from old: CookerStatus?) -> Bool {
        guard let old else { return true }
        if old.mode != mode { return true }
        if (old.timerEnd == nil) != (timerEnd == nil) { return true }
        guard let oldEnd = old.timerEnd, let newEnd = timerEnd else { return false }
        return abs(newEnd.timeIntervalSince(oldEnd)) > Self.timerJitterTolerance
    }
}
