import Foundation

public struct ConnectionSettings: Codable, Equatable, Sendable {
    public static let defaultPauseMessage =
        "Mac Modes — {mode}. Please safely checkpoint and pause work on the Mac that sent this message. Do not assign new work to that Mac until I resume. Continue independent work elsewhere."

    public static let defaultResumeMessageTemplate =
        "Mac Modes — {mode}. The Mac that sent this message is on AC power with Tailscale connected. Recheck availability and resume only previously authorized, paused work on that Mac. Keep existing approvals and limits."

    public static let maxMessageBytes = 2000

    private static let sshTargetPattern = #"\A([A-Za-z0-9._-]+@)?[A-Za-z0-9][A-Za-z0-9._-]{0,253}\z"#
    private static let sshHostNamePattern = #"\A[A-Za-z0-9][A-Za-z0-9.:-]{0,253}\z"#
    private static let remotePathPattern = #"\A(~/|/)?[A-Za-z0-9._][A-Za-z0-9._-]*(/[A-Za-z0-9._-]+)*\z"#

    public var sshTarget: String
    public var sshHostName: String
    public var remoteT3Path: String
    public var allowedEnvironmentID: String
    public var pauseMessage: String
    public var resumeMessageTemplate: String

    public init(
        sshTarget: String = "",
        sshHostName: String = "",
        remoteT3Path: String = "t3",
        allowedEnvironmentID: String = "",
        pauseMessage: String = Self.defaultPauseMessage,
        resumeMessageTemplate: String = Self.defaultResumeMessageTemplate
    ) {
        self.sshTarget = sshTarget
        self.sshHostName = sshHostName
        self.remoteT3Path = remoteT3Path
        self.allowedEnvironmentID = allowedEnvironmentID
        self.pauseMessage = pauseMessage
        self.resumeMessageTemplate = resumeMessageTemplate
    }

    public var trimmedTarget: String {
        sshTarget.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var trimmedHostName: String {
        sshHostName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var trimmedRemotePath: String {
        let value = remoteT3Path.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "t3" : value
    }

    public var trimmedAllowedEnvironmentID: String {
        allowedEnvironmentID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isConfigured: Bool {
        !trimmedTarget.isEmpty && validationError == nil
    }

    public var validationError: String? {
        if !trimmedTarget.isEmpty {
            guard trimmedTarget.range(of: Self.sshTargetPattern, options: .regularExpression) != nil else {
                return "SSH target may only contain letters, digits, ., _, -, and an optional user@ prefix."
            }
        }
        if !trimmedHostName.isEmpty {
            guard trimmedHostName.range(of: Self.sshHostNamePattern, options: .regularExpression) != nil else {
                return "SSH HostName must be a valid hostname or IP address."
            }
        }
        let path = trimmedRemotePath
        guard path.range(of: Self.remotePathPattern, options: .regularExpression) != nil,
              !path.split(separator: "/").contains("..") else {
            return "Remote t3 path contains unsupported characters."
        }
        if !trimmedAllowedEnvironmentID.isEmpty {
            guard trimmedAllowedEnvironmentID.range(of: Recipient.environmentPattern, options: .regularExpression) != nil else {
                return "Environment ID contains unsupported characters."
            }
        }
        for (label, text) in [("Pause message", pauseMessage), ("Resume message", resumeMessageTemplate)] {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "\(label) cannot be empty."
            }
            if trimmed.utf8.count > Self.maxMessageBytes || trimmed.contains("\0") {
                return "\(label) is too long or contains invalid characters."
            }
        }
        return nil
    }

    public func renderedMessage(_ kind: DeliveryKind, modeName: String) -> String {
        let template = switch kind {
        case .pause: pauseMessage
        case .resume: resumeMessageTemplate
        }
        return template
            .replacingOccurrences(of: "{mode}", with: modeName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public enum ArgumentError: Error, Equatable, Sendable, LocalizedError {
        case missingTarget
        case invalidSettings(String)
        case invalidThreadID

        public var errorDescription: String? {
            switch self {
            case .missingTarget:
                return "Configure your SSH target in Settings first."
            case .invalidSettings(let reason):
                return reason
            case .invalidThreadID:
                return "Invalid thread ID."
            }
        }
    }

    private func baseSSHArguments() throws -> [String] {
        guard !trimmedTarget.isEmpty else { throw ArgumentError.missingTarget }
        if let error = validationError { throw ArgumentError.invalidSettings(error) }
        var args = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "ClearAllForwardings=yes",
            "-o", "ForwardAgent=no",
            "-o", "ForwardX11=no",
        ]
        if !trimmedHostName.isEmpty {
            args.append(contentsOf: ["-o", "HostName=\(trimmedHostName)"])
        }
        args.append(contentsOf: ["--", trimmedTarget])
        return args
    }

    public func sshShowArguments(threadID: String) throws -> [String] {
        guard threadID.range(of: Recipient.threadIDPattern, options: .regularExpression) != nil else {
            throw ArgumentError.invalidThreadID
        }
        return try baseSSHArguments() + [trimmedRemotePath, "thread", "show", threadID, "--messages", "0", "--json"]
    }

    public func sshSendArguments(threadID: String) throws -> [String] {
        guard threadID.range(of: Recipient.threadIDPattern, options: .regularExpression) != nil else {
            throw ArgumentError.invalidThreadID
        }
        return try baseSSHArguments() + [trimmedRemotePath, "thread", "send", threadID, "-", "--json"]
    }
}

public struct AppState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var settings: ConnectionSettings
    public var entries: [ThreadEntry]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        settings: ConnectionSettings = ConnectionSettings(),
        entries: [ThreadEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.settings = settings
        self.entries = entries
    }
}

public struct StateStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("MacModes", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }

    public func load() throws -> AppState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return AppState()
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppState.self, from: data)
    }

    public func save(_ state: AppState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try PrivateFile.write(try encoder.encode(state), to: fileURL)
    }
}

enum PrivateFile {
    static func write(_ data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent)-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }
}
