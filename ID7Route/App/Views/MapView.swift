import SwiftUI
import MapKit
import EVRouteCore

final class StationAnnotation: NSObject, MKAnnotation {
    let station: ChargingStation
    let isPlannedStop: Bool
    var coordinate: CLLocationCoordinate2D { station.location.clCoordinate }
    var title: String? { station.name }
    var subtitle: String? { "\(station.operatorName) · \(Format.power(station.maxUsablePowerKW))" }
    init(station: ChargingStation, isPlannedStop: Bool) {
        self.station = station
        self.isPlannedStop = isPlannedStop
    }
}

final class DestinationAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    init(place: Place) { coordinate = place.coordinate.clCoordinate; title = place.name }
}

/// Gemeinsame Kartenlogik für iPhone und CarPlay.
@MainActor
enum MapStyling {
    static func color(for s: ChargingStation) -> UIColor {
        let p = s.maxUsablePowerKW
        if p >= 150 { return .systemGreen }
        if p >= 50 { return .systemOrange }
        return .systemGray
    }

    static func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        if let a = annotation as? StationAnnotation {
            let id = a.isPlannedStop ? "stop" : "station"
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: a, reuseIdentifier: id)
            v.annotation = a
            v.glyphImage = UIImage(systemName: "bolt.fill")
            v.markerTintColor = a.isPlannedStop ? .systemBlue : color(for: a.station)
            v.clusteringIdentifier = a.isPlannedStop ? nil : "stations"
            v.displayPriority = a.isPlannedStop ? .required : .defaultLow
            v.canShowCallout = false
            return v
        }
        if annotation is DestinationAnnotation {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "dest") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "dest")
            v.annotation = annotation
            v.glyphImage = UIImage(systemName: "flag.checkered")
            v.markerTintColor = .systemPink
            v.displayPriority = .required
            return v
        }
        if let cluster = annotation as? MKClusterAnnotation {
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "cluster") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: "cluster")
            v.annotation = cluster
            v.markerTintColor = .systemTeal
            v.glyphText = "\(cluster.memberAnnotations.count)"
            return v
        }
        return nil
    }

    static func renderer(for overlay: MKOverlay, activeLeg: Int?) -> MKOverlayRenderer {
        guard let line = overlay as? LegPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: line)
        let isActive = activeLeg == nil || activeLeg == line.legIndex
        r.strokeColor = isActive ? UIColor(red: 0.20, green: 0.55, blue: 1.0, alpha: 1) : UIColor.systemGray.withAlphaComponent(0.6)
        r.lineWidth = isActive ? 8 : 6
        r.lineCap = .round
        r.lineJoin = .round
        return r
    }

    /// Annotationen und Overlays abgleichen (nur Änderungen anwenden, sonst flackert die Karte).
    static func sync(mapView: MKMapView, stations: [ChargingStation], planned: PlannedRoute?, legIndex: Int?) {
        let stopIDs = Set(planned?.plan.stops.map(\.station.id) ?? [])
        var wanted: [String: MKAnnotation] = [:]
        for s in stations where !stopIDs.contains(s.id) {
            wanted["s\(s.id)"] = StationAnnotation(station: s, isPlannedStop: false)
        }
        for stop in planned?.plan.stops ?? [] {
            wanted["p\(stop.station.id)"] = StationAnnotation(station: stop.station, isPlannedStop: true)
        }
        if let d = planned?.destination { wanted["d\(d.id)"] = DestinationAnnotation(place: d) }

        func key(_ a: MKAnnotation) -> String? {
            if let s = a as? StationAnnotation { return (s.isPlannedStop ? "p" : "s") + "\(s.station.id)" }
            if let d = a as? DestinationAnnotation { return "d\(GeoPoint(d.coordinate).latitude),\(GeoPoint(d.coordinate).longitude)" }
            return nil
        }
        let existing = mapView.annotations.filter { !($0 is MKUserLocation) && !($0 is MKClusterAnnotation) }
        var existingKeys = Set<String>()
        var toRemove: [MKAnnotation] = []
        for a in existing {
            guard let k = key(a) else { continue }
            if wanted[k] == nil { toRemove.append(a) } else { existingKeys.insert(k) }
        }
        mapView.removeAnnotations(toRemove)
        mapView.addAnnotations(wanted.filter { !existingKeys.contains($0.key) }.map(\.value))

        // Overlays
        let legs = planned?.legs ?? []
        let current = mapView.overlays.compactMap { $0 as? LegPolyline }
        let signature = legs.map { "\($0.provider):\($0.distanceMeters):\($0.points.count)" }.joined(separator: "|")
        if current.first?.signature != signature || current.first?.activeLeg != legIndex {
            mapView.removeOverlays(current)
            for (i, leg) in legs.enumerated() {
                let coords = leg.points.map(\.clCoordinate)
                let line = LegPolyline(coordinates: coords, count: coords.count)
                line.legIndex = i
                line.signature = signature
                line.activeLeg = legIndex
                mapView.addOverlay(line, level: .aboveRoads)
            }
        }
    }
}

final class LegPolyline: MKPolyline {
    var legIndex = 0
    var signature = ""
    var activeLeg: Int?
}

/// Karte für das iPhone.
struct MapView: UIViewRepresentable {
    @ObservedObject var model: AppModel
    @Binding var recenterToken: Int
    var onSelect: (ChargingStation) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
        config.showsTraffic = true
        map.preferredConfiguration = config
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.setUserTrackingMode(.follow, animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        let nav = model.navigation
        MapStyling.sync(mapView: map, stations: model.visibleStations, planned: nav.route ?? model.planned,
                        legIndex: nav.isActive ? nav.legIndex : nil)

        // Navigationsmodus: 3D-Kamera, die der Fahrtrichtung folgt (wie bei Waze)
        if nav.isActive && !context.coordinator.wasNavigating {
            map.setUserTrackingMode(.followWithHeading, animated: true)
            let cam = map.camera
            cam.pitch = 55
            cam.centerCoordinateDistance = 600
            map.setCamera(cam, animated: true)
        } else if !nav.isActive && context.coordinator.wasNavigating {
            map.setUserTrackingMode(.follow, animated: true)
            let cam = map.camera
            cam.pitch = 0
            map.setCamera(cam, animated: true)
        }
        context.coordinator.wasNavigating = nav.isActive

        // Neu geplante Route komplett zeigen
        if let p = model.planned, !nav.isActive, context.coordinator.shownPlanArrival != p.plan.arrival {
            context.coordinator.shownPlanArrival = p.plan.arrival
            var rect = MKMapRect.null
            for leg in p.legs { rect = rect.union(leg.mkPolyline.boundingMapRect) }
            if !rect.isNull {
                map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 120, left: 40, bottom: 320, right: 40), animated: true)
            }
        }

        if context.coordinator.recenterToken != recenterToken {
            context.coordinator.recenterToken = recenterToken
            map.setUserTrackingMode(nav.isActive ? .followWithHeading : .follow, animated: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapView
        var wasNavigating = false
        var shownPlanArrival: Date?
        var recenterToken = 0

        init(_ parent: MapView) { self.parent = parent }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            MapStyling.view(for: annotation, in: mapView)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            MapStyling.renderer(for: overlay, activeLeg: (overlay as? LegPolyline)?.activeLeg)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            parent.model.loadStations(in: mapView.region)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let a = view.annotation as? StationAnnotation {
                parent.onSelect(a.station)
                mapView.deselectAnnotation(a, animated: false)
            } else if let c = view.annotation as? MKClusterAnnotation {
                mapView.showAnnotations(c.memberAnnotations, animated: true)
            }
        }
    }
}
