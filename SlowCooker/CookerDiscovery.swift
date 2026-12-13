import Darwin
import Foundation
import Network

/// A remembered cooker: where it was found and how to recognise it again.
struct CookerEndpoint: Equatable, Sendable, Codable {
    var host: String
    var port: Int
    var udn: String
    var name: String
}

/// The slice of CookerDiscovery that CookerModel depends on. Kept behind this
/// protocol so tests can inject a scripted discovery.
protocol CookerDiscovering: Sendable {
    func savedEndpoint() -> CookerEndpoint?
    func save(_ endpoint: CookerEndpoint)
    func forget()
    func verify(_ endpoint: CookerEndpoint) async -> CookerEndpoint?
    func probe(host: String, port: Int) async -> CookerEndpoint?
    func probeSetupHost() async -> CookerEndpoint?
    func scan() async -> CookerEndpoint?
}

extension CookerDiscovering {
    /// Default: try each control port on the cooker's fixed setup address.
    /// Scripted discoveries in tests rely on this fallback.
    func probeSetupHost() async -> CookerEndpoint? {
        for port in CookerDiscovery.ports {
            if let endpoint = await probe(host: WiFiSetupProtocol.setupHost, port: port) {
                return endpoint
            }
        }
        return nil
    }

    func forget() {}
}

/// Finds a Crock-Pot on the local Wi-Fi without multicast/broadcast:
/// it walks the surrounding /24 and does a unicast TCP connect on the four
/// control ports, then reads setup.xml from any open port.
final class CookerDiscovery: CookerDiscovering, Sendable {
    static let ports = [49153, 49152, 49154, 49155]
    static let maxConcurrentConnections = 48

    private let savedEndpointKey = "SavedCookerEndpoint"

    // MARK: - Persistence

    func savedEndpoint() -> CookerEndpoint? {
        guard let data = UserDefaults.standard.data(forKey: savedEndpointKey) else { return nil }
        guard let endpoint = try? JSONDecoder().decode(CookerEndpoint.self, from: data) else { return nil }
        // A cooker on its own setup network is never the saved home cooker.
        if endpoint.host == WiFiSetupProtocol.setupHost { return nil }
        return endpoint
    }

