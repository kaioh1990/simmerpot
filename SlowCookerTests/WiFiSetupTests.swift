import XCTest
@testable import SlowCooker

final class WiFiSetupProtocolTests: XCTestCase {
    private let device = WiFiSetupProtocol.DeviceInfo(mac: "94103EA1B2C3", serial: "221445K0100000")

    /// Expected values come from `openssl enc -aes-128-cbc -md md5`.
    func testEncryptionMatchesOpenSSL() throws {
        XCTAssertEqual(try WiFiSetupProtocol.encryptPassword("correct horse battery", device: device, appendLengths: false), "VmGeKV/X+dQKwxKN9jk7bESZREEWK820TsfS47GwE6E=")
        XCTAssertEqual(try WiFiSetupProtocol.encryptPassword("abcdefgh", device: device, appendLengths: false), "cSfqZyIyGbUkY+OGzNJP1A==")
    }

    func testLengthSuffix() throws {
        let plain = try WiFiSetupProtocol.encryptPassword("abcdefgh", device: device, appendLengths: false)
        XCTAssertEqual(try WiFiSetupProtocol.encryptPassword("abcdefgh", device: device, appendLengths: true), plain + "1808")
    }

    func testPasswordRules() {
        XCTAssertFalse(WiFiSetupProtocol.isValidPassword("1234567"))
        XCTAssertTrue(WiFiSetupProtocol.isValidPassword("12345678"))
        XCTAssertTrue(WiFiSetupProtocol.isValidPassword(String(repeating: "a", count: 63)))
        XCTAssertFalse(WiFiSetupProtocol.isValidPassword(String(repeating: "a", count: 64)))
        XCTAssertFalse(WiFiSetupProtocol.isValidPassword("pässword1"))
    }

    func testAccessPointParsing() {
        let list = "Page:1/1/5$\nHome IOT|1|60|WPA2PSK/AES,\nOdd|Name|6|90|WPA1PSKWPA2PSK/TKIPAES,\nCafe|11|20|OPEN/NONE,\nNew|1|99|Unknown,\njunk\n"
        let found = WiFiSetupProtocol.parseAccessPoints(list)
        XCTAssertEqual(found.map(\.ssid), ["New", "Odd|Name", "Home IOT", "Cafe"])
        XCTAssertEqual(found.map(\.isSupported), [false, true, true, true])
        XCTAssertEqual(found[2].channel, "1")
        XCTAssertEqual(found[2].auth, "WPA2PSK")
        XCTAssertTrue(found[3].isOpen)
    }

    func testMetaInfoParsing() throws {
        XCTAssertEqual(
            try WiFiSetupProtocol.parseMetaInfo("94103EA1B2C3|221445K0100000|Plugin Device|WeMo_WW_2.00.2769.PVT|WeMo.SlowCooker.000|Crockpot"),
            device
        )
        XCTAssertThrowsError(try WiFiSetupProtocol.parseMetaInfo("nonsense"))
    }

    func testRequestEscapesNetworkName() {
        let network = AccessPoint(ssid: "Tom & <Jo>'s", channel: "1", signal: 1, auth: "WPA2PSK", encryption: "AES")
        let body = WiFiSetupProtocol.request(
            service: WiFiSetupProtocol.wifiService, action: "ConnectHomeNetwork",
            arguments: WiFiSetupProtocol.connectArguments(network, encryptedPassword: "x=="))
        XCTAssertTrue(body.contains("<ssid>Tom &amp; &lt;Jo&gt;&apos;s</ssid><auth>WPA2PSK</auth><password>x==</password><encrypt>AES</encrypt><channel>1</channel>"))
        XCTAssertEqual(try WiFiSetupProtocol.value(of: "ssid", in: Data(body.utf8)), "Tom & <Jo>'s")
    }

    func testFaultIsAnError() {
        let fault = CookerProtocol.envelope(body: "<s:Fault><faultstring>x</faultstring></s:Fault>")
        XCTAssertThrowsError(try WiFiSetupProtocol.value(of: "ApList", in: Data(fault.utf8)))
    }
}

