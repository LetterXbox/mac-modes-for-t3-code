import AppKit
import ApplicationServices
import Darwin
import Foundation
import IOKit.ps
import ModeCore
import ServiceManagement
import SystemConfiguration

enum MenuAccess {
    static var pane: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        return "Accessibility"
    }
}

enum AppProblem: LocalizedError, Sendable {
    case message(String)
    case accessibilityRequired
    case uncertainDelivery(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .accessibilityRequired: "Allow MacModes.app in Privacy & Security → \(MenuAccess.pane), then retry."
        case .uncertainDelivery(let text): text
        }
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

enum ProcessRunner {
    static func run(
        _ executablePath: String,
        arguments: [String],
        input: String? = nil,
        timeout: TimeInterval = 15
    ) throws -> Data {
        let process = Process()
        let stdoutPipe = Pipe()
        let stdinPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdinPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exited.signal()
        }

        do {
            try process.run()
        } catch {
            throw AppProblem.message("Couldn’t launch \(URL(fileURLWithPath: executablePath).lastPathComponent).")
        }

        let outputBox = LockedDataBox()
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { ioGroup.leave() }
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            outputBox.set(data)
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? stdinPipe.fileHandleForWriting.close()
                ioGroup.leave()
            }
            if let input {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            }
        }

        var didTimeOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            didTimeOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
        }

        _ = ioGroup.wait(timeout: .now() + 2)
        try? stdoutPipe.fileHandleForReading.close()

        let toolName = URL(fileURLWithPath: executablePath).lastPathComponent
        if didTimeOut {
            throw AppProblem.message("\(toolName) timed out.")
        }
        guard process.terminationStatus == 0 else {
            throw AppProblem.message("\(toolName) exited with status \(process.terminationStatus).")
        }
        return outputBox.get()
    }
}

enum TailscaleProbe {
    struct StatusResult: Sendable {
        let connected: Bool
        let authoritativeCLI: String?
        let stopped: Bool
    }

    static let cliCandidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]

    static func probe() -> StatusResult {
        for cli in cliCandidates where FileManager.default.isExecutableFile(atPath: cli) {
            if let data = try? ProcessRunner.run(cli, arguments: ["status", "--json"], timeout: 5),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let backendState = root["BackendState"] as? String {
                let connected: Bool
                if backendState == "Running" {
                    let selfNode = root["Self"] as? [String: Any]
                    connected = selfNode?["Online"] as? Bool == true
                } else {
                    connected = false
                }
                return StatusResult(connected: connected, authoritativeCLI: cli, stopped: backendState == "Stopped")
            }
        }
        return StatusResult(connected: hasActiveTailscaleInterface(), authoritativeCLI: nil, stopped: false)
    }

    static func disconnect(clashMac: Bool) throws -> EnvironmentStatus {
        let initial = probe()
        let failure = AppProblem.message("Couldn’t confirm Tailscale is off. Check its menu bar icon.")
        guard let cli = initial.authoritativeCLI else { throw failure }
        if !initial.stopped {
            guard (try? ProcessRunner.run(cli, arguments: ["down"], timeout: 10)) != nil else { throw failure }
            for _ in 0..<8 {
                let current = probe()
                if current.authoritativeCLI == cli && current.stopped {
                    return SystemProbe.read(clashMac: clashMac, tailscaleConnected: false)
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            throw failure
        }
        return SystemProbe.read(clashMac: clashMac, tailscaleConnected: false)
    }

    static func isConnected() -> Bool {
        probe().connected
    }

    static func connectCandidates(authoritativeCLI: String?) -> [String] {
        if let authoritativeCLI, FileManager.default.isExecutableFile(atPath: authoritativeCLI) {
            return [authoritativeCLI]
        }
        return cliCandidates.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func hasActiveTailscaleInterface() -> Bool {
        var listPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&listPointer) == 0, let first = listPointer else {
            return false
        }
        defer { freeifaddrs(first) }

        var ipv4Ifaces = Set<String>()
        var ipv6Ifaces = Set<String>()

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let node = cursor {
            defer { cursor = node.pointee.ifa_next }
            let flags = node.pointee.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0,
                  (flags & UInt32(IFF_RUNNING)) != 0,
                  let namePtr = node.pointee.ifa_name,
                  let addrPtr = node.pointee.ifa_addr else {
                continue
            }
            let name = String(cString: namePtr)
            guard name.hasPrefix("utun") else { continue }

            let family = Int32(addrPtr.pointee.sa_family)
            if family == AF_INET {
                var sin = sockaddr_in()
                memcpy(&sin, addrPtr, MemoryLayout<sockaddr_in>.size)
                let hostOrder = UInt32(bigEndian: sin.sin_addr.s_addr)
                if TailscaleAddress.isTailscaleIPv4(hostOrder) {
                    ipv4Ifaces.insert(name)
                }
            } else if family == AF_INET6 {
                var sin6 = sockaddr_in6()
                memcpy(&sin6, addrPtr, MemoryLayout<sockaddr_in6>.size)
                let octets = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
                if TailscaleAddress.isTailscaleIPv6(octets) {
                    ipv6Ifaces.insert(name)
                }
            }
        }

        return !ipv4Ifaces.intersection(ipv6Ifaces).isEmpty
    }
}

enum SystemProbe {
    static let clashCLIPath = "/Applications/ClashMac.app/Contents/MacOS/ClashMacCLI"

    static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else {
            return false
        }
        return (source as String) == "AC Power"
    }

    private static func copyProxies() -> [String: Any]? {
        SCDynamicStoreCopyProxies(nil) as? [String: Any]
    }

    private static func clashConfigs() -> [String: Any] {
        guard FileManager.default.isExecutableFile(atPath: clashCLIPath),
              let data = try? ProcessRunner.run(clashCLIPath, arguments: ["configs"], timeout: 5),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return root
    }

    private static func savedClashFlag(_ key: String) -> Bool? {
        guard let data = try? ProcessRunner.run("/usr/bin/defaults", arguments: ["read", "app.clashmac", key], timeout: 3) else {
            return nil
        }
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1", "true", "YES": return true
        case "0", "false", "NO": return false
        default: return nil
        }
    }

    static func read(clashMac: Bool, tailscaleConnected overrideTailscale: Bool? = nil) -> EnvironmentStatus {
        guard clashMac else {
            let connected = overrideTailscale ?? TailscaleProbe.isConnected()
            return EnvironmentStatus(onAC: isOnACPower(), tailscaleConnected: connected)
        }
        let savedProxy = savedClashFlag("systemProxyEnabled")
        let savedTUN = savedClashFlag("tunEnabled")
        let configs = clashConfigs()
        let connected = overrideTailscale ?? TailscaleProbe.isConnected()
        return EnvironmentStatus(
            onAC: isOnACPower(),
            tailscaleConnected: connected,
            systemProxy: SystemProxyState.resolve(copyProxies(), clashPorts: ClashPorts(configs: configs)),
            clashSavedProxy: savedProxy,
            clashRuntimeTUN: (configs["tun"] as? [String: Any])?["enable"] as? Bool,
            clashSavedTUN: savedTUN
        )
    }
}

