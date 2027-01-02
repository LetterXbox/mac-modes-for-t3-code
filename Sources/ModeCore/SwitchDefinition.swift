import CryptoKit
import Foundation

public struct SwitchSetting: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let state: ModeProfile.Setting

    private enum CodingKeys: String, CodingKey {
        case id, state
    }

    public init(id: String, state: ModeProfile.Setting) {
        self.id = id
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(allowing: ["id", "state"])
        id = try values.decode(String.self, forKey: "id")
        state = try values.decode(ModeProfile.Setting.self, forKey: "state")
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(state, forKey: .state)
    }
}

public enum SwitchState: Equatable, Sendable {
    case on, off, unknown

    public static func menuMark(_ mark: String?) -> SwitchState {
        switch mark {
        case "✓"?: .on
        case ""?: .off
        default: .unknown
        }
    }
}

public struct CommandSwitch: Equatable, Sendable {
    public struct Match: Equatable, Sendable {
        public let exitCode: Int
        public let output: String?

        func accepts(exitCode: Int, text: String?) -> Bool {
            self.exitCode == exitCode && (output == nil || output == text)
        }

        func overlaps(_ other: Match) -> Bool {
            exitCode == other.exitCode && (output == nil || other.output == nil || output == other.output)
        }
    }

    public let status: [String]
    public let field: [String]?
    public let whenOn: Match
    public let whenOff: Match
    public let on: [String]
    public let off: [String]

    public func state(exitCode: Int, output: Data) -> SwitchState {
        let text = if let field { Self.value(at: field, in: output) } else { SwitchText.trimmed(output) }
        switch (
            whenOn.accepts(exitCode: exitCode, text: text),
            whenOff.accepts(exitCode: exitCode, text: text)
        ) {
        case (true, false): return .on
        case (false, true): return .off
        default: return .unknown
        }
    }

    private static func value(at field: [String], in output: Data) -> String? {
        var current: Any? = try? JSONSerialization.jsonObject(with: output)
        for key in field {
            current = (current as? [String: Any])?[key]
        }
        if let text = current as? String { return text }
        guard let number = current as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        return CFNumberIsFloatType(number as CFNumber) ? nil : number.stringValue
    }
}

public struct MenuSwitch: Equatable, Sendable {
    public enum Location: String, Decodable, Sendable {
        case menuBar, statusItem
    }

    public let bundleID: String
    public let location: Location
    public let path: [String]
}

public struct ShortcutSwitch: Equatable, Sendable {
    public let status: String
    public let whenOn: String
    public let whenOff: String
    public let on: String
    public let off: String

    public func state(output: Data) -> SwitchState {
        let text = SwitchText.trimmed(output)
        if text == whenOn { return .on }
        return text == whenOff ? .off : .unknown
    }
}

public struct SwitchDefinition: Equatable, Identifiable, Sendable {
    public enum Mechanism: Equatable, Sendable {
        case app(bundleID: String)
        case command(CommandSwitch)
        case menu(MenuSwitch)
        case shortcut(ShortcutSwitch)
    }

    public static let maxBytes = 65_536
    static let idPattern = #"\A[a-z0-9][a-z0-9-]{0,63}\z"#

    public let id: String
    public let name: String
    public let mechanism: Mechanism
    public let timeoutSeconds: Int
    public let digest: String

    public static func parse(_ data: Data, id: String) throws -> SwitchDefinition {
        guard id.range(of: idPattern, options: .regularExpression) != nil else {
            throw ConfigurationError("Switch id must be 1–64 lowercase letters, digits or -.")
        }
        guard data.count <= maxBytes else {
            throw ConfigurationError("The file is larger than 64 KB.")
        }
        let file: SwitchFile
        do {
            file = try JSONDecoder().decode(SwitchFile.self, from: data)
        } catch let error as DecodingError {
            throw ConfigurationError(ModeConfiguration.describe(error))
        }
        if let issue = file.issue { throw ConfigurationError(issue) }
        return SwitchDefinition(
            id: id,
            name: file.name,
            mechanism: file.mechanism,
            timeoutSeconds: file.timeoutSeconds,
            digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        )
    }

