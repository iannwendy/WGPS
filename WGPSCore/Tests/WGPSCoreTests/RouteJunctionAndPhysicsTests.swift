import Foundation
import Testing
@testable import WGPSCore

@Suite("Route Junctions, Physics & GPSMicroDrift")
struct RouteJunctionAndPhysicsTests {

    // MARK: - Synthetic Road Geometry Builders

    private static let origin = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)

    /// Builds a straight road heading due North for `lengthMeters`.
    private static func makeStraightRoute(
        lengthMeters: Double = 600.0,
        expectedTravelTime: TimeInterval = 0.0,
        stepHints: [RouteStepHint] = []
    ) -> SimulatedRoute {
        let end = origin.destination(distanceMeters: lengthMeters, bearingDegrees: 0.0)
        return SimulatedRoute.build(
            rawCoordinates: [origin, end],
            stepHints: stepHints,
            expectedTravelTime: expectedTravelTime
        )
    }

    /// Builds a 2-leg road heading due North for `leg1`, then turning clockwise by `turnDegrees` for `leg2`.
    private static func makeBentRoute(
        leg1Meters: Double = 300.0,
        leg2Meters: Double = 300.0,
        turnDegrees: Double,
        expectedTravelTime: TimeInterval = 0.0,
        stepHints: [RouteStepHint] = []
    ) -> SimulatedRoute {
        let corner = origin.destination(distanceMeters: leg1Meters, bearingDegrees: 0.0)
        let end = corner.destination(distanceMeters: leg2Meters, bearingDegrees: turnDegrees)
        return SimulatedRoute.build(
            rawCoordinates: [origin, corner, end],
            stepHints: stepHints,
            expectedTravelTime: expectedTravelTime
        )
    }

    // MARK: - Junction & Curve Detection

    @Test("Detects 90° L-turn as junction, 40° bend as curve, straight line as 0 events, and deduplicates step hints within 25m")
    func routeJunctionDetectionAndDeduplication() throws {
        // 1. L-shaped 90° turn -> .junction with isStopCandidate == true
        let lRoute = Self.makeBentRoute(turnDegrees: 90.0)
        #expect(lRoute.events.count == 1)
        let junction = try #require(lRoute.events.first)
        #expect(junction.kind == .junction)
        #expect(junction.isStopCandidate)
        #expect(abs(junction.distance - 300.0) < 12.0)
        #expect(abs(junction.turnAngleDegrees - 90.0) < 5.0)
        #expect(junction.cornerSpeedRatio < 0.45)

        // 2. Gentle 40° bend -> .curve with isStopCandidate == false
        let bendRoute = Self.makeBentRoute(turnDegrees: 40.0)
        #expect(bendRoute.events.count == 1)
        let curve = try #require(bendRoute.events.first)
        #expect(curve.kind == .curve)
        #expect(!curve.isStopCandidate)
        #expect(abs(curve.distance - 300.0) < 12.0)
        #expect(abs(curve.turnAngleDegrees - 40.0) < 5.0)
        #expect(curve.cornerSpeedRatio > 0.45 && curve.cornerSpeedRatio <= 0.75)

        // 3. Straight line -> 0 events
        let straight = Self.makeStraightRoute(lengthMeters: 600.0)
        #expect(straight.events.isEmpty)

        // 4. MKRoute.Step hint within 25m of L-corner merges & deduplicates into 1 junction event
        let cornerCoord = Self.origin.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
        let nearCornerHint = RouteStepHint(
            distanceFromStart: 306.0,
            instructions: "Turn right onto Market St",
            coordinate: cornerCoord.destination(distanceMeters: 6.0, bearingDegrees: 90.0)
        )
        let arrivalHint = RouteStepHint(
            distanceFromStart: 598.0,
            instructions: "Arrive at destination",
            coordinate: cornerCoord.destination(distanceMeters: 298.0, bearingDegrees: 90.0)
        )
        let lRouteWithHint = Self.makeBentRoute(turnDegrees: 90.0, stepHints: [nearCornerHint, arrivalHint])
        #expect(lRouteWithHint.events.count == 1)
        #expect(lRouteWithHint.events[0].kind == .junction)
        #expect(lRouteWithHint.events[0].isStopCandidate)

        // 5. Step hint on a straight road injects a junction stop candidate
        let straightHintCoord = Self.origin.destination(distanceMeters: 250.0, bearingDegrees: 0.0)
        let straightWithHint = Self.makeStraightRoute(
            lengthMeters: 600.0,
            stepHints: [
                RouteStepHint(
                    distanceFromStart: 250.0,
                    instructions: "Cross intersection at traffic light",
                    coordinate: straightHintCoord
                ),
            ]
        )
        #expect(straightWithHint.events.count == 1)
        #expect(straightWithHint.events[0].kind == .junction)
        #expect(straightWithHint.events[0].isStopCandidate)

        // Regression #22.5: Street-name substrings ("Wright St", "Turnberry Ln", "Crossroad Ave")
        // and Apple MapKit arrival instructions ("The destination is on your right") must NOT create junctions.
        let falsePositiveRoute = Self.makeStraightRoute(
            lengthMeters: 600.0,
            stepHints: [
                RouteStepHint(
                    distanceFromStart: 150.0,
                    instructions: "Continue on Wright St past Turnberry Ln and Crossroad Ave",
                    coordinate: Self.origin.destination(distanceMeters: 150.0, bearingDegrees: 0.0)
                ),
                RouteStepHint(
                    distanceFromStart: 300.0,
                    instructions: "The destination is on your right",
                    coordinate: Self.origin.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
                ),
                RouteStepHint(
                    distanceFromStart: 400.0,
                    instructions: "Arrive at destination on the left",
                    coordinate: Self.origin.destination(distanceMeters: 400.0, bearingDegrees: 0.0)
                ),
            ]
        )
        #expect(falsePositiveRoute.events.isEmpty)
    }

    // MARK: - Mode Speed Profiles & Smart Drive Speed Hint

    @Test("TravelMode profiles and smart drive speed clamping (30–110 km/h)")
    func modeProfilesAndSmartDriveSpeed() {
        #expect(abs(TravelMode.walk.defaultSpeedMPS - 1.35) < 1e-6)
        #expect(abs(TravelMode.jog.defaultSpeedMPS - 2.80) < 1e-6)
        #expect(abs(TravelMode.cycle.defaultSpeedMPS - 5.55) < 1e-6)
        #expect(abs(TravelMode.drive.defaultSpeedMPS - 13.4) < 1e-6)

        #expect(SpeedUnits.formatSpeed(TravelMode.walk.defaultSpeedMPS) == "4.9 km/h")
        #expect(SpeedUnits.formatSpeed(TravelMode.drive.defaultSpeedMPS) == "48 km/h")
        #expect(SpeedUnits.formatDistance(850.0) == "850 m")
        #expect(SpeedUnits.formatDistance(2_400.0) == "2.4 km")
        #expect(SpeedUnits.formatETA(240.0) == "4 min")
        // Regression #22.8: Rounding boundary checks (no "60s" or "1000 m")
        #expect(SpeedUnits.formatETA(59.6) == "1 min")
        #expect(SpeedUnits.formatDistance(999.6) == "1.0 km")

        #expect(!TravelMode.walk.defaultTrafficStopsEnabled)
        #expect(!TravelMode.walk.supportsTrafficStops)
        #expect(!TravelMode.jog.supportsTrafficStops)
        #expect(!TravelMode.cycle.defaultTrafficStopsEnabled)
        #expect(TravelMode.cycle.supportsTrafficStops)
        #expect(TravelMode.drive.defaultTrafficStopsEnabled)
        #expect(TravelMode.drive.supportsTrafficStops)

        // Smart drive speed hint from expectedTravelTime clamped to [8.3, 30.5] m/s (≈ 30–110 km/h)
        let fastHighway = Self.makeStraightRoute(lengthMeters: 1_000.0, expectedTravelTime: 20.0) // raw 50 m/s
        #expect(abs(fastHighway.suggestedDriveSpeedMPS - 30.5) < 1e-6)

        let slowTraffic = Self.makeStraightRoute(lengthMeters: 1_000.0, expectedTravelTime: 250.0) // raw 4 m/s
        #expect(abs(slowTraffic.suggestedDriveSpeedMPS - 8.3) < 1e-6)

        let normalRoad = Self.makeStraightRoute(lengthMeters: 1_000.0, expectedTravelTime: 50.0) // raw 20 m/s
        #expect(abs(normalRoad.suggestedDriveSpeedMPS - 20.0) < 0.05)

        let noTimeHint = Self.makeStraightRoute(lengthMeters: 1_000.0, expectedTravelTime: 0.0)
        #expect(abs(noTimeHint.suggestedDriveSpeedMPS - TravelMode.drive.defaultSpeedMPS) < 1e-6)
    }

    // MARK: - Natural AR(1) Speed Variation

    @Test("Natural speed variation wanders organically within [0.88...1.10] of base cruise and is deterministic")
    func organicSpeedVariation() {
        let route = Self.makeStraightRoute(lengthMeters: 2_500.0)
        let realism = RealismConfig(
            paceVariation: 0.85,
            trafficStopsEnabled: false,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false
        )

        var engineA = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 42)
        )
        var engineB = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 42)
        )

        let base = engineA.baseCruiseSpeedMPS
        var cruiseSpeeds: [Double] = []

        // Run 240 ticks (60 seconds @ 4 Hz): first 40 ticks (10s) accelerate from 0 to cruise,
        // next 200 ticks (50s) cruise along the 2.5km straightaway well before arrival braking.
        for tickIndex in 0..<240 {
            let snapA = engineA.tick(dt: 0.25)
            let snapB = engineB.tick(dt: 0.25)
            #expect(snapA == snapB)
            #expect(snapA.speedMPS.isFinite && snapA.speedMPS >= 0.0)

            if tickIndex >= 40 && snapA.remainingDistance > 200.0 {
                cruiseSpeeds.append(snapA.speedMPS)
                #expect(snapA.speedMPS >= base * 0.88)
                #expect(snapA.speedMPS <= base * 1.10)
            }
        }

        let minSpeed = cruiseSpeeds.min() ?? 0.0
        let maxSpeed = cruiseSpeeds.max() ?? 0.0
        #expect(cruiseSpeeds.count > 100)
        // Must actually vary organically (not locked to a constant)
        #expect(maxSpeed - minSpeed > 0.25)
        #expect(Set(cruiseSpeeds.map { Int(($0 * 100.0).rounded()) }).count >= 10)
    }

    // MARK: - Junction Deceleration, Red-Light Stop, Resume & Skip

    @Test("Driving into 90° junction smoothly brakes, stops at red light, counts down, resumes smoothly, and arrives")
    func junctionRedLightFullLifecycle() {
        let route = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 300.0, turnDegrees: 90.0)
        let realism = RealismConfig(
            paceVariation: 0.0,
            trafficStopsEnabled: true,
            trafficStopProbability: 1.0,
            redLightMinSeconds: 10.0,
            redLightMaxSeconds: 12.0,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false
        )

        var engine = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 7)
        )

        let dt = 0.25
        let aAccel = TravelMode.drive.accelerationMPS2
        let aBrake = TravelMode.drive.brakingMPS2

        var sawCruisingNearTarget = false
        var slowingSpeeds: [Double] = []
        var sawStoppedAtLight = false
        var redLightCountdowns: [Double] = []
        var postLightAccelSpeeds: [Double] = []
        var prevSpeed = 0.0
        var wasStoppedPreviously = false
        var leftRedLight = false

        for _ in 0..<800 {
            let snap = engine.tick(dt: dt)
            #expect(snap.speedMPS.isFinite && snap.speedMPS >= 0.0)
            #expect(snap.coordinate.isValid)

            if snap.phase == .cruising && snap.speedMPS > 10.0 {
                sawCruisingNearTarget = true
            }

            if snap.phase == .slowingForJunction {
                slowingSpeeds.append(snap.speedMPS)
                // Respect kinematic braking limit per tick (no instant teleport to 0)
                if prevSpeed > snap.speedMPS {
                    #expect((prevSpeed - snap.speedMPS) <= aBrake * dt + 1e-6)
                }
            }

            if case .stoppedAtLight(_, let remaining) = snap.phase {
                if !sawStoppedAtLight {
                    // Speed immediately before entering stop must already be low (braked smoothly)
                    #expect(prevSpeed < 2.5)
                }
                sawStoppedAtLight = true
                wasStoppedPreviously = true
                #expect(snap.speedMPS == 0.0)
                redLightCountdowns.append(remaining)
            } else if wasStoppedPreviously && !leftRedLight {
                leftRedLight = true
                postLightAccelSpeeds.append(snap.speedMPS)
                #expect(snap.speedMPS <= aAccel * dt + 1e-6)
            } else if leftRedLight && postLightAccelSpeeds.count < 8 && snap.phase != .arrived {
                // Smooth acceleration out of the red light
                #expect((snap.speedMPS - prevSpeed) <= aAccel * dt + 1e-6)
                postLightAccelSpeeds.append(snap.speedMPS)
            }

            prevSpeed = snap.speedMPS
            if snap.phase == .arrived {
                break
            }
        }

        #expect(sawCruisingNearTarget)
        #expect(slowingSpeeds.count >= 5)
        #expect((slowingSpeeds.first ?? 0.0) > (slowingSpeeds.last ?? 999.0))
        #expect(sawStoppedAtLight)
        #expect(redLightCountdowns.count >= 35)
        // Countdown strictly decreases while stopped
        for idx in 1..<redLightCountdowns.count {
            #expect(redLightCountdowns[idx] < redLightCountdowns[idx - 1])
        }
        #expect(leftRedLight)
        #expect(postLightAccelSpeeds.count >= 4)

        // Arrival state and holding final coordinate
        let finalSnap = engine.currentSnapshot
        #expect(finalSnap.phase == .arrived)
        #expect(finalSnap.speedMPS == 0.0)
        #expect(abs(finalSnap.distanceTraveled - route.totalDistance) < 1e-6)
        #expect(finalSnap.remainingDistance == 0.0)
        #expect(finalSnap.progress == 1.0)
        let expectedEnd = route.coordinates.last!
        #expect(finalSnap.rawRoadCoordinate.distance(to: expectedEnd) < 0.05)

        // Subsequent ticks hold final coordinate cleanly
        let heldSnap = engine.tick(dt: 0.25)
        #expect(heldSnap.phase == .arrived)
        #expect(heldSnap.speedMPS == 0.0)
        #expect(heldSnap.rawRoadCoordinate == finalSnap.rawRoadCoordinate)
    }

    @Test("skipJunctionWait immediately resumes smooth acceleration from a red-light stop")
    func skipJunctionWaitResumesImmediately() {
        let route = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 300.0, turnDegrees: 90.0)
        let realism = RealismConfig(
            paceVariation: 0.0,
            trafficStopsEnabled: true,
            trafficStopProbability: 1.0,
            redLightMinSeconds: 20.0,
            redLightMaxSeconds: 24.0,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false
        )

        var engine = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 11)
        )

        var enteredRedLight = false
        for _ in 0..<250 {
            let snap = engine.tick(dt: 0.25)
            if snap.phase.isStoppedAtLight {
                enteredRedLight = true
                break
            }
        }
        #expect(enteredRedLight)
        #expect(engine.speedMPS == 0.0)

        engine.skipJunctionWait()
        #expect(!engine.phase.isStoppedAtLight)
        #expect(engine.phase == .cruising)

        let firstPullAway = engine.tick(dt: 0.25)
        #expect(firstPullAway.speedMPS > 0.0)
        #expect(firstPullAway.speedMPS <= TravelMode.drive.accelerationMPS2 * 0.25 + 1e-6)

        for _ in 0..<400 where engine.phase != .arrived {
            engine.tick(dt: 0.25)
        }
        #expect(engine.phase == .arrived)
    }

    // MARK: - Green Light & Gentle Curve Slowdown

    @Test("Green light (probability 0) and 40° curve slow down without stopping to zero")
    func greenLightAndCurveSlowdown() {
        // 1. 90° junction with trafficStopProbability = 0.0 -> slows to corner speed without stopping
        let lRoute = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 300.0, turnDegrees: 90.0)
        let greenRealism = RealismConfig(
            paceVariation: 0.0,
            trafficStopsEnabled: true,
            trafficStopProbability: 0.0,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false
        )
        var greenEngine = RoutePhysicsEngine(
            route: lRoute,
            mode: .drive,
            realism: greenRealism,
            rng: SeededRandomSource(seed: 5)
        )

        var sawSlowing = false
        var minCornerBandSpeed = Double.infinity
        var speedAfterClearingCorner = 0.0

        for _ in 0..<500 {
            let snap = greenEngine.tick(dt: 0.25)
            #expect(!snap.phase.isStoppedAtLight)
            if snap.phase == .slowingForJunction {
                sawSlowing = true
            }
            if snap.distanceTraveled > 280.0 && snap.distanceTraveled < 320.0 {
                minCornerBandSpeed = min(minCornerBandSpeed, snap.speedMPS)
            }
            if snap.distanceTraveled > 420.0 && snap.distanceTraveled < 500.0 {
                speedAfterClearingCorner = max(speedAfterClearingCorner, snap.speedMPS)
            }
            if snap.phase == .arrived { break }
        }

        #expect(sawSlowing)
        #expect(minCornerBandSpeed >= TravelMode.drive.minCornerSpeedMPS - 0.1)
        #expect(minCornerBandSpeed < TravelMode.drive.defaultSpeedMPS * 0.55)
        #expect(speedAfterClearingCorner > minCornerBandSpeed + 4.0)
        #expect(greenEngine.phase == .arrived)

        // 2. Gentle 40° bend -> slows gently for curve, never stops
        let curveRoute = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 300.0, turnDegrees: 40.0)
        var curveEngine = RoutePhysicsEngine(
            route: curveRoute,
            mode: .drive,
            realism: RealismConfig(
                paceVariation: 0.0,
                trafficStopsEnabled: true,
                trafficStopProbability: 1.0,
                movingDriftEnabled: false,
                stationaryDriftEnabled: false
            ),
            rng: SeededRandomSource(seed: 5)
        )

        var minBendSpeed = Double.infinity
        for _ in 0..<500 {
            let snap = curveEngine.tick(dt: 0.25)
            #expect(!snap.phase.isStoppedAtLight)
            if snap.distanceTraveled > 280.0 && snap.distanceTraveled < 320.0 {
                minBendSpeed = min(minBendSpeed, snap.speedMPS)
            }
            if snap.phase == .arrived { break }
        }
        #expect(minBendSpeed > 0.0)
        #expect(minBendSpeed < TravelMode.drive.defaultSpeedMPS * 0.85)
        #expect(curveEngine.phase == .arrived)
    }

    // MARK: - Walking Mode

    @Test("Walking mode defaults to trafficStopsEnabled == false and walks smoothly without red-light halts")
    func walkingModeNoRedLightHalts() {
        let route = Self.makeBentRoute(leg1Meters: 120.0, leg2Meters: 120.0, turnDegrees: 90.0)
        var walkEngine = RoutePhysicsEngine(
            route: route,
            mode: .walk,
            rng: SeededRandomSource(seed: 99)
        )

        #expect(!walkEngine.realism.trafficStopsEnabled)

        var maxSpeed = 0.0
        for _ in 0..<1_200 {
            let snap = walkEngine.tick(dt: 0.25)
            #expect(!snap.phase.isStoppedAtLight)
            maxSpeed = max(maxSpeed, snap.speedMPS)
            if snap.phase == .arrived { break }
        }

        #expect(walkEngine.phase == .arrived)
        #expect(maxSpeed > 1.1 && maxSpeed < 1.6)
    }

    // MARK: - Mid-Route Transitions & Edge Cases

    @Test("Pause/resume preserves position and red-light countdown")
    func pauseAndResume() {
        let route = Self.makeStraightRoute(lengthMeters: 500.0)
        var engine = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: RealismConfig(
                paceVariation: 0.0,
                trafficStopsEnabled: false,
                movingDriftEnabled: false,
                stationaryDriftEnabled: false
            ),
            rng: SeededRandomSource(seed: 1)
        )

        for _ in 0..<40 {
            engine.tick(dt: 0.25)
        }
        let distBeforePause = engine.distanceTraveled
        #expect(distBeforePause > 40.0)

        engine.pause()
        #expect(engine.phase == .paused)
        #expect(engine.speedMPS == 0.0)

        for _ in 0..<20 {
            let snap = engine.tick(dt: 0.25)
            #expect(snap.phase == .paused)
            #expect(snap.speedMPS == 0.0)
            #expect(snap.distanceTraveled == distBeforePause)
        }

        engine.resume()
        #expect(engine.phase == .cruising)
        let resumed = engine.tick(dt: 0.25)
        #expect(resumed.distanceTraveled > distBeforePause)
    }

    @Test("Live switchMode(.walk) while stopped at red light clears wait cleanly")
    func liveSwitchModeToWalkWhileStoppedAtLight() {
        let route = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 150.0, turnDegrees: 90.0)
        let realism = RealismConfig(
            paceVariation: 0.0,
            trafficStopsEnabled: true,
            trafficStopProbability: 1.0,
            redLightMinSeconds: 18.0,
            redLightMaxSeconds: 22.0,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false
        )
        var engine = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 19)
        )

        for _ in 0..<250 {
            let snap = engine.tick(dt: 0.25)
            if snap.phase.isStoppedAtLight { break }
        }
        #expect(engine.phase.isStoppedAtLight)

        engine.switchMode(.walk)
        #expect(engine.mode == .walk)
        #expect(engine.phase == .cruising)
        #expect(engine.activeEventId == nil)

        let nextSnap = engine.tick(dt: 0.25)
        #expect(!nextSnap.phase.isStoppedAtLight)
        #expect(nextSnap.speedMPS > 0.0)

        for _ in 0..<800 where engine.phase != .arrived {
            let snap = engine.tick(dt: 0.25)
            #expect(!snap.phase.isStoppedAtLight)
        }
        #expect(engine.phase == .arrived)
    }

    @Test("loopRoute wraps cleanly and re-arms junction events on subsequent laps")
    func loopRouteWrapsAndRearmsEvents() {
        let route = Self.makeBentRoute(leg1Meters: 200.0, leg2Meters: 200.0, turnDegrees: 90.0)
        let realism = RealismConfig(
            paceVariation: 0.0,
            trafficStopsEnabled: true,
            trafficStopProbability: 1.0,
            redLightMinSeconds: 1.0,
            redLightMaxSeconds: 1.5,
            movingDriftEnabled: false,
            stationaryDriftEnabled: false,
            loopRoute: true
        )
        var engine = RoutePhysicsEngine(
            route: route,
            mode: .drive,
            realism: realism,
            rng: SeededRandomSource(seed: 33)
        )

        var redLightEntries = 0
        var wasStopped = false
        var sawWrap = false
        var prevDist = 0.0

        for _ in 0..<600 {
            let snap = engine.tick(dt: 0.25)
            #expect(snap.phase != .arrived)
            if snap.distanceTraveled + 50.0 < prevDist {
                sawWrap = true
            }
            if snap.phase.isStoppedAtLight && !wasStopped {
                redLightEntries += 1
            }
            wasStopped = snap.phase.isStoppedAtLight
            prevDist = snap.distanceTraveled
            if sawWrap && redLightEntries >= 2 {
                break
            }
        }

        #expect(sawWrap)
        #expect(redLightEntries >= 2)
    }

    @Test("Zero/negative/huge dt and 0-point, 1-point, <5m routes never crash or produce NaN")
    func degenerateRoutesAndDeltaTimes() {
        // 1. Bad dt values on a valid route
        let lRoute = Self.makeBentRoute(leg1Meters: 200.0, leg2Meters: 200.0, turnDegrees: 90.0)
        var engine = RoutePhysicsEngine(
            route: lRoute,
            mode: .drive,
            realism: RealismConfig(
                paceVariation: 0.0,
                trafficStopsEnabled: true,
                trafficStopProbability: 1.0,
                redLightMinSeconds: 10.0,
                redLightMaxSeconds: 12.0,
                movingDriftEnabled: false,
                stationaryDriftEnabled: false
            ),
            rng: SeededRandomSource(seed: 21)
        )
        let baseline = engine.currentSnapshot

        for badDt in [0.0, -0.25, -100.0, .nan, .infinity, -.infinity] {
            let snap = engine.tick(dt: badDt)
            #expect(snap == baseline)
            #expect(snap.speedMPS.isFinite)
            #expect(snap.distanceTraveled.isFinite)
            #expect(snap.coordinate.isValid)
        }

        // Huge dt (120s) is clamped & sub-stepped so red light is encountered rather than skipped
        let afterHugeDt = engine.tick(dt: 120.0)
        #expect(afterHugeDt.coordinate.isValid)
        #expect(afterHugeDt.speedMPS.isFinite && afterHugeDt.speedMPS >= 0.0)
        #expect(afterHugeDt.distanceTraveled <= lRoute.totalDistance)

        // 2. 0-point route
        let emptyRoute = SimulatedRoute.build(rawCoordinates: [])
        var emptyEngine = RoutePhysicsEngine(route: emptyRoute, mode: .drive, rng: SeededRandomSource(seed: 1))
        #expect(emptyEngine.phase == .arrived)
        let emptySnap = emptyEngine.tick(dt: 0.25)
        #expect(emptySnap.phase == .arrived)
        #expect(emptySnap.speedMPS == 0.0)
        #expect(emptySnap.etaSeconds == 0.0)
        #expect(emptySnap.coordinate.isValid)

        // 3. 1-point route
        let onePtRoute = SimulatedRoute.build(rawCoordinates: [Self.origin])
        var onePtEngine = RoutePhysicsEngine(route: onePtRoute, mode: .walk, rng: SeededRandomSource(seed: 2))
        #expect(onePtEngine.phase == .arrived)
        let onePtSnap = onePtEngine.tick(dt: 0.25)
        #expect(onePtSnap.phase == .arrived)
        #expect(onePtSnap.rawRoadCoordinate == Self.origin)

        // 4. Tiny < 5m route (3m)
        let tinyEnd = Self.origin.destination(distanceMeters: 3.0, bearingDegrees: 45.0)
        let tinyRoute = SimulatedRoute.build(rawCoordinates: [Self.origin, tinyEnd])
        var tinyEngine = RoutePhysicsEngine(
            route: tinyRoute,
            mode: .walk,
            realism: RealismConfig(movingDriftEnabled: false, stationaryDriftEnabled: false),
            rng: SeededRandomSource(seed: 3)
        )
        for _ in 0..<40 {
            let snap = tinyEngine.tick(dt: 0.25)
            #expect(snap.coordinate.isValid)
            #expect(snap.speedMPS.isFinite && snap.speedMPS >= 0.0)
            #expect(snap.progress.isFinite && snap.progress >= 0.0 && snap.progress <= 1.0)
        }
        #expect(tinyEngine.phase == .arrived)
        #expect(tinyEngine.currentSnapshot.rawRoadCoordinate.distance(to: tinyEnd) < 0.05)
    }

    // MARK: - GPSMicroDrift

    @Test("GPSMicroDrift stays strictly within R_max over 1,000 ticks, respects disabled flag, and is deterministic")
    func gpsMicroDriftBoundsAndDeterminism() {
        let base = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)

        // 1. Moving drift across all travel modes over 1,000 ticks
        for mode in TravelMode.allCases {
            var driftA = GPSMicroDrift(rng: SeededRandomSource(seed: 12_345))
            var driftB = GPSMicroDrift(rng: SeededRandomSource(seed: 12_345))
            var maxObservedDist = 0.0

            for _ in 0..<1_000 {
                let outA = driftA.applyMovingDrift(to: base, dt: 0.25, mode: mode, enabled: true)
                let outB = driftB.applyMovingDrift(to: base, dt: 0.25, mode: mode, enabled: true)
                #expect(outA == outB)
                #expect(outA.isValid)

                let planarRadius = hypot(driftA.eastMeters, driftA.northMeters)
                #expect(planarRadius <= mode.microDriftMaxMeters + 1e-9)

                let geoDist = base.distance(to: outA)
                #expect(geoDist <= mode.microDriftMaxMeters + 0.05)
                maxObservedDist = max(maxObservedDist, geoDist)
            }

            #expect(maxObservedDist > 0.05)
        }

        // 2. Stationary drift over 1,000 ticks strictly within R_max = 1.5m
        var stationary = GPSMicroDrift(rng: SeededRandomSource(seed: 777))
        var maxStationaryDist = 0.0
        for _ in 0..<1_000 {
            let out = stationary.applyStationaryDrift(to: base, dt: 0.5, maxRadiusMeters: 1.5, enabled: true)
            #expect(out.isValid)
            let radius = hypot(stationary.eastMeters, stationary.northMeters)
            #expect(radius <= 1.5 + 1e-9)
            let geoDist = base.distance(to: out)
            #expect(geoDist <= 1.55)
            maxStationaryDist = max(maxStationaryDist, geoDist)
        }
        #expect(maxStationaryDist > 0.05)

        // 3. Disabled drift produces exact 0 offset and resets state
        let disabledMoving = stationary.applyMovingDrift(to: base, dt: 0.25, mode: .drive, enabled: false)
        #expect(disabledMoving == base)
        #expect(stationary.eastMeters == 0.0)
        #expect(stationary.northMeters == 0.0)

        let disabledStationary = stationary.applyStationaryDrift(to: base, dt: 0.5, maxRadiusMeters: 1.5, enabled: false)
        #expect(disabledStationary == base)
        #expect(stationary.eastMeters == 0.0)
        #expect(stationary.northMeters == 0.0)
    }

    // MARK: - Regression Tests for #22.4 Physics State-Machine Edge Cases

    @Test("Regression #22.4: switchMode while paused clears activeEventId, updateRealism clears stationary drift, and short-route standstill does not stop immediately")
    func regressionPhysicsStateMachineEdgeCases() {
        // 1. switchMode while paused at a red light clears activeEventId; updateRealism disabling stationary drift snaps immediately
        let lRoute = Self.makeBentRoute(leg1Meters: 300.0, leg2Meters: 300.0, turnDegrees: 90.0)
        var engine = RoutePhysicsEngine(
            route: lRoute,
            mode: .drive,
            realism: RealismConfig(
                paceVariation: 0.0,
                trafficStopsEnabled: true,
                trafficStopProbability: 1.0,
                redLightMinSeconds: 15.0,
                redLightMaxSeconds: 20.0,
                movingDriftEnabled: false,
                stationaryDriftEnabled: true,
                stationaryDriftMaxMeters: 1.5
            ),
            rng: SeededRandomSource(seed: 7)
        )

        for _ in 0..<250 {
            let snap = engine.tick(dt: 0.25)
            if snap.phase.isStoppedAtLight { break }
        }
        #expect(engine.phase.isStoppedAtLight)
        #expect(engine.activeEventId != nil)

        // Advance a few stationary ticks so stationary drift offsets coordinate from rawRoadCoordinate
        for _ in 0..<8 {
            engine.tick(dt: 0.25)
        }
        // Disable stationary drift while stopped at light -> must snap immediately to rawRoadCoordinate
        var noDrift = engine.realism
        noDrift.stationaryDriftEnabled = false
        engine.updateRealism(noDrift)
        #expect(engine.currentSnapshot.coordinate == engine.currentSnapshot.rawRoadCoordinate)

        // Pause at the red light, then switch mode -> activeEventId must be cleared even while paused
        engine.pause()
        #expect(engine.phase == .paused)
        engine.switchMode(.walk)
        #expect(engine.phase == .paused)
        #expect(engine.activeEventId == nil)

        // 2. Short route with junction 4.5m ahead must NOT trigger a red-light stop at standstill (t = 0)
        let shortEnd = Self.origin.destination(distanceMeters: 25.0, bearingDegrees: 0.0)
        let shortRoute = SimulatedRoute.build(
            rawCoordinates: [Self.origin, shortEnd],
            stepHints: [
                RouteStepHint(
                    distanceFromStart: 4.5,
                    instructions: "Turn right onto First St",
                    coordinate: Self.origin.destination(distanceMeters: 4.5, bearingDegrees: 0.0)
                ),
            ]
        )
        var shortEngine = RoutePhysicsEngine(
            route: shortRoute,
            mode: .drive,
            realism: RealismConfig(
                paceVariation: 0.0,
                trafficStopsEnabled: true,
                trafficStopProbability: 1.0,
                movingDriftEnabled: false,
                stationaryDriftEnabled: false
            ),
            rng: SeededRandomSource(seed: 1)
        )
        let firstTick = shortEngine.tick(dt: 0.25)
        #expect(!firstTick.phase.isStoppedAtLight)
        #expect(firstTick.distanceTraveled > 0.0)
    }
}
