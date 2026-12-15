import Foundation
import Observation

/// Drives the UI. All state lives on the main actor.
///
/// Safety rules this model enforces for a heating appliance:
/// - A requested mode is never shown as real: every set is followed by up to
///   three confirmation reads before the state is updated.
/// - Set commands are never sent automatically — only from an explicit button,
///   never on launch, reconnect, foregrounding, or from the poll.
/// - Off always wins: it supersedes any pending command, and late results from
///   a superseded command are ignored.
@MainActor
@Observable
final class CookerModel {
    enum Phase: Equatable {
        case searching
        case notFound
        case connected
        case unreachable
    }

    private(set) var phase: Phase = .searching
    private(set) var state: CookerState?
    private(set) var lastReadDate: Date?
    private(set) var pendingCommand: CookMode?
    /// Transient read/connection error, cleared by the next successful poll.
    private(set) var errorText: String?
    /// The result of the last user command. Kept separately from `errorText` so
    /// a later successful poll can't erase it; cleared only by the next command
    /// or an explicit dismiss.
    private(set) var commandErrorText: String?
    private(set) var endpoint: CookerEndpoint?
    private(set) var isDemo = false
    private(set) var isSearchingAgain = false
    private(set) var searchAgainMessage: String?

    /// Delay between the confirmation reads after a set. 1 s in production.
    var readBackDelay: Duration = .seconds(1)

    /// Whether the "Use without Wi-Fi" (direct connection) flow is available.
    var directConnectionEnabled: Bool = Features.directConnection

    /// Receives real readings so the app can update the widget, Live Activity
    /// and timer reminder. Nil (the default) means no-op. Only called for
    /// actual readings from a real cooker (polls and confirmed reads), never
    /// for demo mode, failed reads, or a mode that was requested but not
    /// confirmed.
    var statusObserver: (any CookerStatusObserving)?

    /// Builds a client for a verified endpoint. Injectable in tests so the
    /// Siri connection path can be exercised without a network.
    var makeClient: (CookerEndpoint) -> any CookerClient = { endpoint in
        HTTPCookerClient(host: endpoint.host, port: endpoint.port)
    }

    private var discovery: any CookerDiscovering = CookerDiscovery()
    private var client: (any CookerClient)?
    private var discoveryTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    /// The in-flight `client.set` call of the current heat command, if any.
    /// Off cancels this and re-sends Off after it has finished, so a heat request
    /// that was already on its way can never land after Off.
    private var inFlightSetTask: Task<Void, Error>?
    private var commandGeneration = 0
    private var discoveryGeneration = 0
    /// Bumped every time `client` is replaced, so a poll that captured the old
    /// client can recognise it is stale.
    private var clientIdentity = 0
    private var sceneIsActive = false
    private var didStart = false

    /// A cooker is "known" once one has been found (or demo mode is on); Off
    /// stays available while this is true even if the connection looks lost.
    var hasKnownCooker: Bool { isDemo || endpoint != nil }

    /// True while a home cooker is still remembered on this phone, even if it
    /// isn't currently reachable.
    var hasSavedCooker: Bool { discovery.savedEndpoint() != nil }

    /// True while the app is talking to a cooker on its own open setup network
    /// (not demo mode, and the endpoint is the cooker's fixed setup address).
    var isDirectConnection: Bool {
        !isDemo && endpoint?.host == WiFiSetupProtocol.setupHost
    }

    var isStale: Bool { phase == .unreachable && !isDemo }

    /// Whether starting a heat mode needs a confirmation dialog first.
    /// Required unless the current state is a fresh (not stale) heat reading.
    static func needsConfirmationBeforeHeat(state: CookerState?, isStale: Bool) -> Bool {
        if let state, !isStale, state.mode.isHeat { return false }
        return true
    }

    // MARK: - Lifecycle

    func start() {
        guard !didStart else { return }
        didStart = true
        // During unit tests the host app must not go scanning the network.
        if isRunningTests { return }
        // Siri may already have connected to the real cooker before the UI
        // appeared. Keep that connection: starting over would drop its command.
        if hasRealConnection {
            restartPollingIfNeeded()
            return
        }
        beginDiscovery(useSaved: true)
    }

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func rescan() {
        beginDiscovery(useSaved: false)
    }

