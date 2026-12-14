import Foundation

/// Pure, dependency-free logic for the phone↔watch bridge: request and reply
/// encoding, the timer choices, and the "timer should have ended" decision.
/// WatchConnectivity itself lives in the per-target files (WatchRelay on iOS,
/// WatchCookerLink on watchOS). Modes are plain `Int` raw values, like
/// `CookerStatus`, so this file compiles into the app, the widget and the
/// watch app and can be tested on macOS.
enum WatchMessages {
    static let opKey = "op"
    static let modeKey = "mode"
    static let minutesKey = "minutes"
    static let okKey = "ok"
    static let minutesLeftKey = "minutesLeft"
    static let confirmedKey = "confirmed"
    static let messageKey = "message"

    /// The raw `CookMode` values a set command may carry. Idle (1) is read-only
    /// and is rejected here.
    static let settableModes = [0, 50, 51, 52]

    /// Every valid timer choice in minutes: 30-minute steps up to 23 h 30 min,
    /// matching the phone's picker.
    static let timerOptions = Array(stride(from: 30, through: 1410, by: 30))

    static func isSettableMode(_ raw: Int) -> Bool {
        settableModes.contains(raw)
    }

    /// Decodes a request dictionary from the watch. Returns nil for anything
    /// the phone must not act on: an unknown op, a missing or non-settable
    /// mode, or an out-of-range timer.
    static func decodeRequest(_ dictionary: [String: Any]) -> WatchRequest? {
        guard let op = dictionary[opKey] as? String else { return nil }
        switch op {
        case "state":
            return .state
        case "set":
            guard let mode = dictionary[modeKey] as? Int, isSettableMode(mode) else { return nil }
            if let minutes = dictionary[minutesKey] as? Int {
                guard (1...1425).contains(minutes) else { return nil }
                return .set(mode: mode, minutes: minutes)
            }
            return .set(mode: mode, minutes: nil)
        default:
            return nil
        }
    }

    static func encodeRequest(_ request: WatchRequest) -> [String: Any] {
        switch request {
        case .state:
            return [opKey: "state"]
        case .set(let mode, let minutes):
            var result: [String: Any] = [opKey: "set", modeKey: mode]
            if let minutes {
                result[minutesKey] = minutes
            }
            return result
        }
    }

    /// Whether a reading's timer should have ended by now. This only says the
    /// expected time has passed; it never claims the cooker turned itself off.
    static func timerHasEnded(minutesLeft: Int?, readDate: Date, now: Date = .now) -> Bool {
        guard let minutesLeft else { return false }
        return now >= readDate.addingTimeInterval(Double(minutesLeft) * 60)
    }
}

/// A decoded request from the watch.
enum WatchRequest: Equatable {
    case state
    case set(mode: Int, minutes: Int?)
}

/// The reply the phone sends back to the watch.
struct WatchReply: Equatable {
    let ok: Bool
    let mode: Int?
    let minutesLeft: Int?
    let confirmed: Bool
    let message: String?

    init(ok: Bool, mode: Int?, minutesLeft: Int?, confirmed: Bool, message: String?) {
        self.ok = ok
        self.mode = mode
        self.minutesLeft = minutesLeft
        self.confirmed = confirmed
        self.message = message
    }

    init?(dictionary: [String: Any]) {
        guard let ok = dictionary[WatchMessages.okKey] as? Bool else { return nil }
        self.ok = ok
        self.mode = dictionary[WatchMessages.modeKey] as? Int
        self.minutesLeft = dictionary[WatchMessages.minutesLeftKey] as? Int
        self.confirmed = dictionary[WatchMessages.confirmedKey] as? Bool ?? false
        self.message = dictionary[WatchMessages.messageKey] as? String
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = [
            WatchMessages.okKey: ok,
            WatchMessages.confirmedKey: confirmed,
        ]
        if let mode {
            result[WatchMessages.modeKey] = mode
        }
        if let minutesLeft {
            result[WatchMessages.minutesLeftKey] = minutesLeft
        }
        if let message {
            result[WatchMessages.messageKey] = message
        }
        return result
    }
}
