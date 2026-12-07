import Foundation

public struct PlannerSettings: Codable, Hashable, Sendable {
    /// Ladestand bei Abfahrt (0…1)
    public var startSoC: Double
    /// Mindest-Ladestand bei Ankunft an einer Ladesäule (Reserve)
    public var minSoCAtCharger: Double
    /// Mindest-Ladestand bei Ankunft am Ziel
    public var minSoCAtDestination: Double
    /// Höchstens bis zu diesem SoC laden (oberhalb wird es langsam)
    public var maxChargeSoC: Double
    /// Fixe Zeit pro Ladestopp (Abfahrt, Parken, Anstecken, Freischalten), Sekunden
    public var stopOverhead: TimeInterval
    /// Maximaler Abstand einer Säule von der Route (km, Luftlinie)
    public var corridorKm: Double
    /// Umrechnung Luftlinien-Abstand → Umweg auf der Straße (hin + zurück)
    public var detourRoadFactor: Double

    public init(startSoC: Double = 0.8, minSoCAtCharger: Double = 0.10, minSoCAtDestination: Double = 0.15,
                maxChargeSoC: Double = 0.85, stopOverhead: TimeInterval = 4 * 60, corridorKm: Double = 5,
                detourRoadFactor: Double = 1.4) {
        self.startSoC = startSoC; self.minSoCAtCharger = minSoCAtCharger; self.minSoCAtDestination = minSoCAtDestination
        self.maxChargeSoC = maxChargeSoC; self.stopOverhead = stopOverhead; self.corridorKm = corridorKm
        self.detourRoadFactor = detourRoadFactor
    }
}

public struct ChargeStop: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { station.id }
    public var station: ChargingStation
    /// Distanz entlang der Hauptroute (m)
    public var distanceAlongRoute: Double
    public var arrivalSoC: Double
    public var departureSoC: Double
    public var chargeDuration: TimeInterval
    public var arrival: Date
    public var departure: Date
    public var energyKWh: Double
}

public struct TripPlan: Codable, Hashable, Sendable {
    public var departure: Date
    public var arrival: Date
    public var stops: [ChargeStop]
    public var driveDuration: TimeInterval
    public var chargeDuration: TimeInterval
    public var distanceMeters: Double
    public var arrivalSoC: Double
    public var temperatureC: Double
    public var avgConsumptionKWhPer100: Double

    public var totalDuration: TimeInterval { arrival.timeIntervalSince(departure) }
}

public enum PlannerError: Error, LocalizedError, Equatable {
    case unreachable(reason: String)
    public var errorDescription: String? {
        switch self {
        case .unreachable(let r): return "Keine Route mit den gewählten Ladesäulen möglich: \(r)"
        }
    }
}

/// Zeitoptimale Ladeplanung entlang einer festen Route.
///
/// Verfahren: dynamische Programmierung über (Knoten, Ankunfts-SoC in 1-%-Schritten).
/// Knoten = Start, alle Kandidaten-Säulen (nach Position sortiert), Ziel.
/// Von jeder Säule aus werden für jeden erreichbaren Folgeknoten mehrere Lade-Ziele geprüft:
/// „gerade genug“ sowie +5/+10/+20 Prozentpunkte. So kann der Planer z. B. an einer schnellen Säule
/// etwas mehr laden, um eine langsame zu überspringen. Minimiert wird die Gesamtreisezeit
/// (Fahrzeit + Umweg + Ladezeit + Stopp-Pauschale).
///
/// Annahmen: gleichmäßige Durchschnittsgeschwindigkeit entlang der Route; Ladeleistung = Minimum aus
/// Fahrzeugkurve und Säulenleistung; keine Belegung/Wartezeit; kein Höhenprofil.
public struct ChargePlanner: Sendable {
    public let vehicle: VehicleProfile
    public let conditions: DrivingConditions
    public let settings: PlannerSettings

    public init(vehicle: VehicleProfile, conditions: DrivingConditions, settings: PlannerSettings) {
        self.vehicle = vehicle; self.conditions = conditions; self.settings = settings
    }

    private struct Node {
        let along: Double
        let detourMeters: Double // einfacher Umweg (Route → Säule)
        let station: ChargingStation?
        let table: [TimeInterval]
    }

    private struct Label {
        var time: TimeInterval
        var prevNode: Int
        var prevSoC: Int
        var departSoC: Int
    }

