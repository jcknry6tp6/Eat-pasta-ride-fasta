import Foundation

/// Bedingungen, die den Verbrauch beeinflussen.
public struct DrivingConditions: Codable, Hashable, Sendable {
    /// Außentemperatur in °C (bei Fahrten in der Zukunft: Prognose oder Schätzung).
    public var temperatureC: Double
    /// Zusätzliche Zuladung (kg) über Fahrer hinaus.
    public var payloadKg: Double
    /// Persönlicher Korrekturfaktor (1.0 = Modell; 1.1 = 10 % mehr Verbrauch). Aus eigenen Fahrten kalibrieren.
    public var calibrationFactor: Double
    /// Gewünschte Reisegeschwindigkeit auf der Autobahn (km/h). Begrenzt die angenommene Geschwindigkeit.
    public var maxCruiseKmh: Double

    public init(temperatureC: Double = 15, payloadKg: Double = 0, calibrationFactor: Double = 1.0, maxCruiseKmh: Double = 130) {
        self.temperatureC = temperatureC; self.payloadKg = payloadKg
        self.calibrationFactor = calibrationFactor; self.maxCruiseKmh = maxCruiseKmh
    }
}

/// Physikalisches Verbrauchsmodell (Luftwiderstand + Rollwiderstand + Nebenverbraucher + Temperatur).
/// Das ist ein Schätzmodell, keine Messung. Höhenprofil wird nicht berücksichtigt.
public struct ConsumptionModel: Sendable {
    public let vehicle: VehicleProfile
    public let conditions: DrivingConditions

    public init(vehicle: VehicleProfile, conditions: DrivingConditions) {
        self.vehicle = vehicle
        self.conditions = conditions
    }

    /// Luftdichte abhängig von der Temperatur (kalte Luft ist dichter).
    var airDensity: Double {
        101_325 / (287.05 * (conditions.temperatureC + 273.15))
    }

    /// Heizung/Klima in kW (grobe Näherung für Wärmepumpe).
    var hvacKW: Double {
        let t = conditions.temperatureC
        if t < 18 { return min(3.0, 0.12 * (18 - t)) }
        if t > 24 { return min(1.5, 0.08 * (t - 24)) }
        return 0
    }

    /// Zuschlag für kalte Batterie (höherer Innenwiderstand).
    var coldBatteryFactor: Double {
        1 + 0.006 * max(0, 10 - conditions.temperatureC)
    }

    /// Verbrauch in kWh pro km bei einer Durchschnittsgeschwindigkeit (km/h).
    public func kWhPerKm(avgSpeedKmh: Double) -> Double {
        let kmh = max(15, min(avgSpeedKmh, conditions.maxCruiseKmh))
        let v = kmh / 3.6
        let mass = vehicle.massKg + conditions.payloadKg
        let aero = 0.5 * airDensity * vehicle.dragArea * v * v           // N
        let roll = vehicle.rollingResistance * mass * 9.81                // N
        let wheelKWhPerKm = (aero + roll) * 1000 / 3_600_000              // kWh/km
        // Stop-and-go-Verluste bei niedrigen Durchschnittsgeschwindigkeiten.
        let stopGo = 0.035 * max(0, (80 - kmh) / 80)
        let aux = (vehicle.baseAuxKW + hvacKW) / kmh                      // kWh/km
        let total = (wheelKWhPerKm / vehicle.drivetrainEfficiency + stopGo) * coldBatteryFactor + aux
        return total * conditions.calibrationFactor
    }

    /// Energie (kWh) für eine Strecke.
    public func energy(distanceMeters: Double, avgSpeedKmh: Double) -> Double {
        kWhPerKm(avgSpeedKmh: avgSpeedKmh) * distanceMeters / 1000
    }

    /// SoC-Bedarf (0…1) für eine Strecke.
    public func socNeeded(distanceMeters: Double, avgSpeedKmh: Double) -> Double {
        energy(distanceMeters: distanceMeters, avgSpeedKmh: avgSpeedKmh) / vehicle.usableCapacityKWh
    }
}
