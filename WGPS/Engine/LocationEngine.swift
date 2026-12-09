import Darwin
import Foundation
import WGPSCore
#if !targetEnvironment(simulator)
import Network
import idevice
#endif

/// Concurrency-safe async location simulation backend bridging `WGPSCore.LocationBackend`
/// to `libidevice_ffi.a` DVT location simulation on physical iOS devices, and to an
/// in-memory simulated backend on iOS Simulator (for simulator builds and `WGPSTests`).
///
/// Supports dynamic iOS 27+ developer tunnel discovery: tries the cached last-working route,
/// fast defaults (`pairing:49152` via `tunnel_create_rppairing` and `rsd:58783` via
/// `tunnel_create_remotexpc`), and parallel Bonjour discovery of live `_remotepairing._tcp`
/// and `_remoted._tcp` ports advertised by this iPhone.
actor LocationEngine: LocationBackend {
    static let shared = LocationEngine()

    #if targetEnvironment(simulator)
    private var activeSession: Bool = false
    private(set) var simulatedCoordinate: GeoCoordinate?
    private(set) var lastTunnelRouteDescription: String? = "simulator"
    private(set) var lastDiagnosticDetail: String?
    #else
    private let ffiQueue = DispatchQueue(label: "com.wgps.location.ffi", qos: .userInitiated)
    private let handles = NativeHandleBox()
    #endif

    init() {}

    func set(
        coordinate: GeoCoordinate,
        pairingPath: String,
        deviceIP: String
    ) async -> Result<Void, LocationBackendError> {
        guard coordinate.isValid else {
            return .failure(.invalidCoordinate)
        }
        let trimmedPath = pairingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            return .failure(.missingPairing)
        }
        let trimmedIP = deviceIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.parseIPv4InAddr(trimmedIP) != nil else {
            return .failure(.invalidIP)
        }

        #if targetEnvironment(simulator)
        simulatedCoordinate = coordinate
        activeSession = true
        lastDiagnosticDetail = nil
        return .success(())
        #else
        let box = handles
        return await withCheckedContinuation { continuation in
            ffiQueue.async {
                let result = box.setOnQueue(
                    coordinate: coordinate,
                    pairingPath: trimmedPath,
                    deviceIP: trimmedIP
                )
                continuation.resume(returning: result)
            }
        }
        #endif
    }

    func clear() async -> Result<Void, LocationBackendError> {
        #if targetEnvironment(simulator)
        simulatedCoordinate = nil
        activeSession = false
        return .success(())
        #else
        let box = handles
        return await withCheckedContinuation { continuation in
            ffiQueue.async {
                let result = box.clearOnQueue()
                continuation.resume(returning: result)
            }
        }
        #endif
    }

    func isSessionActive() async -> Bool {
        #if targetEnvironment(simulator)
        return activeSession
        #else
        let box = handles
        return await withCheckedContinuation { continuation in
            ffiQueue.async {
                continuation.resume(returning: box.hasActiveSimulation)
            }
        }
        #endif
    }

    func lastTunnelDiagnostics() async -> (route: String?, detail: String?) {
        #if targetEnvironment(simulator)
        return (lastTunnelRouteDescription, lastDiagnosticDetail)
        #else
        let box = handles
        return await withCheckedContinuation { continuation in
            ffiQueue.async {
                continuation.resume(returning: (box.lastGoodRouteDescription, box.lastDiagnostic))
            }
        }
        #endif
    }

    fileprivate static func parseIPv4InAddr(_ ip: String) -> in_addr? {
        var addr = in_addr()
        let inetResult = ip.withCString { inet_pton(AF_INET, $0, &addr) }
        return inetResult == 1 ? addr : nil
    }

    fileprivate static func makeSockAddr(target: in_addr, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = target
        return address
    }
}

