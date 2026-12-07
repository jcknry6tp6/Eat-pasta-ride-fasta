import Foundation
import MapKit
import EVRouteCore

/// Apple Karten als Routing-Anbieter (kein Key nötig). Dient auch als Rückfallebene.
struct AppleRoutingProvider: RoutingProvider {
    let name = "Apple Karten"

    func route(from: GeoPoint, to: GeoPoint, departure: Date?) async throws -> RouteLeg {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: from.clCoordinate))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.clCoordinate))
        req.transportType = .automobile
        req.requestsAlternateRoutes = false
        if let departure, departure > Date().addingTimeInterval(60) {
            req.departureDate = departure
        }
        let response = try await MKDirections(request: req).calculate()
        guard let r = response.routes.first else { throw RoutingError.noRoute(name) }

        // MKRoute.Step: Anweisung = Manöver am Anfang des Schritts
        var offset = 0.0
        var maneuvers: [RouteManeuver] = []
        for step in r.steps {
            if !step.instructions.isEmpty && offset > 0 {
                let first = step.polyline.pointCount > 0 ? GeoPoint(step.polyline.coordinates[0]) : nil
                maneuvers.append(RouteManeuver(offsetMeters: offset, instruction: step.instructions,
                                               kind: ManeuverKind.fromInstructionText(step.instructions), location: first))
            }
            offset += step.distance
        }
        maneuvers.append(RouteManeuver(offsetMeters: r.distance, instruction: "Ziel erreicht", kind: .arrive, location: nil))
        return RouteLeg(points: r.polyline.coordinates.map(GeoPoint.init), distanceMeters: r.distance,
                        durationSeconds: r.expectedTravelTime, trafficDelaySeconds: nil,
                        maneuvers: maneuvers, provider: name)
    }
}

enum RoutingProviderKind: String, Codable, CaseIterable, Identifiable {
    case tomtom, google, apple
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tomtom: return "TomTom"
        case .google: return "Google (Routes API)"
        case .apple: return "Apple Karten"
        }
    }
}
