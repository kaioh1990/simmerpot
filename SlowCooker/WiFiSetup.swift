import CommonCrypto
import CryptoKit
import Foundation

/// Wi-Fi network as listed by the cooker in setup mode.
struct AccessPoint: Equatable, Hashable, Identifiable, Sendable {
    let ssid: String
    let channel: String
    /// Signal strength as reported by the cooker (0...100), if it was a number.
    let signal: Int?
    let auth: String
    let encryption: String

    var id: String { "\(ssid)|\(channel)|\(auth)|\(encryption)" }
    var isOpen: Bool { encryption == "NONE" }
    /// False for networks this old device can't join, such as WPA3-only ones.
    var isSupported: Bool { ["NONE", "AES", "TKIPAES"].contains(encryption) }
}

enum WiFiSetupError: Error, Equatable {
    /// Nothing answered: the phone is probably not on the cooker's own network.
    case cookerNotReachable
    case badResponse
    case fault
    case unsupportedNetwork
    case invalidPassword
    case missingDeviceInfo
}

/// Pure helpers for the cooker's setup mode. See "Wi-Fi setup" in PROTOCOL.md.
enum WiFiSetupProtocol {
    /// Fixed address of the cooker on its own setup network.
    static let setupHost = "10.22.22.1"
    static let wifiService = "urn:Belkin:service:WiFiSetup:1"
    static let metaService = "urn:Belkin:service:metainfo:1"

    /// What the password encryption needs to know about the cooker.
    struct DeviceInfo: Equatable, Sendable {
        let mac: String
        let serial: String
    }

    static func controlPath(for service: String) -> String {
        service == metaService ? "/upnp/control/metainfo1" : "/upnp/control/WiFiSetup1"
    }

    // MARK: Requests

    static func request(service: String, action: String, arguments: [(String, String)] = []) -> String {
        let inner = arguments.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        return CookerProtocol.envelope(body: "<u:\(action) xmlns:u=\"\(service)\">\(inner)</u:\(action)>")
    }

    static func connectArguments(_ network: AccessPoint, encryptedPassword: String) -> [(String, String)] {
        [
            ("ssid", network.ssid),
            ("auth", network.isOpen ? "OPEN" : network.auth),
            ("password", encryptedPassword),
            ("encrypt", network.encryption),
            ("channel", network.channel),
        ]
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    // MARK: Responses

    /// Returns the text of `field`, or throws for faults and other replies.
    static func value(of field: String, in data: Data) throws -> String {
        let delegate = FieldParserDelegate(field: field)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        let ok = parser.parse()
        if delegate.sawFault { throw WiFiSetupError.fault }
        guard ok, let value = delegate.value else { throw WiFiSetupError.badResponse }
        return value
    }

    /// Lines look like `ssid|channel|signal|AUTH/ENCRYPTION,` after a page header.
    /// Parsed from the right, because a network name may itself contain "|".
    static func parseAccessPoints(_ text: String) -> [AccessPoint] {
        var result: [AccessPoint] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine
            if line.hasPrefix("Page:"), let end = line.firstIndex(of: "$") {
                line = String(line[line.index(after: end)...])
            }
            while let last = line.last, last == "," || last == " " { line.removeLast() }
            let columns = line.components(separatedBy: "|")
            guard columns.count >= 4 else { continue }
            let ssid = columns.dropLast(3).joined(separator: "|")
            guard !ssid.isEmpty else { continue }
            let security = columns[columns.count - 1].trimmingCharacters(in: .whitespaces)
            let parts = security.components(separatedBy: "/")
            let network = AccessPoint(
                ssid: ssid,
                channel: columns[columns.count - 3].trimmingCharacters(in: .whitespaces),
                signal: Int(columns[columns.count - 2].trimmingCharacters(in: .whitespaces)),
                auth: parts[0],
                encryption: parts.count == 2 ? parts[1] : "UNKNOWN"
            )
            if !result.contains(where: { $0.id == network.id }) { result.append(network) }
        }
        return result.sorted { ($0.signal ?? -1) > ($1.signal ?? -1) }
    }

    /// Meta info is `mac|serial|sku|firmware|...`.
    static func parseMetaInfo(_ text: String) throws -> DeviceInfo {
        let fields = text.components(separatedBy: "|")
        guard fields.count >= 4, fields[0].utf8.count == 12, !fields[1].isEmpty else {
            throw WiFiSetupError.missingDeviceInfo
        }
        return DeviceInfo(mac: fields[0], serial: fields[1])
    }

    // MARK: Password

    /// WPA passphrases are 8 to 63 printable ASCII characters.
    static func isValidPassword(_ password: String) -> Bool {
        let bytes = Array(password.utf8)
        return (8...63).contains(bytes.count) && bytes.allSatisfy { (32...126).contains($0) }
    }