    /// - Parameters:
    ///   - route: Geometrie der Route
    ///   - routeDuration: erwartete Fahrzeit ohne Laden (z. B. von Apple Karten, verkehrsabhängig)
    ///   - stations: Kandidaten (bereits gefiltert)
    ///   - departure: Abfahrtszeit
    public func plan(route: RouteGeometry, routeDuration: TimeInterval, stations: [ChargingStation],
                     departure: Date) throws -> TripPlan {
        let length = route.length
        guard length > 0 else { throw PlannerError.unreachable(reason: "Route hat keine Länge.") }
        let avgSpeedMS = length / max(routeDuration, 1)
        let avgSpeedKmh = avgSpeedMS * 3.6
        let model = ConsumptionModel(vehicle: vehicle, conditions: conditions)
        let kWhPerM = model.kWhPerKm(avgSpeedKmh: avgSpeedKmh) / 1000
        // Für Umwege: Landstraße/Stadt, langsamer
        let detourSpeedMS = 50 / 3.6
        let detourKWhPerM = model.kWhPerKm(avgSpeedKmh: 50) / 1000

        // Tabellen nach Leistung cachen (gleiche Leistung → gleiche Ladezeiten)
        var tableCache: [Int: [TimeInterval]] = [:]
        func table(for power: Double) -> [TimeInterval] {
            let key = Int(power.rounded())
            if let t = tableCache[key] { return t }
            let t = vehicle.cumulativeChargeTable(stationPowerKW: Double(key))
            tableCache[key] = t
            return t
        }

        var nodes: [Node] = [Node(along: 0, detourMeters: 0, station: nil, table: [])]
        let candidates = stations.compactMap { s -> Node? in
            let p = route.project(s.location)
            guard p.offset <= settings.corridorKm * 1000, p.along > 1000, p.along < length - 1000 else { return nil }
            let power = s.maxCCSPowerKW > 0 ? s.maxCCSPowerKW : s.maxUsablePowerKW
            guard power > 0 else { return nil }
            return Node(along: p.along, detourMeters: p.offset * settings.detourRoadFactor,
                        station: s, table: table(for: power))
        }.sorted { $0.along < $1.along }
        nodes += candidates
        nodes.append(Node(along: length, detourMeters: 0, station: nil, table: []))
        let destIndex = nodes.count - 1

        let maxSoC = Int((settings.maxChargeSoC * 100).rounded())
        let reserve = Int((settings.minSoCAtCharger * 100).rounded(.up))
        let destReserve = Int((settings.minSoCAtDestination * 100).rounded(.up))
        let startSoC = Int((settings.startSoC * 100).rounded(.down))

        // Energie in %-Punkten und Zeit von i nach j (inkl. Umweg raus aus i und rein zu j)
        func leg(_ i: Int, _ j: Int) -> (socPct: Double, time: TimeInterval) {
            let main = nodes[j].along - nodes[i].along
            let detour = nodes[i].detourMeters + nodes[j].detourMeters // raus aus i + rein zu j
            let kWh = main * kWhPerM + detour * detourKWhPerM
            let t = main / avgSpeedMS + detour / detourSpeedMS
            return (kWh / vehicle.usableCapacityKWh * 100, t)
        }

        let n = nodes.count
        var labels = [[Label?]](repeating: [Label?](repeating: nil, count: 101), count: n)
        labels[0][startSoC] = Label(time: 0, prevNode: -1, prevSoC: -1, departSoC: startSoC)

        // Reichweite in Metern bei maximalem SoC – begrenzt die Kanten.
        let maxReach = Double(maxSoC) / 100 * vehicle.usableCapacityKWh / kWhPerM

        for i in 0..<destIndex {
            for arr in 0...100 {
                guard let lab = labels[i][arr] else { continue }
                var j = i + 1
                while j < n && nodes[j].along - nodes[i].along <= maxReach {
                    let (need, t) = leg(i, j)
                    let required = j == destIndex ? destReserve : reserve
                    let minDepart = Int((Double(required) + need).rounded(.up))
                    var options: [Int] = []
                    if i == 0 {
                        options = [startSoC]           // am Start wird nicht geladen
                    } else {
                        let base = max(arr, minDepart)
                        if base <= maxSoC {
                            options = [base, base + 5, base + 10, base + 20].filter { $0 <= maxSoC }
                        }
                    }
                    for dep in options where dep >= minDepart {
                        let chargeT: TimeInterval
                        if i == 0 || dep <= arr {
                            chargeT = 0
                        } else {
                            chargeT = nodes[i].table[dep] - nodes[i].table[arr] + settings.stopOverhead
                        }
                        let arrival = Int((Double(dep) - need).rounded(.down))
                        guard arrival >= 0 else { continue }
                        let total = lab.time + chargeT + t
                        if labels[j][arrival].map({ total < $0.time }) ?? true {
                            labels[j][arrival] = Label(time: total, prevNode: i, prevSoC: arr, departSoC: dep)
                        }
                    }
                    j += 1
                }
            }
        }

        // Beste Ankunft am Ziel
        guard let (bestSoC, best) = labels[destIndex].enumerated()
            .compactMap({ idx, l in l.map { (idx, $0) } })
            .min(by: { $0.1.time < $1.1.time }) else {
            throw PlannerError.unreachable(reason: candidates.isEmpty
                ? "keine passenden Ladesäulen im Korridor gefunden (Filter zu streng?)."
                : "Lücke zwischen Ladesäulen größer als die Reichweite.")
        }

        // Rückverfolgung
        var path: [(node: Int, arrSoC: Int, depSoC: Int)] = []
        var cur = destIndex, curSoC = bestSoC
        var curLabel = best
        path.append((destIndex, bestSoC, bestSoC))
        while curLabel.prevNode >= 0 {
            let p = curLabel.prevNode, ps = curLabel.prevSoC
            path.append((p, ps, curLabel.departSoC))
            cur = p; curSoC = ps
            guard let l = labels[cur][curSoC] else { break }
            curLabel = l
        }
        path.reverse()

        // Zeitachse aufbauen
        var clock = departure
        var stops: [ChargeStop] = []
        var driveT: TimeInterval = 0, chargeT: TimeInterval = 0
        for k in 0..<(path.count - 1) {
            let (i, arr, dep) = path[k]
            if i != 0, let s = nodes[i].station {
                let ct = nodes[i].table[dep] - nodes[i].table[arr]
                let stopT = ct + settings.stopOverhead
                let start = clock
                clock = clock.addingTimeInterval(stopT)
                chargeT += stopT
                stops.append(ChargeStop(station: s, distanceAlongRoute: nodes[i].along,
                                        arrivalSoC: Double(arr) / 100, departureSoC: Double(dep) / 100,
                                        chargeDuration: ct, arrival: start, departure: clock,
                                        energyKWh: Double(dep - arr) / 100 * vehicle.usableCapacityKWh))
            }
            let t = leg(i, path[k + 1].node).time
            driveT += t
            clock = clock.addingTimeInterval(t)
        }

        return TripPlan(departure: departure, arrival: clock, stops: stops, driveDuration: driveT,
                        chargeDuration: chargeT, distanceMeters: length, arrivalSoC: Double(bestSoC) / 100,
                        temperatureC: conditions.temperatureC, avgConsumptionKWhPer100: kWhPerM * 100_000)
    }
}