#if !targetEnvironment(simulator)
/// Confines all raw `OpaquePointer` C FFI handles exclusively to `LocationEngine.ffiQueue`
/// so blocking TCP/TLS/RemoteXPC calls never touch the main thread or Swift's cooperative pool,
/// while guaranteeing strict FIFO ordering and zero pointer leaks on every error path.
private final class NativeHandleBox: @unchecked Sendable {
    private static let hostLabel = "WGPSLocation"

    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var remoteServer: OpaquePointer?
    private var locationSimulation: OpaquePointer?
    private var activePairingPath: String?
    private var activeDeviceIP: String?
    private var lastGoodRoute: TunnelRoute?

    private(set) var lastDiagnostic: String?

    var hasActiveSimulation: Bool {
        locationSimulation != nil
    }

    var lastGoodRouteDescription: String? {
        lastGoodRoute?.description
    }

    deinit {
        cleanup()
    }

    func setOnQueue(
        coordinate: GeoCoordinate,
        pairingPath: String,
        deviceIP: String
    ) -> Result<Void, LocationBackendError> {
        guard let targetAddr = LocationEngine.parseIPv4InAddr(deviceIP) else {
            return .failure(.invalidIP)
        }

        // Reuse the live `locationSimulation` handle when connection config is unchanged.
        if let sim = locationSimulation {
            if activePairingPath == pairingPath && activeDeviceIP == deviceIP {
                if let err = location_simulation_set(sim, coordinate.latitude, coordinate.longitude) {
                    let msg = Self.extractAndFreeError(err)
                    NSLog("[WGPS] Active location_simulation_set failed (%@); reconnecting", msg)
                    cleanup()
                    // Reconnect cleanly once below.
                } else {
                    lastDiagnostic = nil
                    return .success(())
                }
            } else {
                cleanup()
            }
        }

        // Ensure no partial state remains before creating a fresh tunnel + simulation session.
        cleanup()

        var pairingHandle: OpaquePointer?
        if let pairingError = pairingPath.withCString({ rp_pairing_file_read($0, &pairingHandle) }) {
            let msg = Self.extractAndFreeError(pairingError)
            if let pairingHandle {
                rp_pairing_file_free(pairingHandle)
            }
            lastDiagnostic = "pairing: \(msg)"
            return .failure(.detailed(.pairingRead, detail: msg))
        }
        guard let pairingHandle else {
            lastDiagnostic = "pairing: null handle"
            return .failure(.pairingRead)
        }
        defer { rp_pairing_file_free(pairingHandle) }

        switch openTunnel(to: targetAddr, pairing: pairingHandle, deviceIP: deviceIP) {
        case .success:
            break
        case .failure(let detail):
            cleanup()
            lastDiagnostic = detail
            return .failure(.detailed(.tunnelCreate, detail: detail))
        }

        guard let liveAdapter = adapter, let liveHandshake = handshake else {
            cleanup()
            return .failure(.tunnelCreate)
        }

        var newRemoteServer: OpaquePointer?
        if let remoteError = remote_server_connect_rsd(liveAdapter, liveHandshake, &newRemoteServer) {
            let msg = Self.extractAndFreeError(remoteError)
            if let newRemoteServer { remote_server_free(newRemoteServer) }
            cleanup()
            lastDiagnostic = "remote_server (\(lastGoodRoute?.description ?? "?")): \(msg)"
            return .failure(.detailed(.remoteServer, detail: msg))
        }
        guard let newRemoteServer else {
            cleanup()
            return .failure(.remoteServer)
        }
        self.remoteServer = newRemoteServer

        var newSimulation: OpaquePointer?
        if let simError = location_simulation_new(newRemoteServer, &newSimulation) {
            let msg = Self.extractAndFreeError(simError)
            if let newSimulation { location_simulation_free(newSimulation) }
            cleanup()
            lastDiagnostic = "location_simulation_new: \(msg)"
            return .failure(.detailed(.simulationCreate, detail: msg))
        }
        guard let newSimulation else {
            cleanup()
            return .failure(.simulationCreate)
        }
        // `location_simulation_new` takes ownership of `remoteServer` on success.
        self.remoteServer = nil
        self.locationSimulation = newSimulation

        if let setError = location_simulation_set(newSimulation, coordinate.latitude, coordinate.longitude) {
            let msg = Self.extractAndFreeError(setError)
            cleanup()
            lastDiagnostic = "location_simulation_set: \(msg)"
            return .failure(.detailed(.locationSet, detail: msg))
        }

        self.activePairingPath = pairingPath
        self.activeDeviceIP = deviceIP
        self.lastDiagnostic = nil
        return .success(())
    }

