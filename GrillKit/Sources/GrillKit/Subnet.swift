import Foundation

/// IPv4 arithmetic for searching a local network. Addresses are host-order numbers.
public enum Subnet {
    /// The largest network searched whole: a /22, 1022 addresses.
    public static let limit = 1022

    /// The addresses to try on the network that `address` with `mask` belongs to,
    /// leaving out the network's own two reserved addresses and `address` itself.
    /// A network larger than `limit` is narrowed to the 254 neighbours that share
    /// the first three numbers of `address`.
    public static func hosts(address: UInt32, mask: UInt32) -> (hosts: [UInt32], narrowed: Bool) {
        var mask = mask
        var narrowed = false
        if mask == 0 || Int(~mask) - 1 > limit {
            mask = 0xFFFF_FF00
            narrowed = true
        }
        let network = address & mask
        let broadcast = network | ~mask
        guard broadcast - network >= 2 else { return ([], narrowed) }
        return (((network + 1)..<broadcast).filter { $0 != address }, narrowed)
    }

    /// "192.168.1.50"
    public static func text(_ address: UInt32) -> String {
        "\(address >> 24).\((address >> 16) & 255).\((address >> 8) & 255).\(address & 255)"
    }

    /// "192.168.1.0/24" for the network searched.
    public static func name(address: UInt32, mask: UInt32, narrowed: Bool) -> String {
        let used: UInt32 = narrowed ? 0xFFFF_FF00 : mask
        return "\(text(address & used))/\(used.nonzeroBitCount)"
    }
}
