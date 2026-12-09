import Combine
import Foundation
import SwiftUI
import WGPSCore

/// Supported in-app languages for WGPS (English, Vietnamese, or follow iOS system language).
enum WGPSLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case vietnamese = "vi"
    case english = "en"

    static let defaultsKey = "wgps.appLanguage"

    var id: String { rawValue }

    /// Resolves `.system` against `Locale.preferredLanguages` (`"vi"` when Vietnamese, otherwise `"en"`).
    var preferredLanguageCode: String {
        switch self {
        case .vietnamese:
            return "vi"
        case .english:
            return "en"
        case .system:
            for identifier in Locale.preferredLanguages {
                let normalized = identifier.lowercased()
                if normalized == "vi" || normalized.hasPrefix("vi-") || normalized.hasPrefix("vi_") {
                    return "vi"
                }
                if normalized == "en" || normalized.hasPrefix("en-") || normalized.hasPrefix("en_") {
                    return "en"
                }
            }
            return "en"
        }
    }

    var locale: Locale {
        switch preferredLanguageCode {
        case "vi":
            return Locale(identifier: "vi_VN")
        default:
            return Locale(identifier: "en_US")
        }
    }

    var displayName: String {
        switch self {
        case .system:
            return L10n.tr("language.system")
        case .vietnamese:
            return "Tiếng Việt"
        case .english:
            return "English"
        }
    }
}

/// Observable language coordinator that synchronizes SwiftUI views with `UserDefaults`
/// so switching language refreshes every screen live without restarting the app.
@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    @Published var language: WGPSLanguage {
        didSet {
            if UserDefaults.standard.string(forKey: WGPSLanguage.defaultsKey) != language.rawValue {
                UserDefaults.standard.set(language.rawValue, forKey: WGPSLanguage.defaultsKey)
            }
        }
    }

    var locale: Locale {
        language.locale
    }

    var preferredLanguageCode: String {
        language.preferredLanguageCode
    }

    init(userDefaults: UserDefaults = .standard) {
        let raw = userDefaults.string(forKey: WGPSLanguage.defaultsKey) ?? WGPSLanguage.system.rawValue
        self.language = WGPSLanguage(rawValue: raw) ?? .system
    }

    func syncFromDefaults(_ rawValue: String) {
        let resolved = WGPSLanguage(rawValue: rawValue) ?? .system
        if language != resolved {
            language = resolved
        }
    }
}

/// Lightweight, thread-safe runtime localization helper backed by `en.lproj` and `vi.lproj`.
enum L10n {
    private static let missingSentinel = "\u{0000}__WGPS_MISSING__\u{0000}"

    static var currentLanguage: WGPSLanguage {
        let raw = UserDefaults.standard.string(forKey: WGPSLanguage.defaultsKey) ?? WGPSLanguage.system.rawValue
        return WGPSLanguage(rawValue: raw) ?? .system
    }

    static var preferredLanguageCode: String {
        currentLanguage.preferredLanguageCode
    }

    static var locale: Locale {
        currentLanguage.locale
    }

    /// Loads the `.lproj` bundle matching `currentLanguage`, falling back cleanly to English then `Bundle.main`.
    static var bundle: Bundle {
        bundle(forCode: preferredLanguageCode)
            ?? bundle(forCode: "en")
            ?? Bundle.main
    }

    private static func bundle(forCode code: String) -> Bundle? {
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }

    static func tr(_ key: String, comment: String = "") -> String {
        let primary = bundle.localizedString(forKey: key, value: missingSentinel, table: nil)
        if primary != missingSentinel {
            return primary
        }
        if preferredLanguageCode != "en", let englishBundle = bundle(forCode: "en") {
            let fallback = englishBundle.localizedString(forKey: key, value: missingSentinel, table: nil)
            if fallback != missingSentinel {
                return fallback
            }
        }
        let mainFallback = Bundle.main.localizedString(forKey: key, value: missingSentinel, table: nil)
        return mainFallback == missingSentinel ? key : mainFallback
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = tr(key)
        return String(format: format, locale: locale, arguments: args)
    }

    // MARK: - Localized Formatting Helpers

    /// Formats duration cleanly for the active language (e.g. `"4 min"` / `"4 phút"`, `"1h 12m"` / `"1g 12p"`).
    static func formatETA(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0.0 else { return "--" }
        if seconds < 1.0 {
            return tr("time.seconds_short", 0)
        }
        let roundedSeconds = seconds.rounded()
        if roundedSeconds < 60.0 {
            return tr("time.seconds_short", Int(roundedSeconds))
        }
        let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
        if totalMinutes < 60 {
            return tr("time.minutes_short", totalMinutes)
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return tr("time.hours_only", hours)
        }
        return tr("time.hours_minutes", hours, minutes)
    }

