import Foundation

/// Pure-Swift WGS84-compatible geographic coordinate with spherical geodesy helpers.
public struct GeoCoordinate: Equatable, Hashable, Codable, Sendable {
    /// Mean Earth radius in meters (IUGG / Haversine standard).
    public static let earthRadiusMeters: Double = 6_371_000.0

    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// True when both latitude (`-90...90`) and longitude (`-180...180`) are finite and within range.
    public var isValid: Bool {
        latitude.isFinite
            && longitude.isFinite
            && (-90.0...90.0).contains(latitude)
            && (-180.0...180.0).contains(longitude)
    }

    /// Great-circle Haversine distance in meters. Returns `0` if either coordinate is invalid.
    public func distance(to other: GeoCoordinate) -> Double {
        guard isValid, other.isValid else { return 0.0 }
        if latitude == other.latitude && longitude == other.longitude {
            return 0.0
        }

        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let dLat = (other.latitude - latitude) * .pi / 180.0
        let dLon = Self.shortestAngleDelta(from: longitude, to: other.longitude) * .pi / 180.0

        let sinHalfLat = sin(dLat * 0.5)
        let sinHalfLon = sin(dLon * 0.5)
        let a = min(1.0, max(0.0, sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon))
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return Self.earthRadiusMeters * c
    }

    /// Initial forward bearing in degrees normalized to `[0, 360)`. Returns `0` for identical or invalid coordinates.
    public func bearing(to other: GeoCoordinate) -> Double {
        guard isValid, other.isValid else { return 0.0 }
        if latitude == other.latitude && longitude == other.longitude {
            return 0.0
        }

        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let dLon = Self.shortestAngleDelta(from: longitude, to: other.longitude) * .pi / 180.0

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        if x == 0.0 && y == 0.0 {
            return 0.0
        }

        let degrees = atan2(y, x) * 180.0 / .pi
        return Self.normalizeBearing(degrees)
    }

    /// Destination point reached by traveling `distanceMeters` along initial `bearingDegrees`.
    public func destination(distanceMeters: Double, bearingDegrees: Double) -> GeoCoordinate {
        guard isValid, distanceMeters.isFinite, bearingDegrees.isFinite else { return self }
        if distanceMeters == 0.0 { return self }

        let effectiveDistance: Double
        let effectiveBearing: Double
        if distanceMeters < 0.0 {
            effectiveDistance = -distanceMeters
            effectiveBearing = Self.normalizeBearing(bearingDegrees + 180.0)
        } else {
            effectiveDistance = distanceMeters
            effectiveBearing = Self.normalizeBearing(bearingDegrees)
        }

        let angularDistance = effectiveDistance / Self.earthRadiusMeters
        let theta = effectiveBearing * .pi / 180.0
        let lat1 = latitude * .pi / 180.0
        let lon1 = longitude * .pi / 180.0

        let sinLat1 = sin(lat1)
        let cosLat1 = cos(lat1)
        let sinDelta = sin(angularDistance)
        let cosDelta = cos(angularDistance)

        let sinLat2 = min(1.0, max(-1.0, sinLat1 * cosDelta + cosLat1 * sinDelta * cos(theta)))
        let lat2 = asin(sinLat2)
        let y = sin(theta) * sinDelta * cosLat1
        let x = cosDelta - sinLat1 * sinLat2
        let lon2 = lon1 + atan2(y, x)

        let finalLat = min(90.0, max(-90.0, lat2 * 180.0 / .pi))
        let finalLon = Self.normalizeLongitude(lon2 * 180.0 / .pi)
        return GeoCoordinate(latitude: finalLat, longitude: finalLon)
    }

    /// Offsets this coordinate by local tangent-plane meters (`east` positive East, `north` positive North).
    /// Falls back to spherical `destination` near the poles to avoid dividing by zero.
    public func offsetMeters(east: Double, north: Double) -> GeoCoordinate {
        guard isValid, east.isFinite, north.isFinite else { return self }
        if east == 0.0 && north == 0.0 { return self }

        let cosLat = cos(latitude * .pi / 180.0)
        if abs(cosLat) < 1e-6 {
            let distance = hypot(east, north)
            let bearing = atan2(east, north) * 180.0 / .pi
            return destination(distanceMeters: distance, bearingDegrees: bearing)
        }

        let dLat = (north / Self.earthRadiusMeters) * (180.0 / .pi)
        let dLon = (east / (Self.earthRadiusMeters * cosLat)) * (180.0 / .pi)
        let nextLat = min(90.0, max(-90.0, latitude + dLat))
        let nextLon = Self.normalizeLongitude(longitude + dLon)
        return GeoCoordinate(latitude: nextLat, longitude: nextLon)
    }

    /// Signed shortest angular delta in degrees within `[-180, 180]` from `startDegrees` to `endDegrees`.
    /// Positive values indicate clockwise turns; negative values indicate counter-clockwise turns.
    public static func shortestAngleDelta(from startDegrees: Double, to endDegrees: Double) -> Double {
        guard startDegrees.isFinite, endDegrees.isFinite else { return 0.0 }
        var delta = (endDegrees - startDegrees).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 {
            delta -= 360.0
        } else if delta < -180.0 {
            delta += 360.0
        }
        return delta == 0.0 ? 0.0 : delta
    }