    func clearOnQueue() -> Result<Void, LocationBackendError> {
        // When no handle is active (e.g. tunnel already dropped), clean up and return `.success(())`
        // so Stop never traps the user in `.dropped`.
        guard let sim = locationSimulation else {
            cleanup()
            return .success(())
        }
        let err = location_simulation_clear(sim)
        cleanup()
        if let err {
            let msg = Self.extractAndFreeError(err)
            lastDiagnostic = "location_simulation_clear: \(msg)"
            return .failure(.detailed(.locationClear, detail: msg))
        }
        return .success(())
    }

    // MARK: - Dynamic Developer Tunnel Discovery (iOS 18–27+)

    private func openTunnel(
        to target: in_addr,
        pairing: OpaquePointer,
        deviceIP: String
    ) -> Result<Void, String> {
        var tried: Set<TunnelRoute> = []
        var failures: [String] = []

        func attempt(_ route: TunnelRoute) -> Bool {
            guard !tried.contains(route) else { return false }
            tried.insert(route)

            if let errorMessage = createTunnel(route, target: target, pairing: pairing) {
                failures.append("\(route.description) → \(errorMessage)")
                return false
            }
            lastGoodRoute = route
            NSLog("[WGPS] Developer tunnel connected via %@ (%@)", route.description, deviceIP)
            return true
        }

        // 1. Fast path: cached working route, then standard defaults (pairing:49152, rsd:58783).
        for route in TunnelRoutePlanner.fastRoutes(lastGood: lastGoodRoute) {
            if attempt(route) {
                return .success(())
            }
        }

        // 2. Dynamic path (iOS 27+): browse `_remotepairing._tcp` and `_remoted._tcp` in parallel
        //    to find the real ephemeral port `remotepairingd` / `remoted` bound on this iPhone.
        let discovery = RemotePairingDiscovery.discover(timeout: 2.2)
        let discoveredRoutes = TunnelRoutePlanner.fallbackRoutes(
            discoveredPairingPorts: discovery.pairingPorts,
            discoveredRSDPorts: discovery.rsdPorts,
            excluding: tried
        )

        for route in discoveredRoutes {
            if attempt(route) {
                return .success(())
            }
        }

        let pairingList = discovery.pairingPorts.map { "\($0.port)\($0.isLocalDevice ? "*" : "")" }.joined(separator: ",")
        let rsdList = discovery.rsdPorts.map { "\($0.port)\($0.isLocalDevice ? "*" : "")" }.joined(separator: ",")
        let discoverySummary = "discovered pairing:[\(pairingList)] rsd:[\(rsdList)]"
        let attemptsSummary = failures.prefix(6).joined(separator: " | ")
        let fullSummary = "IP \(deviceIP) (\(discoverySummary)): \(attemptsSummary)"
        NSLog("[WGPS] All tunnel routes failed: %@", fullSummary)
        return .failure(fullSummary)
    }

    /// Attempts to establish a single `TunnelRoute` and stores `adapter`/`handshake` on success.
    /// Returns `nil` on success, or an extracted diagnostic string on failure (with zero leaked handles).
    private func createTunnel(
        _ route: TunnelRoute,
        target: in_addr,
        pairing: OpaquePointer
    ) -> String? {
        var address = LocationEngine.makeSockAddr(target: target, port: route.port)
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)

        var newAdapter: OpaquePointer?
        var newHandshake: OpaquePointer?

