import Foundation
import GrillKit

/// Calls the relay's API at one of its addresses.
struct RelayClient {
    let baseURL: URL
    let token: String

    enum Failure: LocalizedError {
        case http(Int, String?)

        var errorDescription: String? {
            switch self {
            case .http(401, _): return "The relay rejected this phone's secret. Pair again."
            case .http(_, let message?): return message
            case .http(let code, nil): return "The relay answered with HTTP \(code)."
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    func state() async throws -> RelayState {
        try JSONDecoder().decode(RelayState.self, from: try await call("GET", "state"))
    }

    func history(since: Int) async throws -> [HistoryPoint] {
        try JSONDecoder().decode([HistoryPoint].self, from: try await call("GET", "history?since=\(since)"))
    }

    func setConfig(_ config: CookConfig) async throws -> CookConfig {
        try JSONDecoder().decode(CookConfig.self, from: try await call("PUT", "config", body: config))
    }

    func command(_ command: GrillCommand) async throws {
        _ = try await call("POST", "command", body: command)
    }

    func register(_ registration: DeviceRegistration) async throws {
        _ = try await call("POST", "devices", body: registration)
    }

    func setPresets(_ presets: [TimerPreset]) async throws -> [TimerPreset] {
        try JSONDecoder().decode([TimerPreset].self, from: try await call("PUT", "timers/presets", body: presets))
    }

    func startTimer(_ start: TimerStart) async throws {
        _ = try await call("POST", "timers/start", body: start)
    }

    func stopTimer(id: String) async throws {
        _ = try await call("POST", "timers/stop", body: ["id": id])
    }

    func resetTimer(id: String) async throws {
        _ = try await call("POST", "timers/reset", body: ["id": id])
    }

    /// Returns how many phones Apple accepted the test notification for.
    func testAlert(level: AlertLevel) async throws -> Int {
        struct Reply: Decodable { var delivered: Int }
        let data = try await call("POST", "test-alert", body: ["level": level.rawValue])
        return try JSONDecoder().decode(Reply.self, from: data).delivered
    }

    /// Renames the grill on the relay. Returns the name as the relay kept it.
    func setGrillName(_ name: String) async throws -> String {
        struct Name: Codable { var name: String }
        return try JSONDecoder().decode(Name.self, from: try await call("PUT", "grill", body: Name(name: name))).name
    }

    // Pairing happens before this phone has the relay's secret, so these two calls carry none.

    static func requestPairing(at base: URL, deviceName: String) async throws -> Pairing.Ticket {
        let data = try await send("POST", URL(string: "pair/request", relativeTo: base),
                                  token: nil, body: try JSONEncoder().encode(Pairing.Request(deviceName: deviceName)))
        return try JSONDecoder().decode(Pairing.Ticket.self, from: data)
    }

    static func confirmPairing(at base: URL, id: String, code: String) async throws -> Pairing.Grant {
        let data = try await send("POST", URL(string: "pair/confirm", relativeTo: base),
                                  token: nil, body: try JSONEncoder().encode(Pairing.Confirmation(id: id, code: code)))
        return try JSONDecoder().decode(Pairing.Grant.self, from: data)
    }

    private struct Problem: Decodable {
        struct Detail: Decodable {
            var message: String?
        }

        var error: Detail
    }

    private func call(_ method: String, _ path: String, body: some Encodable) async throws -> Data {
        try await call(method, path, data: try JSONEncoder().encode(body))
    }

    private func call(_ method: String, _ path: String, data body: Data? = nil) async throws -> Data {
        try await RelayClient.send(method, URL(string: "v1/\(path)", relativeTo: baseURL), token: token, body: body)
    }

    private static func send(_ method: String, _ url: URL?, token: String?, body: Data?) async throws -> Data {
        guard let url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await RelayClient.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Failure.http(status, (try? JSONDecoder().decode(Problem.self, from: data))?.error.message)
        }
        return data
    }
}
