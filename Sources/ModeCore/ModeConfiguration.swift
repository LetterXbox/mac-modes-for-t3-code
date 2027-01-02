import Foundation

public struct ConfigurationError: Error, Equatable, Sendable, LocalizedError {
    public let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

public struct ModeConfiguration: Equatable, Sendable {
    public static let maxProfiles = 12
    public static let maxNameLength = 40
    public static let maxSwitches = 12

    private static let idPattern = #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z"#
    private static let symbolPattern = #"\A(?=.{1,80}\z)[a-z0-9]+(\.[a-z0-9]+)*\z"#
    private static let profileKeys: Set<String> = [
        "id", "name", "symbol", "tailscale", "requiresAC", "notify",
    ]
    private static let optionalProfileKeys: Set<String> = ["systemProxy", "enhancedMode", "switches", "order"]

    public let profiles: [ModeProfile]
    public let departureMinutes: [Int]

    public init(profiles: [ModeProfile], departureMinutes: [Int]) {
        self.profiles = profiles
        self.departureMinutes = departureMinutes
    }

    public static let defaults = ModeConfiguration(
        profiles: [.home, .onTheGo],
        departureMinutes: [30, 60, 120, 180]
    )

    private struct ProfileFile: Codable {
        let profiles: [ModeProfile]
        let departureMinutes: [Int]?
    }

    private struct LegacyFile: Decodable {
        let home: ModeProfile.Setting
        let stablePlace: ModeProfile.Setting
        let onTheGo: ModeProfile.Setting
        let departureMinutes: [Int]?
    }

    public static func parse(_ data: Data) throws -> ModeConfiguration {
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigurationError("Expected a JSON object.")
        }
        do {
            if fields["profiles"] == nil {
                return try parseLegacy(data, fields: fields)
            }
            return try parseProfiles(data, fields: fields)
        } catch let error as DecodingError {
            throw ConfigurationError(describe(error))
        }
    }

    public var switchIDs: [String] {
        profiles.flatMap(\.switches).map(\.id)
    }

    public var usesClashMac: Bool {
        profiles.contains(where: \.usesClashMac)
    }

    public func selection(_ shown: ModeProfile) -> ModeProfile? {
        profiles.first { $0 == shown }
    }

    public func activeProfile(replacing current: ModeProfile) -> ModeProfile? {
        profiles.first { $0.behavesLike(current) }
    }

    public func validate() throws {
        guard (1...Self.maxProfiles).contains(profiles.count) else {
            throw ConfigurationError("Use 1–\(Self.maxProfiles) profiles.")
        }
        guard Set(profiles.map(\.id)).count == profiles.count else {
            throw ConfigurationError("Profile ids must be unique.")
        }
        guard Set(profiles.map(\.name)).count == profiles.count else {
            throw ConfigurationError("Profile names must be unique.")
        }
        for (index, profile) in profiles.enumerated() {
            if let issue = Self.issue(in: profile) {
                throw ConfigurationError("profiles[\(index)]: \(issue)")
            }
        }
        guard (1...10).contains(departureMinutes.count),
              Set(departureMinutes).count == departureMinutes.count,
              departureMinutes.allSatisfy({ (1...1440).contains($0) }) else {
            throw ConfigurationError("departureMinutes needs 1–10 unique whole minutes from 1 to 1440.")
        }
    }