    /// Formats distance using `SpeedUnits` (SI `m`/`km` or imperial `ft`/`mi`).
    static func formatDistance(_ meters: Double, imperial: Bool = false) -> String {
        SpeedUnits.formatDistance(meters, imperial: imperial)
    }

    /// Formats a clock time respecting the active in-app locale (`vi_VN` vs `en_US`).
    static func formatClockTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
    }

    /// Formats projected arrival clock time from remaining ETA seconds.
    static func formatArrivalTime(etaSeconds: Double, now: Date = Date()) -> String {
        guard etaSeconds.isFinite, etaSeconds >= 0.0 else { return "--" }
        return formatClockTime(now.addingTimeInterval(etaSeconds))
    }

    /// Returns a localized display title for a road-snapped route option.
    static func routeTitle(roadName: String, fallbackIndex: Int) -> String {
        let trimmed = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return tr("route.title.numbered", fallbackIndex)
        }
        return tr("route.title.via", trimmed)
    }

    /// Re-localizes an existing route option title live (e.g. after switching app language mid-preview).
    static func localizeRouteTitle(_ rawTitle: String, roadName: String) -> String {
        let trimmedRoad = roadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRoad.isEmpty {
            return tr("route.title.via", trimmedRoad)
        }
        let trimmedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Route ", "Tuyến "] where trimmedTitle.hasPrefix(prefix) {
            let suffix = trimmedTitle.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Int(suffix) {
                return tr("route.title.numbered", number)
            }
        }
        for prefix in ["Via ", "Qua "] where trimmedTitle.hasPrefix(prefix) {
            let suffix = trimmedTitle.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty {
                return tr("route.title.via", suffix)
            }
        }
        return trimmedTitle
    }

    /// Localizes standard route option badges (`"Fastest"`, `"Shortest"`, `"Multi-stop"`) live.
    static func localizeRouteBadge(_ badge: String) -> String {
        switch badge.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "fastest", "nhanh nhất":
            return tr("route.badge.fastest")
        case "shortest", "ngắn nhất":
            return tr("route.badge.shortest")
        case "multi-stop", "multistop", "nhiều điểm":
            return tr("route.badge.multistop")
        default:
            return badge
        }
    }

    /// Returns a localized user-facing message for any `WGPSCore` or system error.
    static func localizedErrorMessage(for error: Error) -> String {
        if let backendError = error as? LocationBackendError {
            return backendError.localizedMessage
        }
        if let pairingError = error as? PairingValidationError {
            return pairingError.localizedMessage
        }
        if let gpxError = error as? GPXCodecError {
            return gpxError.localizedMessage
        }
        return error.localizedDescription
    }
}

// MARK: - WGPSCore Localized Display Extensions

extension TravelMode {
    var localizedName: String {
        switch self {
        case .walk:
            return L10n.tr("mode.walk")
        case .jog:
            return L10n.tr("mode.jog")
        case .cycle:
            return L10n.tr("mode.cycle")
        case .drive:
            return L10n.tr("mode.drive")
        }
    }
}

extension SimulationPhase {
    /// Full localized status line for the live Simulation HUD.
    var localizedLabel: String {
        switch self {
        case .cruising:
            return L10n.tr("phase.cruising")
        case .slowingForTurn:
            return L10n.tr("phase.slowing_turn")
        case .slowingForJunction:
            return L10n.tr("phase.slowing_junction")
        case .stoppedAtLight(_, let remaining):
            let secs = remaining.isFinite ? max(0, Int(ceil(remaining))) : 0
            return L10n.tr("phase.red_light", secs)
        case .paused:
            return L10n.tr("phase.paused_holding")
        case .arrived:
            return L10n.tr("phase.arrived_holding")
        }
    }

    /// Concise localized status label (uses short `"Paused"` / `"Tạm dừng"`).
    var localizedShortLabel: String {
        if case .paused = self {
            return L10n.tr("phase.paused")
        }
        return localizedLabel
    }
}

extension SpoofConnectionState {
    var localizedLabel: String {
        switch self {
        case .idle:
            return L10n.tr("status.real_location")
        case .connecting:
            return L10n.tr("status.connecting")
        case .spoofing:
            return L10n.tr("status.spoofing")
        case .reconnecting(let attempt):
            return attempt > 1
                ? L10n.tr("status.reconnecting_count", attempt)
                : L10n.tr("status.reconnecting")
        case .dropped:
            return L10n.tr("status.interrupted")
        }
    }
}

