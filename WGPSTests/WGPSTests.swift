import CoreLocation
import Foundation
import XCTest
@testable import WGPS
import WGPSCore

final class WGPSTests: XCTestCase {
    private var previousTunnelIP: String?

    override func setUp() {
        super.setUp()
        previousTunnelIP = UserDefaults.standard.string(forKey: TunnelConfig.defaultsKey)
    }

    override func tearDown() {
        if let previousTunnelIP {
            UserDefaults.standard.set(previousTunnelIP, forKey: TunnelConfig.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: TunnelConfig.defaultsKey)
        }
        super.tearDown()
    }

    // MARK: - Rebrand & Storage Keys

    func testLocalDevVPNReturnSchemeIsWGPS() {
        XCTAssertEqual(LocalDevVPN.enableURL.absoluteString, "localdevvpn://enable?scheme=wgps")
        XCTAssertEqual(LocalDevVPN.detectURL.absoluteString, "localdevvpn://")
    }

    func testTunnelConfigDefaultsAndCIDRNormalization() {
        XCTAssertEqual(TunnelConfig.defaultsKey, "wgps.targetDeviceIP")
        UserDefaults.standard.removeObject(forKey: TunnelConfig.defaultsKey)
        XCTAssertEqual(TunnelConfig.targetIP, "10.7.0.1")

        TunnelConfig.setTargetIP(" 10.7.0.5/32 ")
        XCTAssertEqual(TunnelConfig.targetIP, "10.7.0.5")
    }

