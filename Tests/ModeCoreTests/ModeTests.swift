import XCTest
@testable import ModeCore

final class ModeTests: XCTestCase {
    private let sampleEnv = "00000000-0000-4000-8000-000000000001"
    private let otherEnv = "00000000-0000-4000-8000-000000000099"
    private var sampleURL: String { "t3-thread://v2/\(sampleEnv)/mcp:launch:ab123" }

    func testRecipientLinkParsing() {
        let markdown = Recipient("[Coordinator](\(sampleURL))\n")
        XCTAssertEqual(markdown?.url, sampleURL)
        XCTAssertEqual(markdown?.environmentID, sampleEnv)
        XCTAssertEqual(markdown?.threadID, "mcp:launch:ab123")
        XCTAssertEqual(markdown?.suggestedTitle, "Coordinator")

        let plain = Recipient(sampleURL)
        XCTAssertEqual(plain?.url, sampleURL)
        XCTAssertNil(plain?.suggestedTitle)

        let encoded = sampleURL.replacingOccurrences(of: ":", with: "%3A", range: sampleURL.range(of: "mcp:"))
        XCTAssertEqual(Recipient(encoded)?.url, sampleURL)

        let hostedURL = "https://app.t3.codes/threads/\(sampleEnv)/mcp%3Alaunch%3Aab123"
        let hosted = Recipient.extractLinkIdentity(hostedURL)
        XCTAssertEqual(hosted?.environmentID, sampleEnv)
        XCTAssertEqual(hosted?.threadID, "mcp:launch:ab123")

        let hostedRecipient = Recipient(hostedURL, allowedEnvironmentID: sampleEnv)
        XCTAssertEqual(hostedRecipient?.url, sampleURL)
        XCTAssertEqual(hostedRecipient?.environmentID, sampleEnv)
        XCTAssertEqual(hostedRecipient?.threadID, "mcp:launch:ab123")

        let hostedUnencoded = Recipient("https://app.t3.codes/threads/\(sampleEnv)/mcp:launch:ab123/")
        XCTAssertEqual(hostedUnencoded?.url, sampleURL)

        let hostedMarkdown = Recipient("[Worker](\(hostedURL))")
        XCTAssertEqual(hostedMarkdown?.url, sampleURL)
        XCTAssertEqual(hostedMarkdown?.suggestedTitle, "Worker")
        XCTAssertNil(Recipient(hostedURL, allowedEnvironmentID: otherEnv))

        XCTAssertNotNil(Recipient(sampleURL, allowedEnvironmentID: sampleEnv))
        XCTAssertNil(Recipient(sampleURL, allowedEnvironmentID: otherEnv))

        let invalidInputs = [
            sampleURL + "%0A",
            sampleURL + "';exit",
            sampleURL + "$USER",
            sampleURL + "/extra",
            sampleURL + "?query=1",
            sampleURL + "%20",
            "https://example.com/thread/1",
            "https://app.t3.codes/threads//\(sampleEnv)/mcp:launch:ab123",
            "https://app.t3.codes/threads/\(sampleEnv)/mcp:launch:ab123?foo=bar",
            "https://app.t3.codes/threads/\(sampleEnv)/mcp:launch:ab123#frag",
            "https://app.t3.codes/threads/\(sampleEnv)/bad%2Fslash",
            "t3-thread://v2/-bad/abc",
            "t3-thread://v2/\(sampleEnv)/-bad",
            "t3-thread://v2/\(sampleEnv)/",
        ]
        for bad in invalidInputs {
            XCTAssertNil(Recipient(bad), "Expected invalid link to be rejected: \(bad)")
        }
    }

