import Foundation

public struct SwitchCheck: Equatable, Sendable {
    public let digest: String
    public let state: SwitchState
    public let date: Date
}

public struct SwitchRecord: Equatable, Sendable {
    private var checks: [String: SwitchCheck] = [:]
    private var validFrom = Date.distantPast

    public init() {}

    public func check(of definition: SwitchDefinition) -> SwitchCheck? {
        guard let check = checks[definition.id], check.digest == definition.digest else { return nil }
        return check
    }

    public mutating func merge(_ latest: [String: SwitchCheck]) {
        for (id, check) in latest where check.date >= validFrom {
            checks[id] = check
        }
    }

    public mutating func invalidate(at date: Date = Date()) {
        checks = [:]
        validFrom = date
    }

    public mutating func keepChecks(for library: SwitchLibrary, trust: SwitchTrust) {
        let allowed = library.entries.compactMap(\.definition).filter { trust.allows($0) }
        checks = checks.filter { item in
            allowed.contains { $0.id == item.key && $0.digest == item.value.digest }
        }
    }
}

public final class SwitchRecorder: SwitchDriver, @unchecked Sendable {
    private let driver: any SwitchDriver
    private let lock = NSLock()
    private var latest: [String: SwitchCheck] = [:]

    public init(_ driver: any SwitchDriver) {
        self.driver = driver
    }

    public var checks: [String: SwitchCheck] {
        lock.withLock { latest }
    }

    public func state(_ item: TrustedSwitch) throws -> SwitchState {
        let started = Date()
        do {
            let state = try driver.state(item)
            record(state, of: item, at: started)
            return state
        } catch {
            record(.unknown, of: item, at: started)
            throw error
        }
    }

    public func set(_ item: TrustedSwitch) throws {
        record(.unknown, of: item, at: Date())
        try driver.set(item)
    }

    private func record(_ state: SwitchState, of item: TrustedSwitch, at date: Date) {
        let check = SwitchCheck(digest: item.definition.digest, state: state, date: date)
        lock.withLock { latest[item.definition.id] = check }
    }
}
