import SwiftUI
import EVRouteCore

/// Gespeicherte Fahrten, nach Abfahrt sortiert.
struct TripsView: View {
    @ObservedObject var model: AppModel
    var openPlanner: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Geplant") {
                    if model.trips.upcoming.isEmpty {
                        Text("Noch keine Fahrten. Im Planer „Fahrt speichern“ tippen.").foregroundStyle(.secondary)
                    }
                    ForEach(model.trips.upcoming) { trip in row(trip) }
                        .onDelete { idx in idx.map { model.trips.upcoming[$0] }.forEach(model.trips.delete) }
                }
                if !model.trips.past.isEmpty {
                    Section("Vergangen") {
                        ForEach(model.trips.past) { trip in row(trip) }
                            .onDelete { idx in idx.map { model.trips.past[$0] }.forEach(model.trips.delete) }
                    }
                }
            }
            .navigationTitle("Fahrten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }

    private func row(_ trip: SavedTrip) -> some View {
        Button {
            model.load(trip)
            openPlanner()
            Task { await model.plan() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(trip.name).font(.headline).foregroundStyle(.primary)
                Text("\(trip.origin.name) → \(trip.destination.name)").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Label(Format.dateTime(trip.departure), systemImage: "clock")
                    if let p = trip.lastPlan {
                        Label("\(p.stops.count) Stopps · \(Format.duration(p.totalDuration))", systemImage: "bolt.car")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