    static func read(_ id: String, from directory: URL) throws -> SwitchDefinition {
        guard id.range(of: idPattern, options: .regularExpression) != nil else {
            throw ConfigurationError("Switch id must be 1–64 lowercase letters, digits or -.")
        }
        let url = directory.appendingPathComponent("\(id).json", isDirectory: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            throw ConfigurationError("switches/\(id).json is missing.")
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size <= maxBytes else {
            throw ConfigurationError("switches/\(id).json must be a regular file up to 64 KB.")
        }
        guard let data = try? Data(contentsOf: url) else {
            throw ConfigurationError("Couldn’t read switches/\(id).json.")
        }
        return try parse(data, id: id)
    }

    public var reviewText: String {
        let detail: [String]
        switch mechanism {
        case .app(let bundleID):
            detail = [
                "On: launch app \(bundleID)",
                "Off: ask app \(bundleID) to quit",
                "Status: whether \(bundleID) is running",
            ]
        case .command(let command):
            detail = [
                "On: \(SwitchText.quoted(command.on))",
                "Off: \(SwitchText.quoted(command.off))",
                "Status: \(SwitchText.quoted(command.status))",
                command.field.map { "JSON field: \(SwitchText.quoted($0))" },
                "Is on: \(Self.describe(command.whenOn))",
                "Is off: \(Self.describe(command.whenOff))",
            ].compactMap { $0 }
        case .menu(let menu):
            let place = menu.location == .menuBar ? "menu bar" : "status item"
            detail = [
                "On and off: press \(SwitchText.quoted(menu.path))",
                "Where: \(place) of app \(menu.bundleID)",
                "Status: the item’s check mark",
            ]
        case .shortcut(let shortcut):
            detail = [
                "On: run shortcut \(SwitchText.quoted([shortcut.on]))",
                "Off: run shortcut \(SwitchText.quoted([shortcut.off]))",
                "Status: run shortcut \(SwitchText.quoted([shortcut.status]))",
                "Is on: output \(SwitchText.quoted([shortcut.whenOn]))",
                "Is off: output \(SwitchText.quoted([shortcut.whenOff]))",
            ]
        }
        return (["\(name) — switches/\(id).json"] + detail + [
            "Time limit: \(timeoutSeconds) s", "SHA-256: \(digest)",
        ]).joined(separator: "\n")
    }

    private static func describe(_ match: CommandSwitch.Match) -> String {
        let exit = "exit code \(match.exitCode)"
        return match.output.map { "\(exit), output \(SwitchText.quoted([$0]))" } ?? exit
    }
}

enum SwitchText {
    private static let hiddenCategories: [Unicode.GeneralCategory] = [
        .control, .format, .lineSeparator, .paragraphSeparator,
    ]

    static func isVisible(_ text: String, maxLength: Int) -> Bool {
        let scalars = text.unicodeScalars
        return (1...maxLength).contains(scalars.count)
            && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !hasHiddenCharacters(text)
    }

    static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { hiddenCategories.contains($0.properties.generalCategory) }
    }

