import Foundation

/// Live state of the road-snapped route simulation engine.
public enum SimulationPhase: Equatable, Sendable {
    case cruising
    case slowingForTurn
    case slowingForJunction
    case stoppedAtLight(eventId: Int, remainingSeconds: Double)
    case paused
    case arrived

    /// Human-readable status text aligned with the WGPS HUD.
    public var statusLabel: String {
        switch self {
        case .cruising:
            return "On the move"
        case .slowingForTurn:
            return "Slowing down"
        case .slowingForJunction:
            return "Slowing for junction"
        case .stoppedAtLight(_, let remaining):
            let secs = remaining.isFinite ? max(0, Int(remaining.rounded(.up))) : 0
            return "Red light · \(secs)s"
        case .paused:
            return "Paused"
        case .arrived:
            return "Arrived · Holding location"
        }
    }

    public var isStoppedAtLight: Bool {
        if case .stoppedAtLight = self { return true }
        return false
    }
}

/// Immutable telemetry frame emitted by `RoutePhysicsEngine` on every physics tick.
public struct RouteSnapshot: Equatable, Sendable {
    /// Output coordinate with optional lane-safe or stationary GPS micro-drift applied.
    public let coordinate: GeoCoordinate
    /// Exact road-snapped polyline coordinate without micro-drift.
    public let rawRoadCoordinate: GeoCoordinate
    /// Forward heading in degrees (`0..<360`).
    public let bearingDegrees: Double
    /// Instantaneous speed in meters per second (`>= 0`).
    public let speedMPS: Double
    /// Cumulative distance traveled along the current lap in meters.
    public let distanceTraveled: Double
    /// Remaining distance to destination in meters (`>= 0`).
    public let remainingDistance: Double
    /// Completion fraction in `0...1`.
    public let progress: Double
    /// Estimated time remaining to arrival in seconds (`>= 0`).
    public let etaSeconds: Double
    /// Current phase of the movement state machine.
    public let phase: SimulationPhase
    /// Active travel mode.
    public let mode: TravelMode
    /// Currently targeted slowdown or red-light event ID, if any.
    public let activeEventId: Int?
    /// Event IDs already visited on the current lap.
    public let passedEventIds: Set<Int>
    /// Current polyline segment index for splitting traveled vs remaining route rendering.
    public let traveledPolylineIndex: Int

    public init(
        coordinate: GeoCoordinate,
        rawRoadCoordinate: GeoCoordinate,
        bearingDegrees: Double,
        speedMPS: Double,
        distanceTraveled: Double,
        remainingDistance: Double,
        progress: Double,
        etaSeconds: Double,
        phase: SimulationPhase,
        mode: TravelMode,
        activeEventId: Int?,
        passedEventIds: Set<Int>,
        traveledPolylineIndex: Int
    ) {
        self.coordinate = coordinate
        self.rawRoadCoordinate = rawRoadCoordinate
        self.bearingDegrees = bearingDegrees
        self.speedMPS = speedMPS
        self.distanceTraveled = distanceTraveled
        self.remainingDistance = remainingDistance
        self.progress = progress
        self.etaSeconds = etaSeconds
        self.phase = phase
        self.mode = mode
        self.activeEventId = activeEventId
        self.passedEventIds = passedEventIds
        self.traveledPolylineIndex = traveledPolylineIndex
    }
}

/// Mirrage-modeled road-snapped kinematic physics engine with AR(1) speed variation,
/// junction/curve braking lookahead, red-light waits, live mode switching, looping, and micro-drift.
public struct RoutePhysicsEngine: Sendable {
    /// Maximum physics sub-step duration to prevent skipping junctions on large `dt`.
    private static let maxSubStepSeconds: Double = 0.25
    /// Hard cap on total elapsed time processed in a single `tick(dt:)` call.
    private static let maxTickDeltaSeconds: Double = 30.0
    /// Distance past a junction vertex over which cornering speed is honored during pull-away.
    private static let postJunctionExitMarginMeters: Double = 10.0

