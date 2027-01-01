import XCTest
@testable import ModeCore

final class SwitchOverviewTests: XCTestCase {
    private let online = EnvironmentStatus(onAC: true, tailscaleConnected: true)
    private let ids = (1...12).map { "tool-\($0)" }

    private func definition(_ id: String, name: String? = nil) throws -> SwitchDefinition {
        let json = #"{"name":"\#(name ?? "Sample \(id)")","type":"app","bundleID":"com.example.\#(id)","timeoutSeconds":1}"#
        return try SwitchDefinition.parse(Data(json.utf8), id: id)
    }

    private func entry(_ id: String, name: String? = nil) throws -> SwitchLibrary.Entry {
        SwitchLibrary.Entry(id: id, definition: try definition(id, name: name), issue: nil)
    }

    private func makeLibrary() throws -> SwitchLibrary {
        SwitchLibrary(entries: try ids.map { try entry($0) })
    }

    private func approvals(_ library: SwitchLibrary) -> SwitchTrust {
        var trust = SwitchTrust()
        library.entries.compactMap(\.definition).forEach { trust.approve($0) }
        return trust
    }

    private func makeMode() -> ModeProfile {
        var mode = ModeProfile.home
        mode.switches = ids.map { SwitchSetting(id: $0, state: .on) }
        return mode
    }

    private func makeChecks(_ library: SwitchLibrary, _ states: [String: SwitchState]) throws -> [String: SwitchCheck] {
        try states.reduce(into: [:]) { result, item in
            let found = try XCTUnwrap(library.entries.first { $0.id == item.key }?.definition)
            result[item.key] = SwitchCheck(digest: found.digest, state: item.value, date: Date())
        }
    }

    private func overview(
        _ profiles: [ModeProfile], active: ModeProfile?, status: EnvironmentStatus?,
        library: SwitchLibrary = SwitchLibrary(), trust: SwitchTrust = SwitchTrust(), record: SwitchRecord = SwitchRecord()
    ) -> SwitchOverview {
        SwitchOverview(
            configuration: ModeConfiguration(profiles: profiles, departureMinutes: [5]),
            activeMode: active, status: status, library: library, trust: trust, record: record
        )
    }

    func testAccessibilityOnlyForConfiguredMenuActionsAndClash() throws {
        let json = #"{"name":"Tool","type":"menu","bundleID":"com.example.tool","location":"statusItem","path":["Enabled"]}"#
        let menu = try SwitchDefinition.parse(Data(json.utf8), id: "tool")
        let library = SwitchLibrary(entries: [
            .init(id: "tool", definition: menu, issue: nil), try entry("app")
        ])
        XCTAssertFalse(library.requiresAccessibility(for: .home))
        XCTAssertTrue(library.requiresAccessibility(for: .clashHome))
        var mode = ModeProfile.onTheGo
        mode.switches = [.init(id: "app", state: .on), .init(id: "tool", state: .manual)]
        XCTAssertFalse(library.requiresAccessibility(for: mode))
        for state in [ModeProfile.Setting.on, .off] {
            mode.switches = [.init(id: "missing", state: .on), .init(id: "tool", state: state)]
            XCTAssertTrue(library.requiresAccessibility(for: mode))
            XCTAssertEqual(library.menuAccessPurpose(for: [mode]), "use your configured app menus")
            XCTAssertEqual(library.menuAccessPurpose(for: [.clashHome, mode]),
                           "change System Proxy and Enhanced Mode in ClashMac and use other app menus")
        }
    }

    func testMenuAccessNamesOnlyConfiguredClashControls() {
        var mode = ModeProfile.home
        mode.enhancedMode = .off
        XCTAssertEqual(SwitchLibrary().menuAccessPurpose(for: [mode]), "change Enhanced Mode in ClashMac")
        mode.enhancedMode = .manual
        mode.systemProxy = .off
        XCTAssertEqual(SwitchLibrary().menuAccessPurpose(for: [mode]), "change System Proxy in ClashMac")
    }

