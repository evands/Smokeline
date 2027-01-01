import Foundation
import Testing
@testable import GrillKit

// Frames recorded from a Louisiana Grills Founders Series grill (LFS board,
// module firmware 0.2.3) during a cook.
private let sc11 = "FE0B00000002020600070300050500080902020802010000000000000000000000000100000000FF"
private let sc12 = "FE0C00000002020600070300050300080902020502020801FF"

@Suite struct ProtocolTests {
    @Test func decodesRecordedFrames() throws {
        let status = try #require(GrillStatus.decode(sc11: sc11, sc12: sc12))
        #expect(status.isOn)
        #expect(status.setTemp == 225)
        #expect(status.pitTemp == 228)
        #expect(status.probes == [226, 73, 53, 89])
        #expect(status.faults.isEmpty)
        #expect(status.displaysFahrenheit)
    }

    @Test func unpluggedProbeIsNil() throws {
        let unplugged = sc12.replacingOccurrences(of: "000703", with: "090600")
        let status = try #require(GrillStatus.decode(sc11: sc11, sc12: unplugged))
        #expect(status.probes == [226, nil, 53, 89])
    }

    @Test func blankFramesAfterACommandDecodeToNothing() {
        #expect(GrillStatus.decode(sc11: "", sc12: "") == nil)
        #expect(GrillStatus.decode(sc11: "", sc12: sc12) == nil)
    }

    @Test func stateFrameAloneStillGivesPitTemperature() throws {
        let status = try #require(GrillStatus.decode(sc11: sc11, sc12: ""))
        #expect(status.pitTemp == 228)
        #expect(status.setTemp == nil)
    }

    @Test func faultFlagsAreRead() throws {
        var bytes = Array(sc11)
        bytes[29 * 2 + 1] = "1" // noPellets
        let status = try #require(GrillStatus.decode(sc11: String(bytes), sc12: sc12))
        #expect(status.faults == [.noPellets])
    }

    @Test func rejectsTruncatedAndGarbledFrames() {
        #expect(GrillFrame(hex: "FE0C0000") == nil)
        #expect(GrillFrame(hex: "zzzz") == nil)
        #expect(GrillFrame(hex: String(sc12.dropLast(2))) == nil)
    }

    @Test func commandsMatchTheVendorEncoding() throws {
        #expect(try GrillCommand.setTemperature(225).hex() == "FE0501020205FF")
        #expect(try GrillCommand.setTemperature(600).hex() == "FE0501060000FF")
        #expect(try GrillCommand.prime(false).hex() == "FE0800FF")
        #expect(try GrillCommand.powerOff.hex() == "FE0102FF")
    }

    @Test func refusesSetpointsTheDialDoesNotHave() {
        #expect(throws: GrillCommand.Invalid.temperature(227)) { try GrillCommand.setTemperature(227).hex() }
        #expect(throws: GrillCommand.Invalid.temperature(700)) { try GrillCommand.setTemperature(700).hex() }
        #expect(throws: GrillCommand.Invalid.temperature(100)) { try GrillCommand.setTemperature(100).hex() }
    }

    @Test func commandsSurviveJSON() throws {
        for command in [GrillCommand.setTemperature(250), .prime(true), .prime(false), .powerOff] {
            let data = try JSONEncoder().encode(command)
            #expect(try JSONDecoder().decode(GrillCommand.self, from: data) == command)
        }
    }
}

private func reading(pit: Int? = 225, set: Int? = 225, probes: [Int?] = [nil, nil, nil, nil],
                     on: Bool = true, faults: [GrillFault] = []) -> GrillStatus {
    GrillStatus(isOn: on, pitTemp: pit, setTemp: set, probes: probes, faults: faults)
}

@Suite struct AlertEngineTests {
    private func config(target: Int? = 203, _ edit: (inout AlertSettings) -> Void = { _ in }) -> CookConfig {
        var c = CookConfig()
        c.probes[0] = ProbeConfig(label: "Brisket", target: target)
        edit(&c.alerts)
        return c
    }