enum ClashMenuController {
    private static let clashBundleID = "app.clashmac"

    private static func labels(for control: ClashStep.Control) -> Set<String> {
        switch control {
        case .systemProxy: ["System Proxy", "系统代理", "系統代理"]
        case .enhancedMode: ["Enhanced Mode", "增强模式", "增強模式"]
        }
    }

    static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @MainActor
    static func requestAccessibilityAccess() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else {
            return nil
        }
        return result
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func role(_ element: AXUIElement) -> String? {
        value(element, kAXRoleAttribute) as? String
    }

    private static func isStaticText(_ element: AXUIElement, in labels: Set<String>) -> Bool {
        guard role(element) == (kAXStaticTextRole as String) else { return false }
        return [kAXValueAttribute, kAXTitleAttribute].contains { attribute in
            guard let text = value(element, attribute) as? String else { return false }
            return labels.contains(text)
        }
    }

    static func press(
        _ step: ClashStep,
        for profile: ModeProfile,
        checking conditions: Set<ModeProfile.Condition> = [.power, .tailscale]
    ) throws {
        guard AXIsProcessTrusted() else {
            throw AppProblem.accessibilityRequired
        }
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: clashBundleID)
        guard runningApps.count == 1, let pid = runningApps.first?.processIdentifier else {
            throw AppProblem.message("Open ClashMac first, then retry.")
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 2)

        let missingError = AppProblem.message("Couldn’t identify ClashMac’s \(step.control.rawValue) button. Toggle it manually and retry.")

