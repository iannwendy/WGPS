import Foundation

/// Tunable simulation realism parameters shared across route simulation and fixed-hold drift.
public struct RealismConfig: Equatable, Codable, Sendable {
    /// Organic cruise speed fluctuation amplitude (`0...1`, default `0.7`).
    public var paceVariation: Double
    /// Enables red-light / stop-sign pauses at detected junctions (for modes where `supportsTrafficStops == true`).
    public var trafficStopsEnabled: Bool
    /// Probability (`0...1`, default `0.45`) that an eligible junction triggers a red-light stop.
    public var trafficStopProbability: Double
    /// Minimum red-light wait duration in seconds (default `10`).
    public var redLightMinSeconds: Double
    /// Maximum red-light wait duration in seconds (default `24`).
    public var redLightMaxSeconds: Double
    /// Enables lane-safe GPS micro-drift while moving along a route (default `true`).
    public var movingDriftEnabled: Bool
    /// Enables subtle GPS micro-drift while holding a stationary spoofed position (default `true`).
    public var stationaryDriftEnabled: Bool
    /// Maximum stationary hold micro-drift radius in meters (default `1.5`).
    public var stationaryDriftMaxMeters: Double
    /// When `true`, route simulation loops seamlessly back to the start upon arrival (default `false`).
    public var loopRoute: Bool
    /// When `true`, display helpers format speeds in mph and distances in ft/mi (default `false`).
    public var useImperialUnits: Bool

    public init(
        paceVariation: Double = 0.7,
        trafficStopsEnabled: Bool = true,
        trafficStopProbability: Double = 0.45,
        redLightMinSeconds: Double = 10.0,
        redLightMaxSeconds: Double = 24.0,
        movingDriftEnabled: Bool = true,
        stationaryDriftEnabled: Bool = true,
        stationaryDriftMaxMeters: Double = 1.5,
        loopRoute: Bool = false,
        useImperialUnits: Bool = false
    ) {
        self.paceVariation = Self.clampUnit(paceVariation, fallback: 0.7)
        self.trafficStopsEnabled = trafficStopsEnabled
        self.trafficStopProbability = Self.clampUnit(trafficStopProbability, fallback: 0.45)
        let safeMin = (redLightMinSeconds.isFinite && redLightMinSeconds >= 0.5) ? redLightMinSeconds : 0.5
        let safeMax = (redLightMaxSeconds.isFinite && redLightMaxSeconds >= safeMin) ? redLightMaxSeconds : safeMin
        self.redLightMinSeconds = safeMin
        self.redLightMaxSeconds = safeMax
        self.movingDriftEnabled = movingDriftEnabled
        self.stationaryDriftEnabled = stationaryDriftEnabled
        self.stationaryDriftMaxMeters = (stationaryDriftMaxMeters.isFinite && stationaryDriftMaxMeters >= 0.0)
            ? stationaryDriftMaxMeters
            : 0.0
        self.loopRoute = loopRoute
        self.useImperialUnits = useImperialUnits
    }

    /// Returns a default realism configuration tuned for `mode` (e.g. traffic stops off by default for walk/jog/cycle, on for drive).
    public static func defaultFor(mode: TravelMode) -> RealismConfig {
        RealismConfig(trafficStopsEnabled: mode.defaultTrafficStopsEnabled)
    }

    /// Returns a defensively clamped copy safe for numerical physics integration even after direct field mutation.
    public func sanitized() -> RealismConfig {
        RealismConfig(
            paceVariation: paceVariation,
            trafficStopsEnabled: trafficStopsEnabled,
            trafficStopProbability: trafficStopProbability,
            redLightMinSeconds: redLightMinSeconds,
            redLightMaxSeconds: redLightMaxSeconds,
            movingDriftEnabled: movingDriftEnabled,
            stationaryDriftEnabled: stationaryDriftEnabled,
            stationaryDriftMaxMeters: stationaryDriftMaxMeters,
            loopRoute: loopRoute,
            useImperialUnits: useImperialUnits
        )
    }

    private static func clampUnit(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(1.0, max(0.0, value))
    }
}

/// Locale-consistent speed, distance, and ETA formatting helpers for HUD and route sheets.
public enum SpeedUnits {
    public static let mpsToKMH: Double = 3.6
    public static let mpsToMPH: Double = 2.2369362920544
    public static let metersToFeet: Double = 3.2808398950131
    public static let metersToMiles: Double = 0.00062137119223733

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Converts m/s into km/h (`imperial == false`) or mph (`imperial == true`).
    public static func speedValue(fromMPS mps: Double, imperial: Bool = false) -> Double {
        guard mps.isFinite && mps > 0.0 else { return 0.0 }
        return mps * (imperial ? mpsToMPH : mpsToKMH)
    }

    /// Converts km/h or mph back into m/s.
    public static func mps(fromDisplaySpeed value: Double, imperial: Bool = false) -> Double {
        guard value.isFinite && value > 0.0 else { return 0.0 }
        return value / (imperial ? mpsToMPH : mpsToKMH)
    }

    /// Unit suffix (`"km/h"` or `"mph"`).
    public static func speedUnitLabel(imperial: Bool = false) -> String {
        imperial ? "mph" : "km/h"
    }

    /// Formats speed number without unit suffix (e.g. `"4.9"`, `"48"`, `"0"`).
    public static func formatSpeedNumber(_ mps: Double, imperial: Bool = false) -> String {
        let val = speedValue(fromMPS: mps, imperial: imperial)
        if val < 0.05 {
            return "0"
        }
        if val < 10.0 {
            return String(format: "%.1f", locale: posixLocale, val)
        }
        return String(format: "%.0f", locale: posixLocale, val.rounded())
    }

    /// Formats speed with unit suffix (e.g. `"4.9 km/h"`, `"48 km/h"`, `"30 mph"`).
    public static func formatSpeed(_ mps: Double, imperial: Bool = false) -> String {
        "\(formatSpeedNumber(mps, imperial: imperial)) \(speedUnitLabel(imperial: imperial))"
    }

    /// Formats remaining or total distance (`m`/`km` for metric, `ft`/`mi` for imperial).
    public static func formatDistance(_ meters: Double, imperial: Bool = false) -> String {
        let safeMeters = (meters.isFinite && meters > 0.0) ? meters : 0.0
        if imperial {
            let miles = safeMeters * metersToMiles
            if miles < 0.1 {
                let feet = (safeMeters * metersToFeet).rounded()
                return String(format: "%.0f ft", locale: posixLocale, feet)
            }
            if (miles * 10.0).rounded() < 1000.0 {
                return String(format: "%.1f mi", locale: posixLocale, miles)
            }
            return String(format: "%.0f mi", locale: posixLocale, miles.rounded())
        } else {
            let roundedMeters = safeMeters.rounded()
            if roundedMeters < 1000.0 {
                return String(format: "%.0f m", locale: posixLocale, roundedMeters)
            }
            let km = safeMeters / 1000.0
            if (km * 10.0).rounded() < 1000.0 {
                return String(format: "%.1f km", locale: posixLocale, km)
            }
            return String(format: "%.0f km", locale: posixLocale, km.rounded())
        }
    }

    /// Formats ETA duration concisely (e.g. `"0s"`, `"42s"`, `"4 min"`, `"1h 12m"`).
    public static func formatETA(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0.0 else { return "--" }
        if seconds < 1.0 {
            return "0s"
        }
        let roundedSeconds = seconds.rounded()
        if roundedSeconds < 60.0 {
            return "\(Int(roundedSeconds))s"
        }
        let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
        if totalMinutes < 60 {
            return "\(totalMinutes) min"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }
}
