import Foundation

public enum DeliveryKind: String, Codable, Equatable, Sendable {
    case pause
    case resume

    public var actionLabel: String {
        switch self {
        case .pause: "Pause"
        case .resume: "Resume"
        }
    }

    public var pastTenseLabel: String {
        switch self {
        case .pause: "Paused"
        case .resume: "Resumed"
        }
    }
}

public enum DeliveryState: String, Codable, Equatable, Sendable {
    case delivered
    case uncertain
}

public struct ModeProfile: Decodable, Identifiable, Equatable, Sendable {
    public enum Setting: String, Decodable, Sendable {
        case on, off, manual

        public var target: Bool? {
            switch self {
            case .on: true
            case .off: false
            case .manual: nil
            }
        }
    }

    public enum Notify: String, Decodable, Sendable {
        case pause, resume, none
    }

    public enum Condition: Equatable, Sendable {
        case power, tailscale, systemProxy, enhancedMode
    }

    public enum EntryStep: Equatable, Sendable {
        case prepare, switchClash, switchExternal, activate, notify, disconnectTailscale
    }

    public let id: String
    public var name: String
    public var symbol: String
    public var tailscale: Setting
    public var systemProxy: Setting
    public var enhancedMode: Setting
    public var requiresAC: Bool
    public var notify: Notify
    public var switches: [SwitchSetting]

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, tailscale, systemProxy, enhancedMode, requiresAC, notify, switches
    }

    public init(
        id: String,
        name: String,
        symbol: String,
        tailscale: Setting,
        systemProxy: Setting = .manual,
        enhancedMode: Setting = .manual,
        requiresAC: Bool,
        notify: Notify,
        switches: [SwitchSetting] = []
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.tailscale = tailscale
        self.systemProxy = systemProxy
        self.enhancedMode = enhancedMode
        self.requiresAC = requiresAC
        self.notify = notify
        self.switches = switches
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        symbol = try values.decode(String.self, forKey: .symbol)
        tailscale = try values.decode(Setting.self, forKey: .tailscale)
        systemProxy = try values.contains(.systemProxy) ? values.decode(Setting.self, forKey: .systemProxy) : .manual
        enhancedMode = try values.contains(.enhancedMode) ? values.decode(Setting.self, forKey: .enhancedMode) : .manual
        requiresAC = try values.decode(Bool.self, forKey: .requiresAC)
        notify = try values.decode(Notify.self, forKey: .notify)
        switches = try values.contains(.switches) ? values.decode([SwitchSetting].self, forKey: .switches) : []
    }

    public static let home = ModeProfile(
        id: "home", name: "Home", symbol: "house.fill", tailscale: .on, requiresAC: true, notify: .resume
    )
    public static let onTheGo = ModeProfile(
        id: "onTheGo", name: "On the Go", symbol: "figure.walk", tailscale: .off, requiresAC: false, notify: .pause
    )

    static let clashHome = ModeProfile(
        id: "home", name: "Home", symbol: "house.fill",
        tailscale: .on, systemProxy: .off, enhancedMode: .off, requiresAC: true, notify: .resume
    )
    static let clashStablePlace = ModeProfile(
        id: "stablePlace", name: "Stable Place", symbol: "building.2.fill",
        tailscale: .on, systemProxy: .off, enhancedMode: .on, requiresAC: true, notify: .resume
    )
    static let clashOnTheGo = ModeProfile(
        id: "onTheGo", name: "On the Go", symbol: "figure.walk",
        tailscale: .off, systemProxy: .on, enhancedMode: .off, requiresAC: false, notify: .pause
    )

    public var deliveryKind: DeliveryKind? {
        switch notify {
        case .pause: .pause
        case .resume: .resume
        case .none: nil
        }
    }

    public var needsACPower: Bool {
        requiresAC || notify == .resume
    }

    public var needsTailscale: Bool {
        tailscale == .on || notify == .resume
    }

    public var usesClashMac: Bool {
        systemProxy != .manual || enhancedMode != .manual
    }

    public var usesExternalSwitches: Bool {
        switches.contains { $0.state != .manual }
    }

    public var entrySteps: [EntryStep] {
        var switching: [EntryStep] = []
        if usesClashMac { switching.append(.switchClash) }
        if usesExternalSwitches { switching.append(.switchExternal) }
        var steps: [EntryStep]
        switch notify {
        case .pause: steps = [.prepare, .activate, .notify] + switching
        case .resume: steps = [.prepare] + switching + [.activate, .notify]
        case .none: steps = [.prepare] + switching + [.activate]
        }
        if tailscale == .off { steps.append(.disconnectTailscale) }
        return steps
    }

    public func meetsRequirements(_ status: EnvironmentStatus) -> Bool {
        (!needsACPower || status.onAC) && (!needsTailscale || status.tailscaleConnected)
    }

    public func drift(_ status: EnvironmentStatus) -> [Condition] {
        var result: [Condition] = []
        if needsACPower, !status.onAC { result.append(.power) }
        if needsTailscale, !status.tailscaleConnected { result.append(.tailscale) }
        if let target = systemProxy.target, status.systemProxy != (target ? .clashMac : .off) {
            result.append(.systemProxy)
        }
        if let target = enhancedMode.target, status.enhancedMode != target {
            result.append(.enhancedMode)
        }
        return result
    }

    public func ready(_ status: EnvironmentStatus) -> Bool {
        drift(status).isEmpty
    }

    public func driftIssues(_ status: EnvironmentStatus) -> [String] {
        drift(status).map { condition in
            switch condition {
            case .power: "AC power"
            case .tailscale: "Tailscale"
            case .systemProxy: "System Proxy \(systemProxy.rawValue)"
            case .enhancedMode: "Enhanced Mode \(enhancedMode.rawValue)"
            }
        }
    }

    func behavesLike(_ other: ModeProfile) -> Bool {
        var renamed = other
        renamed.name = name
        renamed.symbol = symbol
        return self == renamed
    }
}

public enum MenuBarIconState: Equatable, Sendable {
    public static let unsetSymbol = "switch.2"
    public static let driftSymbol = "exclamationmark.triangle.fill"
    public static let switchingSymbol = "arrow.trianglehead.2.clockwise"

    case unset
    case switching
    case active(ModeProfile)
    case drifted(ModeProfile, [String])

    public var symbolName: String {
        switch self {
        case .unset: Self.unsetSymbol
        case .switching: Self.switchingSymbol
        case .active(let mode): mode.symbol
        case .drifted: Self.driftSymbol
        }
    }

    public var isWarning: Bool {
        if case .drifted = self { return true }
        return false
    }

    public var tooltip: String {
        switch self {
        case .unset:
            return "Mac Modes — Not set"
        case .switching:
            return "Mac Modes — Switching…"
        case .active(let mode):
            return "Mac Modes — \(mode.name)"
        case .drifted(let mode, let issues):
            return "Mac Modes — \(mode.name) (Check \(issues.joined(separator: ", ")))"
        }
    }

    public static func resolve(
        activeMode: ModeProfile?,
        isSwitching: Bool,
        status: EnvironmentStatus?
    ) -> MenuBarIconState {
        if isSwitching { return .switching }
        guard let activeMode else { return .unset }
        guard let status else { return .active(activeMode) }
        let issues = activeMode.driftIssues(status)
        return issues.isEmpty ? .active(activeMode) : .drifted(activeMode, issues)
    }
}
