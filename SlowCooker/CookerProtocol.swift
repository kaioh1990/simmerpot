import Foundation

/// A Crock-Pot cooking mode. Unknown raw values are surfaced as errors by the
/// parsers and are never silently mapped to `.off`.
enum CookMode: Int, CaseIterable, Sendable {
    case off = 0
    case idle = 1
    case warm = 50
    case low = 51
    case high = 52

    init?(rawValue: Int) {
        switch rawValue {
        case 0: self = .off
        case 1: self = .idle
        case 50: self = .warm
        case 51: self = .low
        case 52: self = .high
        default: return nil
        }
    }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .idle: return "Idle"
        case .warm: return "Warm"
        case .low: return "Low"
        case .high: return "High"
        }
    }

    var isHeat: Bool {
        self == .warm || self == .low || self == .high
    }
}

/// A confirmed snapshot of the cooker.
struct CookerState: Equatable, Sendable {
    let mode: CookMode
    /// Minutes left on the timer. `nil` when there is no timer (0), when the
    /// device reported the 1500 sentinel, or when the value is invalid.
    let minutesLeft: Int?
    /// Parsed but never displayed; the protocol's meaning for it is unknown.
    let cookedTime: Int?

    /// 0, 1500, negative and out-of-range values all mean "no usable timer".
    static func minutesLeft(fromTime time: Int) -> Int? {
        (1...1425).contains(time) ? time : nil
    }
}

enum CookerProtocolError: Error, Equatable, CustomStringConvertible {
    case malformedResponse
    case missingField(String)
    case unknownMode(Int)
    case invalidNumber(String)
    case soapFault(String)

    var description: String {
        switch self {
        case .malformedResponse:
            return "The cooker sent a response that couldn't be read."
        case .missingField(let field):
            return "The cooker's response is missing '\(field)'."
        case .unknownMode(let value):
            return "The cooker reported an unknown mode (\(value))."
        case .invalidNumber(let value):
            return "The cooker reported a number that couldn't be read (\(value))."
        case .soapFault(let message):
            return "The cooker reported an error: \(message)"
        }
    }
}

/// Pure helpers for building and parsing the Belkin Crock-Pot SOAP protocol.
enum CookerProtocol {
    static let serviceNamespace = "urn:Belkin:service:basicevent:1"
    static let soapEnvelopeNamespace = "http://schemas.xmlsoap.org/soap/envelope/"
    static let soapEncodingStyle = "http://schemas.xmlsoap.org/soap/encoding/"

    /// The maximum valid timer value in minutes (23 h 45 m).
    static let maxTimerMinutes = 1425

    // MARK: - Request building