    /// Feeds readings one minute apart and returns every alert kind raised.
    private func run(_ readings: [GrillStatus?], config: CookConfig, state: inout AlertEngineState,
                     start: Int = 0) -> [AlertKind] {
        var kinds: [AlertKind] = []
        for (i, r) in readings.enumerated() {
            kinds += AlertEngine.evaluate(state: &state, status: r, config: config, now: start + i * 60).map(\.kind)
        }
        return kinds
    }

    @Test func probeAlertsOnceForHeadsUpAndOnceForTarget() {
        var s = AlertEngineState()
        let temps = [150, 197, 198, 199, 202, 203, 204, 203, 205]
        let kinds = run(temps.map { reading(probes: [$0, nil, nil, nil]) }, config: config(), state: &s)
        #expect(kinds == [.preheated, .probeHeadsUp, .probeTarget])
    }

    @Test func aNewTargetAlertsAgain() {
        var s = AlertEngineState()
        _ = run([reading(probes: [170, nil, nil, nil])], config: config(target: 165), state: &s)
        let kinds = run([reading(probes: [190, nil, nil, nil]), reading(probes: [204, nil, nil, nil])],
                        config: config(target: 203), state: &s, start: 60)
        #expect(kinds == [.probeTarget])
    }

    @Test func probeRearmsAfterMovingToColdFood() {
        var s = AlertEngineState()
        let temps = [203, 60, 203]
        let kinds = run(temps.map { reading(probes: [$0, nil, nil, nil]) }, config: config(), state: &s)
        #expect(kinds.filter { $0 == .probeTarget }.count == 2)
    }

    @Test func ambientProbeNeverAlerts() {
        var s = AlertEngineState()
        var c = config()
        c.probes[0].role = .ambient
        let kinds = run([reading(probes: [230, nil, nil, nil])], config: c, state: &s)
        #expect(!kinds.contains(.probeTarget))
    }

    @Test func probeSwitchedOffNeverAlerts() {
        var s = AlertEngineState()
        var c = config()
        c.probes[0].enabled = false
        let kinds = run([reading(probes: [230, nil, nil, nil]), reading()], config: c, state: &s)
        #expect(kinds == [.preheated])
    }

