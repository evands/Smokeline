import Foundation

// Wire protocol of the Dansons "LFS" control board (Louisiana Grills Founders
// Series), as spoken by the grill's ESP32 Wi-Fi module over its local HTTP RPC.
//
// The module relays frames from the grill's controller. A frame is
// FE <command> <payload…> FF. `PB.GetState` returns the last two status frames
// as hex text: `sc_11` (command 0x0B, state and flags) and `sc_12` (command
// 0x0C, temperatures). A temperature is three bytes holding one decimal digit
// each, always in °F; 960 means the probe is not plugged in.

/// One frame as the grill reports it.
public struct GrillFrame: Equatable, Sendable {
    public let bytes: [UInt8]

    public var command: UInt8 { bytes[1] }

    /// Parses hex text such as `FE0C…FF`. Returns nil unless it is a whole frame.
    public init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count >= 6, chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = GrillFrame.nibble(chars[i]), let lo = GrillFrame.nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        guard out.first == 0xFE, out.last == 0xFF else { return nil }
        bytes = out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    /// The three-digit temperature that starts at `index`, in °F.
    /// Nil when the probe is unplugged (960) or the bytes are not digits.
    public func temperature(at index: Int) -> Int? {
        guard index + 2 < bytes.count - 1 else { return nil }
        let d = bytes[index...index + 2]
        guard d.allSatisfy({ $0 <= 9 }) else { return nil }
        let value = d.reduce(0) { $0 * 10 + Int($1) }
        return value == 960 ? nil : value
    }

    public func flag(at index: Int) -> Bool {
        index < bytes.count - 1 && bytes[index] == 1
    }
}

/// A fault the controller reports. Positions follow the vendor's table for the
/// LFS board; in normal running every one of them reads 0.
public enum GrillFault: String, Codable, CaseIterable, Sendable, Comparable {
    case err1, err2, err3, highTemp, fan, igniter, auger, noPellets, erL

    /// Byte position in the `sc_11` frame.
    var position: Int {
        switch self {
        case .err1: return 22
        case .err2: return 23
        case .err3: return 24
        case .highTemp: return 25
        case .fan: return 26
        case .igniter: return 27
        case .auger: return 28
        case .noPellets: return 29
        case .erL: return 30
        }
    }

    public var title: String {
        switch self {
        case .err1: return "Error 1"
        case .err2: return "Error 2"
        case .err3: return "Error 3"
        case .highTemp: return "Over-temperature"
        case .fan: return "Fan fault"
        case .igniter: return "Igniter fault"
        case .auger: return "Auger fault"
        case .noPellets: return "Out of pellets"
        case .erL: return "Low-temperature (ErL)"
        }
    }

    public static func < (a: GrillFault, b: GrillFault) -> Bool { a.position < b.position }
}

/// What the grill reports at one moment. Temperatures are °F.
public struct GrillStatus: Codable, Equatable, Sendable {
    public static let probeCount = 4

    public var isOn: Bool
    public var pitTemp: Int?
    public var setTemp: Int?
    /// Always `probeCount` entries; nil where no probe is plugged in.
    public var probes: [Int?]
    public var faults: [GrillFault]
    public var fan: Bool
    public var igniter: Bool
    public var auger: Bool
    public var prime: Bool
    /// The unit the grill's own display is set to.
    public var displaysFahrenheit: Bool

    public init(
        isOn: Bool, pitTemp: Int?, setTemp: Int?, probes: [Int?], faults: [GrillFault] = [],
        fan: Bool = false, igniter: Bool = false, auger: Bool = false,
        prime: Bool = false, displaysFahrenheit: Bool = true
    ) {
        self.isOn = isOn
        self.pitTemp = pitTemp
        self.setTemp = setTemp
        self.probes = probes
        self.faults = faults
        self.fan = fan
        self.igniter = igniter
        self.auger = auger
        self.prime = prime
        self.displaysFahrenheit = displaysFahrenheit
    }

    /// Decodes the pair of frames `PB.GetState` returns.
    ///
    /// The state frame is required. The module blanks both frames for a moment
    /// after it forwards a command, and a reading without the power flag would
    /// be wrong, so this returns nil then. The temperature frame adds the
    /// setpoint, which the state frame does not carry.
    public static func decode(sc11: String, sc12: String) -> GrillStatus? {
        guard let state = GrillFrame(hex: sc11), state.command == 0x0B, state.bytes.count >= 38 else { return nil }
        let temps = GrillFrame(hex: sc12).flatMap { $0.command == 0x0C && $0.bytes.count >= 25 ? $0 : nil }
        let source = temps ?? state
        return GrillStatus(
            isOn: state.flag(at: 21),
            pitTemp: temps?.temperature(at: 20) ?? state.temperature(at: 17),
            setTemp: temps?.temperature(at: 17),
            probes: [5, 8, 11, 14].map { source.temperature(at: $0) },
            faults: GrillFault.allCases.filter { state.flag(at: $0.position) },
            fan: state.flag(at: 31),
            igniter: state.flag(at: 32),
            auger: state.flag(at: 33),
            // Byte 34 is left unread. The vendor's script calls it "light", but this
            // grill has none, and it read 1 throughout a cook: the fan or an unused field.
            prime: state.flag(at: 35),
            displaysFahrenheit: temps?.flag(at: 23) ?? true
        )
    }
}

/// A command for the grill's controller. There is no "turn on": the board
/// accepts a remote shutdown only.
public enum GrillCommand: Equatable, Sendable {
    case setTemperature(Int)
    case prime(Bool)
    case powerOff

    public static let temperatureRange = 180...600
    public static let temperatureStep = 5

    public enum Invalid: Error, Equatable, LocalizedError {
        case temperature(Int)
        public var errorDescription: String? {
            switch self {
            case .temperature(let t):
                return "\(t)° is not a setting this grill accepts (180–600° in steps of 5)."
            }
        }
    }

    /// The frame to send, as hex text. Throws for a setpoint the grill's dial does not have.
    public func hex() throws -> String {
        switch self {
        case .setTemperature(let t):
            guard GrillCommand.temperatureRange.contains(t), t % GrillCommand.temperatureStep == 0 else {
                throw Invalid.temperature(t)
            }
            return String(format: "FE0501%02X%02X%02XFF", t / 100, t / 10 % 10, t % 10)
        case .prime(let on): return on ? "FE0801FF" : "FE0800FF"
        case .powerOff: return "FE0102FF"
        }
    }
}

extension GrillCommand: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }
    private enum Kind: String, Codable { case setTemperature, prime, powerOff }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .setTemperature: self = .setTemperature(try c.decode(Int.self, forKey: .value))
        case .prime: self = .prime(try c.decode(Bool.self, forKey: .value))
        case .powerOff: self = .powerOff
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .setTemperature(let t):
            try c.encode(Kind.setTemperature, forKey: .type)
            try c.encode(t, forKey: .value)
        case .prime(let on):
            try c.encode(Kind.prime, forKey: .type)
            try c.encode(on, forKey: .value)
        case .powerOff:
            try c.encode(Kind.powerOff, forKey: .type)
        }
    }
}
