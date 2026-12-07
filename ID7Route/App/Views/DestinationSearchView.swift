import SwiftUI
import MapKit
import EVRouteCore

/// Ortssuche mit Autovervollständigung (Apple Karten, europaweit).
@MainActor
final class SearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    @Published var query = "" { didSet { completer.queryFragment = query } }
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let r = completer.results
        Task { @MainActor in self.results = r }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {}

    func resolve(_ completion: MKLocalSearchCompletion) async -> Place? {
        let req = MKLocalSearch.Request(completion: completion)
        guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { return nil }
        return Place(name: item.name ?? completion.title, coordinate: GeoPoint(item.placemark.coordinate))
    }
}

struct DestinationSearchView: View {
    var onPick: (Place) -> Void
    @StateObject private var search = SearchCompleter()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(search.results, id: \.self) { r in
                Button {
                    Task {
                        if let p = await search.resolve(r) { onPick(p) }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(r.title)
                        if !r.subtitle.isEmpty { Text(r.subtitle).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Adresse oder Ort")
            .navigationTitle("Ziel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
    }
}