    public func encodedData() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(ProfileFile(profiles: profiles, departureMinutes: departureMinutes))
        data.append(0x0A)
        return data
    }

    static func read(_ url: URL) throws -> ModeConfiguration {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .defaults
        }
        return try parse(data)
    }

    private static func parseProfiles(_ data: Data, fields: [String: Any]) throws -> ModeConfiguration {
        try checkKeys(fields, required: ["profiles"], optional: ["departureMinutes"], at: "modes.json")
        if let entries = fields["profiles"] as? [[String: Any]] {
            for (index, entry) in entries.enumerated() {
                try checkKeys(entry, required: profileKeys, optional: optionalProfileKeys, at: "profiles[\(index)]")
            }
        }
        let file = try JSONDecoder().decode(ProfileFile.self, from: data)
        let configuration = ModeConfiguration(
            profiles: file.profiles,
            departureMinutes: try checkedMinutes(file.departureMinutes, fields: fields)
        )
        try configuration.validate()
        return configuration
    }

    private static func parseLegacy(_ data: Data, fields: [String: Any]) throws -> ModeConfiguration {
        try checkKeys(
            fields, required: ["home", "stablePlace", "onTheGo"], optional: ["departureMinutes"], at: "modes.json"
        )
        let file = try JSONDecoder().decode(LegacyFile.self, from: data)
        guard file.home != .off, file.stablePlace != .off, file.onTheGo != .on else {
            throw ConfigurationError("Home and Stable Place accept on or manual. On the Go accepts off or manual.")
        }
        var home = ModeProfile.clashHome
        var stablePlace = ModeProfile.clashStablePlace
        var onTheGo = ModeProfile.clashOnTheGo
        home.tailscale = file.home
        stablePlace.tailscale = file.stablePlace
        onTheGo.tailscale = file.onTheGo
        return ModeConfiguration(
            profiles: [home, stablePlace, onTheGo],
            departureMinutes: try checkedMinutes(file.departureMinutes, fields: fields)
        )
    }

    private static func issue(in profile: ModeProfile) -> String? {
        guard profile.id.range(of: idPattern, options: .regularExpression) != nil else {
            return "id must be 1–64 letters, digits, _ or -, starting with a letter or digit."
        }
        guard SwitchText.isVisible(profile.name, maxLength: maxNameLength) else {
            return "name must be 1–\(maxNameLength) visible characters without surrounding spaces."
        }
        guard profile.symbol.range(of: symbolPattern, options: .regularExpression) != nil else {
            return "symbol must be an SF Symbol name."
        }
        if (profile.systemProxy == .on && profile.enhancedMode != .off)
            || (profile.enhancedMode == .on && profile.systemProxy != .off) {
            return "systemProxy on needs enhancedMode off, and enhancedMode on needs systemProxy off."
        }
        if profile.notify == .resume, !profile.requiresAC || profile.tailscale == .off {
            return "notify resume needs requiresAC true and tailscale on or manual."
        }
        let switchIDs = profile.switches.map(\.id)
        guard switchIDs.count <= maxSwitches, Set(switchIDs).count == switchIDs.count,
              switchIDs.allSatisfy({
                  $0.range(of: SwitchDefinition.idPattern, options: .regularExpression) != nil
              }) else {
            return "switches needs up to \(maxSwitches) unique ids of lowercase letters, digits or -."
        }
        if let order = profile.order {
            let expected = Set(profile.defaultOrder)
            guard order.count == Set(order).count, Set(order) == expected else {
                return "order must list each configured action once."
            }
        }
        return nil
    }

    private static func checkedMinutes(_ minutes: [Int]?, fields: [String: Any]) throws -> [Int] {
        guard fields["departureMinutes"] != nil else { return defaults.departureMinutes }
        guard let minutes, (1...10).contains(minutes.count), Set(minutes).count == minutes.count,
              minutes.allSatisfy({ (1...1440).contains($0) }) else {
            throw ConfigurationError("departureMinutes needs 1–10 unique whole minutes from 1 to 1440.")
        }
        return minutes
    }

    private static func checkKeys(
        _ fields: [String: Any], required: Set<String>, optional: Set<String> = [], at path: String
    ) throws {
        let found = Set(fields.keys)
        if let missing = required.subtracting(found).min() {
            throw ConfigurationError("\(path) is missing \(missing).")
        }
        if let extra = found.subtracting(required).subtracting(optional).min() {
            throw ConfigurationError("\(path) has an unsupported key \(extra).")
        }
    }

    static func describe(_ error: DecodingError) -> String {
        let context: DecodingError.Context
        switch error {
        case .typeMismatch(_, let found): context = found
        case .valueNotFound(_, let found): context = found
        case .keyNotFound(_, let found): context = found
        case .dataCorrupted(let found): context = found
        @unknown default: return "Unsupported value."
        }
        let path = context.codingPath.reduce(into: "") { text, key in
            if let index = key.intValue {
                text += "[\(index)]"
            } else {
                text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return path.isEmpty ? "Unsupported value." : "Unsupported value at \(path)."
    }
}

public struct ModeConfigurationStore: Sendable {
    private let url: URL
    private var lastValid: ModeConfiguration?

    public init(url: URL) {
        self.url = url
    }

    public mutating func reload() -> (configuration: ModeConfiguration?, issue: String?) {
        do {
            lastValid = try ModeConfiguration.read(url)
            return (lastValid, nil)
        } catch {
            return (lastValid, error.localizedDescription)
        }
    }

    public mutating func save(_ configuration: ModeConfiguration, expected: ModeConfiguration? = nil) throws {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw ConfigurationError("modes.json must be a regular file.")
        }
        let current: ModeConfiguration
        do {
            current = try ModeConfiguration.read(url)
        } catch {
            throw ConfigurationError("modes.json changed on disk. Fix it before saving.")
        }
        if let expected, current != expected {
            throw ConfigurationError("modes.json changed on disk. Review the latest modes and try again.")
        }
        let data = try configuration.encodedData()
        _ = try ModeConfiguration.parse(data)
        try PrivateFile.write(data, to: url)
        lastValid = configuration
    }
}
