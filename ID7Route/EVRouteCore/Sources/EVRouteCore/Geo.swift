import Foundation

/// Einfache Koordinate ohne Abhängigkeit zu CoreLocation (damit der Kern auch unter Linux läuft).
public struct GeoPoint: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Großkreisdistanz in Metern (Haversine).
    public func distance(to other: GeoPoint) -> Double {
        let r = 6_371_000.0
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// Bounding Box für Kartenausschnitte und Korridor-Abfragen.
public struct GeoBox: Hashable, Sendable {
    public var minLat: Double, minLon: Double, maxLat: Double, maxLon: Double

    public init(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) {
        self.minLat = minLat; self.minLon = minLon; self.maxLat = maxLat; self.maxLon = maxLon
    }

    public init(points: [GeoPoint]) {
        minLat = points.map(\.latitude).min() ?? 0
        maxLat = points.map(\.latitude).max() ?? 0
        minLon = points.map(\.longitude).min() ?? 0
        maxLon = points.map(\.longitude).max() ?? 0
    }

    /// Box um `km` Kilometer in alle Richtungen vergrößern.
    public func padded(km: Double) -> GeoBox {
        let dLat = km / 111.0
        let midLat = (minLat + maxLat) / 2
        let dLon = km / (111.0 * max(0.2, cos(midLat * .pi / 180)))
        return GeoBox(minLat: minLat - dLat, minLon: minLon - dLon, maxLat: maxLat + dLat, maxLon: maxLon + dLon)
    }

    public func contains(_ p: GeoPoint) -> Bool {
        p.latitude >= minLat && p.latitude <= maxLat && p.longitude >= minLon && p.longitude <= maxLon
    }
}

/// Linienzug einer Route mit kumulierten Distanzen. Dient dazu, Ladesäulen auf die Route zu projizieren.
public struct RouteGeometry: Sendable {
    public let points: [GeoPoint]
    /// Kumulierte Distanz bis zu `points[i]` in Metern.
    public let cumulative: [Double]

    public var length: Double { cumulative.last ?? 0 }

    /// - Parameter maxSpacing: Punkte werden ausgedünnt, sodass zwei Stützpunkte höchstens so weit
    ///   auseinander liegen wie nötig, um die Rechenzeit klein zu halten (Standard 250 m).
    public init(points raw: [GeoPoint], minSpacing: Double = 250) {
        var pts: [GeoPoint] = []
        var cum: [Double] = []
        var total = 0.0
        var last: GeoPoint?
        var sinceKept = 0.0
        for (i, p) in raw.enumerated() {
            if let l = last {
                let d = l.distance(to: p)
                total += d
                sinceKept += d
            }
            last = p
            let isEnd = i == raw.count - 1
            if pts.isEmpty || sinceKept >= minSpacing || isEnd {
                pts.append(p)
                cum.append(total)
                sinceKept = 0
            }
        }
        self.points = pts
        self.cumulative = cum
    }

    /// Projiziert einen Punkt auf die Route.
    /// - Returns: Distanz entlang der Route (m) und Luftlinien-Abstand zur Route (m).
    public func project(_ p: GeoPoint) -> (along: Double, offset: Double) {
        guard points.count > 1 else { return (0, points.first.map { p.distance(to: $0) } ?? 0) }
        var best = (along: 0.0, offset: Double.greatestFiniteMagnitude)
        // Lokale äquirektanguläre Projektion je Segment – für Abstände < 50 km ausreichend genau.
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let kx = 111_320.0 * cos(a.latitude * .pi / 180)
            let ky = 110_540.0
            let bx = (b.longitude - a.longitude) * kx, by = (b.latitude - a.latitude) * ky
            let px = (p.longitude - a.longitude) * kx, py = (p.latitude - a.latitude) * ky
            let len2 = bx * bx + by * by
            let t = len2 > 0 ? max(0, min(1, (px * bx + py * by) / len2)) : 0
            let dx = px - t * bx, dy = py - t * by
            let d = sqrt(dx * dx + dy * dy)
            if d < best.offset {
                best = (cumulative[i] + t * (cumulative[i + 1] - cumulative[i]), d)
            }
        }
        return best
    }

    /// Punkt auf der Route bei gegebener Distanz (m).
    public func point(atDistance d: Double) -> GeoPoint {
        guard let first = points.first else { return GeoPoint(latitude: 0, longitude: 0) }
        if d <= 0 { return first }
        guard let idx = cumulative.firstIndex(where: { $0 >= d }), idx > 0 else { return points.last ?? first }
        let a = points[idx - 1], b = points[idx]
        let seg = cumulative[idx] - cumulative[idx - 1]
        let t = seg > 0 ? (d - cumulative[idx - 1]) / seg : 0
        return GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t,
                        longitude: a.longitude + (b.longitude - a.longitude) * t)
    }

    /// Zerlegt die Route in Abschnitte für Korridor-Abfragen (z. B. alle 80 km eine Bounding Box).
    public func corridorBoxes(chunkKm: Double = 80, paddingKm: Double) -> [GeoBox] {
        guard !points.isEmpty else { return [] }
        var boxes: [GeoBox] = []
        var chunk: [GeoPoint] = []
        var chunkStart = 0.0
        for (i, p) in points.enumerated() {
            chunk.append(p)
            if cumulative[i] - chunkStart >= chunkKm * 1000 || i == points.count - 1 {
                boxes.append(GeoBox(points: chunk).padded(km: paddingKm))
                chunk = [p]
                chunkStart = cumulative[i]
            }
        }
        return boxes
    }
}
