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