    func testDefaultsShowOnlyTailscaleAndPower() {
        let defaults = ModeConfiguration.defaults.profiles
        let home = overview(defaults, active: .home, status: online)
        XCTAssertEqual(home.rows.map(\.name), ["AC Power", "Tailscale"])
        XCTAssertEqual(home.title, "Home")
        XCTAssertEqual(home.summary, "2 of 2 ready")

        let idle = overview(defaults, active: nil, status: online)
        XCTAssertEqual(idle.summary, "Choose a mode")
        XCTAssertEqual(idle.attentionCount, 0)
        XCTAssertEqual(overview(defaults, active: .home, status: nil).summary, "Checking…")

        let battery = overview(defaults, active: .home, status: EnvironmentStatus(onAC: false, tailscaleConnected: true))
        XCTAssertEqual(battery.summary, "1 of 2 ready · 1 needs attention")
        XCTAssertEqual(battery.rows.first?.menuLabel, "On Battery · target Connected")

        let reconnected = overview(defaults, active: .onTheGo, status: online)
        XCTAssertEqual(reconnected.attentionCount, 0)
        XCTAssertEqual(reconnected.summary, "Active")
        XCTAssertEqual(reconnected.rows.first { $0.name == "Tailscale" }?.detail, "Target Off")
    }

    func testClashMacRowsNeedOptInAndAClashMacReading() {
        let profiles: [ModeProfile] = [.clashHome, .clashOnTheGo]
        let status = EnvironmentStatus(
            onAC: true, tailscaleConnected: true, systemProxy: .other, clashSavedProxy: false,
            clashRuntimeTUN: false, clashSavedTUN: false
        )
        let ready = overview(profiles, active: .clashHome, status: status)
        XCTAssertEqual(ready.rows.map(\.name), ["System Proxy", "AC Power", "Tailscale", "Enhanced Mode"])
        XCTAssertEqual(ready.rows[0].menuLabel, "Other app · target Off")
        XCTAssertEqual(ready.summary, "3 of 4 ready · 1 needs attention")

        let pending = overview(profiles, active: .clashHome, status: online)
        XCTAssertEqual(pending.attentionCount, 0)
        XCTAssertEqual(pending.summary, "2 of 4 ready · 2 not checked")
    }

    func testManySwitchesSeparateUncheckedVerifiedAndTarget() throws {
        let library = try makeLibrary()
        let mode = makeMode()
        var record = SwitchRecord()
        let untouched = overview([mode], active: mode, status: online, library: library, trust: approvals(library))
        XCTAssertEqual(untouched.summary, "2 of 14 ready · 12 not checked")
        XCTAssertEqual(untouched.rows.last?.menuLabel, "Not checked · target On")

        var states = Dictionary(uniqueKeysWithValues: ids.dropLast().map { ($0, SwitchState.on) })
        states["tool-7"] = .off
        states["tool-9"] = .unknown
        record.merge(try makeChecks(library, states))
        let checked = overview([mode], active: mode, status: online, library: library, trust: approvals(library), record: record)
        XCTAssertEqual(checked.rows.prefix(2).map(\.id), ["tool-7", "tool-9"])
        XCTAssertEqual(checked.summary, "11 of 14 ready · 2 need attention · 1 not checked")
        XCTAssertTrue(checked.rows[0].menuLabel.hasPrefix("Off · target On · last verified "))
        XCTAssertTrue(checked.rows[1].menuLabel.hasPrefix("Unknown · target On · checked "))
        let verified = try XCTUnwrap(checked.rows.first { $0.id == "tool-1" })
        XCTAssertNil(verified.targetLabel)
        XCTAssertTrue(verified.menuLabel.hasPrefix("On · last verified "))

        let inactive = overview([mode], active: nil, status: online, library: library, trust: approvals(library), record: record)
        XCTAssertEqual(inactive.attentionCount, 0)
    }