    func testThreadInspectionAndSendReceiptGuards() throws {
        let target = try XCTUnwrap(Recipient(sampleURL))
        let baseJSON = #"{"thread":{"threadId":"mcp:launch:ab123","title":"Release Ops","link":"https://app.t3.codes/threads/00000000-0000-4000-8000-000000000001/mcp%3Alaunch%3Aab123","pendingRequestCount":0,"archived":false,"status":"completed"},"error":null}"#

        for status in ["completed", "idle", "interrupted", "failed", "cancelled"] {
            let payload = baseJSON.replacingOccurrences(of: "completed", with: status)
            let inspection = try target.inspectThreadJSON(Data(payload.utf8)).get()
            XCTAssertEqual(inspection.environmentID, sampleEnv)
            XCTAssertEqual(inspection.title, "Release Ops")
            XCTAssertTrue(inspection.isSafeToSend)
            XCTAssertNil(inspection.blockReason)
        }

        let blockedPayloads: [(String, String)] = [
            ("completed", "waiting"),
            ("completed", "running"),
            ("completed", "queued"),
            ("completed", "starting"),
            ("false", "true"),
            (":0", ":1"),
        ]
        for (old, new) in blockedPayloads {
            let payload = baseJSON.replacingOccurrences(of: old, with: new)
            let inspection = try target.inspectThreadJSON(Data(payload.utf8)).get()
            XCTAssertFalse(inspection.isSafeToSend, "Expected \(old)->\(new) to be blocked")
            XCTAssertNotNil(inspection.blockReason)
        }

        let mismatchedID = baseJSON.replacingOccurrences(of: "ab123", with: "wrong")
        XCTAssertEqual(target.inspectThreadJSON(Data(mismatchedID.utf8)), .failure(.threadIDMismatch))

        let mismatchedEnv = baseJSON.replacingOccurrences(of: sampleEnv, with: otherEnv)
        XCTAssertEqual(target.inspectThreadJSON(Data(mismatchedEnv.utf8)), .failure(.environmentMismatch))

        let missingEnv = #"{"thread":{"threadId":"mcp:launch:ab123","title":"Release Ops","pendingRequestCount":0,"archived":false,"status":"completed"},"error":null}"#
        XCTAssertEqual(target.inspectThreadJSON(Data(missingEnv.utf8)), .failure(.missingEnvironmentIdentity))

        let remoteErr = #"{"thread":null,"error":"Thread not found"}"#
        XCTAssertEqual(target.inspectThreadJSON(Data(remoteErr.utf8)), .failure(.remoteError("Thread not found")))

        for delivery in ["started", "queued", "steered", "restarted"] {
            let receipt = #"{"threadId":"mcp:launch:ab123","link":"https://app.t3.codes/threads/00000000-0000-4000-8000-000000000001/mcp%3Alaunch%3Aab123","messageId":"msg-1","runId":"run-1","delivery":"\#(delivery)"}"#
            XCTAssertEqual(
                target.verifySendJSON(Data(receipt.utf8)),
                .delivered(delivery: delivery, messageID: "msg-1", runID: "run-1")
            )
        }

        let answered = #"{"threadId":"mcp:launch:ab123","requestId":"req-1","delivery":"answered"}"#
        XCTAssertEqual(target.verifySendJSON(Data(answered.utf8)), .answeredPendingQuestion(requestID: "req-1"))

        let unverifiedReceipts = [
            "",
            "{}",
            #"{"error":null}"#,
            #"{"threadId":"mcp:launch:ab123","delivery":"queued"}"#,
            #"{"threadId":"mcp:launch:ab123","messageId":"msg-1","runId":"run-1","delivery":"unknown"}"#,
            #"{"threadId":"other","messageId":"msg-1","runId":"run-1","delivery":"queued"}"#,
            #"{"threadId":"mcp:launch:ab123","link":"https://app.t3.codes/threads/00000000-0000-4000-8000-000000000099/mcp%3Alaunch%3Aab123","messageId":"msg-1","runId":"run-1","delivery":"queued"}"#,
            #"{"threadId":"mcp:launch:ab123","messageId":"msg-1","runId":"run-1","delivery":"queued","error":"failed"}"#,
        ]
        for bad in unverifiedReceipts {
            if case .unverified = target.verifySendJSON(Data(bad.utf8)) {
                continue
            }
            XCTFail("Expected unverified for receipt: \(bad)")
        }
    }