    /// Re-scans from the unreachable main screen. Unlike `rescan`, this keeps the
    /// known cooker and its last known state visible (and Off usable) until a
    /// replacement is actually found.
    func searchAgain() {
        guard !isDemo else { return }
        discoveryGeneration += 1
        let generation = discoveryGeneration
        discoveryTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        isSearchingAgain = true
        searchAgainMessage = nil

        discoveryTask = Task {
            let found = await self.discovery.scan()
            guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
            if let found {
                self.discovery.save(found)
                self.applyDiscoveryResult(found)
            } else {
                self.isSearchingAgain = false
                self.searchAgainMessage = String(localized: "No cooker found.")
                self.restartPollingIfNeeded()
            }
        }
    }

    private func beginDiscovery(useSaved: Bool) {
        isDemo = false
        client = nil
        clientIdentity &+= 1
        endpoint = nil
        state = nil
        lastReadDate = nil
        pendingCommand = nil
        errorText = nil
        commandErrorText = nil
        isSearchingAgain = false
        searchAgainMessage = nil
        commandGeneration += 1
        discoveryGeneration += 1
        let generation = discoveryGeneration
        phase = .searching

        discoveryTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        inFlightSetTask = nil

        discoveryTask = Task {
            if useSaved, let saved = self.discovery.savedEndpoint() {
                let verified = await self.discovery.verify(saved)
                guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
                if let verified {
                    self.discovery.save(verified)
                    self.applyDiscoveryResult(verified)
                    return
                }
            }

            // On launch, if the saved home cooker didn't answer, the phone may
            // be on the cooker's own setup network. Try the fixed setup address
            // once (short timeout) before walking the surrounding /24.
            if useSaved, self.directConnectionEnabled {
                if let direct = await self.discovery.probeSetupHost() {
                    guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
                    self.applyDiscoveryResult(direct)
                    return
                }
            }

            guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
            let found = await self.discovery.scan()
            guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
            if let found {
                self.discovery.save(found)
                self.applyDiscoveryResult(found)
            } else {
                self.phase = .notFound
            }
        }
    }

    private func applyDiscoveryResult(_ found: CookerEndpoint) {
        adoptEndpoint(found, refresh: true)
    }

    /// Adopts a verified endpoint as the current cooker. Used by discovery and
    /// by the Siri path (which needs the same safety invariants but manages its
    /// own first read).
    private func adoptEndpoint(_ found: CookerEndpoint, refresh: Bool) {
        commandGeneration += 1
        endpoint = found
        isDemo = false
        client = makeClient(found)
        clientIdentity &+= 1
        phase = .connected
        state = nil
        lastReadDate = nil
        pendingCommand = nil
        errorText = nil
        commandErrorText = nil
        isSearchingAgain = false
        searchAgainMessage = nil
        if refresh {
            Task { await self.refresh() }
        }
        restartPollingIfNeeded()
    }

    func connectManual(address: String) async -> Bool {
        guard let (host, port) = CookerDiscovery.parseManualAddress(address) else {
            errorText = String(localized: "Enter a local IPv4 address such as 192.168.1.42.")
            return false
        }

        discoveryGeneration += 1
        let generation = discoveryGeneration
        discoveryTask?.cancel()
        discoveryTask = nil
        pollTask?.cancel()
        pollTask = nil
        inFlightSetTask = nil

        isDemo = false
        client = nil
        clientIdentity &+= 1
        endpoint = nil
        state = nil
        lastReadDate = nil
        pendingCommand = nil
        errorText = nil
        commandErrorText = nil
        isSearchingAgain = false
        searchAgainMessage = nil
        phase = .searching

        // No port typed: try every known control port.
        let ports = port.map { [$0] } ?? CookerDiscovery.ports
        for candidatePort in ports {
            let found = await discovery.probe(host: host, port: candidatePort)
            guard generation == discoveryGeneration, !Task.isCancelled else { return false }
            if let found {
                discovery.save(found)
                applyDiscoveryResult(found)
                return true
            }
        }

        guard generation == discoveryGeneration, !Task.isCancelled else { return false }
        errorText = String(localized: "No Belkin Crock-Pot answered at \(host).")
        phase = .notFound
        return false
    }