    public let route: SimulatedRoute
    public private(set) var mode: TravelMode
    public private(set) var speedOverrideMPS: Double?
    public private(set) var realism: RealismConfig
    public private(set) var phase: SimulationPhase
    public private(set) var speedMPS: Double = 0.0
    public private(set) var distanceTraveled: Double = 0.0
    public private(set) var activeEventId: Int?
    public private(set) var passedEventIds: Set<Int> = []

    private var rng: any RandomSource
    private var drift = GPSMicroDrift()

    // AR(1) / Ornstein-Uhlenbeck cruise speed drift state
    private var speedFactor: Double = 1.0
    private var noiseTarget: Double = 0.0
    private var noiseElapsed: Double = 0.0

    // Deterministic single-roll stop decisions keyed by RouteEvent.id
    private var stopDecisions: [Int: Bool] = [:]

    // Active red-light / post-junction pull-away state
    private var stoppedEventDistance: Double = 0.0
    private var stoppedEventCornerSpeed: Double = 3.0
    private var postJunctionExitUntilDistance: Double = 0.0
    private var postJunctionCornerSpeed: Double = 3.0
    private var pausedRedLight: (eventId: Int, remainingSeconds: Double)?

    // Cached current pose
    private var currentRawCoordinate: GeoCoordinate
    private var currentDriftedCoordinate: GeoCoordinate
    private var currentBearingDegrees: Double
    private var currentSegmentIndex: Int

    public init(
        route: SimulatedRoute,
        mode: TravelMode = .drive,
        speedOverrideMPS: Double? = nil,
        realism: RealismConfig? = nil,
        rng: any RandomSource = SystemRandomSource()
    ) {
        self.route = route
        self.mode = mode
        self.realism = (realism ?? RealismConfig.defaultFor(mode: mode)).sanitized()
        self.speedOverrideMPS = Self.sanitizeSpeedOverride(speedOverrideMPS, for: mode)
        self.rng = rng

        let initialPose = PolylineMath.interpolate(
            along: route.coordinates,
            cumulativeDistances: route.cumulativeDistances,
            atDistance: 0.0
        )
        self.currentRawCoordinate = initialPose.coordinate
        self.currentDriftedCoordinate = initialPose.coordinate
        self.currentBearingDegrees = initialPose.bearing
        self.currentSegmentIndex = initialPose.segmentIndex

        if route.coordinates.count < 2 || route.totalDistance <= 1e-6 {
            self.phase = .arrived
            self.distanceTraveled = max(0.0, route.totalDistance)
        } else {
            self.phase = .cruising
            self.distanceTraveled = 0.0
        }
    }

    /// Base target cruise speed before organic AR(1) speed variation.
    public var baseCruiseSpeedMPS: Double {
        if let override = speedOverrideMPS {
            return override
        }
        if mode == .drive {
            return route.suggestedDriveSpeedMPS
        }
        return mode.defaultSpeedMPS
    }

    /// Latest telemetry snapshot without advancing simulation time.
    public var currentSnapshot: RouteSnapshot {
        makeSnapshot()
    }

    /// Exact kinematic braking distance: `max(0, (v^2 - v_target^2) / (2 * a_brake)) + 4.0`.
    public static func brakingDistance(
        currentSpeed: Double,
        targetSpeed: Double,
        brakingDecel: Double
    ) -> Double {
        guard currentSpeed.isFinite, targetSpeed.isFinite, brakingDecel.isFinite, brakingDecel > 1e-6 else {
            return 4.0
        }
        let v0 = max(0.0, currentSpeed)
        let vt = max(0.0, targetSpeed)
        let kinematic = max(0.0, (v0 * v0 - vt * vt) / (2.0 * brakingDecel))
        return kinematic + 4.0
    }

    /// Advances the physics engine by `dt` seconds (designed for `0.25s`; safely ignores `dt <= 0` or non-finite values
    /// and sub-steps large `dt` values so junctions are never skipped).
    @discardableResult
    public mutating func tick(dt rawDt: Double) -> RouteSnapshot {
        guard rawDt.isFinite && rawDt > 0.0 else {
            return makeSnapshot()
        }

        let clampedTotalDt = min(rawDt, Self.maxTickDeltaSeconds)
        if clampedTotalDt <= Self.maxSubStepSeconds {
            stepSingle(dt: clampedTotalDt)
        } else {
            var remaining = clampedTotalDt
            while remaining > 1e-9 {
                let slice = min(Self.maxSubStepSeconds, remaining)
                stepSingle(dt: slice)
                remaining -= slice
            }
        }

        return makeSnapshot()
    }

