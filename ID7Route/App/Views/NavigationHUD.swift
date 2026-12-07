import SwiftUI
import EVRouteCore

/// Navigationsansicht: Manöver-Banner oben, Ankunftsleiste unten.
struct NavigationHUD: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: NavigationEngine
    var recenter: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let m = engine.current {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        Image(systemName: m.symbol).font(.system(size: 44, weight: .bold))
                        VStack(alignment: .leading) {
                            Text(Format.distance(m.distance)).font(.system(size: 34, weight: .heavy)).monospacedDigit()
                            Text(m.instruction).font(.title3.weight(.semibold)).lineLimit(2)
                        }
                        Spacer()
                    }
                    if let n = engine.next {
                        HStack {
                            Text("Danach").font(.footnote)
                            Image(systemName: n.symbol)
                            Text(n.instruction).font(.footnote).lineLimit(1)
                        }
                        .opacity(0.85)
                    }
                }
                .foregroundStyle(.white)
                .padding()
                .background(Color(red: 0.10, green: 0.55, blue: 0.35), in: RoundedRectangle(cornerRadius: 20))
                .padding(.horizontal)
            }
            if engine.isRerouting {
                Text("Route wird neu berechnet …").font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).padding(.top, 6)
            }

            Spacer()

            HStack(alignment: .bottom) {
                // Geschwindigkeit
                Text("\(Int(engine.speedKmh))")
                    .font(.system(size: 28, weight: .bold)).monospacedDigit()
                    .frame(width: 70, height: 70)
                    .background(.regularMaterial, in: Circle())
                Spacer()
                RoundButton(symbol: "location.north.line.fill", action: recenter)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)

            if let stop = engine.arrivedAtStop {
                ChargingStopCard(stop: stop) { engine.continueAfterStop() }
                    .padding(.horizontal)
            } else if engine.arrivedAtDestination {
                VStack(spacing: 10) {
                    Label("Ziel erreicht", systemImage: "flag.checkered").font(.title2.bold())
                    Button("Beenden") { engine.stop(); model.clearPlan() }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal)
            }

            // Ankunftsleiste
            HStack {
                VStack(alignment: .leading) {
                    Text(engine.eta.map(Format.time) ?? "–").font(.title2.bold())
                    Text("Ankunft").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack {
                    Text(Format.duration(engine.remainingTime)).font(.headline)
                    Text(Format.distance(engine.remainingDistance)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let r = engine.route {
                    let nextStop = r.plan.stops.dropFirst(engine.legIndex).first
                    VStack(alignment: .trailing) {
                        Text(nextStop.map { Format.soc($0.arrivalSoC) } ?? Format.soc(r.plan.arrivalSoC)).font(.headline)
                        Text(nextStop == nil ? "Akku am Ziel" : "Akku am Lader").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button {
                    engine.stop()
                } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                        .background(Color.red.opacity(0.9), in: Circle()).foregroundStyle(.white)
                }
                .padding(.leading, 8)
            }
            .padding()
            .background(.regularMaterial)
        }
    }
}

struct ChargingStopCard: View {
    var stop: ChargeStop
    var onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ladestopp: \(stop.station.name)", systemImage: "bolt.fill").font(.headline)
            Text("\(stop.station.operatorName) · bis zu \(Format.power(stop.station.maxCCSPowerKW))")
                .font(.subheadline).foregroundStyle(.secondary)
            Text("Laden von \(Format.soc(stop.arrivalSoC)) auf \(Format.soc(stop.departureSoC)) · ca. \(Format.duration(stop.chargeDuration))")
            Button(action: onContinue) {
                Label("Weiterfahren", systemImage: "arrow.right").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }
}
