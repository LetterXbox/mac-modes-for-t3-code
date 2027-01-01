import Foundation

public struct SwitchRow: Equatable, Identifiable, Sendable {
    public enum Standing: Equatable, Sendable {
        case attention, ready, unchecked, idle
    }

    public let id: String
    public let name: String
    public let state: String
    public let target: String?
    public let standing: Standing
    public let check: SwitchCheck?
    public let issue: String?
    public let definition: SwitchDefinition?
    public let needsReview: Bool
    public let hasApproval: Bool

    public var checkLabel: String? {
        guard let check else { return nil }
        let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(check.date) ? .omitted : .abbreviated
        let time = check.date.formatted(date: day, time: .shortened)
        return check.state == .unknown ? "Checked \(time)" : "Last verified \(time)"
    }

    public var targetLabel: String? {
        guard standing != .ready, let target, target != state else { return nil }
        return "Target \(target)"
    }

    public var detail: String? {
        let parts = [targetLabel, checkLabel].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var menuLabel: String {
        ([state] + [targetLabel, checkLabel].compactMap { $0?.lowercasedFirst }).joined(separator: " · ")
    }
}

public struct SwitchOverview: Equatable, Sendable {
    public static let menuLimit = 15

    public let title: String
    public let summary: String
    public let rows: [SwitchRow]

    public init(
        configuration: ModeConfiguration?,
        activeMode: ModeProfile?,
        status: EnvironmentStatus?,
        library: SwitchLibrary,
        trust: SwitchTrust,
        record: SwitchRecord
    ) {
        let profiles = configuration?.profiles ?? []
        let inUse = Set(profiles.flatMap(\.switches).filter { $0.state != .manual }.map(\.id))
        let builtIn = Self.builtInRows(profiles: profiles, activeMode: activeMode, status: status)
        let external = library.entries.map { entry in
            Self.externalRow(
                entry, target: activeMode?.switches.first { $0.id == entry.id }?.state.target,
                isUsed: inUse.contains(entry.id), trust: trust, record: record
            )
        }
        let all = builtIn + external
        title = activeMode?.name ?? "No Mode"
        summary = Self.summary(of: all, hasMode: activeMode != nil, isChecking: status == nil)
        rows = all.filter { $0.standing == .attention }
            + all.filter { $0.standing == .ready || $0.standing == .unchecked }
            + all.filter { $0.standing == .idle }
    }

    public var attentionCount: Int {
        rows.filter { $0.standing == .attention }.count
    }

    public var menuRows: [SwitchRow] {
        Array(rows.prefix(Self.menuLimit))
    }

    public var hiddenMenuRowCount: Int {
        max(0, rows.count - Self.menuLimit)
    }

    public func rows(matching query: String) -> [SwitchRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return rows }
        return rows.filter {
            $0.name.localizedStandardContains(text) || $0.id.localizedStandardContains(text)
        }
    }

    private static func summary(of rows: [SwitchRow], hasMode: Bool, isChecking: Bool) -> String {
        if isChecking { return "Checking…" }
        let attention = rows.filter { $0.standing == .attention }.count
        let ready = rows.filter { $0.standing == .ready }.count
        let unchecked = rows.filter { $0.standing == .unchecked }.count
        let wanted = rows.filter { $0.target != nil && $0.standing != .idle }.count
        var parts: [String] = []
        if hasMode, wanted > 0 { parts.append("\(ready) of \(wanted) ready") }
        if attention > 0 { parts.append(attention == 1 ? "1 needs attention" : "\(attention) need attention") }
        if unchecked > 0 { parts.append("\(unchecked) not checked") }
        if parts.isEmpty { return hasMode ? "Active" : "Choose a mode" }
        return parts.joined(separator: " · ")
    }

    private static func builtInRows(
        profiles: [ModeProfile], activeMode: ModeProfile?, status: EnvironmentStatus?
    ) -> [SwitchRow] {
        func row(
            _ condition: ModeProfile.Condition, _ name: String, state: String?, target: String?
        ) -> SwitchRow {
            let standing: SwitchRow.Standing
            if let status, state != nil, activeMode?.drift(status).contains(condition) == true {
                standing = .attention
            } else if target == nil {
                standing = .idle
            } else if state == nil {
                standing = .unchecked
            } else {
                standing = state == target ? .ready : .idle
            }
            return SwitchRow(
                id: "builtin.\(condition)", name: name, state: state ?? "Checking…", target: target,
                standing: standing, check: nil, issue: nil, definition: nil, needsReview: false, hasApproval: false
            )
        }

        var rows: [SwitchRow] = []
        if profiles.contains(where: \.needsACPower) {
            rows.append(row(
                .power, "AC Power", state: status.map { $0.onAC ? "Connected" : "On Battery" },
                target: activeMode?.needsACPower == true ? "Connected" : nil
            ))
        }
        let tailscaleTarget: Bool? = activeMode.flatMap { $0.needsTailscale ? true : $0.tailscale.target }
        rows.append(row(
            .tailscale, "Tailscale", state: status.map { label($0.tailscaleConnected) },
            target: tailscaleTarget.map(label)
        ))
        guard profiles.contains(where: \.usesClashMac) else { return rows }
        let clash = status.flatMap { $0.includesClashMac ? $0 : nil }
        rows.append(row(
            .systemProxy, "System Proxy", state: clash.map { label($0.systemProxy) },
            target: activeMode?.systemProxy.target.map(label)
        ))
        rows.append(row(
            .enhancedMode, "Enhanced Mode", state: clash.map(enhancedLabel),
            target: activeMode?.enhancedMode.target.map(label)
        ))
        return rows
    }

    private static func externalRow(
        _ entry: SwitchLibrary.Entry, target: Bool?, isUsed: Bool, trust: SwitchTrust, record: SwitchRecord
    ) -> SwitchRow {
        let allowed = entry.definition.map { trust.allows($0) } ?? false
        let check = allowed ? entry.definition.flatMap { record.check(of: $0) } : nil
        let state: String
        let standing: SwitchRow.Standing
        if entry.definition == nil {
            state = "Unavailable"
            standing = isUsed ? .attention : .idle
        } else if !allowed {
            state = "Needs review"
            standing = isUsed ? .attention : .idle
        } else if let check {
            state = label(check.state)
            if let target {
                standing = check.state == (target ? .on : .off) ? .ready : .attention
            } else {
                standing = .idle
            }
        } else {
            state = "Not checked"
            standing = target == nil ? .idle : .unchecked
        }
        return SwitchRow(
            id: entry.id, name: entry.definition?.name ?? entry.id, state: state, target: target.map(label),
            standing: standing, check: check, issue: entry.issue, definition: entry.definition,
            needsReview: entry.definition != nil && !allowed, hasApproval: trust.approved[entry.id] != nil
        )
    }

    private static func label(_ isOn: Bool) -> String {
        isOn ? "On" : "Off"
    }

    private static func label(_ state: SwitchState) -> String {
        switch state {
        case .on: "On"
        case .off: "Off"
        case .unknown: "Unknown"
        }
    }

    private static func label(_ proxy: SystemProxyState) -> String {
        switch proxy {
        case .off: "Off"
        case .clashMac: "On"
        case .other: "Other app"
        case .unknown: "Unknown"
        }
    }

    private static func enhancedLabel(_ status: EnvironmentStatus) -> String {
        if let enabled = status.enhancedMode { return label(enabled) }
        return status.clashRuntimeTUN == nil && status.clashSavedTUN == nil ? "Unknown" : "Mismatch"
    }
}

private extension String {
    var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
