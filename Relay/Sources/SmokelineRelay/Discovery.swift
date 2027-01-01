import CoreFoundation
import Foundation
import GrillKit
import dnssd

/// Advertises the relay on the local network with Bonjour so the app can find it.
///
/// The advertisement holds the grill's name and the relay's address. It never
/// holds the relay's secret: anything on the network can read it.
final class Advertiser {
    private var service: DNSServiceRef?

    init?(port: Int, grillName: String, url: String) {
        var record = [UInt8]()
        for (key, value) in [(Pairing.nameKey, grillName), (Pairing.urlKey, url)] {
            let entry = Array("\(key)=\(value)".utf8.prefix(255))
            record.append(UInt8(entry.count))
            record += entry
        }
        // A nil name advertises under this computer's own name.
        let result = DNSServiceRegister(
            &service, 0, 0, nil, Pairing.serviceType, nil, nil,
            UInt16(port).bigEndian, UInt16(record.count), record, nil, nil)
        guard result == DNSServiceErrorType(kDNSServiceErr_NoError) else { return nil }
    }

    deinit {
        if let service { DNSServiceRefDeallocate(service) }
    }
}

/// Puts the pairing code on this computer's screen.
struct CodeWindow {
    private var shown: CFUserNotification?

    /// Returns false when the window could not be put up, such as with nobody logged in at the screen.
    @discardableResult
    mutating func show(deviceName: String, code: String, seconds: Int) -> Bool {
        close()
        let text: [CFString: Any] = [
            kCFUserNotificationAlertHeaderKey: "Smokeline pairing code: \(Pairing.spaced(code))",
            kCFUserNotificationAlertMessageKey:
                "“\(deviceName)” is asking to connect to the grill relay on this Mac. "
                + "Type the code into the app to allow it.\n\n"
                + "If you did not ask for this, ignore it. Nothing is shared without the code.",
            kCFUserNotificationDefaultButtonTitleKey: "Dismiss",
        ]
        var error: Int32 = 0
        shown = CFUserNotificationCreate(
            kCFAllocatorDefault, CFTimeInterval(seconds), kCFUserNotificationNoteAlertLevel, &error,
            text as CFDictionary)
        return shown != nil && error == 0
    }

    mutating func close() {
        if let shown { CFUserNotificationCancel(shown) }
        shown = nil
    }
}
