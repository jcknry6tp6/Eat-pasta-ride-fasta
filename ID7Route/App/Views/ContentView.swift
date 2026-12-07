import SwiftUI
import EVRouteCore

/// Hauptbildschirm: Vollbild-Karte mit schwebenden Bedienelementen.
struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var recenterToken = 0
    @State private var sheet: Sheet?

    enum Sheet: Identifiable {
        case search, planner, filter, trips, settings, station(ChargingStation)
        var id: String {
            switch self {
            case .search: return "search"
            case .planner: return "planner"
            case .filter: return "filter"
            case .trips: return "trips"
            case .settings: return "settings"
            case .station(let s): return "station-\(s.id)"
            }
        }
    }

    var body: some View {
        ZStack {
            MapView(model: model, recenterToken: $recenterToken) { sheet = .station($0) }
                .ignoresSafeArea()

            if model.navigation.isActive {
                NavigationHUD(model: model, engine: model.navigation, recenter: { recenterToken += 1 })
            } else {
                browseOverlay
            }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .search:
                DestinationSearchView { place in
                    model.destination = place
                    sheet = .planner
                }
            case .planner:
                PlannerView(model: model)
                    .presentationDetents([.medium, .large])
            case .filter:
                FilterView(settings: model.settings) { model.applyFilterToCache(in: nil) }
            case .trips:
                TripsView(model: model) { sheet = .planner }
            case .settings:
                SettingsView(model: model, settings: model.settings)
            case .station(let st):
                StationDetailView(station: st, model: model)
                    .presentationDetents([.medium])
            }
        }
        .onAppear {
            LocationService.shared.requestAccess()
            if model.settings.ocmAPIKey.isEmpty { sheet = .settings }
        }
    }

    private var browseOverlay: some View {
        VStack(spacing: 12) {
            // Suchleiste
            Button { sheet = .search } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text(model.destination?.name ?? "Wohin?")
                        .foregroundStyle(model.destination == nil ? .secondary : .primary)
                    Spacer()
                    if model.planned != nil {
                        Button { model.clearPlan() } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.title3.weight(.medium))
                .padding(.horizontal, 18).padding(.vertical, 14)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            if let msg = model.stationsMessage {
                Text(msg).font(.footnote).padding(8).background(.thinMaterial, in: Capsule())
            }

            Spacer()

            HStack(alignment: .bottom) {
                VStack(spacing: 12) {
                    RoundButton(symbol: "gearshape.fill") { sheet = .settings }
                    RoundButton(symbol: "calendar") { sheet = .trips }
                }
                Spacer()
                VStack(spacing: 12) {
                    RoundButton(symbol: model.settings.providers.contains(where: \.isEnabled)
                                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                        sheet = .filter
                    }
                    RoundButton(symbol: "location.fill") { recenterToken += 1 }
                }
            }
            .padding(.horizontal)

            if let p = model.planned {
                PlanSummaryCard(planned: p) { sheet = .planner } onStart: {
                    Task { await model.startNavigation() }
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical, 8)
    }
}

struct RoundButton: View {
    var symbol: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: 54, height: 54)
                .background(.regularMaterial, in: Circle())
                .shadow(radius: 3, y: 2)
        }
        .buttonStyle(.plain)
    }
}

/// Kompakte Zusammenfassung über der Karte.
struct PlanSummaryCard: View {
    var planned: PlannedRoute
    var onDetails: () -> Void
    var onStart: () -> Void

    var body: some View {
        let p = planned.plan
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.duration(p.totalDuration)).font(.title.bold())
                Text(Format.distance(p.distanceMeters)).foregroundStyle(.secondary)
                Spacer()
                Text("an \(Format.time(p.arrival))").font(.headline)
            }
            HStack(spacing: 16) {
                Label("\(p.stops.count) Stopps", systemImage: "bolt.car")
                Label(Format.duration(p.chargeDuration), systemImage: "clock")
                Label("Ziel \(Format.soc(p.arrivalSoC))", systemImage: "battery.50")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if !planned.warnings.isEmpty {
                Label(planned.warnings.first!, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Button("Details", action: onDetails).buttonStyle(.bordered)
                Spacer()
                Button(action: onStart) {
                    Label("Los", systemImage: "location.north.line.fill").font(.headline).frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .shadow(radius: 6, y: 2)
    }
}
