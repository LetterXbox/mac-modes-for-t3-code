import Foundation

public struct Recipient: Equatable, Hashable, Codable, Sendable {
    public static let linkSchemePrefix = "t3-thread://v2/"
    public static let environmentPattern = #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z"#
    public static let threadIDPattern = #"\A[A-Za-z0-9][A-Za-z0-9:_-]{0,255}\z"#
    public static let acceptedDeliveries: Set<String> = ["started", "queued", "steered", "restarted"]

    public let environmentID: String
    public let threadID: String
    public let suggestedTitle: String?

    public var url: String {
        "\(Self.linkSchemePrefix)\(environmentID)/\(threadID)"
    }

    public static func == (lhs: Recipient, rhs: Recipient) -> Bool {
        lhs.environmentID == rhs.environmentID && lhs.threadID == rhs.threadID
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(environmentID)
        hasher.combine(threadID)
    }

    public static func extractLinkIdentity(_ link: String) -> (environmentID: String, threadID: String)? {
        var raw = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("["), raw.hasSuffix(")"), let separator = raw.range(of: "](") {
            raw = String(raw[separator.upperBound..<raw.index(before: raw.endIndex)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if raw.hasPrefix(Self.linkSchemePrefix) {
            let remainder = String(raw.dropFirst(Self.linkSchemePrefix.count))
            let parts = remainder.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let env = String(parts[0]).removingPercentEncoding,
                  let token = String(parts[1]).removingPercentEncoding,
                  env.range(of: Self.environmentPattern, options: .regularExpression) != nil,
                  token.range(of: Self.threadIDPattern, options: .regularExpression) != nil else {
                return nil
            }
            return (env, token)
        }

        if let components = URLComponents(string: raw),
           let scheme = components.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           components.host?.isEmpty == false,
           components.query == nil,
           components.fragment == nil {
            var trimmedPath = components.percentEncodedPath
            if trimmedPath.hasPrefix("/") {
                trimmedPath.removeFirst()
            }
            if trimmedPath.hasSuffix("/") {
                trimmedPath.removeLast()
            }
            let segments = trimmedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count == 3,
                  segments[0] == "threads",
                  let env = String(segments[1]).removingPercentEncoding,
                  let token = String(segments[2]).removingPercentEncoding,
                  env.range(of: Self.environmentPattern, options: .regularExpression) != nil,
                  token.range(of: Self.threadIDPattern, options: .regularExpression) != nil else {
                return nil
            }
            return (env, token)
        }

        return nil
    }

    public init?(_ input: String, allowedEnvironmentID: String? = nil) {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedLabel: String?

        if raw.hasPrefix("["), raw.hasSuffix(")"), let separator = raw.range(of: "](") {
            let label = String(raw[raw.index(after: raw.startIndex)..<separator.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, label.count <= 120, !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                parsedLabel = label
            }
            raw = String(raw[separator.upperBound..<raw.index(before: raw.endIndex)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let identity = Self.extractLinkIdentity(raw) else {
            return nil
        }

        if let allowed = allowedEnvironmentID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !allowed.isEmpty,
           identity.environmentID != allowed {
            return nil
        }

        self.environmentID = identity.environmentID
        self.threadID = identity.threadID
        self.suggestedTitle = parsedLabel
    }

    public struct ThreadInspection: Equatable, Sendable {
        public static let sendableStatuses: Set<String> = [
            "completed", "idle", "interrupted", "failed", "cancelled",
        ]

        public let environmentID: String
        public let threadID: String
        public let title: String
        public let status: String
        public let archived: Bool
        public let pendingRequestCount: Int

        public init(
            environmentID: String,
            threadID: String,
            title: String,
            status: String,
            archived: Bool,
            pendingRequestCount: Int
        ) {
            self.environmentID = environmentID
            self.threadID = threadID
            self.title = title
            self.status = status
            self.archived = archived
            self.pendingRequestCount = pendingRequestCount
        }

        public var isSafeToSend: Bool {
            !archived && pendingRequestCount == 0 && Self.sendableStatuses.contains(status)
        }

        public var blockReason: String? {
            if archived { return "Archived thread. Nothing sent." }
            if pendingRequestCount > 0 {
                return "Waiting for an answer. Skipped so the message isn’t treated as a reply."
            }
            if status == "waiting" {
                return "Thread is waiting for input. Skipped."
            }
            if !Self.sendableStatuses.contains(status) {
                return "Thread is \(status). Try again when it finishes."
            }
            return nil
        }
    }

    public enum InspectionError: Error, Equatable, Sendable, LocalizedError {
        case invalidPayload
        case threadIDMismatch
        case missingEnvironmentIdentity
        case environmentMismatch
        case remoteError(String)

        public var errorDescription: String? {
            switch self {
            case .invalidPayload:
                return "Unexpected response from T3."
            case .threadIDMismatch:
                return "Returned thread ID did not match."
            case .missingEnvironmentIdentity:
                return "Couldn’t verify T3 environment identity from response."
            case .environmentMismatch:
                return "Returned thread belongs to a different T3 environment."
            case .remoteError(let message):
                return message
            }
        }
    }

    public enum SendVerification: Equatable, Sendable {
        case delivered(delivery: String, messageID: String, runID: String)
        case answeredPendingQuestion(requestID: String?)
        case unverified(String)
    }

    public func inspectThreadJSON(_ data: Data) -> Result<ThreadInspection, InspectionError> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.invalidPayload)
        }
        if let errorText = root["error"] as? String, !errorText.isEmpty {
            return .failure(.remoteError(errorText))
        }
        if let errorDict = root["error"] as? [String: Any],
           let message = errorDict["message"] as? String, !message.isEmpty {
            return .failure(.remoteError(message))
        }
        guard let thread = root["thread"] as? [String: Any],
              let returnedID = thread["threadId"] as? String,
              let archived = thread["archived"] as? Bool,
              let pending = thread["pendingRequestCount"] as? Int,
              let status = thread["status"] as? String else {
            return .failure(.invalidPayload)
        }
        guard returnedID == threadID else {
            return .failure(.threadIDMismatch)
        }

        let returnedEnvironmentID: String
        if let rawLink = thread["link"] as? String {
            guard let linkIdentity = Self.extractLinkIdentity(rawLink) else {
                return .failure(.missingEnvironmentIdentity)
            }
            guard linkIdentity.threadID == threadID else {
                return .failure(.threadIDMismatch)
            }
            returnedEnvironmentID = linkIdentity.environmentID
        } else if let directEnv = thread["environmentId"] as? String,
                  directEnv.range(of: Self.environmentPattern, options: .regularExpression) != nil {
            returnedEnvironmentID = directEnv
        } else {
            return .failure(.missingEnvironmentIdentity)
        }

        guard returnedEnvironmentID == environmentID else {
            return .failure(.environmentMismatch)
        }

        let title = (thread["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false ? title! : (suggestedTitle ?? threadID))
        return .success(ThreadInspection(
            environmentID: returnedEnvironmentID,
            threadID: returnedID,
            title: resolvedTitle,
            status: status,
            archived: archived,
            pendingRequestCount: pending
        ))
    }

    public func verifySendJSON(_ data: Data) -> SendVerification {
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
            return .unverified("Delivery receipt was empty or unreadable. Check T3 before sending again.")
        }
        if let error = root["error"], !(error is NSNull) {
            return .unverified("T3 returned an error during send. Check T3 before sending again.")
        }
        let returnedID = (root["threadId"] as? String)
            ?? (root["thread"] as? [String: Any])?["threadId"] as? String
        guard returnedID == threadID else {
            return .unverified("Delivery receipt thread ID didn’t match. Check T3 before sending again.")
        }
        if let rawLink = root["link"] as? String {
            guard let linkIdentity = Self.extractLinkIdentity(rawLink),
                  linkIdentity.environmentID == environmentID,
                  linkIdentity.threadID == threadID else {
                return .unverified("Delivery receipt environment didn’t match. Check T3 before sending again.")
            }
        }
        guard let delivery = root["delivery"] as? String else {
            return .unverified("Delivery outcome missing from receipt. Check T3 before sending again.")
        }
        if delivery == "answered" {
            return .answeredPendingQuestion(requestID: root["requestId"] as? String)
        }
        guard Self.acceptedDeliveries.contains(delivery),
              let messageID = root["messageId"] as? String, !messageID.isEmpty,
              let runID = root["runId"] as? String, !runID.isEmpty else {
            return .unverified("Delivery receipt was incomplete. Check T3 before sending again.")
        }
        return .delivered(delivery: delivery, messageID: messageID, runID: runID)
    }
}

public struct ThreadEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let environmentID: String
    public let threadID: String
    public var title: String
    public var selected: Bool
    public var lastDeliveryKind: DeliveryKind?
    public var lastDeliveryState: DeliveryState?
    public var lastSentAt: Date?
    public var departureDeadline: Date?

    public init(
        _ recipient: Recipient,
        title: String? = nil,
        selected: Bool = true
    ) {
        self.id = recipient.url
        self.environmentID = recipient.environmentID
        self.threadID = recipient.threadID
        self.title = title ?? recipient.suggestedTitle ?? recipient.threadID
        self.selected = selected
        self.lastDeliveryKind = nil
        self.lastDeliveryState = nil
        self.lastSentAt = nil
    }

    public var recipient: Recipient? {
        Recipient(id)
    }

    public func isAllowed(inEnvironment allowedEnvironmentID: String?) -> Bool {
        guard let allowed = allowedEnvironmentID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !allowed.isEmpty else {
            return true
        }
        return environmentID == allowed
    }

    public func needs(_ kind: DeliveryKind, allowedEnvironmentID: String? = nil) -> Bool {
        guard selected else { return false }
        guard isAllowed(inEnvironment: allowedEnvironmentID) else { return false }
        guard lastDeliveryState != .uncertain else { return false }
        if departureDeadline != nil { return kind == .pause }
        return lastDeliveryKind != kind
    }

    public mutating func markDelivered(_ kind: DeliveryKind, at date: Date = Date()) {
        departureDeadline = nil
        lastDeliveryKind = kind
        lastDeliveryState = .delivered
        lastSentAt = date
    }

    public mutating func markUncertain(at date: Date = Date()) {
        lastDeliveryState = .uncertain
        lastSentAt = date
    }

    public mutating func resetDeliveryState() {
        departureDeadline = nil
        lastDeliveryKind = nil
        lastDeliveryState = nil
        lastSentAt = nil
    }
}
