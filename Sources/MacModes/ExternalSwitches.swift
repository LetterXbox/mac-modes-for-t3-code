import AppKit
import ApplicationServices
import Foundation
import ModeCore

enum ExternalSwitcher {
    static func recorder() -> SwitchRecorder {
        SwitchRecorder(MacSwitchDriver())
    }

    static func apply(
        _ items: [TrustedSwitch],
        for profile: ModeProfile,
        checking conditions: Set<ModeProfile.Condition>,
        clashMac: Bool,
        recorder: SwitchRecorder
    ) throws -> EnvironmentStatus {
        let preConditions = conditions.intersection([.power, .tailscale])
        try SwitchRunner.apply(items, driver: recorder) {
            guard profile.ready(SystemProbe.read(clashMac: false), checking: preConditions) else {
                throw AppProblem.message("Power or network state changed before switching. Check status and retry.")
            }
        }
        let status = SystemProbe.read(clashMac: clashMac)
        guard profile.notify == .pause || profile.ready(status, checking: conditions) else {
            let checksClash = profile.usesClashMac
                && (conditions.contains(.systemProxy) || conditions.contains(.enhancedMode))
            let controls = checksClash ? "power, Tailscale or ClashMac" : "power or Tailscale"
            throw AppProblem.message("An external switch changed \(controls). Check them and retry.")
        }
        return status
    }

    static func verify(_ items: [TrustedSwitch], recorder: SwitchRecorder) throws {
        try SwitchRunner.verify(items, driver: recorder)
    }
}

private struct MacSwitchDriver: SwitchDriver {
    private static let shortcutsPath = "/usr/bin/shortcuts"

    func state(_ item: TrustedSwitch) throws -> SwitchState {
        switch item.definition.mechanism {
        case .app(let bundleID):
            switch runningApps(bundleID).count {
            case 0: return .off
            case 1: return .on
            default: return .unknown
            }
        case .command(let command):
            let result = try run(command.status, for: item, capturesOutput: true)
            return command.state(exitCode: result.exitCode, output: result.output)
        case .menu(let menu):
            return try AppMenu.withItem(menu, name: item.definition.name) { AppMenu.state($0) }
        case .shortcut(let shortcut):
            let result = try run(
                [Self.shortcutsPath, "run", shortcut.status,
                 "--output-path", "-", "--output-type", "public.utf8-plain-text"],
                for: item, capturesOutput: true
            )
            return result.exitCode == 0 ? shortcut.state(output: result.output) : .unknown
        }
    }

    func set(_ item: TrustedSwitch) throws {
        let name = item.definition.name
        switch item.definition.mechanism {
        case .app(let bundleID):
            if item.turnOn {
                try launch(bundleID, name: name)
            } else {
                let apps = runningApps(bundleID)
                guard apps.count == 1, apps[0].terminate() else {
                    throw AppProblem.message("Couldn’t ask \(name) to quit.")
                }
            }
        case .command(let command):
            try change(item, with: item.turnOn ? command.on : command.off)
        case .menu(let menu):
            try AppMenu.withItem(menu, name: name) { element in
                guard AppMenu.state(element) == (item.turnOn ? .off : .on), AppMenu.isEnabled(element) else {
                    throw AppProblem.message("\(name) changed or is unavailable. It was not pressed.")
                }
                guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
                    throw AppProblem.message("Couldn’t press \(name). Check it.")
                }
            }
        case .shortcut(let shortcut):
            try change(item, with: [Self.shortcutsPath, "run", item.turnOn ? shortcut.on : shortcut.off])
        }
    }

    private func change(_ item: TrustedSwitch, with command: [String]) throws {
        let result = try run(command, for: item, capturesOutput: false)
        guard result.exitCode == 0 else {
            throw AppProblem.message("\(item.definition.name) exited with status \(result.exitCode). Check it.")
        }
    }

    private func run(
        _ command: [String], for item: TrustedSwitch, capturesOutput: Bool
    ) throws -> CommandRunner.Result {
        do {
            return try CommandRunner.run(
                command, timeoutSeconds: item.definition.timeoutSeconds, capturesOutput: capturesOutput
            )
        } catch {
            throw AppProblem.message("\(item.definition.name): \(error.localizedDescription)")
        }
    }

    private func runningApps(_ bundleID: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }

    private func launch(_ bundleID: String, name: String) throws {
        let found = DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                    return false
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
                return true
            }
        }
        guard found else { throw AppProblem.message("\(name) is not installed.") }
    }
}