    /// Normalizes a bearing into `[0, 360)`.
    public static func normalizeBearing(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var normalized = degrees.truncatingRemainder(dividingBy: 360.0)
        if normalized < 0.0 {
            normalized += 360.0
        }
        if normalized >= 360.0 || normalized == 0.0 {
            return 0.0
        }
        return normalized
    }

    /// Normalizes longitude into `[-180, 180]`.
    public static func normalizeLongitude(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var normalized = degrees.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 {
            normalized -= 360.0
        } else if normalized < -180.0 {
            normalized += 360.0
        }
        return normalized == 0.0 ? 0.0 : normalized
    }
}

/// Polyline cumulative distance, resampling, interpolation, and nearest-point projection utilities.
public enum PolylineMath {
    /// Returns an array of cumulative distances (meters) matching `coordinates.count`, starting at `0`.
    public static func cumulativeDistances(for coordinates: [GeoCoordinate]) -> [Double] {
        guard !coordinates.isEmpty else { return [] }
        var distances: [Double] = []
        distances.reserveCapacity(coordinates.count)
        distances.append(0.0)

        var total = 0.0
        for idx in 1..<coordinates.count {
            let segment = coordinates[idx - 1].distance(to: coordinates[idx])
            if segment.isFinite && segment > 0.0 {
                total += segment
            }
            distances.append(total)
        }
        return distances
    }

    /// Total polyline length in meters.
    public static func totalDistance(of coordinates: [GeoCoordinate]) -> Double {
        cumulativeDistances(for: coordinates).last ?? 0.0
    }