    @Test func probeConfigFromBeforeTheSwitchIsOn() throws {
        let old = try JSONDecoder().decode(ProbeConfig.self, from: Data(#"{"label":"Ribs","role":"food"}"#.utf8))
        #expect(old.enabled)
    }

    @Test func targetUsesCriticalOnlyWhenAskedTo() {
        var s = AlertEngineState()
        let plain = AlertEngine.evaluate(state: &s, status: reading(probes: [203, nil, nil, nil]),
                                         config: config(), now: 0)
        #expect(plain.first { $0.kind == .probeTarget }?.level == .timeSensitive)

        var s2 = AlertEngineState()
        let loud = AlertEngine.evaluate(state: &s2, status: reading(probes: [203, nil, nil, nil]),
                                        config: config { $0.criticalForTargets = true }, now: 0)
        #expect(loud.first { $0.kind == .probeTarget }?.level == .critical)
    }

    @Test func lostProbeAlertsOnlyAfterItHadBeenReading() {
        var s = AlertEngineState()
        // Never plugged in: silence.
        #expect(run(Array(repeating: reading(), count: 5), config: config(), state: &s) == [.preheated])
        // Reading, then gone for two minutes.
        let kinds = run([reading(probes: [120, nil, nil, nil]), reading(), reading(), reading(), reading()],
                        config: config(), state: &s, start: 600)
        #expect(kinds == [.probeLost])
    }

    @Test func lidOpenDipIsIgnoredButASustainedDropAlerts() {
        var s = AlertEngineState()
        let dip = [225, 180, 175, 190, 220].map { reading(pit: $0) }
        #expect(run(dip, config: config(target: nil), state: &s) == [.preheated])

        let drop = Array(repeating: reading(pit: 170), count: 12) + [reading(pit: 224)]
        #expect(run(drop, config: config(target: nil), state: &s, start: 600) == [.pitLow, .pitRecovered])
    }

    @Test func hotPitAlertsSoonerThanACoolOne() {
        var s = AlertEngineState()
        let readings = [reading(pit: 225)] + Array(repeating: reading(pit: 300), count: 7)
        let kinds = run(readings, config: config(target: nil), state: &s)
        #expect(kinds == [.preheated, .pitHigh])
    }

    @Test func loweringTheSetpointDoesNotRaiseAHotPitAlarm() {
        var s = AlertEngineState()
        let readings = [reading(pit: 350, set: 350)] + Array(repeating: reading(pit: 340, set: 225), count: 20)
        let kinds = run(readings, config: config(target: nil), state: &s)
        #expect(kinds == [.preheated])
    }

    @Test func pitThatNeverHeatsAlertsAfterTheLimit() {
        var s = AlertEngineState()
        let kinds = run(Array(repeating: reading(pit: 90), count: 50), config: config(target: nil), state: &s)
        #expect(kinds == [.preheatSlow])
    }

    @Test func faultAlertsOnceWhileItLasts() {
        var s = AlertEngineState()
        let readings = [reading(), reading(faults: [.noPellets]), reading(faults: [.noPellets]), reading()]
        let kinds = run(readings, config: config(target: nil), state: &s)
        #expect(kinds == [.preheated, .fault])
    }

    @Test func offlineAlertsDuringACookAndAnnouncesRecovery() {
        var s = AlertEngineState()
        let readings: [GrillStatus?] = [reading()] + Array(repeating: nil, count: 6) + [reading()]
        let kinds = run(readings, config: config(target: nil), state: &s)
        #expect(kinds == [.preheated, .offline, .online])
    }

    @Test func noOfflineAlertWhenTheGrillWasOff() {
        var s = AlertEngineState()
        let readings: [GrillStatus?] = [reading(on: false)] + Array(repeating: nil, count: 10)
        #expect(run(readings, config: config(), state: &s).isEmpty)
    }

    @Test func powerTransitionsAreAnnouncedButNotTheFirstReading() {
        var s = AlertEngineState()
        let readings = [reading(on: false), reading(pit: 80), reading(on: false)]
        #expect(run(readings, config: config(target: nil), state: &s) == [.cookStarted, .cookEnded])
    }

    @Test func stateSurvivesJSON() throws {
        var s = AlertEngineState()
        _ = run([reading(probes: [203, nil, nil, nil])], config: config(), state: &s)
        let copy = try JSONDecoder().decode(AlertEngineState.self, from: JSONEncoder().encode(s))
        #expect(copy == s)
    }
}

@Suite struct EstimatorTests {
    @Test func steadyRiseGivesAnEstimate() throws {
        // One degree a minute from 150; 203 is 33 minutes after the last sample.
        let samples = (0...20).map { (t: $0 * 60, v: 150 + $0) }
        let eta = try #require(Estimator.eta(samples: samples, target: 203, now: 1200))
        #expect(abs(eta - (1200 + 33 * 60)) < 90)
    }

    @Test func stallGivesNoEstimate() {
        let samples = (0...20).map { (t: $0 * 60, v: 160) }
        #expect(Estimator.eta(samples: samples, target: 203, now: 1200) == nil)
    }

    @Test func tooLittleHistoryGivesNoEstimate() {
        let samples = (0...3).map { (t: $0 * 60, v: 150 + $0) }
        #expect(Estimator.eta(samples: samples, target: 203, now: 180) == nil)
    }

    @Test func reachedTargetGivesNoEstimate() {
        let samples = (0...20).map { (t: $0 * 60, v: 190 + $0) }
        #expect(Estimator.eta(samples: samples, target: 203, now: 1200) == nil)
    }

    @Test func theRateIsDegreesPerHour() throws {
        // One degree a minute is 60 an hour; one degree down every two minutes is 30 an hour the other way.
        let rising = (0...20).map { (t: $0 * 60, v: 150 + $0) }
        #expect(abs(try #require(Estimator.ratePerHour(samples: rising, now: 1200)) - 60) < 0.5)
        let falling = (0...20).map { (t: $0 * 60, v: 200 - $0 / 2) }
        #expect(abs(try #require(Estimator.ratePerHour(samples: falling, now: 1200)) + 30) < 2)
    }

    @Test func aStallHasARateOfZeroAndTooLittleHistoryHasNone() throws {
        let stalled = (0...20).map { (t: $0 * 60, v: 160) }
        #expect(try #require(Estimator.ratePerHour(samples: stalled, now: 1200)) == 0)
        let short = (0...3).map { (t: $0 * 60, v: 150 + $0) }
        #expect(Estimator.ratePerHour(samples: short, now: 180) == nil)
    }

    @Test func onlyRecentReadingsCountTowardTheRate() throws {
        // An hour of fast rise, then twenty flat minutes: the rate is the flat part's.
        let early = (0..<60).map { (t: $0 * 60, v: 100 + $0) }
        let late = (60...80).map { (t: $0 * 60, v: 160) }
        #expect(abs(try #require(Estimator.ratePerHour(samples: early + late, now: 4800))) < 1)
    }
}

@Suite struct ContentStateTests {
    @Test func progressRunsFromStartToTarget() {
        let p = CookContentState.Probe(id: 0, label: "Brisket", temp: 120, target: 200, from: 40)
        #expect(p.progress == 0.5)
        #expect(CookContentState.Probe(id: 0, label: "", temp: 250, target: 200, from: 40).progress == 1)
        #expect(CookContentState.Probe(id: 0, label: "", temp: 100).progress == nil)
    }

    @Test func leadProbeIsTheOneNearestItsTarget() {
        let state = CookContentState(pit: 225, set: 225, phase: .holding, probes: [
            .init(id: 0, label: "Grate", temp: 226, ambient: true),
            .init(id: 1, label: "Ribs", temp: 100, target: 200, from: 50),
            .init(id: 2, label: "Chicken", temp: 150, target: 165, from: 50),
        ], updated: 0)
        #expect(state.leadProbe?.label == "Chicken")
    }

    @Test func contentStateDecodesFromThePushPayloadShape() throws {
        let json = #"{"pit":228,"set":225,"phase":"holding","probes":[{"id":1,"label":"Ribs","temp":73,"ambient":false}],"updated":1798800000}"#
        let state = try JSONDecoder().decode(CookContentState.self, from: Data(json.utf8))
        #expect(state.probes.first?.temp == 73)
        #expect(state.headline == nil)
    }
}

@Suite struct TimerTests {
    private let mop = TimerPreset(id: "mop", name: "Mop", minutes: 45, repeats: true, startsWithCook: true)

    @Test func repeatingTimerGoesOffEveryInterval() {
        var timers = [RunningTimer(preset: mop, now: 0)]
        #expect(TimerEngine.advance(&timers, now: 44 * 60).isEmpty)
        let first = TimerEngine.advance(&timers, now: 45 * 60)
        #expect(first.map(\.title) == ["Mop"])
        #expect(first.first?.level == .timeSensitive)
        #expect(timers.first?.due == 90 * 60)
        #expect(TimerEngine.advance(&timers, now: 46 * 60).isEmpty)
        #expect(TimerEngine.advance(&timers, now: 90 * 60).count == 1)
        #expect(timers.first?.fired == 2)
    }

    @Test func oneOffTimerGoesOffOnceAndIsRemoved() {
        var timers = [RunningTimer(name: "Rest", minutes: 30, repeats: false, due: 1800)]
        #expect(TimerEngine.advance(&timers, now: 1800).count == 1)
        #expect(timers.isEmpty)
    }

    @Test func missedIntervalsAlertOnceAndKeepTheRhythm() {
        var timers = [RunningTimer(preset: mop, now: 0)]
        // The relay was stopped across three of its times.
        #expect(TimerEngine.advance(&timers, now: 140 * 60).count == 1)
        #expect(timers.first?.due == 180 * 60)
    }

    @Test func cookTimersStartOnceEach() {
        var timers: [RunningTimer] = []
        let presets = [mop, TimerPreset(id: "rest", name: "Rest", minutes: 30, repeats: false)]
        TimerEngine.startCookTimers(presets: presets, timers: &timers, now: 100)
        TimerEngine.startCookTimers(presets: presets, timers: &timers, now: 200)
        #expect(timers.map(\.name) == ["Mop"])
        #expect(timers.first?.due == 100 + 45 * 60)
    }

    @Test func presetsAreMadeUsable() {
        let odd = TimerPreset(name: "   ", minutes: 0, repeats: false).normalized()
        #expect(odd.name == "Timer")
        #expect(odd.minutes == 1)
        #expect(TimerEngine.durationText(minutes: 45) == "45 min")
        #expect(TimerEngine.durationText(minutes: 90) == "1 h 30 min")
        #expect(TimerEngine.durationText(minutes: 120) == "2 h")
    }

    @Test func nextIsTheSoonest() {
        let timers = [RunningTimer(name: "A", minutes: 10, repeats: false, due: 500),
                      RunningTimer(name: "B", minutes: 5, repeats: false, due: 200)]
        #expect(TimerEngine.next(timers)?.name == "B")
    }
}

@Suite struct PairingTests {
    @Test func theRightCodePairsOnce() throws {
        var desk = PairingDesk()
        let open = try desk.request(deviceName: "Phone", now: 1000, code: "482913")
        try desk.confirm(id: open.id, code: "482 913", now: 1030)
        #expect(desk.open == nil)
        // The same code cannot be used a second time.
        #expect(throws: PairingDesk.Problem.expired) { try desk.confirm(id: open.id, code: "482913", now: 1031) }
    }

    @Test func wrongCodesRunOut() throws {
        var desk = PairingDesk()
        let open = try desk.request(deviceName: "Phone", now: 0, code: "111111")
        for left in stride(from: PairingDesk.attempts - 1, to: 0, by: -1) {
            #expect(throws: PairingDesk.Problem.wrongCode(attemptsLeft: left)) {
                try desk.confirm(id: open.id, code: "000000", now: 5)
            }
        }
        #expect(throws: PairingDesk.Problem.locked) { try desk.confirm(id: open.id, code: "000000", now: 5) }
        // Even the right code is refused after that.
        #expect(throws: PairingDesk.Problem.expired) { try desk.confirm(id: open.id, code: "111111", now: 6) }
    }

    @Test func codesExpire() throws {
        var desk = PairingDesk()
        let open = try desk.request(deviceName: "Phone", now: 0, code: "111111")
        #expect(throws: PairingDesk.Problem.expired) {
            try desk.confirm(id: open.id, code: "111111", now: PairingDesk.lifetime + 1)
        }
        #expect(desk.open == nil)
    }

