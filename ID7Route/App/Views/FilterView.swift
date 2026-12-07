import SwiftUI
import EVRouteCore

/// Filter: Ladekarten (= Gruppen von Betreibern) und technische Mindestanforderungen.
struct FilterView: View {
    @ObservedObject var settings: SettingsStore
    var onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ChargingProvider?

    /// Vorschläge: Name der Karte + Suchbegriffe für Betreibernamen in Open Charge Map.
    /// Nur eine Vorauswahl über den Betreibernamen – welche Netze eine Karte per Roaming akzeptiert,
    /// muss beim jeweiligen Anbieter geprüft und hier ergänzt werden.
    struct Suggestion: Hashable { let name: String; let keys: [String] }
    static let suggestions: [Suggestion] = [
        .init(name: "IONITY", keys: ["ionity"]),
        .init(name: "Tesla Supercharger", keys: ["tesla"]),
        .init(name: "EnBW", keys: ["enbw"]),
        .init(name: "Fastned", keys: ["fastned"]),
        .init(name: "Allego", keys: ["allego"]),
        .init(name: "Aral pulse", keys: ["aral"]),
        .init(name: "Shell Recharge", keys: ["shell"]),
        .init(name: "EWE Go", keys: ["ewe go"]),
        .init(name: "E.ON Drive", keys: ["e.on", "eon drive"]),
        .init(name: "Electra", keys: ["electra"]),
        .init(name: "Atlante", keys: ["atlante"]),
        .init(name: "Elli / VW Charging", keys: [])
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if settings.providers.isEmpty {
                        Text("Keine Ladekarten angelegt – es werden alle Betreiber angezeigt.").foregroundStyle(.secondary)
                    }
                    ForEach($settings.providers) { $p in
                        HStack {
                            Toggle(isOn: $p.isEnabled) {
                                VStack(alignment: .leading) {
                                    Text(p.name)
                                    Text("\(p.operatorIDs.count) Betreiber").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Button { editing = p } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        }
                    }
                    .onDelete { settings.providers.remove(atOffsets: $0) }
                    Menu {
                        ForEach(Self.suggestions, id: \.self) { sug in
                            Button(sug.name) { addSuggested(name: sug.name, keys: sug.keys) }
                        }
                        Divider()
                        Button("Eigene Karte …") {
                            let p = ChargingProvider(name: "Meine Karte", operatorIDs: [])
                            settings.providers.append(p)
                            editing = p
                        }
                    } label: {
                        Label("Ladekarte hinzufügen", systemImage: "plus")
                    }
                } header: {
                    Text("Meine Ladekarten")
                } footer: {
                    Text("Aktive Karten bestimmen, welche Betreiber auf der Karte und bei der Planung genutzt werden. Die Zuordnung Karte → Betreiber pflegst du selbst; offene Daten zu Roaming-Partnern gibt es nicht verlässlich.")
                }

                Section("Technik") {
                    Stepper("Mindestens \(Int(settings.baseFilter.minPowerKW)) kW", value: $settings.baseFilter.minPowerKW, in: 11...300, step: 25)
                    Toggle("Nur CCS (Schnellladen)", isOn: $settings.baseFilter.requireCCS)
                    Toggle("Als defekt gemeldete ausblenden", isOn: $settings.baseFilter.hideNonOperational)
                    Toggle("Betreiber unbekannt zulassen", isOn: $settings.baseFilter.includeUnknownOperator)
                }

                if settings.operators.isEmpty {
                    Section {
                        Text("Betreiberliste noch nicht geladen. API-Key in den Einstellungen eintragen.").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { onChange(); dismiss() } } }
            .sheet(item: $editing) { p in
                ProviderEditor(provider: p, operators: settings.operators) { updated in
                    if let i = settings.providers.firstIndex(where: { $0.id == updated.id }) {
                        settings.providers[i] = updated
                    }
                }
            }
            .task { if settings.operators.isEmpty { await AppModel.shared.refreshOperators() } }
        }
    }

    private func addSuggested(name: String, keys: [String]) {
        let ids = settings.operators.filter { op in
            keys.contains { op.name.lowercased().contains($0) }
        }.map(\.id)
        let p = ChargingProvider(name: name, operatorIDs: Set(ids))
        settings.providers.append(p)
        editing = p // zur Kontrolle direkt öffnen
    }
}

/// Betreiber einer Ladekarte auswählen.
struct ProviderEditor: View {
    @State var provider: ChargingProvider
    var operators: [ChargingOperator]
    var onSave: (ChargingProvider) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var onlySelected = false

    var filtered: [ChargingOperator] {
        operators.filter { op in
            (!onlySelected || provider.operatorIDs.contains(op.id))
                && (query.isEmpty || op.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name der Karte", text: $provider.name)
                    Toggle("Nur ausgewählte zeigen (\(provider.operatorIDs.count))", isOn: $onlySelected)
                }
                Section("Betreiber") {
                    ForEach(filtered) { op in
                        Button {
                            if provider.operatorIDs.contains(op.id) { provider.operatorIDs.remove(op.id) }
                            else { provider.operatorIDs.insert(op.id) }
                        } label: {
                            HStack {
                                Text(op.name).foregroundStyle(.primary)
                                Spacer()
                                if provider.operatorIDs.contains(op.id) {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Betreiber suchen")
            .navigationTitle(provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern") { onSave(provider); dismiss() } }
            }
        }
    }
}
