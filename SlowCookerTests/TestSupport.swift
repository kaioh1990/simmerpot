import Foundation
@testable import SlowCooker

/// A one-shot gate that lets a test hold an async call open and release it later.
actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        opened = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

/// A controllable in-memory cooker whose behaviour can be scripted per call.
actor MockCookerClient: CookerClient {
    enum ScriptedState {
        case value(CookerState)
        case error(Error)
        /// Wait on the gate, then return the state. Used to make a poll "late".
        case gated(Gate, CookerState)
    }

    struct ScriptedSet {
        var delay: Duration = .zero
        /// Holds the set open and, unlike `delay`, ignores cancellation: models a
        /// command the cooker had already received and applies late.
        var gate: Gate? = nil
        var error: Error? = nil
        var appliesMode: Bool = true
        var appliesTimer: Bool = true
    }

    private(set) var mode: CookMode
    private(set) var minutesLeft: Int?
    private(set) var setModes: [CookMode] = []
    private(set) var setTimes: [Int] = []
    private(set) var stateCallCount = 0

    private var stateScripts: [ScriptedState] = []
    private var setScripts: [ScriptedSet] = []

    init(mode: CookMode = .off, minutesLeft: Int? = nil) {
        self.mode = mode
        self.minutesLeft = minutesLeft
    }

    func enqueueState(_ script: ScriptedState) {
        stateScripts.append(script)
    }

    func enqueueSet(_ script: ScriptedSet) {
        setScripts.append(script)
    }

    func setInternal(mode: CookMode, minutesLeft: Int?) {
        self.mode = mode
        self.minutesLeft = minutesLeft
    }

    func state() async throws -> CookerState {
        stateCallCount += 1
        if !stateScripts.isEmpty {
            switch stateScripts.removeFirst() {
            case .value(let state):
                return state
            case .error(let error):
                throw error
            case .gated(let gate, let state):
                await gate.wait()
                return state
            }
        }
        return CookerState(mode: mode, minutesLeft: minutesLeft, cookedTime: 0)
    }

    func set(mode: CookMode, minutes: Int) async throws {
        setModes.append(mode)
        setTimes.append(minutes)
        let script = setScripts.isEmpty ? ScriptedSet() : setScripts.removeFirst()
        if let gate = script.gate { await gate.wait() }
        if script.delay > .zero {
            try await Task.sleep(for: script.delay)
        }
        if script.appliesMode {
            self.mode = mode
        }
        if script.appliesTimer {
            if mode == .off {
                minutesLeft = nil
            } else if (1...1425).contains(minutes) {
                minutesLeft = minutes
            } else {
                minutesLeft = nil
            }
        }
        if let error = script.error {
            throw error
        }
    }
}

/// A scripted discovery used to test discovery races without any network.
final class MockDiscovery: CookerDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private var scanResult: CookerEndpoint?
    private var scanGate: Gate?
    private var probeResult: CookerEndpoint?
    private var probeGate: Gate?
    private var saved: CookerEndpoint?
    private var verifyResult: CookerEndpoint?
    private var setupHostProbeCalls = 0

    func savedEndpoint() -> CookerEndpoint? { lock.withLock { saved } }
    func save(_ endpoint: CookerEndpoint) { lock.withLock { saved = endpoint } }

    var setupHostProbeCallCount: Int { lock.withLock { setupHostProbeCalls } }

    func probeSetupHost() async -> CookerEndpoint? {
        lock.withLock { setupHostProbeCalls += 1 }
        return await probe(host: WiFiSetupProtocol.setupHost, port: CookerDiscovery.ports[0])
    }

    func verify(_ endpoint: CookerEndpoint) async -> CookerEndpoint? { lock.withLock { verifyResult } }

    func probe(host: String, port: Int) async -> CookerEndpoint? {
        let gate = lock.withLock { probeGate }
        if let gate { await gate.wait() }
        return lock.withLock { probeResult }
    }

    func scan() async -> CookerEndpoint? {
        let gate = lock.withLock { scanGate }
        if let gate { await gate.wait() }
        return lock.withLock { scanResult }
    }

    func setScanResult(_ endpoint: CookerEndpoint?) {
        lock.withLock { scanResult = endpoint }
    }

    func setScanGate(_ gate: Gate?) {
        lock.withLock { scanGate = gate }
    }

    func setProbeResult(_ endpoint: CookerEndpoint?) {
        lock.withLock { probeResult = endpoint }
    }

    func setProbeGate(_ gate: Gate?) {
        lock.withLock { probeGate = gate }
    }

    func setSaved(_ endpoint: CookerEndpoint?) {
        lock.withLock { saved = endpoint }
    }

    func setVerifyResult(_ endpoint: CookerEndpoint?) {
        lock.withLock { verifyResult = endpoint }
    }
}
