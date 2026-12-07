import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum TemperatureSource: String, Codable, Sendable {
    case forecast = "Wetterprognose"
    case seasonalEstimate = "Saisonale Schätzung"
    case manual = "Manuell"
}

/// Temperatur für die Verbrauchsschätzung.
/// - Bis ca. 14 Tage im Voraus: Prognose von Open-Meteo (kostenlos, kein Key).
/// - Später: grobe Monatsmittelwerte für Mitteleuropa. Das ist nur eine Schätzung.
public struct WeatherService: Sendable {
    public init() {}

    /// Grobe Monatsmittel (°C), Mitteleuropa. Für Skandinavien/Südeuropa ungenau.
    public static let seasonalMeansC: [Double] = [1, 2, 6, 10, 15, 18, 20, 20, 15, 10, 5, 2]

    public static func seasonalEstimate(for date: Date, latitude: Double) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let month = cal.component(.month, from: date) - 1
        // Einfache Breitengrad-Korrektur: ~0,5 °C pro Grad Abweichung von 50° N
        return seasonalMeansC[month] - (latitude - 50) * 0.5
    }

    public func temperature(at point: GeoPoint, date: Date) async -> (Double, TemperatureSource) {
        let days = date.timeIntervalSinceNow / 86_400
        if days > -1 && days < 14, let t = try? await forecast(at: point, date: date) {
            return (t, .forecast)
        }
        return (Self.seasonalEstimate(for: date, latitude: point.latitude), .seasonalEstimate)
    }

    private struct Response: Decodable {
        struct Hourly: Decodable { let time: [String]; let temperature_2m: [Double?] }
        let hourly: Hourly
    }

    func forecast(at p: GeoPoint, date: Date) async throws -> Double? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: date)
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.3f", p.latitude)),
            .init(name: "longitude", value: String(format: "%.3f", p.longitude)),
            .init(name: "hourly", value: "temperature_2m"),
            .init(name: "timezone", value: "UTC"),
            .init(name: "start_date", value: day),
            .init(name: "end_date", value: day)
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let r = try JSONDecoder().decode(Response.self, from: data)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let hour = cal.component(.hour, from: date)
        guard hour < r.hourly.temperature_2m.count else { return nil }
        return r.hourly.temperature_2m[hour]
    }
}
