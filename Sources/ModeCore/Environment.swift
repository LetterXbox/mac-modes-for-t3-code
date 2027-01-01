import Foundation

public struct ClashPorts: Equatable, Sendable {
    public let http: Set<Int>
    public let socks: Set<Int>

    public init(configs: [String: Any]) {
        func port(_ key: String) -> Int? {
            guard let value = (configs[key] as? NSNumber)?.intValue, (1...65535).contains(value) else { return nil }
            return value
        }
        let mixed = port("mixed-port")
        http = Set([mixed, port("port")].compactMap { $0 })
        socks = Set([mixed, port("socks-port")].compactMap { $0 })
    }
}

public enum SystemProxyState: Equatable, Sendable {
    case off
    case clashMac
    case other
    case unknown

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func resolve(_ proxies: [String: Any]?, clashPorts: ClashPorts) -> SystemProxyState {
        guard let proxies else { return .unknown }

        func enabled(_ key: String) -> Bool {
            (proxies[key] as? NSNumber)?.boolValue == true
        }
        func belongsToClash(_ prefix: String, _ ports: Set<Int>) -> Bool {
            guard let host = proxies[prefix + "Proxy"] as? String,
                  let port = (proxies[prefix + "Port"] as? NSNumber)?.intValue else { return false }
            return loopbackHosts.contains(host.lowercased()) && ports.contains(port)
        }

        let automatic = enabled("ProxyAutoConfigEnable") || enabled("ProxyAutoDiscoveryEnable")
        let http = enabled("HTTPEnable")
        let https = enabled("HTTPSEnable")
        let socks = enabled("SOCKSEnable")
        guard automatic || http || https || socks else { return .off }
        guard !automatic, http, https,
              belongsToClash("HTTP", clashPorts.http),
              belongsToClash("HTTPS", clashPorts.http),
              !socks || belongsToClash("SOCKS", clashPorts.socks) else { return .other }
        return .clashMac
    }
}

public struct EnvironmentStatus: Equatable, Sendable {
    public let onAC: Bool
    public let tailscaleConnected: Bool
    public let systemProxy: SystemProxyState
    public let clashSavedProxy: Bool?
    public let clashRuntimeTUN: Bool?
    public let clashSavedTUN: Bool?

    public let includesClashMac: Bool

    public init(onAC: Bool, tailscaleConnected: Bool) {
        self.init(
            onAC: onAC, tailscaleConnected: tailscaleConnected, includesClashMac: false, systemProxy: .unknown,
            clashSavedProxy: nil, clashRuntimeTUN: nil, clashSavedTUN: nil
        )
    }

    public init(
        onAC: Bool,
        tailscaleConnected: Bool,
        systemProxy: SystemProxyState,
        clashSavedProxy: Bool?,
        clashRuntimeTUN: Bool?,
        clashSavedTUN: Bool?
    ) {
        self.init(
            onAC: onAC, tailscaleConnected: tailscaleConnected, includesClashMac: true, systemProxy: systemProxy,
            clashSavedProxy: clashSavedProxy, clashRuntimeTUN: clashRuntimeTUN, clashSavedTUN: clashSavedTUN
        )
    }

    private init(
        onAC: Bool,
        tailscaleConnected: Bool,
        includesClashMac: Bool,
        systemProxy: SystemProxyState,
        clashSavedProxy: Bool?,
        clashRuntimeTUN: Bool?,
        clashSavedTUN: Bool?
    ) {
        self.onAC = onAC
        self.tailscaleConnected = tailscaleConnected
        self.includesClashMac = includesClashMac
        self.systemProxy = systemProxy
        self.clashSavedProxy = clashSavedProxy
        self.clashRuntimeTUN = clashRuntimeTUN
        self.clashSavedTUN = clashSavedTUN
    }

    public var enhancedMode: Bool? {
        clashRuntimeTUN == clashSavedTUN ? clashRuntimeTUN : nil
    }
}

public enum TailscaleAddress {
    private static let ipv4Mask: UInt32 = 0xFFC0_0000
    private static let ipv4Network: UInt32 = 0x6440_0000
    private static let ipv6Prefix: [UInt8] = [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]

    public static func isTailscaleIPv4(_ hostOrderIPv4: UInt32) -> Bool {
        (hostOrderIPv4 & ipv4Mask) == ipv4Network
    }

    public static func isTailscaleIPv6(_ octets: [UInt8]) -> Bool {
        octets.count == 16 && octets.prefix(ipv6Prefix.count).elementsEqual(ipv6Prefix)
    }
}
