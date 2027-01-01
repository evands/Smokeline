import GrillKit
import SwiftUI

enum Theme {
    static let ember = Color(red: 1.0, green: 0.48, blue: 0.12)
    static let background = Color(red: 0.065, green: 0.058, blue: 0.055)
    static let card = Color(red: 0.125, green: 0.11, blue: 0.10)
    static let track = Color.white.opacity(0.12)

    /// One color per probe socket, used on its card, its chart line and its Live Activity column.
    static let probes: [Color] = [
        Color(red: 0.35, green: 0.78, blue: 0.98),
        Color(red: 0.98, green: 0.80, blue: 0.30),
        Color(red: 0.96, green: 0.45, blue: 0.62),
        Color(red: 0.55, green: 0.86, blue: 0.52),
    ]

    static func probe(_ index: Int) -> Color {
        probes[((index % probes.count) + probes.count) % probes.count]
    }
}

extension CookPhase {
    var label: String {
        switch self {
        case .heating: return "Heating"
        case .holding: return "Holding"
        case .fault: return "Needs attention"
        case .offline: return "Grill offline"
        case .ended: return "Off"
        }
    }

    var color: Color {
        switch self {
        case .heating: return Theme.ember
        case .holding: return Color(red: 0.45, green: 0.85, blue: 0.50)
        case .fault: return Color(red: 1.0, green: 0.32, blue: 0.28)
        case .offline, .ended: return .gray
        }
    }

    var symbol: String {
        switch self {
        case .heating: return "flame"
        case .holding: return "flame.fill"
        case .fault: return "exclamationmark.triangle.fill"
        case .offline: return "wifi.slash"
        case .ended: return "power"
        }
    }
}

extension Int {
    /// A Unix time as a `Date`.
    var asDate: Date { Date(timeIntervalSince1970: TimeInterval(self)) }
}
