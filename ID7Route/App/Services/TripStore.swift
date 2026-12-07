import Foundation
import UserNotifications

/// Gespeicherte Fahrten (auch in der Zukunft). Liegt als JSON in Application Support.
@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var trips: [SavedTrip] = []

    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("trips.json")
    }()

    init() {
        if let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([SavedTrip].self, from: data) {
            trips = list
        }
    }

    var upcoming: [SavedTrip] { trips.filter { $0.departure > Date().addingTimeInterval(-3600) }.sorted { $0.departure < $1.departure } }
    var past: [SavedTrip] { trips.filter { $0.departure <= Date().addingTimeInterval(-3600) }.sorted { $0.departure > $1.departure } }

    func save(_ trip: SavedTrip) {
        if let i = trips.firstIndex(where: { $0.id == trip.id }) { trips[i] = trip } else { trips.append(trip) }
        persist()
        scheduleReminder(for: trip)
    }

    func delete(_ trip: SavedTrip) {
        trips.removeAll { $0.id == trip.id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [trip.id.uuidString])
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(trips) { try? data.write(to: url, options: .atomic) }
    }

    /// Erinnerung 12 h vor Abfahrt: Ladestand prüfen. Bei < 12 h Vorlauf eine Stunde vorher.
    private func scheduleReminder(for trip: SavedTrip) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [trip.id.uuidString])
        guard trip.remindBeforeDeparture else { return }
        let lead: TimeInterval = trip.departure.timeIntervalSinceNow > 13 * 3600 ? 12 * 3600 : 3600
        let fire = trip.departure.addingTimeInterval(-lead)
        guard fire > Date() else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Fahrt nach \(trip.destination.name)"
            content.body = "Abfahrt \(Format.dateTime(trip.departure)). Geplant mit \(Format.soc(trip.startSoC)) Akku – jetzt ggf. laden und Route neu planen."
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let req = UNNotificationRequest(identifier: trip.id.uuidString, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            center.add(req)
        }
    }
}
