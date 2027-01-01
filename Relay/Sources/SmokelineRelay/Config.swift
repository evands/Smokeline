import Foundation

/// The relay's settings, kept in `relay.json` in its data folder.
struct RelayConfig: Codable {
    struct APNs: Codable {
        /// Path of the `.p8` key from the Apple Developer site.
        var keyPath: String
        var keyID: String
        var teamID: String
        var bundleID: String
    }

    var grillHost: String
    /// The grill's Wi-Fi module name, learned from the grill. If the grill's address
    /// changes, the relay finds it again by this.
    var grillID: String?
    var grillName: String
    var port: Int
    /// The secret every API request must carry.
    var authToken: String
    /// The addresses a phone can reach this relay at, in the order to try them.
    var advertise: [String]
    var apns: APNs?

    /// `~/Library/Application Support/Smokeline`, or `$SMOKELINE_HOME`.
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["SMOKELINE_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Smokeline", isDirectory: true)
    }

    static var file: URL { directory.appendingPathComponent("relay.json") }

    enum SetupError: Error, CustomStringConvertible {
        case needsGrillAddress

        var description: String {
            "No settings yet. Start the relay first: smokeline-relay run"
        }
    }

    /// Reads the settings, or writes new ones with a fresh secret when there are none.
    static func loadOrCreate(grillHost: String?) throws -> RelayConfig {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: file) {
            var config = try JSONDecoder().decode(RelayConfig.self, from: data)
            if let grillHost, grillHost != config.grillHost {
                config.grillHost = grillHost
                // A new address given by hand may be a different grill.
                config.grillID = nil
                try config.save()
            }
            return config
        }
        guard let grillHost else { throw SetupError.needsGrillAddress }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var bytes = [UInt8](repeating: 0, count: 24)
        var rng = SystemRandomNumberGenerator()
        for i in bytes.indices { bytes[i] = rng.next() }
        let host = ProcessInfo.processInfo.hostName
        let local = host.hasSuffix(".local") ? host : "\(host.split(separator: ".").first ?? "localhost").local"
        let config = RelayConfig(
            grillHost: grillHost, grillName: "Smoker", port: 8787,
            authToken: bytes.map { String(format: "%02x", $0) }.joined(),
            advertise: ["http://\(local):8787"], apns: nil)
        try config.save()
        return config
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: RelayConfig.file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: RelayConfig.file.path)
    }

    /// The link that sets the app up, also shown as a QR code.
    var pairingLink: String {
        var parts = URLComponents()
        parts.scheme = "smokeline"
        parts.host = "pair"
        parts.queryItems = advertise.map { URLQueryItem(name: "url", value: $0) }
            + [URLQueryItem(name: "token", value: authToken)]
        return parts.string ?? ""
    }
}

func log(_ message: String) {
    let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                            formatOptions: [.withFullDate, .withFullTime, .withSpaceBetweenDateAndTime])
    print("\(stamp)  \(message)")
    fflush(stdout)
}