private enum AppMenu {
    static func state(_ item: AXUIElement) -> SwitchState {
        var mark: CFTypeRef?
        switch AXUIElementCopyAttributeValue(item, "AXMenuItemMarkChar" as CFString, &mark) {
        case .noValue: return .off
        case .success: return SwitchState.menuMark(mark as? String)
        default: return .unknown
        }
    }

    static func isEnabled(_ item: AXUIElement) -> Bool {
        ClashMenuController.value(item, kAXEnabledAttribute) as? Bool == true
    }

    static func withItem<Value>(
        _ menu: MenuSwitch, name: String, perform: (AXUIElement) throws -> Value
    ) throws -> Value {
        guard AXIsProcessTrusted() else { throw AppProblem.accessibilityRequired }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: menu.bundleID)
        guard apps.count == 1, let pid = apps.first?.processIdentifier else {
            throw AppProblem.message("Open exactly one copy of the app for \(name), then retry.")
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        let missing = AppProblem.message("Couldn’t find one exact menu match for \(name). Check its path.")

        let attribute = menu.location == .menuBar ? kAXMenuBarAttribute : "AXExtrasMenuBar"
        guard let barReference = ClashMenuController.value(app, attribute),
              CFGetTypeID(barReference) == AXUIElementGetTypeID() else { throw missing }
        var container = barReference as! AXUIElement
        var opened: AXUIElement?
        defer {
            if let opened { _ = AXUIElementPerformAction(opened, kAXCancelAction as CFString) }
        }
        if menu.location == .statusItem {
            let items = ClashMenuController.children(container)
            guard items.count == 1, let found = openMenu(items[0]) else { throw missing }
            opened = found
            container = found
        }

        for (index, title) in menu.path.enumerated() {
            let matches = ClashMenuController.children(container).filter {
                [kAXMenuItemRole, kAXMenuBarItemRole].contains(ClashMenuController.role($0) ?? "")
                    && ClashMenuController.value($0, kAXTitleAttribute) as? String == title
            }
            guard matches.count == 1 else { throw missing }
            let nested = submenus(of: matches[0])
            if index == menu.path.count - 1 {
                guard nested.isEmpty else { throw missing }
                return try perform(matches[0])
            }
            guard nested.count == 1 else { throw missing }
            container = nested[0]
        }
        throw missing
    }

    private static func submenus(of element: AXUIElement) -> [AXUIElement] {
        ClashMenuController.children(element).filter { ClashMenuController.role($0) == kAXMenuRole }
    }

    private static func openMenu(_ statusItem: AXUIElement) -> AXUIElement? {
        if let existing = submenus(of: statusItem).first { return existing }
        _ = AXUIElementPerformAction(statusItem, kAXPressAction as CFString)
        for _ in 0..<15 {
            if let found = submenus(of: statusItem).first { return found }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }
}

@MainActor
enum SwitchConsent {
    static func ask(_ definitions: [SwitchDefinition]) -> Bool {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return false }
        scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 260)
        scroll.borderType = .bezelBorder
        text.string = definitions.map(\.reviewText).joined(separator: "\n\n")
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.textContainerInset = NSSize(width: 6, height: 6)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = definitions.count == 1
            ? "Allow \(definitions[0].name) to run?"
            : "Allow \(definitions.count) switches to run?"
        alert.informativeText = """
            These actions run as you and can change your Mac, files and apps. Approve only if you recognize every line. \
            Approval covers this exact definition, not later updates to the app, command or shortcut it uses.
            """
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")
        let allow = alert.addButton(withTitle: "Allow")
        allow.keyEquivalent = ""
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
}
