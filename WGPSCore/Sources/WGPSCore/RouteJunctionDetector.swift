import Foundation

/// Pure-Swift representation of a routing turn step (e.g. extracted from `MKRoute.Step`)
/// without requiring any MapKit dependency inside `WGPSCore`.
public struct RouteStepHint: Equatable, Codable, Sendable {
    public let distanceFromStart: Double
    public let instructions: String
    public let coordinate: GeoCoordinate

    public init(distanceFromStart: Double, instructions: String, coordinate: GeoCoordinate) {
        self.distanceFromStart = distanceFromStart.isFinite ? max(0.0, distanceFromStart) : 0.0
        self.instructions = instructions
        self.coordinate = coordinate
    }
}

/// Classification of a detected route slowdown or stop feature.
public enum RouteEventKind: String, Codable, Sendable, Equatable {
    case curve
    case junction
}

/// A detected turn, curve, or intersection along a resampled `SimulatedRoute`.
public struct RouteEvent: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let distance: Double
    public let coordinate: GeoCoordinate
    public let kind: RouteEventKind
    public let turnAngleDegrees: Double
    public let cornerSpeedRatio: Double
    public let isStopCandidate: Bool

    public init(
        id: Int,
        distance: Double,
        coordinate: GeoCoordinate,
        kind: RouteEventKind,
        turnAngleDegrees: Double,
        cornerSpeedRatio: Double,
        isStopCandidate: Bool
    ) {
        self.id = id
        self.distance = distance
        self.coordinate = coordinate
        self.kind = kind
        self.turnAngleDegrees = turnAngleDegrees
        self.cornerSpeedRatio = cornerSpeedRatio
        self.isStopCandidate = isStopCandidate
    }
}

/// Preprocessed road-snapped route ready for deterministic physics simulation.
public struct SimulatedRoute: Equatable, Codable, Sendable {
    public let coordinates: [GeoCoordinate]
    public let cumulativeDistances: [Double]
    public let totalDistance: Double
    public let expectedTravelTime: TimeInterval
    public let events: [RouteEvent]
    public let suggestedDriveSpeedMPS: Double
    public let name: String
    public let navigationSteps: [NavigationStep]

    public init(
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double,
        expectedTravelTime: TimeInterval,
        events: [RouteEvent],
        suggestedDriveSpeedMPS: Double,
        name: String = "",
        navigationSteps: [NavigationStep] = []
    ) {
        self.coordinates = coordinates
        self.cumulativeDistances = cumulativeDistances
        self.totalDistance = totalDistance
        self.expectedTravelTime = expectedTravelTime
        self.events = events
        self.suggestedDriveSpeedMPS = suggestedDriveSpeedMPS
        self.name = name
        self.navigationSteps = navigationSteps
    }

    private enum CodingKeys: String, CodingKey {
        case coordinates
        case cumulativeDistances
        case totalDistance
        case expectedTravelTime
        case events
        case suggestedDriveSpeedMPS
        case name
        case navigationSteps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.coordinates = try container.decode([GeoCoordinate].self, forKey: .coordinates)
        self.cumulativeDistances = try container.decode([Double].self, forKey: .cumulativeDistances)
        self.totalDistance = try container.decode(Double.self, forKey: .totalDistance)
        self.expectedTravelTime = try container.decode(TimeInterval.self, forKey: .expectedTravelTime)
        self.events = try container.decode([RouteEvent].self, forKey: .events)
        self.suggestedDriveSpeedMPS = try container.decode(Double.self, forKey: .suggestedDriveSpeedMPS)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.navigationSteps = try container.decodeIfPresent([NavigationStep].self, forKey: .navigationSteps) ?? []
    }

    /// Builds a resampled `SimulatedRoute` with cumulative distances, smart drive speed hint,
    /// dual-source detected curves and junctions, and turn-by-turn navigation steps.
    public static func build(
        rawCoordinates: [GeoCoordinate],
        stepHints: [RouteStepHint] = [],
        expectedTravelTime: TimeInterval = 0.0,
        resampleSpacing: Double = 8.0,
        name: String = ""
    ) -> SimulatedRoute {
        let validRaw = rawCoordinates.filter(\.isValid)
        let resampled = PolylineMath.resample(validRaw, spacingMeters: resampleSpacing)
        let cumDist = PolylineMath.cumulativeDistances(for: resampled)
        let total = cumDist.last ?? 0.0

        let safeExpectedTime = (expectedTravelTime.isFinite && expectedTravelTime > 0.0)
            ? expectedTravelTime
            : 0.0

        let suggestedDrive: Double
        if safeExpectedTime > 0.0 && total > 0.0 {
            let routeAverage = total / safeExpectedTime
            suggestedDrive = min(30.5, max(8.3, routeAverage))
        } else {
            suggestedDrive = TravelMode.drive.defaultSpeedMPS
        }

        let events = RouteJunctionDetector.detectEvents(
            coordinates: resampled,
            cumulativeDistances: cumDist,
            stepHints: stepHints
        )

        let navigationSteps = NavigationStepBuilder.buildSteps(
            from: stepHints,
            coordinates: resampled,
            cumulativeDistances: cumDist,
            events: events
        )

        return SimulatedRoute(
            coordinates: resampled,
            cumulativeDistances: cumDist,
            totalDistance: total,
            expectedTravelTime: safeExpectedTime,
            events: events,
            suggestedDriveSpeedMPS: suggestedDrive,
            name: name,
            navigationSteps: navigationSteps
        )
    }
}