    func testFirstResumeWithoutPriorPauseAndHistory() throws {
        let recipient = try XCTUnwrap(Recipient("[Coordinator](\(sampleURL))"))
        var entry = ThreadEntry(recipient)
        XCTAssertEqual(entry.title, "Coordinator")

        XCTAssertTrue(entry.needs(.resume))
        XCTAssertTrue(entry.needs(.pause))
        XCTAssertTrue(entry.needs(.resume, allowedEnvironmentID: sampleEnv))
        XCTAssertFalse(entry.needs(.resume, allowedEnvironmentID: otherEnv))

        entry.markDelivered(.resume)
        entry = try JSONDecoder().decode(ThreadEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertFalse(entry.needs(.resume))
        XCTAssertTrue(entry.needs(.pause))

        entry.markDelivered(.pause)
        XCTAssertFalse(entry.needs(.pause))
        XCTAssertTrue(entry.needs(.resume))

        entry.selected = false
        XCTAssertFalse(entry.needs(.resume))
        entry.selected = true

        entry.markUncertain()
        XCTAssertFalse(entry.needs(.resume))
        XCTAssertFalse(entry.needs(.pause))

        entry.resetDeliveryState()
        XCTAssertTrue(entry.needs(.resume))
        XCTAssertTrue(entry.needs(.pause))
    }

    func testModesReadinessDriftAndMenuBarIcons() {
        let offline = EnvironmentStatus(
            onAC: false,
            tailscaleConnected: false,
            systemProxy: .other,
            clashSavedProxy: nil,
            clashRuntimeTUN: nil,
            clashSavedTUN: nil
        )
        XCTAssertEqual(MenuBarIconState.resolve(activeMode: nil, isSwitching: false, status: offline), .unset)
        XCTAssertEqual(MenuBarIconState.resolve(activeMode: .clashStablePlace, isSwitching: true, status: offline), .switching)
        XCTAssertEqual(MenuBarIconState.resolve(activeMode: .clashOnTheGo, isSwitching: false, status: nil), .active(.clashOnTheGo))
        XCTAssertEqual(
            MenuBarIconState.resolve(activeMode: .clashOnTheGo, isSwitching: false, status: offline),
            .drifted(.clashOnTheGo, ["System Proxy on", "Enhanced Mode off"])
        )

        let manual = ModeProfile(
            id: "manual", name: "Manual", symbol: "hand.raised", tailscale: .off,
            systemProxy: .manual, enhancedMode: .manual, requiresAC: false, notify: .none
        )
        XCTAssertTrue(manual.ready(offline))
        XCTAssertNil(manual.deliveryKind)
        XCTAssertEqual(MenuBarIconState.resolve(activeMode: manual, isSwitching: false, status: offline), .active(manual))

        let travelling = EnvironmentStatus(
            onAC: false,
            tailscaleConnected: true,
            systemProxy: .clashMac,
            clashSavedProxy: true,
            clashRuntimeTUN: false,
            clashSavedTUN: false
        )
        XCTAssertTrue(ModeProfile.clashOnTheGo.ready(travelling))

        func ipv4(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
            (a << 24) | (b << 16) | (c << 8) | d
        }
        XCTAssertTrue(TailscaleAddress.isTailscaleIPv4(ipv4(100, 64, 0, 1)))
        XCTAssertTrue(TailscaleAddress.isTailscaleIPv4(ipv4(100, 100, 100, 100)))
        XCTAssertTrue(TailscaleAddress.isTailscaleIPv4(ipv4(100, 127, 255, 254)))
        XCTAssertFalse(TailscaleAddress.isTailscaleIPv4(ipv4(100, 63, 255, 255)))
        XCTAssertFalse(TailscaleAddress.isTailscaleIPv4(ipv4(100, 128, 0, 0)))
        XCTAssertFalse(TailscaleAddress.isTailscaleIPv4(ipv4(198, 18, 0, 1)))

        XCTAssertTrue(TailscaleAddress.isTailscaleIPv6([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]))
        XCTAssertFalse(TailscaleAddress.isTailscaleIPv6([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]))
        XCTAssertFalse(TailscaleAddress.isTailscaleIPv6([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]))

        for mode in [ModeProfile.clashHome, .clashStablePlace] {
            let target = mode == .clashStablePlace
            for bits in 0..<32 {
                let status = EnvironmentStatus(
                    onAC: bits & 1 != 0,
                    tailscaleConnected: bits & 2 != 0,
                    systemProxy: bits & 4 != 0 ? .off : .clashMac,
                    clashSavedProxy: bits & 4 == 0,
                    clashRuntimeTUN: bits & 8 != 0 ? target : !target,
                    clashSavedTUN: bits & 16 != 0 ? target : !target
                )
                XCTAssertEqual(mode.ready(status), bits == 31)
                let icon = MenuBarIconState.resolve(activeMode: mode, isSwitching: false, status: status)
                if bits == 31 {
                    XCTAssertEqual(icon, .active(mode))
                } else {
                    XCTAssertTrue(icon.isWarning)
                    XCTAssertFalse(mode.driftIssues(status).isEmpty)
                }
            }
        }
    }

    func testResumeAlwaysNeedsPowerAndTailscale() {
        let profile = ModeProfile(
            id: "test", name: "Test", symbol: "bolt", tailscale: .manual,
            systemProxy: .manual, enhancedMode: .manual, requiresAC: false, notify: .resume
        )
        for bits in 0..<4 {
            let status = EnvironmentStatus(
                onAC: bits & 1 != 0, tailscaleConnected: bits & 2 != 0, systemProxy: .off,
                clashSavedProxy: false, clashRuntimeTUN: nil, clashSavedTUN: nil
            )
            XCTAssertEqual(profile.ready(status), bits == 3)
        }
    }

    func testConnectionSettingsValidationAndSSHArguments() throws {
        var settings = ConnectionSettings()
        XCTAssertFalse(settings.isConfigured)
        XCTAssertThrowsError(try settings.sshShowArguments(threadID: "abc123"))

        settings.sshTarget = "t3-server"
        settings.sshHostName = "100.64.0.10"
        settings.remoteT3Path = "~/.local/bin/t3"
        settings.allowedEnvironmentID = sampleEnv
        XCTAssertTrue(settings.isConfigured)
        XCTAssertNil(settings.validationError)

        let showArgs = try settings.sshShowArguments(threadID: "mcp:launch:ab123")
        XCTAssertTrue(showArgs.contains("StrictHostKeyChecking=yes"))
        XCTAssertTrue(showArgs.contains("BatchMode=yes"))
        XCTAssertTrue(showArgs.contains("HostName=100.64.0.10"))
        XCTAssertEqual(
            Array(showArgs.suffix(9)),
            ["--", "t3-server", "~/.local/bin/t3", "thread", "show", "mcp:launch:ab123", "--messages", "0", "--json"]
        )

        let sendArgs = try settings.sshSendArguments(threadID: "mcp:launch:ab123")
        XCTAssertEqual(
            Array(sendArgs.suffix(8)),
            ["--", "t3-server", "~/.local/bin/t3", "thread", "send", "mcp:launch:ab123", "-", "--json"]
        )

        for kind in [DeliveryKind.pause, .resume] {
            let message = settings.renderedMessage(kind, modeName: "Night Shift")
            XCTAssertTrue(message.hasPrefix("Mac Modes — Night Shift."))
            XCTAssertFalse(message.contains("{mode}"))
            XCTAssertTrue(message.contains("Mac that sent this message"))
        }

        for badTarget in ["-oProxyCommand=id", "host;id", "user@host name", "host\nid"] {
            var bad = settings
            bad.sshTarget = badTarget
            XCTAssertNotNil(bad.validationError, "Should reject target: \(badTarget)")
            XCTAssertThrowsError(try bad.sshShowArguments(threadID: "abc123"))
        }
        for badHost in ["-bad", "1.2.3.4;id", "host name"] {
            var bad = settings
            bad.sshHostName = badHost
            XCTAssertNotNil(bad.validationError, "Should reject host: \(badHost)")
        }
        for badPath in ["../t3", "/usr/bin/t3;id", "/bin/t3 --flag", "-t3"] {
            var bad = settings
            bad.remoteT3Path = badPath
            XCTAssertNotNil(bad.validationError, "Should reject path: \(badPath)")
        }
        XCTAssertThrowsError(try settings.sshSendArguments(threadID: "bad;id"))
    }

    func testStateStorePermissionsAndRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacModesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("nested/state.json")
        let store = StateStore(fileURL: fileURL)
        XCTAssertEqual(try store.load(), AppState())

        var state = AppState()
        state.settings.sshTarget = "t3-server"
        state.settings.remoteT3Path = "/usr/local/bin/t3"
        let recipient = try XCTUnwrap(Recipient("[Alpha](\(sampleURL))"))
        var entry = ThreadEntry(recipient)
        entry.markDelivered(.resume, at: Date(timeIntervalSince1970: 1_767_200_000))
        state.entries = [entry]

        try store.save(state)
        let loaded = try store.load()
        XCTAssertEqual(loaded, state)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.deletingLastPathComponent().path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        try Data("{not-json".utf8).write(to: fileURL)
        XCTAssertThrowsError(try store.load())
    }

