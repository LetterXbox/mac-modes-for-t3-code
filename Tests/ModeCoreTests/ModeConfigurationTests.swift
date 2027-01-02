import XCTest
@testable import ModeCore

final class ModeConfigurationTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testSharedCases() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/modes-cases.json"))
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        for (name, value) in try XCTUnwrap(cases["valid"]) {
            let json = try JSONSerialization.data(withJSONObject: value)
            XCTAssertNoThrow(try ModeConfiguration.parse(json), name)
        }
        for (name, value) in try XCTUnwrap(cases["invalid"]) {
            let json = try JSONSerialization.data(withJSONObject: value)
            XCTAssertThrowsError(try ModeConfiguration.parse(json), name) { error in
                XCTAssertTrue(error is ConfigurationError, name)
            }
        }
    }

    func testRepositoryFileMatchesDefaults() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("modes.json"))
        XCTAssertEqual(try ModeConfiguration.parse(data), .defaults)
        XCTAssertEqual(ModeConfiguration.defaults.profiles, [.home, .onTheGo])
        XCTAssertFalse(ModeConfiguration.defaults.usesClashMac)
        XCTAssertEqual(ModeProfile.home.entrySteps, [.prepare, .connectTailscale, .activate, .notify])
        XCTAssertEqual(ModeProfile.onTheGo.entrySteps, [.prepare, .activate, .notify, .disconnectTailscale])
    }

    func testClashMacFileKeepsItsBehavior() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("examples/clashmac.json"))
        let configuration = try ModeConfiguration.parse(data)
        XCTAssertEqual(configuration.profiles, [.clashHome, .clashStablePlace, .clashOnTheGo])
        XCTAssertTrue(configuration.usesClashMac)
        XCTAssertEqual(configuration.profiles.map(\.systemProxy), [.off, .off, .on])
        XCTAssertEqual(configuration.profiles.map(\.enhancedMode), [.off, .on, .off])
        XCTAssertTrue(configuration.profiles.allSatisfy { $0.entrySteps.contains(.switchClash) })
    }

    func testOmittedClashFieldsMeanManual() throws {
        func parse(_ fields: String) throws -> ModeConfiguration {
            let json = #"{"profiles":[{"id":"a","name":"A","symbol":"house","tailscale":"on",\#(fields)"requiresAC":false,"notify":"none"}]}"#
            return try ModeConfiguration.parse(Data(json.utf8))
        }
        let omitted = try parse("")
        XCTAssertEqual(omitted, try parse(#""systemProxy":"manual","enhancedMode":"manual","#))
        XCTAssertFalse(omitted.usesClashMac)
        XCTAssertTrue(try parse(#""systemProxy":"off","#).usesClashMac)
        XCTAssertTrue(omitted.profiles[0].ready(EnvironmentStatus(onAC: false, tailscaleConnected: true)))
        XCTAssertFalse(ModeProfile.clashHome.ready(EnvironmentStatus(onAC: true, tailscaleConnected: true)))
    }

    func testLegacyFileKeepsItsTailscaleSettings() throws {
        let json = #"{"home":"manual","stablePlace":"on","onTheGo":"manual","departureMinutes":[5,45]}"#
        let configuration = try ModeConfiguration.parse(Data(json.utf8))
        var home = ModeProfile.clashHome
        var onTheGo = ModeProfile.clashOnTheGo
        home.tailscale = .manual
        onTheGo.tailscale = .manual
        XCTAssertEqual(configuration.profiles, [home, .clashStablePlace, onTheGo])
        XCTAssertEqual(configuration.departureMinutes, [5, 45])
        XCTAssertEqual(onTheGo.systemProxy, .on)
        XCTAssertEqual(onTheGo.enhancedMode, .off)
        XCTAssertTrue(configuration.usesClashMac)
        XCTAssertTrue(home.needsTailscale)
        XCTAssertFalse(onTheGo.needsTailscale)
    }

    func testReloadAndReset() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var store = ModeConfigurationStore(url: url)
        XCTAssertEqual(store.reload().configuration, .defaults)
        XCTAssertNil(store.reload().issue)

        let custom = #"{"profiles":[{"id":"cafe","name":"Café","symbol":"cup.and.saucer.fill","tailscale":"on","systemProxy":"on","enhancedMode":"off","requiresAC":false,"notify":"none"}]}"#
        try Data(custom.utf8).write(to: url, options: .atomic)
        let valid = try XCTUnwrap(store.reload().configuration)
        XCTAssertEqual(valid.profiles.map(\.name), ["Café"])
        XCTAssertEqual(valid.departureMinutes, ModeConfiguration.defaults.departureMinutes)

        for bad in ["{", "{}", custom.replacingOccurrences(of: #""none""#, with: #""resume""#)] {
            try Data(bad.utf8).write(to: url, options: .atomic)
            let snapshot = store.reload()
            XCTAssertNotNil(snapshot.issue)
            XCTAssertEqual(snapshot.configuration, valid)
            var fresh = ModeConfigurationStore(url: url)
            XCTAssertNil(fresh.reload().configuration)
        }
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(store.reload().configuration, .defaults)
    }

    func testStaleSelectionsAndActiveMode() {
        let shown = ModeProfile.clashHome
        var renamed = shown
        renamed.name = "House"
        var changed = shown
        changed.enhancedMode = .manual

        let unchanged = ModeConfiguration(profiles: [.clashStablePlace, shown], departureMinutes: [5])
        XCTAssertEqual(unchanged.selection(shown), shown)
        XCTAssertEqual(unchanged.activeProfile(replacing: shown), shown)

        let afterRename = ModeConfiguration(profiles: [renamed], departureMinutes: [5])
        XCTAssertNil(afterRename.selection(shown))
        XCTAssertEqual(afterRename.activeProfile(replacing: shown), renamed)

        for profiles in [[changed], [.clashStablePlace]] {
            let configuration = ModeConfiguration(profiles: profiles, departureMinutes: [5])
            XCTAssertNil(configuration.selection(shown))
            XCTAssertNil(configuration.activeProfile(replacing: shown))
        }
    }

    func testEntryOrder() {
        XCTAssertEqual(
            ModeProfile.clashHome.entrySteps,
            [.prepare, .connectTailscale, .activate, .notify, .switchClash]
        )
        XCTAssertEqual(
            ModeProfile.clashOnTheGo.entrySteps,
            [.prepare, .activate, .notify, .disconnectTailscale, .switchClash]
        )
        var quiet = ModeProfile.clashOnTheGo
        quiet.notify = .none
        XCTAssertEqual(quiet.entrySteps, [.prepare, .disconnectTailscale, .switchClash, .activate])
        quiet.tailscale = .manual
        XCTAssertEqual(quiet.entrySteps, [.prepare, .switchClash, .activate])
    }

    func testExternalSwitchesKeepResumeAndPauseOrder() {
        let music = SwitchSetting(id: "music", state: .off)
        var home = ModeProfile.clashHome
        home.switches = [SwitchSetting(id: "music", state: .manual)]
        XCTAssertEqual(home.entrySteps, ModeProfile.clashHome.entrySteps)
        home.switches = [music]
        XCTAssertEqual(
            home.entrySteps,
            [.prepare, .connectTailscale, .switchExternal("music"), .activate, .notify, .switchClash]
        )
        var onTheGo = ModeProfile.clashOnTheGo
        onTheGo.switches = [music]
        XCTAssertEqual(
            onTheGo.entrySteps,
            [.prepare, .activate, .notify, .switchExternal("music"), .disconnectTailscale, .switchClash]
        )
        let configuration = ModeConfiguration(profiles: [home], departureMinutes: [5])
        XCTAssertNil(configuration.selection(.clashHome))
        XCTAssertNil(configuration.activeProfile(replacing: .clashHome))
    }

    func testCustomActionOrderAndConditions() throws {
        var resume = ModeProfile.clashStablePlace
        resume.switches = [
            SwitchSetting(id: "music", state: .off),
            SwitchSetting(id: "focus", state: .on),
            SwitchSetting(id: "ignored", state: .manual),
        ]
        resume.order = [.externalSwitch("focus"), .clashMac, .tailscale, .notify, .externalSwitch("music")]
        XCTAssertTrue(resume.hasCustomOrder)
        XCTAssertTrue(resume.orderWarnings.isEmpty)
        XCTAssertEqual(
            resume.entrySteps,
            [
                .prepare,
                .switchExternal("focus"),
                .switchClash,
                .connectTailscale,
                .activate,
                .notify,
                .switchExternal("music"),
            ]
        )

        XCTAssertEqual(resume.conditionsExpected(beforeStepAt: 1, completed: [.prepare]), [.power])
        XCTAssertEqual(resume.conditionsExpected(beforeStepAt: 2, completed: [.prepare]), [.power])
        XCTAssertEqual(
            resume.conditionsExpected(beforeStepAt: 3, completed: [.prepare, .switchClash]),
            [.power, .systemProxy, .enhancedMode]
        )
        XCTAssertEqual(
            resume.conditionsExpected(beforeStepAt: 5, completed: [.prepare, .switchClash, .connectTailscale]),
            ModeProfile.allConditions
        )

        let pauseWithTailscaleOn = ModeProfile(
            id: "pauseOn", name: "Pause On", symbol: "bolt", tailscale: .on,
            systemProxy: .off, enhancedMode: .off, requiresAC: true, notify: .pause,
            switches: [SwitchSetting(id: "music", state: .off)]
        )
        XCTAssertEqual(
            pauseWithTailscaleOn.entrySteps,
            [.prepare, .activate, .connectTailscale, .notify, .switchExternal("music"), .switchClash]
        )
        XCTAssertEqual(
            pauseWithTailscaleOn.conditionsExpected(beforeStepAt: 4, completed: [.prepare, .activate]),
            [.power, .tailscale]
        )
        XCTAssertEqual(
            pauseWithTailscaleOn.conditionsExpected(beforeStepAt: 5, completed: [.prepare, .activate]),
            [.power, .tailscale]
        )

        var pauseBeforeTailscale = pauseWithTailscaleOn
        pauseBeforeTailscale.order = [.externalSwitch("music"), .clashMac, .tailscale, .notify]
        XCTAssertEqual(
            pauseBeforeTailscale.conditionsExpected(beforeStepAt: 2, completed: [.prepare, .activate]),
            [.power]
        )
        XCTAssertEqual(
            pauseBeforeTailscale.conditionsExpected(beforeStepAt: 3, completed: [.prepare, .activate]),
            [.power]
        )

        var clashLast = ModeProfile.clashStablePlace
        XCTAssertFalse(clashLast.hasCustomOrder)
        XCTAssertEqual(
            clashLast.conditionsExpected(beforeStepAt: 3, completed: [.prepare, .connectTailscale, .activate]),
            [.power, .tailscale]
        )
        let onlineBeforeClash = EnvironmentStatus(
            onAC: true, tailscaleConnected: true, systemProxy: .clashMac,
            clashSavedProxy: true, clashRuntimeTUN: false, clashSavedTUN: false
        )
        XCTAssertTrue(clashLast.ready(onlineBeforeClash, checking: [.power, .tailscale]))
        XCTAssertFalse(clashLast.ready(onlineBeforeClash))

        clashLast.order = clashLast.defaultOrder
        XCTAssertFalse(clashLast.hasCustomOrder)
        let configExplicit = ModeConfiguration(profiles: [clashLast], departureMinutes: [30])
        XCTAssertEqual(configExplicit.activeProfile(replacing: .clashStablePlace), clashLast)
        XCTAssertNil(configExplicit.selection(.clashStablePlace))

        var reordered = ModeProfile.clashStablePlace
        reordered.order = [.tailscale, .clashMac, .notify]
        let configReordered = ModeConfiguration(profiles: [reordered], departureMinutes: [30])
        XCTAssertNil(configReordered.activeProfile(replacing: .clashStablePlace))
    }

    func testOrderWarnings() {
        XCTAssertTrue(ModeProfile.home.orderWarnings.isEmpty)
        XCTAssertTrue(ModeProfile.onTheGo.orderWarnings.isEmpty)
        XCTAssertTrue(ModeProfile.clashStablePlace.orderWarnings.isEmpty)
        XCTAssertTrue(ModeProfile.clashOnTheGo.orderWarnings.isEmpty)

        var pauseAfterTailscale = ModeProfile.clashOnTheGo
        pauseAfterTailscale.order = [.tailscale, .notify, .clashMac]
        XCTAssertEqual(pauseAfterTailscale.orderWarnings.count, 1)
        XCTAssertTrue(pauseAfterTailscale.orderWarnings[0].contains("Pause runs after Tailscale disconnects"))

        var resumeBeforeTailscale = ModeProfile.clashHome
        resumeBeforeTailscale.order = [.notify, .tailscale, .clashMac]
        XCTAssertEqual(resumeBeforeTailscale.orderWarnings.count, 1)
        XCTAssertTrue(resumeBeforeTailscale.orderWarnings[0].contains("Resume runs before Tailscale connects"))

        var pauseBeforeConnect = ModeProfile(
            id: "hybrid", name: "Hybrid", symbol: "bolt", tailscale: .on,
            requiresAC: false, notify: .pause, order: [.notify, .tailscale]
        )
        XCTAssertEqual(pauseBeforeConnect.orderWarnings.count, 1)
        XCTAssertTrue(pauseBeforeConnect.orderWarnings[0].contains("Pause runs before Tailscale connects"))
        pauseBeforeConnect.order = [.tailscale, .notify]
        XCTAssertTrue(pauseBeforeConnect.orderWarnings.isEmpty)
    }

    func testStoreSaveRoundTripPermissionsAndConflictDetection() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacModesConfigTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("nested/modes.json")
        var store = ModeConfigurationStore(url: url)
        XCTAssertEqual(store.reload().configuration, .defaults)

        var reorderedHome = ModeProfile.home
        reorderedHome.order = [.notify, .tailscale]
        let updated = ModeConfiguration(profiles: [reorderedHome, .onTheGo], departureMinutes: [30, 60, 120, 180])
        try store.save(updated, expected: .defaults)
        XCTAssertEqual(store.reload().configuration, updated)

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let encoded = try updated.encodedData()
        XCTAssertEqual(try ModeConfiguration.parse(encoded), updated)

        let external = #"{"profiles":[{"id":"cafe","name":"Café","symbol":"cup.and.saucer.fill","tailscale":"on","requiresAC":false,"notify":"none"}]}"#
        try Data(external.utf8).write(to: url, options: .atomic)
        XCTAssertThrowsError(try store.save(.defaults, expected: updated)) { error in
            XCTAssertTrue(error is ConfigurationError)
        }
        XCTAssertEqual(store.reload().configuration?.profiles.map(\.id), ["cafe"])

        try Data("{broken".utf8).write(to: url, options: .atomic)
        XCTAssertThrowsError(try store.save(.defaults, expected: nil))
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "{broken")

        let legacy = #"{"home":"on","stablePlace":"on","onTheGo":"off","departureMinutes":[15]}"#
        try Data(legacy.utf8).write(to: url, options: .atomic)
        let loadedLegacy = try XCTUnwrap(store.reload().configuration)
        var customClash = loadedLegacy.profiles[0]
        customClash.order = [.clashMac, .tailscale, .notify]
        let upgraded = ModeConfiguration(
            profiles: [customClash, loadedLegacy.profiles[1], loadedLegacy.profiles[2]],
            departureMinutes: loadedLegacy.departureMinutes
        )
        try store.save(upgraded, expected: loadedLegacy)
        XCTAssertEqual(store.reload().configuration, upgraded)

        let target = dir.appendingPathComponent("real.json")
        try Data(external.utf8).write(to: target)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertThrowsError(try store.save(.defaults, expected: nil))
    }
}
