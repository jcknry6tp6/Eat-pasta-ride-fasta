import Foundation
import UIKit
import MapKit
import Combine
import EVRouteCore

/// Zentraler Zustand, geteilt zwischen iPhone-Oberfläche und CarPlay.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings = SettingsStore()
    let trips = TripStore()
    let navigation = NavigationEngine()
    private(set) lazy var planning = TripPlanningService(settings: settings)

    // Kartenansicht
    @Published var visibleStations: [ChargingStation] = []
    @Published var stationsMessage: String?
    @Published var selectedStation: ChargingStation?

    // Planung
    @Published var origin: Place = .currentLocation
    @Published var destination: Place?
    @Published var departure = Date()
    @Published var startSoC: Double = 0.8
    @Published private(set) var planned: PlannedRoute?
    @Published private(set) var isPlanning = false
    @Published private(set) var planningStatus = ""
    @Published var planError: String?

    private var stationTask: Task<Void, Never>?
    private var stationCache: [Int: ChargingStation] = [:]
    private var bag = Set<AnyCancellable>()

    private init() {
        startSoC = settings.planner.startSoC
        // Änderungen in Unterobjekten an SwiftUI weiterreichen
        settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        navigation.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        trips.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        navigation.voiceEnabled = settings.voiceGuidance
    }

    // MARK: Ladesäulen im Kartenausschnitt

    /// Lädt Ladesäulen für den sichtbaren Bereich (mit Verzögerung, damit beim Verschieben nicht jede Bewegung abfragt).
    func loadStations(in region: MKCoordinateRegion) {
        stationTask?.cancel()
        guard region.span.latitudeDelta < 1.5 else {
            stationsMessage = "Zum Anzeigen der Ladesäulen hineinzoomen"
            applyFilterToCache(in: nil)
            return
        }
        guard !settings.ocmAPIKey.isEmpty else {
            stationsMessage = "Open-Charge-Map-Key in den Einstellungen eintragen"
            return
        }
        let box = GeoBox(minLat: region.center.latitude - region.span.latitudeDelta / 2,
                         minLon: region.center.longitude - region.span.longitudeDelta / 2,
                         maxLat: region.center.latitude + region.span.latitudeDelta / 2,
                         maxLon: region.center.longitude + region.span.longitudeDelta / 2)
        stationTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            do {
                let client = OpenChargeMapClient(apiKey: settings.ocmAPIKey)
                let list = try await client.fetchStations(in: box, minPowerKW: min(settings.baseFilter.minPowerKW, 22),
                                                          maxResults: 500, operators: settings.operatorNames)
                guard !Task.isCancelled else { return }
                for s in list { stationCache[s.id] = s }
                stationsMessage = list.count >= 500 ? "Viele Treffer – für alle Säulen weiter hineinzoomen" : nil
                applyFilterToCache(in: box)
            } catch {
                stationsMessage = error.localizedDescription
            }
        }
    }

    func applyFilterToCache(in box: GeoBox?) {
        let f = settings.effectiveFilter
        visibleStations = stationCache.values.filter { s in
            (box?.contains(s.location) ?? true) && f.matches(s)
        }
    }

    func refreshOperators() async {
        guard !settings.ocmAPIKey.isEmpty else { return }
        if let ops = try? await OpenChargeMapClient(apiKey: settings.ocmAPIKey).fetchOperators(), !ops.isEmpty {
            settings.operators = ops
        }
    }

    // MARK: Planung

    func plan() async {
        guard let destination else { return }
        isPlanning = true
        planError = nil
        defer { isPlanning = false }
        do {
            planned = try await planning.plan(from: origin, to: destination, departure: departure, startSoC: startSoC) { [weak self] s in
                Task { @MainActor in self?.planningStatus = s }
            }
        } catch {
            planError = error.localizedDescription
        }
    }

    func clearPlan() {
        planned = nil
        destination = nil
        planError = nil
    }

    func load(_ trip: SavedTrip) {
        origin = trip.origin
        destination = trip.destination
        departure = max(trip.departure, Date())
        startSoC = trip.startSoC
    }

    func saveCurrentAsTrip(name: String? = nil) {
        guard let destination else { return }
        let trip = SavedTrip(name: name ?? destination.name, origin: origin, destination: destination,
                             departure: departure, startSoC: startSoC, lastPlan: planned?.plan)
        trips.save(trip)
    }

    /// Startet die Navigation. Liegt die geplante Abfahrt in der Zukunft, wird vorher ab jetzt neu geplant.
    func startNavigation() async {
        guard let p = planned else { return }
        let here = LocationService.shared.location.map { GeoPoint($0.coordinate) }
        let farFromOrigin = here.map { p.origin.coordinate.distance(to: $0) > 2_000 } ?? false
        if abs(p.plan.departure.timeIntervalSinceNow) > 15 * 60 || farFromOrigin {
            departure = Date()
            if farFromOrigin { origin = .currentLocation }
            await plan()
        }
        guard let fresh = planned else { return }
        navigation.voiceEnabled = settings.voiceGuidance
        navigation.start(fresh)
    }

    // MARK: Übergabe an andere Apps

    /// Teilstrecke in Waze öffnen (Waze kennt keine Zwischenziele → immer nur bis zum nächsten Stopp).
    func openInWaze(_ place: Place) {
        let c = place.coordinate
        if let url = URL(string: "waze://?ll=\(c.latitude),\(c.longitude)&navigate=yes"),
           UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else if let web = URL(string: "https://waze.com/ul?ll=\(c.latitude),\(c.longitude)&navigate=yes") {
            UIApplication.shared.open(web)
        }
    }

    func openInAppleMaps(_ place: Place) {
        place.mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }
}
