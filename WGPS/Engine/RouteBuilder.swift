import CoreLocation
import Foundation
import MapKit
import WGPSCore

enum RouteBuilderError: LocalizedError, Equatable {
    case insufficientWaypoints
    case invalidCoordinate
    case noRouteFound(legIndex: Int)
    case noRoadGeometry(legIndex: Int)

    var errorDescription: String? {
        switch self {
        case .insufficientWaypoints:
            return "Add at least a start and destination waypoint to build a route."
        case .invalidCoordinate:
            return "One or more route waypoints have invalid coordinates."
        case .noRouteFound(let legIndex):
            return "No road route could be found for leg \(legIndex + 1)."
        case .noRoadGeometry(let legIndex):
            return "No real road route found for leg \(legIndex + 1). Move the pin closer to a road."
        }
    }
}

extension TravelMode {
    var mkTransportType: MKDirectionsTransportType {
        prefersAutomobileRouting ? .automobile : .walking
    }
}

enum RouteBuilder {
    private static let minWaypointSeparationMeters: Double = 1.0
    private static let duplicateDistanceToleranceMeters: Double = 25.0
    private static let duplicateMidpointToleranceMeters: Double = 30.0
    private static let shortestBadgeDeltaMeters: Double = 50.0
    private static let minRoadPolylineLengthMeters: Double = 1e-3

    private struct CandidateRoute {
        let route: SimulatedRoute
        let trimmedName: String
        let normalizedName: String
        let advisoryNotices: [String]
        let midpoint: GeoCoordinate
        let sortableTravelTime: TimeInterval
    }

    /// Builds up to `maxAlternatives` real-road route options using Apple MapKit `MKDirections`.
    /// - For 2 distinct waypoints (A -> B), requests alternate routes, deduplicates near-identical
    ///   candidates, sorts fastest-first, and assigns `"Fastest"` / `"Shortest"` badges.
    /// - For 3+ distinct waypoints, runs sequential legs with strict real-road geometry enforcement
    ///   and returns a single `"Multi-stop"` option.
    /// Never falls back to straight-line segments when road geometry is missing.
    static func buildRoadSnappedAlternatives(
        waypoints: [CLLocationCoordinate2D],
        mode: TravelMode,
        maxAlternatives: Int = 3
    ) async throws -> [RouteOption] {
        guard waypoints.count >= 2 else {
            throw RouteBuilderError.insufficientWaypoints
        }

        let geoWaypoints = waypoints.map(\.geoCoordinate)
        guard geoWaypoints.allSatisfy(\.isValid) else {
            throw RouteBuilderError.invalidCoordinate
        }

        var distinctWaypoints: [CLLocationCoordinate2D] = []
        distinctWaypoints.reserveCapacity(waypoints.count)
        for coord in waypoints {
            if let last = distinctWaypoints.last,
               last.geoCoordinate.distance(to: coord.geoCoordinate) < minWaypointSeparationMeters {
                continue
            }
            distinctWaypoints.append(coord)
        }

        guard distinctWaypoints.count >= 2 else {
            throw RouteBuilderError.insufficientWaypoints
        }

        let limit = max(1, maxAlternatives)
        if distinctWaypoints.count == 2 {
            return try await buildTwoPointAlternatives(
                from: distinctWaypoints[0],
                to: distinctWaypoints[1],
                mode: mode,
                maxAlternatives: limit
            )
        } else {
            let option = try await buildMultiStopOption(
                waypoints: distinctWaypoints,
                mode: mode
            )
            return [option]
        }
    }