    /// Pauses simulation while holding the current spoofed coordinate (preserves any active red-light countdown).
    public mutating func pause() {
        guard phase != .arrived && phase != .paused else { return }
        if case .stoppedAtLight(let eventId, let remaining) = phase {
            pausedRedLight = (eventId: eventId, remainingSeconds: remaining)
        } else {
            pausedRedLight = nil
        }
        speedMPS = 0.0
        phase = .paused
    }

    /// Resumes a paused simulation.
    public mutating func resume() {
        guard phase == .paused else { return }
        if let saved = pausedRedLight {
            pausedRedLight = nil
            phase = .stoppedAtLight(eventId: saved.eventId, remainingSeconds: saved.remainingSeconds)
            activeEventId = saved.eventId
        } else {
            phase = .cruising
        }
    }

    /// Immediately ends an active red-light wait and pulls away smoothly honoring cornering speed.
    public mutating func skipJunctionWait() {
        if case .stoppedAtLight = phase {
            releaseFromRedLight()
        } else if pausedRedLight != nil {
            pausedRedLight = nil
            activeEventId = nil
        }
    }

    /// Switches travel mode live mid-route without resetting distance or snapping speed instantaneously.
    public mutating func switchMode(_ newMode: TravelMode, speedOverrideMPS: Double? = nil) {
        mode = newMode
        self.speedOverrideMPS = Self.sanitizeSpeedOverride(speedOverrideMPS, for: newMode)

        // Clear any active red-light timer and mark events already behind us as visited.
        if pausedRedLight != nil {
            pausedRedLight = nil
            activeEventId = nil
        }
        for event in route.events where event.distance <= distanceTraveled {
            passedEventIds.insert(event.id)
        }
        // Re-evaluate future junctions under the new mode's traffic-stop behavior.
        stopDecisions = stopDecisions.filter { passedEventIds.contains($0.key) }

        if phase != .paused && phase != .arrived {
            phase = .cruising
            activeEventId = nil
        } else {
            activeEventId = nil
        }
    }

    /// Sets or clears a manual target speed override (m/s), clamped to the active mode's tunable range.
    public mutating func setSpeedOverride(_ speedMPS: Double?) {
        self.speedOverrideMPS = Self.sanitizeSpeedOverride(speedMPS, for: mode)
    }

    /// Updates realism settings live without interrupting the route.
    public mutating func updateRealism(_ newRealism: RealismConfig) {
        let sanitized = newRealism.sanitized()
        realism = sanitized

        if !sanitized.trafficStopsEnabled {
            if case .stoppedAtLight = phase {
                releaseFromRedLight()
            }
            pausedRedLight = nil
            stopDecisions = stopDecisions.filter { passedEventIds.contains($0.key) }
        }
        let isStationary = (phase == .arrived || phase == .paused || phase.isStoppedAtLight)
        if (isStationary && (!sanitized.stationaryDriftEnabled || sanitized.stationaryDriftMaxMeters <= 0.0))
            || (!isStationary && !sanitized.movingDriftEnabled) {
            drift.reset()
            currentDriftedCoordinate = currentRawCoordinate
        }
    }

    // MARK: - Single Physics Step

    private mutating func stepSingle(dt: Double) {
        // Degenerate or completed route: hold final position with optional stationary drift.
        if route.coordinates.count < 2 || route.totalDistance <= 1e-6 || phase == .arrived {
            speedMPS = 0.0
            phase = .arrived
            activeEventId = nil
            updatePose(dt: dt, stationary: true)
            return
        }

        if phase == .paused {
            speedMPS = 0.0
            updatePose(dt: dt, stationary: true)
            return
        }

        // Red-light countdown state
        if case .stoppedAtLight(let eventId, let remaining) = phase {
            speedMPS = 0.0
            let nextRemaining = remaining - dt
            if nextRemaining > 1e-6 {
                phase = .stoppedAtLight(eventId: eventId, remainingSeconds: nextRemaining)
                activeEventId = eventId
                updatePose(dt: dt, stationary: true)
                return
            } else {
                releaseFromRedLight()
                let leftover = max(0.0, -nextRemaining)
                if leftover > 1e-6 {
                    stepMotion(dt: leftover)
                } else {
                    updatePose(dt: dt, stationary: false)
                }
                return
            }
        }

        stepMotion(dt: dt)
    }

