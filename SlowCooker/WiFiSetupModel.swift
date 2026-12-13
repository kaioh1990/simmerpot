import Foundation
import Observation

/// Drives the "Connect the cooker to Wi-Fi" screen.
///
/// The password lives only in the caller's text field and in the one request
/// that sends it. It is never saved, logged, or included in an error message.
/// Nothing here can change the cooker's heat: only Wi-Fi setup calls are made.
@MainActor
@Observable
final class WiFiSetupModel {
    enum Stage: Equatable {
        /// Explains how to put the cooker in setup mode and join its network.
        case instructions
        case looking
        case choosing([AccessPoint])
        case joining(AccessPoint)
        case joined(String)
    }

    private(set) var stage: Stage = .instructions
    private(set) var errorText: String?

    /// How long one connection attempt may take, and the gap between checks.
    var attemptTimeout: Duration = .seconds(25)
    var statusInterval: Duration = .seconds(1.5)

    private let findClient: @Sendable () async throws -> any WiFiSetupClient
    private var client: (any WiFiSetupClient)?
    private var networks: [AccessPoint] = []
    private var task: Task<Void, Never>?
    private var generation = 0

    init(findClient: @escaping @Sendable () async throws -> any WiFiSetupClient = WiFiSetupModel.defaultFind) {
        self.findClient = findClient
    }

    private static let defaultFind: @Sendable () async throws -> any WiFiSetupClient = {
        #if DEBUG
        // Lets the simulator use tools/fake_cooker.py on this Mac.
        if let host = ProcessInfo.processInfo.environment["SLOWCOOKER_SETUP_HOST"], host == "127.0.0.1" {
            return try await HTTPWiFiSetupClient.find(host: host)
        }
        #endif
        return try await HTTPWiFiSetupClient.find()
    }

    /// Finds the cooker on its own network and asks which networks it can see.
    func look() {
        let generation = restart()
        errorText = nil
        stage = .looking
        task = Task {
            do {
                let client = try await self.findClient()
                let found = try await client.networks()
                guard generation == self.generation else { return }
                self.client = client
                self.networks = found
                self.stage = .choosing(found)
                if found.isEmpty { self.errorText = String(localized: "The cooker didn't see any Wi-Fi networks. Move it closer to your router and refresh.") }
            } catch {
                guard generation == self.generation else { return }
                self.stage = .instructions
                self.errorText = String(localized: "The cooker didn't answer. Check that this iPhone is on the WeMo.SlowCooker network, then try again.")
            }
        }
    }

    /// Sends the network details to the cooker and waits until it has joined.
    func join(_ network: AccessPoint, password: String) {
        guard case .choosing = stage, let client else { return }
        guard network.isSupported else {
            errorText = String(localized: "The cooker can't join \(network.ssid). It needs a 2.4 GHz network that uses WPA2.")
            return
        }
        guard network.isOpen || WiFiSetupProtocol.isValidPassword(password) else {
            errorText = String(localized: "Wi-Fi passwords are 8 to 63 letters, numbers and symbols.")
            return
        }
        let generation = restart()
        errorText = nil
        stage = .joining(network)
        task = Task {
            let joined = await self.attempt(network, password: password, client: client)
            guard generation == self.generation else { return }
            if joined {
                self.stage = .joined(network.ssid)
            } else {
                self.stage = .choosing(self.networks)
                self.errorText = String(localized: "The cooker couldn't join \(network.ssid). Check the password and try again.")
            }
        }
    }

    func cancel() {
        _ = restart()
        client = nil
        networks = []
        errorText = nil
        stage = .instructions
    }

    private func restart() -> Int {
        generation += 1
        task?.cancel()
        task = nil
        return generation
    }

    /// Tries the two known password formats in turn (see `encryptPassword`).
    private func attempt(_ network: AccessPoint, password: String, client: any WiFiSetupClient) async -> Bool {
        var payloads = [""]
        if !network.isOpen {
            guard let device = try? await client.deviceInfo() else { return false }
            payloads = [true, false].compactMap {
                try? WiFiSetupProtocol.encryptPassword(password, device: device, appendLengths: $0)
            }
        }
        for payload in payloads {
            if Task.isCancelled { return false }
            // pywemo found these devices join far more reliably when asked twice.
            // A lost reply is fine: the status below says what really happened.
            try? await client.connect(network, encryptedPassword: payload)
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
            try? await client.connect(network, encryptedPassword: payload)

            let deadline = ContinuousClock.now + attemptTimeout
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: statusInterval)
                if Task.isCancelled { return false }
                let status = try? await client.networkStatus()
                if Task.isCancelled { return false }
                if status == "1" {
                    try? await client.closeSetup()
                    return true
                }
                if status == "2" { break }
            }
        }
        return false
    }
}
