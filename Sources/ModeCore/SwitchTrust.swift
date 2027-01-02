import Foundation

public struct SwitchStep: Equatable, Sendable {
    public let definition: SwitchDefinition
    public let turnOn: Bool

    var target: SwitchState { turnOn ? .on : .off }
}

public struct TrustedSwitch: Equatable, Sendable {
    public let step: SwitchStep

    public var definition: SwitchDefinition { step.definition }
    public var turnOn: Bool { step.turnOn }

    fileprivate init(_ step: SwitchStep) {
        self.step = step
    }
}

public enum SwitchError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(id: String, issue: String)
    case notApproved(String)
    case unknownState(String)
    case notConfirmed(String, turnOn: Bool)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let id, let issue):
            "Switch \(id) can’t run: \(issue)"
        case .notApproved(let name):
            "Review and approve \(name) before it runs."
        case .unknownState(let name):
            "Couldn’t tell whether \(name) is on or off. It was not changed."
        case .notConfirmed(let name, let turnOn):
            "Couldn’t confirm \(name) is \(turnOn ? "on" : "off"). Check it."
        }
    }
}

public struct SwitchLibrary: Equatable, Sendable {
    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: String
        public let definition: SwitchDefinition?
        public let issue: String?
    }

    public let entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    public static func load(_ ids: [String], from directory: URL) -> SwitchLibrary {
        var seen = Set<String>()
        return SwitchLibrary(entries: ids.filter { seen.insert($0).inserted }.map { id in
            do {
                return Entry(id: id, definition: try SwitchDefinition.read(id, from: directory), issue: nil)
            } catch {
                return Entry(id: id, definition: nil, issue: error.localizedDescription)
            }
        })
    }

    public func requiresAccessibility(for profile: ModeProfile) -> Bool {
        profile.usesClashMac || usesMenuSwitch(in: profile)
    }

    private func usesMenuSwitch(in profile: ModeProfile) -> Bool {
        profile.switches.contains { setting in
            guard setting.state != .manual,
                  let definition = entries.first(where: { $0.id == setting.id })?.definition,
                  case .menu = definition.mechanism else { return false }
            return true
        }
    }

    public func menuAccessPurpose(for profiles: [ModeProfile]) -> String {
        var actions: [String] = []
        if profiles.contains(where: { $0.systemProxy != .manual }) { actions.append("System Proxy") }
        if profiles.contains(where: { $0.enhancedMode != .manual }) { actions.append("Enhanced Mode") }
        var purpose = actions.isEmpty ? "" : "change " + actions.joined(separator: " and ") + " in ClashMac"
        if profiles.contains(where: usesMenuSwitch(in:)) {
            purpose += purpose.isEmpty ? "use your configured app menus" : " and use other app menus"
        }
        return purpose.isEmpty ? "control app menus" : purpose
    }

    public func step(for id: String, in profile: ModeProfile) throws -> SwitchStep? {
        guard let setting = profile.switches.first(where: { $0.id == id }),
              let turnOn = setting.state.target else { return nil }
        let entry = entries.first { $0.id == id }
        guard let definition = entry?.definition else {
            throw SwitchError.unavailable(id: id, issue: entry?.issue ?? "Its definition is not loaded.")
        }
        return SwitchStep(definition: definition, turnOn: turnOn)
    }

    public func steps(for profile: ModeProfile) throws -> [SwitchStep] {
        try profile.resolvedOrder.compactMap { action in
            guard case .externalSwitch(let id) = action else { return nil }
            return try step(for: id, in: profile)
        }
    }
}

public struct SwitchTrust: Codable, Equatable, Sendable {
    public private(set) var approved: [String: String] = [:]

    public init() {}

    public func allows(_ definition: SwitchDefinition) -> Bool {
        approved[definition.id] == definition.digest
    }

    public mutating func approve(_ definition: SwitchDefinition) {
        approved[definition.id] = definition.digest
    }

    public mutating func revoke(_ id: String) {
        approved[id] = nil
    }

    public func authorize(_ steps: [SwitchStep]) throws -> [TrustedSwitch] {
        try steps.map { step in
            guard allows(step.definition) else { throw SwitchError.notApproved(step.definition.name) }
            return TrustedSwitch(step)
        }
    }
}

public struct SwitchTrustStore: Sendable {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> SwitchTrust {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return SwitchTrust() }
        return try JSONDecoder().decode(SwitchTrust.self, from: Data(contentsOf: fileURL))
    }

    public func save(_ trust: SwitchTrust) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.write(try encoder.encode(trust), to: fileURL)
    }
}
