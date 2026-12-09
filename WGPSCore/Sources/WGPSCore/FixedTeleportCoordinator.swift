import Foundation

/// Errors surfaced by a `LocationBackend` implementation or `FixedTeleportController`.
public enum LocationBackendError: Error, Equatable, Sendable, LocalizedError {
    case invalidIP
    case pairingRead
    case tunnelCreate
    case remoteServer
    case simulationCreate
    case locationSet
    case locationClear
    case notActive
    case missingPairing
    case invalidCoordinate
    case custom(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIP:
            return "Tunnel IP is invalid. Check Settings → Tunnel IP (usually 10.7.0.1)."
        case .pairingRead:
            return "Could not read the RPPairing file. Pair on this iPhone or import a valid RPPairing plist."
        case .tunnelCreate:
            return "Could not open the developer tunnel. Make sure LocalDevVPN is connected."
        case .remoteServer:
            return "Connected to the tunnel, but RemoteXPC handshake failed."
        case .simulationCreate:
            return "Could not open Apple's location simulation service."
        case .locationSet:
            return "Failed to apply simulated coordinates."
        case .locationClear:
            return "Failed to clear simulated location."
        case .notActive:
            return "No active simulation session."
        case .missingPairing:
            return "Pair this iPhone or import an RPPairing file before spoofing."
        case .invalidCoordinate:
            return "Coordinate is invalid or out of range."
        case .custom(let message):
            return message
        }
    }

    /// Attaches a concrete FFI / transport diagnostic detail to a base backend error while
    /// preserving the user-friendly primary error message.
    public static func detailed(
        _ base: LocationBackendError,
        detail: String?
    ) -> LocationBackendError {
        guard let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return base
        }
        return .custom("\(base.localizedDescription)\n\nDetail: \(trimmed)")
    }
}

/// Abstract async location simulation backend so `FixedTeleportController` is 100% testable without `idevice` FFI.
public protocol LocationBackend: Sendable {
    func set(
        coordinate: GeoCoordinate,
        pairingPath: String,
        deviceIP: String
    ) async -> Result<Void, LocationBackendError>

    func clear() async -> Result<Void, LocationBackendError>

    func isSessionActive() async -> Bool
}

/// Connection lifecycle state of fixed teleport and streaming location spoofing.
public enum SpoofConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case spoofing
    case reconnecting(attempt: Int)
    case dropped(reason: String)

    public var isSpoofingOrReconnecting: Bool {
        switch self {
        case .spoofing, .reconnecting:
            return true
        case .idle, .connecting, .dropped:
            return false
        }
    }

    public var isDropped: Bool {
        if case .dropped = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .idle:
            return "Real location"
        case .connecting:
            return "Connecting…"
        case .spoofing:
            return "Spoofing"
        case .reconnecting(let attempt):
            return attempt > 1 ? "Reconnecting (\(attempt))…" : "Reconnecting…"
        case .dropped:
            return "Interrupted"
        }
    }
}

/// Injectable async sleep closure used for deterministic retry-backoff tests.
public typealias AsyncSleep = @Sendable (TimeInterval) async throws -> Void