    private mutating func stepMotion(dt: Double) {
        let aAccel = max(0.1, mode.accelerationMPS2)
        let aBrake = max(0.1, mode.brakingMPS2)

        // 1. Update AR(1) / Ornstein-Uhlenbeck organic speed fluctuation.
        let vCruise = updateCruiseSpeed(dt: dt)

        // 2. Mark any events clearly behind us as passed.
        for event in route.events where !passedEventIds.contains(event.id) && event.distance < distanceTraveled - 1.5 {
            passedEventIds.insert(event.id)
        }

        var vDesired = vCruise
        var nextPhase: SimulationPhase = .cruising
        var nextActiveEventId: Int? = nil
        var activeStopEvent: RouteEvent? = nil

        // 3. Honor cornering speed until 10m past a recently traversed junction/curve.
        if distanceTraveled < postJunctionExitUntilDistance {
            vDesired = min(vDesired, postJunctionCornerSpeed)
        }

        // 4. Gentle arrival braking into final destination when not looping.
        let aPlanStop = aBrake * 0.80
        let aPlanCurve = aBrake * 0.85

        if !realism.loopRoute {
            let remainingToEnd = max(0.0, route.totalDistance - distanceTraveled)
            let arrivalTarget = min(1.5, baseCruiseSpeedMPS)
            let dArrival = Self.brakingDistance(
                currentSpeed: speedMPS,
                targetSpeed: arrivalTarget,
                brakingDecel: aPlanCurve
            )
            if remainingToEnd <= dArrival {
                let vEnd = sqrt(arrivalTarget * arrivalTarget + 2.0 * aPlanCurve * remainingToEnd)
                vDesired = min(vDesired, vEnd)
            }
        }

        // 5. Event lookahead across upcoming unvisited curves and junctions.
        // Plan stopping envelopes with 20% deceleration headroom (`aPlanStop = 0.80 * aBrake`)
        // so discrete Euler ticks (`dt = 0.25s`) track the braking parabola smoothly down to creep speed.
        let dStopZero = Self.brakingDistance(currentSpeed: speedMPS, targetSpeed: 0.0, brakingDecel: aPlanStop)
        let decisionHorizon = dStopZero + 25.0

        for event in route.events where !passedEventIds.contains(event.id) {
            let remainingToEvent = max(0.0, event.distance - distanceTraveled)

            // Early exit once well beyond maximum possible braking + decision lookahead.
            if remainingToEvent > decisionHorizon + 50.0 {
                break
            }

            // Deterministic single-roll stop decision once entering `d_stop(v, 0) + 25m`.
            if remainingToEvent <= decisionHorizon && stopDecisions[event.id] == nil {
                let canStop = realism.trafficStopsEnabled
                    && mode.supportsTrafficStops
                    && event.isStopCandidate
                let prob = min(1.0, max(0.0, realism.trafficStopProbability))
                let willStop = canStop && (rng.nextUnit() < prob)
                stopDecisions[event.id] = willStop
            }

            let vCorner = cornerSpeed(for: event, cruiseSpeed: vCruise)

            if stopDecisions[event.id] == true {
                // Stop line arrival condition: `r <= 1.5m` OR (`v <= 0.6 m/s && r <= 5.0m` while actively braking for junction).
                if remainingToEvent <= 1.5 || (speedMPS <= 0.6 && remainingToEvent <= 5.0 && phase == .slowingForJunction) {
                    enterRedLight(for: event, cornerSpeed: vCorner)
                    updatePose(dt: dt, stationary: true)
                    return
                }

                if remainingToEvent <= dStopZero {
                    // Mirrage braking parabola with discrete-tick headroom and gentle creep floor until stop zone.
                    let rawBrakeSpeed = sqrt(max(0.0, 2.0 * aPlanStop * max(0.0, remainingToEvent - 2.0)))
                    let vBrake = max(0.4, rawBrakeSpeed)
                    if vBrake < vDesired {
                        vDesired = vBrake
                        nextPhase = .slowingForJunction
                        nextActiveEventId = event.id
                    }
                    if activeStopEvent == nil {
                        activeStopEvent = event
                    }
                }
            } else {
                let dStopCorner = Self.brakingDistance(
                    currentSpeed: speedMPS,
                    targetSpeed: vCorner,
                    brakingDecel: aPlanCurve
                )
                if remainingToEvent <= dStopCorner {
                    let vCurve = sqrt(vCorner * vCorner + 2.0 * aPlanCurve * remainingToEvent)
                    if vCurve < vDesired {
                        vDesired = vCurve
                        if vDesired < vCruise * 0.72 {
                            nextPhase = (event.kind == .junction) ? .slowingForJunction : .slowingForTurn
                            nextActiveEventId = event.id
                        }
                    }
                }
            }
        }

        // 6. Asymmetric acceleration / braking integration.
        if speedMPS < vDesired {
            speedMPS = min(vDesired, speedMPS + aAccel * dt)
        } else {
            speedMPS = max(vDesired, speedMPS - aBrake * dt)
        }
        speedMPS = max(0.0, speedMPS)

        // 7. Advance distance along polyline.
        let previousDistance = distanceTraveled
        distanceTraveled += speedMPS * dt

        // Guard against overshooting a red-light stop line in a single step.
        if let stopEvent = activeStopEvent,
           previousDistance <= stopEvent.distance,
           distanceTraveled >= stopEvent.distance - 1.5 {
            distanceTraveled = min(distanceTraveled, stopEvent.distance)
            let vCorner = cornerSpeed(for: stopEvent, cruiseSpeed: vCruise)
            enterRedLight(for: stopEvent, cornerSpeed: vCorner)
            updatePose(dt: dt, stationary: true)
            return
        }

        // 8. Mark traversed non-stop events as visited and activate 10m post-corner speed cap.
        for event in route.events where !passedEventIds.contains(event.id) {
            if distanceTraveled >= event.distance {
                if stopDecisions[event.id] == true {
                    distanceTraveled = event.distance
                    let vCorner = cornerSpeed(for: event, cruiseSpeed: vCruise)
                    enterRedLight(for: event, cornerSpeed: vCorner)
                    updatePose(dt: dt, stationary: true)
                    return
                }
                passedEventIds.insert(event.id)
                let vCorner = cornerSpeed(for: event, cruiseSpeed: vCruise)
                let exitDist = event.distance + Self.postJunctionExitMarginMeters
                if exitDist > postJunctionExitUntilDistance {
                    postJunctionExitUntilDistance = exitDist
                    postJunctionCornerSpeed = vCorner
                } else {
                    postJunctionCornerSpeed = min(postJunctionCornerSpeed, vCorner)
                }
            }
        }

        // 9. Handle route arrival or seamless loop reset.
        if distanceTraveled >= route.totalDistance {
            if realism.loopRoute {
                distanceTraveled = distanceTraveled.truncatingRemainder(dividingBy: route.totalDistance)
                passedEventIds.removeAll()
                stopDecisions.removeAll()
                for event in route.events where event.distance < distanceTraveled {
                    passedEventIds.insert(event.id)
                }
                postJunctionExitUntilDistance = 0.0
                activeEventId = nil
                phase = .cruising
                updatePose(dt: dt, stationary: false)
                return
            } else {
                distanceTraveled = route.totalDistance
                speedMPS = 0.0
                phase = .arrived
                activeEventId = nil
                for event in route.events {
                    passedEventIds.insert(event.id)
                }
                updatePose(dt: dt, stationary: true)
                return
            }
        }

        phase = nextPhase
        activeEventId = nextActiveEventId
        updatePose(dt: dt, stationary: false)
    }

