import CoreLocation
import WGPSCore

extension GeoCoordinate {
    init(_ coord: CLLocationCoordinate2D) {
        self.init(latitude: coord.latitude, longitude: coord.longitude)
    }

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

extension CLLocationCoordinate2D {
    var geoCoordinate: GeoCoordinate {
        GeoCoordinate(latitude: latitude, longitude: longitude)
    }
}
