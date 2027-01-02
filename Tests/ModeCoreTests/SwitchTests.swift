import XCTest
@testable import ModeCore

final class FakeDriver: SwitchDriver, @unchecked Sendable {
    var states: [String: SwitchState]
    var ignoresChanges = false
    var breaks: [String: String] = [:]
    private(set) var changes: [String] = []
    private(set) var checks: [String] = []

    init(_ states: [String: SwitchState]) {
        self.states = states
    }

    func state(_ item: TrustedSwitch) throws -> SwitchState {
        checks.append(item.definition.id)
        return states[item.definition.id] ?? .unknown
    }

    func set(_ item: TrustedSwitch) throws {
        changes.append(item.definition.id)
        guard !ignoresChanges else { return }
        states[item.definition.id] = item.turnOn ? .on : .off
        if let other = breaks[item.definition.id] { states[other] = .unknown }
    }
}

final class SwitchTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func app(_ id: String, name: String? = nil, timeout: Int = 1) throws -> SwitchDefinition {
        let json = #"{"name":"\#(name ?? id)","type":"app","bundleID":"com.example.\#(id)","timeoutSeconds":\#(timeout)}"#
        return try SwitchDefinition.parse(Data(json.utf8), id: id)
    }

    private func write(_ json: String, _ id: String) throws {
        try Data(json.utf8).write(to: folder.appendingPathComponent("\(id).json"))
    }

    private func profile(_ switches: [SwitchSetting]) -> ModeProfile {
        var profile = ModeProfile.home
        profile.switches = switches
        return profile
    }

    private func trusted(_ steps: [(SwitchDefinition, Bool)]) throws -> [TrustedSwitch] {
        var trust = SwitchTrust()
        steps.forEach { trust.approve($0.0) }
        return try trust.authorize(steps.map { SwitchStep(definition: $0.0, turnOn: $0.1) })
    }

    func testSharedCases() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/switch-cases.json"))
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        for (name, value) in try XCTUnwrap(cases["valid"]) {
            let json = try JSONSerialization.data(withJSONObject: value)
            XCTAssertNoThrow(try SwitchDefinition.parse(json, id: "sample"), name)
        }
        for (name, value) in try XCTUnwrap(cases["invalid"]) {
            let json = try JSONSerialization.data(withJSONObject: value)
            XCTAssertThrowsError(try SwitchDefinition.parse(json, id: "sample"), name) { error in
                XCTAssertTrue(error is ConfigurationError, name)
            }
        }
    }

    func testExamplesLoadWithoutApproval() throws {
        let examples = root.appendingPathComponent("examples")
        let configuration = try ModeConfiguration.parse(Data(contentsOf: examples.appendingPathComponent("modes.json")))
        let library = SwitchLibrary.load(configuration.switchIDs, from: examples.appendingPathComponent("switches"))
        XCTAssertEqual(library.entries.map(\.id), ["music", "screenshot-thumbnail", "work-focus", "simulator-keyboard"])
        for entry in library.entries {
            XCTAssertNil(entry.issue, entry.id)
            XCTAssertFalse(SwitchTrust().allows(try XCTUnwrap(entry.definition)))
        }
        let focus = try XCTUnwrap(configuration.profiles.first { $0.id == "focus" })
        let steps = try library.steps(for: focus)
        XCTAssertEqual(steps.map(\.definition.id), ["music", "screenshot-thumbnail", "work-focus"])
        XCTAssertEqual(steps.map(\.turnOn), [false, false, true])
        XCTAssertThrowsError(try SwitchTrust().authorize(steps))

        var reordered = focus
        reordered.order = [.externalSwitch("work-focus"), .externalSwitch("music"), .externalSwitch("screenshot-thumbnail")]
        let reorderedSteps = try library.steps(for: reordered)
        XCTAssertEqual(reorderedSteps.map(\.definition.id), ["work-focus", "music", "screenshot-thumbnail"])
        XCTAssertEqual(reorderedSteps.map(\.turnOn), [true, false, false])
    }

    func testMissingAndInvalidDefinitionsNeverReuseEarlierOnes() throws {
        let music = #"{"name":"Music","type":"app","bundleID":"com.apple.Music"}"#
        let used = profile([SwitchSetting(id: "music", state: .on), SwitchSetting(id: "absent", state: .manual)])
        try write(music, "music")
        XCTAssertEqual(try SwitchLibrary.load(["music", "absent"], from: folder).steps(for: used).count, 1)
        try write("{", "music")
        XCTAssertThrowsError(try SwitchLibrary.load(["music"], from: folder).steps(for: used))
        let url = folder.appendingPathComponent("music.json")
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try SwitchLibrary.load(["music"], from: folder).steps(for: used))
        try write(music, "other")
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: folder.appendingPathComponent("other.json"))
        XCTAssertThrowsError(try SwitchLibrary.load(["music"], from: folder).steps(for: used))
        XCTAssertNotNil(SwitchLibrary.load(["../music"], from: folder).entries[0].issue)
        XCTAssertThrowsError(try SwitchLibrary().steps(for: used))
    }

    func testApprovalIsBoundToExactDefinition() throws {
        let original = try app("music")
        var trust = SwitchTrust()
        XCTAssertThrowsError(try trust.authorize([SwitchStep(definition: original, turnOn: true)]))
        trust.approve(original)
        XCTAssertTrue(trust.allows(original))
        XCTAssertFalse(trust.allows(try app("music", name: "Renamed")))
        XCTAssertFalse(trust.allows(try app("other", name: "music")))

        let url = folder.appendingPathComponent("trust/switch-trust.json")
        let store = SwitchTrustStore(fileURL: url)
        XCTAssertEqual(try store.load(), SwitchTrust())
        try store.save(trust)
        XCTAssertEqual(try store.load(), trust)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        trust.revoke("music")
        XCTAssertFalse(trust.allows(original))
        try Data("{}".utf8).write(to: url)
        XCTAssertThrowsError(try store.load())
    }

    func testReviewShowsEveryLiteralAction() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("examples/switches/screenshot-thumbnail.json"))
        let definition = try SwitchDefinition.parse(data, id: "screenshot-thumbnail")
        let arguments = #""com.apple.screencapture","show-thumbnail""#
        for line in [
            #"On: ["/usr/bin/defaults","write",\#(arguments),"-bool","true"]"#,
            #"Off: ["/usr/bin/defaults","write",\#(arguments),"-bool","false"]"#,
            #"Status: ["/usr/bin/defaults","read",\#(arguments)]"#,
            definition.digest,
        ] {
            XCTAssertTrue(definition.reviewText.contains(line), line)
        }
    }

    func testRunnerSkipsSatisfiedAndConfirmsInOrder() throws {
        let driver = FakeDriver(["a": .on, "b": .off, "c": .on])
        var guards = 0
        let items = try trusted([(app("a"), true), (app("b"), true), (app("c"), false)])
        try SwitchRunner.apply(items, driver: driver) { guards += 1 }
        XCTAssertEqual(driver.changes, ["b", "c"])
        XCTAssertEqual(guards, 2)
        XCTAssertNoThrow(try SwitchRunner.verify(items, driver: driver))
        driver.states["a"] = .off
        XCTAssertThrowsError(try SwitchRunner.verify(items, driver: driver))
    }

    func testRunnerStopsOnUnknownUnconfirmedOrBlockedChanges() throws {
        let items = try trusted([(app("a"), true), (app("b"), true)])
        let unknown = FakeDriver(["b": .off])
        XCTAssertThrowsError(try SwitchRunner.apply(items, driver: unknown) {}) {
            XCTAssertEqual($0 as? SwitchError, .unknownState("a"))
        }
        XCTAssertEqual(unknown.changes, [])
        XCTAssertEqual(unknown.checks, ["a"])

        let stuck = FakeDriver(["a": .off, "b": .off])
        stuck.ignoresChanges = true
        XCTAssertThrowsError(try SwitchRunner.apply(items, driver: stuck) {}) {
            XCTAssertEqual($0 as? SwitchError, .notConfirmed("a", turnOn: true))
        }
        XCTAssertEqual(stuck.changes, ["a"])

        let blocked = FakeDriver(["a": .off, "b": .off])
        XCTAssertThrowsError(try SwitchRunner.apply(items, driver: blocked) { throw SwitchError.notApproved("a") })
        XCTAssertEqual(blocked.changes, [])

        let conflicting = FakeDriver(["a": .off, "b": .off])
        conflicting.breaks = ["b": "a"]
        XCTAssertThrowsError(try SwitchRunner.apply(items, driver: conflicting) {})
    }

    func testStatusMatching() throws {
        func command(_ status: String) throws -> CommandSwitch {
            let json = #"{"name":"Tool","type":"command","status":\#(status),"on":["/opt/tool"],"off":["/opt/tool"]}"#
            guard case .command(let command) = try SwitchDefinition.parse(Data(json.utf8), id: "tool").mechanism else {
                throw SwitchError.unknownState("tool")
            }
            return command
        }
        let text = try command(#"{"command":["/opt/tool"],"on":{"output":"Connected"},"off":{"output":"Disconnected"}}"#)
        XCTAssertEqual(text.state(exitCode: 0, output: Data("Connected\n".utf8)), .on)
        XCTAssertEqual(text.state(exitCode: 0, output: Data("Disconnected".utf8)), .off)
        XCTAssertEqual(text.state(exitCode: 0, output: Data("Not Connected".utf8)), .unknown)
        XCTAssertEqual(text.state(exitCode: 1, output: Data("Connected".utf8)), .unknown)
        XCTAssertEqual(text.state(exitCode: 0, output: Data([0xFF])), .unknown)

        let code = try command(#"{"command":["/opt/tool"],"on":{"exitCode":0},"off":{"exitCode":3}}"#)
        XCTAssertEqual(code.state(exitCode: 0, output: Data()), .on)
        XCTAssertEqual(code.state(exitCode: 3, output: Data()), .off)
        XCTAssertEqual(code.state(exitCode: 1, output: Data()), .unknown)

        let field = try command(
            #"{"command":["/opt/tool"],"field":["a","b"],"on":{"output":"true"},"off":{"output":"0"}}"#
        )
        XCTAssertEqual(field.state(exitCode: 0, output: Data(#"{"a":{"b":true}}"#.utf8)), .on)
        XCTAssertEqual(field.state(exitCode: 0, output: Data(#"{"a":{"b":0}}"#.utf8)), .off)
        XCTAssertEqual(field.state(exitCode: 0, output: Data(#"{"a":{"b":false}}"#.utf8)), .unknown)
        XCTAssertEqual(field.state(exitCode: 0, output: Data("true".utf8)), .unknown)

        XCTAssertEqual(SwitchState.menuMark("✓"), .on)
        XCTAssertEqual(SwitchState.menuMark(""), .off)
        XCTAssertEqual(SwitchState.menuMark("-"), .unknown)
        XCTAssertEqual(SwitchState.menuMark(nil), .unknown)
    }

    func testCommandsAreLiteralAndBounded() throws {
        let literal = "$HOME `id` ; echo *"
        let echo = try CommandRunner.run(["/bin/echo", literal], timeoutSeconds: 5, capturesOutput: true)
        XCTAssertEqual(echo.exitCode, 0)
        XCTAssertEqual(String(decoding: echo.output, as: UTF8.self), literal + "\n")
        let silent = try CommandRunner.run(["/bin/echo", literal], timeoutSeconds: 5, capturesOutput: false)
        XCTAssertTrue(silent.output.isEmpty)
        XCTAssertEqual(try CommandRunner.run(["/usr/bin/false"], timeoutSeconds: 5, capturesOutput: false).exitCode, 1)

        let started = Date()
        XCTAssertThrowsError(try CommandRunner.run(["/bin/sleep", "30"], timeoutSeconds: 1, capturesOutput: true)) {
            XCTAssertEqual($0 as? CommandRunner.Failure, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertThrowsError(try CommandRunner.run(["/usr/bin/yes"], timeoutSeconds: 10, capturesOutput: true)) {
            XCTAssertEqual($0 as? CommandRunner.Failure, .outputTooLarge)
        }
    }

    func testCommandsGetAMinimalEnvironment() throws {
        setenv("MACMODES_TEST_SECRET", "hidden", 1)
        defer { unsetenv("MACMODES_TEST_SECRET") }
        let tool = folder.appendingPathComponent("tool")
        try Data("#!/bin/sh\n/usr/bin/env\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let result = try CommandRunner.run([tool.path], timeoutSeconds: 5, capturesOutput: true)
        let output = String(decoding: result.output, as: UTF8.self)
        XCTAssertTrue(output.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        XCTAssertFalse(output.contains("MACMODES_TEST_SECRET"))
    }

    func testUnsafeExecutablesAreRejected() throws {
        let tool = folder.appendingPathComponent("tool")
        XCTAssertNotNil(CommandRunner.executableIssue(tool.path))
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        for (mode, allowed) in [(0o600, false), (0o700, true), (0o755, true), (0o777, false), (0o4755, false)] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: tool.path)
            XCTAssertEqual(CommandRunner.executableIssue(tool.path) == nil, allowed, String(mode, radix: 8))
        }
        XCTAssertNotNil(CommandRunner.executableIssue(folder.path))
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/zsh")
        XCTAssertNotNil(CommandRunner.executableIssue(link.path))
    }
}