    func testReviewAndBrokenDefinitionsNeedAttentionOnlyWhenUsed() throws {
        var entries = try makeLibrary().entries
        entries[3] = SwitchLibrary.Entry(id: "tool-4", definition: nil, issue: "missing")
        entries.append(try entry("leftover"))
        let library = SwitchLibrary(entries: entries)
        var trust = approvals(library)
        trust.revoke("tool-2")
        trust.revoke("leftover")
        let mode = makeMode()
        let result = overview([.home, mode], active: .home, status: online, library: library, trust: trust)
        XCTAssertEqual(result.rows.prefix(2).map(\.id), ["tool-2", "tool-4"])
        XCTAssertEqual(result.attentionCount, 2)
        XCTAssertTrue(result.rows[0].needsReview)
        XCTAssertFalse(result.rows[0].hasApproval)
        XCTAssertEqual(result.rows[1].issue, "missing")
        XCTAssertEqual(result.rows.first { $0.id == "leftover" }?.standing, .idle)
        XCTAssertEqual(result.summary, "2 of 2 ready · 2 need attention")
    }

    func testSearchAndMenuLimit() throws {
        let extra = try (1...20).map { try entry("extra-\($0)", name: $0 == 20 ? "Café Lights" : nil) }
        let library = SwitchLibrary(entries: try makeLibrary().entries + extra)
        let result = overview([makeMode()], active: nil, status: online, library: library, trust: approvals(library))
        XCTAssertEqual(result.rows.count, 34)
        XCTAssertEqual(result.menuRows.count, SwitchOverview.menuLimit)
        XCTAssertEqual(result.hiddenMenuRowCount, 34 - SwitchOverview.menuLimit)
        XCTAssertEqual(result.rows(matching: " ").count, 34)
        XCTAssertEqual(result.rows(matching: "cafe").map(\.id), ["extra-20"])
        XCTAssertEqual(result.rows(matching: "EXTRA-7").map(\.id), ["extra-7"])
        XCTAssertEqual(result.rows(matching: "nothing").count, 0)
    }

    func testStaleChecksAreDropped() throws {
        let library = try makeLibrary()
        let checks = try makeChecks(library, Dictionary(uniqueKeysWithValues: ids.map { ($0, SwitchState.on) }))
        let first = try definition("tool-1")
        let second = try definition("tool-2")
        var record = SwitchRecord()
        record.merge(checks)
        XCTAssertEqual(record.check(of: first)?.state, .on)
        XCTAssertNil(record.check(of: try definition("tool-1", name: "Edited")))

        var revoked = approvals(library)
        revoked.revoke("tool-1")
        record.keepChecks(for: library, trust: revoked)
        XCTAssertNil(record.check(of: first))
        XCTAssertNotNil(record.check(of: second))

        let edited = SwitchLibrary(entries: [try entry("tool-2", name: "Edited")])
        record.keepChecks(for: edited, trust: approvals(library))
        XCTAssertNil(record.check(of: second))

        record.merge(checks)
        record.invalidate(at: Date().addingTimeInterval(60))
        XCTAssertNil(record.check(of: first))
        record.merge(checks)
        XCTAssertNil(record.check(of: first))
    }

    func testRecorderKeepsResultsFromPartialRuns() throws {
        let definitions = try ids.map { try definition($0) }
        var trust = SwitchTrust()
        definitions.forEach { trust.approve($0) }
        let items = try trust.authorize(definitions.map { SwitchStep(definition: $0, turnOn: true) })
        var states = Dictionary(uniqueKeysWithValues: ids.map { ($0, SwitchState.off) })
        states["tool-3"] = .unknown
        let recorder = SwitchRecorder(FakeDriver(states))
        XCTAssertThrowsError(try SwitchRunner.apply(items, driver: recorder) {})
        XCTAssertEqual(recorder.checks.mapValues(\.state), ["tool-1": .on, "tool-2": .on, "tool-3": .unknown])

        let stuck = FakeDriver(["tool-1": .off])
        stuck.ignoresChanges = true
        let unchanged = SwitchRecorder(stuck)
        XCTAssertThrowsError(try SwitchRunner.apply([items[0]], driver: unchanged) {})
        XCTAssertEqual(unchanged.checks["tool-1"]?.state, .off)
        XCTAssertEqual(unchanged.checks["tool-1"]?.digest, definitions[0].digest)
    }
}
