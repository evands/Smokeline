import CoreImage
import Foundation
import Hummingbird
import ImageIO
import UniformTypeIdentifiers

// smokeline-relay run [--grill <address>]   Poll the grill and serve the app. The default.
//                                           The first time, it looks for the grill when no address is given.
// smokeline-relay find                      List the grills on this network.
// smokeline-relay pair                      Show the link and QR code that set the app up.

var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first.flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "run"
arguments.removeAll { $0 == command }

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

if command == "find" {
    _ = await Scanner.search()
    exit(0)
}

let config: RelayConfig
do {
    do {
        config = try RelayConfig.loadOrCreate(grillHost: option("--grill"))
    } catch RelayConfig.SetupError.needsGrillAddress where command == "run" {
        // First run with no address given: look for the grill.
        guard let address = await Scanner.choose() else { exit(2) }
        print("Using the grill at \(address). It is saved in \(RelayConfig.file.path).")
        config = try RelayConfig.loadOrCreate(grillHost: address)
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}

/// Writes the pairing link as a QR code image and returns its path.
func writePairingCode(_ link: String) -> URL? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(link.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    let file = RelayConfig.directory.appendingPathComponent("pairing.png")
    guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    // The image holds the relay's secret.
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    return file
}

switch command {
case "pair":
    print("Open this link on the phone, or scan the code with its camera:\n\n  \(config.pairingLink)\n")
    if let file = writePairingCode(config.pairingLink) {
        print("QR code: \(file.path)")
        print("The code and the link contain the relay's secret. Delete the image once the phone is set up.")
    }

case "run":
    var apns: APNs?
    if let settings = config.apns {
        do {
            apns = try APNs(settings)
            log("Push is configured for \(settings.bundleID).")
        } catch {
            log("Push is NOT working: could not load the key at \(settings.keyPath) (\(error)).")
        }
    } else {
        log("Push is not configured yet: alerts are evaluated and logged, but nothing is sent to a phone.")
    }

    let core = RelayCore(config: config, apns: apns)
    let app = Application(
        router: makeRouter(core: core, token: config.authToken),
        // "::" takes IPv6 and IPv4 alike. This Mac's .local name gives out both kinds of
        // address, and a phone that tries IPv6 first should not have to wait to be refused.
        configuration: .init(address: .hostname("::", port: config.port), serverName: "smokeline-relay"))
    log("Listening on port \(config.port).")

    // Phones on the local network find the relay by this advertisement.
    await core.advertise()

    do {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await core.run() }
            group.addTask { try await app.runService() }
            // The server returns on SIGINT or SIGTERM; stop polling then, which also saves state.
            try await group.next()
            group.cancelAll()
        }
    } catch {
        log("Stopped: \(error)")
        exit(1)
    }

default:
    FileHandle.standardError.write(Data("Unknown command “\(command)”. Use run, find or pair.\n".utf8))
    exit(2)
}
