import Foundation
import Testing
@testable import WGPSCore

@Suite("GeoCoordinate & PolylineMath")
struct GeoCoordinateAndPolylineTests {

    // MARK: - GeoCoordinate Validation

    @Test("Valid and invalid coordinate bounds")
    func coordinateValidation() {
        #expect(GeoCoordinate(latitude: 0.0, longitude: 0.0).isValid)
        #expect(GeoCoordinate(latitude: 90.0, longitude: 180.0).isValid)
        #expect(GeoCoordinate(latitude: -90.0, longitude: -180.0).isValid)
        #expect(GeoCoordinate(latitude: 48.85826, longitude: 2.29449).isValid)

        #expect(!GeoCoordinate(latitude: 90.0001, longitude: 0.0).isValid)
        #expect(!GeoCoordinate(latitude: -90.0001, longitude: 0.0).isValid)
        #expect(!GeoCoordinate(latitude: 0.0, longitude: 180.0001).isValid)
        #expect(!GeoCoordinate(latitude: 0.0, longitude: -180.0001).isValid)
        #expect(!GeoCoordinate(latitude: .nan, longitude: 0.0).isValid)
        #expect(!GeoCoordinate(latitude: 0.0, longitude: .infinity).isValid)
        #expect(!GeoCoordinate(latitude: -.infinity, longitude: 0.0).isValid)
    }

    // MARK: - Haversine Distances

    @Test("Known city-pair Haversine distances and antimeridian crossing")
    func haversineKnownDistances() {
        let newYork = GeoCoordinate(latitude: 40.7128, longitude: -74.0060)
        let london = GeoCoordinate(latitude: 51.5074, longitude: -0.1278)
        let nyToLondon = newYork.distance(to: london)
        #expect(abs(nyToLondon - 5_570_222.0) < 15_000.0)
        #expect(abs(london.distance(to: newYork) - nyToLondon) < 1e-6)

        let paris = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)
        let tokyo = GeoCoordinate(latitude: 35.65858, longitude: 139.74543)
        let parisToTokyo = paris.distance(to: tokyo)
        #expect(abs(parisToTokyo - 9_712_000.0) < 25_000.0)

        // 1 degree along the equator = pi * R / 180 ≈ 111,194.9 m
        let eq0 = GeoCoordinate(latitude: 0.0, longitude: 0.0)
        let eq1 = GeoCoordinate(latitude: 0.0, longitude: 1.0)
        let expectedOneDegree = GeoCoordinate.earthRadiusMeters * .pi / 180.0
        #expect(abs(eq0.distance(to: eq1) - expectedOneDegree) < 1.0)

        // Crossing antimeridian (179.5° E to 179.5° W is 1°, not 359°)
        let westSide = GeoCoordinate(latitude: 0.0, longitude: 179.5)
        let eastSide = GeoCoordinate(latitude: 0.0, longitude: -179.5)
        #expect(abs(westSide.distance(to: eastSide) - expectedOneDegree) < 1.0)