// MARK: - Nachrechnen mit echten Teilstrecken

public struct LegMeasurement: Sendable {
    public var distanceMeters: Double
    public var duration: TimeInterval
    public init(distanceMeters: Double, duration: TimeInterval) {
        self.distanceMeters = distanceMeters; self.duration = duration
    }
}

public extension ChargePlanner {
    /// Rechnet einen Plan mit den tatsächlichen Teilstrecken (Start → Stopp 1 → … → Ziel) nach,
    /// z. B. mit verkehrsabhängigen Fahrzeiten von Apple Karten zur jeweiligen Abfahrtszeit.
    /// Ladeziele (Abfahrts-SoC) bleiben gleich; Ankunfts-SoC, Ladezeiten und Uhrzeiten werden neu berechnet.
    /// - Returns: neuer Plan und Warnungen (z. B. wenn eine Reserve unterschritten würde).
    func refine(_ plan: TripPlan, legs: [LegMeasurement]) -> (TripPlan, [String]) {
        guard legs.count == plan.stops.count + 1 else { return (plan, ["Teilstrecken passen nicht zum Plan."]) }
        let model = ConsumptionModel(vehicle: vehicle, conditions: conditions)
        var warnings: [String] = []
        var clock = plan.departure
        var soc = settings.startSoC
        var stops = plan.stops
        var driveT: TimeInterval = 0, chargeT: TimeInterval = 0, energy = 0.0, dist = 0.0
        for (k, leg) in legs.enumerated() {
            let speed = leg.distanceMeters / max(leg.duration, 1) * 3.6
            let e = model.energy(distanceMeters: leg.distanceMeters, avgSpeedKmh: speed)
            energy += e; dist += leg.distanceMeters
            soc -= e / vehicle.usableCapacityKWh
            clock = clock.addingTimeInterval(leg.duration)
            driveT += leg.duration
            if k < stops.count {
                var s = stops[k]
                if soc < settings.minSoCAtCharger - 0.005 {
                    warnings.append(String(format: "Ankunft bei %@ mit nur %.0f %% (Reserve %.0f %%).",
                                           s.station.name, max(0, soc) * 100, settings.minSoCAtCharger * 100))
                }
                let arr = max(0, soc)
                let dep = max(s.departureSoC, arr)
                let power = s.station.maxCCSPowerKW > 0 ? s.station.maxCCSPowerKW : s.station.maxUsablePowerKW
                let ct = vehicle.chargeDuration(from: arr, to: dep, stationPowerKW: power)
                s.arrivalSoC = arr
                s.departureSoC = dep
                s.chargeDuration = ct
                s.arrival = clock
                s.energyKWh = (dep - arr) * vehicle.usableCapacityKWh
                clock = clock.addingTimeInterval(ct + settings.stopOverhead)
                s.departure = clock
                chargeT += ct + settings.stopOverhead
                stops[k] = s
                soc = dep
            }
        }
        if soc < settings.minSoCAtDestination - 0.005 {
            warnings.append(String(format: "Ankunft am Ziel mit nur %.0f %% (gewünscht %.0f %%).",
                                   max(0, soc) * 100, settings.minSoCAtDestination * 100))
        }
        var out = plan
        out.stops = stops
        out.arrival = clock
        out.driveDuration = driveT
        out.chargeDuration = chargeT
        out.distanceMeters = dist
        out.arrivalSoC = max(0, soc)
        out.avgConsumptionKWhPer100 = dist > 0 ? energy / dist * 100_000 : out.avgConsumptionKWhPer100
        return (out, warnings)
    }
}
