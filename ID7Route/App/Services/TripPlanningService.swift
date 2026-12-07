import Foundation
import MapKit
import EVRouteCore

/// Ablauf einer Planung:
/// 1. Route beim gewählten Anbieter (TomTom, Google oder Apple), verkehrsabhängig zur Abfahrtszeit
/// 2. Temperatur (Prognose bis 14 Tage, sonst saisonale Schätzung oder manuell)
/// 3. Ladesäulen im Korridor von Open Charge Map, gefiltert nach Ladekarten/Betreibern
/// 4. Zeitoptimaler Ladeplan (EVRouteCore)
/// 5. Teilstrecken über die Ladestopps berechnen (je mit eigener Abfahrtszeit) und Plan nachrechnen
@MainActor
final class TripPlanningService {
    private let settings: SettingsStore
    private let weather = WeatherService()

    init(settings: SettingsStore) {
        self.settings = settings
    }

    enum PlanningError: LocalizedError {
        case noLocation
        var errorDescription: String? { "Aktueller Standort unbekannt." }
    }

    /// Route beim gewählten Anbieter; schlägt er fehl, Rückfall auf Apple Karten (mit Hinweis).
    func route(from: GeoPoint, to: GeoPoint, departure: Date?, notes: inout [String]) async throws -> RouteLeg {
        let primary = settings.router
        do {
            return try await primary.route(from: from, to: to, departure: departure)
        } catch where !(primary is AppleRoutingProvider) {
            let note = "\(primary.name) nicht erreichbar (\(error.localizedDescription)) – Apple Karten verwendet."
            if !notes.contains(note) { notes.append(note) }
            return try await AppleRoutingProvider().route(from: from, to: to, departure: departure)
        }
    }

    func plan(from origin: Place, to destination: Place, departure: Date, startSoC: Double,
              progress: @escaping (String) -> Void) async throws -> PlannedRoute {
        var origin = origin
        if origin.isCurrentLocation {
            guard let loc = LocationService.shared.location else { throw PlanningError.noLocation }
            origin = Place(name: "Mein Standort", coordinate: GeoPoint(loc.coordinate))
        }
        var notes: [String] = []

        progress("Route berechnen (\(settings.router.name)) …")
        let base = try await route(from: origin.coordinate, to: destination.coordinate, departure: departure, notes: &notes)
        let geometry = RouteGeometry(points: base.points)

        progress("Temperatur ermitteln …")
        var conditions = settings.conditions
        let tempSource: TemperatureSource
        if settings.useManualTemperature {
            tempSource = .manual
        } else {
            let mid = geometry.point(atDistance: geometry.length / 2)
            let (t, src) = await weather.temperature(at: mid, date: departure.addingTimeInterval(base.durationSeconds / 2))
            conditions.temperatureC = t
            tempSource = src
        }

        var plannerSettings = settings.planner
        plannerSettings.startSoC = startSoC
        let planner = ChargePlanner(vehicle: settings.vehicle, conditions: conditions, settings: plannerSettings)

        // Kurze Strecken ohne Ladebedarf: keine Ladesäulen abfragen.
        var candidates: [ChargingStation] = []
        let quick = try? planner.plan(route: geometry, routeDuration: base.durationSeconds, stations: [], departure: departure)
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
        let rough = try quick ?? planner.plan(route: geometry, routeDuration: base.durationSeconds,
                                              stations: candidates, departure: departure)

        // Teilstrecken über die Ladestopps, jeweils mit der geplanten Abfahrtszeit (Verkehrsprognose)
        var legs: [RouteLeg] = []
        if rough.stops.isEmpty {
            legs = [base]
        } else {
            progress("Teilstrecken berechnen …")
            let waypoints = [origin.coordinate] + rough.stops.map(\.station.location) + [destination.coordinate]
            let legDepartures = [departure] + rough.stops.map(\.departure)
            for i in 0..<(waypoints.count - 1) {
                legs.append(try await route(from: waypoints[i], to: waypoints[i + 1], departure: legDepartures[i], notes: &notes))
            }
        }

        let (refined, warnings) = planner.refine(rough, legs: legs.map {
            LegMeasurement(distanceMeters: $0.distanceMeters, duration: $0.durationSeconds)
        })

        let providers = Set(legs.map(\.provider)).sorted().joined(separator: " + ")
        return PlannedRoute(origin: origin, destination: destination, plan: refined, legs: legs,
                            routingProvider: providers, temperatureSource: tempSource,
                            warnings: warnings + notes, candidateCount: candidates.count)
    }
}