        let ffiError: UnsafeMutablePointer<IdeviceFfiError>? = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                switch route {
                case .rppairing:
                    return tunnel_create_rppairing(
                        sockaddrPointer,
                        length,
                        Self.hostLabel,
                        pairing,
                        nil,
                        nil,
                        &newAdapter,
                        &newHandshake
                    )
                case .remotexpc:
                    return tunnel_create_remotexpc(
                        sockaddrPointer,
                        length,
                        Self.hostLabel,
                        pairing,
                        nil,
                        nil,
                        &newAdapter,
                        &newHandshake
                    )
                }
            }
        }

        if let ffiError {
            let msg = Self.extractAndFreeError(ffiError)
            if let newHandshake { rsd_handshake_free(newHandshake) }
            if let newAdapter { adapter_free(newAdapter) }
            return msg
        }

        guard let newAdapter, let newHandshake else {
            if let newHandshake { rsd_handshake_free(newHandshake) }
            if let newAdapter { adapter_free(newAdapter) }
            return "null tunnel handle"
        }

        self.adapter = newAdapter
        self.handshake = newHandshake
        return nil
    }

    private static func extractAndFreeError(_ error: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        let code = error.pointee.code
        let message: String
        if let cStr = error.pointee.message {
            let text = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
            message = text.isEmpty ? "code \(code)" : "\(text) (code \(code))"
        } else {
            message = "code \(code)"
        }
        idevice_error_free(error)
        return message
    }

    private func cleanup() {
        if let locationSimulation {
            location_simulation_free(locationSimulation)
            self.locationSimulation = nil
        }
        if let remoteServer {
            remote_server_free(remoteServer)
            self.remoteServer = nil
        }
        if let handshake {
            rsd_handshake_free(handshake)
            self.handshake = nil
        }
        if let adapter {
            adapter_free(adapter)
            self.adapter = nil
        }
        activePairingPath = nil
        activeDeviceIP = nil
    }
}

/// Discovers live dynamic ports advertised by `remotepairingd` (`_remotepairing._tcp`) and
/// `remoted` (`_remoted._tcp`) over local Bonjour in parallel.
///
/// On iOS 27+, `remotepairingd` does not reliably stay on port `49152`; resolving the
/// Bonjour services lets WGPS find the exact listening port automatically.
private enum RemotePairingDiscovery {
    struct Result: Sendable {
        let pairingPorts: [DiscoveredServicePort]
        let rsdPorts: [DiscoveredServicePort]
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private let localAddresses: Set<String>
        private var pairingEntries: [DiscoveredServicePort] = []
        private var rsdEntries: [DiscoveredServicePort] = []
        private var openConnections: [NWConnection] = []

        init(localAddresses: Set<String>) {
            self.localAddresses = localAddresses
        }

        func record(port: UInt16, host: NWEndpoint.Host?, isRSD: Bool) {
            guard port > 0 else { return }
            let isLocal = host.map { isLocalHost($0) } ?? false
            let entry = DiscoveredServicePort(port: port, isLocalDevice: isLocal)

            lock.lock()
            if isRSD {
                Self.upsert(entry, into: &rsdEntries)
            } else {
                Self.upsert(entry, into: &pairingEntries)
            }
            lock.unlock()
        }

        func track(_ connection: NWConnection) {
            lock.lock()
            openConnections.append(connection)
            lock.unlock()
        }

        func finish() -> Result {
            lock.lock()
            let pairing = pairingEntries
            let rsd = rsdEntries
            let toCancel = openConnections
            openConnections.removeAll()
            lock.unlock()

            toCancel.forEach { $0.cancel() }
            return Result(pairingPorts: pairing, rsdPorts: rsd)
        }

        private static func upsert(_ entry: DiscoveredServicePort, into list: inout [DiscoveredServicePort]) {
            if let existingIndex = list.firstIndex(where: { $0.port == entry.port }) {
                if entry.isLocalDevice && !list[existingIndex].isLocalDevice {
                    list[existingIndex] = entry
                }
            } else {
                list.append(entry)
            }
        }