/// Dual-source route curve and junction detector combining routing step hints and 18m chord curvature.
public enum RouteJunctionDetector {
    /// Standard chord window (meters) before and after each candidate vertex.
    public static let chordWindowMeters: Double = 18.0
    /// Minimum distance separation (meters) below which nearby events merge into one representative feature.
    public static let deduplicationRadiusMeters: Double = 25.0
    /// Margin (meters) from route start and end where route-step start/arrive instructions are skipped.
    public static let endpointExclusionMeters: Double = 15.0

    /// Unicode word-bounded pattern matching English and Vietnamese navigation turn/intersection keywords
    /// without matching street names like "Wright St", "Turnberry Ln", or "Crossroad Ave".
    private static let junctionKeywordPattern =
        #"(?<![\p{L}\p{N}])(?:turn|left|right|roundabout|rotary|traffic\s+circle|intersection|junction|merge|exit|ramp|u-?turn|keep\s+left|keep\s+right|fork|cross|traffic\s+light|signal|stop\s+sign|rẽ\s+trái|rẽ\s+phải|rẽ\s+sang\s+trái|rẽ\s+sang\s+phải|rẽ\s+ngoặt\s+sang\s+trái|rẽ\s+ngoặt\s+sang\s+phải|rẽ\s+gắt\s+sang\s+trái|rẽ\s+gắt\s+sang\s+phải|rẽ\s+nhẹ\s+sang\s+trái|rẽ\s+nhẹ\s+sang\s+phải|quẹo\s+trái|quẹo\s+phải|vòng\s+xoay|vòng\s+xuyến|bùng\s+binh|quay\s+đầu|nhập\s+làn|lối\s+ra|giao\s+lộ|ngã\s+tư|ngã\s+ba|chếch\s+sang\s+trái|chếch\s+sang\s+phải|giữ\s+làn\s+trái|giữ\s+làn\s+phải|giữ\s+bên\s+trái|giữ\s+bên\s+phải|đi\s+về\s+phía\s+bên\s+trái|đi\s+về\s+phía\s+bên\s+phải)(?![\p{L}\p{N}])"#

