import Foundation

/// Pairing a phone without a link or QR code.
///
/// The relay advertises itself on the local network with Bonjour. The
/// advertisement carries no secret, because anything on the network can read
/// it. A phone that finds the relay asks to pair; the relay shows a short code
/// on its own screen; the phone sends the code back and only then receives the
/// relay's secret. Seeing the code proves the person is at the relay's computer.
public enum Pairing {
    /// The Bonjour service type the relay advertises and the app browses for.
    public static let serviceType = "_smokeline._tcp"
    /// TXT record keys in the advertisement.
    public static let nameKey = "name"
    public static let urlKey = "url"

    /// Sent by the phone to ask for a code to be shown.
    public struct Request: Codable, Sendable {
        public var deviceName: String
        public init(deviceName: String) { self.deviceName = deviceName }
    }

    /// The relay's answer to a request: which request this is, and how long the code lasts.
    public struct Ticket: Codable, Sendable, Equatable {
        public var id: String
        public var expiresIn: Int
        public init(id: String, expiresIn: Int) {
            self.id = id
            self.expiresIn = expiresIn
        }
    }

    /// Sent by the phone with the code the person read off the relay's screen.
    public struct Confirmation: Codable, Sendable {
        public var id: String
        public var code: String
        public init(id: String, code: String) {
            self.id = id
            self.code = code
        }
    }

    /// What the phone gets for the right code.
    public struct Grant: Codable, Sendable {
        public var token: String
        public var urls: [String]
        public init(token: String, urls: [String]) {
            self.token = token
            self.urls = urls
        }
    }

    /// A device name safe to show in a dialog and a log: no control characters, not too long.
    public static func displayName(_ raw: String) -> String {
        let cleaned = cleanedName(raw)
        return cleaned.isEmpty ? "A phone" : cleaned
    }

    /// "482 913", the way the code is shown to a person.
    public static func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

/// A name someone typed, made safe to show anywhere: one line, no control
/// characters, at most 40 characters. Empty when nothing usable is left.
public func cleanedName(_ raw: String) -> String {
    let kept = raw.unicodeScalars.filter {
        !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
    }
    let text = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    return String(text.prefix(40)).trimmingCharacters(in: .whitespaces)
}

/// Holds the one pairing request that may be open at a time, and judges codes.
public struct PairingDesk: Sendable {
    /// Seconds a code stays valid.
    public static let lifetime = 120
    /// Wrong codes allowed before the request is thrown away.
    public static let attempts = 5
    /// Seconds before a new request may replace an open one, so codes cannot be churned.
    public static let spacing = 10
    /// Wrong codes allowed within `wrongWindow` seconds before pairing is paused, so codes cannot be guessed in bulk.
    public static let wrongLimit = 10
    public static let wrongWindow = 3600

    public struct Open: Sendable, Equatable {
        public var id: String
        public var code: String
        public var deviceName: String
        public var created: Int
        public var attemptsLeft: Int
    }

    public enum Problem: Error, Equatable {
        /// Another request was opened a moment ago.
        case tooSoon(retryAfter: Int)
        /// No open request has this id, or it ran out of time.
        case expired
        /// The code is wrong and the request is still open.
        case wrongCode(attemptsLeft: Int)
        /// The code is wrong and that was the last try.
        case locked
        /// Too many wrong codes lately; no new requests for a while.
        case paused(retryAfter: Int)
    }

    public private(set) var open: Open?
    /// When recent wrong codes were given.
    private var wrong: [Int] = []

    public init() {}

    /// Opens a request, replacing any older one, and returns it with its code.
    public mutating func request(deviceName: String, now: Int, code: String? = nil) throws -> Open {
        wrong.removeAll { now - $0 >= PairingDesk.wrongWindow }
        if wrong.count >= PairingDesk.wrongLimit, let oldest = wrong.first {
            throw Problem.paused(retryAfter: oldest + PairingDesk.wrongWindow - now)
        }
        if let open, now - open.created < PairingDesk.spacing, now >= open.created {
            throw Problem.tooSoon(retryAfter: PairingDesk.spacing - (now - open.created))
        }
        let fresh = Open(
            id: UUID().uuidString,
            code: code ?? String(format: "%06d", Int.random(in: 0..<1_000_000)),
            deviceName: Pairing.displayName(deviceName),
            created: now,
            attemptsLeft: PairingDesk.attempts)
        open = fresh
        return fresh
    }

    /// Checks a code. Returns normally when it is right, which also closes the request.
    public mutating func confirm(id: String, code: String, now: Int) throws {
        guard let current = open, current.id == id else { throw Problem.expired }
        guard now - current.created <= PairingDesk.lifetime else {
            open = nil
            throw Problem.expired
        }
        let given = code.filter(\.isNumber)
        guard given == current.code else {
            wrong.append(now)
            let left = current.attemptsLeft - 1
            if left <= 0 {
                open = nil
                throw Problem.locked
            }
            open?.attemptsLeft = left
            throw Problem.wrongCode(attemptsLeft: left)
        }
        open = nil
    }

    /// Drops the open request once its time is up. Returns true when it did.
    public mutating func expire(now: Int) -> Bool {
        guard let current = open, now - current.created > PairingDesk.lifetime else { return false }
        open = nil
        return true
    }
}
