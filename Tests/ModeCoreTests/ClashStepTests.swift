import XCTest
@testable import ModeCore

final class ClashStepTests: XCTestCase {
    private let proxyOn = ClashStep(.systemProxy, turnOn: true)
    private let proxyOff = ClashStep(.systemProxy, turnOn: false)
    private let enhancedOn = ClashStep(.enhancedMode, turnOn: true)
    private let enhancedOff = ClashStep(.enhancedMode, turnOn: false)

    private func status(
        ac: Bool = true, tailscale: Bool = true, proxy: SystemProxyState = .off,
        savedProxy: Bool? = false, enhanced: Bool? = false, savedDiffers: Bool = false
    ) -> EnvironmentStatus {
        EnvironmentStatus(
            onAC: ac, tailscaleConnected: tailscale, systemProxy: proxy, clashSavedProxy: savedProxy,
            clashRuntimeTUN: enhanced, clashSavedTUN: savedDiffers ? enhanced.map { !$0 } : enhanced
        )
    }

    func testProxyOwnership() {
        let ports = ClashPorts(configs: ["mixed-port": 7890, "port": 0, "socks-port": 7891])
        XCTAssertEqual(ports.http, [7890])
        XCTAssertEqual(ports.socks, [7890, 7891])

        func resolve(_ changes: [String: Any] = [:], ports current: ClashPorts? = nil) -> SystemProxyState {
            let clash: [String: Any] = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890,
                "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7890,
            ]
            let proxies = clash.merging(changes) { _, changed in changed }
            return SystemProxyState.resolve(proxies, clashPorts: current ?? ports)
        }
        XCTAssertEqual(resolve(), .clashMac)
        XCTAssertEqual(resolve(["SOCKSEnable": 0]), .clashMac)
        XCTAssertEqual(resolve(["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]), .off)
        let foreignSettings: [[String: Any]] = [
            ["HTTPProxy": "proxy.example.com"], ["HTTPSPort": 8080], ["SOCKSProxy": "10.0.0.2"],
            ["HTTPSEnable": 0], ["ProxyAutoConfigEnable": 1], ["ProxyAutoDiscoveryEnable": 1],
        ]
        for foreign in foreignSettings {
            XCTAssertEqual(resolve(foreign), .other, "\(foreign)")
        }
        XCTAssertEqual(resolve(ports: ClashPorts(configs: [:])), .other)
        XCTAssertEqual(SystemProxyState.resolve([:], clashPorts: ports), .off)
        XCTAssertEqual(SystemProxyState.resolve(nil, clashPorts: ports), .unknown)
    }

    func testDefaultTransitionsTurnOffBeforeTurningOn() throws {
        let travelling = status(ac: false, tailscale: false, proxy: .clashMac, savedProxy: true)
        let settled = status(enhanced: true)
        XCTAssertEqual(try ModeProfile.clashOnTheGo.clashSteps(from: settled), [enhancedOff, proxyOn])
        XCTAssertEqual(try ModeProfile.clashStablePlace.clashSteps(from: travelling), [proxyOff, enhancedOn])
        XCTAssertEqual(try ModeProfile.clashHome.clashSteps(from: travelling), [proxyOff])
        XCTAssertEqual(try ModeProfile.clashOnTheGo.clashSteps(from: travelling), [])
        XCTAssertTrue(ModeProfile.clashOnTheGo.ready(travelling))
    }

    func testFinalChecksRejectChangedOwnershipOrDisconnectedResume() {
        var resume = ModeProfile.clashHome
        resume.systemProxy = .on
        let owned = status(proxy: .clashMac, savedProxy: true)
        XCTAssertTrue(proxyOff.canPress(in: owned, for: .clashHome))
        XCTAssertTrue(resume.ready(owned))
        for proxy in [SystemProxyState.other, .unknown] {
            let changed = status(proxy: proxy, savedProxy: true)
            XCTAssertFalse(proxyOff.canPress(in: changed, for: .clashHome))
            XCTAssertFalse(resume.ready(changed))
        }
        XCTAssertFalse(resume.ready(status(tailscale: false, proxy: .clashMac, savedProxy: true)))
    }

    func testUnknownStatesAreNeverToggled() {
        func assertPlan(_ status: EnvironmentStatus, _ expected: ClashPlanError, line: UInt = #line) {
            for profile in [ModeProfile.clashHome, .clashOnTheGo] {
                XCTAssertThrowsError(try profile.clashSteps(from: status), line: line) {
                    XCTAssertEqual($0 as? ClashPlanError, expected, line: line)
                }
            }
        }
        assertPlan(status(proxy: .other), .proxyNotClashMac)
        assertPlan(status(proxy: .unknown), .proxyNotClashMac)
        assertPlan(status(enhanced: nil), .enhancedModeMismatch)
        assertPlan(status(enhanced: true, savedDiffers: true), .enhancedModeMismatch)
        for saved in [true, nil] {
            XCTAssertThrowsError(try ModeProfile.clashOnTheGo.clashSteps(from: status(savedProxy: saved)))
            XCTAssertEqual(try ModeProfile.clashHome.clashSteps(from: status(savedProxy: saved)), [])
        }
    }

    func testManualSettingsIgnoreForeignProxies() throws {
        var manual = ModeProfile.clashOnTheGo
        manual.systemProxy = .manual
        XCTAssertEqual(try manual.clashSteps(from: status(proxy: .other, enhanced: true)), [enhancedOff])
        manual.enhancedMode = .manual
        XCTAssertEqual(try manual.clashSteps(from: status(proxy: .unknown, enhanced: nil)), [])
        XCTAssertTrue(manual.ready(status(proxy: .unknown, enhanced: nil)))
    }

    func testPressGuards() {
        XCTAssertTrue(proxyOn.canPress(in: status(ac: false, tailscale: false), for: .clashOnTheGo))
        XCTAssertFalse(proxyOn.canPress(in: status(enhanced: true), for: .clashOnTheGo))
        XCTAssertFalse(proxyOn.canPress(in: status(enhanced: nil), for: .clashOnTheGo))
        XCTAssertFalse(proxyOn.canPress(in: status(savedProxy: true), for: .clashOnTheGo))
        XCTAssertFalse(proxyOn.canPress(in: status(proxy: .other), for: .clashOnTheGo))
        XCTAssertFalse(proxyOn.canPress(in: status(proxy: .clashMac, savedProxy: true), for: .clashOnTheGo))

        let clashProxy = status(proxy: .clashMac, savedProxy: true)
        XCTAssertTrue(proxyOff.canPress(in: clashProxy, for: .clashHome))
        XCTAssertFalse(proxyOff.canPress(in: status(ac: false, proxy: .clashMac, savedProxy: true), for: .clashHome))
        XCTAssertFalse(proxyOff.canPress(in: status(proxy: .other, savedProxy: true), for: .clashHome))
        XCTAssertFalse(enhancedOn.canPress(in: clashProxy, for: .clashStablePlace))
        XCTAssertTrue(enhancedOn.canPress(in: status(), for: .clashStablePlace))
        XCTAssertFalse(enhancedOn.canPress(in: status(tailscale: false), for: .clashStablePlace))
        XCTAssertTrue(enhancedOn.canPress(in: status(tailscale: false), for: .clashStablePlace, checking: [.power]))
        XCTAssertFalse(enhancedOn.canPress(in: status(ac: false, tailscale: false), for: .clashStablePlace, checking: [.power]))
        XCTAssertTrue(enhancedOff.canPress(in: status(enhanced: true), for: .clashHome))
        XCTAssertFalse(enhancedOff.canPress(in: status(enhanced: false), for: .clashHome))
    }

    func testStepCompletion() {
        XCTAssertTrue(proxyOn.isComplete(in: status(proxy: .clashMac)))
        XCTAssertFalse(proxyOn.isComplete(in: status(proxy: .other)))
        XCTAssertTrue(proxyOff.isComplete(in: status()))
        XCTAssertFalse(proxyOff.isComplete(in: status(proxy: .unknown)))
        XCTAssertTrue(enhancedOn.isComplete(in: status(enhanced: true)))
        XCTAssertFalse(enhancedOn.isComplete(in: status(enhanced: true, savedDiffers: true)))
    }
}