        guard let barRef = value(appElement, "AXExtrasMenuBar"),
              CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
            throw missingError
        }
        let menuBar = barRef as! AXUIElement
        let statusItems = children(menuBar)
        guard statusItems.count == 1, let statusItem = statusItems.first else {
            throw missingError
        }

        let existingMenu = children(statusItem).first { role($0) == (kAXMenuRole as String) }
        if existingMenu == nil {
            guard AXUIElementPerformAction(statusItem, kAXPressAction as CFString) == .success else {
                throw missingError
            }
        }

        var openMenu: AXUIElement? = existingMenu
        if openMenu == nil {
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.1)
                if let found = children(statusItem).first(where: { role($0) == (kAXMenuRole as String) }) {
                    openMenu = found
                    break
                }
            }
        }

        guard let menu = openMenu else {
            throw missingError
        }
        defer {
            _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        }

        let groups = children(menu)
            .flatMap { children($0) }
            .filter { role($0) == (kAXGroupRole as String) }

        let controlLabels = labels(for: step.control)
        let matchingGroups = groups.filter { group in
            children(group).contains { isStaticText($0, in: controlLabels) }
        }
        guard matchingGroups.count == 1 else {
            throw missingError
        }

        let buttons = children(matchingGroups[0]).filter { role($0) == (kAXButtonRole as String) }
        guard buttons.count == 1 else {
            throw missingError
        }

        let freshStatus = SystemProbe.read(clashMac: true)
        guard step.canPress(in: freshStatus, for: profile, checking: conditions) else {
            throw AppProblem.message("Power or network state changed before toggling. Check status and retry.")
        }

        guard AXUIElementPerformAction(buttons[0], kAXPressAction as CFString) == .success else {
            throw missingError
        }
        Thread.sleep(forTimeInterval: 0.3)
    }
}

enum ModeSwitcher {
    private static func verifyPower(for profile: ModeProfile) throws {
        guard !profile.needsACPower || SystemProbe.isOnACPower() else {
            throw AppProblem.message("Connect AC power to start \(profile.name).")
        }
    }

    static func prepare(_ profile: ModeProfile, clashMac: Bool) throws -> EnvironmentStatus {
        try verifyPower(for: profile)
        let status = SystemProbe.read(clashMac: clashMac)
        if profile.needsTailscale && profile.tailscale != .on, !status.tailscaleConnected {
            throw AppProblem.message("Connect Tailscale from its menu bar icon, then retry.")
        }
        return status
    }

    static func connectTailscale(_ profile: ModeProfile, clashMac: Bool) throws -> EnvironmentStatus {
        try verifyPower(for: profile)
        let tailscale = TailscaleProbe.probe()
        var status = SystemProbe.read(clashMac: clashMac, tailscaleConnected: tailscale.connected)
        if !status.tailscaleConnected {
            for cli in TailscaleProbe.connectCandidates(authoritativeCLI: tailscale.authoritativeCLI) {
                try verifyPower(for: profile)
                guard (try? ProcessRunner.run(cli, arguments: ["up", "--timeout=8s"], timeout: 12)) != nil else {
                    continue
                }
                for _ in 0..<8 {
                    status = SystemProbe.read(clashMac: clashMac)
                    if status.tailscaleConnected { break }
                    Thread.sleep(forTimeInterval: 0.5)
                }
                if status.tailscaleConnected { break }
            }
        }
        try verifyPower(for: profile)
        guard status.tailscaleConnected else {
            throw AppProblem.message("Connect Tailscale from its menu bar icon, then retry.")
        }
        return status
    }

    static func switchClash(
        _ profile: ModeProfile,
        checking conditions: Set<ModeProfile.Condition>
    ) throws -> EnvironmentStatus {
        let status = SystemProbe.read(clashMac: true)
        guard profile.ready(status, checking: conditions.intersection([.power, .tailscale])) else {
            throw AppProblem.message("Power or network state changed before toggling. Check status and retry.")
        }
        for step in try profile.clashSteps(from: status) {
            try ClashMenuController.press(step, for: profile, checking: conditions)
            let state = step.turnOn ? "on" : "off"
            _ = try waitForStatus(
                "Couldn’t confirm \(step.control.rawValue) is \(state). Check ClashMac.",
                until: step.isComplete
            )
        }
        let required = conditions.union([.systemProxy, .enhancedMode])
        return try waitForStatus(
            "Couldn’t verify \(profile.name). Check power, Tailscale and ClashMac.",
            until: { profile.ready($0, checking: required) }
        )
    }

    private static func waitForStatus(
        _ failure: String,
        until condition: (EnvironmentStatus) -> Bool
    ) throws -> EnvironmentStatus {
        for _ in 0..<20 {
            let latest = SystemProbe.read(clashMac: true)
            if condition(latest) { return latest }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw AppProblem.message(failure)
    }
}

enum T3Messenger {
    private static func verifyAllowedEnvironment(_ recipient: Recipient, settings: ConnectionSettings) throws {
        let allowed = settings.trimmedAllowedEnvironmentID
        if !allowed.isEmpty && recipient.environmentID != allowed {
            throw AppProblem.message("Thread belongs to a different T3 environment than configured in Settings.")
        }
    }