    func save(_ endpoint: CookerEndpoint) {
        // Never persist a direct (setup-network) endpoint: it must not
        // overwrite the saved home cooker.
        if endpoint.host == WiFiSetupProtocol.setupHost { return }
        guard let data = try? JSONEncoder().encode(endpoint) else { return }
        UserDefaults.standard.set(data, forKey: savedEndpointKey)
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: savedEndpointKey)
    }

    // MARK: - Probing

    /// Confirms a remembered cooker is still at its host with the same UDN. The
    /// control port can change after a reboot, so the saved port is tried first
    /// and then every other known port on the same host. Returns the endpoint
    /// with the port that actually answered, so the caller can persist it.
    func verify(_ endpoint: CookerEndpoint) async -> CookerEndpoint? {
        var portsToTry = [endpoint.port]
        for port in Self.ports where port != endpoint.port {
            portsToTry.append(port)
        }
        for port in portsToTry {
            guard let info = await fetchSetup(host: endpoint.host, port: port) else { continue }
            guard info.udn == endpoint.udn else { continue }
            return CookerEndpoint(host: endpoint.host, port: port, udn: info.udn, name: info.friendlyName)
        }
        return nil
    }

    /// Probes a specific host and port, returning an endpoint only for a Belkin crockpot.
    func probe(host: String, port: Int) async -> CookerEndpoint? {
        guard let info = await fetchSetup(host: host, port: port) else { return nil }
        return CookerEndpoint(host: host, port: port, udn: info.udn, name: info.friendlyName)
    }

    /// Tries the cooker's fixed setup address with a short timeout, so a launch
    /// can check for a direct connection before spending time on a /24 scan.
    func probeSetupHost() async -> CookerEndpoint? {
        let host = WiFiSetupProtocol.setupHost
        for port in Self.ports {
            guard let info = await fetchSetup(host: host, port: port, timeout: 1.0) else { continue }
            return CookerEndpoint(host: host, port: port, udn: info.udn, name: info.friendlyName)
        }
        return nil
    }

    // MARK: - Scan

    func scan() async -> CookerEndpoint? {
        guard let subnet = Self.localSubnet() else { return nil }
        let hosts = Self.scanHosts(around: subnet.address)
        guard !hosts.isEmpty else { return nil }

        // Try the usual control port (49153) on every host before spending time
        // on the less common ports.
        var candidates: [(String, Int)] = []
        candidates.reserveCapacity(hosts.count * Self.ports.count)
        for host in hosts {
            candidates.append((host, Self.ports[0]))
        }
        for host in hosts {
            for port in Self.ports.dropFirst() {
                candidates.append((host, port))
            }
        }
        return await scanCandidates(candidates)
    }

    private func scanCandidates(_ candidates: [(String, Int)]) async -> CookerEndpoint? {
        let coordinator = ScanCoordinator(candidates: candidates)
        return await withTaskGroup(of: CookerEndpoint?.self) { group in
            let workerCount = min(Self.maxConcurrentConnections, candidates.count)
            for _ in 0..<workerCount {
                group.addTask {
                    while !Task.isCancelled {
                        guard let (host, port) = await coordinator.nextCandidate() else { return nil }
                        guard await self.isPortOpen(host: host, port: port) else { continue }
                        if let endpoint = await self.probe(host: host, port: port) {
                            await coordinator.recordFound(endpoint)
                            return endpoint
                        }
                    }
                    return nil
                }
            }

            for await result in group {
                if let endpoint = result {
                    group.cancelAll()
                    return endpoint
                }
            }
            return nil
        }
    }

    // MARK: - setup.xml

    private func fetchSetup(host: String, port: Int, timeout: TimeInterval = 2) async -> CookerProtocol.SetupInfo? {
        guard let url = URL(string: "http://\(host):\(port)/setup.xml") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 1
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let xml = String(data: data, encoding: .utf8) else { return nil }
            guard CookerProtocol.mentionsCooker(xml) else { return nil }
            guard let info = try? CookerProtocol.parseSetup(data) else { return nil }
            return info
        } catch {
            return nil
        }
    }

    // MARK: - TCP port check

    private func isPortOpen(host: String, port: Int) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "CookerDiscovery.portCheck.\(host).\(port)")
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let finished = FinishedFlag()

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if finished.claim() {
                        connection.cancel()
                        continuation.resume(returning: true)
                    }
                case .failed, .cancelled:
                    if finished.claim() {
                        connection.cancel()
                        continuation.resume(returning: false)
                    }
                default:
                    break
                }
            }

            queue.asyncAfter(deadline: .now() + 1.0) {
                if finished.claim() {
                    connection.cancel()
                    continuation.resume(returning: false)
                }
            }

            connection.start(queue: queue)
        }
    }

    // MARK: - Wi-Fi interface

    /// The IPv4 address and netmask of en0 (Wi-Fi), read with getifaddrs.
    static func localSubnet() -> (address: String, netmask: String)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }

        var result: (address: String, netmask: String)?
        var pointer = ifaddr
        while pointer != nil {
            guard let entry = pointer else { break }
            let entryData = entry.pointee
            let name = String(cString: entryData.ifa_name)

            if name == "en0",
               let address = entryData.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET) {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostBuffer)

                    var netmask = "255.255.255.0"
                    if let mask = entryData.ifa_netmask {
                        var maskBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(mask, socklen_t(mask.pointee.sa_len), &maskBuffer, socklen_t(maskBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                            netmask = String(cString: maskBuffer)
                        }
                    }
                    result = (ip, netmask)
                    break
                }
            }
            pointer = entryData.ifa_next
        }
        return result
    }

    /// The 253 other hosts of the /24 containing `address` (everything except
    /// .0, .255 and the address itself). The surrounding netmask is deliberately
    /// ignored: the scan always walks the last octet. Returns an empty array
    /// when the address is not an allowed local IPv4 address.
    static func scanHosts(around address: String) -> [String] {
        guard isAllowedLocalIPv4(address) else { return [] }
        let parts = address.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let ownLastOctet = UInt8(parts[3]) else { return [] }
        let base = "\(parts[0]).\(parts[1]).\(parts[2])"

        var hosts: [String] = []
        hosts.reserveCapacity(253)
        for last in 1...254 {
            if last == Int(ownLastOctet) { continue }
            hosts.append("\(base).\(last)")
        }
        return hosts
    }

    // MARK: - Manual address entry

    /// Parses "ip" or "ip:port". Only private, loopback and link-local IPv4 are
    /// accepted. `port` is nil when no port was typed.
    static func parseManualAddress(_ input: String) -> (host: String, port: Int?)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let hostPart: String
        let portPart: String?
        if let colon = trimmed.lastIndex(of: ":") {
            hostPart = String(trimmed[..<colon])
            portPart = String(trimmed[trimmed.index(after: colon)...])
        } else {
            hostPart = trimmed
            portPart = nil
        }

        guard isAllowedLocalIPv4(hostPart) else { return nil }

        var port: Int?
        if let portPart, !portPart.isEmpty {
            guard let parsed = Int(portPart), (1...65535).contains(parsed) else { return nil }
            port = parsed
        }
        return (hostPart, port)
    }

    static func isAllowedLocalIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }

        let a = octets[0]
        let b = octets[1]

        if a == 127 { return true }                        // loopback
        if a == 10 { return true }                         // private
        if a == 172, (16...31).contains(b) { return true } // private
        if a == 192, b == 168 { return true }              // private
        if a == 169, b == 254 { return true }              // link-local
        return false
    }
}

/// Thread-safe one-shot flag used to resume a port-check continuation exactly once.
private final class FinishedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isFinished = false

    /// Returns true only for the first caller.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        isFinished = true
        return true
    }
}

private actor ScanCoordinator {
    private let candidates: [(String, Int)]
    private var index = 0
    private var found: CookerEndpoint?

    init(candidates: [(String, Int)]) {
        self.candidates = candidates
    }

    func nextCandidate() -> (String, Int)? {
        if found != nil { return nil }
        guard index < candidates.count else { return nil }
        defer { index += 1 }
        return candidates[index]
    }

    func recordFound(_ endpoint: CookerEndpoint) {
        if found == nil {
            found = endpoint
        }
    }
}