    /// Connects straight to a cooker on its own open setup network, with no
    /// home router. Uses the same generation and cancellation guards as
    /// `connectManual` so a late result is never applied after demo mode or a
    /// newer command. A direct endpoint is never persisted, so the saved home
    /// cooker is not overwritten.
    func connectDirect() async -> Bool {
        guard directConnectionEnabled else { return false }
        discoveryGeneration += 1
        let generation = discoveryGeneration
        discoveryTask?.cancel()
        discoveryTask = nil
        isSearchingAgain = false
        searchAgainMessage = nil
        errorText = nil
        // Keep a known cooker, its state and its Off button until the direct
        // one has actually answered.
        let hadCooker = endpoint != nil || isDemo
        if !hadCooker { phase = .searching }

        let host = WiFiSetupProtocol.setupHost
        for candidatePort in CookerDiscovery.ports {
            let found = await discovery.probe(host: host, port: candidatePort)
            guard generation == discoveryGeneration, !Task.isCancelled else { return false }
            if let found {
                pollTask?.cancel()
                pollTask = nil
                inFlightSetTask = nil
                applyDiscoveryResult(found)
                return true
            }
        }

        if !hadCooker { phase = .notFound }
        errorText = String(localized: "The cooker didn't answer. Check that this device is on the WeMo.SlowCooker network, then try again.")
        return false
    }

    /// Clears the remembered cooker and returns to the "not found" screen
    /// without touching the network: forgetting must never send anything to
    /// the cooker, and an immediate rescan would simply re-find (and re-save)
    /// the same cooker.
    func forgetCooker() {
        discovery.forget()

        discoveryGeneration += 1
        discoveryTask?.cancel()
        discoveryTask = nil
        pollTask?.cancel()
        pollTask = nil
        inFlightSetTask = nil
        commandGeneration += 1

        client = nil
        clientIdentity &+= 1
        endpoint = nil
        isDemo = false
        state = nil
        lastReadDate = nil
        pendingCommand = nil
        errorText = nil
        commandErrorText = nil
        isSearchingAgain = false
        searchAgainMessage = nil
        phase = .notFound
        statusObserver?.cookerForgotten()
    }

    func enterDemo() {
        discoveryGeneration += 1
        discoveryTask?.cancel()
        discoveryTask = nil
        pollTask?.cancel()
        pollTask = nil
        inFlightSetTask?.cancel()
        inFlightSetTask = nil
        commandGeneration += 1

        isDemo = true
        endpoint = nil
        client = DemoCookerClient()
        clientIdentity &+= 1
        phase = .connected
        state = nil
        lastReadDate = nil
        pendingCommand = nil
        errorText = nil
        commandErrorText = nil
        isSearchingAgain = false
        searchAgainMessage = nil

        Task { await self.refresh() }
        restartPollingIfNeeded()
    }

    func exitDemo() {
        pollTask?.cancel()
        pollTask = nil
        beginDiscovery(useSaved: true)
    }

    // MARK: - Scene activity & polling

