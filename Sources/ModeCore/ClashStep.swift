import Foundation

public struct ClashStep: Equatable, Sendable {
    public enum Control: String, Sendable {
        case systemProxy = "System Proxy"
        case enhancedMode = "Enhanced Mode"
    }

    public let control: Control
    public let turnOn: Bool

    public init(_ control: Control, turnOn: Bool) {
        self.control = control
        self.turnOn = turnOn
    }

    public func isComplete(in status: EnvironmentStatus) -> Bool {
        switch control {
        case .systemProxy: status.systemProxy == (turnOn ? .clashMac : .off)
        case .enhancedMode: status.enhancedMode == turnOn
        }
    }

    public func canPress(
        in status: EnvironmentStatus,
        for profile: ModeProfile,
        checking conditions: Set<ModeProfile.Condition> = [.power, .tailscale]
    ) -> Bool {
        guard profile.drift(status, checking: conditions.intersection([.power, .tailscale])).isEmpty else {
            return false
        }
        switch control {
        case .systemProxy:
            return status.systemProxy == (turnOn ? .off : .clashMac)
                && status.clashSavedProxy == !turnOn
                && (!turnOn || status.enhancedMode == false)
        case .enhancedMode:
            return status.enhancedMode == !turnOn
                && (!turnOn || status.systemProxy == .off)
        }
    }
}

public enum ClashPlanError: Error, Equatable, Sendable, LocalizedError {
    case proxyNotClashMac
    case proxyMismatch
    case enhancedModeMismatch

    public var errorDescription: String? {
        switch self {
        case .proxyNotClashMac:
            "ClashMac isn’t managing the current System Proxy. Turn that proxy off yourself, then retry."
        case .proxyMismatch:
            "Check System Proxy in ClashMac. Saved and running states must match."
        case .enhancedModeMismatch:
            "Check Enhanced Mode in ClashMac. Saved and running states must match."
        }
    }
}

extension ModeProfile {
    public func clashSteps(from status: EnvironmentStatus) throws -> [ClashStep] {
        var steps: [ClashStep] = []
        if let target = systemProxy.target {
            guard status.systemProxy == .off || status.systemProxy == .clashMac else {
                throw ClashPlanError.proxyNotClashMac
            }
            let current = status.systemProxy == .clashMac
            if current != target {
                guard status.clashSavedProxy == current else { throw ClashPlanError.proxyMismatch }
                steps.append(ClashStep(.systemProxy, turnOn: target))
            }
        }
        if let target = enhancedMode.target {
            guard let current = status.enhancedMode else { throw ClashPlanError.enhancedModeMismatch }
            if current != target {
                steps.append(ClashStep(.enhancedMode, turnOn: target))
            }
        }
        return steps.filter { !$0.turnOn } + steps.filter(\.turnOn)
    }
}
