import XCTest
@testable import SlowCooker

final class CookerProtocolTests: XCTestCase {

    // MARK: - Request XML

    func testGetStateRequestXML() {
        let xml = CookerProtocol.getStateRequest()
        XCTAssertTrue(xml.contains("GetCrockpotState"))
        XCTAssertTrue(xml.contains("urn:Belkin:service:basicevent:1"))
        XCTAssertTrue(xml.contains("http://schemas.xmlsoap.org/soap/envelope/"))
        XCTAssertTrue(xml.contains("<s:Envelope"))
        XCTAssertTrue(xml.contains("<s:Body>"))
    }

    func testSetStateRequestXML() {
        let xml = CookerProtocol.setStateRequest(mode: .low, time: 1500)
        XCTAssertTrue(xml.contains("SetCrockpotState"))
        XCTAssertTrue(xml.contains("<mode>51</mode>"))
        XCTAssertTrue(xml.contains("<time>1500</time>"))
    }

    func testSetStateRequestXMLForTimer() {
        let xml = CookerProtocol.setStateRequest(mode: .high, time: 90)
        XCTAssertTrue(xml.contains("<mode>52</mode>"))
        XCTAssertTrue(xml.contains("<time>90</time>"))
    }

    // MARK: - Off time rule

    func testOffTimeRule() {
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: 90), 0)
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: 1), 0)
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: 1425), 0)
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: nil), 1500)
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: 0), 1500)
        XCTAssertEqual(CookerProtocol.offTime(lastReadMinutes: 1500), 1500)
    }

    func testTimeForSet() {
        XCTAssertEqual(CookerProtocol.timeForSet(mode: .warm, timerMinutes: nil, lastReadMinutes: nil), 1500)
        XCTAssertEqual(CookerProtocol.timeForSet(mode: .low, timerMinutes: 90, lastReadMinutes: nil), 90)
        XCTAssertEqual(CookerProtocol.timeForSet(mode: .off, timerMinutes: nil, lastReadMinutes: 90), 0)
        XCTAssertEqual(CookerProtocol.timeForSet(mode: .off, timerMinutes: nil, lastReadMinutes: nil), 1500)
    }

    // MARK: - State parsing

    private func stateXML(mode: Int, time: Int, cookedTime: Int = 0) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body>
        <u:GetCrockpotStateResponse xmlns:u="urn:Belkin:service:basicevent:1">
        <mode>\(mode)</mode>
        <time>\(time)</time>
        <cookedTime>\(cookedTime)</cookedTime>
        </u:GetCrockpotStateResponse>
        </s:Body>
        </s:Envelope>
        """
    }

    func testParseStateWithTimer() throws {
        let state = try CookerProtocol.parseState(Data(stateXML(mode: 50, time: 90, cookedTime: 12345).utf8))
        XCTAssertEqual(state.mode, .warm)
        XCTAssertEqual(state.minutesLeft, 90)
        XCTAssertEqual(state.cookedTime, 12345)
    }

    func testParseState1500IsNilTimer() throws {
        let state = try CookerProtocol.parseState(Data(stateXML(mode: 51, time: 1500).utf8))
        XCTAssertEqual(state.mode, .low)
        XCTAssertNil(state.minutesLeft)
    }

    func testParseStateZeroNegativeAndOutOfRangeAreNilTimer() throws {
        XCTAssertNil(try CookerProtocol.parseState(Data(stateXML(mode: 0, time: 0).utf8)).minutesLeft)
        XCTAssertNil(try CookerProtocol.parseState(Data(stateXML(mode: 0, time: -5).utf8)).minutesLeft)
        XCTAssertNil(try CookerProtocol.parseState(Data(stateXML(mode: 0, time: 1501).utf8)).minutesLeft)
        XCTAssertNil(try CookerProtocol.parseState(Data(stateXML(mode: 0, time: 999999).utf8)).minutesLeft)
    }

    func testParseState65535IsNilTimer() throws {
        let state = try CookerProtocol.parseState(Data(stateXML(mode: 50, time: 65535).utf8))
        XCTAssertEqual(state.mode, .warm)
        XCTAssertNil(state.minutesLeft)
    }

    func testParseStateOff() throws {
        let state = try CookerProtocol.parseState(Data(stateXML(mode: 0, time: 0).utf8))
        XCTAssertEqual(state.mode, .off)
        XCTAssertNil(state.minutesLeft)
    }

    func testParseStateIdle() throws {
        let state = try CookerProtocol.parseState(Data(stateXML(mode: 1, time: 1500).utf8))
        XCTAssertEqual(state.mode, .idle)
        XCTAssertNil(state.minutesLeft)
    }

    func testParseStateUnknownModeThrows() {
        XCTAssertThrowsError(try CookerProtocol.parseState(Data(stateXML(mode: 99, time: 0).utf8))) { error in
            guard let protocolError = error as? CookerProtocolError else {
                return XCTFail("Expected CookerProtocolError, got \(error)")
            }
            guard case .unknownMode(let value) = protocolError, value == 99 else {
                return XCTFail("Expected unknownMode(99), got \(protocolError)")
            }
        }
    }

    func testParseStateSoapFaultThrows() {
        let fault = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
        <s:Body>
        <s:Fault>
        <faultcode>s:Client</faultcode>
        <faultstring>UPnPError</faultstring>
        </s:Fault>
        </s:Body>
        </s:Envelope>
        """
        XCTAssertThrowsError(try CookerProtocol.parseState(Data(fault.utf8))) { error in
            guard let protocolError = error as? CookerProtocolError else {
                return XCTFail("Expected CookerProtocolError, got \(error)")
            }
            guard case .soapFault(let message) = protocolError, message.contains("UPnPError") else {
                return XCTFail("Expected soapFault, got \(protocolError)")
            }
        }
    }

    func testParseStateFaultWithoutFaultStringThrows() {
        let fault = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <s:Fault><faultcode>s:Client</faultcode></s:Fault>
        </s:Body></s:Envelope>
        """
        XCTAssertThrowsError(try CookerProtocol.parseState(Data(fault.utf8))) { error in
            guard let protocolError = error as? CookerProtocolError, case .soapFault = protocolError else {
                return XCTFail("Expected soapFault, got \(error)")
            }
        }
    }

    // MARK: - Set response validation

    func testEnsureSetResponseAcceptsSetResponse() throws {
        let xml = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <u:SetCrockpotStateResponse xmlns:u="urn:Belkin:service:basicevent:1"></u:SetCrockpotStateResponse>
        </s:Body></s:Envelope>
        """
        XCTAssertNoThrow(try CookerProtocol.ensureSetResponse(Data(xml.utf8)))
    }

    func testEnsureSetResponseRejectsNonSetResponse() {
        // A 200 body that is a state response, not a set response.
        XCTAssertThrowsError(try CookerProtocol.ensureSetResponse(Data(stateXML(mode: 0, time: 0).utf8)))
    }

    func testEnsureSetResponseRejectsFaultWithoutFaultString() {
        let fault = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <s:Fault><faultcode>s:Client</faultcode></s:Fault>
        </s:Body></s:Envelope>
        """
        XCTAssertThrowsError(try CookerProtocol.ensureSetResponse(Data(fault.utf8))) { error in
            guard let protocolError = error as? CookerProtocolError, case .soapFault = protocolError else {
                return XCTFail("Expected soapFault, got \(error)")
            }
        }
    }

    func testParseStateMissingFieldThrows() {
        let xml = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <u:GetCrockpotStateResponse xmlns:u="urn:Belkin:service:basicevent:1">
        <mode>0</mode>
        </u:GetCrockpotStateResponse>
        </s:Body></s:Envelope>
        """
        XCTAssertThrowsError(try CookerProtocol.parseState(Data(xml.utf8))) { error in
            guard let protocolError = error as? CookerProtocolError else {
                return XCTFail("Expected CookerProtocolError, got \(error)")
            }
            guard case .missingField(let field) = protocolError, field == "time" else {
                return XCTFail("Expected missingField(time), got \(protocolError)")
            }
        }
    }

    // MARK: - setup.xml

    func testParseSetup() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root xmlns="urn:Belkin:device-1-0">
        <device>
        <deviceType>urn:Belkin:device:crockpot:1</deviceType>
        <friendlyName>Crock-Pot</friendlyName>
        <manufacturer>Belkin International Inc.</manufacturer>
        <UDN>uuid:Crockpot-1_0-000000000001</UDN>
        </device>
        </root>
        """
        let info = try CookerProtocol.parseSetup(Data(xml.utf8))
        XCTAssertEqual(info.friendlyName, "Crock-Pot")
        XCTAssertEqual(info.udn, "uuid:Crockpot-1_0-000000000001")
        XCTAssertEqual(info.deviceType, "urn:Belkin:device:crockpot:1")
    }

    func testMentionsCooker() {
        XCTAssertTrue(CookerProtocol.mentionsCooker("Belkin crockpot device"))
        XCTAssertTrue(CookerProtocol.mentionsCooker("BELKIN CROCKPOT"))
        XCTAssertFalse(CookerProtocol.mentionsCooker("Belkin switch"))
        XCTAssertFalse(CookerProtocol.mentionsCooker("a crockpot from another brand"))
    }

    // MARK: - Address validation

    func testAddressValidationAcceptsLocalAddresses() {
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("192.168.1.42"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("10.0.0.5"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("172.16.3.4"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("172.31.255.255"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("169.254.1.1"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("127.0.0.1"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("127.0.0.1:49153"))
        XCTAssertNotNil(CookerDiscovery.parseManualAddress("192.168.1.42:49154"))
    }

    func testAddressValidationRejectsPublicAddresses() {
        XCTAssertNil(CookerDiscovery.parseManualAddress("8.8.8.8"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("1.1.1.1:49153"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("172.32.0.1"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("11.0.0.1"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("255.255.255.255"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("0.0.0.0"))
    }

    func testAddressValidationRejectsMalformed() {
        XCTAssertNil(CookerDiscovery.parseManualAddress("not-an-ip"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("192.168.1"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("192.168.1.42:99999"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("192.168.1.42:0"))
        XCTAssertNil(CookerDiscovery.parseManualAddress("2001:db8::1"))
        XCTAssertNil(CookerDiscovery.parseManualAddress(""))
    }

    func testManualAddressDefaultPortIsNil() throws {
        let result = try XCTUnwrap(CookerDiscovery.parseManualAddress("192.168.1.42"))
        XCTAssertEqual(result.host, "192.168.1.42")
        XCTAssertNil(result.port)
    }

    func testManualAddressExplicitPort() throws {
        let result = try XCTUnwrap(CookerDiscovery.parseManualAddress("192.168.1.42:49154"))
        XCTAssertEqual(result.host, "192.168.1.42")
        XCTAssertEqual(result.port, Optional(49154))
    }

    func testScanHostsAroundAddress() {
        let hosts = CookerDiscovery.scanHosts(around: "192.168.1.42")
        XCTAssertEqual(hosts.count, 253)
        XCTAssertFalse(hosts.contains("192.168.1.42"), "must not include the phone itself")
        XCTAssertFalse(hosts.contains("192.168.1.0"))
        XCTAssertFalse(hosts.contains("192.168.1.255"))
        XCTAssertTrue(hosts.contains("192.168.1.1"))
        XCTAssertTrue(hosts.contains("192.168.1.254"))
        XCTAssertTrue(hosts.contains("192.168.1.41"))
        XCTAssertTrue(hosts.contains("192.168.1.43"))
        XCTAssertEqual(Set(hosts).count, 253, "no duplicates")
    }

    func testScanHostsAroundLastOctetOne() {
        let hosts = CookerDiscovery.scanHosts(around: "10.0.0.1")
        XCTAssertEqual(hosts.count, 253)
        XCTAssertFalse(hosts.contains("10.0.0.1"))
        XCTAssertTrue(hosts.contains("10.0.0.2"))
        XCTAssertTrue(hosts.contains("10.0.0.254"))
    }

    func testScanHostsAroundNotAllowedAddressIsEmpty() {
        XCTAssertEqual(CookerDiscovery.scanHosts(around: "8.8.8.8"), [])
        XCTAssertEqual(CookerDiscovery.scanHosts(around: "not-an-ip"), [])
        XCTAssertEqual(CookerDiscovery.scanHosts(around: "192.168.1"), [])
    }
}
