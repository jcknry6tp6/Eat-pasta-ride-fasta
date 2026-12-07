import Foundation
import MapKit
import EVRouteCore

/// Ein Ort (Start oder Ziel).
struct Place: Codable, Hashable, Identifiable {
    var id: String { "\(coordinate.latitude),\(coordinate.longitude)" }
    var name: String
    var coordinate: GeoPoint
    /// `true` = beim Planen den aktuellen Standort verwenden.
    var isCurrentLocation: Bool = false

    static let currentLocation = Place(name: "Mein Standort", coordinate: GeoPoint(latitude: 0, longitude: 0),
                                       isCurrentLocation: true)

    var mapItem: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate.clCoordinate))
        item.name = name
        return item
    }
}

/// Eine für später geplante Fahrt.
struct SavedTrip: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var origin: Place
    var destination: Place
    var departure: Date
    var startSoC: Double
    var lastPlan: TripPlan?
    var remindBeforeDeparture: Bool = true
}

/// Ergebnis der Planung inkl. der Apple-Karten-Teilstrecken für die Navigation.
struct PlannedRoute {
    var origin: Place
    var destination: Place
    var plan: TripPlan
    /// Teilstrecken: Start → Stopp 1 → … → Ziel
    var legs: [RouteLeg]
    /// Tatsächlich genutzter Routing-Anbieter (bei Fehlern ggf. Apple als Rückfall)
    var routingProvider: String
    var temperatureSource: TemperatureSource
    var warnings: [String]
    var candidateCount: Int

    /// Ziel jeder Teilstrecke
    var legDestinations: [Place] {
        plan.stops.map { Place(name: $0.station.name, coordinate: $0.station.location) } + [destination]
    }
}

extension GeoPoint {
    var clCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    init(_ c: CLLocationCoordinate2D) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

extension RouteLeg {
    var mkPolyline: MKPolyline {
        let coords = points.map(\.clCoordinate)
        return MKPolyline(coordinates: coords, count: coords.count)
    }
}

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }
}

enum Format {
    static func duration(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = t >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .abbreviated
        return f.string(from: t) ?? "–"
    }

    static func distance(_ m: CLLocationDistance) -> String {
        let f = MKDistanceFormatter()
        f.unitStyle = .abbreviated
        f.units = .metric
        return f.string(fromDistance: m)
    }

    static func time(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened)
    }

    static func dateTime(_ d: Date) -> String {
        d.formatted(date: .abbreviated, time: .shortened)
    }

    static func soc(_ s: Double) -> String { "\(Int((s * 100).rounded())) %" }

    static func power(_ kw: Double) -> String { "\(Int(kw.rounded())) kW" }
}
