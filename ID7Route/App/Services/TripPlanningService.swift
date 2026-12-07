import Foundation
import MapKit
import EVRouteCore

/// Ablauf einer Planung:
/// 1. Route mit Apple Karten (verkehrsabhängig zur gewählten Abfahrtszeit)
/// 2. Temperatur (Prognose bis 14 Tage, sonst saisonale Schätzung oder manuell)
/// 3. Ladesäulen im Korridor von Open Charge Map, gefiltert nach Ladekarten/Betreibern
/// 4. Zeitoptimaler Ladeplan (EVRouteCore)
/// 5. Teilstrecken über die Ladestopps berechnen und Plan nachrechnen
@MainActor
final class TripPlanningService {
    private let settings: SettingsStore
    private let weather = WeatherService()

    init(settings: SettingsStore) {
        self.settings = settings
    }

    enum PlanningError: LocalizedError {
        case noRoute
        case noLocation
        var errorDescription: String? {
            switch self {
            case .noRoute: return "Apple Karten hat keine Route gefunden."
            case .noLocation: return "Aktueller Standort unbekannt."
            }
        }
    }

    func plan(from origin: Place, to destination: Place, departure: Date, startSoC: Double,
              progress: @escaping (String) -> Void) async throws -> PlannedRoute {
        var origin = origin
        if origin.isCurrentLocation {
            guard let loc = LocationService.shared.location else { throw PlanningError.noLocation }
            origin = Place(name: "Mein Standort", coordinate: GeoPoint(loc.coordinate))
        }

        progress("Route berechnen …")
        let base = try await Self.route(from: origin.coordinate, to: destination.coordinate, departure: departure)
        let geometry = RouteGeometry(points: base.polyline.coordinates.map(GeoPoint.init))

        progress("Temperatur ermitteln …")
        var conditions = settings.conditions
        let tempSource: TemperatureSource
        if settings.useManualTemperature {
            tempSource = .manual
        } else {
            let mid = geometry.point(atDistance: geometry.length / 2)
            let (t, src) = await weather.temperature(at: mid, date: departure.addingTimeInterval(base.expectedTravelTime / 2))
            conditions.temperatureC = t
            tempSource = src
        }

        var plannerSettings = settings.planner
        plannerSettings.startSoC = startSoC
        let planner = ChargePlanner(vehicle: settings.vehicle, conditions: conditions, settings: plannerSettings)

        // Kurze Strecken ohne Ladebedarf: keine Ladesäulen abfragen.
        var candidates: [ChargingStation] = []
        let quick = try? planner.plan(route: geometry, routeDuration: base.expectedTravelTime, stations: [], departure: departure)
        if quick == nil {
            progress("Ladesäulen entlang der Route suchen …")
            let filter = settings.effectiveFilter
            let client = OpenChargeMapClient(apiKey: settings.ocmAPIKey)
            let all = try await client.fetchStations(along: geometry, corridorKm: plannerSettings.corridorKm,
                                                     minPowerKW: filter.minPowerKW,
                                                     operators: settings.operatorNames)
            candidates = all.filter(filter.matches)
        }

        progress("Ladestopps optimieren …")
        let rough = try quick ?? planner.plan(route: geometry, routeDuration: base.expectedTravelTime,
                                              stations: candidates, departure: departure)

        // Teilstrecken über die Ladestopps, jeweils mit der geplanten Abfahrtszeit (Verkehrsprognose)
        progress("Teilstrecken berechnen …")
        var legs: [MKRoute] = []
        var waypoints = [origin.coordinate] + rough.stops.map(\.station.location) + [destination.coordinate]
        var legDepartures = [departure] + rough.stops.map(\.departure)
        if rough.stops.isEmpty {
            legs = [base]
            waypoints = []
            legDepartures = []
        }
        for i in 0..<max(0, waypoints.count - 1) {
            legs.append(try await Self.route(from: waypoints[i], to: waypoints[i + 1], departure: legDepartures[i]))
        }

        let (refined, warnings) = planner.refine(rough, legs: legs.map {
            LegMeasurement(distanceMeters: $0.distance, duration: $0.expectedTravelTime)
        })

        return PlannedRoute(origin: origin, destination: destination, plan: refined, legs: legs,
                            temperatureSource: tempSource, warnings: warnings, candidateCount: candidates.count)
    }

    /// Route mit Apple Karten. `departure` in der Zukunft nutzt die Verkehrsprognose von Apple.
    static func route(from: GeoPoint, to: GeoPoint, departure: Date?) async throws -> MKRoute {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: from.clCoordinate))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.clCoordinate))
        req.transportType = .automobile
        req.requestsAlternateRoutes = false
        if let departure, departure > Date().addingTimeInterval(60) {
            req.departureDate = departure
        }
        let response = try await MKDirections(request: req).calculate()
        guard let r = response.routes.first else { throw PlanningError.noRoute }
        return r
    }
}
