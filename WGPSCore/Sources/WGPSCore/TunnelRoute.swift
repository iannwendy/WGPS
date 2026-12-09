import Foundation

/// A candidate protocol + TCP port route used to reach iOS's developer tunnel service
/// over a loopback VPN (such as LocalDevVPN).
///
/// On iOS 27+, `remotepairingd` frequently binds a dynamic ephemeral port rather than
/// staying on `49152`, and `remoted` may expose RemoteXPC RSD on `58783` or a dynamic port.
public enum TunnelRoute: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// Direct `_remotepairing._tcp` (RPPairing JSON) endpoint via `tunnel_create_rppairing`.
    case rppairing(UInt16)
    /// `_remoted._tcp` RSD endpoint via `tunnel_create_remotexpc`.
    case remotexpc(UInt16)

    public var port: UInt16 {
        switch self {
        case .rppairing(let port), .remotexpc(let port):
            return port
        }
    }

    public var description: String {
        switch self {
        case .rppairing(let port):
            return "pairing:\(port)"
        case .remotexpc(let port):
            return "rsd:\(port)"
        }
    }
}

/// A discovered Bonjour service port annotated with whether its resolved host belongs
/// to one of this device's own local network interfaces.
public struct DiscoveredServicePort: Equatable, Hashable, Sendable {
    public let port: UInt16
    public let isLocalDevice: Bool

    public init(port: UInt16, isLocalDevice: Bool) {
        self.port = port
        self.isLocalDevice = isLocalDevice
    }
}

/// Deterministic planner for ordering and deduplicating candidate developer-tunnel routes.
public enum TunnelRoutePlanner {
    /// Fast default routes tried before running Bonjour discovery:
    /// `49152` (standard first `remotepairingd` port) and `58783` (standard `remoted` RSD port).
    public static let defaultRoutes: [TunnelRoute] = [
        .rppairing(49152),
        .remotexpc(58783),
    ]

    /// Returns the immediate routes to try before Bonjour discovery: cached `lastGood` route first
    /// (if valid and non-zero), followed by `defaultRoutes`, deduplicated while preserving order.
    public static func fastRoutes(lastGood: TunnelRoute?) -> [TunnelRoute] {
        var result: [TunnelRoute] = []
        var seen: Set<TunnelRoute> = []

        func appendIfValid(_ route: TunnelRoute) {
            guard route.port > 0, !seen.contains(route) else { return }
            seen.insert(route)
            result.append(route)
        }

        if let lastGood {
            appendIfValid(lastGood)
        }
        for route in defaultRoutes {
            appendIfValid(route)
        }
        return result
    }

    /// Builds deduplicated fallback routes from Bonjour-discovered `_remotepairing._tcp` and
    /// `_remoted._tcp` ports, prioritizing ports confirmed to belong to this iPhone's own
    /// interfaces ahead of other LAN peers, and skipping any routes already tried.
    public static func fallbackRoutes(
        discoveredPairingPorts: [DiscoveredServicePort],
        discoveredRSDPorts: [DiscoveredServicePort],
        excluding tried: Set<TunnelRoute>
    ) -> [TunnelRoute] {
        var result: [TunnelRoute] = []
        var seen = tried

        func appendSorted(_ ports: [DiscoveredServicePort], makeRoute: (UInt16) -> TunnelRoute) {
            let localFirst = ports.filter(\.isLocalDevice) + ports.filter { !$0.isLocalDevice }
            for entry in localFirst {
                guard entry.port > 0 else { continue }
                let route = makeRoute(entry.port)
                guard !seen.contains(route) else { continue }
                seen.insert(route)
                result.append(route)
            }
        }

        appendSorted(discoveredPairingPorts, makeRoute: TunnelRoute.rppairing)
        appendSorted(discoveredRSDPorts, makeRoute: TunnelRoute.remotexpc)
        return result
    }
}
