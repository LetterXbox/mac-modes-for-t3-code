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

public enum ModeAction: Hashable, Codable, Identifiable, Sendable {
    case tailscale
    case clashMac
    case notify
    case externalSwitch(String)

    public var id: String { token }

    public var token: String {
        switch self {
        case .tailscale: "tailscale"
        case .clashMac: "clashMac"
        case .notify: "notify"
        case .externalSwitch(let id): "switch:\(id)"
        }
    }

    public init?(token: String) {
        switch token {
        case "tailscale": self = .tailscale
        case "clashMac": self = .clashMac
        case "notify": self = .notify
        default:
            guard token.hasPrefix("switch:") else { return nil }
            let id = String(token.dropFirst("switch:".count))
            guard id.range(of: SwitchDefinition.idPattern, options: .regularExpression) != nil else { return nil }
            self = .externalSwitch(id)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let action = ModeAction(token: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported action \(raw).")
        }
        self = action
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}

public struct ModeProfile: Codable, Identifiable, Equatable, Sendable {
    public enum Setting: String, Codable, Sendable {
        case on, off, manual

        public var target: Bool? {
            switch self {
            case .on: true
            case .off: false
            case .manual: nil
            }
        }
    }

    public enum Notify: String, Codable, Sendable {
        case pause, resume, none
    }

    public enum Condition: Hashable, Sendable {
        case power, tailscale, systemProxy, enhancedMode
    }

    public enum EntryStep: Hashable, Sendable {
        case prepare
        case connectTailscale
        case disconnectTailscale
        case switchClash
        case switchExternal(String)
        case activate
        case notify
    }

    public static let allConditions: Set<Condition> = [.power, .tailscale, .systemProxy, .enhancedMode]

    public let id: String
    public var name: String
    public var symbol: String
    public var tailscale: Setting
    public var systemProxy: Setting
    public var enhancedMode: Setting
    public var requiresAC: Bool
    public var notify: Notify
    public var switches: [SwitchSetting]
    public var order: [ModeAction]?

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, tailscale, systemProxy, enhancedMode, requiresAC, notify, switches, order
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
        switches: [SwitchSetting] = [],
        order: [ModeAction]? = nil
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
        self.order = order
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
        order = try values.contains(.order) ? values.decode([ModeAction].self, forKey: .order) : nil
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(symbol, forKey: .symbol)
        try values.encode(tailscale, forKey: .tailscale)
        if systemProxy != .manual { try values.encode(systemProxy, forKey: .systemProxy) }
        if enhancedMode != .manual { try values.encode(enhancedMode, forKey: .enhancedMode) }
        try values.encode(requiresAC, forKey: .requiresAC)
        try values.encode(notify, forKey: .notify)
        if !switches.isEmpty { try values.encode(switches, forKey: .switches) }
        if let order { try values.encode(order, forKey: .order) }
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

    public var defaultOrder: [ModeAction] {
        var actions: [ModeAction] = []
        if tailscale == .on { actions.append(.tailscale) }
        if notify == .pause { actions.append(.notify) }
        actions.append(contentsOf: switches.filter { $0.state != .manual }.map { .externalSwitch($0.id) })
        if notify == .resume { actions.append(.notify) }
        if tailscale == .off { actions.append(.tailscale) }
        if usesClashMac { actions.append(.clashMac) }
        return actions
    }

    public var resolvedOrder: [ModeAction] {
        order ?? defaultOrder
    }

    public var hasCustomOrder: Bool {
        resolvedOrder != defaultOrder
    }

    public var orderWarnings: [String] {
        let actions = resolvedOrder
        guard let notifyIndex = actions.firstIndex(of: .notify),
              let tailscaleIndex = actions.firstIndex(of: .tailscale) else {
            return []
        }
        switch (notify, tailscale) {
        case (.pause, .off) where tailscaleIndex < notifyIndex:
            return ["Pause runs after Tailscale disconnects. T3 messages may fail to send."]
        case (.resume, .on) where notifyIndex < tailscaleIndex:
            return ["Resume runs before Tailscale connects. T3 messages will fail if Tailscale is off."]
        case (.pause, .on) where notifyIndex < tailscaleIndex:
            return ["Pause runs before Tailscale connects. T3 messages may fail if Tailscale is off."]
        default:
            return []
        }
    }

    public var entrySteps: [EntryStep] {
        let actions = resolvedOrder.compactMap { action -> EntryStep? in
            switch action {
            case .tailscale:
                switch tailscale {
                case .on: .connectTailscale
                case .off: .disconnectTailscale
                case .manual: nil
                }
            case .clashMac: usesClashMac ? .switchClash : nil
            case .notify: notify != .none ? .notify : nil
            case .externalSwitch(let id):
                switches.contains { $0.id == id && $0.state != .manual } ? .switchExternal(id) : nil
            }
        }
        switch notify {
        case .pause:
            return [.prepare, .activate] + actions
        case .resume:
            if let notifyIndex = actions.firstIndex(of: .notify) {
                return [.prepare] + actions[..<notifyIndex] + [.activate] + actions[notifyIndex...]
            }
            return [.prepare] + actions + [.activate]
        case .none:
            return [.prepare] + actions + [.activate]
        }
    }

    public func conditionsExpected(
        beforeStepAt index: Int,
        completed: Set<EntryStep>
    ) -> Set<Condition> {
        let prior = entrySteps.prefix(max(0, min(index, entrySteps.count)))
        var conditions: Set<Condition> = []
        if needsACPower { conditions.insert(.power) }
        if needsTailscale {
            if tailscale != .on || prior.contains(.connectTailscale) {
                conditions.insert(.tailscale)
            }
            if completed.contains(.disconnectTailscale) {
                conditions.remove(.tailscale)
            }
        }
        if completed.contains(.switchClash) {
            conditions.insert(.systemProxy)
            conditions.insert(.enhancedMode)
        }
        return conditions
    }

    public func meetsRequirements(_ status: EnvironmentStatus) -> Bool {
        (!needsACPower || status.onAC) && (!needsTailscale || status.tailscaleConnected)
    }

    public func drift(_ status: EnvironmentStatus, checking conditions: Set<Condition> = allConditions) -> [Condition] {
        var result: [Condition] = []
        if conditions.contains(.power), needsACPower, !status.onAC { result.append(.power) }
        if conditions.contains(.tailscale), needsTailscale, !status.tailscaleConnected { result.append(.tailscale) }
        if conditions.contains(.systemProxy), let target = systemProxy.target,
           status.systemProxy != (target ? .clashMac : .off) {
            result.append(.systemProxy)
        }
        if conditions.contains(.enhancedMode), let target = enhancedMode.target, status.enhancedMode != target {
            result.append(.enhancedMode)
        }
        return result
    }

    public func ready(_ status: EnvironmentStatus, checking conditions: Set<Condition> = allConditions) -> Bool {
        drift(status, checking: conditions).isEmpty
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
        var normalized = other
        normalized.name = name
        normalized.symbol = symbol
        normalized.order = order
        return self == normalized && resolvedOrder == other.resolvedOrder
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
