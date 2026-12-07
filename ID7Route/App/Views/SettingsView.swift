import SwiftUI
import EVRouteCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("API-Key", text: $settings.ocmAPIKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("Kostenlosen Key holen (openchargemap.org)", destination: URL(string: "https://openchargemap.org/site/develop/api")!)
                    Button("Betreiberliste aktualisieren") { Task { await model.refreshOperators() } }
                        .disabled(settings.ocmAPIKey.isEmpty)
                    if !settings.operators.isEmpty {
                        Text("\(settings.operators.count) Betreiber geladen").font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Ladesäulen-Daten (Open Charge Map)")
                }

                Section {
                    Picker("Anbieter", selection: $settings.routingProvider) {
                        ForEach(RoutingProviderKind.allCases) { Text($0.title).tag($0) }
                    }
                    switch settings.routingProvider {
                    case .tomtom:
                        SecureField("TomTom API-Key", text: $settings.tomtomAPIKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Link("Key holen (developer.tomtom.com)", destination: URL(string: "https://developer.tomtom.com")!)
                    case .google:
                        SecureField("Google API-Key (Routes API)", text: $settings.googleAPIKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Link("Key holen (Google Cloud Console)", destination: URL(string: "https://console.cloud.google.com/google/maps-apis")!)
                        Label("Google-Bedingungen für den EWR schränken die Anzeige von Routenschritten zusammen mit einer Karte ein. Vor Nutzung prüfen.",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    case .apple:
                        EmptyView()
                    }
                    LabeledContent("Aktiv", value: settings.router.name)
                } header: {
                    Text("Routing & Verkehr")
                } footer: {
                    Text("Fällt der gewählte Anbieter aus (Netz, Kontingent, Key), rechnet die App automatisch mit Apple Karten und zeigt einen Hinweis.")
                }

                Section {
                    Picker("Modell", selection: Binding(
                        get: { settings.vehicle.id },
                        set: { id in if let v = VehicleProfile.presets.first(where: { $0.id == id }) { settings.vehicle = v } }
                    )) {
                        ForEach(VehicleProfile.presets) { Text($0.name).tag($0.id) }
                    }
                    LabeledContent("Batterie netto", value: "\(Int(settings.vehicle.usableCapacityKWh)) kWh")
                    LabeledContent("DC max.", value: Format.power(settings.vehicle.maxDCPowerKW))
                } header: {
                    Text("Fahrzeug")
                } footer: {
                    Text("Ladekurven sind Näherungen auf Basis der VW-Angaben (10–80 %), keine Messwerte.")
                }

                Section {
                    LabeledContent("Reisetempo Autobahn") {
                        Stepper("\(Int(settings.conditions.maxCruiseKmh)) km/h", value: $settings.conditions.maxCruiseKmh, in: 90...180, step: 10)
                    }
                    LabeledContent("Zuladung") {
                        Stepper("\(Int(settings.conditions.payloadKg)) kg", value: $settings.conditions.payloadKg, in: 0...700, step: 50)
                    }
                    VStack(alignment: .leading) {
                        Text("Verbrauchskorrektur: \(Int((settings.conditions.calibrationFactor * 100).rounded())) %")
                        Slider(value: $settings.conditions.calibrationFactor, in: 0.8...1.3, step: 0.01)
                    }
                    Toggle("Temperatur manuell", isOn: $settings.useManualTemperature)
                    if settings.useManualTemperature {
                        Stepper("\(Int(settings.conditions.temperatureC)) °C", value: $settings.conditions.temperatureC, in: -25...40)
                    }
                } header: {
                    Text("Verbrauch")
                } footer: {
                    Text("Korrektur anhand deines Bordcomputers einstellen: liegt der reale Verbrauch 10 % über der Schätzung, 110 % wählen.")
                }

                Section("Ladeplanung") {
                    socStepper("Reserve an Ladesäule", value: $settings.planner.minSoCAtCharger, range: 0.03...0.4)
                    socStepper("Reserve am Ziel", value: $settings.planner.minSoCAtDestination, range: 0.05...0.8)
                    socStepper("Maximal laden bis", value: $settings.planner.maxChargeSoC, range: 0.6...1.0)
                    LabeledContent("Pause pro Stopp") {
                        Stepper("\(Int(settings.planner.stopOverhead / 60)) min", value: $settings.planner.stopOverhead, in: 0...1800, step: 60)
                    }
                    LabeledContent("Max. Umweg") {
                        Stepper("\(Int(settings.planner.corridorKm)) km", value: $settings.planner.corridorKm, in: 1...20)
                    }
                }

                Section("Navigation") {
                    Toggle("Sprachansagen", isOn: $settings.voiceGuidance)
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .onDisappear { Task { if settings.operators.isEmpty { await model.refreshOperators() } } }
        }
    }

    private func socStepper(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            Stepper(Format.soc(value.wrappedValue), value: value, in: range, step: 0.05)
        }
    }
}
