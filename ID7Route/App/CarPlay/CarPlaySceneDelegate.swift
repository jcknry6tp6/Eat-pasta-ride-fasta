import UIKit
import CarPlay
import MapKit
import Combine
import EVRouteCore

/// CarPlay-Navigation (CPMapTemplate).
/// Voraussetzung: Entitlement `com.apple.developer.carplay-maps`, das Apple auf Antrag freigeben muss.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPMapTemplateDelegate {
    private var interfaceController: CPInterfaceController?
    private var window: CPWindow?
    private var mapVC: CarPlayMapViewController?
    private var mapTemplate: CPMapTemplate?
    private var session: CPNavigationSession?
    private var activeTrip: CPTrip?
    private var lastInstruction: String?
    private var currentManeuver: CPManeuver?
    private var shownStopAlertFor: Int?
    private var bag = Set<AnyCancellable>()

    private var model: AppModel { AppModel.shared }

    // MARK: Verbindung

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController, to window: CPWindow) {
        self.interfaceController = interfaceController
        self.window = window
        let vc = CarPlayMapViewController(model: model)
        window.rootViewController = vc
        mapVC = vc
        LocationService.shared.requestAccess()

        let template = CPMapTemplate()
        template.mapDelegate = self
        mapTemplate = template
        configureBrowseButtons()
        interfaceController.setRootTemplate(template, animated: true, completion: nil)

        observeNavigation()
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController, from window: CPWindow) {
        bag.removeAll()
        self.interfaceController = nil
        self.window = nil
        mapVC = nil
        mapTemplate = nil
        session = nil
    }

    // MARK: Buttons

    private func configureBrowseButtons() {
        guard let t = mapTemplate else { return }
        let trips = CPBarButton(title: "Fahrten") { [weak self] _ in self?.showTrips() }
        let chargers = CPBarButton(title: "Laden") { [weak self] _ in self?.showNearbyChargers() }
        let routing = CPBarButton(title: "Routing") { [weak self] _ in self?.showRoutingChoice() }
        t.leadingNavigationBarButtons = [trips, routing]
        t.trailingNavigationBarButtons = [chargers]

        let recenter = CPMapButton { [weak self] _ in self?.mapVC?.recenter() }
        recenter.image = UIImage(systemName: "location.fill")
        let zoomIn = CPMapButton { [weak self] _ in self?.mapVC?.zoom(by: 0.5) }
        zoomIn.image = UIImage(systemName: "plus.magnifyingglass")
        let zoomOut = CPMapButton { [weak self] _ in self?.mapVC?.zoom(by: 2) }
        zoomOut.image = UIImage(systemName: "minus.magnifyingglass")
        t.mapButtons = [recenter, zoomIn, zoomOut]
    }

    private func configureNavigationButtons() {
        guard let t = mapTemplate else { return }
        let end = CPBarButton(title: "Beenden") { [weak self] _ in
            self?.model.navigation.stop()
        }
        t.leadingNavigationBarButtons = []
        t.trailingNavigationBarButtons = [end]
    }

    // MARK: Listen

    private func showTrips() {
        let trips = model.trips.upcoming.prefix(10)
        var items: [CPListItem] = trips.map { trip in
            let item = CPListItem(text: trip.name, detailText: "\(Format.dateTime(trip.departure)) · \(trip.destination.name)")
            item.handler = { [weak self] _, done in
                guard let self else { done(); return }
                self.model.load(trip)
                self.model.departure = Date()   // im Auto: ab jetzt planen
                self.planAndPreview(done: done)
            }
            return item
        }
        if let current = model.planned {
            let item = CPListItem(text: "Aktuelle Planung", detailText: current.destination.name)
            item.handler = { [weak self] _, done in
                self?.showPreview(for: current)
                done()
            }
            items.insert(item, at: 0)
        }
        let section = CPListSection(items: items.isEmpty
            ? [CPListItem(text: "Keine geplanten Fahrten", detailText: "Fahrten auf dem iPhone planen und speichern")]
            : items)
        interfaceController?.pushTemplate(CPListTemplate(title: "Fahrten", sections: [section]), animated: true, completion: nil)
    }

    /// Routing-Anbieter und Ladekarten im Auto umschalten.
    private func showRoutingChoice() {
        let settings = model.settings
        let routingItems: [CPListItem] = RoutingProviderKind.allCases.map { kind in
            let active = settings.routingProvider == kind
            let hasKey: Bool
            switch kind {
            case .tomtom: hasKey = !settings.tomtomAPIKey.isEmpty
            case .google: hasKey = !settings.googleAPIKey.isEmpty
            case .apple: hasKey = true
            }
            let item = CPListItem(text: kind.title, detailText: hasKey ? nil : "Kein Key – Apple wird verwendet",
                                  image: nil, accessoryImage: active ? UIImage(systemName: "checkmark") : nil,
                                  accessoryType: .none)
            item.handler = { [weak self] _, done in
                settings.routingProvider = kind
                done()
                self?.interfaceController?.popTemplate(animated: true, completion: nil)
            }
            return item
        }
        let cardItems: [CPListItem] = settings.providers.map { p in
            let item = CPListItem(text: p.name, detailText: p.isEnabled ? "Aktiv" : "Aus",
                                  image: nil, accessoryImage: p.isEnabled ? UIImage(systemName: "checkmark") : nil,
                                  accessoryType: .none)
            item.handler = { [weak self] _, done in
                if let i = settings.providers.firstIndex(where: { $0.id == p.id }) {
                    settings.providers[i].isEnabled.toggle()
                }
                self?.model.applyFilterToCache(in: nil)
                done()
                self?.interfaceController?.popTemplate(animated: true, completion: nil)
            }
            return item
        }
        var sections = [CPListSection(items: routingItems, header: "Routing-Anbieter", sectionIndexTitle: nil)]
        if !cardItems.isEmpty {
            sections.append(CPListSection(items: cardItems, header: "Ladekarten", sectionIndexTitle: nil))
        }
        interfaceController?.pushTemplate(CPListTemplate(title: "Anbieter", sections: sections), animated: true, completion: nil)
    }

    private func showNearbyChargers() {
        let here = LocationService.shared.location.map { GeoPoint($0.coordinate) }
        let stations = model.visibleStations
            .sorted { a, b in
                guard let h = here else { return a.maxUsablePowerKW > b.maxUsablePowerKW }
                return a.location.distance(to: h) < b.location.distance(to: h)
            }
            .prefix(12)
        let items: [CPListItem] = stations.map { s in
            let dist = here.map { Format.distance(s.location.distance(to: $0)) } ?? ""
            let item = CPListItem(text: s.name, detailText: "\(s.operatorName) · \(Format.power(s.maxUsablePowerKW)) · \(dist)")
            item.handler = { [weak self] _, done in
                guard let self else { done(); return }
                self.model.origin = .currentLocation
                self.model.destination = Place(name: s.name, coordinate: s.location)
                self.model.departure = Date()
                self.planAndPreview(done: done)
            }
            return item
        }
        let section = CPListSection(items: items.isEmpty
            ? [CPListItem(text: "Keine Ladesäulen geladen", detailText: "Karte auf dem iPhone öffnen oder Filter prüfen")]
            : items)
        interfaceController?.pushTemplate(CPListTemplate(title: "Ladesäulen in der Nähe", sections: [section]),
                                          animated: true, completion: nil)
    }

    private func planAndPreview(done: @escaping () -> Void) {
        Task {
            await model.plan()
            done()
            if let p = model.planned {
                interfaceController?.popToRootTemplate(animated: true, completion: nil)
                showPreview(for: p)
            } else if let err = model.planError {
                let alert = CPAlertTemplate(titleVariants: [err], actions: [
                    CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in
                        self?.interfaceController?.dismissTemplate(animated: true, completion: nil)
                    }
                ])
                interfaceController?.presentTemplate(alert, animated: true, completion: nil)
            }
        }
    }

    // MARK: Fahrtvorschau

    private func makeTrip(for p: PlannedRoute) -> CPTrip {
        let plan = p.plan
        let summary = "\(plan.stops.count) Ladestopps · \(Format.duration(plan.totalDuration))"
        let info = "Ankunft \(Format.time(plan.arrival)) · Akku \(Format.soc(plan.arrivalSoC))"
        let choice = CPRouteChoice(summaryVariants: [summary, "\(plan.stops.count) Stopps"],
                                   additionalInformationVariants: [info],
                                   selectionSummaryVariants: [summary])
        let origin = p.origin.mapItem
        return CPTrip(origin: origin, destination: p.destination.mapItem, routeChoices: [choice])
    }

    private func showPreview(for p: PlannedRoute) {
        let trip = makeTrip(for: p)
        activeTrip = trip
        mapTemplate?.showTripPreviews([trip], textConfiguration: CPTripPreviewTextConfiguration(
            startButtonTitle: "Los", additionalRoutesButtonTitle: nil, overviewButtonTitle: "Übersicht"))
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        Task { @MainActor in
            self.mapTemplate?.hideTripPreviews()
            await self.model.startNavigation()
        }
    }

    nonisolated func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        Task { @MainActor in self.model.navigation.stop() }
    }

    // MARK: Navigation spiegeln

    private func observeNavigation() {
        let nav = model.navigation
        nav.$isActive.removeDuplicates().sink { [weak self] active in
            guard let self else { return }
            if active { self.beginSession() } else { self.endSession() }
        }.store(in: &bag)

        nav.$current.sink { [weak self] m in self?.updateManeuver(m) }.store(in: &bag)

        nav.$remainingTime.throttle(for: .seconds(5), scheduler: RunLoop.main, latest: true).sink { [weak self] _ in
            guard let self, let trip = self.activeTrip, nav.isActive else { return }
            let est = CPTravelEstimates(distanceRemaining: Measurement(value: nav.remainingDistance, unit: UnitLength.meters),
                                        timeRemaining: nav.remainingTime)
            self.mapTemplate?.updateEstimates(est, for: trip)
        }.store(in: &bag)

        nav.$arrivedAtStop.sink { [weak self] stop in
            guard let self, let stop, self.shownStopAlertFor != stop.station.id else { return }
            self.shownStopAlertFor = stop.station.id
            let alert = CPNavigationAlert(
                titleVariants: ["Ladestopp: \(stop.station.name)"],
                subtitleVariants: ["Laden auf \(Format.soc(stop.departureSoC)) · ca. \(Format.duration(stop.chargeDuration))"],
                image: UIImage(systemName: "bolt.fill"),
                primaryAction: CPAlertAction(title: "Weiterfahren", style: .default) { _ in
                    AppModel.shared.navigation.continueAfterStop()
                },
                secondaryAction: CPAlertAction(title: "Später", style: .cancel) { _ in },
                duration: 0)
            self.mapTemplate?.present(navigationAlert: alert, animated: true)
        }.store(in: &bag)
    }

    private func beginSession() {
        guard let t = mapTemplate, let p = model.navigation.route else { return }
        t.hideTripPreviews()
        let trip = activeTrip ?? makeTrip(for: p)
        activeTrip = trip
        session = t.startNavigationSession(for: trip)
        lastInstruction = nil
        shownStopAlertFor = nil
        configureNavigationButtons()
        mapVC?.setNavigating(true)
    }

    private func endSession() {
        session?.finishTrip()
        session = nil
        activeTrip = nil
        currentManeuver = nil
        configureBrowseButtons()
        mapVC?.setNavigating(false)
    }

    private func updateManeuver(_ m: NavigationEngine.Maneuver?) {
        guard let session, let m else { return }
        if m.instruction != lastInstruction {
            lastInstruction = m.instruction
            let man = CPManeuver()
            man.instructionVariants = [m.instruction]
            man.symbolImage = UIImage(systemName: m.symbol)
            man.initialTravelEstimates = CPTravelEstimates(distanceRemaining: Measurement(value: m.distance, unit: UnitLength.meters),
                                                           timeRemaining: 0)
            session.upcomingManeuvers = [man]
            currentManeuver = man
        } else if let man = currentManeuver {
            session.updateEstimates(CPTravelEstimates(distanceRemaining: Measurement(value: m.distance, unit: UnitLength.meters),
                                                      timeRemaining: 0), for: man)
        }
    }
}
