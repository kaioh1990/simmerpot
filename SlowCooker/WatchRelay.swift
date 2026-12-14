import Foundation
import WatchConnectivity

/// Relays commands and readings between the watch and the app's shared
/// `CookerModel`, using the same command path as Siri so read-back
/// verification is identical. It also pushes the saved home cooker endpoint to
/// the watch so the watch can fall back to talking to the cooker directly.
@MainActor
final class WatchRelay {
    static let shared = WatchRelay(model: AppModel.shared)

    private let model: CookerModel
    private let delegate: WatchRelayDelegate

    init(model: CookerModel) {
        self.model = model
        self.delegate = WatchRelayDelegate()
        self.delegate.onMessage = { [weak self] message, replyHandler in
            Task { @MainActor in
                guard let self else {
                    replyHandler(WatchReply(ok: false, mode: nil, minutesLeft: nil, confirmed: false, message: nil).dictionary)
                    return
                }
                await self.handle(message: message, replyHandler: replyHandler)
            }
        }
        self.delegate.onReady = { [weak self] in
            Task { @MainActor in self?.pushEndpoint() }
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = delegate
        session.activate()
    }

    // MARK: - Message handling

    private func handle(message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) async {
        pushEndpoint()
        guard let request = WatchMessages.decodeRequest(message) else {
            replyHandler(WatchReply(
                ok: false,
                mode: nil,
                minutesLeft: nil,
                confirmed: false,
                message: String(localized: "Simmerpot didn't understand that request.")
            ).dictionary)
            return
        }
        switch request {
        case .state:
            replyHandler(await stateReply())
        case .set(let rawMode, let minutes):
            guard let mode = CookMode(rawValue: rawMode) else {
                replyHandler(WatchReply(
                    ok: false,
                    mode: nil,
                    minutesLeft: nil,
                    confirmed: false,
                    message: String(localized: "Simmerpot didn't understand that request.")
                ).dictionary)
                return
            }
            replyHandler(await setReply(mode: mode, minutes: minutes))
        }
    }

    /// Mirrors `CookerIntentActions.check`: connect if needed, read once, and
    /// only report a reading taken after this request started.
    private func stateReply() async -> [String: Any] {
        let started = Date()
        if let problem = connectionProblem(await model.prepareForSiri()) {
            return WatchReply(ok: false, mode: nil, minutesLeft: nil, confirmed: false, message: problem).dictionary
        }
        await model.refresh()
        guard let state = model.stateRead(since: started) else {
            return WatchReply(ok: false, mode: nil, minutesLeft: nil, confirmed: false,
                              message: String(localized: "Couldn't read from the cooker.")).dictionary
        }
        return WatchReply(ok: true, mode: state.mode.rawValue, minutesLeft: state.minutesLeft, confirmed: true, message: nil).dictionary
    }

    /// Mirrors `CookerIntentActions.turnOff`, generalised to any mode: apply the
    /// command and only report `confirmed` once a fresh reading matches it.
    private func setReply(mode: CookMode, minutes: Int?) async -> [String: Any] {
        let started = Date()
        if let problem = connectionProblem(await model.prepareForSiri()) {
            return WatchReply(ok: false, mode: nil, minutesLeft: nil, confirmed: false, message: problem).dictionary
        }
        await model.applyMode(mode, timerMinutes: minutes)
        let message = model.commandErrorText
        if let state = model.stateRead(since: started), state.mode == mode, message == nil {
            return WatchReply(ok: true, mode: state.mode.rawValue, minutesLeft: state.minutesLeft, confirmed: true, message: nil).dictionary
        }
        let fallback = String(localized: "The cooker didn't confirm the change. Please check the cooker itself.")
        if let state = model.stateRead(since: started) {
            return WatchReply(ok: true, mode: state.mode.rawValue, minutesLeft: state.minutesLeft, confirmed: false,
                              message: message ?? fallback).dictionary
        }
        return WatchReply(ok: true, mode: nil, minutesLeft: nil, confirmed: false, message: message ?? fallback).dictionary
    }

    private func connectionProblem(_ connection: CookerModel.SiriConnection) -> String? {
        switch connection {
        case .ready:
            return nil
        case .noSavedCooker:
            return String(localized: "Open Simmerpot to connect your slow cooker first.")
        case .unreachable:
            return String(localized: "I couldn't reach the slow cooker. It may still be on. Check the cooker itself.")
        }
    }

    // MARK: - Endpoint context

    /// Pushes the saved home cooker to the watch, or clears the context when
    /// there is none. A direct/setup-network endpoint is never pushed:
    /// `CookerDiscovery.savedEndpoint()` already refuses those.
    private func pushEndpoint() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let context: [String: Any]
        if let endpoint = CookerDiscovery().savedEndpoint() {
            context = ["host": endpoint.host, "port": endpoint.port]
        } else {
            context = [:]
        }
        try? WCSession.default.updateApplicationContext(context)
    }
}

/// The `NSObject` WatchConnectivity actually talks to. Kept separate from the
/// `@MainActor` relay so every callback is hopped onto the main actor
/// explicitly, regardless of the thread WatchConnectivity uses.
private final class WatchRelayDelegate: NSObject, WCSessionDelegate {
    var onMessage: (([String: Any], @escaping ([String: Any]) -> Void) -> Void)?
    var onReady: (() -> Void)?

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        onReady?()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        onReady?()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        onMessage?(message, replyHandler)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