    static func trimmed(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func quoted(_ values: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(values) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

enum SwitchProgram {
    private static let launchers: Set<String> = [
        "sh", "bash", "dash", "zsh", "ksh", "csh", "tcsh", "fish", "env", "xargs", "osascript", "sudo", "su", "doas",
    ]
    private static let builtInNames: Set<String> = ["tailscale", "tailscale.app", "clashmac", "clashmac.app", "clashmaccli"]
    private static let builtInBundles = ["app.clashmac", "io.tailscale", "io.github.letterxbox.macmodes"]
    private static let bundlePattern = #"\A(?=.{1,155}\z)[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+\z"#
    private static let credentialPattern = #"(?i)\A-.*(password|passphrase|token|secret|api[-_]?key)(=.*)?\z"#

    static func bundleIssue(_ bundleID: String) -> String? {
        guard bundleID.range(of: bundlePattern, options: .regularExpression) != nil else {
            return "bundleID must look like com.example.App."
        }
        let lowercased = bundleID.lowercased()
        guard !builtInBundles.contains(where: { lowercased == $0 || lowercased.hasPrefix($0 + ".") }) else {
            return "Use the built-in settings for Tailscale and ClashMac. Mac Modes can’t switch itself."
        }
        return nil
    }

    static func pathIssue(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map { $0.lowercased() }
        guard parts.count > 1, parts[0].isEmpty,
              parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return "A command must start with an absolute executable path."
        }
        guard !launchers.contains(parts[parts.count - 1]) else {
            return "Call the tool directly. Shells, env, xargs, osascript and sudo are not allowed."
        }
        guard builtInNames.isDisjoint(with: parts) else {
            return "Use the built-in settings for Tailscale and ClashMac."
        }
        return nil
    }

    static func commandIssue(_ command: [String]) -> String? {
        guard (1...32).contains(command.count),
              command.allSatisfy({ $0.unicodeScalars.count <= 1024 && !SwitchText.hasHiddenCharacters($0) }) else {
            return "A command needs 1–32 items of up to 1024 visible characters."
        }
        if let issue = pathIssue(command[0]) { return issue }
        guard !command.dropFirst().contains(where: {
            $0.range(of: credentialPattern, options: .regularExpression) != nil
        }) else {
            return "Keep credentials out of switch files."
        }
        return nil
    }
}

private struct SwitchFile: Decodable {
    private struct MatchFile: Decodable {
        let match: CommandSwitch.Match

        init(from decoder: Decoder) throws {
            let values = try decoder.container(allowing: ["exitCode", "output"])
            guard !values.allKeys.isEmpty else {
                throw ConfigurationError("status on and off each need exitCode or output.")
            }
            match = CommandSwitch.Match(
                exitCode: try values.contains("exitCode") ? values.decode(Int.self, forKey: "exitCode") : 0,
                output: try values.contains("output") ? values.decode(String.self, forKey: "output") : nil
            )
        }
    }

    private struct CommandStatus: Decodable {
        let command: [String]
        let field: [String]?
        let on: CommandSwitch.Match
        let off: CommandSwitch.Match

        init(from decoder: Decoder) throws {
            let values = try decoder.container(allowing: ["command", "field", "on", "off"])
            command = try values.decode([String].self, forKey: "command")
            field = try values.contains("field") ? values.decode([String].self, forKey: "field") : nil
            on = try values.decode(MatchFile.self, forKey: "on").match
            off = try values.decode(MatchFile.self, forKey: "off").match
        }
    }

    private struct ShortcutStatus: Decodable {
        let shortcut: String
        let on: String
        let off: String

        init(from decoder: Decoder) throws {
            let values = try decoder.container(allowing: ["shortcut", "on", "off"])
            shortcut = try values.decode(String.self, forKey: "shortcut")
            on = try values.decode(String.self, forKey: "on")
            off = try values.decode(String.self, forKey: "off")
        }
    }

    private enum Kind: String, Decodable {
        case app, command, menu, shortcut

        var keys: Set<String> {
            switch self {
            case .app: ["bundleID"]
            case .command, .shortcut: ["status", "on", "off"]
            case .menu: ["bundleID", "location", "path"]
            }
        }
    }

    let name: String
    let timeoutSeconds: Int
    let mechanism: SwitchDefinition.Mechanism

    init(from decoder: Decoder) throws {
        let kind = try decoder.container(keyedBy: AnyKey.self).decode(Kind.self, forKey: "type")
        let values = try decoder.container(allowing: kind.keys.union(["name", "type", "timeoutSeconds"]))
        name = try values.decode(String.self, forKey: "name")
        timeoutSeconds = try values.contains("timeoutSeconds") ? values.decode(Int.self, forKey: "timeoutSeconds") : 10
        switch kind {
        case .app:
            mechanism = .app(bundleID: try values.decode(String.self, forKey: "bundleID"))
        case .command:
            let status = try values.decode(CommandStatus.self, forKey: "status")
            mechanism = .command(CommandSwitch(
                status: status.command,
                field: status.field,
                whenOn: status.on,
                whenOff: status.off,
                on: try values.decode([String].self, forKey: "on"),
                off: try values.decode([String].self, forKey: "off")
            ))
        case .menu:
            mechanism = .menu(MenuSwitch(
                bundleID: try values.decode(String.self, forKey: "bundleID"),
                location: try values.decode(MenuSwitch.Location.self, forKey: "location"),
                path: try values.decode([String].self, forKey: "path")
            ))
        case .shortcut:
            let status = try values.decode(ShortcutStatus.self, forKey: "status")
            mechanism = .shortcut(ShortcutSwitch(
                status: status.shortcut,
                whenOn: status.on,
                whenOff: status.off,
                on: try values.decode(String.self, forKey: "on"),
                off: try values.decode(String.self, forKey: "off")
            ))
        }
    }

    var issue: String? {
        guard SwitchText.isVisible(name, maxLength: 40) else {
            return "name must be 1–40 visible characters without surrounding spaces."
        }
        guard (1...60).contains(timeoutSeconds) else {
            return "timeoutSeconds must be from 1 to 60."
        }
        switch mechanism {
        case .app(let bundleID): return SwitchProgram.bundleIssue(bundleID)
        case .command(let command): return Self.issue(in: command)
        case .menu(let menu): return Self.issue(in: menu)
        case .shortcut(let shortcut): return Self.issue(in: shortcut)
        }
    }

    private static func issue(in command: CommandSwitch) -> String? {
        for arguments in [command.status, command.on, command.off] {
            if let issue = SwitchProgram.commandIssue(arguments) { return issue }
        }
        let matches = [command.whenOn, command.whenOff]
        guard matches.allSatisfy({ (0...255).contains($0.exitCode) }),
              matches.compactMap(\.output).allSatisfy({ SwitchText.isVisible($0, maxLength: 1024) }) else {
            return "exitCode must be 0–255 and output must be visible text without surrounding spaces."
        }
        guard !command.whenOn.overlaps(command.whenOff) else {
            return "status on and off must not match the same result."
        }
        if let field = command.field {
            guard (1...8).contains(field.count), field.allSatisfy({ SwitchText.isVisible($0, maxLength: 80) }),
                  matches.allSatisfy({ $0.output != nil }) else {
                return "field needs 1–8 visible keys, and status on and off both need output."
            }
        }
        return nil
    }

    private static func issue(in menu: MenuSwitch) -> String? {
        if let issue = SwitchProgram.bundleIssue(menu.bundleID) { return issue }
        let minimum = menu.location == .menuBar ? 2 : 1
        guard (minimum...8).contains(menu.path.count),
              menu.path.allSatisfy({ SwitchText.isVisible($0, maxLength: 120) }) else {
            return "path needs up to 8 visible menu titles, starting with the menu’s title for menuBar."
        }
        return nil
    }

    private static func issue(in shortcut: ShortcutSwitch) -> String? {
        guard [shortcut.status, shortcut.on, shortcut.off].allSatisfy({
            SwitchText.isVisible($0, maxLength: 120) && !$0.hasPrefix("-")
        }) else {
            return "Shortcut names must be 1–120 visible characters and can’t start with -."
        }
        guard [shortcut.whenOn, shortcut.whenOff].allSatisfy({ SwitchText.isVisible($0, maxLength: 1024) }),
              shortcut.whenOn != shortcut.whenOff else {
            return "status on and off must be different visible text."
        }
        return nil
    }
}

struct AnyKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    let intValue: Int? = nil

    init(stringLiteral value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Decoder {
    func container(allowing keys: Set<String>) throws -> KeyedDecodingContainer<AnyKey> {
        let values = try container(keyedBy: AnyKey.self)
        if let extra = Set(values.allKeys.map(\.stringValue)).subtracting(keys).min() {
            let path = codingPath.reduce(into: "") { text, key in
                text += key.intValue.map { "[\($0)]" } ?? (text.isEmpty ? key.stringValue : ".\(key.stringValue)")
            }
            throw ConfigurationError("\(path.isEmpty ? "File" : path) has an unsupported key \(extra).")
        }
        return values
    }
}