    func testSavedPlaceKeysAndRoundTrip() {
        XCTAssertEqual(SavedPlace.favoritesKey, "wgps.favorites")
        XCTAssertEqual(SavedPlace.recentsKey, "wgps.recents")

        let key = "wgps.tests.savedPlaces.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let sample = [
            SavedPlace(name: "Cupertino", latitude: 37.3349, longitude: -122.0090),
            SavedPlace(name: "Ho Chi Minh City", latitude: 10.7769, longitude: 106.7009),
        ]
        SavedPlace.save(sample, key: key)
        XCTAssertEqual(SavedPlace.load(key: key), sample)
    }

    func testSavedRouteStorageKeyAndRoundTrip() {
        XCTAssertEqual(SavedRoute.storageKey, "wgps.savedRoutes")

        let key = "wgps.tests.savedRoutes.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let route = SavedRoute(
            name: "Downtown Loop",
            waypoints: [
                SavedWaypoint(name: "Start", coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)),
                SavedWaypoint(name: "End", coordinate: CLLocationCoordinate2D(latitude: 37.7849, longitude: -122.4094)),
            ],
            mode: .drive
        )
        SavedRoute.save([route], key: key)
        let loaded = SavedRoute.load(key: key)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "Downtown Loop")
        XCTAssertEqual(loaded.first?.mode, .drive)
        XCTAssertEqual(loaded.first?.waypoints.count, 2)
    }

    func testImportGPXNotificationNameRebranded() {
        XCTAssertEqual(Notification.Name.wgpsImportGPX.rawValue, "wgpsImportGPX")
    }

    func testAppBundleInfoRebranded() {
        let bundle = Bundle(for: PairCallbackBox.self)
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "WGPS")
        XCTAssertEqual(bundle.bundleIdentifier, "com.iannwendy.wgps")
    }

    // MARK: - LocationEngine Simulator Backend & FixedTeleportController Integration

    func testLocationEngineSimulatorBackendSetMoveAndClear() async {
        let engine = LocationEngine()
        let paris = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)
        let tokyo = GeoCoordinate(latitude: 35.65858, longitude: 139.74543)

        let initiallyActive = await engine.isSessionActive()
        XCTAssertFalse(initiallyActive)

        // Input validation guards
        let invalidCoord = await engine.set(
            coordinate: GeoCoordinate(latitude: 999.0, longitude: 0.0),
            pairingPath: "/tmp/test.plist",
            deviceIP: "10.7.0.1"
        )
        assertFailure(invalidCoord, expected: .invalidCoordinate)

        let missingPairing = await engine.set(
            coordinate: paris,
            pairingPath: "   ",
            deviceIP: "10.7.0.1"
        )
        assertFailure(missingPairing, expected: .missingPairing)

        let badIP = await engine.set(
            coordinate: paris,
            pairingPath: "/tmp/test.plist",
            deviceIP: "not-an-ip"
        )
        assertFailure(badIP, expected: .invalidIP)

        #if targetEnvironment(simulator)
        // Simulator backend stores active coordinate and supports seamless moves + clean clear
        let setResult = await engine.set(coordinate: paris, pairingPath: "/tmp/test.plist", deviceIP: "10.7.0.1")
        assertSuccess(setResult)
        let activeAfterSet = await engine.isSessionActive()
        let coordAfterSet = await engine.simulatedCoordinate
        XCTAssertTrue(activeAfterSet)
        XCTAssertEqual(coordAfterSet, paris)

        let moveResult = await engine.set(coordinate: tokyo, pairingPath: "/tmp/test.plist", deviceIP: "10.7.0.1")
        assertSuccess(moveResult)
        let coordAfterMove = await engine.simulatedCoordinate
        XCTAssertEqual(coordAfterMove, tokyo)

        let clearResult = await engine.clear()
        assertSuccess(clearResult)
        let activeAfterClear = await engine.isSessionActive()
        let coordAfterClear = await engine.simulatedCoordinate
        XCTAssertFalse(activeAfterClear)
        XCTAssertNil(coordAfterClear)

        // Repeated clear when already inactive succeeds cleanly
        let repeatClear = await engine.clear()
        assertSuccess(repeatClear)
        #endif
    }

    #if targetEnvironment(simulator)
    func testFixedTeleportControllerWithSimulatorLocationEngine() async {
        let engine = LocationEngine()
        let controller = FixedTeleportController(
            backend: engine,
            configuration: .init(pairingPath: "/tmp/sim.rppairing", deviceIP: "10.7.0.1")
        )

        let sf = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let nyc = GeoCoordinate(latitude: 40.7128, longitude: -74.0060)

        let first = await controller.teleport(to: sf)
        XCTAssertEqual(first, .success(sf))
        let stateAfterFirst = await controller.state
        XCTAssertEqual(stateAfterFirst, .spoofing)
        let epoch = await controller.sessionEpoch

        // Seamless move without stop
        let moved = await controller.teleport(to: nyc)
        XCTAssertEqual(moved, .success(nyc))
        let simCoord = await engine.simulatedCoordinate
        XCTAssertEqual(simCoord, nyc)

        // Clean stop resets state and blocks stale epoch ticks
        let stopped = await controller.stop()
        assertSuccess(stopped)
        let stateAfterStop = await controller.state
        XCTAssertEqual(stateAfterStop, .idle)

        let stale = await controller.streamCoordinate(sf, expectedEpoch: epoch)
        XCTAssertEqual(stale, .failure(.notActive))
        let activeAfterStale = await engine.isSessionActive()
        XCTAssertFalse(activeAfterStale)
    }
    #endif

    // MARK: - RouteBuilder & WGPSCore Integration

    func testRouteBuilderCustomRouteDetectsJunctionsAndExportsGPX() async throws {
        let start = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let corner = start.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
        let end = corner.destination(distanceMeters: 300.0, bearingDegrees: 90.0)

        // GeoCoordinate <-> CLLocationCoordinate2D bridge round-trip
        let clCoords = [start.clCoordinate, corner.clCoordinate, end.clCoordinate]
        XCTAssertEqual(clCoords[0].geoCoordinate.latitude, start.latitude, accuracy: 1e-9)
        XCTAssertEqual(clCoords[0].geoCoordinate.longitude, start.longitude, accuracy: 1e-9)

        let route = RouteBuilder.buildCustomRoute(coordinates: clCoords, expectedTravelTime: 45.0)
        XCTAssertGreaterThan(route.totalDistance, 595.0)
        XCTAssertLessThan(route.totalDistance, 605.0)
        XCTAssertGreaterThan(route.coordinates.count, 40)
        XCTAssertEqual(route.events.count, 1)
        XCTAssertEqual(route.events.first?.kind, .junction)
        XCTAssertEqual(route.events.first?.isStopCandidate, true)

        // GPX export -> parse round-trip
        let gpx = RouteBuilder.exportGPX(route: route, name: "WGPS Integration Test")
        XCTAssertTrue(gpx.contains(#"creator="WGPS""#))
        let parsed = try GPXCodec.parse(xmlString: gpx)
        XCTAssertEqual(parsed.name, "WGPS Integration Test")
        XCTAssertEqual(parsed.coordinates.count, route.coordinates.count)

        // Insufficient waypoints throws RouteBuilderError.insufficientWaypoints
        do {
            _ = try await RouteBuilder.buildRoadSnappedRoute(waypoints: [start.clCoordinate], mode: .drive)
            XCTFail("Expected RouteBuilderError.insufficientWaypoints")
        } catch let error as RouteBuilderError {
            XCTAssertEqual(error, .insufficientWaypoints)
        }
    }

    // MARK: - PairingValidator & PairingStore Integration

    @MainActor
    func testPairingValidatorAndPairingStoreIntegration() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wgps-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PairingStore(directoryURL: tempDir)
        XCTAssertFalse(store.hasPairingFile)
        XCTAssertFalse(store.hasPairing)
        XCTAssertNil(store.exportablePairingURL)

        // 1. Legacy USB lockdown plist must be rejected before persisting
        let lockdownPlist: [String: Any] = [
            "HostCertificate": Data([0x30, 0x82, 0x01]),
            "DeviceCertificate": Data([0x30, 0x82, 0x02]),
            "EscrowBag": Data([0xAA, 0xBB]),
        ]
        let lockdownData = try PropertyListSerialization.data(fromPropertyList: lockdownPlist, format: .xml, options: 0)
        XCTAssertTrue(PairingValidator.isLockdownPlist(lockdownData))

        XCTAssertThrowsError(try store.importData(lockdownData)) { error in
            XCTAssertEqual(error as? PairingValidationError, .lockdownPairingUnsupported)
        }
        XCTAssertFalse(store.hasPairingFile)
        XCTAssertNotNil(store.lastError)

        // 2. Valid RPPairing plist is validated, persisted, and exportable
        let validRP: [String: Any] = [
            "public_key": Data(repeating: 0x11, count: 32),
            "private_key": Data(repeating: 0x22, count: 32),
            "identifier": "WGPS-SIM-TEST",
            "hostname": "WGPS",
        ]
        let validData = try PropertyListSerialization.data(fromPropertyList: validRP, format: .xml, options: 0)
        let validated = try PairingValidator.validate(validData)
        XCTAssertEqual(validated.format, .xml)
        XCTAssertEqual(validated.identifier, "WGPS-SIM-TEST")

        try store.importData(validData)
        XCTAssertTrue(store.hasPairingFile)
        XCTAssertTrue(store.hasPairing)
        XCTAssertEqual(store.pairingInfo?.identifier, "WGPS-SIM-TEST")
        XCTAssertNotNil(store.exportablePairingURL)
        XCTAssertNil(store.lastError)

        store.clearPairing()
        XCTAssertFalse(store.hasPairingFile)
        XCTAssertNil(store.exportablePairingURL)
    }

    // MARK: - WGPSCore Parser & Physics Smoke Integration

    func testWGPSCoreCoordinateParserAndPhysicsIntegration() throws {
        let parsed = try XCTUnwrap(CoordinateParser.parse("https://maps.apple.com/?ll=48.85826,2.29449"))
        XCTAssertEqual(CoordinateParser.formatDecimal(parsed), "48.85826, 2.29449")
        XCTAssertNil(CoordinateParser.parse("91.0, 0.0"))

        let end = parsed.destination(distanceMeters: 200.0, bearingDegrees: 90.0)
        let route = SimulatedRoute.build(rawCoordinates: [parsed, end])
        var engine = RoutePhysicsEngine(
            route: route,
            mode: .walk,
            realism: RealismConfig(movingDriftEnabled: false, stationaryDriftEnabled: false),
            rng: SeededRandomSource(seed: 42)
        )
        for _ in 0..<800 where engine.phase != .arrived {
            let snap = engine.tick(dt: 0.25)
            XCTAssertTrue(snap.coordinate.isValid)
            XCTAssertGreaterThanOrEqual(snap.speedMPS, 0.0)
        }
        XCTAssertEqual(engine.phase, .arrived)
    }

    // MARK: - v1.1 Localization (en.lproj & vi.lproj) Integration

    func testBundledLocalizationResourcesAndLiveLanguageSwitching() throws {
        let previousLanguage = UserDefaults.standard.string(forKey: WGPSLanguage.defaultsKey)
        defer {
            if let previousLanguage {
                UserDefaults.standard.set(previousLanguage, forKey: WGPSLanguage.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: WGPSLanguage.defaultsKey)
            }
        }

        // Verify both en.lproj and vi.lproj bundles and their .strings tables are embedded in WGPS.app
        let enLprojPath = try XCTUnwrap(
            Bundle.main.path(forResource: "en", ofType: "lproj"),
            "Expected en.lproj bundle inside WGPS.app"
        )
        let viLprojPath = try XCTUnwrap(
            Bundle.main.path(forResource: "vi", ofType: "lproj"),
            "Expected vi.lproj bundle inside WGPS.app"
        )
        let enBundle = try XCTUnwrap(Bundle(path: enLprojPath))
        let viBundle = try XCTUnwrap(Bundle(path: viLprojPath))
        XCTAssertNotNil(enBundle.path(forResource: "Localizable", ofType: "strings"))
        XCTAssertNotNil(enBundle.path(forResource: "InfoPlist", ofType: "strings"))
        XCTAssertNotNil(viBundle.path(forResource: "Localizable", ofType: "strings"))
        XCTAssertNotNil(viBundle.path(forResource: "InfoPlist", ofType: "strings"))

        let synthesizedRightStep = NavigationStep(
            id: 1,
            startDistance: 200.0,
            stepDistance: 100.0,
            instruction: "Turn right",
            streetName: nil,
            maneuver: .right,
            coordinate: GeoCoordinate(latitude: 10.7769, longitude: 106.7009)
        )
        let verbatimMapKitStep = NavigationStep(
            id: 2,
            startDistance: 300.0,
            stepDistance: 150.0,
            instruction: "Rẽ phải vào đường Lê Lợi",
            streetName: "đường Lê Lợi",
            maneuver: .right,
            coordinate: GeoCoordinate(latitude: 10.7779, longitude: 106.7019)
        )

        // English mode
        UserDefaults.standard.set(WGPSLanguage.english.rawValue, forKey: WGPSLanguage.defaultsKey)
        XCTAssertEqual(L10n.currentLanguage, .english)
        XCTAssertEqual(L10n.preferredLanguageCode, "en")
        XCTAssertEqual(L10n.tr("map.action.teleport_here"), "Teleport here")
        XCTAssertNotEqual(L10n.tr("map.action.teleport_here"), "map.action.teleport_here")
        XCTAssertEqual(L10n.tr("chooser.start_navigation"), "Start Navigation")
        XCTAssertNotEqual(L10n.tr("chooser.start_navigation"), "chooser.start_navigation")
        XCTAssertEqual(L10n.tr("nav.directions_title"), "Directions")
        XCTAssertEqual(TravelMode.drive.localizedName, "Drive")
        XCTAssertEqual(SimulationPhase.cruising.localizedLabel, "On the move")
        XCTAssertEqual(L10n.formatETA(240.0), "4 min")
        XCTAssertEqual(synthesizedRightStep.localizedInstruction, "Turn right")
        XCTAssertEqual(verbatimMapKitStep.localizedInstruction, "Rẽ phải vào đường Lê Lợi")

        // Vietnamese mode
        UserDefaults.standard.set(WGPSLanguage.vietnamese.rawValue, forKey: WGPSLanguage.defaultsKey)
        XCTAssertEqual(L10n.currentLanguage, .vietnamese)
        XCTAssertEqual(L10n.preferredLanguageCode, "vi")
        XCTAssertEqual(L10n.tr("map.action.teleport_here"), "Dịch chuyển tới đây")
        XCTAssertNotEqual(L10n.tr("map.action.teleport_here"), "map.action.teleport_here")
        XCTAssertEqual(L10n.tr("chooser.start_navigation"), "Bắt đầu dẫn đường")
        XCTAssertNotEqual(L10n.tr("chooser.start_navigation"), "chooser.start_navigation")
        XCTAssertEqual(L10n.tr("nav.directions_title"), "Các bước chỉ đường")
        XCTAssertEqual(TravelMode.drive.localizedName, "Lái xe")
        XCTAssertEqual(SimulationPhase.cruising.localizedLabel, "Đang di chuyển")
        XCTAssertEqual(L10n.formatETA(240.0), "4 phút")
        XCTAssertEqual(synthesizedRightStep.localizedInstruction, "Rẽ phải")
        XCTAssertEqual(verbatimMapKitStep.localizedInstruction, "Rẽ phải vào đường Lê Lợi")
    }

    // MARK: - v1.1 Turn-by-Turn NavigationStepBuilder & RouteOption Integration

    func testNavigationStepBuilderBilingualInferenceAndMonotonicCountdown() throws {
        // Bilingual English & Vietnamese maneuver classification
        XCTAssertEqual(ManeuverKind.infer(from: "Turn right onto Market St"), .right)
        XCTAssertEqual(ManeuverKind.infer(from: "Keep left toward US-101"), .slightLeft)
        XCTAssertEqual(ManeuverKind.infer(from: "Enter the roundabout"), .roundabout)
        XCTAssertEqual(ManeuverKind.infer(from: "Make a U-turn"), .uTurn)
        XCTAssertEqual(ManeuverKind.infer(from: "You have arrived on the right"), .arrive)
        XCTAssertEqual(ManeuverKind.infer(from: "Continue straight onto Right Ave"), .straight)

        XCTAssertEqual(ManeuverKind.infer(from: "Rẽ trái vào đường Nguyễn Huệ"), .left)
        XCTAssertEqual(ManeuverKind.infer(from: "Rẽ sang phải vào Lê Lợi"), .right)
        XCTAssertEqual(ManeuverKind.infer(from: "Giữ bên trái"), .slightLeft)
        XCTAssertEqual(ManeuverKind.infer(from: "Đi vào vòng xoay"), .roundabout)
        XCTAssertEqual(ManeuverKind.infer(from: "Quay đầu"), .uTurn)
        XCTAssertEqual(ManeuverKind.infer(from: "Điểm đến ở bên phải của bạn"), .arrive)

        XCTAssertEqual(NavigationStepBuilder.extractStreetName(from: "Turn right onto Market St"), "Market St")
        XCTAssertEqual(NavigationStepBuilder.extractStreetName(from: "Rẽ trái vào đường Nguyễn Huệ"), "đường Nguyễn Huệ")

        // Build a 2-leg 600m route with Vietnamese & English step hints (including trailing arrival offset)
        let start = GeoCoordinate(latitude: 10.7769, longitude: 106.7009)
        let corner = start.destination(distanceMeters: 300.0, bearingDegrees: 0.0)
        let end = corner.destination(distanceMeters: 300.0, bearingDegrees: 90.0)

        let hints = [
            RouteStepHint(distanceFromStart: 0.0, instructions: "Đi về hướng Bắc trên đường Đồng Khởi", coordinate: start),
            RouteStepHint(distanceFromStart: 300.0, instructions: "Rẽ phải vào đường Lê Lợi", coordinate: corner),
            RouteStepHint(distanceFromStart: 585.0, instructions: "Điểm đến ở bên phải của bạn", coordinate: end),
        ]
        let route = SimulatedRoute.build(
            rawCoordinates: [start, corner, end],
            stepHints: hints,
            expectedTravelTime: 60.0,
            name: "Lê Lợi"
        )

        XCTAssertEqual(route.navigationSteps.count, 3)
        XCTAssertEqual(route.navigationSteps[0].maneuver, .straight)
        XCTAssertEqual(route.navigationSteps[1].maneuver, .right)
        XCTAssertEqual(route.navigationSteps[1].streetName, "đường Lê Lợi")
        XCTAssertEqual(route.navigationSteps[2].maneuver, .arrive)
        XCTAssertEqual(route.navigationSteps[2].startDistance, route.totalDistance, accuracy: 1e-6)

        // Verify monotonic countdown within each step and smooth progression to arrival
        var previousStepIndex = -1
        var previousDistance = Double.infinity
        let sampleDistances: [Double] = [0, 50, 150, 250, 295, 305, 420, 550, 588, 594, route.totalDistance]

        for traveled in sampleDistances {
            let progress = try XCTUnwrap(
                NavigationStepBuilder.progress(
                    for: route.navigationSteps,
                    atDistance: traveled,
                    totalDistance: route.totalDistance
                )
            )
            XCTAssertGreaterThanOrEqual(progress.currentStepIndex, previousStepIndex)
            if progress.currentStepIndex == previousStepIndex {
                XCTAssertLessThanOrEqual(
                    progress.distanceToManeuver,
                    previousDistance + 1e-6,
                    "Countdown must be monotonic within step \(progress.currentStepIndex) at traveled=\(traveled)"
                )
            }
            previousStepIndex = progress.currentStepIndex
            previousDistance = progress.distanceToManeuver
        }

        let arrivalProgress = try XCTUnwrap(
            NavigationStepBuilder.progress(
                for: route.navigationSteps,
                atDistance: route.totalDistance,
                totalDistance: route.totalDistance
            )
        )
        XCTAssertEqual(arrivalProgress.currentStep.maneuver, .arrive)
        XCTAssertEqual(arrivalProgress.distanceToManeuver, 0.0, accuracy: 1e-6)
        XCTAssertNil(arrivalProgress.nextStep)
        XCTAssertEqual(arrivalProgress.remainingStepsCount, 0)
    }

    func testRouteOptionLocalizationBadgesMidpointAndNoRoadGeometryError() {
        let previousLanguage = UserDefaults.standard.string(forKey: WGPSLanguage.defaultsKey)
        defer {
            if let previousLanguage {
                UserDefaults.standard.set(previousLanguage, forKey: WGPSLanguage.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: WGPSLanguage.defaultsKey)
            }
        }

        let start = GeoCoordinate(latitude: 10.7769, longitude: 106.7009)
        let end = start.destination(distanceMeters: 600.0, bearingDegrees: 90.0)
        let namedRoute = SimulatedRoute.build(rawCoordinates: [start, end], expectedTravelTime: 50.0, name: "Nguyễn Huệ")
        let unnamedRoute = SimulatedRoute.build(rawCoordinates: [start, end], expectedTravelTime: 55.0, name: "")

        let fastestOption = RouteOption(title: "Via Nguyễn Huệ", badge: "Fastest", route: namedRoute)
        let viFastestOption = RouteOption(title: "Qua Nguyễn Huệ", badge: "Nhanh nhất", route: namedRoute)
        let shortestOption = RouteOption(title: "Route 2", badge: "Shortest", route: unnamedRoute)
        let multiStopOption = RouteOption(title: "Route 1", badge: "Multi-stop", route: unnamedRoute)

        XCTAssertTrue(fastestOption.isFastestBadge)
        XCTAssertTrue(viFastestOption.isFastestBadge)
        XCTAssertFalse(shortestOption.isFastestBadge)
        XCTAssertFalse(multiStopOption.isFastestBadge)

        // Midpoint should sit halfway along the 600m route
        let midpointGeo = fastestOption.midpointCoordinate.geoCoordinate
        XCTAssertTrue(midpointGeo.isValid)
        XCTAssertEqual(start.distance(to: midpointGeo), namedRoute.totalDistance * 0.5, accuracy: 10.0)

        // English live localization of RouteOption & RouteBuilderError.noRoadGeometry
        UserDefaults.standard.set(WGPSLanguage.english.rawValue, forKey: WGPSLanguage.defaultsKey)
        XCTAssertEqual(fastestOption.localizedTitle, "Via Nguyễn Huệ")
        XCTAssertEqual(fastestOption.localizedBadge, "Fastest")
        XCTAssertEqual(shortestOption.localizedTitle, "Route 2")
        XCTAssertEqual(shortestOption.localizedBadge, "Shortest")
        XCTAssertEqual(multiStopOption.localizedBadge, "Multi-stop")

        let noRoadLeg0 = RouteBuilderError.noRoadGeometry(legIndex: 0)
        let noRoadLeg1 = RouteBuilderError.noRoadGeometry(legIndex: 1)
        XCTAssertEqual(noRoadLeg0, .noRoadGeometry(legIndex: 0))
        XCTAssertNotEqual(noRoadLeg0, noRoadLeg1)
        let enError = noRoadLeg0.errorDescription ?? ""
        XCTAssertTrue(enError.contains("leg 1"), "Expected localized English leg 1 message, got: \(enError)")
        XCTAssertNotEqual(enError, "error.route.no_road_geometry")

        // Vietnamese live localization of RouteOption & RouteBuilderError.noRoadGeometry
        UserDefaults.standard.set(WGPSLanguage.vietnamese.rawValue, forKey: WGPSLanguage.defaultsKey)
        XCTAssertEqual(fastestOption.localizedTitle, "Qua Nguyễn Huệ")
        XCTAssertEqual(fastestOption.localizedBadge, "Nhanh nhất")
        XCTAssertEqual(shortestOption.localizedTitle, "Tuyến 2")
        XCTAssertEqual(shortestOption.localizedBadge, "Ngắn nhất")
        XCTAssertEqual(multiStopOption.localizedBadge, "Nhiều điểm")
        XCTAssertTrue(fastestOption.isFastestBadge)

        let viError = noRoadLeg1.errorDescription ?? ""
        XCTAssertTrue(viError.contains("chặng 2"), "Expected localized Vietnamese chặng 2 message, got: \(viError)")
        XCTAssertNotEqual(viError, "error.route.no_road_geometry")
    }

    // MARK: - Result Helpers

    private func assertSuccess(
        _ result: Result<Void, LocationBackendError>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case .failure(let error) = result {
            XCTFail("Expected .success(()), got .failure(\(error))", file: file, line: line)
        }
    }

    private func assertFailure(
        _ result: Result<Void, LocationBackendError>,
        expected: LocationBackendError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch result {
        case .success:
            XCTFail("Expected .failure(\(expected)), got .success(())", file: file, line: line)
        case .failure(let actual):
            XCTAssertEqual(actual, expected, file: file, line: line)
        }
    }
}