    func setSceneActive(_ active: Bool) {
        sceneIsActive = active
        if active {
            restartPollingIfNeeded()
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func restartPollingIfNeeded() {
        guard sceneIsActive, client != nil else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollTick()
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    break
                }
            }
        }
    }

    private func pollTick() async {
        guard pendingCommand == nil else { return }
        await refresh()
    }

    // MARK: - Reading

    func refresh() async {
        guard pendingCommand == nil, let client else { return }
        let generation = commandGeneration
        let identity = clientIdentity
        do {
            let newState = try await client.state()
            // Discard a stale result: the command generation, the client, or the
            // pending-command state changed while the read was in flight.
            guard generation == commandGeneration, identity == clientIdentity, pendingCommand == nil else { return }
            state = newState
            lastReadDate = Date()
            if phase == .unreachable { phase = .connected }
            errorText = nil
            if !isDemo {
                reportCurrentReading()
            }
        } catch {
            guard generation == commandGeneration, identity == clientIdentity, pendingCommand == nil else { return }
            if !isDemo {
                errorText = String(localized: "Couldn't read from the cooker.")
                if phase == .connected { phase = .unreachable }
            }
        }
    }

    // MARK: - Commands

    func applyMode(_ mode: CookMode, timerMinutes: Int?) async {
        guard let client else { return }
        if mode == .off {
            await runOff(client: client)
        } else {
            await runHeat(client: client, mode: mode, timerMinutes: timerMinutes)
        }
    }

    func setOff() {
        Task { await applyMode(.off, timerMinutes: nil) }
    }

    func dismissCommandError() {
        commandErrorText = nil
    }

    private func runHeat(client: any CookerClient, mode: CookMode, timerMinutes: Int?) async {
        guard pendingCommand == nil else { return }
        commandGeneration += 1
        let generation = commandGeneration
        pendingCommand = mode
        errorText = nil
        commandErrorText = nil

        let time = CookerProtocol.timeForSet(
            mode: mode,
            timerMinutes: timerMinutes,
            lastReadMinutes: state?.minutesLeft
        )
        let setTask = Task { try await client.set(mode: mode, minutes: time) }
        inFlightSetTask = setTask

        // The result of the set is ignored: even a timeout or dropped connection
        // is ambiguous, so the cooker is always read back and only a matching
        // read is treated as success.
        _ = try? await setTask.value

        guard generation == commandGeneration else { return }
        inFlightSetTask = nil
        await confirm(client: client, mode: mode, requestedTimer: timerMinutes, generation: generation)
    }

    private func runOff(client: any CookerClient) async {
        commandGeneration += 1
        let generation = commandGeneration
        pendingCommand = .off
        errorText = nil
        commandErrorText = nil

        // Cancel a heat set that may still be in flight and send Off at once,
        // without waiting for that set to finish.
        // The task stays recorded until it has finished, so pressing Off again
        // in the meantime still gets its own re-send below.
        let supersededSetTask = inFlightSetTask
        supersededSetTask?.cancel()

        let time = CookerProtocol.timeForSet(
            mode: .off,
            timerMinutes: nil,
            lastReadMinutes: state?.minutesLeft
        )

        try? await client.set(mode: .off, minutes: time)

        // Once the superseded set has actually finished, send Off one more time
        // so it is the last thing the cooker heard (a heat command is never
        // re-sent; re-sending Off is allowed).
        if let supersededSetTask {
            _ = await supersededSetTask.result
            guard generation == commandGeneration else { return }
            inFlightSetTask = nil
            try? await client.set(mode: .off, minutes: time)
        }

        guard generation == commandGeneration else { return }
        await confirm(client: client, mode: .off, requestedTimer: nil, generation: generation)
    }

    /// Reads the cooker back after a set and only marks the command confirmed
    /// when a read actually reports the requested state. Any successful read is
    /// a real reading and is shown even when it does not match the request.
    private func confirm(
        client: any CookerClient,
        mode: CookMode,
        requestedTimer: Int?,
        generation: Int
    ) async {
        var anyRead = false
        var lastRead: CookerState?

        for attempt in 0..<3 {
            guard generation == commandGeneration else { return }
            do {
                let read = try await client.state()
                guard generation == commandGeneration else { return }
                anyRead = true
                lastRead = read
                state = read
                lastReadDate = Date()
                if phase == .unreachable { phase = .connected }
                if isConfirmed(read: read, mode: mode, requestedTimer: requestedTimer) {
                    errorText = nil
                    commandErrorText = nil
                    pendingCommand = nil
                    if !isDemo {
                        reportCurrentReading()
                    }
                    return
                }
            } catch {
                // A failed confirmation read may be retried; the set itself is never resent.
            }
            if attempt < 2 {
                do {
                    try await Task.sleep(for: readBackDelay)
                } catch {
                    return
                }
            }
        }

        guard generation == commandGeneration else { return }
        pendingCommand = nil

        if anyRead, let lastRead {
            // The reads succeeded but show something else: display that real
            // reading and say the change was not confirmed.
            if !isDemo { reportCurrentReading() }
            if lastRead.mode == mode, let requestedTimer, (1...1425).contains(requestedTimer) {
                commandErrorText = String(localized: "The cooker is on \(lastRead.mode.displayName), but the timer wasn't confirmed. Please check it.")
            } else {
                commandErrorText = String(localized: "The cooker didn't confirm the change. Please check the cooker itself.")
            }
        } else {
            // Every read failed: keep the old state and mark it "last known".
            if !isDemo { phase = .unreachable }
            commandErrorText = String(localized: "The cooker didn't confirm the change. Please check the cooker itself.")
        }
    }

    private func isConfirmed(read: CookerState, mode: CookMode, requestedTimer: Int?) -> Bool {
        guard read.mode == mode else { return false }
        if let requestedTimer, (1...1425).contains(requestedTimer) {
            guard let minutes = read.minutesLeft, ((requestedTimer - 2)...requestedTimer).contains(minutes) else {
                return false
            }
        }
        return true
    }

    // MARK: - Shared status & Siri

    private func currentStatus() -> CookerStatus? {
        guard let state, let lastReadDate else { return nil }
        let timerEnd = state.minutesLeft.map { lastReadDate.addingTimeInterval(Double($0) * 60) }
        return CookerStatus(
            mode: state.mode.rawValue,
            timerEnd: timerEnd,
            readDate: lastReadDate,
            cookerName: endpoint?.name ?? ""
        )
    }

    private func reportCurrentReading() {
        guard let status = currentStatus() else { return }
        statusObserver?.cookerDidRead(status)
    }

    enum SiriConnection: Equatable {
        case ready
        case noSavedCooker
        case unreachable
    }

    private var hasRealConnection: Bool { !isDemo && endpoint != nil && client != nil }

    /// The current state, but only if it was really read at or after `date` and
    /// no command is still waiting to be confirmed. Siri must never read out an
    /// older state as if it were current.
    func stateRead(since date: Date) -> CookerState? {
        guard !isDemo, pendingCommand == nil, let lastReadDate, lastReadDate >= date else { return nil }
        return state
    }

    /// Connects to the real cooker for a Siri/Shortcut request. It never scans the /24 and never
    /// disturbs an existing foreground connection: an already-connected real
    /// cooker is used as-is, while a background launch (or demo mode) verifies
    /// the saved cooker first. In demo mode this connects to the saved REAL
    /// cooker, never the demo cooker.
    func prepareForSiri() async -> SiriConnection {
        if hasRealConnection { return .ready }
        guard let saved = discovery.savedEndpoint() else { return .noSavedCooker }
        let verified = await discovery.verify(saved)
        // The app may have connected by itself while the cooker was answering.
        if hasRealConnection { return .ready }
        // Forgotten in the meantime: respect that.
        guard discovery.savedEndpoint() != nil else { return .noSavedCooker }
        guard let verified else { return .unreachable }

        // Stop any search still running, so its late result can't replace this
        // connection in the middle of a command.
        discoveryGeneration += 1
        discoveryTask?.cancel()
        discoveryTask = nil
        inFlightSetTask?.cancel()
        inFlightSetTask = nil
        discovery.save(verified)
        adoptEndpoint(verified, refresh: false)
        return .ready
    }

    // MARK: - Testing hook

    #if DEBUG
    func attachForTesting(_ client: any CookerClient, discovery: (any CookerDiscovering)? = nil) {
        self.client = client
        self.clientIdentity &+= 1
        if let discovery {
            self.discovery = discovery
        }
        self.endpoint = CookerEndpoint(host: "127.0.0.1", port: 49153, udn: "test", name: "Test cooker")
        self.isDemo = false
        self.phase = .connected
        self.state = nil
        self.lastReadDate = nil
        self.errorText = nil
        self.commandErrorText = nil
        self.pendingCommand = nil
    }
    #endif
}
