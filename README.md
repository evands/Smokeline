# Smokeline

An alternative to the stock app for Wi-Fi Louisiana Grills pellet smokers: a relay that watches the smoker around the clock, and an iPhone app with a Lock Screen Live Activity, alerts, probe targets and named timers.

Unofficial, and not affiliated with or endorsed by the grill's maker. It was built against one grill (control board family "LFS", module firmware 0.2.3); others may differ.

**Website:** https://evands.github.io/Smokeline/

<p>
  <img src="docs/img/lock-screen.jpg" width="260" alt="Live Activity on the Lock Screen">
  <img src="docs/img/dashboard.png" width="260" alt="Dashboard">
</p>

| Part | What it is | What it does |
| --- | --- | --- |
| `GrillKit/` | Swift package | The grill's protocol, alert rules, finish-time estimates, timers. Shared by the other two. |
| `Relay/` | macOS command-line program | Polls the grill every 2 s, decides when to alert, sends pushes, keeps history and timers. Runs on an always-on Mac on the same network as the grill. |
| `App/` | iOS app + widget extension | Dashboard, probe and timer setup, Live Activity. Talks to the relay; falls back to the grill itself on home Wi-Fi. |

## The grill

The Wi-Fi module runs Mongoose OS and answers plain HTTP on port 80 with no password. Reads are `GET /rpc/PB.GetState`; commands are `POST /rpc/PB.SendMCUCommand`. The frame layout is in `GrillKit/Sources/GrillKit/Protocol.swift`. It was worked out from the script the module itself serves and from the [pytboss](https://github.com/dknowles2/pytboss) project.

The grill cannot be turned **on** remotely (the board has no such command). It can be set to 180–600 °F in steps of 5 and be shut down.

Give the grill a fixed address in your router. Anything on the network can control it, so an isolated IoT network that only the relay can reach is worth considering.

## The relay

Needs macOS 14 or later and Swift 6.2 or later.

Build it and put it in place:

```bash
cd Relay && swift build -c release && mkdir -p "$HOME/Library/Application Support/Smokeline/bin" && cp .build/release/smokeline-relay "$HOME/Library/Application Support/Smokeline/bin/"
```

Run it once by hand. The first time, it looks for the grill on this Mac's network, shows what it found and asks which to use. It then writes the settings file, including a random access token:

```bash
"$HOME/Library/Application Support/Smokeline/bin/smokeline-relay" run
```

macOS asks once whether the program may reach devices on your local network; allow it, and run it again if the first search came back empty.

The search asks every address on the Mac's own Wi-Fi or Ethernet network for its status, once. It only reads. `smokeline-relay find` runs the search alone. If the grill is on a different network from the Mac, give its address instead: `smokeline-relay run --grill 192.168.1.50`.

Everything it keeps is in `~/Library/Application Support/Smokeline` (or `$SMOKELINE_HOME`):

- `relay.json`: settings and the access token, readable only by you
- `state.json`, `history.json`: the cook, paired phones, timers and the temperature history

The relay also remembers the grill's own module name (`grillID`, such as `LFS-0A1B2C3`). If the grill stops answering, the relay searches the network for that same grill after a minute, then after 5 and 15 minutes, then hourly, and follows it to a new address if the router has given it one. It never switches to a different grill. Giving the grill a fixed address in the router avoids the wait.

`advertise` in `relay.json` lists the addresses the phone should try, in order. It starts with this Mac's `.local` name. Add a VPN or tailnet address to reach the relay away from home.

### Run it at login

`Relay/launchd/com.example.smokeline.relay.plist` is a template for a per-user service.

```bash
mkdir -p ~/Library/Logs/Smokeline && sed "s|/Users/YOU|$HOME|g" Relay/launchd/com.example.smokeline.relay.plist > ~/Library/LaunchAgents/com.example.smokeline.relay.plist
```

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.example.smokeline.relay.plist
```

The log is `~/Library/Logs/Smokeline/relay.log`. The service runs while you are logged in.

Restart it after changing `relay.json` or replacing the program:

```bash
launchctl kickstart -k gui/$(id -u)/com.example.smokeline.relay
```

Remove it:

```bash
launchctl bootout gui/$(id -u)/com.example.smokeline.relay && rm ~/Library/LaunchAgents/com.example.smokeline.relay.plist
```

### Turning on pushes

Alerts, and Lock Screen updates while the app is closed, need an Apple push key, which needs a paid Apple Developer membership.

1. At developer.apple.com → Certificates, IDs & Profiles → Keys, create a key with **Apple Push Notifications service** enabled, for Sandbox & Production, team scoped. Download the `.p8` file (one chance) and note its Key ID.
2. Put the file somewhere private, such as the relay's folder, readable only by you.
3. Add this to `relay.json`, then restart the relay:

```json
"apns": {
  "keyPath": "/Users/you/Library/Application Support/Smokeline/AuthKey_ABCDE12345.p8",
  "keyID": "ABCDE12345",
  "teamID": "YOURTEAMID",
  "bundleID": "com.example.smokeline"
}
```

`bundleID` must be the app's bundle ID, which is your prefix (below) plus `.smokeline`.

If the log then shows `TopicDisallowed`, Apple accepted the key but does not yet know that bundle ID as an app with push. Running the app on an iPhone from Xcode once usually registers it.

## The app

Needs an iPhone on iOS 17.2 or later. Built and tested with Xcode 27.

Set your signing identity first. Copy the example and fill in your team ID and a bundle prefix you own:

```bash
cp App/Config/Local.xcconfig.example App/Config/Local.xcconfig
```

Then open `App/Smokeline.xcodeproj`, pick your iPhone and run.

The project file is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `App/project.yml`. Run `xcodegen generate` in `App/` after adding or removing source files.

### Pairing

**On the same Wi-Fi.** The relay advertises itself with Bonjour (`_smokeline._tcp`), so the app lists it under "On this Wi-Fi" the first time it opens. Tap it, and the relay's Mac shows a six-digit code in a window. Type the code into the app and the phone is paired.

The advertisement holds only the grill's name and the relay's address. The access token is handed over only for the right code, which proves you can see the Mac's screen. A code lasts two minutes and allows five tries, and ten wrong codes in an hour pause pairing for the rest of that hour. The code is also written to the relay's log, for a Mac with no screen attached.

**With a link.** For pairing from somewhere else, or if Bonjour is blocked on your network, print the pairing link and write it as a QR code on the relay's Mac:

```bash
"$HOME/Library/Application Support/Smokeline/bin/smokeline-relay" pair
```

Scan the code with the iPhone's camera, or open the link on the phone. Both contain the access token, so delete the image afterwards.

Without a relay the app can read the grill directly on home Wi-Fi, but alerts and timers need the relay.

### Naming the grill

The name at the top of the app is set under Settings → Grill. It is kept on the relay (`grillName` in `relay.json`), so every paired phone shows the same name, and it is the name the app lists when pairing.

### Alert levels

- **Time Sensitive** (breaks through Focus): probe at target, pit too hot or cold, faults, grill not answering, timers.
- **Critical** (sounds even when muted): needs an entitlement Apple grants on request. Until then those alerts arrive as Time Sensitive. Once granted, uncomment the line in `App/project.yml`, regenerate the project, and switch the toggles on in the app's settings.

While the phone is in use, iOS shows an alert as a banner that slides away after a few seconds unless the phone is set otherwise. To make Smokeline's banners stay until dismissed, set Banner Style to Persistent in Settings → Notifications → Smokeline. An app cannot choose this itself; Smokeline's own Settings shows which style is in force and links there.

### Probes and timers

- Each probe has a **Use this probe** switch. A probe that is switched off stays visible in the app, dimmed, but is left out of the Lock Screen and never alerts.
- Timers have names, can repeat, can be saved for next time, and can start by themselves with each cook. They run on the relay, so they fire when the phone is asleep.
- Each food probe shows how fast it is moving, such as "↗ 12°/h", or "Steady" in a stall. It is the same rate the finish time is worked out from.
- Touch and hold a probe for quick actions: turn it off or on, or clear its target.
- Drag a finger across the chart to read every line at that moment.

## Tests

```bash
cd GrillKit && swift test
```

With only the Command Line Tools installed (no Xcode), Swift Testing needs its plugin path spelled out:

```bash
cd GrillKit && swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## Not yet proven

- Shutting the grill down from the app, and priming. Setting the temperature has been used on a real grill during a cook; the other commands match the module's own script and the tests, but have not been sent to a grill yet.
- The Live Activity starting by push when the grill turns on. On a real iPhone, Time Sensitive alerts arrive and the Lock Screen and Dynamic Island update live, but the activity has so far only been started from the app.
- The fan, igniter and auger indicators. The status bytes the vendor's script names for them never changed during a test cook, so the app does not show them. Byte 34, which that script calls "light", read "on" throughout on a grill with no light, so it is the fan or an unused field and is left unread.

## Licence

MIT. See [LICENSE](LICENSE). This controls an appliance that burns fuel: the licence's "no warranty" applies, and an alert that fails to arrive is always possible. Don't leave a fire to an app.
