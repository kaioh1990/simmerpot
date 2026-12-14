import Foundation

/// A thing the model can read a state from and send set commands to.
protocol CookerClient: Sendable {
    func state() async throws -> CookerState
    func set(mode: CookMode, minutes: Int) async throws
}

enum CookerClientError: Error, Equatable {
    case invalidURL
    case httpStatus(Int)
}

/// Talks to a real cooker over HTTP. Ephemeral session, 5 s timeout, no cache,
/// redirects refused, and no waiting for connectivity.
struct HTTPCookerClient: CookerClient {
    let host: String
    let port: Int

    private let session: URLSession

    init(host: String, port: Int) {
        self.host = host
        self.port = port
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        self.session = URLSession(
            configuration: configuration,
            delegate: RedirectRefusingDelegate(),
            delegateQueue: nil
        )
    }

    func state() async throws -> CookerState {
        let data = try await post(action: "GetCrockpotState", body: CookerProtocol.getStateRequest())
        return try CookerProtocol.parseState(data)
    }

    func set(mode: CookMode, minutes: Int) async throws {
        let body = CookerProtocol.setStateRequest(mode: mode, time: minutes)
        let data = try await post(action: "SetCrockpotState", body: body)
        try CookerProtocol.ensureSetResponse(data)
    }

    private func post(action: String, body: String) async throws -> Data {
        guard let url = URL(string: "http://\(host):\(port)/upnp/control/basicevent1") else {
            throw CookerClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body.data(using: .utf8)
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:Belkin:service:basicevent:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // Surface a SOAP fault body if there is one; otherwise a plain status.
            try CookerProtocol.ensureNoFault(data)
            throw CookerClientError.httpStatus(http.statusCode)
        }
        return data
    }
}

/// A URLSession delegate that refuses every HTTP redirect. The cooker lives on
/// a private address; a redirect would be suspicious and is treated as an error.
final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// An in-memory cooker used by demo mode. It counts down in real minutes and
/// never touches the network.
final class DemoCookerClient: CookerClient, @unchecked Sendable {
    private let lock = NSLock()
    private var mode: CookMode = .off
    private var timerEndsAt: Date?

    func state() async throws -> CookerState {
        lock.withLock {
            var remaining: Int?
            if mode != .off, let end = timerEndsAt {
                let minutes = Int(ceil(end.timeIntervalSinceNow / 60))
                if (1...1425).contains(minutes) {
                    remaining = minutes
                }
            }
            return CookerState(mode: mode, minutesLeft: remaining, cookedTime: 0)
        }
    }

    func set(mode: CookMode, minutes: Int) async throws {
        lock.withLock {
            if mode == .off {
                self.mode = .off
                timerEndsAt = nil
                return
            }

            self.mode = mode
            if (1...1425).contains(minutes) {
                timerEndsAt = Date().addingTimeInterval(Double(minutes) * 60)
            } else if minutes == 1500 {
                // 1500 sentinel: change the mode and leave a running timer alone.
                // Starting from Off there is no timer to keep, so none is set.
            } else {
                timerEndsAt = nil
            }
        }
    }
}