        // Identical and invalid points return exact 0 without NaN
        #expect(paris.distance(to: paris) == 0.0)
        #expect(paris.distance(to: GeoCoordinate(latitude: .nan, longitude: 0.0)) == 0.0)
        #expect(GeoCoordinate(latitude: 999.0, longitude: 0.0).distance(to: paris) == 0.0)
    }

    // MARK: - Bearing & Angle Wraparound

    @Test("Cardinal bearings and antimeridian wraparound")
    func bearingAccuracy() {
        let origin = GeoCoordinate(latitude: 0.0, longitude: 0.0)
        let north = GeoCoordinate(latitude: 1.0, longitude: 0.0)
        let east = GeoCoordinate(latitude: 0.0, longitude: 1.0)
        let south = GeoCoordinate(latitude: -1.0, longitude: 0.0)
        let west = GeoCoordinate(latitude: 0.0, longitude: -1.0)

        #expect(abs(origin.bearing(to: north) - 0.0) < 1e-6)
        #expect(abs(origin.bearing(to: east) - 90.0) < 1e-6)
        #expect(abs(origin.bearing(to: south) - 180.0) < 1e-6)
        #expect(abs(origin.bearing(to: west) - 270.0) < 1e-6)

        // Antimeridian wraparound bearings
        let acrossEastStart = GeoCoordinate(latitude: 0.0, longitude: 179.5)
        let acrossEastEnd = GeoCoordinate(latitude: 0.0, longitude: -179.5)
        #expect(abs(acrossEastStart.bearing(to: acrossEastEnd) - 90.0) < 1e-4)
        #expect(abs(acrossEastEnd.bearing(to: acrossEastStart) - 270.0) < 1e-4)

        // Identical & invalid bearings return 0
        #expect(origin.bearing(to: origin) == 0.0)
        #expect(origin.bearing(to: GeoCoordinate(latitude: .nan, longitude: 0.0)) == 0.0)
    }

    @Test("shortestAngleDelta handles 0/360 wraparound cleanly")
    func shortestAngleDeltaWraparound() {
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 350.0, to: 10.0) - 20.0) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 10.0, to: 350.0) - (-20.0)) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 359.5, to: 0.5) - 1.0) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 0.5, to: 359.5) - (-1.0)) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 90.0, to: 180.0) - 90.0) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 180.0, to: 90.0) - (-90.0)) < 1e-9)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 0.0, to: 180.0)) == 180.0)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 720.0, to: 15.0) - 15.0) < 1e-9)
        #expect(GeoCoordinate.shortestAngleDelta(from: 45.0, to: 45.0) == 0.0)
        #expect(GeoCoordinate.shortestAngleDelta(from: .nan, to: 10.0) == 0.0)
        #expect(GeoCoordinate.shortestAngleDelta(from: 10.0, to: .infinity) == 0.0)
    }

    @Test("normalizeBearing and normalizeLongitude bounds")
    func normalizationHelpers() {
        #expect(GeoCoordinate.normalizeBearing(0.0) == 0.0)
        #expect(GeoCoordinate.normalizeBearing(360.0) == 0.0)
        #expect(abs(GeoCoordinate.normalizeBearing(-90.0) - 270.0) < 1e-9)
        #expect(abs(GeoCoordinate.normalizeBearing(725.0) - 5.0) < 1e-9)
        #expect(GeoCoordinate.normalizeBearing(.nan) == 0.0)

        #expect(abs(GeoCoordinate.normalizeLongitude(190.0) - (-170.0)) < 1e-9)
        #expect(abs(GeoCoordinate.normalizeLongitude(-190.0) - 170.0) < 1e-9)
        #expect(GeoCoordinate.normalizeLongitude(180.0) == 180.0)
        #expect(GeoCoordinate.normalizeLongitude(.infinity) == 0.0)
    }

    // MARK: - Destination Round-Trip & Small-Scale Offsets

    @Test("Destination round-trip preserves distance and bearing")
    func destinationRoundTrip() {
        let start = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let bearings: [Double] = [0.0, 37.5, 90.0, 135.0, 180.0, 225.0, 270.0, 315.0]
        let distance = 2_500.0

        for bearing in bearings {
            let dest = start.destination(distanceMeters: distance, bearingDegrees: bearing)
            #expect(dest.isValid)
            #expect(abs(start.distance(to: dest) - distance) < 0.05)
            #expect(abs(GeoCoordinate.shortestAngleDelta(from: bearing, to: start.bearing(to: dest))) < 0.01)
        }

        // Negative distance travels in opposite bearing
        let reverse = start.destination(distanceMeters: -500.0, bearingDegrees: 90.0)
        #expect(abs(start.distance(to: reverse) - 500.0) < 0.05)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 270.0, to: start.bearing(to: reverse))) < 0.01)

        // Zero and non-finite inputs safely return self
        #expect(start.destination(distanceMeters: 0.0, bearingDegrees: 45.0) == start)
        #expect(start.destination(distanceMeters: .nan, bearingDegrees: 45.0) == start)
        #expect(start.destination(distanceMeters: 100.0, bearingDegrees: .infinity) == start)
    }

    @Test("offsetMeters small-scale tangent accuracy and polar fallback")
    func offsetMetersAccuracy() {
        let paris = GeoCoordinate(latitude: 48.85826, longitude: 2.29449)

        let east100 = paris.offsetMeters(east: 100.0, north: 0.0)
        #expect(abs(paris.distance(to: east100) - 100.0) < 0.2)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 90.0, to: paris.bearing(to: east100))) < 0.1)

        let north100 = paris.offsetMeters(east: 0.0, north: 100.0)
        #expect(abs(paris.distance(to: north100) - 100.0) < 0.2)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 0.0, to: paris.bearing(to: north100))) < 0.1)

        let diag = paris.offsetMeters(east: -30.0, north: 40.0)
        #expect(abs(paris.distance(to: diag) - 50.0) < 0.2)
        let expectedBearing = GeoCoordinate.normalizeBearing(atan2(-30.0, 40.0) * 180.0 / .pi)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: expectedBearing, to: paris.bearing(to: diag))) < 0.2)

        // Near North Pole fallback must never divide by zero or produce NaN
        let nearPole = GeoCoordinate(latitude: 89.9999999, longitude: 10.0)
        let poleOffset = nearPole.offsetMeters(east: 5.0, north: -5.0)
        #expect(poleOffset.isValid)
        #expect(poleOffset.latitude.isFinite && poleOffset.longitude.isFinite)

        // Zero and NaN offsets return self
        #expect(paris.offsetMeters(east: 0.0, north: 0.0) == paris)
        #expect(paris.offsetMeters(east: .nan, north: 10.0) == paris)
    }

    // MARK: - PolylineMath

    @Test("PolylineMath.resample enforces spacing and preserves corners")
    func polylineResampling() {
        let start = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let corner = start.destination(distanceMeters: 100.0, bearingDegrees: 0.0)
        let end = corner.destination(distanceMeters: 100.0, bearingDegrees: 90.0)

        let resampled = PolylineMath.resample([start, corner, end], spacingMeters: 8.0)
        #expect(resampled.count >= 25)
        #expect(resampled.first == start)
        #expect(resampled.last == end)

        for idx in 1..<resampled.count {
            let seg = resampled[idx - 1].distance(to: resampled[idx])
            #expect(seg.isFinite && seg > 0.0 && seg <= 8.05)
        }

        // Exact corner vertex must be preserved in resampled output
        let minCornerDist = resampled.map { $0.distance(to: corner) }.min() ?? .infinity
        #expect(minCornerDist < 0.05)

        // Total distance stays within tight tolerance of 200m
        let total = PolylineMath.totalDistance(of: resampled)
        #expect(abs(total - 200.0) < 0.5)
    }

    @Test("PolylineMath.interpolate endpoints, midpoints, and bearings")
    func polylineInterpolation() {
        let a = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let b = a.destination(distanceMeters: 200.0, bearingDegrees: 0.0)
        let c = b.destination(distanceMeters: 200.0, bearingDegrees: 90.0)
        let coords = [a, b, c]
        let cum = PolylineMath.cumulativeDistances(for: coords)
        let total = cum.last ?? 0.0

        // Start & negative clamp
        let atStart = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: 0.0)
        #expect(atStart.coordinate == a)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 0.0, to: atStart.bearing)) < 0.1)
        #expect(atStart.segmentIndex == 0)

        let beforeStart = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: -50.0)
        #expect(beforeStart.coordinate == a)

        // Midpoint of first leg (100m North)
        let midLeg1 = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: 100.0)
        let expectedMid1 = a.destination(distanceMeters: 100.0, bearingDegrees: 0.0)
        #expect(midLeg1.coordinate.distance(to: expectedMid1) < 0.5)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 0.0, to: midLeg1.bearing)) < 0.1)
        #expect(midLeg1.segmentIndex == 0)

        // Midpoint of second leg (300m total = 100m East of corner)
        let midLeg2 = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: 300.0)
        let expectedMid2 = b.destination(distanceMeters: 100.0, bearingDegrees: 90.0)
        #expect(midLeg2.coordinate.distance(to: expectedMid2) < 0.5)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 90.0, to: midLeg2.bearing)) < 0.1)
        #expect(midLeg2.segmentIndex == 1)

        // End & beyond-end clamp
        let atEnd = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: total)
        #expect(atEnd.coordinate == c)
        #expect(abs(GeoCoordinate.shortestAngleDelta(from: 90.0, to: atEnd.bearing)) < 0.1)

        let beyondEnd = PolylineMath.interpolate(along: coords, cumulativeDistances: cum, atDistance: total + 500.0)
        #expect(beyondEnd.coordinate == c)
    }

    @Test("PolylineMath.nearestDistanceAlongPolyline projects points accurately")
    func polylineNearestProjection() throws {
        let a = GeoCoordinate(latitude: 37.7749, longitude: -122.4194)
        let b = a.destination(distanceMeters: 200.0, bearingDegrees: 0.0)
        let coords = PolylineMath.resample([a, b], spacingMeters: 10.0)
        let cum = PolylineMath.cumulativeDistances(for: coords)

        // Target 120m north and 15m east of polyline
        let onLine = a.destination(distanceMeters: 120.0, bearingDegrees: 0.0)
        let offsetTarget = onLine.offsetMeters(east: 15.0, north: 0.0)

        let projection = try #require(
            PolylineMath.nearestDistanceAlongPolyline(
                for: offsetTarget,
                coordinates: coords,
                cumulativeDistances: cum
            )
        )
        #expect(abs(projection.distance - 120.0) < 1.0)
        #expect(abs(projection.crossTrackMeters - 15.0) < 0.5)
    }

    @Test("Empty, single-point, duplicate-point, and non-finite polyline resilience")
    func degeneratePolylineResilience() {
        let point = GeoCoordinate(latitude: 10.7769, longitude: 106.7009)

        // Empty polyline
        #expect(PolylineMath.cumulativeDistances(for: []).isEmpty)
        #expect(PolylineMath.totalDistance(of: []) == 0.0)
        #expect(PolylineMath.resample([]).isEmpty)
        let emptyInterp = PolylineMath.interpolate(along: [], cumulativeDistances: [], atDistance: 10.0)
        #expect(emptyInterp.coordinate.isValid)
        #expect(emptyInterp.bearing.isFinite)
        #expect(PolylineMath.nearestDistanceAlongPolyline(for: point, coordinates: [], cumulativeDistances: []) == nil)

        // Single point
        #expect(PolylineMath.cumulativeDistances(for: [point]) == [0.0])
        #expect(PolylineMath.totalDistance(of: [point]) == 0.0)
        #expect(PolylineMath.resample([point]) == [point])
        let singleInterp = PolylineMath.interpolate(along: [point], cumulativeDistances: [0.0], atDistance: 50.0)
        #expect(singleInterp.coordinate == point)
        #expect(singleInterp.bearing == 0.0)

        // Duplicate consecutive points & invalid points mixed in
        let duplicates = [
            point,
            point,
            GeoCoordinate(latitude: .nan, longitude: 0.0),
            point,
        ]
        let resampledDups = PolylineMath.resample(duplicates, spacingMeters: 8.0)
        #expect(resampledDups == [point])
        let dupCum = PolylineMath.cumulativeDistances(for: [point, point, point])
        #expect(dupCum == [0.0, 0.0, 0.0])
        let dupInterp = PolylineMath.interpolate(along: [point, point, point], cumulativeDistances: dupCum, atDistance: .nan)
        #expect(dupInterp.coordinate == point)
        #expect(dupInterp.bearing.isFinite)

        // Non-finite targetDistance on a valid line
        let b = point.destination(distanceMeters: 50.0, bearingDegrees: 90.0)
        let validInterpNaN = PolylineMath.interpolate(along: [point, b], cumulativeDistances: [0.0, 50.0], atDistance: .nan)
        #expect(validInterpNaN.coordinate.isValid)
        #expect(validInterpNaN.bearing.isFinite)

        // Regression #22.7: Tiny spacingMeters must never overflow or OOM (safely floored to >= 0.5m)
        let tinySpacing = PolylineMath.resample([point, b], spacingMeters: 1e-9)
        #expect(tinySpacing.count >= 2 && tinySpacing.count <= 200)
        #expect(tinySpacing.first == point)
        #expect(tinySpacing.last == b)
    }
}
