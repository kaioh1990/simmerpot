import Foundation
import Observation
import WatchConnectivity

/// The watch's single source of truth about the cooker. It hides both paths —
/// through the phone (WatchConnectivity) and direct to the cooker (HTTP) —
/// behind `refresh()` and `set(mode:minutes:)`, and keeps the last confirmed
/// reading and when it was read.
@MainActor
@Observable
final class WatchCookerLink {
    private(set) var reading: CookerState?
    private(set) var lastReadDate: Date?
    private(set) var isSending = false
    private(set) var isRefreshing = false
    private(set) var commandError: String?
    private(set) var hasEndpoint = false

    private var endpointHost: String?
    private var endpointPort: Int?
    private let delegate: WatchLinkDelegate

    init() {
        let delegate = WatchLinkDelegate()
        self.delegate = delegate
        delegate.onActivation = { [weak self] session in
            Task { @MainActor in self?.applyContext(session.receivedApplicationContext) }
        }
        delegate.onContext = { [weak self] context in
            Task { @MainActor in self?.applyContext(context) }
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = delegate
        session.activate()
        applyContext(session.receivedApplicationContext)
    }

    /// Whether the timer in the last confirmed reading should have ended. Only
    /// says the expected time has passed; it never claims the cooker is off.
    var timerHasEnded: Bool {
        guard let reading, let lastReadDate else { return false }
        return WatchMessages.timerHasEnded(minutesLeft: reading.minutesLeft, readDate: lastReadDate)
    }

    // MARK: - Reading

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        if let state = await readViaPhone() {
            adopt(state)
            return
        }
        if let state = await readDirect() {
            adopt(state)
            return
        }
        // No path could read: keep the last confirmed reading as it was.
    }

    // MARK: - Commands

    func set(mode: CookMode, minutes: Int?) async {
        guard !isSending else { return }
        isSending = true
        commandError = nil
        defer { isSending = false }

        let request = WatchMessages.encodeRequest(.set(mode: mode.rawValue, minutes: minutes))
        if canReachPhone {
            guard let reply = await sendToPhone(request), let parsed = WatchReply(dictionary: reply) else {
                // The message went to the phone but no usable reply came back
                // in time. The phone may still have sent the command, so never
                // resend it directly: read only, and say it isn't confirmed.
                if let state = await readDirect() { adopt(state) }
                commandError = String(localized: "Couldn't confirm. Check the cooker itself.")
                return
            }
            if parsed.confirmed, let rawMode = parsed.mode, let confirmedMode = CookMode(rawValue: rawMode) {
                adopt(CookerState(mode: confirmedMode, minutesLeft: parsed.minutesLeft, cookedTime: nil))
                return
            }
            if parsed.ok {
                // The phone sent the command but couldn't confirm it. Never
                // resend here: a heat command must not be sent twice.
                if let rawMode = parsed.mode, let stateMode = CookMode(rawValue: rawMode) {
                    adopt(CookerState(mode: stateMode, minutesLeft: parsed.minutesLeft, cookedTime: nil))
                }
                commandError = String(localized: "Couldn't confirm. Check the cooker itself.")
                return
            }
            // ok == false: the phone could not reach the cooker, so nothing was
            // sent. Fall through to the direct path.
            if !hasEndpoint {
                commandError = parsed.message ?? String(localized: "Can't reach your slow cooker")
                return
            }
        }
        await directSet(mode: mode, minutes: minutes)
    }

    // MARK: - Phone path

    private var canReachPhone: Bool {
        WCSession.isSupported()
            && WCSession.default.activationState == .activated
            && WCSession.default.isReachable
    }

    private func readViaPhone() async -> CookerState? {
        guard let reply = await sendToPhone(WatchMessages.encodeRequest(.state)),
              let parsed = WatchReply(dictionary: reply),
              parsed.ok,
              let rawMode = parsed.mode,
              let mode = CookMode(rawValue: rawMode) else {
            return nil
        }
        return CookerState(mode: mode, minutesLeft: parsed.minutesLeft, cookedTime: nil)
    }

    /// Sends a message to the phone and waits up to 8 seconds for its reply.
    private func sendToPhone(_ message: [String: Any]) async -> [String: Any]? {
        guard canReachPhone else { return nil }
        let gate = WatchReplyGate()
        WCSession.default.sendMessage(message, replyHandler: { gate.finish($0) }, errorHandler: { _ in gate.finish(nil) })
        let timeout = Task {
            try? await Task.sleep(for: .seconds(8))
            gate.finish(nil)
        }
        let reply = await gate.wait()
        timeout.cancel()
        return reply
    }

    // MARK: - Direct path

    private func readDirect() async -> CookerState? {
        guard let host = endpointHost, let port = endpointPort else { return nil }
        return try? await HTTPCookerClient(host: host, port: port).state()
    }

    private func directSet(mode: CookMode, minutes: Int?) async {
        guard let host = endpointHost, let port = endpointPort else {
            commandError = String(localized: "Can't reach your slow cooker")
            return
        }
        let client = HTTPCookerClient(host: host, port: port)
        let time = CookerProtocol.timeForSet(mode: mode, timerMinutes: minutes, lastReadMinutes: reading?.minutesLeft)
        try? await client.set(mode: mode, minutes: time)
        // Read the state back a moment later; only a matching read confirms.
        try? await Task.sleep(for: .seconds(1))
        do {
            let state = try await client.state()
            reading = state
            lastReadDate = Date()
            commandError = state.mode == mode ? nil : String(localized: "Couldn't confirm. Check the cooker itself.")
        } catch {
            commandError = String(localized: "Couldn't confirm. Check the cooker itself.")
        }
    }

    // MARK: - Helpers

    private func adopt(_ state: CookerState) {
        reading = state
        lastReadDate = Date()
        commandError = nil
    }

    private func applyContext(_ context: [String: Any]) {
        if let host = context["host"] as? String, !host.isEmpty,
           let port = context["port"] as? Int {
            endpointHost = host
            endpointPort = port
            hasEndpoint = true
        } else {
            endpointHost = nil
            endpointPort = nil
            hasEndpoint = false
        }
    }
}

/// The `NSObject` WatchConnectivity talks to on the watch. Callbacks are
/// forwarded onto the main actor, regardless of the thread they arrive on.
private final class WatchLinkDelegate: NSObject, WCSessionDelegate {
    var onActivation: ((WCSession) -> Void)?
    var onContext: (([String: Any]) -> Void)?

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        onActivation?(session)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        onContext?(applicationContext)
    }
}

/// Resumes an async `wait()` exactly once with the first reply (or nil) that
/// arrives, so a late WatchConnectivity reply after the timeout is ignored.
private final class WatchReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: Any]?, Never>?
    private var finished = false
    private var finishedReply: [String: Any]?

    func wait() async -> [String: Any]? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if finished {
                let reply = finishedReply
                lock.unlock()
                continuation.resume(returning: reply)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ reply: [String: Any]?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        finishedReply = reply
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: reply)
    }
}
