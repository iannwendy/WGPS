import CoreLocation
import Foundation
import WGPSCore

/// A selectable real-road route alternative returned by `RouteBuilder.buildRoadSnappedAlternatives(...)`.
struct RouteOption: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let badge: String?
    let route: SimulatedRoute
    let advisoryNotices: [String]

    init(
        id: UUID = UUID(),
        title: String,
        badge: String? = nil,
        route: SimulatedRoute,
        advisoryNotices: [String] = []
    ) {
        self.id = id
        self.title = title
        self.badge = badge
        self.route = route
        self.advisoryNotices = advisoryNotices
    }

    var totalDistance: Double {
        route.totalDistance
    }

    var expectedTravelTime: TimeInterval {
        route.expectedTravelTime
    }

    var junctionCount: Int {
        route.events.filter { $0.kind == .junction }.count
    }

    /// Coordinate at the midpoint (`totalDistance * 0.5`) along the polyline for floating map ETA pills.
    var midpointCoordinate: CLLocationCoordinate2D {
        PolylineMath.interpolate(
            along: route.coordinates,
            cumulativeDistances: route.cumulativeDistances,
            atDistance: route.totalDistance * 0.5
        ).coordinate.clCoordinate
    }
}
