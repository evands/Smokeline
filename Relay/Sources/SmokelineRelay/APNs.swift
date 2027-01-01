import CryptoKit
import Foundation

/// Sends pushes to Apple with token-based authentication.
actor APNs {
    enum Outcome: Equatable {
        case delivered
        /// Apple no longer accepts this token; forget it.
        case tokenGone
        case failed(String)
    }

    let bundleID: String
    private let keyID: String
    private let teamID: String
    private let key: P256.Signing.PrivateKey
    private let session: URLSession
    private var cached: (token: String, issued: Date)?

    init(_ config: RelayConfig.APNs) throws {
        let path = (config.keyPath as NSString).expandingTildeInPath
        let pem = try String(contentsOfFile: path, encoding: .utf8)
        key = try P256.Signing.PrivateKey(pemRepresentation: pem)
        keyID = config.keyID
        teamID = config.teamID
        bundleID = config.bundleID
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 15
        session = URLSession(configuration: sessionConfig)
    }

    /// Apple rejects a provider token older than an hour and one refreshed
    /// more often than every 20 minutes, so reuse each for 45.
    private func providerToken() throws -> String {
        if let cached, Date().timeIntervalSince(cached.issued) < 45 * 60 { return cached.token }
        func part(_ object: [String: Any]) throws -> String {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).base64URL
        }
        let now = Date()
        let unsigned = try part(["alg": "ES256", "kid": keyID]) + "."
            + part(["iss": teamID, "iat": Int(now.timeIntervalSince1970)])
        let signature = try key.signature(for: Data(unsigned.utf8)).rawRepresentation.base64URL
        let token = unsigned + "." + signature
        cached = (token, now)
        return token
    }

    /// - Parameters:
    ///   - environment: "development" for a build run from Xcode, else production.
    ///   - liveActivity: true for a Live Activity push, false for a notification.
    func send(payload: [String: Any], to deviceToken: String, environment: String, liveActivity: Bool,
              priority: Int, collapseID: String? = nil) async -> Outcome {
        let host = environment == "development" ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(deviceToken)") else { return .tokenGone }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.setValue("bearer \(try providerToken())", forHTTPHeaderField: "authorization")
            request.setValue(liveActivity ? "liveactivity" : "alert", forHTTPHeaderField: "apns-push-type")
            request.setValue(liveActivity ? "\(bundleID).push-type.liveactivity" : bundleID,
                             forHTTPHeaderField: "apns-topic")
            request.setValue(String(priority), forHTTPHeaderField: "apns-priority")
            // Keep trying for an hour if the phone is unreachable; a stale reading after that helps no one.
            request.setValue(String(Int(Date().timeIntervalSince1970) + 3600), forHTTPHeaderField: "apns-expiration")
            if let collapseID { request.setValue(collapseID, forHTTPHeaderField: "apns-collapse-id") }

            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return .delivered }
            let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String ?? ""
            if status == 410 || reason == "BadDeviceToken" || reason == "Unregistered" || reason == "ExpiredToken" {
                return .tokenGone
            }
            if reason == "ExpiredProviderToken" { cached = nil }
            return .failed("HTTP \(status) \(reason)")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
