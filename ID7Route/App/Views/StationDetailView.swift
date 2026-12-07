import SwiftUI
import EVRouteCore

struct StationDetailView: View {
    var station: ChargingStation
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Betreiber", value: station.operatorName)
                    LabeledContent("Adresse", value: station.address.isEmpty ? "–" : station.address)
                    if let n = station.numberOfPoints { LabeledContent("Ladepunkte", value: "\(n)") }
                    LabeledContent("Status (Datenbank)", value: station.isOperational.map { $0 ? "In Betrieb" : "Nicht in Betrieb" } ?? "Unbekannt")
                    if let d = station.lastVerified {
                        LabeledContent("Zuletzt bestätigt", value: d.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let c = station.usageCost, !c.isEmpty { LabeledContent("Preis (laut Eintrag)", value: c) }
                } footer: {
                    Text("Daten: Open Charge Map (Community-gepflegt). Keine Live-Belegung; Preise können veraltet sein.")
                }
                Section("Anschlüsse") {
                    ForEach(Array(station.connectors.enumerated()), id: \.offset) { _, c in
                        LabeledContent("\(c.quantity)× \(c.kind.rawValue)", value: c.powerKW > 0 ? Format.power(c.powerKW) : "–")
                    }
                }
                Section {
                    Button {
                        model.destination = Place(name: station.name, coordinate: station.location)
                        dismiss()
                        Task { await model.plan() }
                    } label: { Label("Hierhin planen", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                    Button { model.openInWaze(Place(name: station.name, coordinate: station.location)) } label: {
                        Label("In Waze öffnen", systemImage: "car")
                    }
                    Button { model.openInAppleMaps(Place(name: station.name, coordinate: station.location)) } label: {
                        Label("In Apple Karten öffnen", systemImage: "map")
                    }
                }
            }
            .navigationTitle(station.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