    /// Resamples a polyline so every segment is at most `spacingMeters` long while preserving original corners.
    /// Filters out invalid coordinates and collapses consecutive identical points.
    public static func resample(_ coordinates: [GeoCoordinate], spacingMeters: Double = 8.0) -> [GeoCoordinate] {
        let valid = coordinates.filter(\.isValid)
        guard valid.count > 1 else { return valid }
        guard spacingMeters.isFinite && spacingMeters > 0.0 else { return valid }

        let safeSpacing = max(0.5, spacingMeters)
        let maxStepsPerSegment = 50_000

        var result: [GeoCoordinate] = [valid[0]]
        for idx in 1..<valid.count {
            let a = valid[idx - 1]
            let b = valid[idx]
            let segDistance = a.distance(to: b)
            if segDistance < 1e-6 {
                continue
            }

            let rawSteps = ceil(segDistance / safeSpacing)
            let steps: Int
            if !rawSteps.isFinite || rawSteps >= Double(maxStepsPerSegment) {
                steps = maxStepsPerSegment
            } else {
                steps = max(1, Int(rawSteps))
            }
            let dLat = b.latitude - a.latitude
            let dLon = GeoCoordinate.shortestAngleDelta(from: a.longitude, to: b.longitude)

            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let coord = GeoCoordinate(
                    latitude: min(90.0, max(-90.0, a.latitude + dLat * t)),
                    longitude: GeoCoordinate.normalizeLongitude(a.longitude + dLon * t)
                )
                result.append(coord)
            }
        }
        return result
    }

    /// Interpolates coordinate, forward bearing (`0..<360`), and segment index at `targetDistance` meters along the polyline.
    public static func interpolate(
        along coordinates: [GeoCoordinate],
        cumulativeDistances: [Double],
        atDistance targetDistance: Double
    ) -> (coordinate: GeoCoordinate, bearing: Double, segmentIndex: Int) {
        guard !coordinates.isEmpty else {
            return (GeoCoordinate(latitude: 0.0, longitude: 0.0), 0.0, 0)
        }
        guard coordinates.count > 1 else {
            return (coordinates[0], 0.0, 0)
        }

        let cumDist = cumulativeDistances.count == coordinates.count
            ? cumulativeDistances
            : Self.cumulativeDistances(for: coordinates)

        let total = cumDist.last ?? 0.0
        guard total > 1e-9 else {
            return (coordinates[0], 0.0, 0)
        }

        let safeTarget = targetDistance.isFinite ? targetDistance : 0.0

        if safeTarget <= 0.0 {
            let bearing = firstNonZeroBearing(in: coordinates)
            return (coordinates[0], bearing, 0)
        }

        if safeTarget >= total {
            let bearing = lastNonZeroBearing(in: coordinates)
            return (coordinates[coordinates.count - 1], bearing, coordinates.count - 1)
        }

        // Binary search for largest index `low` with cumDist[low] <= safeTarget.
        var low = 0
        var high = cumDist.count - 1
        while low + 1 < high {
            let mid = low + (high - low) / 2
            if cumDist[mid] <= safeTarget {
                low = mid
            } else {
                high = mid
            }
        }

        let segIndex = min(low, coordinates.count - 2)
        let startDist = cumDist[segIndex]
        let endDist = cumDist[segIndex + 1]
        let segLen = endDist - startDist

        let a = coordinates[segIndex]
        let b = coordinates[segIndex + 1]

        guard segLen > 1e-9 else {
            let fallbackBearing = nearestNonZeroBearing(in: coordinates, near: segIndex)
            return (a, fallbackBearing, segIndex)
        }

        let t = min(1.0, max(0.0, (safeTarget - startDist) / segLen))
        let lat = min(90.0, max(-90.0, a.latitude + (b.latitude - a.latitude) * t))
        let dLon = GeoCoordinate.shortestAngleDelta(from: a.longitude, to: b.longitude)
        let lon = GeoCoordinate.normalizeLongitude(a.longitude + dLon * t)
        let coord = GeoCoordinate(latitude: lat, longitude: lon)
        return (coord, a.bearing(to: b), segIndex)
    }

    /// Projects `target` onto the closest point on a polyline, returning cumulative distance along the polyline,
    /// cross-track error in meters, and segment index.
    public static func nearestDistanceAlongPolyline(
        for target: GeoCoordinate,
        coordinates: [GeoCoordinate],
        cumulativeDistances: [Double]
    ) -> (distance: Double, crossTrackMeters: Double, segmentIndex: Int)? {
        guard target.isValid, !coordinates.isEmpty else { return nil }
        if coordinates.count == 1 {
            return (0.0, target.distance(to: coordinates[0]), 0)
        }

        let cumDist = cumulativeDistances.count == coordinates.count
            ? cumulativeDistances
            : Self.cumulativeDistances(for: coordinates)

        var bestDistance = 0.0
        var bestCrossTrack = Double.infinity
        var bestSegment = 0

        for idx in 0..<(coordinates.count - 1) {
            let a = coordinates[idx]
            let b = coordinates[idx + 1]
            let segLen = cumDist[idx + 1] - cumDist[idx]

            let t: Double
            let projected: GeoCoordinate
            if segLen <= 1e-6 {
                t = 0.0
                projected = a
            } else {
                // Local tangent-plane projection centered at `a`.
                let cosLat = max(1e-6, abs(cos(a.latitude * .pi / 180.0)))
                let metersPerDegLat = GeoCoordinate.earthRadiusMeters * .pi / 180.0
                let metersPerDegLon = metersPerDegLat * cosLat

                let abX = GeoCoordinate.shortestAngleDelta(from: a.longitude, to: b.longitude) * metersPerDegLon
                let abY = (b.latitude - a.latitude) * metersPerDegLat
                let apX = GeoCoordinate.shortestAngleDelta(from: a.longitude, to: target.longitude) * metersPerDegLon
                let apY = (target.latitude - a.latitude) * metersPerDegLat

                let abLenSq = abX * abX + abY * abY
                if abLenSq <= 1e-9 {
                    t = 0.0
                    projected = a
                } else {
                    let rawT = (apX * abX + apY * abY) / abLenSq
                    t = min(1.0, max(0.0, rawT))
                    let dLon = GeoCoordinate.shortestAngleDelta(from: a.longitude, to: b.longitude)
                    projected = GeoCoordinate(
                        latitude: min(90.0, max(-90.0, a.latitude + (b.latitude - a.latitude) * t)),
                        longitude: GeoCoordinate.normalizeLongitude(a.longitude + dLon * t)
                    )
                }
            }

            let crossTrack = target.distance(to: projected)
            if crossTrack < bestCrossTrack {
                bestCrossTrack = crossTrack
                bestDistance = cumDist[idx] + segLen * t
                bestSegment = idx
            }
        }

        return (bestDistance, bestCrossTrack, bestSegment)
    }

    private static func firstNonZeroBearing(in coordinates: [GeoCoordinate]) -> Double {
        for idx in 0..<(coordinates.count - 1) {
            if coordinates[idx].distance(to: coordinates[idx + 1]) > 1e-6 {
                return coordinates[idx].bearing(to: coordinates[idx + 1])
            }
        }
        return 0.0
    }

    private static func lastNonZeroBearing(in coordinates: [GeoCoordinate]) -> Double {
        for idx in stride(from: coordinates.count - 2, through: 0, by: -1) {
            if coordinates[idx].distance(to: coordinates[idx + 1]) > 1e-6 {
                return coordinates[idx].bearing(to: coordinates[idx + 1])
            }
        }
        return 0.0
    }

    private static func nearestNonZeroBearing(in coordinates: [GeoCoordinate], near index: Int) -> Double {
        for idx in index..<(coordinates.count - 1) {
            if coordinates[idx].distance(to: coordinates[idx + 1]) > 1e-6 {
                return coordinates[idx].bearing(to: coordinates[idx + 1])
            }
        }
        for idx in stride(from: min(index, coordinates.count - 2), through: 0, by: -1) {
            if coordinates[idx].distance(to: coordinates[idx + 1]) > 1e-6 {
                return coordinates[idx].bearing(to: coordinates[idx + 1])
            }
        }
        return 0.0
    }
}
