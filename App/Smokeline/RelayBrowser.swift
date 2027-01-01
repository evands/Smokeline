import Foundation
import GrillKit
import Network
import Observation

/// A relay seen on the local network.
struct FoundRelay: Identifiable, Equatable {
    /// The Bonjour service name, which is the name of the computer running the relay.
    var id: String
    var grillName: String
    var url: URL

    var computer: String { id }
}

extension FoundRelay {
    init?(_ result: NWBrowser.Result) {
        guard case .service(let name, _, _, _) = result.endpoint,
              case .bonjour(let record) = result.metadata,
              let text = record[Pairing.urlKey], let url = URL(string: text), url.host != nil else { return nil }
        self.init(id: name, grillName: record[Pairing.nameKey] ?? "Smoker", url: url)
    }
}

/// Looks for relays advertising themselves on the local network.
@MainActor
@Observable
final class RelayBrowser {
    private(set) var relays: [FoundRelay] = []
    /// True when iOS has refused this app access to the local network.
    private(set) var blocked = false
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Pairing.serviceType, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(FoundRelay.init).sorted { $0.id < $1.id }
            Task { @MainActor in self?.relays = found }
        }
        browser.stateUpdateHandler = { [weak self] state in
            // -65570 is "policy denied": Local Network is switched off for this app.
            var denied = false
            if case .waiting(.dns(let code)) = state { denied = code == -65570 }
            if case .failed(.dns(let code)) = state { denied = code == -65570 }
            Task { @MainActor in self?.blocked = denied }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        relays = []
    }
}