    private mutating func updateCruiseSpeed(dt: Double) -> Double {
        let variation = min(1.0, max(0.0, realism.paceVariation))
        if variation <= 0.0 {
            noiseTarget = 0.0
            noiseElapsed = 0.0
        } else {
            noiseElapsed += dt
            if noiseElapsed >= 2.5 {
                noiseElapsed = noiseElapsed.truncatingRemainder(dividingBy: 2.5)
                noiseTarget = (rng.nextUnit() * 2.0 - 1.0) * 0.08 * variation
            }
        }

        let alpha = min(1.0, dt / 3.5)
        speedFactor += (1.0 + noiseTarget - speedFactor) * alpha
        speedFactor = min(1.08, max(0.90, speedFactor))
        return max(0.1, baseCruiseSpeedMPS * speedFactor)
    }

    private func cornerSpeed(for event: RouteEvent, cruiseSpeed: Double) -> Double {
        let rawCorner = cruiseSpeed * event.cornerSpeedRatio
        // Never force a corner to speed up above current cruise speed (e.g. slow walk override).
        return min(cruiseSpeed, max(mode.minCornerSpeedMPS, rawCorner))
    }

    private mutating func enterRedLight(for event: RouteEvent, cornerSpeed: Double) {
        speedMPS = 0.0
        passedEventIds.insert(event.id)
        let minSec = max(0.5, realism.redLightMinSeconds)
        let maxSec = max(minSec, realism.redLightMaxSeconds)
        let duration = minSec + rng.nextUnit() * (maxSec - minSec)

        stoppedEventDistance = event.distance
        stoppedEventCornerSpeed = cornerSpeed
        activeEventId = event.id
        phase = .stoppedAtLight(eventId: event.id, remainingSeconds: duration)
    }