    func testLoadsPreviousStateFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let entries = ["Home", "Stable Place", "On the Go"].enumerated().map { index, mode in
            """
            {"departureDeadline":"2027-01-01T04:00:00Z","environmentID":"\(sampleEnv)","id":"\(sampleURL)\(index)",\
            "lastDeliveryKind":"resume","lastDeliveryMode":"\(mode)","lastDeliveryState":"delivered",\
            "lastSentAt":"2027-01-01T02:00:00Z","selected":true,"threadID":"mcp:launch:ab123\(index)","title":"Worker"}
            """
        }
        func write(pauseMessage: String) throws {
            let json = """
            {"entries":[\(entries.joined(separator: ","))],"schemaVersion":1,"settings":{"allowedEnvironmentID":"",\
            "pauseMessage":"\(pauseMessage)","remoteT3Path":"t3","resumeMessageTemplate":"Resume {mode}",\
            "sshHostName":"","sshTarget":"t3-server"}}
            """
            try Data(json.utf8).write(to: url)
        }

        for stored in ["Mac Modes — On the Go. Pause work on the studio Mac.", "Pause for {mode}", "Stop now"] {
            try write(pauseMessage: stored)
            let store = StateStore(fileURL: url)
            let state = try store.load()
            XCTAssertEqual(state.entries.map(\.title), ["Worker", "Worker", "Worker"])
            XCTAssertEqual(state.entries.map(\.lastDeliveryKind), [.resume, .resume, .resume])
            XCTAssertNotNil(state.entries[0].departureDeadline)
            XCTAssertEqual(state.settings.sshTarget, "t3-server")
            XCTAssertEqual(state.settings.pauseMessage, stored)
            XCTAssertEqual(state.settings.resumeMessageTemplate, "Resume {mode}")
            try store.save(state)
            XCTAssertEqual(try store.load(), state)
        }
    }
}
