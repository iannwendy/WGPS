import CoreLocation
import Foundation
import MapKit
import WGPSCore

enum RouteBuilderError: LocalizedError, Equatable {
    case insufficientWaypoints
    case invalidCoordinate
    case noRouteFound(legIndex: Int)

    var errorDescription: String? {
        switch self {
        case .insufficientWaypoints:
            return "Add at least a start and destination waypoint to build a route."
        case .invalidCoordinate:
            return "One or more route waypoints have invalid coordinates."
        case .noRouteFound(let legIndex):
            return "No road route could be found for leg \(legIndex + 1)."
        }
    }
}

extension TravelMode {
    var mkTransportType: MKDirectionsTransportType {
        prefersAutomobileRouting ? .automobile : .walking
    }
}

enum RouteBuilder {
    /// Builds a road-snapped multi-stop `SimulatedRoute` by running sequential `MKDirections`
    /// requests across adjacent waypoint pairs, merging polylines, accumulating step distance
    /// offsets for junction detection, and delegating to `WGPSCore.SimulatedRoute.build(...)`.
    static func buildRoadSnappedRoute(
        waypoints: [CLLocationCoordinate2D],
        mode: TravelMode
    ) async throws -> SimulatedRoute {
        guard waypoints.count >= 2 else {
            throw RouteBuilderError.insufficientWaypoints
        }

        let geoWaypoints = waypoints.map(\.geoCoordinate)
        guard geoWaypoints.allSatisfy(\.isValid) else {
            throw RouteBuilderError.invalidCoordinate
        }

        var mergedCoordinates: [GeoCoordinate] = []
        var stepHints: [RouteStepHint] = []
        var accumulatedDistanceOffset: Double = 0.0
        var totalExpectedTravelTime: TimeInterval = 0.0

        for legIndex in 0..<(waypoints.count - 1) {
            try Task.checkCancellation()

            let legStart = waypoints[legIndex]
            let legEnd = waypoints[legIndex + 1]
            if legStart.geoCoordinate.distance(to: legEnd.geoCoordinate) < 1.0 {
                continue
            }

            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: legStart))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: legEnd))
            request.transportType = mode.prefersAutomobileRouting ? .automobile : .walking
            request.requestsAlternateRoutes = false

            let directions = MKDirections(request: request)
            let response = try await directions.calculate()
            try Task.checkCancellation()

            guard let route = response.routes.first else {
                throw RouteBuilderError.noRouteFound(legIndex: legIndex)
            }

            let extractedLegCoords = extractCoordinates(from: route.polyline)
            let legCoordinates = extractedLegCoords.count >= 2
                ? extractedLegCoords
                : [legStart.geoCoordinate, legEnd.geoCoordinate]

            let legCumDist = PolylineMath.cumulativeDistances(for: legCoordinates)
            let legPolylineLength = legCumDist.last ?? 0.0
            let distanceScale: Double = (route.distance > 1.0 && legPolylineLength > 1.0)
                ? (legPolylineLength / route.distance)
                : 1.0

            var legStepOffset: Double = 0.0
            for step in route.steps {
                let instructions = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                let scaledOffset = legStepOffset * distanceScale
                let stepCoord = firstCoordinate(of: step.polyline)
                    ?? PolylineMath.interpolate(
                        along: legCoordinates,
                        cumulativeDistances: legCumDist,
                        atDistance: scaledOffset
                    ).coordinate

                if !instructions.isEmpty && stepCoord.isValid {
                    stepHints.append(
                        RouteStepHint(
                            distanceFromStart: accumulatedDistanceOffset + scaledOffset,
                            instructions: instructions,
                            coordinate: stepCoord
                        )
                    )
                }

                if step.distance.isFinite && step.distance > 0.0 {
                    legStepOffset += step.distance
                }
            }

            appendLegCoordinates(legCoordinates, into: &mergedCoordinates)
            accumulatedDistanceOffset = PolylineMath.totalDistance(of: mergedCoordinates)

            if route.expectedTravelTime.isFinite && route.expectedTravelTime > 0.0 {
                totalExpectedTravelTime += route.expectedTravelTime
            }
        }

        guard mergedCoordinates.count >= 2 else {
            throw RouteBuilderError.insufficientWaypoints
        }

        return SimulatedRoute.build(
            rawCoordinates: mergedCoordinates,
            stepHints: stepHints,
            expectedTravelTime: totalExpectedTravelTime
        )
    }

    /// Builds a `SimulatedRoute` from custom coordinates (GPX tracks or user-drawn paths)
    /// while still resampling and running polyline chord curvature curve/junction detection.
    static func buildCustomRoute(
        coordinates: [CLLocationCoordinate2D],
        expectedTravelTime: TimeInterval = 0
    ) -> SimulatedRoute {
        let geoCoordinates = coordinates.map(\.geoCoordinate)
        return SimulatedRoute.build(
            rawCoordinates: geoCoordinates,
            stepHints: [],
            expectedTravelTime: expectedTravelTime
        )
    }

    /// Parses a GPX file URL (handling security-scoped access) via `WGPSCore.GPXCodec`.
    static func parseGPX(from url: URL) throws -> GPXTrack {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try WGPSCore.GPXCodec.parse(data: data)
    }

    /// Exports a `SimulatedRoute` to a GPX 1.1 XML string via `WGPSCore.GPXCodec`.
    static func exportGPX(route: SimulatedRoute, name: String = "WGPS Route") -> String {
        WGPSCore.GPXCodec.export(route.coordinates, name: name)
    }

    // MARK: - Helpers

    private static func extractCoordinates(from polyline: MKPolyline) -> [GeoCoordinate] {
        let count = polyline.pointCount
        guard count > 0 else { return [] }
        var coords = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: count)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
        return coords.map(\.geoCoordinate).filter(\.isValid)
    }

    private static func firstCoordinate(of polyline: MKPolyline) -> GeoCoordinate? {
        guard polyline.pointCount > 0 else { return nil }
        var coord = CLLocationCoordinate2D()
        polyline.getCoordinates(&coord, range: NSRange(location: 0, length: 1))
        let geo = coord.geoCoordinate
        return geo.isValid ? geo : nil
    }

    private static func appendLegCoordinates(_ leg: [GeoCoordinate], into merged: inout [GeoCoordinate]) {
        guard !leg.isEmpty else { return }
        if let lastMerged = merged.last, let firstLeg = leg.first, lastMerged.distance(to: firstLeg) < 1.0 {
            merged.append(contentsOf: leg.dropFirst())
        } else {
            merged.append(contentsOf: leg)
        }
    }
}
