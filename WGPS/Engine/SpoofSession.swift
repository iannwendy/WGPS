import Combine
import CoreLocation
import Foundation
import UIKit
import UserNotifications
import WGPSCore

@MainActor
final class SpoofSession: ObservableObject {
    // MARK: - Persistence Keys

    static let realismConfigKey = "wgps.realismConfig"
    static let keepAliveAudioKey = "wgps.keepAliveAudio"

    // MARK: - Published State

    @Published var connectionState: SpoofConnectionState = .idle
    @Published var simulated: CLLocationCoordinate2D?
    @Published var simulatedHeading: Double = 0
    @Published var lastRealCoordinate: CLLocationCoordinate2D?
    @Published var travelMode: TravelMode = .drive
    @Published var realism: RealismConfig {
        didSet {
            guard !isApplyingInternalRealismUpdate else { return }
            let sanitized = realism.sanitized()
            if sanitized != realism {
                isApplyingInternalRealismUpdate = true
                realism = sanitized
                isApplyingInternalRealismUpdate = false
            }
            if sanitized.trafficStopsEnabled != oldValue.trafficStopsEnabled {
                userCustomizedTrafficStops = true
            }
            Self.saveRealismConfig(sanitized)
            if var engine = physicsEngine {
                engine.updateRealism(sanitized)
                physicsEngine = engine
                routeSnapshot = engine.currentSnapshot
            }
        }
    }
    @Published var speedOverrideMPS: Double? = nil
    @Published var keepAliveAudioEnabled: Bool {
        didSet {
            UserDefaults.standard.set(keepAliveAudioEnabled, forKey: Self.keepAliveAudioKey)
            if isSpoofing || activeRoute != nil || isJoystickActive {
                if keepAliveAudioEnabled {
                    silentAudioKeepAlive.start()
                } else {
                    silentAudioKeepAlive.stop()
                }
            }
        }
    }
    @Published var activeRoute: SimulatedRoute?
    @Published var routeSnapshot: RouteSnapshot?
    @Published var activeNavigation: ActiveNavigationProgress? = nil
    @Published var routeDestinationName: String? = nil
    @Published var isJoystickActive: Bool = false
    @Published var isVPNConnected: Bool = false
    @Published var lastErrorMessage: String?
    @Published var favorites: [SavedPlace] = []
    @Published var recents: [SavedPlace] = []
    @Published var savedRoutes: [SavedRoute] = []

    /// Compatibility bridge for legacy callers referencing `lastError`.
    var lastError: String? {
        get { lastErrorMessage }
        set { lastErrorMessage = newValue }
    }

    // MARK: - Computed Helpers

    var isSpoofing: Bool {
        connectionState.isSpoofingOrReconnecting && simulated != nil
    }

    var isRouteActive: Bool {
        activeRoute != nil && routeSnapshot != nil
    }

    var isRoutePaused: Bool {
        routeSnapshot?.phase == .paused
    }

    var isRouteArrived: Bool {
        routeSnapshot?.phase == .arrived
    }

    var effectiveAnchorCoordinate: CLLocationCoordinate2D? {
        simulated ?? lastRealCoordinate
    }

    // MARK: - Internals

    private static let physicsTickNanoseconds: UInt64 = 250_000_000        // 4 Hz (0.25s)
    private static let streamMinIntervalSeconds: TimeInterval = 0.5        // 2 Hz (0.5s) DVT throttle
    private static let stationaryKeepAliveNanoseconds: UInt64 = 8_000_000_000 // 8s hold resend
    private static let maxRecentsCount = 25
    private static let maxSavedRoutesCount = 50
    private static let favoriteMatchRadiusMeters: Double = 15.0

    private let controller: FixedTeleportController
    private let backgroundKeepAlive = BackgroundKeepAlive()
    private let silentAudioKeepAlive = SilentAudioKeepAlive()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var foregroundObserver: NSObjectProtocol?

    private var sessionEpoch: UInt64 = 0
    private var currentPairingPath: String = ""
    private var didDropNotifyForCurrentSession: Bool = false
    private var isApplyingInternalRealismUpdate: Bool = false
    private var userCustomizedTrafficStops: Bool = false
    private var isClearingBackend: Bool = false

    private var activeActionTask: Task<Void, Never>?
    private var routeTask: Task<Void, Never>?
    private var joystickTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var streamFlushTask: Task<Void, Never>?

    private var pendingStreamCoord: GeoCoordinate?
    private var lastStreamDispatchUptime: TimeInterval = 0

    private var physicsEngine: RoutePhysicsEngine?
    private var stationaryDrift = GPSMicroDrift()

