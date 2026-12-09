import Foundation

/// Injectable pseudo-random number source returning uniform values in `[0.0, 1.0)`.
public protocol RandomSource: Sendable {
    mutating func nextUnit() -> Double
}

public extension RandomSource {
    /// Returns a uniform random `Double` in `range`.
    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let u = min(1.0, max(0.0, nextUnit()))
        return range.lowerBound + u * (range.upperBound - range.lowerBound)
    }
}

/// Non-deterministic system random source backed by `Double.random(in:)`.
public struct SystemRandomSource: RandomSource, Sendable {
    public init() {}

    public mutating func nextUnit() -> Double {
        Double.random(in: 0.0..<1.0)
    }
}

/// Deterministic SplitMix64 PRNG for reproducible unit tests and physics replays.
public struct SeededRandomSource: RandomSource, Equatable, Sendable {
    private var state: UInt64

    public init(seed: UInt64 = 0x5747_5053_0000_0001) {
        self.state = seed
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextUnit() -> Double {
        // Use top 53 bits for exact uniform IEEE-754 double in [0, 1).
        let bits = nextUInt64() >> 11
        return Double(bits) * (1.0 / Double(1 << 53))
    }
}

/// Damped 2D random walk producing subtle lane-safe moving GPS drift and stationary hold wander.
public struct GPSMicroDrift: Sendable {
    public private(set) var eastMeters: Double = 0.0
    public private(set) var northMeters: Double = 0.0
    private var rng: any RandomSource

    public init(rng: any RandomSource = SystemRandomSource()) {
        self.rng = rng
    }

    /// Resets accumulated drift offset back to `(0, 0)`.
    public mutating func reset() {
        eastMeters = 0.0
        northMeters = 0.0
    }

    /// Advances the damped random walk by `dt` seconds using this instance's internal RNG.
    /// Guarantees `hypot(east, north) <= maxRadiusMeters` and finite outputs.
    @discardableResult
    public mutating func step(
        dt: Double,
        sigmaMeters: Double,
        maxRadiusMeters: Double
    ) -> (east: Double, north: Double) {
        var localRNG = rng
        let offset = step(dt: dt, sigmaMeters: sigmaMeters, maxRadiusMeters: maxRadiusMeters, using: &localRNG)
        rng = localRNG
        return offset
    }

    /// Advances the damped random walk using an external `RandomSource` (allows single-seed determinism).
    @discardableResult
    public mutating func step(
        dt: Double,
        sigmaMeters: Double,
        maxRadiusMeters: Double,
        using externalRNG: inout any RandomSource
    ) -> (east: Double, north: Double) {
        guard maxRadiusMeters.isFinite && maxRadiusMeters > 0.0 else {
            reset()
            return (0.0, 0.0)
        }
        guard dt.isFinite && dt > 0.0 else {
            clamp(to: maxRadiusMeters)
            return (eastMeters, northMeters)
        }

        let clampedDt = min(dt, 10.0)
        let safeSigma = (sigmaMeters.isFinite && sigmaMeters >= 0.0) ? sigmaMeters : 0.0
        let decay = exp(-clampedDt / 3.0)
        // Calibrated to Mirrage's dt = 0.5s baseline while preserving variance across tick rates.
        let stepScale = safeSigma * sqrt(clampedDt / 0.5)

        let deltaEast = (externalRNG.nextUnit() - 0.5) * stepScale
        let deltaNorth = (externalRNG.nextUnit() - 0.5) * stepScale

        eastMeters = (eastMeters + deltaEast) * decay
        northMeters = (northMeters + deltaNorth) * decay
        clamp(to: maxRadiusMeters)

        return (eastMeters, northMeters)
    }

    /// Applies lane-safe moving GPS micro-drift to `coordinate` using `mode`'s radius and sigma.
    public mutating func applyMovingDrift(
        to coordinate: GeoCoordinate,
        dt: Double,
        mode: TravelMode,
        enabled: Bool
    ) -> GeoCoordinate {
        var localRNG = rng
        let result = applyMovingDrift(to: coordinate, dt: dt, mode: mode, enabled: enabled, using: &localRNG)
        rng = localRNG
        return result
    }

    /// Applies lane-safe moving GPS micro-drift using an external RNG.
    public mutating func applyMovingDrift(
        to coordinate: GeoCoordinate,
        dt: Double,
        mode: TravelMode,
        enabled: Bool,
        using externalRNG: inout any RandomSource
    ) -> GeoCoordinate {
        guard enabled else {
            reset()
            return coordinate
        }
        let offset = step(
            dt: dt,
            sigmaMeters: mode.microDriftSigmaMeters,
            maxRadiusMeters: mode.microDriftMaxMeters,
            using: &externalRNG
        )
        return coordinate.offsetMeters(east: offset.east, north: offset.north)
    }

    /// Applies subtle stationary GPS hold drift to `coordinate`.
    public mutating func applyStationaryDrift(
        to coordinate: GeoCoordinate,
        dt: Double,
        maxRadiusMeters: Double,
        enabled: Bool
    ) -> GeoCoordinate {
        var localRNG = rng
        let result = applyStationaryDrift(
            to: coordinate,
            dt: dt,
            maxRadiusMeters: maxRadiusMeters,
            enabled: enabled,
            using: &localRNG
        )
        rng = localRNG
        return result
    }

    /// Applies subtle stationary GPS hold drift using an external RNG.
    public mutating func applyStationaryDrift(
        to coordinate: GeoCoordinate,
        dt: Double,
        maxRadiusMeters: Double,
        enabled: Bool,
        using externalRNG: inout any RandomSource
    ) -> GeoCoordinate {
        guard enabled && maxRadiusMeters.isFinite && maxRadiusMeters > 0.0 else {
            reset()
            return coordinate
        }
        let sigma = min(0.7, maxRadiusMeters * 0.6)
        let offset = step(
            dt: dt,
            sigmaMeters: sigma,
            maxRadiusMeters: maxRadiusMeters,
            using: &externalRNG
        )
        return coordinate.offsetMeters(east: offset.east, north: offset.north)
    }

    private mutating func clamp(to maxRadiusMeters: Double) {
        if !eastMeters.isFinite || !northMeters.isFinite {
            reset()
            return
        }
        let radius = hypot(eastMeters, northMeters)
        if radius > maxRadiusMeters && radius > 0.0 {
            let scale = maxRadiusMeters / radius
            eastMeters *= scale
            northMeters *= scale
        }
    }
}