extension ManeuverKind {
    var localizedDefaultInstruction: String {
        switch self {
        case .depart:
            return L10n.tr("maneuver.depart")
        case .straight:
            return L10n.tr("maneuver.straight")
        case .slightLeft:
            return L10n.tr("maneuver.slight_left")
        case .left:
            return L10n.tr("maneuver.left")
        case .sharpLeft:
            return L10n.tr("maneuver.sharp_left")
        case .slightRight:
            return L10n.tr("maneuver.slight_right")
        case .right:
            return L10n.tr("maneuver.right")
        case .sharpRight:
            return L10n.tr("maneuver.sharp_right")
        case .uTurn:
            return L10n.tr("maneuver.uturn")
        case .roundabout:
            return L10n.tr("maneuver.roundabout")
        case .merge:
            return L10n.tr("maneuver.merge")
        case .arrive:
            return L10n.tr("maneuver.arrive")
        }
    }

    fileprivate var coreEnglishDefaultInstruction: String {
        switch self {
        case .depart: return "Depart"
        case .straight: return "Continue straight"
        case .slightLeft: return "Slight left"
        case .left: return "Turn left"
        case .sharpLeft: return "Sharp left"
        case .slightRight: return "Slight right"
        case .right: return "Turn right"
        case .sharpRight: return "Sharp right"
        case .uTurn: return "Make a U-turn"
        case .roundabout: return "Enter roundabout"
        case .merge: return "Merge"
        case .arrive: return "Arrive at destination"
        }
    }
}

extension NavigationStep {
    /// Returns a localized maneuver instruction: translates synthesized `WGPSCore` default phrases
    /// cleanly while preserving real Apple MapKit street-level directions verbatim.
    var localizedInstruction: String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == maneuver.coreEnglishDefaultInstruction {
            return maneuver.localizedDefaultInstruction
        }
        return trimmed
    }
}

extension LocationBackendError {
    private static let baseCases: [LocationBackendError] = [
        .invalidIP,
        .pairingRead,
        .tunnelCreate,
        .remoteServer,
        .simulationCreate,
        .locationSet,
        .locationClear,
        .notActive,
        .missingPairing,
        .invalidCoordinate,
    ]

    var localizedMessage: String {
        switch self {
        case .invalidIP:
            return L10n.tr("error.backend.invalid_ip")
        case .pairingRead:
            return L10n.tr("error.backend.pairing_read")
        case .tunnelCreate:
            return L10n.tr("error.backend.tunnel_create")
        case .remoteServer:
            return L10n.tr("error.backend.remote_server")
        case .simulationCreate:
            return L10n.tr("error.backend.simulation_create")
        case .locationSet:
            return L10n.tr("error.backend.location_set")
        case .locationClear:
            return L10n.tr("error.backend.location_clear")
        case .notActive:
            return L10n.tr("error.backend.not_active")
        case .missingPairing:
            return L10n.tr("error.backend.missing_pairing")
        case .invalidCoordinate:
            return L10n.tr("error.backend.invalid_coordinate")
        case .custom(let raw):
            let separator = "\n\nDetail: "
            if let range = raw.range(of: separator) {
                let prefix = String(raw[..<range.lowerBound])
                let detail = String(raw[range.upperBound...])
                if let matched = Self.baseCases.first(where: { $0.localizedDescription == prefix }) {
                    return "\(matched.localizedMessage)\n\n\(L10n.tr("error.detail_prefix", detail))"
                }
                return "\(prefix)\n\n\(L10n.tr("error.detail_prefix", detail))"
            }
            return raw
        }
    }
}

extension PairingValidationError {
    var localizedMessage: String {
        switch self {
        case .emptyData:
            return L10n.tr("error.pairing_val.empty")
        case .malformedPlist:
            return L10n.tr("error.pairing_val.malformed")
        case .unexpectedRootType:
            return L10n.tr("error.pairing_val.root_type")
        case .lockdownPairingUnsupported:
            return L10n.tr("error.pairing_val.lockdown")
        case .missingRequiredFields(let detail):
            return L10n.tr("error.pairing_val.missing_fields", detail)
        }
    }
}

extension GPXCodecError {
    var localizedMessage: String {
        switch self {
        case .emptyData:
            return L10n.tr("error.gpx.empty")
        case .invalidXML(let detail):
            return L10n.tr("error.gpx.invalid_xml", detail)
        case .noValidCoordinates:
            return L10n.tr("error.gpx.no_coords")
        }
    }
}
