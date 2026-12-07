import Foundation
import MapKit
import AVFoundation
import Combine
import EVRouteCore

/// Turn-by-Turn-Navigation über die Teilstrecken eines Plans.
/// Nutzt die Abbiegeanweisungen von Apple Karten (`MKRoute.Step`), verfolgt den Standort auf der Route,
/// sagt Manöver an und berechnet bei Abweichung neu.
@MainActor
final class NavigationEngine: ObservableObject {
    struct Maneuver: Equatable {
        var instruction: String
        var symbol: String
        var distance: CLLocationDistance
    }

    @Published private(set) var isActive = false
    @Published private(set) var route: PlannedRoute?
    @Published private(set) var legIndex = 0
    @Published private(set) var current: Maneuver?
    @Published private(set) var next: Maneuver?
    @Published private(set) var remainingDistance: CLLocationDistance = 0
    @Published private(set) var remainingTime: TimeInterval = 0
    @Published private(set) var eta: Date?
    /// Gesetzt, wenn ein Ladestopp erreicht wurde. Weiterfahrt mit `continueAfterStop()`.
    @Published private(set) var arrivedAtStop: ChargeStop?
    @Published private(set) var arrivedAtDestination = false
    @Published private(set) var isRerouting = false
    @Published private(set) var speedKmh: Double = 0

    var voiceEnabled = true

    // Geometrie der aktuellen Teilstrecke
    private var points: [MKMapPoint] = []
    private var cumulative: [Double] = []
    private var stepEnds: [Double] = []
    private var steps: [MKRoute.Step] = []
    private var lastIndex = 0
    private var offRouteCount = 0
    private var announced: Set<String> = []
    private var cancellable: AnyCancellable?
    private let speech = AVSpeechSynthesizer()

    // MARK: Steuerung

    func start(_ planned: PlannedRoute) {
        route = planned
        legIndex = 0
        arrivedAtStop = nil
        arrivedAtDestination = false
        isActive = true
        loadLeg()
        configureAudio()
        LocationService.shared.setNavigating(true)
        cancellable = LocationService.shared.updates.sink { [weak self] loc in self?.update(loc) }
        if let loc = LocationService.shared.location { update(loc) }
        speak("Route gestartet. \(planned.plan.stops.count) Ladestopps geplant.")
    }