/// A cooker in setup mode that only accepts one exact encrypted password.
private actor MockSetupClient: WiFiSetupClient {
    static let home = AccessPoint(ssid: "Home", channel: "1", signal: 80, auth: "WPA2PSK", encryption: "AES")
    let accepted: String?
    let loseReplies: Bool
    private(set) var sent: [String] = []
    private(set) var closed = false

    init(accepted: String?, loseReplies: Bool = false) {
        self.accepted = accepted
        self.loseReplies = loseReplies
    }

    func networks() async throws -> [AccessPoint] { [Self.home] }
    func deviceInfo() async throws -> WiFiSetupProtocol.DeviceInfo { .init(mac: "94103EA1B2C3", serial: "221445K0100000") }
    func connect(_ network: AccessPoint, encryptedPassword: String) async throws {
        sent.append(encryptedPassword)
        if loseReplies { throw WiFiSetupError.badResponse }
    }
    func networkStatus() async throws -> String { accepted != nil && sent.last == accepted ? "1" : "0" }
    func closeSetup() async throws { closed = true }
}

@MainActor
final class WiFiSetupModelTests: XCTestCase {
    private let device = WiFiSetupProtocol.DeviceInfo(mac: "94103EA1B2C3", serial: "221445K0100000")

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func choosingModel(_ client: MockSetupClient) async -> WiFiSetupModel {
        let model = WiFiSetupModel(findClient: { client })
        model.attemptTimeout = .milliseconds(60)
        model.statusInterval = .milliseconds(5)
        model.look()
        await waitUntil { if case .choosing = model.stage { true } else { false } }
        return model
    }

    func testJoinsWithLengthsFormat() async throws {
        let client = MockSetupClient(accepted: try WiFiSetupProtocol.encryptPassword("abcdefgh", device: device, appendLengths: true))
        let model = await choosingModel(client)
        model.join(MockSetupClient.home, password: "abcdefgh")
        await waitUntil { model.stage == .joined("Home") }
        XCTAssertEqual(model.stage, .joined("Home"))
        let closed = await client.closed
        XCTAssertTrue(closed)
    }

    func testFallsBackToOldAppFormatEvenIfRepliesAreLost() async throws {
        let client = MockSetupClient(
            accepted: try WiFiSetupProtocol.encryptPassword("abcdefgh", device: device, appendLengths: false), loseReplies: true)
        let model = await choosingModel(client)
        model.join(MockSetupClient.home, password: "abcdefgh")
        await waitUntil { model.stage == .joined("Home") }
        XCTAssertEqual(model.stage, .joined("Home"))
    }

    func testFailureReturnsToListWithoutLeakingPassword() async {
        let client = MockSetupClient(accepted: nil)
        let model = await choosingModel(client)
        model.join(MockSetupClient.home, password: "topsecret99")
        await waitUntil { model.errorText != nil }
        XCTAssertEqual(model.stage, .choosing([MockSetupClient.home]))
        XCTAssertFalse(model.errorText?.contains("topsecret99") ?? true)
        let closed = await client.closed
        XCTAssertFalse(closed)
    }

    func testBadPasswordIsNeverSent() async {
        let client = MockSetupClient(accepted: nil)
        let model = await choosingModel(client)
        model.join(MockSetupClient.home, password: "short")
        let sent = await client.sent
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNotNil(model.errorText)
    }

    func testNotOnCookerNetwork() async {
        let model = WiFiSetupModel(findClient: { throw WiFiSetupError.cookerNotReachable })
        model.look()
        await waitUntil { model.errorText != nil }
        XCTAssertEqual(model.stage, .instructions)
    }

    func testCancelWhileJoining() async throws {
        let client = MockSetupClient(accepted: nil)
        let model = await choosingModel(client)
        model.attemptTimeout = .seconds(5)
        model.join(MockSetupClient.home, password: "abcdefgh")
        model.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.stage, .instructions)
        XCTAssertNil(model.errorText)
    }
}