    private mutating func releaseFromRedLight() {
        phase = .cruising
        activeEventId = nil
        postJunctionExitUntilDistance = max(
            postJunctionExitUntilDistance,
            max(stoppedEventDistance, distanceTraveled) + Self.postJunctionExitMarginMeters
        )
        postJunctionCornerSpeed = stoppedEventCornerSpeed
    }

    private mutating func updatePose(dt: Double, stationary: Bool) {
        let pose = PolylineMath.interpolate(
            along: route.coordinates,
            cumulativeDistances: route.cumulativeDistances,
            atDistance: distanceTraveled
        )
        currentRawCoordinate = pose.coordinate
        currentBearingDegrees = pose.bearing
        currentSegmentIndex = pose.segmentIndex

        if stationary {
            currentDriftedCoordinate = drift.applyStationaryDrift(
                to: pose.coordinate,
                dt: dt,
                maxRadiusMeters: realism.stationaryDriftMaxMeters,
                enabled: realism.stationaryDriftEnabled,
                using: &rng
            )
        } else {
            currentDriftedCoordinate = drift.applyMovingDrift(
                to: pose.coordinate,
                dt: dt,
                mode: mode,
                enabled: realism.movingDriftEnabled,
                using: &rng
            )
        }
    }

    private func makeSnapshot() -> RouteSnapshot {
        let total = max(0.0, route.totalDistance)
        let remaining = max(0.0, total - distanceTraveled)
        let progress: Double = total > 1e-6 ? min(1.0, max(0.0, distanceTraveled / total)) : 1.0

        let eta: Double
        if phase == .arrived || remaining <= 1e-6 {
            eta = 0.0
        } else {
            let redLightExtra: Double
            if case .stoppedAtLight(_, let rem) = phase {
                redLightExtra = max(0.0, rem)
            } else {
                redLightExtra = 0.0
            }
            eta = remaining / max(0.5, baseCruiseSpeedMPS) + redLightExtra
        }

        return RouteSnapshot(
            coordinate: currentDriftedCoordinate,
            rawRoadCoordinate: currentRawCoordinate,
            bearingDegrees: currentBearingDegrees,
            speedMPS: speedMPS,
            distanceTraveled: distanceTraveled,
            remainingDistance: remaining,
            progress: progress,
            etaSeconds: eta,
            phase: phase,
            mode: mode,
            activeEventId: activeEventId,
            passedEventIds: passedEventIds,
            traveledPolylineIndex: currentSegmentIndex
        )
    }

    private static func sanitizeSpeedOverride(_ rawMPS: Double?, for mode: TravelMode) -> Double? {
        guard let rawMPS, rawMPS.isFinite, rawMPS > 0.0 else { return nil }
        let range = mode.speedRangeMPS
        return min(range.upperBound, max(range.lowerBound, rawMPS))
    }
}
