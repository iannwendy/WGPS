import Foundation
import Testing
@testable import WGPSCore

// MARK: - Deterministic Mock Backend

private actor MockLocationBackend: LocationBackend {
    enum RecordedCall: Equatable, Sendable {
        case set(GeoCoordinate, pairingPath: String, deviceIP: String)
        case clear
    }

    private(set) var calls: [RecordedCall] = []
    private(set) var active: Bool = false

    private var queuedSetResults: [Result<Void, LocationBackendError>] = []
    private var defaultSetResult: Result<Void, LocationBackendError> = .success(())
    private var clearResult: Result<Void, LocationBackendError> = .success(())

    // Suspension gate for testing concurrent in-flight races against `stop()`
    private var pauseNextSet: Bool = false
    private var setEnteredContinuation: CheckedContinuation<Void, Never>?
    private var setReleaseContinuation: CheckedContinuation<Void, Never>?

    func enqueueSetResults(_ results: [Result<Void, LocationBackendError>]) {
        queuedSetResults.append(contentsOf: results)
    }

    func setDefaultSetResult(_ result: Result<Void, LocationBackendError>) {
        defaultSetResult = result
    }

    func setClearResult(_ result: Result<Void, LocationBackendError>) {
        clearResult = result
    }

    func forceSessionActive(_ isActive: Bool) {
        active = isActive
    }

    func armPauseOnNextSet() {
        pauseNextSet = true
    }

    func waitUntilPausedSetEntered() async {
        if setReleaseContinuation != nil {
            return
        }
        await withCheckedContinuation { continuation in
            setEnteredContinuation = continuation
        }
    }

    func releasePausedSet() {
        if let release = setReleaseContinuation {
            setReleaseContinuation = nil
            release.resume()
        }
    }

    var setCallCount: Int {
        calls.reduce(into: 0) { count, call in
            if case .set = call { count += 1 }
        }
    }

    var clearCallCount: Int {
        calls.reduce(into: 0) { count, call in
            if case .clear = call { count += 1 }
        }
    }

    func set(
        coordinate: GeoCoordinate,
        pairingPath: String,
        deviceIP: String
    ) async -> Result<Void, LocationBackendError> {
        calls.append(.set(coordinate, pairingPath: pairingPath, deviceIP: deviceIP))

        if pauseNextSet {
            pauseNextSet = false
            await withCheckedContinuation { (release: CheckedContinuation<Void, Never>) in
                setReleaseContinuation = release
                if let entered = setEnteredContinuation {
                    setEnteredContinuation = nil
                    entered.resume()
                }
            }
        }

        let result = queuedSetResults.isEmpty ? defaultSetResult : queuedSetResults.removeFirst()
        if case .success = result {
            active = true
        }
        return result
    }

    func clear() async -> Result<Void, LocationBackendError> {
        calls.append(.clear)
        switch clearResult {
        case .success, .failure(.notActive):
            active = false
        case .failure:
            break
        }
        return clearResult
    }

    func isSessionActive() async -> Bool {
        active
    }
}

private actor BackoffRecorder {
    private(set) var delays: [TimeInterval] = []
    private(set) var observedStates: [SpoofConnectionState] = []

    func record(delay: TimeInterval, state: SpoofConnectionState) {
        delays.append(delay)
        observedStates.append(state)
    }
}

// MARK: - Test Suite