    /// Encrypts the password the way the cooker expects: AES-128-CBC, key from
    /// one MD5 round over (device key + salt), Base64. The scheme is the
    /// cooker's and is weak: anything on the setup network can read the inputs.
    ///
    /// `appendLengths` adds the two hex length bytes. pywemo always sends them
    /// for this device type; the old Wemo app left them off for newer firmware.
    static func encryptPassword(_ password: String, device: DeviceInfo, appendLengths: Bool) throws -> String {
        guard isValidPassword(password) else { throw WiFiSetupError.invalidPassword }
        let keyData = Array((device.mac.prefix(6) + device.serial + device.mac.dropFirst(6)).utf8)
        guard keyData.count >= 16 else { throw WiFiSetupError.missingDeviceInfo }

        let key = Array(Insecure.MD5.hash(data: keyData + keyData.prefix(8)))
        let iv = Array(keyData.prefix(16))
        let plain = Array(password.utf8)
        var output = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128)
        var length = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
            key, key.count, iv, plain, plain.count, &output, output.count, &length
        )
        guard status == kCCSuccess else { throw WiFiSetupError.invalidPassword }
        let encoded = Data(output.prefix(length)).base64EncodedString()
        guard appendLengths else { return encoded }
        return encoded + String(format: "%02x%02x", encoded.utf8.count, plain.count)
    }
}

/// The calls the setup screen needs. Behind a protocol so tests can script it.
protocol WiFiSetupClient: Sendable {
    func networks() async throws -> [AccessPoint]
    func deviceInfo() async throws -> WiFiSetupProtocol.DeviceInfo
    func connect(_ network: AccessPoint, encryptedPassword: String) async throws
    /// "0" trying, "1" connected, "2" password too short, "3" nearly there.
    func networkStatus() async throws -> String
    func closeSetup() async throws
}

/// Talks to a cooker in setup mode over its own Wi-Fi network.
struct HTTPWiFiSetupClient: WiFiSetupClient {
    let host: String
    let port: Int
    private let session: URLSession

    private init(host: String, port: Int, session: URLSession) {
        self.host = host
        self.port = port
        self.session = session
    }

    /// Finds the cooker at its fixed setup address. Only a Belkin Crock-Pot is
    /// accepted, so the password can't be offered to some other device.
    static func find(host: String = WiFiSetupProtocol.setupHost) async throws -> HTTPWiFiSetupClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 30
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        // The cooker's network has no internet; never fall back to mobile data.
        configuration.allowsCellularAccess = false
        let session = URLSession(configuration: configuration, delegate: RedirectRefusingDelegate(), delegateQueue: nil)

        for port in CookerDiscovery.ports {
            try Task.checkCancellation()
            guard let url = URL(string: "http://\(host):\(port)/setup.xml") else { continue }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  CookerProtocol.mentionsCooker(String(decoding: data, as: UTF8.self))
            else { continue }
            return HTTPWiFiSetupClient(host: host, port: port, session: session)
        }
        try Task.checkCancellation()
        throw WiFiSetupError.cookerNotReachable
    }

    func networks() async throws -> [AccessPoint] {
        let data = try await post(WiFiSetupProtocol.wifiService, "GetApList")
        return WiFiSetupProtocol.parseAccessPoints(try WiFiSetupProtocol.value(of: "ApList", in: data))
    }

    func deviceInfo() async throws -> WiFiSetupProtocol.DeviceInfo {
        let data = try await post(WiFiSetupProtocol.metaService, "GetMetaInfo")
        return try WiFiSetupProtocol.parseMetaInfo(try WiFiSetupProtocol.value(of: "MetaInfo", in: data))
    }

    func connect(_ network: AccessPoint, encryptedPassword: String) async throws {
        let arguments = WiFiSetupProtocol.connectArguments(network, encryptedPassword: encryptedPassword)
        let data = try await post(WiFiSetupProtocol.wifiService, "ConnectHomeNetwork", arguments)
        _ = try WiFiSetupProtocol.value(of: "ConnectHomeNetworkResponse", in: data)
    }

    func networkStatus() async throws -> String {
        let data = try await post(WiFiSetupProtocol.wifiService, "GetNetworkStatus")
        return try WiFiSetupProtocol.value(of: "NetworkStatus", in: data)
    }

    func closeSetup() async throws {
        _ = try await post(WiFiSetupProtocol.wifiService, "CloseSetup")
    }

    private func post(_ service: String, _ action: String, _ arguments: [(String, String)] = []) async throws -> Data {
        guard let url = URL(string: "http://\(host):\(port)\(WiFiSetupProtocol.controlPath(for: service))") else {
            throw WiFiSetupError.badResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(WiFiSetupProtocol.request(service: service, action: action, arguments: arguments).utf8)
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WiFiSetupError.fault }
        return data
    }
}

private final class FieldParserDelegate: NSObject, XMLParserDelegate {
    let field: String
    var value: String?
    var sawFault = false
    private var buffer = ""

    init(field: String) { self.field = field }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        buffer = ""
        if elementName == "Fault" { sawFault = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) { buffer += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == field, value == nil { value = buffer.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