/// Pure-Swift concurrency-safe controller for fixed teleportation, seamless moves without real-GPS leaks,
/// monotonic epoch cancellation guards, always-clean stop recovery, and bounded keep-alive retries.
public actor FixedTeleportController {
    public struct Configuration: Equatable, Sendable {
        public var pairingPath: String
        public var deviceIP: String
        public var retryBackoffSeconds: [TimeInterval]

        public init(
            pairingPath: String,
            deviceIP: String = "10.7.0.1",
            retryBackoffSeconds: [TimeInterval] = [1.0, 2.0, 4.0]
        ) {
            self.pairingPath = pairingPath
            self.deviceIP = deviceIP
            self.retryBackoffSeconds = retryBackoffSeconds.map { $0.isFinite ? max(0.0, $0) : 0.0 }
        }
    }

    private let backend: any LocationBackend
    private let sleep: AsyncSleep

    public private(set) var configuration: Configuration
    public private(set) var state: SpoofConnectionState = .idle
    /// The user's anchor coordinate (never overwritten by stationary micro-drift).
    public private(set) var targetCoordinate: GeoCoordinate?
    /// The last coordinate confirmed by the backend (may include stationary drift during keep-alive).
    public private(set) var activeCoordinate: GeoCoordinate?
    /// Monotonically incremented whenever a new session begins or `stop()` is called.
    public private(set) var sessionEpoch: UInt64 = 0
    public private(set) var lastError: LocationBackendError?

    private var targetRevision: UInt64 = 0
    private var activeResendEpoch: UInt64?
    private var isBackendBusy = false
    private var backendWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        backend: any LocationBackend,
        configuration: Configuration,
        sleep: @escaping AsyncSleep = { seconds in
            let clamped = seconds.isFinite ? min(3_600.0, max(0.0, seconds)) : 0.0
            let nanos = UInt64(clamped * 1_000_000_000.0)
            try await Task.sleep(nanoseconds: nanos)
        }
    ) {
        self.backend = backend
        self.configuration = configuration
        self.sleep = sleep
    }

    public func updateConfiguration(_ configuration: Configuration) {
        self.configuration = configuration
    }

    /// Starts spoofing at `coordinate`, or moves seamlessly to `coordinate` when already spoofing.
    /// NEVER calls `backend.clear()` when moving between coordinates so real GPS is never leaked.
    @discardableResult
    public func teleport(
        to coordinate: GeoCoordinate,
        expectedEpoch: UInt64? = nil
    ) async -> Result<GeoCoordinate, LocationBackendError> {
        guard coordinate.isValid else {
            return .failure(.invalidCoordinate)
        }
        if let expectedEpoch, expectedEpoch != sessionEpoch {
            return .failure(.notActive)
        }
        guard !configuration.pairingPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = .missingPairing
            return .failure(.missingPairing)
        }

        // Only mint a fresh epoch for a new unpinned session (`expectedEpoch == nil`) out of `.idle` or `.dropped`.
        // When `expectedEpoch != nil` matches `sessionEpoch` (e.g. route stream recovering from a transient drop),
        // preserve `sessionEpoch` so subsequent route ticks keep working.
        if state == .idle || state.isDropped {
            if expectedEpoch == nil {
                sessionEpoch &+= 1
            }
            state = .connecting
        }

        targetRevision &+= 1
        targetCoordinate = coordinate
        let myEpoch = sessionEpoch
        let myRevision = targetRevision

        await acquireBackendLock()
        defer { releaseBackendLock() }

        // If `stop()` or a newer session arrived while waiting for the backend lock, abort before calling backend.
        if myEpoch != sessionEpoch {
            return .failure(.notActive)
        }
        // Coalesce superseded moves: let the newer `teleport(to:)` waiting behind us execute instead of sending stale coords.
        if myRevision != targetRevision {
            return .success(activeCoordinate ?? targetCoordinate ?? coordinate)
        }

        let cfg = configuration
        let result = await backend.set(
            coordinate: coordinate,
            pairingPath: cfg.pairingPath,
            deviceIP: cfg.deviceIP
        )

        // Guard against a concurrent `stop()` or new session while the backend call was in flight.
        if myEpoch != sessionEpoch {
            return .failure(.notActive)
        }

        // Guard against a newer `teleport(to:)` queued while `backend.set` was running; it will run next in FIFO order.
        if myRevision != targetRevision {
            if case .success = result {
                activeCoordinate = coordinate
            }
            return result.map { coordinate }
        }

        switch result {
        case .success:
            activeCoordinate = coordinate
            state = .spoofing
            lastError = nil
            return .success(coordinate)

        case .failure(let error):
            lastError = error
            if activeCoordinate != nil {
                state = .dropped(reason: error.localizedDescription)
            } else {
                state = .idle
                targetCoordinate = nil
            }
            return .failure(error)
        }
    }

    /// Streams a route/joystick coordinate while strictly enforcing `expectedEpoch` so stale cancelled
    /// route ticks can never re-spoof after `stop()`.
    @discardableResult
    public func streamCoordinate(
        _ coordinate: GeoCoordinate,
        expectedEpoch: UInt64
    ) async -> Result<GeoCoordinate, LocationBackendError> {
        await teleport(to: coordinate, expectedEpoch: expectedEpoch)
    }

    /// Stops spoofing and ALWAYS resets local state cleanly to `.idle`, even when the backend
    /// already dropped or returns `.notActive` / `.locationClear` (prevents trapped-Stop state).
    @discardableResult
    public func stop() async -> Result<Void, LocationBackendError> {
        sessionEpoch &+= 1
        targetRevision &+= 1
        activeResendEpoch = nil
        targetCoordinate = nil
        activeCoordinate = nil
        state = .idle
        lastError = nil

        let stopEpoch = sessionEpoch

        await acquireBackendLock()
        defer { releaseBackendLock() }

        // If a brand-new `teleport(to:)` started after `stop()`, skip clearing so we never wipe out the new spoof.
        guard sessionEpoch == stopEpoch else {
            return .success(())
        }

        guard await backend.isSessionActive() else {
            return .success(())
        }

        guard sessionEpoch == stopEpoch else {
            return .success(())
        }

        let clearResult = await backend.clear()

        // Maintain `.idle` invariants if no new teleport started during `clear()`.
        if sessionEpoch == stopEpoch {
            state = .idle
            targetCoordinate = nil
            activeCoordinate = nil
        }

        switch clearResult {
        case .success:
            return .success(())
        case .failure(.notActive):
            // Already inactive on backend — treat as clean stop.
            return .success(())
        case .failure(let error):
            // State is guaranteed `.idle` regardless so the user is never trapped.
            return .failure(error)
        }
    }

    /// Re-sends the active spoofed coordinate (or an optional micro-drifted `overrideCoordinate` around it).
    /// On failure, performs bounded exponential backoff (`configuration.retryBackoffSeconds`, default `1s, 2s, 4s`),
    /// transitioning `.reconnecting(attempt:)` → `.spoofing` on recovery or `.dropped(reason:)` on exhaustion.
    /// NEVER calls `backend.clear()` during keep-alive retries.
    @discardableResult
    public func keepAliveResend(
        overrideCoordinate: GeoCoordinate? = nil
    ) async -> Result<GeoCoordinate, LocationBackendError> {
        guard state != .idle && state != .connecting else {
            return .failure(.notActive)
        }
        guard let anchor = targetCoordinate ?? activeCoordinate else {
            return .failure(.notActive)
        }

        let initialCoord: GeoCoordinate
        if let overrideCoordinate {
            guard overrideCoordinate.isValid else {
                return .failure(.invalidCoordinate)
            }
            initialCoord = overrideCoordinate
        } else {
            initialCoord = anchor
        }

        guard !configuration.pairingPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = .missingPairing
            state = .dropped(reason: LocationBackendError.missingPairing.localizedDescription)
            return .failure(.missingPairing)
        }

        let myEpoch = sessionEpoch
        let myRevision = targetRevision

        // Prevent duplicate concurrent keep-alive retry loops for the same epoch.
        if activeResendEpoch == myEpoch {
            return .success(activeCoordinate ?? initialCoord)
        }
        activeResendEpoch = myEpoch
        defer {
            if activeResendEpoch == myEpoch {
                activeResendEpoch = nil
            }
        }

        // Initial immediate keep-alive attempt (serialized with backend operations).
        let firstOutcome = await sendSerializedKeepAlive(
            coordinate: initialCoord,
            expectedEpoch: myEpoch,
            expectedRevision: myRevision
        )
        var lastFailure: LocationBackendError
        switch firstOutcome {
        case .succeeded(let sent):
            return .success(sent)
        case .superseded:
            return .success(activeCoordinate ?? targetCoordinate ?? initialCoord)
        case .aborted:
            return .failure(.notActive)
        case .failed(let error):
            lastFailure = error
        }

        // Bounded exponential backoff retry loop (e.g. 1s, 2s, 4s).
        // Note: backend lock is NOT held while sleeping so `stop()` and `teleport()` execute immediately.
        let backoffs = configuration.retryBackoffSeconds
        for (index, delay) in backoffs.enumerated() {
            let attempt = index + 1
            state = .reconnecting(attempt: attempt)
            lastError = lastFailure

            do {
                try await sleep(delay)
            } catch {
                // Task cancellation (e.g. switching to a route or stopping keep-alive timer) must NOT falsely drop the session.
                if error is CancellationError || Task.isCancelled {
                    return .failure(.notActive)
                }
                if myEpoch == sessionEpoch && myRevision == targetRevision {
                    lastError = lastFailure
                    state = .dropped(reason: lastFailure.localizedDescription)
                }
                return .failure(.notActive)
            }

            guard myEpoch == sessionEpoch, !Task.isCancelled else {
                return .failure(.notActive)
            }
            if myRevision != targetRevision {
                return .success(activeCoordinate ?? targetCoordinate ?? initialCoord)
            }

            let retryCoord = overrideCoordinate ?? targetCoordinate ?? activeCoordinate ?? initialCoord
            let retryOutcome = await sendSerializedKeepAlive(
                coordinate: retryCoord,
                expectedEpoch: myEpoch,
                expectedRevision: myRevision
            )
            switch retryOutcome {
            case .succeeded(let sent):
                return .success(sent)
            case .superseded:
                return .success(activeCoordinate ?? targetCoordinate ?? retryCoord)
            case .aborted:
                return .failure(.notActive)
            case .failed(let error):
                lastFailure = error
            }
        }

        // Exhausted all retries without recovery.
        guard myEpoch == sessionEpoch else {
            return .failure(.notActive)
        }
        if myRevision != targetRevision {
            return .success(activeCoordinate ?? targetCoordinate ?? initialCoord)
        }
        lastError = lastFailure
        state = .dropped(reason: lastFailure.localizedDescription)
        return .failure(lastFailure)
    }

    // MARK: - Serialized Backend Helpers

    private enum KeepAliveAttemptOutcome {
        case succeeded(GeoCoordinate)
        case superseded
        case aborted
        case failed(LocationBackendError)
    }

    private func sendSerializedKeepAlive(
        coordinate: GeoCoordinate,
        expectedEpoch: UInt64,
        expectedRevision: UInt64
    ) async -> KeepAliveAttemptOutcome {
        await acquireBackendLock()
        defer { releaseBackendLock() }

        guard expectedEpoch == sessionEpoch, !Task.isCancelled else {
            return .aborted
        }
        if expectedRevision != targetRevision {
            return .superseded
        }

        let cfg = configuration
        let result = await backend.set(
            coordinate: coordinate,
            pairingPath: cfg.pairingPath,
            deviceIP: cfg.deviceIP
        )

        guard expectedEpoch == sessionEpoch, !Task.isCancelled else {
            return .aborted
        }
        if expectedRevision != targetRevision {
            return .superseded
        }

        switch result {
        case .success:
            activeCoordinate = coordinate
            state = .spoofing
            lastError = nil
            return .succeeded(coordinate)
        case .failure(let error):
            return .failed(error)
        }
    }

    private func acquireBackendLock() async {
        if !isBackendBusy {
            isBackendBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            backendWaiters.append(continuation)
        }
    }

    private func releaseBackendLock() {
        if !backendWaiters.isEmpty {
            let next = backendWaiters.removeFirst()
            next.resume()
        } else {
            isBackendBusy = false
        }
    }
}