    private var joystickDX: Double = 0
    private var joystickDY: Double = 0

    // MARK: - Initialization

    convenience init() {
        self.init(backend: LocationEngine.shared)
    }

    init(backend: any LocationBackend) {
        let initialMode: TravelMode = .drive
        let loadedRealism = Self.loadRealismConfig(defaultMode: initialMode)
        let loadedAudioKeepAlive = UserDefaults.standard.object(forKey: Self.keepAliveAudioKey) as? Bool ?? true

        self.controller = FixedTeleportController(
            backend: backend,
            configuration: FixedTeleportController.Configuration(
                pairingPath: "",
                deviceIP: TunnelConfig.targetIP
            )
        )
        self.travelMode = initialMode
        self.realism = loadedRealism
        self.keepAliveAudioEnabled = loadedAudioKeepAlive
        self.userCustomizedTrafficStops = (loadedRealism.trafficStopsEnabled != initialMode.defaultTrafficStopsEnabled)
        self.favorites = SavedPlace.load(key: SavedPlace.favoritesKey)
        self.recents = SavedPlace.load(key: SavedPlace.recentsKey)
        self.savedRoutes = SavedRoute.load(key: SavedRoute.storageKey)
        self.isVPNConnected = LocalDevVPN.isConnected

        backgroundKeepAlive.onLocationUpdate = { [weak self] coordinate in
            guard let self else { return }
            // Never allow spoofed or in-flight clearing fixes from `locationd` to overwrite `lastRealCoordinate`.
            if self.connectionState == .idle && self.simulated == nil && !self.isClearingBackend {
                self.lastRealCoordinate = coordinate
            }
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshVPNStatus()
            }
        }
    }

    deinit {
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Location Updates & Diagnostics

    /// Starts passive CoreLocation updates while idle so the map can show and anchor on the user's real fix.
    func startLocationUpdates() {
        backgroundKeepAlive.start()
        refreshVPNStatus()
    }

    func refreshVPNStatus() {
        isVPNConnected = LocalDevVPN.isConnected
    }

    func dismissError() {
        lastErrorMessage = nil
    }

    // MARK: - Fixed Teleportation

    /// Teleports (or moves seamlessly while already spoofing) to `coordinate` WITHOUT calling `clear()`,
    /// cancels any active route/joystick, logs to `recents` only (never `favorites`), and starts 8s keep-alive.
    func teleport(to coordinate: CLLocationCoordinate2D, name: String? = nil, pairingPath: String) {
        let targetGeo = coordinate.geoCoordinate
        guard targetGeo.isValid else {
            lastErrorMessage = LocationBackendError.invalidCoordinate.localizedMessage
            return
        }
        let trimmedPairing = pairingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPairing.isEmpty else {
            lastErrorMessage = LocationBackendError.missingPairing.localizedMessage
            return
        }

        cancelMotionAndKeepAliveTasks()
        activeRoute = nil
        routeSnapshot = nil
        activeNavigation = nil
        routeDestinationName = nil
        physicsEngine = nil
        isJoystickActive = false
        joystickDX = 0
        joystickDY = 0
        stationaryDrift.reset()

        currentPairingPath = trimmedPairing
        lastErrorMessage = nil
        didDropNotifyForCurrentSession = false
        isClearingBackend = false

        sessionEpoch &+= 1
        let myEpoch = sessionEpoch

        if connectionState == .idle || connectionState.isDropped {
            connectionState = .connecting
        }

        activeActionTask?.cancel()
        activeActionTask = Task { [weak self] in
            guard let self else { return }
            await self.controller.updateConfiguration(
                FixedTeleportController.Configuration(
                    pairingPath: trimmedPairing,
                    deviceIP: TunnelConfig.targetIP
                )
            )
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let result = await self.controller.teleport(to: targetGeo)
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let nextState = await self.controller.state
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }
            self.connectionState = nextState

            switch result {
            case .success(let applied):
                self.simulated = applied.clCoordinate
                self.lastErrorMessage = nil
                self.didDropNotifyForCurrentSession = false
                self.recordRecent(name: name, coordinate: coordinate)
                self.beginBackgroundProtection()
                self.startStationaryKeepAlive(anchor: targetGeo, epoch: myEpoch)

            case .failure(let error):
                let message = error.localizedMessage
                self.lastErrorMessage = message
                if nextState.isDropped {
                    self.notifyDropIfNeeded(message)
                } else if nextState == .idle {
                    self.endBackgroundProtection()
                }
            }
        }
    }

    /// Stops all active spoofing, routes, joystick, and keep-alive workers and ALWAYS transitions cleanly to `.idle`.
    func stop() {
        sessionEpoch &+= 1
        let stopEpoch = sessionEpoch
        isClearingBackend = true

        activeActionTask?.cancel()
        activeActionTask = nil
        cancelMotionAndKeepAliveTasks()

        physicsEngine = nil
        activeRoute = nil
        routeSnapshot = nil
        activeNavigation = nil
        routeDestinationName = nil
        isJoystickActive = false
        joystickDX = 0
        joystickDY = 0
        stationaryDrift.reset()

        endBackgroundProtection()

        simulated = nil
        simulatedHeading = 0
        connectionState = .idle
        didDropNotifyForCurrentSession = false

        Task { [weak self] in
            guard let self else { return }
            let result = await self.controller.stop()
            guard self.sessionEpoch == stopEpoch else { return }
            self.isClearingBackend = false
            self.connectionState = .idle
            self.simulated = nil
            if case .failure(let error) = result {
                // Report diagnostic message if clear failed, but never trap state in `.dropped`.
                self.lastErrorMessage = error.localizedMessage
            }
        }
    }

    // MARK: - Road-Snapped Route Simulation

    /// Starts simulating `route` using `RoutePhysicsEngine` at 4 Hz with 2 Hz coalesced DVT streaming.
    /// On arrival, transitions cleanly to holding the final spoofed coordinate via stationary keep-alive.
    func startRoute(
        _ route: SimulatedRoute,
        mode: TravelMode? = nil,
        destinationName: String? = nil,
        pairingPath: String
    ) {
        guard route.coordinates.count >= 2 else {
            lastErrorMessage = L10n.tr("error.route_min_points")
            return
        }
        let trimmedPairing = pairingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPairing.isEmpty else {
            lastErrorMessage = LocationBackendError.missingPairing.localizedMessage
            return
        }

        cancelMotionAndKeepAliveTasks()
        activeActionTask?.cancel()
        activeActionTask = nil
        isJoystickActive = false
        joystickDX = 0
        joystickDY = 0
        stationaryDrift.reset()

        let effectiveMode = mode ?? travelMode
        if travelMode != effectiveMode {
            travelMode = effectiveMode
        }

        let engine = RoutePhysicsEngine(
            route: route,
            mode: effectiveMode,
            speedOverrideMPS: speedOverrideMPS,
            realism: realism
        )
        // Reflect clamped speed override for the chosen mode cleanly.
        speedOverrideMPS = engine.speedOverrideMPS
        physicsEngine = engine
        activeRoute = route
        let initialSnapshot = engine.currentSnapshot
        routeSnapshot = initialSnapshot
        let trimmedDestination = destinationName?.trimmingCharacters(in: .whitespacesAndNewlines)
        routeDestinationName = (trimmedDestination?.isEmpty == false) ? trimmedDestination : nil
        activeNavigation = NavigationStepBuilder.progress(
            for: route.navigationSteps,
            atDistance: 0,
            totalDistance: route.totalDistance
        )

        currentPairingPath = trimmedPairing
        lastErrorMessage = nil
        didDropNotifyForCurrentSession = false
        isClearingBackend = false

        sessionEpoch &+= 1
        let myEpoch = sessionEpoch

        if connectionState == .idle || connectionState.isDropped {
            connectionState = .connecting
        }

        routeTask = Task { [weak self] in
            guard let self else { return }

            await self.controller.updateConfiguration(
                FixedTeleportController.Configuration(
                    pairingPath: trimmedPairing,
                    deviceIP: TunnelConfig.targetIP
                )
            )
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let startResult = await self.controller.teleport(to: initialSnapshot.coordinate)
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let stateAfterStart = await self.controller.state
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }
            self.connectionState = stateAfterStart

            switch startResult {
            case .success(let applied):
                self.simulated = applied.clCoordinate
                self.simulatedHeading = initialSnapshot.bearingDegrees
                self.lastErrorMessage = nil
                self.didDropNotifyForCurrentSession = false
                self.beginBackgroundProtection()
            case .failure(let error):
                let message = error.localizedMessage
                self.lastErrorMessage = message
                self.physicsEngine = nil
                self.activeRoute = nil
                self.routeSnapshot = nil
                self.activeNavigation = nil
                self.routeDestinationName = nil
                if stateAfterStart.isDropped {
                    self.notifyDropIfNeeded(message)
                } else if stateAfterStart == .idle {
                    self.simulated = nil
                    self.endBackgroundProtection()
                }
                return
            }

            let capturedControllerEpoch = await self.controller.sessionEpoch
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            self.lastStreamDispatchUptime = ProcessInfo.processInfo.systemUptime
            var previousTickUptime = self.lastStreamDispatchUptime

            while !Task.isCancelled && self.sessionEpoch == myEpoch {
                try? await Task.sleep(nanoseconds: Self.physicsTickNanoseconds)
                guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                let now = ProcessInfo.processInfo.systemUptime
                let dt = max(0.05, min(1.0, now - previousTickUptime))
                previousTickUptime = now

                guard var activeEngine = self.physicsEngine else { break }

                if activeEngine.phase == .paused {
                    if self.keepAliveTask == nil {
                        self.pendingStreamCoord = nil
                        self.streamFlushTask?.cancel()
                        self.streamFlushTask = nil
                        self.stationaryDrift.reset()
                        self.startStationaryKeepAlive(
                            anchor: activeEngine.currentSnapshot.rawRoadCoordinate,
                            epoch: myEpoch
                        )
                    }
                    continue
                }

                if self.keepAliveTask != nil {
                    self.keepAliveTask?.cancel()
                    self.keepAliveTask = nil
                }

                let snapshot = activeEngine.tick(dt: dt)
                self.physicsEngine = activeEngine
                self.routeSnapshot = snapshot
                self.activeNavigation = NavigationStepBuilder.progress(
                    for: route.navigationSteps,
                    atDistance: snapshot.phase == .arrived ? route.totalDistance : snapshot.distanceTraveled,
                    totalDistance: route.totalDistance
                )
                self.simulated = snapshot.coordinate.clCoordinate
                self.simulatedHeading = snapshot.bearingDegrees

                if snapshot.phase == .arrived {
                    self.pendingStreamCoord = nil
                    self.streamFlushTask?.cancel()
                    self.streamFlushTask = nil

                    let finalResult = await self.controller.streamCoordinate(
                        snapshot.rawRoadCoordinate,
                        expectedEpoch: capturedControllerEpoch
                    )
                    guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }
                    await self.handleStreamResult(
                        finalResult,
                        coordinate: snapshot.rawRoadCoordinate,
                        sessionEpoch: myEpoch
                    )
                    guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                    self.stationaryDrift.reset()
                    self.startStationaryKeepAlive(anchor: snapshot.rawRoadCoordinate, epoch: myEpoch)
                    break
                }

                self.enqueueStreamCoordinate(
                    snapshot.coordinate,
                    sessionEpoch: myEpoch,
                    controllerEpoch: capturedControllerEpoch
                )
            }
        }
    }

    func pauseRoute() {
        guard var engine = physicsEngine else { return }
        engine.pause()
        physicsEngine = engine
        routeSnapshot = engine.currentSnapshot
    }

    func resumeRoute() {
        guard var engine = physicsEngine else { return }
        engine.resume()
        physicsEngine = engine
        routeSnapshot = engine.currentSnapshot
    }

    func skipJunctionWait() {
        guard var engine = physicsEngine else { return }
        engine.skipJunctionWait()
        physicsEngine = engine
        routeSnapshot = engine.currentSnapshot
    }

    /// Switches travel mode live mid-route or while idle; syncs default `trafficStopsEnabled`
    /// automatically when the user has not explicitly customized it.
    func switchTravelMode(_ mode: TravelMode) {
        travelMode = mode
        speedOverrideMPS = nil

        if !userCustomizedTrafficStops {
            var updated = realism
            updated.trafficStopsEnabled = mode.defaultTrafficStopsEnabled
            applyInternalRealismUpdate(updated)
        }

        if var engine = physicsEngine {
            engine.updateRealism(realism)
            engine.switchMode(mode, speedOverrideMPS: nil)
            physicsEngine = engine
            routeSnapshot = engine.currentSnapshot
        }
    }

    func setSpeedOverride(mps: Double?) {
        if let mps, mps.isFinite, mps > 0.0 {
            if var engine = physicsEngine {
                engine.setSpeedOverride(mps)
                physicsEngine = engine
                speedOverrideMPS = engine.speedOverrideMPS
                routeSnapshot = engine.currentSnapshot
            } else {
                // Store positive finite override directly so pre-route selection for another mode isn't
                // prematurely clamped to the previous `travelMode` before `startRoute(_, mode:, ...)` runs.
                speedOverrideMPS = min(50.0, max(0.2, mps))
            }
        } else {
            speedOverrideMPS = nil
            if var engine = physicsEngine {
                engine.setSpeedOverride(nil)
                physicsEngine = engine
                routeSnapshot = engine.currentSnapshot
            }
        }
    }

    func updateRealism(_ config: RealismConfig) {
        let sanitized = config.sanitized()
        if sanitized.trafficStopsEnabled != realism.trafficStopsEnabled {
            userCustomizedTrafficStops = true
        }
        realism = sanitized
    }

    // MARK: - Live Joystick

    /// Starts live joystick steering from the active spoofed or real coordinate with 2 Hz DVT throttle.
    /// Convention: `+dx` is East, `+dy` is North (matching `JoystickPad`).
    func startJoystick(pairingPath: String) {
        if isJoystickActive && isSpoofing {
            return
        }
        let trimmedPairing = pairingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPairing.isEmpty else {
            lastErrorMessage = LocationBackendError.missingPairing.localizedMessage
            return
        }
        guard let anchor = effectiveAnchorCoordinate, anchor.geoCoordinate.isValid else {
            lastErrorMessage = L10n.tr("error.joystick_no_anchor")
            return
        }

        cancelMotionAndKeepAliveTasks()
        activeActionTask?.cancel()
        activeActionTask = nil
        physicsEngine = nil
        activeRoute = nil
        routeSnapshot = nil
        activeNavigation = nil
        routeDestinationName = nil
        stationaryDrift.reset()

        isJoystickActive = true
        joystickDX = 0
        joystickDY = 0
        currentPairingPath = trimmedPairing
        lastErrorMessage = nil
        didDropNotifyForCurrentSession = false
        isClearingBackend = false

        sessionEpoch &+= 1
        let myEpoch = sessionEpoch

        if connectionState == .idle || connectionState.isDropped {
            connectionState = .connecting
        }

        let startGeo = anchor.geoCoordinate
        joystickTask = Task { [weak self] in
            guard let self else { return }

            await self.controller.updateConfiguration(
                FixedTeleportController.Configuration(
                    pairingPath: trimmedPairing,
                    deviceIP: TunnelConfig.targetIP
                )
            )
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let startResult = await self.controller.teleport(to: startGeo)
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            let stateAfterStart = await self.controller.state
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }
            self.connectionState = stateAfterStart

            switch startResult {
            case .success(let applied):
                self.simulated = applied.clCoordinate
                self.lastErrorMessage = nil
                self.didDropNotifyForCurrentSession = false
                self.beginBackgroundProtection()
            case .failure(let error):
                let message = error.localizedMessage
                self.isJoystickActive = false
                self.lastErrorMessage = message
                if stateAfterStart.isDropped {
                    self.notifyDropIfNeeded(message)
                } else if stateAfterStart == .idle {
                    self.endBackgroundProtection()
                }
                return
            }

            let capturedControllerEpoch = await self.controller.sessionEpoch
            guard !Task.isCancelled && self.sessionEpoch == myEpoch else { return }

            var currentGeo = startGeo
            self.lastStreamDispatchUptime = ProcessInfo.processInfo.systemUptime
            var previousTickUptime = self.lastStreamDispatchUptime
            var lastKeepAliveUptime = self.lastStreamDispatchUptime

            while !Task.isCancelled && self.sessionEpoch == myEpoch && self.isJoystickActive {
                try? await Task.sleep(nanoseconds: Self.physicsTickNanoseconds)
                guard !Task.isCancelled && self.sessionEpoch == myEpoch && self.isJoystickActive else { break }

                let now = ProcessInfo.processInfo.systemUptime
                let dt = max(0.05, min(1.0, now - previousTickUptime))
                previousTickUptime = now

                let dx = self.joystickDX
                let dy = self.joystickDY
                let rawMag = hypot(dx, dy)

                if rawMag > 0.08 {
                    let clampedMag = min(1.0, rawMag)
                    let nx = dx / rawMag
                    let ny = dy / rawMag

                    let baseSpeed: Double
                    if let override = self.speedOverrideMPS {
                        let range = self.travelMode.speedRangeMPS
                        baseSpeed = min(range.upperBound, max(range.lowerBound, override))
                    } else {
                        baseSpeed = self.travelMode.defaultSpeedMPS
                    }

                    let distanceMeters = baseSpeed * clampedMag * dt
                    currentGeo = currentGeo.offsetMeters(east: nx * distanceMeters, north: ny * distanceMeters)
                    let heading = GeoCoordinate.normalizeBearing(atan2(nx, ny) * 180.0 / .pi)

                    self.simulated = currentGeo.clCoordinate
                    self.simulatedHeading = heading
                    lastKeepAliveUptime = now

                    self.enqueueStreamCoordinate(
                        currentGeo,
                        sessionEpoch: myEpoch,
                        controllerEpoch: capturedControllerEpoch
                    )
                } else if now - lastKeepAliveUptime >= 8.0 {
                    lastKeepAliveUptime = now
                    let holdCoord: GeoCoordinate
                    if self.realism.stationaryDriftEnabled {
                        holdCoord = self.stationaryDrift.applyStationaryDrift(
                            to: currentGeo,
                            dt: 8.0,
                            maxRadiusMeters: self.realism.stationaryDriftMaxMeters,
                            enabled: true
                        )
                    } else {
                        self.stationaryDrift.reset()
                        holdCoord = currentGeo
                    }
                    let keepResult = await self.runKeepAliveResendWithLiveStateSync(
                        overrideCoordinate: holdCoord,
                        sessionEpoch: myEpoch
                    )
                    guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }
                    await self.applyKeepAliveResult(keepResult, sessionEpoch: myEpoch)
                }
            }
        }
    }

    func updateJoystick(dx: Double, dy: Double) {
        joystickDX = dx.isFinite ? min(1.0, max(-1.0, dx)) : 0
        joystickDY = dy.isFinite ? min(1.0, max(-1.0, dy)) : 0
    }

    /// Closes the joystick overlay while continuing to hold the current spoofed location via 8s keep-alive.
    func stopJoystick() {
        let wasActive = isJoystickActive
        isJoystickActive = false
        joystickDX = 0
        joystickDY = 0

        joystickTask?.cancel()
        joystickTask = nil
        streamFlushTask?.cancel()
        streamFlushTask = nil
        pendingStreamCoord = nil

        if wasActive, isSpoofing, activeRoute == nil, let sim = simulated {
            let holdEpoch = sessionEpoch
            stationaryDrift.reset()
            startStationaryKeepAlive(anchor: sim.geoCoordinate, epoch: holdEpoch)
        }
    }

    // MARK: - Favorites, Recents, and Saved Routes

    func addFavorite(name: String, coordinate: CLLocationCoordinate2D) {
        let geo = coordinate.geoCoordinate
        guard geo.isValid else { return }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? CoordinateParser.formatDecimal(geo) : trimmed
        let place = SavedPlace(
            name: resolvedName,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )

        favorites.removeAll { existing in
            existing.id == place.id || existing.coordinate.geoCoordinate.distance(to: geo) < Self.favoriteMatchRadiusMeters
        }
        favorites.insert(place, at: 0)
        SavedPlace.save(favorites, key: SavedPlace.favoritesKey)
    }

    func removeFavorite(_ id: UUID) {
        let uuidString = id.uuidString
        favorites.removeAll { $0.id == uuidString }
        SavedPlace.save(favorites, key: SavedPlace.favoritesKey)
    }

    func removeFavorite(_ id: SavedPlace.ID) {
        favorites.removeAll { $0.id == id }
        SavedPlace.save(favorites, key: SavedPlace.favoritesKey)
    }

    func removeFavorite(_ place: SavedPlace) {
        removeFavorite(place.id)
    }

    func renameFavorite(_ place: SavedPlace, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = favorites.firstIndex(where: { $0.id == place.id }) else {
            return
        }
        favorites[index].name = trimmed
        SavedPlace.save(favorites, key: SavedPlace.favoritesKey)
    }

    func isFavorite(_ coordinate: CLLocationCoordinate2D) -> Bool {
        let geo = coordinate.geoCoordinate
        guard geo.isValid else { return false }
        return favorites.contains { existing in
            existing.coordinate.geoCoordinate.distance(to: geo) < Self.favoriteMatchRadiusMeters
        }
    }

    func toggleFavorite(name: String, coordinate: CLLocationCoordinate2D) {
        let geo = coordinate.geoCoordinate
        guard geo.isValid else { return }
        if isFavorite(coordinate) {
            favorites.removeAll { existing in
                existing.coordinate.geoCoordinate.distance(to: geo) < Self.favoriteMatchRadiusMeters
            }
            SavedPlace.save(favorites, key: SavedPlace.favoritesKey)
        } else {
            addFavorite(name: name, coordinate: coordinate)
        }
    }

    func clearRecents() {
        recents = []
        SavedPlace.save(recents, key: SavedPlace.recentsKey)
    }

    func removeRecent(_ id: SavedPlace.ID) {
        recents.removeAll { $0.id == id }
        SavedPlace.save(recents, key: SavedPlace.recentsKey)
    }

    func removeRecent(_ place: SavedPlace) {
        removeRecent(place.id)
    }

    func saveRoute(name: String, waypoints: [SavedWaypoint], mode: TravelMode) {
        guard waypoints.count >= 2 else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if !trimmed.isEmpty {
            resolvedName = trimmed
        } else {
            let startLabel = waypoints.first?.name ?? L10n.tr("chooser.start_label")
            let endLabel = waypoints.last?.name ?? L10n.tr("chooser.destination_label")
            resolvedName = "\(startLabel) → \(endLabel)"
        }

        let saved = SavedRoute(
            name: resolvedName,
            waypoints: waypoints,
            mode: mode,
            savedAt: Date()
        )
        savedRoutes.insert(saved, at: 0)
        if savedRoutes.count > Self.maxSavedRoutesCount {
            savedRoutes = Array(savedRoutes.prefix(Self.maxSavedRoutesCount))
        }
        SavedRoute.save(savedRoutes, key: SavedRoute.storageKey)
    }

    func removeSavedRoute(_ id: UUID) {
        savedRoutes.removeAll { $0.id == id }
        SavedRoute.save(savedRoutes, key: SavedRoute.storageKey)
    }

    func removeSavedRoute(_ route: SavedRoute) {
        removeSavedRoute(route.id)
    }

    // MARK: - Private Streaming & Keep-Alive Helpers

    private func enqueueStreamCoordinate(
        _ coordinate: GeoCoordinate,
        sessionEpoch myEpoch: UInt64,
        controllerEpoch: UInt64
    ) {
        pendingStreamCoord = coordinate
        guard streamFlushTask == nil else { return }

        streamFlushTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.sessionEpoch == myEpoch {
                    self.streamFlushTask = nil
                }
            }

            while !Task.isCancelled && self.sessionEpoch == myEpoch {
                guard self.pendingStreamCoord != nil else { break }

                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - self.lastStreamDispatchUptime
                if elapsed < Self.streamMinIntervalSeconds {
                    let waitSeconds = Self.streamMinIntervalSeconds - elapsed
                    let waitNanos = UInt64(max(0.0, waitSeconds) * 1_000_000_000.0)
                    try? await Task.sleep(nanoseconds: waitNanos)
                    guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }
                }

                guard let latest = self.pendingStreamCoord else { break }
                self.pendingStreamCoord = nil
                self.lastStreamDispatchUptime = ProcessInfo.processInfo.systemUptime

                let result = await self.controller.streamCoordinate(
                    latest,
                    expectedEpoch: controllerEpoch
                )
                guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                await self.handleStreamResult(
                    result,
                    coordinate: latest,
                    sessionEpoch: myEpoch
                )
            }
        }
    }

    private func handleStreamResult(
        _ result: Result<GeoCoordinate, LocationBackendError>,
        coordinate: GeoCoordinate,
        sessionEpoch myEpoch: UInt64
    ) async {
        guard self.sessionEpoch == myEpoch else { return }
        switch result {
        case .success:
            let nextState = await controller.state
            guard self.sessionEpoch == myEpoch else { return }
            connectionState = nextState
            lastErrorMessage = nil
            didDropNotifyForCurrentSession = false

        case .failure(.notActive):
            // Stale epoch after Stop or session replacement — ignore cleanly.
            return

        case .failure(let error):
            let currentState = await controller.state
            guard self.sessionEpoch == myEpoch else { return }
            connectionState = currentState

            // Attempt bounded exponential backoff reconnection via `keepAliveResend` before surfacing drop.
            if currentState.isDropped {
                let recoveryCoordinate = self.pendingStreamCoord ?? coordinate
                let recoveryResult = await runKeepAliveResendWithLiveStateSync(
                    overrideCoordinate: recoveryCoordinate,
                    sessionEpoch: myEpoch
                )
                guard self.sessionEpoch == myEpoch else { return }
                await applyKeepAliveResult(recoveryResult, sessionEpoch: myEpoch)
            } else {
                lastErrorMessage = error.localizedMessage
            }
        }
    }

    private func startStationaryKeepAlive(anchor: GeoCoordinate, epoch myEpoch: UInt64) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.sessionEpoch == myEpoch {
                try? await Task.sleep(nanoseconds: Self.stationaryKeepAliveNanoseconds)
                guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                let coordToSend: GeoCoordinate
                if self.realism.stationaryDriftEnabled {
                    coordToSend = self.stationaryDrift.applyStationaryDrift(
                        to: anchor,
                        dt: 8.0,
                        maxRadiusMeters: self.realism.stationaryDriftMaxMeters,
                        enabled: true
                    )
                } else {
                    self.stationaryDrift.reset()
                    coordToSend = anchor
                }

                await self.controller.updateConfiguration(
                    FixedTeleportController.Configuration(
                        pairingPath: self.currentPairingPath,
                        deviceIP: TunnelConfig.targetIP
                    )
                )
                guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                let result = await self.runKeepAliveResendWithLiveStateSync(
                    overrideCoordinate: coordToSend,
                    sessionEpoch: myEpoch
                )
                guard !Task.isCancelled && self.sessionEpoch == myEpoch else { break }

                await self.applyKeepAliveResult(result, sessionEpoch: myEpoch)
            }
        }
    }

    private func runKeepAliveResendWithLiveStateSync(
        overrideCoordinate: GeoCoordinate?,
        sessionEpoch myEpoch: UInt64
    ) async -> Result<GeoCoordinate, LocationBackendError> {
        let watcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self, self.sessionEpoch == myEpoch else { break }
                let latest = await self.controller.state
                guard !Task.isCancelled, self.sessionEpoch == myEpoch else { break }
                if self.connectionState != latest {
                    self.connectionState = latest
                }
            }
        }
        defer { watcher.cancel() }
        return await controller.keepAliveResend(overrideCoordinate: overrideCoordinate)
    }

    private func applyKeepAliveResult(
        _ result: Result<GeoCoordinate, LocationBackendError>,
        sessionEpoch myEpoch: UInt64
    ) async {
        guard self.sessionEpoch == myEpoch else { return }
        let nextState = await controller.state
        guard self.sessionEpoch == myEpoch else { return }
        connectionState = nextState

        switch result {
        case .success(let applied):
            // Avoid snapping `simulated` backwards when a moving route recovers after a brief hiccup.
            let isActivelyMovingRoute = isRouteActive && !isRoutePaused && !isRouteArrived
            if !isActivelyMovingRoute {
                simulated = applied.clCoordinate
            }
            lastErrorMessage = nil
            didDropNotifyForCurrentSession = false

        case .failure(.notActive):
            return

        case .failure(let error):
            let message = error.localizedMessage
            lastErrorMessage = message
            if nextState.isDropped {
                notifyDropIfNeeded(message)
                if isRouteActive && !isRoutePaused && !isRouteArrived {
                    pauseRoute()
                    pendingStreamCoord = nil
                }
            }
        }
    }

    private func cancelMotionAndKeepAliveTasks() {
        routeTask?.cancel()
        routeTask = nil
        joystickTask?.cancel()
        joystickTask = nil
        keepAliveTask?.cancel()
        keepAliveTask = nil
        streamFlushTask?.cancel()
        streamFlushTask = nil
        pendingStreamCoord = nil
    }

    // MARK: - Background Keep-Alive & Notifications

    private func beginBackgroundProtection() {
        backgroundKeepAlive.start()
        if keepAliveAudioEnabled {
            silentAudioKeepAlive.start()
        }
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "wgps.spoof") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundProtection() {
        silentAudioKeepAlive.stop()
        backgroundKeepAlive.stop()
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func notifyDropIfNeeded(_ message: String) {
        guard !didDropNotifyForCurrentSession else { return }
        didDropNotifyForCurrentSession = true

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        let content = UNMutableNotificationContent()
        content.title = L10n.tr("notify.spoof_interrupted_title")
        content.body = message
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "wgps.spoof.dropped",
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    // MARK: - Recents & Realism Persistence

    private func recordRecent(name: String?, coordinate: CLLocationCoordinate2D) {
        let geo = coordinate.geoCoordinate
        guard geo.isValid else { return }

        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty ? CoordinateParser.formatDecimal(geo) : trimmed
        let place = SavedPlace(
            name: resolvedName,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )

        recents.removeAll { existing in
            existing.id == place.id || existing.coordinate.geoCoordinate.distance(to: geo) < Self.favoriteMatchRadiusMeters
        }
        recents.insert(place, at: 0)
        if recents.count > Self.maxRecentsCount {
            recents = Array(recents.prefix(Self.maxRecentsCount))
        }
        SavedPlace.save(recents, key: SavedPlace.recentsKey)
    }

    private func applyInternalRealismUpdate(_ config: RealismConfig) {
        let sanitized = config.sanitized()
        isApplyingInternalRealismUpdate = true
        realism = sanitized
        isApplyingInternalRealismUpdate = false
        Self.saveRealismConfig(sanitized)
    }

    private static func loadRealismConfig(defaultMode: TravelMode) -> RealismConfig {
        guard let data = UserDefaults.standard.data(forKey: realismConfigKey),
              let decoded = try? JSONDecoder().decode(RealismConfig.self, from: data) else {
            return RealismConfig.defaultFor(mode: defaultMode)
        }
        return decoded.sanitized()
    }

    private static func saveRealismConfig(_ config: RealismConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: realismConfigKey)
        }
    }
}