    static func inspect(_ recipient: Recipient, settings: ConnectionSettings) throws -> Recipient.ThreadInspection {
        try verifyAllowedEnvironment(recipient, settings: settings)
        let args = try settings.sshShowArguments(threadID: recipient.threadID)
        let data = try ProcessRunner.run("/usr/bin/ssh", arguments: args, timeout: 12)
        switch recipient.inspectThreadJSON(data) {
        case .success(let inspection):
            return inspection
        case .failure(let error):
            throw AppProblem.message(error.localizedDescription)
        }
    }

    private static func verifyReady(
        _ profile: ModeProfile,
        checking conditions: Set<ModeProfile.Condition>
    ) throws {
        let probeClash = profile.usesClashMac
            && (conditions.contains(.systemProxy) || conditions.contains(.enhancedMode))
        let status = SystemProbe.read(clashMac: probeClash)
        guard profile.ready(status, checking: conditions) else {
            if conditions.contains(.tailscale), profile.needsTailscale, !status.tailscaleConnected {
                throw AppProblem.message("Tailscale isn’t connected. Nothing sent.")
            }
            throw AppProblem.message("Power or network changed before sending. Nothing sent.")
        }
    }

    static func preflight(
        _ recipient: Recipient,
        resuming profile: ModeProfile?,
        checking conditions: Set<ModeProfile.Condition> = ModeProfile.allConditions,
        settings: ConnectionSettings
    ) throws -> Recipient.ThreadInspection {
        try verifyAllowedEnvironment(recipient, settings: settings)
        if let profile {
            try verifyReady(profile, checking: conditions)
        }
        let inspection = try inspect(recipient, settings: settings)
        if let reason = inspection.blockReason {
            throw AppProblem.message(reason)
        }
        return inspection
    }

    static func dispatchSend(
        _ message: String,
        before deadline: Date?,
        to recipient: Recipient,
        resuming profile: ModeProfile?,
        checking conditions: Set<ModeProfile.Condition> = ModeProfile.allConditions,
        settings: ConnectionSettings
    ) throws -> Recipient.SendVerification {
        try verifyAllowedEnvironment(recipient, settings: settings)
        if let profile {
            try verifyReady(profile, checking: conditions)
        }
        let args = try settings.sshSendArguments(threadID: recipient.threadID)
        if let deadline, deadline <= Date() {
            throw AppProblem.message("Departure deadline passed. Nothing sent.")
        }
        do {
            let data = try ProcessRunner.run("/usr/bin/ssh", arguments: args, input: message + "\n", timeout: 15)
            return recipient.verifySendJSON(data)
        } catch {
            throw AppProblem.uncertainDelivery("Delivery uncertain. Check T3 before sending again.")
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

enum SystemEvent {
    case environment, clashMac, wake
}

final class SystemEventMonitor: @unchecked Sendable {
    private let onEvent: @Sendable (SystemEvent) -> Void
    private var powerSource: CFRunLoopSource?
    private var dynamicStore: SCDynamicStore?
    private var networkSource: CFRunLoopSource?
    private var workspaceObservers: [NSObjectProtocol] = []

    init(onEvent: @escaping @Sendable (SystemEvent) -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()

        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<SystemEventMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.onEvent(.environment)
        }, selfPointer)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }

        var context = SCDynamicStoreContext(
            version: 0,
            info: selfPointer,
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        if let store = SCDynamicStoreCreate(
            nil,
            "io.github.letterxbox.MacModes.monitor" as CFString,
            { _, _, info in
                guard let info else { return }
                let monitor = Unmanaged<SystemEventMonitor>.fromOpaque(info).takeUnretainedValue()
                monitor.onEvent(.environment)
            },
            &context
        ) {
            let keys = [
                "State:/Network/Global/Proxies",
                "State:/Network/Global/IPv4",
                "State:/Network/Global/IPv6",
            ] as CFArray
            let patterns = [
                "State:/Network/Interface/utun.*/IPv4",
                "State:/Network/Interface/utun.*/Link",
            ] as CFArray
            if SCDynamicStoreSetNotificationKeys(store, keys, patterns),
               let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
                dynamicStore = store
                networkSource = source
            }
        }

        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onEvent(.wake)
            }
        )
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          let bundleID = app.bundleIdentifier else { return }
                    if bundleID.hasPrefix("io.tailscale") {
                        self?.onEvent(.environment)
                    } else if bundleID.hasPrefix("app.clashmac") {
                        self?.onEvent(.clashMac)
                    }
                }
            )
        }
    }

    func stop() {
        if let source = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = nil
        }
        if let source = networkSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            networkSource = nil
        }
        if let store = dynamicStore {
            SCDynamicStoreSetNotificationKeys(store, nil, nil)
            dynamicStore = nil
        }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    deinit {
        stop()
    }
}
