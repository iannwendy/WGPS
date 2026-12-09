import CoreLocation
import Foundation
import WGPSCore

struct SavedWaypoint: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var latitude: Double
    var longitude: Double

    init(id: UUID = UUID(), name: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    init(id: UUID = UUID(), name: String, coordinate: CLLocationCoordinate2D) {
        self.init(id: id, name: name, latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct SavedRoute: Identifiable, Codable, Equatable, Sendable {
    static let storageKey = "wgps.savedRoutes"

    var id: UUID
    var name: String
    var waypoints: [SavedWaypoint]
    var mode: TravelMode
    var savedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        waypoints: [SavedWaypoint],
        mode: TravelMode,
        savedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.waypoints = waypoints
        self.mode = mode
        self.savedAt = savedAt
    }

    static func load(key: String = storageKey) -> [SavedRoute] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SavedRoute].self, from: data) else {
            return []
        }
        return decoded
    }

    static func save(_ routes: [SavedRoute], key: String = storageKey) {
        if let data = try? JSONEncoder().encode(routes) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