        private func isLocalHost(_ host: NWEndpoint.Host) -> Bool {
            let raw: String
            switch host {
            case .ipv4(let v4):
                raw = "\(v4)"
            case .ipv6(let v6):
                raw = "\(v6)"
            case .name(let name, _):
                raw = name
            @unknown default:
                return false
            }
            let normalized = raw.split(separator: "%").first.map(String.init) ?? raw
            return normalized == "127.0.0.1"
                || normalized == "::1"
                || localAddresses.contains(normalized)
        }
    }

    private final class SeenEndpoints: @unchecked Sendable {
        var set: Set<NWEndpoint> = []
    }

    /// Runs `_remotepairing._tcp` and `_remoted._tcp` Bonjour browsers concurrently for up to
    /// `timeout` seconds. Must be called off the main thread (invoked on `LocationEngine.ffiQueue`).
    static func discover(timeout: TimeInterval = 2.2) -> Result {
        let queue = DispatchQueue(label: "com.wgps.location.discovery", qos: .userInitiated)
        let localAddresses = currentDeviceAddresses()
        let collector = Collector(localAddresses: localAddresses)

        let pairingBrowser = startBrowser(
            type: "_remotepairing._tcp",
            isRSD: false,
            queue: queue,
            collector: collector
        )
        let rsdBrowser = startBrowser(
            type: "_remoted._tcp",
            isRSD: true,
            queue: queue,
            collector: collector
        )

        let timer = DispatchSemaphore(value: 0)
        _ = timer.wait(timeout: .now() + max(0.5, timeout))

        pairingBrowser.cancel()
        rsdBrowser.cancel()
        let result = collector.finish()
        NSLog(
            "[WGPS] Bonjour discovery: _remotepairing._tcp=%@ _remoted._tcp=%@",
            result.pairingPorts.map { "\($0.port)" }.joined(separator: ","),
            result.rsdPorts.map { "\($0.port)" }.joined(separator: ",")
        )
        return result
    }

    private static func startBrowser(
        type: String,
        isRSD: Bool,
        queue: DispatchQueue,
        collector: Collector
    ) -> NWBrowser {
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: NWParameters())
        let seen = SeenEndpoints()

        browser.browseResultsChangedHandler = { results, _ in
            for item in results where !seen.set.contains(item.endpoint) {
                seen.set.insert(item.endpoint)
                let connection = NWConnection(to: item.endpoint, using: .tcp)

                let captureEndpoint: @Sendable (NWPath?) -> Bool = { path in
                    guard case .hostPort(let host, let port)? = path?.remoteEndpoint,
                          port.rawValue > 0 else {
                        return false
                    }
                    collector.record(port: port.rawValue, host: host, isRSD: isRSD)
                    return true
                }

                connection.pathUpdateHandler = { path in
                    if captureEndpoint(path) {
                        connection.cancel()
                    }
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        _ = captureEndpoint(connection.currentPath)
                        connection.cancel()
                    case .waiting, .failed:
                        _ = captureEndpoint(connection.currentPath)
                        connection.cancel()
                    default:
                        break
                    }
                }

                collector.track(connection)
                connection.start(queue: queue)
            }
        }
        browser.start(queue: queue)
        return browser
    }

    /// Collects all IPv4 and IPv6 addresses currently assigned to this iPhone's interfaces
    /// so local Bonjour services can be prioritized ahead of other devices on the LAN.
    private static func currentDeviceAddresses() -> Set<String> {
        var addresses: Set<String> = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return addresses }
        defer { freeifaddrs(ifaddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            if let sa = current.pointee.ifa_addr {
                let family = Int32(sa.pointee.sa_family)
                if family == AF_INET || family == AF_INET6 {
                    let saLen = socklen_t(family == AF_INET
                        ? MemoryLayout<sockaddr_in>.size
                        : MemoryLayout<sockaddr_in6>.size)
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        sa,
                        saLen,
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        let raw = String(cString: hostBuffer)
                        let normalized = raw.split(separator: "%").first.map(String.init) ?? raw
                        if !normalized.isEmpty {
                            addresses.insert(normalized)
                        }
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return addresses
    }
}
#endif
