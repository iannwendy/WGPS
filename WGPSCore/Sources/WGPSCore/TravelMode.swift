import Foundation

/// Movement profiles matching WGPS / Mirrage real-world SI kinematics.
public enum TravelMode: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case walk
    case jog
    case cycle
    case drive

    public var id: String { rawValue }

    /// Default cruise speed in meters per second.
    public var defaultSpeedMPS: Double {
        switch self {
        case .walk: return 1.35
        case .jog: return 2.80
        case .cycle: return 5.55
        case .drive: return 13.4
        }
    }

    /// Tunable user speed slider range in km/h.
    public var speedRangeKMH: ClosedRange<Double> {
        switch self {
        case .walk: return 3.0...7.0
        case .jog: return 7.0...16.0
        case .cycle: return 12.0...32.0
        case .drive: return 20.0...120.0
        }
    }

    /// Tunable user speed range converted to m/s.
    public var speedRangeMPS: ClosedRange<Double> {
        (speedRangeKMH.lowerBound / SpeedUnits.mpsToKMH)...(speedRangeKMH.upperBound / SpeedUnits.mpsToKMH)
    }

    /// Forward acceleration in m/s^2.
    public var accelerationMPS2: Double {
        switch self {
        case .walk: return 0.8
        case .jog: return 1.2
        case .cycle: return 1.5
        case .drive: return 2.0
        }
    }

    /// Braking deceleration in m/s^2 (steeper than acceleration for realistic feel).
    public var brakingMPS2: Double {
        switch self {
        case .walk: return 1.2
        case .jog: return 1.8
        case .cycle: return 2.6
        case .drive: return 3.2
        }
    }

    /// Whether traffic-light stops are enabled by default for this travel mode.
    public var defaultTrafficStopsEnabled: Bool {
        switch self {
        case .walk, .jog, .cycle: return false
        case .drive: return true
        }
    }

    /// Whether this travel mode obeys traffic lights when `RealismConfig.trafficStopsEnabled` is turned on.
    /// Walk and jog never trigger road red-light stops; cycle supports opt-in stops; drive defaults to on.
    public var supportsTrafficStops: Bool {
        switch self {
        case .walk, .jog: return false
        case .cycle, .drive: return true
        }
    }

    /// Maximum lane-safe GPS micro-drift radius (meters) while moving.
    public var microDriftMaxMeters: Double {
        switch self {
        case .walk: return 1.8
        case .jog: return 2.0
        case .cycle: return 2.0
        case .drive: return 2.2
        }
    }

    /// Per-step random walk innovation scale (meters, calibrated at `dt = 0.5s`).
    public var microDriftSigmaMeters: Double {
        self == .drive ? 1.2 : 0.7
    }

    /// Minimum cornering speed floor in m/s so tight junctions never stall below natural speed.
    public var minCornerSpeedMPS: Double {
        switch self {
        case .walk, .jog, .cycle: return 1.0
        case .drive: return 3.0
        }
    }

    /// Pure-Swift routing hint: `true` for road/automobile routing (`.cycle`, `.drive`), `false` for pedestrian routing.
    public var prefersAutomobileRouting: Bool {
        switch self {
        case .walk, .jog: return false
        case .cycle, .drive: return true
        }
    }

    public var displayName: String {
        switch self {
        case .walk: return "Walk"
        case .jog: return "Jog"
        case .cycle: return "Cycle"
        case .drive: return "Drive"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .jog: return "figure.run"
        case .cycle: return "bicycle"
        case .drive: return "car.fill"
        }
    }
}
