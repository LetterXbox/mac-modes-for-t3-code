import Foundation

public enum Departure: Equatable, Sendable {
    case prepare(Date)
    case cancel(Date)

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    public var message: String {
        switch self {
        case .prepare(let deadline):
            "Mac Modes — Leaving at \(timestamp(deadline)). By then, finish or safely checkpoint work on the Mac that sent this message. Stop assigning new work to that Mac now. Verify active tasks and transfers are safe, then hold work on that Mac until explicit Resume or cancellation. Use the interactive user input prompt titled ‘Mac work is safe to pause’ with an Acknowledge option. Acknowledgement only dismisses the notice. If blocked, report the blocker instead and never claim readiness. If input prompts are unavailable, reply here. Continue independent work elsewhere. Keep existing approvals and limits."
        case .cancel(let deadline):
            "Mac Modes — Departure at \(timestamp(deadline)) cancelled. Disregard that deadline. This is not a Resume or authorization for new work. Keep all existing pauses and approvals."
        }
    }
}

extension ThreadEntry {
    public func acceptsDeparture(cancelling: Bool, environment: String) -> Bool {
        guard selected, lastDeliveryState != .uncertain, isAllowed(inEnvironment: environment) else { return false }
        if cancelling { return departureDeadline != nil }
        return departureDeadline == nil && lastDeliveryKind != .pause
    }

    public mutating func recordDeparture(_ notice: Departure) {
        switch notice {
        case .prepare(let date): departureDeadline = date
        case .cancel: departureDeadline = nil
        }
    }

    public var departureLabel: String? {
        departureDeadline.map { "Leaving \($0.formatted(date: .abbreviated, time: .shortened))" }
    }
}