    func stop() {
        isActive = false
        cancellable = nil
        route = nil
        current = nil
        next = nil
        arrivedAtStop = nil
        LocationService.shared.setNavigating(false)
        speech.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func continueAfterStop() {
        guard let r = route, legIndex < r.legs.count - 1 else { return }
        arrivedAtStop = nil
        legIndex += 1
        loadLeg()
        if let loc = LocationService.shared.location { update(loc) }
        speak("Weiterfahrt Richtung \(r.legDestinations[legIndex].name).")
    }

    // MARK: Geometrie

    private func loadLeg() {
        guard let r = route, legIndex < r.legs.count else { return }
        let leg = r.legs[legIndex]
        let count = leg.polyline.pointCount
        let raw = leg.polyline.points()
        points = (0..<count).map { raw[$0] }
        cumulative = [0]
        for i in 1..<max(1, points.count) {
            cumulative.append(cumulative[i - 1] + points[i - 1].distance(to: points[i]))
        }
        steps = leg.steps.filter { $0.distance > 0 || !$0.instructions.isEmpty }
        // Schritt-Enden auf die Polylinien-Länge skalieren
        let stepTotal = steps.reduce(0) { $0 + $1.distance }
        let scale = stepTotal > 0 ? (cumulative.last ?? 0) / stepTotal : 1
        var acc = 0.0
        stepEnds = steps.map { step -> Double in
            acc += step.distance * scale
            return acc
        }
        lastIndex = 0
        offRouteCount = 0
        announced = []
    }

    /// Projektion auf die Polylinie in der Nähe der letzten Position.
    private func project(_ p: MKMapPoint) -> (along: Double, offset: Double, index: Int) {
        guard points.count > 1 else { return (0, .greatestFiniteMagnitude, 0) }
        func search(_ range: Range<Int>) -> (Double, Double, Int) {
            var best = (0.0, Double.greatestFiniteMagnitude, 0)
            for i in range {
                let a = points[i], b = points[i + 1]
                let dx = b.x - a.x, dy = b.y - a.y
                let len2 = dx * dx + dy * dy
                let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                let q = MKMapPoint(x: a.x + t * dx, y: a.y + t * dy)
                let d = q.distance(to: p)
                if d < best.1 { best = (cumulative[i] + t * (cumulative[i + 1] - cumulative[i]), d, i) }
            }
            return best
        }
        let lo = max(0, lastIndex - 20), hi = min(points.count - 1, lastIndex + 400)
        var r = search(lo..<hi)
        if r.1 > 100 { r = search(0..<(points.count - 1)) }
        return r
    }

    // MARK: Fortschritt

    private func update(_ location: CLLocation) {
        guard isActive, arrivedAtStop == nil, !arrivedAtDestination, let r = route else { return }
        speedKmh = max(0, location.speed * 3.6)
        let (along, offset, index) = project(MKMapPoint(location.coordinate))
        lastIndex = index
        let legLength = cumulative.last ?? 0
        let remainingLeg = max(0, legLength - along)

        // Neu berechnen, wenn mehrfach hintereinander > 60 m neben der Route
        if offset > 60 && location.horizontalAccuracy < 50 {
            offRouteCount += 1
            if offRouteCount >= 3 && !isRerouting { reroute(from: location) }
        } else {
            offRouteCount = 0
        }

        // Aktueller Schritt
        let stepIdx = stepEnds.firstIndex { $0 > along + 5 } ?? max(0, steps.count - 1)
        // Anweisung eines Schritts beschreibt das Manöver am Anfang des Schritts → als „nächstes Manöver“
        // gilt der Schritt nach dem aktuellen.
        let upcoming = min(stepIdx + 1, steps.count - 1)
        if steps.indices.contains(upcoming) {
            let dist = max(0, stepEnds[stepIdx] - along)
            let text = steps[upcoming].instructions.isEmpty ? "Ziel erreicht" : steps[upcoming].instructions
            current = Maneuver(instruction: text, symbol: Self.symbol(for: text), distance: dist)
            if steps.indices.contains(upcoming + 1) {
                let t = steps[upcoming + 1].instructions
                next = Maneuver(instruction: t, symbol: Self.symbol(for: t), distance: stepEnds[upcoming] - stepEnds[stepIdx])
            } else {
                next = nil
            }
            announce(step: upcoming, distance: dist, text: text)
        }

        // Restzeit: Restzeit dieser Teilstrecke (anteilig) + Plan für die folgenden Teilstrecken
        let leg = r.legs[legIndex]
        let fraction = legLength > 0 ? remainingLeg / legLength : 0
        var time = leg.expectedTravelTime * fraction
        var dist = remainingLeg
        for k in (legIndex + 1)..<max(legIndex + 1, r.legs.count) {
            time += r.legs[k].expectedTravelTime
            dist += r.legs[k].distance
        }
        for s in r.plan.stops.dropFirst(legIndex) { time += s.departure.timeIntervalSince(s.arrival) }
        remainingTime = time
        remainingDistance = dist
        eta = Date().addingTimeInterval(time)

        // Ankunft
        if remainingLeg < 35 {
            if legIndex < r.plan.stops.count {
                let stop = r.plan.stops[legIndex]
                arrivedAtStop = stop
                speak("Ladestopp erreicht: \(stop.station.name). Laden bis \(Int(stop.departureSoC * 100)) Prozent, etwa \(Int(stop.chargeDuration / 60)) Minuten.")
            } else {
                arrivedAtDestination = true
                speak("Sie haben Ihr Ziel erreicht.")
            }
        }
    }

    private func reroute(from location: CLLocation) {
        guard let r = route else { return }
        isRerouting = true
        let target = r.legDestinations[legIndex].coordinate
        Task {
            defer { self.isRerouting = false; self.offRouteCount = 0 }
            guard let newLeg = try? await TripPlanningService.route(from: GeoPoint(location.coordinate), to: target, departure: nil),
                  var updated = self.route else { return }
            updated.legs[self.legIndex] = newLeg
            self.route = updated
            self.loadLeg()
            self.speak("Route wird neu berechnet.")
        }
    }

    // MARK: Sprache

    private func announce(step: Int, distance: CLLocationDistance, text: String) {
        let thresholds: [(Double, String)] = speedKmh > 90
            ? [(2000, "In 2 Kilometern"), (800, "In 800 Metern"), (250, "Gleich")]
            : [(1000, "In 1 Kilometer"), (300, "In 300 Metern"), (60, "Jetzt")]
        for (limit, prefix) in thresholds where distance <= limit {
            let key = "\(legIndex)-\(step)-\(Int(limit))"
            if !announced.contains(key) {
                // Alle größeren Schwellen als erledigt markieren, damit nur die aktuellste angesagt wird
                for (l, _) in thresholds where l >= limit { announced.insert("\(legIndex)-\(step)-\(Int(l))") }
                speak("\(prefix): \(text)")
            }
            break
        }
    }

    private func configureAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
    }

    private func speak(_ text: String) {
        guard voiceEnabled else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "de-DE")
        speech.speak(u)
    }

    /// Symbol aus dem Anweisungstext ableiten. Apple Karten liefert keinen Manövertyp, daher Heuristik.
    static func symbol(for instruction: String) -> String {
        let s = instruction.lowercased()
        if s.contains("kreisverkehr") || s.contains("roundabout") { return "arrow.triangle.turn.up.right.circle" }
        if s.contains("ausfahrt") || s.contains("exit") { return "arrow.up.right" }
        if s.contains("wenden") || s.contains("u-turn") { return "arrow.uturn.left" }
        if s.contains("halb links") || s.contains("slight left") { return "arrow.up.left" }
        if s.contains("halb rechts") || s.contains("slight right") { return "arrow.up.right" }
        if s.contains("links") || s.contains("left") { return "arrow.turn.up.left" }
        if s.contains("rechts") || s.contains("right") { return "arrow.turn.up.right" }
        if s.contains("ziel") || s.contains("destination") || s.contains("ankunft") { return "flag.checkered" }
        return "arrow.up"
    }
}
