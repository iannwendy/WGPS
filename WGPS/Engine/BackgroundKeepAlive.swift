import CoreLocation
import Foundation
import WGPSCore

/// Lightweight CoreLocation wrapper that delivers real GPS fixes when idle and keeps
/// WGPS eligible for background execution while spoofing or running a route.
@MainActor
final class BackgroundKeepAlive: NSObject {
    private let manager = CLLocationManager()

    /// Invoked whenever `CLLocationManager` delivers a fresh coordinate update.
    /// `SpoofSession` gates updates on `connectionState == .idle` so spoofed locations
    /// never overwrite `lastRealCoordinate`.
    var onLocationUpdate: ((CLLocationCoordinate2D) -> Void)?

    private(set) var lastKnownCoordinate: CLLocationCoordinate2D?
    private(set) var isRunning: Bool = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        if Self.supportsBackgroundLocationUpdates {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.showsBackgroundLocationIndicator = false
    }

    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
        guard !isRunning else { return }
        isRunning = true
        manager.startUpdatingLocation()
    }

    func stop() {
        isRunning = false
        manager.stopUpdatingLocation()
    }

    private static var supportsBackgroundLocationUpdates: Bool {
        guard let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] else {
            return false
        }
        return modes.contains("location")
    }
}

extension BackgroundKeepAlive: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate,
              coordinate.geoCoordinate.isValid else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastKnownCoordinate = coordinate
            self.onLocationUpdate?(coordinate)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self, self.isRunning else { return }
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                self.manager.startUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Ignore transient CoreLocation errors (e.g. denied permission or simulator without fix).
    }
}