    /// ASCII-folded Vietnamese multi-word fallback for unaccented junction instructions.
    private static let junctionVietnameseASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:re\s+trai|re\s+phai|re\s+sang\s+trai|re\s+sang\s+phai|re\s+ngoat\s+sang\s+trai|re\s+ngoat\s+sang\s+phai|re\s+gat\s+sang\s+trai|re\s+gat\s+sang\s+phai|re\s+nhe\s+sang\s+trai|re\s+nhe\s+sang\s+phai|queo\s+trai|queo\s+phai|vong\s+xoay|vong\s+xuyen|bung\s+binh|quay\s+dau|nhap\s+lan|loi\s+ra|giao\s+lo|nga\s+tu|nga\s+ba|chech\s+sang\s+trai|chech\s+sang\s+phai|giu\s+lan\s+trai|giu\s+lan\s+phai|giu\s+ben\s+trai|giu\s+ben\s+phai|di\s+ve\s+phia\s+ben\s+trai|di\s+ve\s+phia\s+ben\s+phai)(?![\p{L}\p{N}])"#

    /// Unicode word-bounded pattern matching English and Vietnamese start/arrival instructions (including
    /// Apple MapKit's "The destination is on your right", "You have arrived on the right",
    /// "Arrive at destination on the left", and "Điểm đến ở bên phải của bạn").
    private static let arrivalInstructionPattern =
        #"(?<![\p{L}\p{N}])(?:arrive|arrived|arrives|arriving|arrival|destination|điểm\s+đến|đến\s+nơi|tới\s+nơi)(?![\p{L}\p{N}])"#

    /// ASCII-folded Vietnamese multi-word fallback for unaccented arrival instructions.
    private static let arrivalVietnameseASCIIPattern =
        #"(?<![\p{L}\p{N}])(?:diem\s+den|den\s+noi|toi\s+noi)(?![\p{L}\p{N}])"#

    private struct Candidate {
        var distance: Double
        var coordinate: GeoCoordinate
        var kind: RouteEventKind
        var turnAngleDegrees: Double
        var isStopCandidate: Bool
        var fromStepHint: Bool
    }

    /// Detects merged, deduplicated curve and junction events sorted by ascending route distance.
    public static func detectEvents(
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        stepHints: [RouteStepHint] = []
    ) -> [RouteEvent] {
        guard coordinates.count >= 2 else { return [] }
        let cumDist = cumulativeDistances.count == coordinates.count
            ? cumulativeDistances
            : PolylineMath.cumulativeDistances(for: coordinates)

        guard let totalDistance = cumDist.last, totalDistance > 10.0 else {
            return []
        }

        let effectiveChord = totalDistance < 40.0
            ? min(chordWindowMeters, max(4.0, totalDistance * 0.25))
            : chordWindowMeters

        var candidates: [Candidate] = []

        // Source 1: Routing step hints (e.g. MKRoute.Step boundaries).
        let exclusion = min(endpointExclusionMeters, totalDistance * 0.15)
        for hint in stepHints {
            guard let mappedDistance = mapStepHintDistance(
                hint,
                coordinates: coordinates,
                cumulativeDistances: cumDist,
                totalDistance: totalDistance
            ) else {
                continue
            }

            // Skip route start and final arrival boundaries.
            guard mappedDistance >= exclusion && mappedDistance <= totalDistance - exclusion else {
                continue
            }

            let normalizedInstructions = TextMatcher.normalizeNFC(hint.instructions)
            if isPureStartOrArrivalInstruction(normalizedInstructions) {
                continue
            }

            let localAngle = chordTurnAngle(
                atDistance: mappedDistance,
                chordMeters: effectiveChord,
                coordinates: coordinates,
                cumulativeDistances: cumDist,
                totalDistance: totalDistance
            )

            let hasKeyword = containsJunctionKeyword(normalizedInstructions)
            if hasKeyword || localAngle >= 25.0 {
                let interpolated = PolylineMath.interpolate(
                    along: coordinates,
                    cumulativeDistances: cumDist,
                    atDistance: mappedDistance
                )
                candidates.append(
                    Candidate(
                        distance: mappedDistance,
                        coordinate: interpolated.coordinate,
                        kind: .junction,
                        turnAngleDegrees: localAngle,
                        isStopCandidate: true,
                        fromStepHint: true
                    )
                )
            }
        }

        // Source 2: Polyline chord curvature (works identically for MapKit routes, GPX imports, and drawn paths).
        for idx in 1..<(coordinates.count - 1) {
            let d = cumDist[idx]
            guard d >= effectiveChord && d <= totalDistance - effectiveChord else {
                continue
            }

            let angle = chordTurnAngle(
                atDistance: d,
                chordMeters: effectiveChord,
                coordinates: coordinates,
                cumulativeDistances: cumDist,
                totalDistance: totalDistance
            )

            if angle >= 55.0 {
                candidates.append(
                    Candidate(
                        distance: d,
                        coordinate: coordinates[idx],
                        kind: .junction,
                        turnAngleDegrees: angle,
                        isStopCandidate: true,
                        fromStepHint: false
                    )
                )
            } else if angle >= 30.0 {
                candidates.append(
                    Candidate(
                        distance: d,
                        coordinate: coordinates[idx],
                        kind: .curve,
                        turnAngleDegrees: angle,
                        isStopCandidate: false,
                        fromStepHint: false
                    )
                )
            }
        }

        guard !candidates.isEmpty else { return [] }
        candidates.sort { $0.distance < $1.distance }

        // Deduplicate within 25m, preserving `isStopCandidate == true` and the sharper turn angle.
        var merged: [Candidate] = []
        for candidate in candidates {
            if let last = merged.last, abs(candidate.distance - last.distance) <= deduplicationRadiusMeters {
                merged[merged.count - 1] = mergeCandidates(last, candidate)
            } else {
                merged.append(candidate)
            }
        }

        return merged.enumerated().map { index, item in
            RouteEvent(
                id: index,
                distance: item.distance,
                coordinate: item.coordinate,
                kind: item.kind,
                turnAngleDegrees: item.turnAngleDegrees,
                cornerSpeedRatio: cornerSpeedRatio(for: item.kind, turnAngleDegrees: item.turnAngleDegrees),
                isStopCandidate: item.isStopCandidate
            )
        }
    }

    /// Computes cornering speed ratio (`0.22...0.75`) per Mirrage curvature curve.
    public static func cornerSpeedRatio(for kind: RouteEventKind, turnAngleDegrees angle: Double) -> Double {
        let safeAngle = angle.isFinite ? max(0.0, angle) : 0.0
        switch kind {
        case .curve:
            let t = min(1.0, max(0.0, (safeAngle - 30.0) / 25.0))
            return lerp(0.75, 0.45, t)
        case .junction:
            if safeAngle >= 55.0 {
                let t = min(1.0, max(0.0, (safeAngle - 55.0) / 55.0))
                return lerp(0.45, 0.22, t)
            } else if safeAngle >= 30.0 {
                let t = min(1.0, max(0.0, (safeAngle - 30.0) / 25.0))
                return lerp(0.75, 0.45, t)
            } else {
                return 0.75
            }
        }
    }

    // MARK: - Private Helpers

    private static func mapStepHintDistance(
        _ hint: RouteStepHint,
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double
    ) -> Double? {
        let hasValidHintDist = hint.distanceFromStart.isFinite
            && hint.distanceFromStart > 0.0
            && hint.distanceFromStart < totalDistance

        if hint.coordinate.isValid {
            // If hint distance matches polyline geometry closely, prefer it (handles self-intersecting / looped routes).
            if hasValidHintDist {
                let atHintDist = PolylineMath.interpolate(
                    along: coordinates,
                    cumulativeDistances: cumulativeDistances,
                    atDistance: hint.distanceFromStart
                ).coordinate
                if atHintDist.distance(to: hint.coordinate) <= 35.0 {
                    return hint.distanceFromStart
                }
            }

            if let nearest = PolylineMath.nearestDistanceAlongPolyline(
                for: hint.coordinate,
                coordinates: coordinates,
                cumulativeDistances: cumulativeDistances
            ), nearest.crossTrackMeters <= 40.0 {
                return nearest.distance
            }
        }

        return hasValidHintDist ? hint.distanceFromStart : nil
    }

    private static func chordTurnAngle(
        atDistance distance: Double,
        chordMeters: Double,
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        totalDistance: Double
    ) -> Double {
        let prevDist = max(0.0, distance - chordMeters)
        let nextDist = min(totalDistance, distance + chordMeters)
        guard distance - prevDist >= 1.0 && nextDist - distance >= 1.0 else {
            return 0.0
        }

        let pPrev = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: prevDist
        ).coordinate
        let pCurr = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: distance
        ).coordinate
        let pNext = PolylineMath.interpolate(
            along: coordinates,
            cumulativeDistances: cumulativeDistances,
            atDistance: nextDist
        ).coordinate

        guard pPrev.distance(to: pCurr) >= 0.5 && pCurr.distance(to: pNext) >= 0.5 else {
            return 0.0
        }

        let inBearing = pPrev.bearing(to: pCurr)
        let outBearing = pCurr.bearing(to: pNext)
        return abs(GeoCoordinate.shortestAngleDelta(from: inBearing, to: outBearing))
    }

    private static func mergeCandidates(_ lhs: Candidate, _ rhs: Candidate) -> Candidate {
        let isStop = lhs.isStopCandidate || rhs.isStopCandidate
        let kind: RouteEventKind = (lhs.kind == .junction || rhs.kind == .junction || isStop) ? .junction : .curve
        let maxAngle = max(lhs.turnAngleDegrees, rhs.turnAngleDegrees)

        // Pick representative position: prefer sharper curvature peak; tie-break by stop candidate / step hint.
        let primary: Candidate
        if abs(rhs.turnAngleDegrees - lhs.turnAngleDegrees) > 1.0 {
            primary = rhs.turnAngleDegrees > lhs.turnAngleDegrees ? rhs : lhs
        } else if rhs.isStopCandidate != lhs.isStopCandidate {
            primary = rhs.isStopCandidate ? rhs : lhs
        } else if rhs.fromStepHint != lhs.fromStepHint {
            primary = rhs.fromStepHint ? rhs : lhs
        } else {
            primary = lhs
        }

        return Candidate(
            distance: primary.distance,
            coordinate: primary.coordinate,
            kind: kind,
            turnAngleDegrees: maxAngle,
            isStopCandidate: isStop,
            fromStepHint: lhs.fromStepHint || rhs.fromStepHint
        )
    }

    private static func containsJunctionKeyword(_ normalizedInstructions: String) -> Bool {
        guard !normalizedInstructions.isEmpty else { return false }
        let actionClause = TextMatcher.maneuverActionClause(from: normalizedInstructions)
        if TextMatcher.matches(actionClause, pattern: junctionKeywordPattern) {
            return true
        }
        let foldedClause = TextMatcher.foldVietnameseASCII(actionClause)
        return TextMatcher.matches(foldedClause, pattern: junctionVietnameseASCIIPattern)
    }

    private static func isPureStartOrArrivalInstruction(_ normalized: String) -> Bool {
        guard !normalized.isEmpty else { return false }
        if TextMatcher.matches(normalized, pattern: arrivalInstructionPattern) {
            return true
        }
        let folded = TextMatcher.foldVietnameseASCII(normalized)
        return TextMatcher.matches(folded, pattern: arrivalVietnameseASCIIPattern)
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}
