import SwiftUI
import EVRouteCore

/// Routenplanung: Start, Ziel, Abfahrtszeit (auch in der Zukunft), Ladestand.
struct PlannerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var pickOrigin = false
    @State private var pickDestination = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Strecke") {
                    Button { pickOrigin = true } label: {
                        LabeledContent("Start", value: model.origin.name)
                    }
                    if !model.origin.isCurrentLocation {
                        Button("Aktuellen Standort verwenden") { model.origin = .currentLocation }
                    }
                    Button { pickDestination = true } label: {
                        LabeledContent("Ziel", value: model.destination?.name ?? "Auswählen")
                    }
                }

                Section {
                    DatePicker("Abfahrt", selection: $model.departure, in: Date().addingTimeInterval(-600)...)
                    HStack {
                        Text("Jetzt").foregroundStyle(.blue).onTapGesture { model.departure = Date() }
                        Spacer()
                        Text("Morgen 7:00").foregroundStyle(.blue).onTapGesture {
                            model.departure = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0,
                                                                    of: Date().addingTimeInterval(86_400)) ?? Date()
                        }
                    }
                    .font(.subheadline)
                } header: {
                    Text("Wann")
                } footer: {
                    Text("Für spätere Abfahrten nutzt der Routing-Anbieter seine Verkehrsprognose und die App die Wetterprognose (bis ca. 14 Tage, danach Schätzwerte).")
                }

                Section("Akku bei Abfahrt") {
                    HStack {
                        Slider(value: $model.startSoC, in: 0.1...1, step: 0.01)
                        Text(Format.soc(model.startSoC)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                    LabeledContent("Fahrzeug", value: model.settings.vehicle.name)
                }

                ProviderSelection(settings: model.settings)

                Section {
                    Button {
                        Task { await model.plan() }
                    } label: {
                        HStack {
                            Spacer()
                            if model.isPlanning {
                                ProgressView()
                                Text(model.planningStatus).padding(.leading, 6)
                            } else {
                                Label("Route planen", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                                    .font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .disabled(model.destination == nil || model.isPlanning)
                }

                if let err = model.planError {
                    Section { Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }

                if let p = model.planned {
                    PlanDetailSections(planned: p, model: model)
                    Section {
                        Button {
                            model.saveCurrentAsTrip()
                            saved = true
                        } label: {
                            Label(saved ? "Gespeichert" : "Fahrt speichern", systemImage: saved ? "checkmark" : "calendar.badge.plus")
                        }
                        Button {
                            dismiss()
                            Task { await model.startNavigation() }
                        } label: {
                            Label("Navigation starten", systemImage: "location.north.line.fill")
                        }
                    }
                }
            }
            .navigationTitle("Route planen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .sheet(isPresented: $pickOrigin) {
                DestinationSearchView { model.origin = $0; pickOrigin = false }
            }
            .sheet(isPresented: $pickDestination) {
                DestinationSearchView { model.destination = $0; pickDestination = false }
            }
            .onChange(of: model.departure) { _, _ in saved = false }
        }
    }
}

/// Ladestopps und Kennzahlen eines Plans.
struct PlanDetailSections: View {
    var planned: PlannedRoute
    @ObservedObject var model: AppModel

    var body: some View {
        let p = planned.plan
        Section("Ergebnis") {
            LabeledContent("Ankunft", value: Format.dateTime(p.arrival))
            LabeledContent("Gesamt", value: Format.duration(p.totalDuration))
            LabeledContent("Fahren", value: Format.duration(p.driveDuration))
            LabeledContent("Laden (inkl. Stopps)", value: Format.duration(p.chargeDuration))
            LabeledContent("Strecke", value: Format.distance(p.distanceMeters))
            LabeledContent("Routing", value: planned.routingProvider)
            let delay = planned.legs.compactMap(\.trafficDelaySeconds).reduce(0, +)
            if delay >= 60 {
                LabeledContent("davon Verkehr", value: "+" + Format.duration(delay))
            }
            LabeledContent("Ø Verbrauch (Schätzung)", value: String(format: "%.1f kWh/100 km", p.avgConsumptionKWhPer100))
            LabeledContent("Temperatur", value: String(format: "%.0f °C (%@)", p.temperatureC, planned.temperatureSource.rawValue))
            LabeledContent("Akku am Ziel", value: Format.soc(p.arrivalSoC))
            if planned.candidateCount > 0 {
                LabeledContent("Geprüfte Ladesäulen", value: "\(planned.candidateCount)")
            }
            ForEach(planned.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }

        Section("Ablauf") {
            TimelineRow(symbol: "car.fill", color: .gray, title: planned.origin.name,
                        detail: "Abfahrt \(Format.time(p.departure)) · \(Format.soc(model.startSoC))")
            ForEach(Array(p.stops.enumerated()), id: \.offset) { i, s in
                VStack(alignment: .leading, spacing: 4) {
                    TimelineRow(symbol: "bolt.fill", color: .blue, title: s.station.name,
                                detail: "\(Format.time(s.arrival))–\(Format.time(s.departure)) · \(Format.soc(s.arrivalSoC)) → \(Format.soc(s.departureSoC)) · \(Format.duration(s.chargeDuration)) laden")
                    Text("\(s.station.operatorName) · \(Format.power(s.station.maxCCSPowerKW)) · \(Format.distance(s.distanceAlongRoute)) ab Start")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Waze") { model.openInWaze(planned.legDestinations[i]) }
                        Button("Apple Karten") { model.openInAppleMaps(planned.legDestinations[i]) }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            TimelineRow(symbol: "flag.checkered", color: .pink, title: planned.destination.name,
                        detail: "Ankunft \(Format.time(p.arrival)) · \(Format.soc(p.arrivalSoC))")
        }
    }
}

struct TimelineRow: View {
    var symbol: String
    var color: Color
    var title: String
    var detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// Auswahl direkt im Planer: Routing-Anbieter und Ladekarten für diese Planung.
struct ProviderSelection: View {
    @ObservedObject var settings: SettingsStore

    private func hasKey(_ kind: RoutingProviderKind) -> Bool {
        switch kind {
        case .tomtom: return !settings.tomtomAPIKey.isEmpty
        case .google: return !settings.googleAPIKey.isEmpty
        case .apple: return true
        }
    }

    var body: some View {
        Section {
            Picker("Routing", selection: $settings.routingProvider) {
                ForEach(RoutingProviderKind.allCases) { kind in
                    Text(kind == .google ? "Google" : kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            if !hasKey(settings.routingProvider) {
                Label("Kein Key für \(settings.routingProvider.title) – es wird Apple Karten verwendet. Key unter Einstellungen eintragen.",
                      systemImage: "key")
                    .font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("Routing-Anbieter")
        }

        Section {
            if settings.providers.isEmpty {
                Text("Keine Ladekarten angelegt – alle Betreiber werden genutzt. Karten anlegen unter Filter.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach($settings.providers) { $p in
                Toggle(isOn: $p.isEnabled) {
                    VStack(alignment: .leading) {
                        Text(p.name)
                        Text("\(p.operatorIDs.count) Betreiber").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !settings.providers.isEmpty {
                HStack {
                    Button("Alle an") { setAll(true) }
                    Spacer()
                    Button("Alle aus") { setAll(false) }
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
            }
        } header: {
            Text("Ladekarten für diese Fahrt")
        } footer: {
            Text(settings.providers.contains(where: \.isEnabled)
                 ? "Geplant wird nur mit Betreibern der aktiven Karten."
                 : "Keine Karte aktiv: alle Betreiber werden genutzt.")
        }
    }

    private func setAll(_ on: Bool) {
        for i in settings.providers.indices { settings.providers[i].isEnabled = on }
    }
}
