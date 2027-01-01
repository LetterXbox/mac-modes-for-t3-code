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
        XCTAssertEqual(ModeProfile.home.entrySteps, [.prepare, .activate, .notify])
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
        XCTAssertEqual(ModeProfile.clashHome.entrySteps, [.prepare, .switchClash, .activate, .notify])
        XCTAssertEqual(
            ModeProfile.clashOnTheGo.entrySteps,
            [.prepare, .activate, .notify, .switchClash, .disconnectTailscale]
        )
        var quiet = ModeProfile.clashOnTheGo
        quiet.notify = .none
        XCTAssertEqual(quiet.entrySteps, [.prepare, .switchClash, .activate, .disconnectTailscale])
        quiet.tailscale = .manual
        XCTAssertEqual(quiet.entrySteps, [.prepare, .switchClash, .activate])
    }

    func testExternalSwitchesKeepResumeAndPauseOrder() {
        let music = SwitchSetting(id: "music", state: .off)
        var home = ModeProfile.clashHome
        home.switches = [SwitchSetting(id: "music", state: .manual)]
        XCTAssertEqual(home.entrySteps, ModeProfile.clashHome.entrySteps)
        home.switches = [music]
        XCTAssertEqual(home.entrySteps, [.prepare, .switchClash, .switchExternal, .activate, .notify])
        var onTheGo = ModeProfile.clashOnTheGo
        onTheGo.switches = [music]
        XCTAssertEqual(
            onTheGo.entrySteps,
            [.prepare, .activate, .notify, .switchClash, .switchExternal, .disconnectTailscale]
        )
        let configuration = ModeConfiguration(profiles: [home], departureMinutes: [5])
        XCTAssertNil(configuration.selection(.clashHome))
        XCTAssertNil(configuration.activeProfile(replacing: .clashHome))
    }
}