    /// Builds a single road-snapped `SimulatedRoute` by delegating to `buildRoadSnappedAlternatives`
    /// and returning the primary (fastest) option.
    static func buildRoadSnappedRoute(
        waypoints: [CLLocationCoordinate2D],
        mode: TravelMode
    ) async throws -> SimulatedRoute {
        let options = try await buildRoadSnappedAlternatives(
            waypoints: waypoints,
            mode: mode,
            maxAlternatives: 1
        )
        guard let first = options.first else {
            throw RouteBuilderError.noRouteFound(legIndex: 0)
        }
        return first.route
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

    // MARK: - Two-Point Alternatives & Multi-Stop Builders

    private static func buildTwoPointAlternatives(
        from start: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: TravelMode,
        maxAlternatives: Int
    ) async throws -> [RouteOption] {
        try Task.checkCancellation()

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = mode.mkTransportType
        request.requestsAlternateRoutes = true

        let response = try await calculateDirections(for: request)
        try Task.checkCancellation()

        guard !response.routes.isEmpty else {
            throw RouteBuilderError.noRouteFound(legIndex: 0)
        }

        var candidates: [CandidateRoute] = []
        candidates.reserveCapacity(response.routes.count)

        for mkRoute in response.routes {
            let extractedCoords = extractCoordinates(from: mkRoute.polyline)
            guard extractedCoords.count >= 2,
                  PolylineMath.totalDistance(of: extractedCoords) > minRoadPolylineLengthMeters else {
                continue
            }

            let stepHints = extractStepHints(
                from: mkRoute,
                legCoordinates: extractedCoords,
                accumulatedDistanceOffset: 0.0
            )
            let trimmedName = mkRoute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeExpectedTime = (mkRoute.expectedTravelTime.isFinite && mkRoute.expectedTravelTime > 0.0)
                ? mkRoute.expectedTravelTime
                : 0.0

            let simulatedRoute = SimulatedRoute.build(
                rawCoordinates: extractedCoords,
                stepHints: stepHints,
                expectedTravelTime: safeExpectedTime,
                resampleSpacing: 8.0,
                name: trimmedName
            )
            guard simulatedRoute.coordinates.count >= 2 else {
                continue
            }

            let midpoint = PolylineMath.interpolate(
                along: simulatedRoute.coordinates,
                cumulativeDistances: simulatedRoute.cumulativeDistances,
                atDistance: simulatedRoute.totalDistance * 0.5
            ).coordinate
            let sortableTime: TimeInterval
            if mode == .drive && safeExpectedTime > 0.0 {
                sortableTime = safeExpectedTime
            } else {
                sortableTime = simulatedRoute.totalDistance / max(0.5, mode.defaultSpeedMPS)
            }

            candidates.append(
                CandidateRoute(
                    route: simulatedRoute,
                    trimmedName: trimmedName,
                    normalizedName: trimmedName.precomposedStringWithCanonicalMapping.lowercased(),
                    advisoryNotices: deduplicatedNotices(mkRoute.advisoryNotices),
                    midpoint: midpoint,
                    sortableTravelTime: sortableTime
                )
            )
        }

        guard !candidates.isEmpty else {
            throw RouteBuilderError.noRoadGeometry(legIndex: 0)
        }

        // Sort fastest first (tie-break by shorter distance) before deduplication so the best variant wins.
        candidates.sort { lhs, rhs in
            if abs(lhs.sortableTravelTime - rhs.sortableTravelTime) > 1e-6 {
                return lhs.sortableTravelTime < rhs.sortableTravelTime
            }
            return lhs.route.totalDistance < rhs.route.totalDistance
        }

        var uniqueCandidates: [CandidateRoute] = []
        uniqueCandidates.reserveCapacity(candidates.count)
        for candidate in candidates {
            let isDuplicate = uniqueCandidates.contains { existing in
                abs(existing.route.totalDistance - candidate.route.totalDistance) <= duplicateDistanceToleranceMeters
                    && existing.normalizedName == candidate.normalizedName
                    && existing.midpoint.distance(to: candidate.midpoint) <= duplicateMidpointToleranceMeters
            }
            if !isDuplicate {
                uniqueCandidates.append(candidate)
            }
        }

        let selected = Array(uniqueCandidates.prefix(maxAlternatives))
        let fastestDistance = selected[0].route.totalDistance

        var shortestAlternateIndex: Int?
        var shortestDistance = fastestDistance - shortestBadgeDeltaMeters
        for idx in 1..<selected.count {
            let candidateDistance = selected[idx].route.totalDistance
            if candidateDistance < shortestDistance {
                shortestDistance = candidateDistance
                shortestAlternateIndex = idx
            }
        }

        return selected.enumerated().map { idx, candidate in
            let title = candidate.trimmedName.isEmpty
                ? "Route \(idx + 1)"
                : "Via \(candidate.trimmedName)"
            let badge: String?
            if idx == 0 {
                badge = "Fastest"
            } else if idx == shortestAlternateIndex {
                badge = "Shortest"
            } else {
                badge = nil
            }
            return RouteOption(
                title: title,
                badge: badge,
                route: candidate.route,
                advisoryNotices: candidate.advisoryNotices
            )
        }
    }

    private static func buildMultiStopOption(
        waypoints: [CLLocationCoordinate2D],
        mode: TravelMode
    ) async throws -> RouteOption {
        var mergedCoordinates: [GeoCoordinate] = []
        var stepHints: [RouteStepHint] = []
        var accumulatedDistanceOffset: Double = 0.0
        var totalExpectedTravelTime: TimeInterval = 0.0
        var uniqueRoadNames: [String] = []
        var seenRoadNames: Set<String> = []
        var rawAdvisoryNotices: [String] = []

        for legIndex in 0..<(waypoints.count - 1) {
            try Task.checkCancellation()

            let legStart = waypoints[legIndex]
            let legEnd = waypoints[legIndex + 1]

            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: legStart))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: legEnd))
            request.transportType = mode.mkTransportType
            request.requestsAlternateRoutes = false

            let response = try await calculateDirections(for: request)
            try Task.checkCancellation()

            guard let mkRoute = response.routes.first else {
                throw RouteBuilderError.noRouteFound(legIndex: legIndex)
            }

            let extractedLegCoords = extractCoordinates(from: mkRoute.polyline)
            guard extractedLegCoords.count >= 2,
                  PolylineMath.totalDistance(of: extractedLegCoords) > minRoadPolylineLengthMeters else {
                throw RouteBuilderError.noRoadGeometry(legIndex: legIndex)
            }

            let gapDistance: Double
            if let lastMerged = mergedCoordinates.last, let firstLeg = extractedLegCoords.first {
                let gap = lastMerged.distance(to: firstLeg)
                gapDistance = gap >= minWaypointSeparationMeters ? gap : 0.0
            } else {
                gapDistance = 0.0
            }

            let rawLegHints = extractStepHints(
                from: mkRoute,
                legCoordinates: extractedLegCoords,
                accumulatedDistanceOffset: accumulatedDistanceOffset + gapDistance
            )
            let isIntermediateLeg = legIndex < (waypoints.count - 2)
            let legHints = isIntermediateLeg
                ? rawLegHints.filter { ManeuverKind.infer(from: $0.instructions) != .arrive }
                : rawLegHints
            stepHints.append(contentsOf: legHints)

            appendLegCoordinates(extractedLegCoords, into: &mergedCoordinates)
            accumulatedDistanceOffset = PolylineMath.totalDistance(of: mergedCoordinates)

            if mkRoute.expectedTravelTime.isFinite && mkRoute.expectedTravelTime > 0.0 {
                totalExpectedTravelTime += mkRoute.expectedTravelTime
            }

            let trimmedName = mkRoute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty
                && seenRoadNames.insert(trimmedName.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                uniqueRoadNames.append(trimmedName)
            }

            rawAdvisoryNotices.append(contentsOf: mkRoute.advisoryNotices)
        }

        guard mergedCoordinates.count >= 2 else {
            throw RouteBuilderError.noRoadGeometry(legIndex: 0)
        }

        let combinedRoadName = uniqueRoadNames.joined(separator: " → ")
        let simulatedRoute = SimulatedRoute.build(
            rawCoordinates: mergedCoordinates,
            stepHints: stepHints,
            expectedTravelTime: totalExpectedTravelTime,
            resampleSpacing: 8.0,
            name: combinedRoadName
        )
        guard simulatedRoute.coordinates.count >= 2 else {
            throw RouteBuilderError.noRoadGeometry(legIndex: 0)
        }

        let title = combinedRoadName.isEmpty ? "Route 1" : "Via \(combinedRoadName)"
        return RouteOption(
            title: title,
            badge: "Multi-stop",
            route: simulatedRoute,
            advisoryNotices: deduplicatedNotices(rawAdvisoryNotices)
        )
    }

    // MARK: - Helpers

    private static func calculateDirections(
        for request: MKDirections.Request
    ) async throws -> MKDirections.Response {
        try Task.checkCancellation()
        let directions = MKDirections(request: request)
        return try await withTaskCancellationHandler {
            try await directions.calculate()
        } onCancel: {
            directions.cancel()
        }
    }

    private static func extractStepHints(
        from mkRoute: MKRoute,
        legCoordinates: [GeoCoordinate],
        accumulatedDistanceOffset: Double
    ) -> [RouteStepHint] {
        let legCumDist = PolylineMath.cumulativeDistances(for: legCoordinates)
        let legPolylineLength = legCumDist.last ?? 0.0
        let stepDistanceSum = mkRoute.steps.reduce(0.0) { partial, step in
            (step.distance.isFinite && step.distance > 0.0) ? (partial + step.distance) : partial
        }
        let scaleDenominator: Double
        if stepDistanceSum > 1.0 {
            scaleDenominator = stepDistanceSum
        } else if mkRoute.distance > 1.0 {
            scaleDenominator = mkRoute.distance
        } else {
            scaleDenominator = 0.0
        }
        let distanceScale: Double = (scaleDenominator > 1.0 && legPolylineLength > 1.0)
            ? (legPolylineLength / scaleDenominator)
            : 1.0

        var hints: [RouteStepHint] = []
        hints.reserveCapacity(mkRoute.steps.count)

        var legStepOffset: Double = 0.0
        for step in mkRoute.steps {
            let instructions = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawScaledOffset = legStepOffset * distanceScale
            let scaledOffset = min(
                legPolylineLength,
                max(0.0, rawScaledOffset.isFinite ? rawScaledOffset : 0.0)
            )
            let stepCoord = firstCoordinate(of: step.polyline)
                ?? PolylineMath.interpolate(
                    along: legCoordinates,
                    cumulativeDistances: legCumDist,
                    atDistance: scaledOffset
                ).coordinate

            if !instructions.isEmpty && stepCoord.isValid {
                hints.append(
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
        return hints
    }

    private static func deduplicatedNotices(_ rawNotices: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for notice in rawNotices {
            let trimmed = notice.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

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
