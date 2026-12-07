import Foundation

/// Stützpunkt der DC-Ladekurve: Ladeleistung (kW) bei einem Ladestand (0…1).
public struct ChargeCurvePoint: Codable, Hashable, Sendable {
    public var soc: Double
    public var powerKW: Double
    public init(_ soc: Double, _ powerKW: Double) { self.soc = soc; self.powerKW = powerKW }
}

/// Fahrzeugprofil. Alle Werte sind editierbar, weil Herstellerangaben und reale Werte abweichen.
///
/// Hinweis zu den Standardwerten (Stand der Recherche, bitte selbst prüfen):
/// - Batterie netto: ID.7 Pro ≈ 77 kWh, Pro S / GTX ≈ 86 kWh
/// - DC-Spitzenleistung: Pro ≈ 175 kW, Pro S / GTX ≈ 200 kW
/// - VW-Angabe 10→80 %: Pro ≈ 28 min, Pro S ≈ 26 min
/// Die Ladekurven sind **Näherungen**, so gewählt, dass 10→80 % ungefähr diese Zeiten ergibt.
/// Es sind keine gemessenen Kurven.
public struct VehicleProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var usableCapacityKWh: Double
    public var maxDCPowerKW: Double
    public var maxACPowerKW: Double
    public var curve: [ChargeCurvePoint]
    /// Leermasse + Fahrer (kg)
    public var massKg: Double
    /// cW · A (m²)
    public var dragArea: Double
    public var rollingResistance: Double
    /// Wirkungsgrad Batterie → Rad
    public var drivetrainEfficiency: Double
    /// Grundlast Bordnetz (kW), ohne Heizung/Klima
    public var baseAuxKW: Double
    /// Anteil der Ladeleistung, der in die Batterie geht (Ladeverluste, Batteriekühlung).
    public var chargeEfficiency: Double

    public init(id: String, name: String, usableCapacityKWh: Double, maxDCPowerKW: Double, maxACPowerKW: Double,
                curve: [ChargeCurvePoint], massKg: Double, dragArea: Double, rollingResistance: Double,
                drivetrainEfficiency: Double, baseAuxKW: Double, chargeEfficiency: Double) {
        self.id = id; self.name = name; self.usableCapacityKWh = usableCapacityKWh
        self.maxDCPowerKW = maxDCPowerKW; self.maxACPowerKW = maxACPowerKW; self.curve = curve
        self.massKg = massKg; self.dragArea = dragArea; self.rollingResistance = rollingResistance
        self.drivetrainEfficiency = drivetrainEfficiency; self.baseAuxKW = baseAuxKW
        self.chargeEfficiency = chargeEfficiency
    }

    /// Ladeleistung des Fahrzeugs bei gegebenem SoC (lineare Interpolation der Kurve).
    public func vehicleDCPower(atSoC soc: Double) -> Double {
        let pts = curve.sorted { $0.soc < $1.soc }
        guard let first = pts.first, let last = pts.last else { return maxDCPowerKW }
        if soc <= first.soc { return first.powerKW }
        if soc >= last.soc { return last.powerKW }
        for i in 1..<pts.count where soc <= pts[i].soc {
            let a = pts[i - 1], b = pts[i]
            let t = (soc - a.soc) / (b.soc - a.soc)
            return min(maxDCPowerKW, a.powerKW + (b.powerKW - a.powerKW) * t)
        }
        return last.powerKW
    }

    /// Effektive Ladeleistung an einer Säule.
    /// - Parameter stationPowerKW: Maximalleistung der Säule. Werte ≤ 22 kW werden als AC behandelt.
    public func effectivePower(atSoC soc: Double, stationPowerKW: Double) -> Double {
        if stationPowerKW <= 22 {
            return min(maxACPowerKW, stationPowerKW)
        }
        return min(vehicleDCPower(atSoC: soc), stationPowerKW)
    }

    /// Ladedauer in Sekunden von `from` bis `to` (SoC 0…1).
    public func chargeDuration(from: Double, to: Double, stationPowerKW: Double) -> TimeInterval {
        guard to > from else { return 0 }
        let step = 0.005
        var soc = from
        var hours = 0.0
        while soc < to - 1e-9 {
            let next = min(to, soc + step)
            let p = max(1, effectivePower(atSoC: (soc + next) / 2, stationPowerKW: stationPowerKW))
            hours += (next - soc) * usableCapacityKWh / (p * chargeEfficiency)
            soc = next
        }
        return hours * 3600
    }

    /// Kumulierte Ladezeit von 0 % bis `soc` für eine Säulenleistung, in 1-%-Schritten.
    /// Damit wird die Ladezeit zwischen zwei Ladeständen in O(1) berechnet.
    public func cumulativeChargeTable(stationPowerKW: Double) -> [TimeInterval] {
        var table = [TimeInterval](repeating: 0, count: 101)
        for i in 1...100 {
            table[i] = table[i - 1] + chargeDuration(from: Double(i - 1) / 100, to: Double(i) / 100,
                                                      stationPowerKW: stationPowerKW)
        }
        return table
    }
}

public extension VehicleProfile {
    static let id7Pro = VehicleProfile(
        id: "id7-pro", name: "VW ID.7 Pro (77 kWh)",
        usableCapacityKWh: 77, maxDCPowerKW: 175, maxACPowerKW: 11,
        curve: [.init(0, 100), .init(0.05, 130), .init(0.10, 160), .init(0.15, 175), .init(0.30, 170),
                .init(0.40, 150), .init(0.50, 125), .init(0.60, 105), .init(0.70, 85), .init(0.80, 65),
                .init(0.90, 42), .init(1.0, 12)],
        massKg: 2_250, dragArea: 0.55, rollingResistance: 0.0085,
        drivetrainEfficiency: 0.88, baseAuxKW: 0.35, chargeEfficiency: 0.95)

    static let id7ProS = VehicleProfile(
        id: "id7-pro-s", name: "VW ID.7 Pro S (86 kWh)",
        usableCapacityKWh: 86, maxDCPowerKW: 200, maxACPowerKW: 11,
        curve: [.init(0, 120), .init(0.05, 150), .init(0.10, 185), .init(0.15, 200), .init(0.30, 200),
                .init(0.40, 175), .init(0.50, 150), .init(0.60, 125), .init(0.70, 100), .init(0.80, 80),
                .init(0.90, 50), .init(1.0, 15)],
        massKg: 2_330, dragArea: 0.56, rollingResistance: 0.0085,
        drivetrainEfficiency: 0.88, baseAuxKW: 0.35, chargeEfficiency: 0.95)

    static let id7GTX = VehicleProfile(
        id: "id7-gtx", name: "VW ID.7 GTX (86 kWh, Allrad)",
        usableCapacityKWh: 86, maxDCPowerKW: 200, maxACPowerKW: 11,
        curve: id7ProS.curve,
        massKg: 2_420, dragArea: 0.56, rollingResistance: 0.0090,
        drivetrainEfficiency: 0.86, baseAuxKW: 0.35, chargeEfficiency: 0.95)

    static let presets: [VehicleProfile] = [.id7Pro, .id7ProS, .id7GTX]
}