@Suite("FixedTeleportController")
struct FixedTeleportControllerTests {
    private static let paris = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)
    private static let tokyo = GeoCoordinate(latitude: 35.65858, longitude: 139.74543)
    private static let sf = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
    private static let config = FixedTeleportController.Configuration(
        pairingPath: "/tmp/test.rppairing",
        deviceIP: "10.7.0.1",
        retryBackoffSeconds: [1.0, 2.0, 4.0]
    )

    @Test("Initial teleport sets coordinate and transitions cleanly to .spoofing")
    func initialTeleport() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        let result = await controller.teleport(to: Self.paris)
        #expect(result == .success(Self.paris))
        #expect(await controller.state == .spoofing)
        #expect(await controller.activeCoordinate == Self.paris)
        #expect(await controller.targetCoordinate == Self.paris)
        #expect(await controller.sessionEpoch == 1)
        #expect(await controller.lastError == nil)

        #expect(await backend.setCallCount == 1)
        #expect(await backend.clearCallCount == 0)
    }

    @Test("Move-while-spoofing calls set() directly and NEVER calls clear() (zero real-GPS leak)")
    func moveWhileSpoofingNeverCallsClear() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))
        let initialEpoch = await controller.sessionEpoch

        #expect(await controller.teleport(to: Self.tokyo) == .success(Self.tokyo))
        #expect(await controller.teleport(to: Self.sf) == .success(Self.sf))

        #expect(await controller.state == .spoofing)
        #expect(await controller.activeCoordinate == Self.sf)
        #expect(await controller.targetCoordinate == Self.sf)
        // Moving while spoofing preserves the active session epoch
        #expect(await controller.sessionEpoch == initialEpoch)

        let calls = await backend.calls
        #expect(calls == [
            .set(Self.paris, pairingPath: Self.config.pairingPath, deviceIP: Self.config.deviceIP),
            .set(Self.tokyo, pairingPath: Self.config.pairingPath, deviceIP: Self.config.deviceIP),
            .set(Self.sf, pairingPath: Self.config.pairingPath, deviceIP: Self.config.deviceIP),
        ])
        #expect(await backend.clearCallCount == 0)
    }

    @Test("stop() always resets to .idle even when already dropped or backend returns .notActive/.locationClear")
    func stopAlwaysResetsToIdle() async {
        // Case A: Backend session already inactive (dropped externally)
        let droppedBackend = MockLocationBackend()
        let controllerA = FixedTeleportController(backend: droppedBackend, configuration: Self.config)
        #expect(await controllerA.teleport(to: Self.paris) == .success(Self.paris))
        await droppedBackend.forceSessionActive(false)

        let stopA = await controllerA.stop()
        #expect(Self.isSuccess(stopA))
        #expect(await controllerA.state == .idle)
        #expect(await controllerA.activeCoordinate == nil)
        #expect(await controllerA.targetCoordinate == nil)
        #expect(await droppedBackend.clearCallCount == 0)

        // Case B: Backend reports active, but clear() returns .failure(.notActive)
        let notActiveBackend = MockLocationBackend()
        await notActiveBackend.setClearResult(.failure(.notActive))
        let controllerB = FixedTeleportController(backend: notActiveBackend, configuration: Self.config)
        #expect(await controllerB.teleport(to: Self.paris) == .success(Self.paris))

        let stopB = await controllerB.stop()
        #expect(Self.isSuccess(stopB))
        #expect(await controllerB.state == .idle)
        #expect(await controllerB.activeCoordinate == nil)
        #expect(await notActiveBackend.clearCallCount == 1)

        // Case C: Backend clear() fails with .locationClear — controller STILL escapes to .idle cleanly
        let failingClearBackend = MockLocationBackend()
        await failingClearBackend.setClearResult(.failure(.locationClear))
        let controllerC = FixedTeleportController(backend: failingClearBackend, configuration: Self.config)
        #expect(await controllerC.teleport(to: Self.paris) == .success(Self.paris))

        let stopC = await controllerC.stop()
        #expect(Self.failureError(stopC) == .locationClear)
        #expect(await controllerC.state == .idle)
        #expect(await controllerC.activeCoordinate == nil)
        #expect(await controllerC.targetCoordinate == nil)
    }

    @Test("Stale expectedEpoch after stop() is ignored synchronously AND during concurrent in-flight calls")
    func staleEpochCancellationGuard() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))
        let activeEpoch = await controller.sessionEpoch

        // 1. Concurrent in-flight streamCoordinate that finishes AFTER stop()
        await backend.armPauseOnNextSet()
        let inFlightTask = Task {
            await controller.streamCoordinate(Self.tokyo, expectedEpoch: activeEpoch)
        }

        await backend.waitUntilPausedSetEntered()
        // User taps Stop while streamCoordinate holds the backend lock:
        // stop() immediately invalidates epoch & resets state to .idle, then serializes clear() after set() finishes.
        let stopTask = Task {
            await controller.stop()
        }
        while await controller.sessionEpoch == activeEpoch {
            await Task.yield()
        }
        #expect(await controller.state == .idle)

        // Release the stale in-flight set() -> returns .success(()), then stop() acquires lock and clears cleanly.
        await backend.releasePausedSet()
        let staleInFlightResult = await inFlightTask.value
        let stopResult = await stopTask.value

        #expect(staleInFlightResult == .failure(.notActive))
        #expect(Self.isSuccess(stopResult))
        #expect(await controller.state == .idle)
        #expect(await controller.activeCoordinate == nil)
        #expect(await backend.isSessionActive() == false)

        // 2. Subsequent synchronous calls using the old epoch are rejected immediately without touching backend
        let setsBefore = await backend.setCallCount
        let staleStream = await controller.streamCoordinate(Self.sf, expectedEpoch: activeEpoch)
        let staleTeleport = await controller.teleport(to: Self.sf, expectedEpoch: activeEpoch)
        #expect(staleStream == .failure(.notActive))
        #expect(staleTeleport == .failure(.notActive))
        #expect(await backend.setCallCount == setsBefore)
        #expect(await controller.state == .idle)
        #expect(await controller.activeCoordinate == nil)
    }

    @Test("Keep-alive resend retries with exponential backoff and recovers to .spoofing without calling clear()")
    func keepAliveBackoffRecovery() async {
        let backend = MockLocationBackend()
        let recorder = BackoffRecorder()
        let controllerBox = ControllerRef()

        let controller = FixedTeleportController(
            backend: backend,
            configuration: Self.config,
            sleep: { delay in
                let currentState = await controllerBox.readState()
                await recorder.record(delay: delay, state: currentState)
            }
        )
        await controllerBox.set(controller)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))

        // Initial keep-alive fails, retry 1 fails, retry 2 succeeds
        await backend.enqueueSetResults([
            .failure(.tunnelCreate),
            .failure(.remoteServer),
            .success(()),
        ])

        let drifted = Self.paris.offsetMeters(east: 0.8, north: -0.5)
        let resendResult = await controller.keepAliveResend(overrideCoordinate: drifted)

        #expect(resendResult == .success(drifted))
        #expect(await controller.state == .spoofing)
        #expect(await controller.lastError == nil)
        // Target anchor remains un-drifted; active coordinate reflects latest confirmed send
        #expect(await controller.targetCoordinate == Self.paris)
        #expect(await controller.activeCoordinate == drifted)

        #expect(await recorder.delays == [1.0, 2.0])
        #expect(await recorder.observedStates == [.reconnecting(attempt: 1), .reconnecting(attempt: 2)])
        #expect(await backend.clearCallCount == 0)
    }

    @Test("Keep-alive resend exhausts backoff retries and transitions cleanly to .dropped(reason:)")
    func keepAliveBackoffExhaustion() async {
        let backend = MockLocationBackend()
        let recorder = BackoffRecorder()
        let controllerBox = ControllerRef()

        let controller = FixedTeleportController(
            backend: backend,
            configuration: Self.config,
            sleep: { delay in
                let currentState = await controllerBox.readState()
                await recorder.record(delay: delay, state: currentState)
            }
        )
        await controllerBox.set(controller)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))

        // Initial attempt + all 3 backoff retries fail
        await backend.setDefaultSetResult(.failure(.tunnelCreate))

        let resendResult = await controller.keepAliveResend()
        #expect(resendResult == .failure(.tunnelCreate))

        let finalState = await controller.state
        #expect(finalState.isDropped)
        #expect(await controller.lastError == .tunnelCreate)
        #expect(await recorder.delays == [1.0, 2.0, 4.0])
        #expect(await recorder.observedStates == [
            .reconnecting(attempt: 1),
            .reconnecting(attempt: 2),
            .reconnecting(attempt: 3),
        ])
        #expect(await backend.clearCallCount == 0)
    }

    @Test("Rejects invalid coordinates and missing pairing without calling backend")
    func rejectsInvalidCoordinatesAndMissingPairing() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        let outOfRange = await controller.teleport(to: GeoCoordinate(latitude: 999.0, longitude: 999.0))
        #expect(outOfRange == .failure(.invalidCoordinate))

        let nanCoord = await controller.teleport(to: GeoCoordinate(latitude: .nan, longitude: 0.0))
        #expect(nanCoord == .failure(.invalidCoordinate))

        #expect(await controller.state == .idle)
        #expect(await backend.setCallCount == 0)

        let noPairing = FixedTeleportController(
            backend: backend,
            configuration: .init(pairingPath: "   ", deviceIP: "10.7.0.1")
        )
        let missingResult = await noPairing.teleport(to: Self.paris)
        #expect(missingResult == .failure(.missingPairing))
        #expect(await noPairing.lastError == .missingPairing)
        #expect(await backend.setCallCount == 0)
    }

    // MARK: - Regression Tests for #22 Concurrency & Recovery Fixes

    @Test("Regression #22.1: Concurrent stop() + new teleport(to:) never leaks real GPS or drops newer target")
    func regressionStopFollowedByTeleportDoesNotClearNewSpoof() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))

        // Pause an in-flight move so both stop() and a fresh teleport(to: sf) queue up while busy.
        await backend.armPauseOnNextSet()
        let movingTask = Task {
            await controller.teleport(to: Self.tokyo)
        }
        await backend.waitUntilPausedSetEntered()

        let stopTask = Task {
            await controller.stop()
        }
        while await controller.state != .idle {
            await Task.yield()
        }

        let newTeleportTask = Task {
            await controller.teleport(to: Self.sf)
        }
        while await controller.targetCoordinate != Self.sf {
            await Task.yield()
        }

        await backend.releasePausedSet()
        _ = await movingTask.value
        let stopResult = await stopTask.value
        let newTeleportResult = await newTeleportTask.value

        #expect(Self.isSuccess(stopResult))
        #expect(newTeleportResult == .success(Self.sf))
        #expect(await controller.state == .spoofing)
        #expect(await controller.activeCoordinate == Self.sf)
        #expect(await controller.targetCoordinate == Self.sf)
        #expect(await backend.isSessionActive() == true)
        #expect(await backend.clearCallCount == 0)
    }

    @Test("Regression #22.2: streamCoordinate preserves sessionEpoch after transient failure so route recovers")
    func regressionStreamCoordinatePreservesEpochAfterTransientFailure() async {
        let backend = MockLocationBackend()
        let controller = FixedTeleportController(backend: backend, configuration: Self.config)

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))
        let epoch = await controller.sessionEpoch

        // One transient backend failure drops state, then subsequent tick succeeds on the same epoch.
        await backend.enqueueSetResults([
            .failure(.locationSet),
            .success(()),
            .success(()),
        ])

        let failedTick = await controller.streamCoordinate(Self.tokyo, expectedEpoch: epoch)
        #expect(failedTick == .failure(.locationSet))
        #expect(await controller.state.isDropped)
        #expect(await controller.sessionEpoch == epoch)

        let recoveredTick = await controller.streamCoordinate(Self.sf, expectedEpoch: epoch)
        #expect(recoveredTick == .success(Self.sf))
        #expect(await controller.state == .spoofing)
        #expect(await controller.sessionEpoch == epoch)
        #expect(await controller.activeCoordinate == Self.sf)
    }

    @Test("Regression #22.3: Cancelling keepAliveResend during backoff sleep does NOT falsely mark session .dropped")
    func regressionKeepAliveCancelDoesNotDropSession() async {
        let backend = MockLocationBackend()
        let sleepEntered = AsyncSignal()

        let controller = FixedTeleportController(
            backend: backend,
            configuration: Self.config,
            sleep: { _ in
                await sleepEntered.signal()
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
        )

        #expect(await controller.teleport(to: Self.paris) == .success(Self.paris))
        await backend.enqueueSetResults([.failure(.tunnelCreate)])

        let resendTask = Task {
            await controller.keepAliveResend()
        }
        await sleepEntered.wait()
        #expect(await controller.state == .reconnecting(attempt: 1))

        resendTask.cancel()
        let result = await resendTask.value
        #expect(result == .failure(.notActive))
        #expect(!(await controller.state.isDropped))
    }

    // MARK: - Result<Void, LocationBackendError> Helpers

    private static func isSuccess(_ result: Result<Void, LocationBackendError>) -> Bool {
        if case .success = result { return true }
        return false
    }

    private static func failureError(_ result: Result<Void, LocationBackendError>) -> LocationBackendError? {
        if case .failure(let error) = result { return error }
        return nil
    }
}

/// Helper actor allowing the injectable `AsyncSleep` closure to observe controller state safely under Swift 6 concurrency.
private actor ControllerRef {
    private var controller: FixedTeleportController?

    func set(_ controller: FixedTeleportController) {
        self.controller = controller
    }

    func readState() async -> SpoofConnectionState {
        guard let controller else { return .idle }
        return await controller.state
    }
}

private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
