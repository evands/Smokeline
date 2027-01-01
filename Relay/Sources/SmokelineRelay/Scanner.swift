import Foundation
import GrillKit

/// A grill that answered the search.
struct FoundGrill: Sendable {
    var address: String
    /// The Wi-Fi module's own name, such as "LFS-0A1B2C3", when it gives one.
    var id: String?
    var status: GrillStatus?

    var summary: String {
        guard let status else { return "no reading yet" }
        guard status.isOn else { return "off" }
        let unit = status.displaysFahrenheit ? "" : " (°F)"
        return "on, pit \(status.pitTemp.map { "\($0)°" } ?? "–"), set \(status.setTemp.map { "\($0)°" } ?? "–")\(unit)"
    }
}

/// Looks for grills on this computer's own Wi-Fi and Ethernet networks.
///
/// The grill does not announce itself, so every address on the network is asked
/// for its status once. That is a read; nothing is ever sent that changes a grill.
enum Scanner {
    struct Network {
        var interface: String
        var name: String
        var hosts: [String]
        /// True when the network was too large to search whole.
        var narrowed: Bool
    }

    /// The networks worth searching: Wi-Fi and Ethernet, not VPN tunnels or virtual machines' bridges.
    static func networks() -> [Network] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [Network] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.pointee.ifa_netmask else { continue }
            let interface = String(cString: entry.pointee.ifa_name)
            guard interface.hasPrefix("en") else { continue }
            func number(_ pointer: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            let own = number(address), mask = number(netmask)
            let (hosts, narrowed) = Subnet.hosts(address: own, mask: mask)
            guard !hosts.isEmpty else { continue }
            found.append(Network(interface: interface, name: Subnet.name(address: own, mask: mask, narrowed: narrowed),
                                 hosts: hosts.map(Subnet.text), narrowed: narrowed))
        }
        return found
    }

    /// Asks every address on `networks` whether it is a grill. Takes a few seconds.
    static func scan(_ networks: [Network]) async -> [FoundGrill] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 4
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var addresses: [String] = []
        for host in networks.flatMap(\.hosts) where !addresses.contains(host) { addresses.append(host) }
        var waiting = addresses.makeIterator()
        var found: [FoundGrill] = []
        await withTaskGroup(of: FoundGrill?.self) { group in
            // Many at once, but not so many that a home router drops them.
            for _ in 0..<64 {
                guard let address = waiting.next() else { break }
                group.addTask { await probe(address, session) }
            }
            for await result in group {
                if let result { found.append(result) }
                if let address = waiting.next() { group.addTask { await probe(address, session) } }
            }
        }
        return found.sorted { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
    }

    private static func probe(_ address: String, _ session: URLSession) async -> FoundGrill? {
        guard let stateURL = URL(string: "http://\(address)/rpc/PB.GetState"),
              let (data, response) = try? await session.data(from: stateURL),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        // Anything that is not a grill fails here.
        guard let status = try? GrillClient.parseState(data) else { return nil }
        var grill = FoundGrill(address: address, id: nil, status: status)
        if let infoURL = URL(string: "http://\(address)/rpc/Sys.GetInfo"),
           let (info, _) = try? await session.data(from: infoURL),
           let fields = try? JSONSerialization.jsonObject(with: info) as? [String: Any],
           let id = fields["id"] as? String {
            grill.id = cleanedName(id)
        }
        return grill
    }

    /// Searches and prints what it is doing. Returns the grills found.
    static func search() async -> [FoundGrill] {
        let networks = networks()
        guard !networks.isEmpty else {
            print("This computer is not on a Wi-Fi or Ethernet network, so there is nowhere to look.")
            return []
        }
        for network in networks {
            print("Looking for grills on \(network.name) (\(network.interface))…"
                  + (network.narrowed ? " The network is larger than that; only this part of it is searched." : ""))
        }
        let found = await scan(networks)
        if found.isEmpty {
            print("""
            No grill answered. Check that it is plugged in and joined to this network. If this is the \
            first search from here, macOS may have asked to allow access to the local network; allow it \
            and try again. A grill on a different network from this computer has to be given by address: \
            smokeline-relay run --grill <address>
            """)
        } else {
            print("Found \(found.count == 1 ? "1 grill" : "\(found.count) grills"):")
            for (i, grill) in found.enumerated() {
                print("  \(i + 1). \(grill.address)  \(grill.id ?? "unnamed")  \(grill.summary)")
            }
        }
        return found
    }

    /// Searches, then settles on one grill: by asking when someone is at the terminal,
    /// or by itself when exactly one answered. Returns nil when there is no clear choice.
    static func choose() async -> String? {
        let found = await search()
        guard !found.isEmpty else { return nil }
        let interactive = isatty(STDIN_FILENO) != 0
        if found.count == 1 {
            guard interactive else { return found[0].address }
            print("Use this grill? [Y/n] ", terminator: "")
            fflush(stdout)
            // No line at all (the input was closed) is not a yes.
            guard let line = readLine() else { return nil }
            let answer = line.trimmingCharacters(in: .whitespaces).lowercased()
            return answer.isEmpty || answer.hasPrefix("y") ? found[0].address : nil
        }
        guard interactive else {
            print("More than one grill answered. Pick one: smokeline-relay run --grill <address>")
            return nil
        }
        while true {
            print("Which one? [1-\(found.count), or Return to cancel] ", terminator: "")
            fflush(stdout)
            guard let line = readLine()?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }
            if let n = Int(line), found.indices.contains(n - 1) { return found[n - 1].address }
        }
    }
}