    @Test func aDifferentRequestCannotUseTheCode() throws {
        var desk = PairingDesk()
        _ = try desk.request(deviceName: "Phone", now: 0, code: "111111")
        #expect(throws: PairingDesk.Problem.expired) { try desk.confirm(id: "someone-else", code: "111111", now: 1) }
        // A wrong id does not use up the real request's tries.
        #expect(desk.open?.attemptsLeft == PairingDesk.attempts)
    }

    @Test func requestsCannotBeChurned() throws {
        var desk = PairingDesk()
        let first = try desk.request(deviceName: "Phone", now: 100)
        #expect(throws: PairingDesk.Problem.tooSoon(retryAfter: PairingDesk.spacing - 3)) {
            _ = try desk.request(deviceName: "Other", now: 103)
        }
        #expect(desk.open == first)
        let second = try desk.request(deviceName: "Other", now: 100 + PairingDesk.spacing)
        #expect(second.id != first.id)
        // The replaced request is dead.
        #expect(throws: PairingDesk.Problem.expired) { try desk.confirm(id: first.id, code: first.code, now: 111) }
    }

    @Test func manyWrongCodesPausePairing() throws {
        var desk = PairingDesk()
        var now = 0
        for _ in 0..<(PairingDesk.wrongLimit / PairingDesk.attempts) {
            let open = try desk.request(deviceName: "Guesser", now: now, code: "111111")
            for _ in 0..<PairingDesk.attempts { try? desk.confirm(id: open.id, code: "000000", now: now) }
            now += PairingDesk.spacing
        }
        #expect(throws: PairingDesk.Problem.paused(retryAfter: PairingDesk.wrongWindow - now)) {
            _ = try desk.request(deviceName: "Guesser", now: now)
        }
        // An hour after the first wrong code, pairing works again.
        let later = try desk.request(deviceName: "Phone", now: PairingDesk.wrongWindow, code: "222222")
        try desk.confirm(id: later.id, code: "222222", now: PairingDesk.wrongWindow + 1)
    }

    @Test func generatedCodesAreSixDigits() throws {
        var desk = PairingDesk()
        for i in 0..<50 {
            let open = try desk.request(deviceName: "Phone", now: i * 100)
            #expect(open.code.count == 6)
            let digitsOnly = open.code.allSatisfy { $0.isNumber }
            #expect(digitsOnly)
        }
        #expect(Pairing.spaced("048213") == "048 213")
    }

    @Test func deviceNamesAreMadeSafeToShow() {
        #expect(Pairing.displayName("  Kitchen iPhone\n") == "Kitchen iPhone")
        #expect(Pairing.displayName("a\u{0007}b\tc") == "abc")
        #expect(Pairing.displayName("") == "A phone")
        #expect(Pairing.displayName(String(repeating: "x", count: 500)).count == 40)
    }
}

