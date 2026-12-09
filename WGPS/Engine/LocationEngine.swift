import Darwin
import Foundation
import WGPSCore
#if !targetEnvironment(simulator)
import idevice
#endif

/// Concurrency-safe async location simulation backend bridging `WGPSCore.LocationBackend`
/// to `libidevice_ffi.a` DVT location simulation on physical iOS devices, and to an
/// in-memory simulated backend on iOS Simulator (for simulator builds and `WGPSTests`).
actor LocationEngine: LocationBackend {
    static let shared = LocationEngine()

    #if targetEnvironment(simulator)
    private var activeSession: Bool = false
    private(set) var simulatedCoordinate: GeoCoordinate?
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
        guard Self.parseIPv4Address(trimmedIP) != nil else {
            return .failure(.invalidIP)
        }

        #if targetEnvironment(simulator)
        simulatedCoordinate = coordinate
        activeSession = true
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

    fileprivate static func parseIPv4Address(_ ip: String) -> sockaddr_in? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(49152).bigEndian
        let inetResult = ip.withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
        return inetResult == 1 ? address : nil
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

    var hasActiveSimulation: Bool {
        locationSimulation != nil
    }

    deinit {
        cleanup()
    }

    func setOnQueue(
        coordinate: GeoCoordinate,
        pairingPath: String,
        deviceIP: String
    ) -> Result<Void, LocationBackendError> {
        guard var address = LocationEngine.parseIPv4Address(deviceIP) else {
            return .failure(.invalidIP)
        }

        // Reuse the live `locationSimulation` handle when connection config is unchanged.
        if let sim = locationSimulation {
            if activePairingPath == pairingPath && activeDeviceIP == deviceIP {
                if let err = location_simulation_set(sim, coordinate.latitude, coordinate.longitude) {
                    idevice_error_free(err)
                    cleanup()
                    // Reconnect cleanly once below.
                } else {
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
            idevice_error_free(pairingError)
            if let pairingHandle {
                rp_pairing_file_free(pairingHandle)
            }
            return .failure(.pairingRead)
        }
        guard let pairingHandle else {
            return .failure(.pairingRead)
        }
        defer { rp_pairing_file_free(pairingHandle) }

        var newAdapter: OpaquePointer?
        var newHandshake: OpaquePointer?
        let providerError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing(
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.stride),
                    Self.hostLabel,
                    pairingHandle,
                    nil,
                    nil,
                    &newAdapter,
                    &newHandshake
                )
            }
        }
        if let providerError {
            idevice_error_free(providerError)
            if let newHandshake { rsd_handshake_free(newHandshake) }
            if let newAdapter { adapter_free(newAdapter) }
            return .failure(.tunnelCreate)
        }
        guard let newAdapter, let newHandshake else {
            if let newHandshake { rsd_handshake_free(newHandshake) }
            if let newAdapter { adapter_free(newAdapter) }
            return .failure(.tunnelCreate)
        }
        self.adapter = newAdapter
        self.handshake = newHandshake

        var newRemoteServer: OpaquePointer?
        if let remoteError = remote_server_connect_rsd(newAdapter, newHandshake, &newRemoteServer) {
            idevice_error_free(remoteError)
            if let newRemoteServer { remote_server_free(newRemoteServer) }
            cleanup()
            return .failure(.remoteServer)
        }
        guard let newRemoteServer else {
            cleanup()
            return .failure(.remoteServer)
        }
        self.remoteServer = newRemoteServer

        var newSimulation: OpaquePointer?
        if let simError = location_simulation_new(newRemoteServer, &newSimulation) {
            idevice_error_free(simError)
            if let newSimulation { location_simulation_free(newSimulation) }
            cleanup()
            return .failure(.simulationCreate)
        }
        guard let newSimulation else {
            cleanup()
            return .failure(.simulationCreate)
        }
        // `location_simulation_new` takes ownership of `remoteServer` on success.
        self.remoteServer = nil
        self.locationSimulation = newSimulation

        if let setError = location_simulation_set(newSimulation, coordinate.latitude, coordinate.longitude) {
            idevice_error_free(setError)
            cleanup()
            return .failure(.locationSet)
        }

        self.activePairingPath = pairingPath
        self.activeDeviceIP = deviceIP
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
            idevice_error_free(err)
            return .failure(.locationClear)
        }
        return .success(())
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
#endif
