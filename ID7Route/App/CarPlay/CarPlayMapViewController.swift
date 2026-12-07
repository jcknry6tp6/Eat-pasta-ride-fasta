import UIKit
import MapKit
import Combine
import EVRouteCore

/// Kartenansicht im CarPlay-Fenster. Zeichnet Route, Ladestopps und Ladesäulen.
@MainActor
final class CarPlayMapViewController: UIViewController, MKMapViewDelegate {
    private let model: AppModel
    private let mapView = MKMapView()
    private var bag = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        mapView.frame = view.bounds
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.delegate = self
        mapView.showsUserLocation = true
        mapView.pointOfInterestFilter = .excludingAll
        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
        config.showsTraffic = true
        mapView.preferredConfiguration = config
        view.addSubview(mapView)
        mapView.setUserTrackingMode(.follow, animated: false)

        model.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &bag)
        sync()
    }

    private func sync() {
        let nav = model.navigation
        MapStyling.sync(mapView: mapView, stations: model.visibleStations, planned: nav.route ?? model.planned,
                        legIndex: nav.isActive ? nav.legIndex : nil)
    }

    func recenter() {
        mapView.setUserTrackingMode(model.navigation.isActive ? .followWithHeading : .follow, animated: true)
    }

    func zoom(by factor: Double) {
        var region = mapView.region
        region.span.latitudeDelta = min(90, region.span.latitudeDelta * factor)
        region.span.longitudeDelta = min(180, region.span.longitudeDelta * factor)
        mapView.setRegion(region, animated: true)
    }

    func setNavigating(_ on: Bool) {
        mapView.setUserTrackingMode(on ? .followWithHeading : .follow, animated: true)
        let cam = mapView.camera
        cam.pitch = on ? 50 : 0
        if on { cam.centerCoordinateDistance = 700 }
        mapView.setCamera(cam, animated: true)
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        MapStyling.view(for: annotation, in: mapView)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        MapStyling.renderer(for: overlay, activeLeg: (overlay as? LegPolyline)?.activeLeg)
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        // Im Auto ohne iPhone-Bildschirm: Ladesäulen für den CarPlay-Ausschnitt nachladen.
        if !model.navigation.isActive { model.loadStations(in: mapView.region) }
    }
}