@Suite struct SubnetTests {
    private func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }

    @Test func aHomeNetworkIsSearchedWhole() {
        let (hosts, narrowed) = Subnet.hosts(address: ip(192, 168, 1, 20), mask: 0xFFFF_FF00)
        #expect(!narrowed)
        #expect(hosts.count == 253)
        #expect(hosts.first == ip(192, 168, 1, 1))
        #expect(hosts.last == ip(192, 168, 1, 254))
        #expect(!hosts.contains(ip(192, 168, 1, 20)))
        #expect(Subnet.name(address: ip(192, 168, 1, 20), mask: 0xFFFF_FF00, narrowed: false) == "192.168.1.0/24")
    }

    @Test func aSlash22IsStillSearchedWhole() {
        let (hosts, narrowed) = Subnet.hosts(address: ip(10, 0, 5, 9), mask: 0xFFFF_FC00)
        #expect(!narrowed)
        #expect(hosts.count == 1021)
        #expect(hosts.first == ip(10, 0, 4, 1))
        #expect(hosts.last == ip(10, 0, 7, 254))
    }

    @Test func aHugeNetworkIsNarrowedToItsNeighbours() {
        let (hosts, narrowed) = Subnet.hosts(address: ip(10, 3, 7, 28), mask: 0xFF00_0000)
        #expect(narrowed)
        #expect(hosts.count == 253)
        #expect(hosts.allSatisfy { $0 >> 8 == ip(10, 3, 7, 0) >> 8 })
        #expect(Subnet.name(address: ip(10, 3, 7, 28), mask: 0xFF00_0000, narrowed: true) == "10.3.7.0/24")
    }

    @Test func tinyNetworksHaveNothingToSearch() {
        #expect(Subnet.hosts(address: ip(10, 0, 0, 1), mask: 0xFFFF_FFFF).hosts.isEmpty)
        #expect(Subnet.hosts(address: ip(10, 0, 0, 1), mask: 0xFFFF_FFFE).hosts.isEmpty)
        #expect(Subnet.hosts(address: ip(10, 0, 0, 1), mask: 0xFFFF_FFFC).hosts == [ip(10, 0, 0, 2)])
        #expect(Subnet.text(ip(172, 16, 254, 3)) == "172.16.254.3")
    }

    @Test func searchesForASilentGrillThinOut() {
        #expect((0..<6).map(FollowSchedule.due) == [60, 300, 900, 3600, 7200, 10800])
    }

    @Test func theModulesNameIsRead() {
        #expect(GrillClient.parseModuleID(Data(#"{"id":"LFS-0A1B2C3","app":"x"}"#.utf8)) == "LFS-0A1B2C3")
        #expect(GrillClient.parseModuleID(Data(#"{"app":"x"}"#.utf8)) == nil)
        #expect(GrillClient.parseModuleID(Data(#"{"id":"  "}"#.utf8)) == nil)
        #expect(GrillClient.parseModuleID(Data("not json".utf8)) == nil)
    }

    @Test func onlyAGrillsAnswerParses() throws {
        #expect(throws: (any Error).self) { try GrillClient.parseState(Data("<html>printer</html>".utf8)) }
        #expect(throws: (any Error).self) { try GrillClient.parseState(Data(#"{"id":"some-plug"}"#.utf8)) }
        // The right shape with no reading yet is still a grill.
        #expect(try GrillClient.parseState(Data(#"{"sc_11":"","sc_12":""}"#.utf8)) == nil)
    }
}