    static func getStateRequest() -> String {
        envelope(body: #"<u:GetCrockpotState xmlns:u="urn:Belkin:service:basicevent:1"></u:GetCrockpotState>"#)
    }

    static func setStateRequest(mode: CookMode, time: Int) -> String {
        let body = "<u:SetCrockpotState xmlns:u=\"\(serviceNamespace)\">"
            + "<mode>\(mode.rawValue)</mode>"
            + "<time>\(time)</time>"
            + "</u:SetCrockpotState>"
        return envelope(body: body)
    }

    /// The `time` argument to send with Off. Per the protocol: 0 when the last
    /// read reported a live timer (1...1425), otherwise the 1500 sentinel.
    static func offTime(lastReadMinutes: Int?) -> Int {
        if let minutes = lastReadMinutes, (1...1425).contains(minutes) {
            return 0
        }
        return 1500
    }

    /// The `time` argument for a set command. Off uses the Off rule; heat modes
    /// use the chosen timer, or 1500 when no timer was chosen.
    static func timeForSet(mode: CookMode, timerMinutes: Int?, lastReadMinutes: Int?) -> Int {
        switch mode {
        case .off:
            return offTime(lastReadMinutes: lastReadMinutes)
        case .idle:
            return 1500
        case .warm, .low, .high:
            return timerMinutes ?? 1500
        }
    }

    private static func envelope(body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="\(soapEnvelopeNamespace)" s:encodingStyle="\(soapEncodingStyle)">
        <s:Body>
        \(body)
        </s:Body>
        </s:Envelope>
        """
    }

    // MARK: - Response parsing

    /// Parses a GetCrockpotState response. SOAP faults and missing fields are errors.
    static func parseState(_ data: Data) throws -> CookerState {
        let delegate = SOAPParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        let ok = parser.parse()

        if delegate.sawFault {
            throw CookerProtocolError.soapFault(delegate.faultText ?? "SOAP fault")
        }
        if !ok {
            throw CookerProtocolError.malformedResponse
        }
        guard let modeText = delegate.modeText else {
            throw CookerProtocolError.missingField("mode")
        }
        guard let timeText = delegate.timeText else {
            throw CookerProtocolError.missingField("time")
        }
        guard let rawMode = Int(modeText) else {
            throw CookerProtocolError.invalidNumber(modeText)
        }
        guard let mode = CookMode(rawValue: rawMode) else {
            throw CookerProtocolError.unknownMode(rawMode)
        }
        guard let time = Int(timeText) else {
            throw CookerProtocolError.invalidNumber(timeText)
        }

        let cookedTime = delegate.cookedTimeText.flatMap { Int($0) }
        return CookerState(
            mode: mode,
            minutesLeft: CookerState.minutesLeft(fromTime: time),
            cookedTime: cookedTime
        )
    }

    /// Throws if the body carries a SOAP fault. A fault element counts as a
    /// fault even when it has no `faultstring`.
    static func ensureNoFault(_ data: Data) throws {
        let delegate = SOAPParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        _ = parser.parse()
        if delegate.sawFault {
            throw CookerProtocolError.soapFault(delegate.faultText ?? "SOAP fault")
        }
    }

    /// Checks a SetCrockpotState response: it must not carry a SOAP fault and
    /// must actually contain a `SetCrockpotStateResponse` element. Anything else
    /// (for example a 200 body that is not the expected response) is an error so
    /// the caller treats the set as unconfirmed rather than successful.
    static func ensureSetResponse(_ data: Data) throws {
        let delegate = SOAPParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        _ = parser.parse()
        if delegate.sawFault {
            throw CookerProtocolError.soapFault(delegate.faultText ?? "SOAP fault")
        }
        guard delegate.sawSetCrockpotStateResponse else {
            throw CookerProtocolError.malformedResponse
        }
    }

    // MARK: - setup.xml

    struct SetupInfo: Equatable, Sendable {
        let friendlyName: String
        let udn: String
        let deviceType: String
    }

    static func parseSetup(_ data: Data) throws -> SetupInfo {
        let delegate = SetupParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        let ok = parser.parse()
        if !ok {
            throw CookerProtocolError.malformedResponse
        }
        guard let name = delegate.friendlyName, !name.isEmpty else {
            throw CookerProtocolError.missingField("friendlyName")
        }
        guard let udn = delegate.udn, !udn.isEmpty else {
            throw CookerProtocolError.missingField("UDN")
        }
        return SetupInfo(friendlyName: name, udn: udn, deviceType: delegate.deviceType ?? "")
    }

    /// A setup document is accepted only if it mentions Belkin and crockpot.
    static func mentionsCooker(_ xmlText: String) -> Bool {
        let lowered = xmlText.lowercased()
        return lowered.contains("belkin") && lowered.contains("crockpot")
    }
}

private final class SOAPParserDelegate: NSObject, XMLParserDelegate {
    var modeText: String?
    var timeText: String?
    var cookedTimeText: String?
    var faultText: String?
    var sawFault = false
    var sawSetCrockpotStateResponse = false

    private var buffer = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        buffer = ""
        if elementName == "Fault" { sawFault = true }
        if elementName == "SetCrockpotStateResponse" { sawSetCrockpotStateResponse = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "mode":
            if modeText == nil { modeText = text }
        case "time":
            if timeText == nil { timeText = text }
        case "cookedTime":
            if cookedTimeText == nil { cookedTimeText = text }
        case "faultstring":
            if faultText == nil { faultText = text }
        default:
            break
        }
        buffer = ""
    }
}

private final class SetupParserDelegate: NSObject, XMLParserDelegate {
    var friendlyName: String?
    var udn: String?
    var deviceType: String?

    private var buffer = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        buffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "friendlyName":
            if friendlyName == nil { friendlyName = text }
        case "UDN":
            if udn == nil { udn = text }
        case "deviceType":
            if deviceType == nil { deviceType = text }
        default:
            break
        }
        buffer = ""
    }
}
