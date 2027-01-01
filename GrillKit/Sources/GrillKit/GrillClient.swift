import Foundation

/// Talks to the grill's Wi-Fi module on the local network.
public struct GrillClient: Sendable {
    public let host: String
    private let session: URLSession

    public enum Failure: Error, LocalizedError {
        case badHost(String)
        case http(Int)
        case rejected(String)

        public var errorDescription: String? {
            switch self {
            case .badHost(let h): return "“\(h)” is not a usable grill address."
            case .http(let code): return "The grill answered with HTTP \(code)."
            case .rejected(let why): return "The grill refused the command: \(why)"
            }
        }
    }

    public init(host: String, timeout: TimeInterval = 4) {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.waitsForConnectivity = false
        // The module serves one request per connection and is slow to accept several at once.
        config.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: config)
    }

    private struct StateReply: Decodable {
        var sc_11: String
        var sc_12: String
    }

    private struct Rejection: Decodable {
        var error: Int?
        var message: String?
    }

    /// The current status, or nil when the module has no complete reading yet
    /// (as for a few seconds after a command).
    public func status() async throws -> GrillStatus? {
        try GrillClient.parseState(try await call("PB.GetState", body: nil))
    }

    /// The Wi-Fi module's own name, such as "LFS-0A1B2C3". It stays the same when the
    /// grill's address changes, which is how the relay recognises the grill again.
    public func moduleID() async throws -> String? {
        GrillClient.parseModuleID(try await call("Sys.GetInfo", body: nil))
    }

    /// Reads the module's name out of a `Sys.GetInfo` answer; nil when there is none.
    public static func parseModuleID(_ data: Data) -> String? {
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = fields["id"] as? String else { return nil }
        let cleaned = cleanedName(id)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Reads a `PB.GetState` answer. Throws when the data is not one, which is how
    /// a search tells a grill from everything else that answers on port 80.
    public static func parseState(_ data: Data) throws -> GrillStatus? {
        let reply = try JSONDecoder().decode(StateReply.self, from: data)
        return GrillStatus.decode(sc11: reply.sc_11, sc12: reply.sc_12)
    }

    public func send(_ command: GrillCommand) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["command": try command.hex()])
        let data = try await call("PB.SendMCUCommand", body: body)
        // Success is `null`; a refusal is `{"error": -1, "message": "…"}`.
        if let rejection = try? JSONDecoder().decode(Rejection.self, from: data), rejection.error != nil {
            throw Failure.rejected(rejection.message ?? "no reason given")
        }
    }

    private func call(_ method: String, body: Data?) async throws -> Data {
        guard let url = URL(string: "http://\(host)/rpc/\(method)") else { throw Failure.badHost(host) }
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.http(http.statusCode)
        }
        return data
    }
}
