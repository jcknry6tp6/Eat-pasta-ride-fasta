import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Client für die Open Charge Map API (https://openchargemap.org), europaweite, offene Ladesäulendaten.
/// Ein kostenloser API-Key ist nötig (Registrierung auf openchargemap.org → „My Apps“).
///
/// Wichtig: Open Charge Map liefert **keinen Echtzeit-Belegungsstatus**, nur gepflegte Stammdaten.
public final class OpenChargeMapClient: @unchecked Sendable {
    public var apiKey: String
    private let session: URLSession
    private let base = URL(string: "https://api.openchargemap.io/v3/")!

    public init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    public enum ClientError: Error, LocalizedError {
        case missingKey
        case http(Int)
        public var errorDescription: String? {
            switch self {
            case .missingKey: return "Kein Open-Charge-Map-API-Key hinterlegt (Einstellungen)."
            case .http(let code): return "Open Charge Map antwortet mit HTTP \(code)."
            }
        }
    }

    // MARK: Referenzdaten (Betreiberliste)

    public func fetchOperators() async throws -> [ChargingOperator] {
        let data = try await get("referencedata/", query: [])
        let ref = try JSONDecoder().decode(OCMReferenceData.self, from: data)
        return (ref.Operators ?? [])
            .compactMap { op in op.Title.map { ChargingOperator(id: op.ID, name: $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Stationen

    /// Stationen in einer Bounding Box.
    public func fetchStations(in box: GeoBox, minPowerKW: Double, operatorIDs: Set<Int> = [],
                              maxResults: Int = 500, operators: [Int: String] = [:]) async throws -> [ChargingStation] {
        var q: [URLQueryItem] = [
            .init(name: "boundingbox", value: "(\(box.maxLat),\(box.minLon)),(\(box.minLat),\(box.maxLon))"),
            .init(name: "maxresults", value: String(maxResults)),
            .init(name: "compact", value: "true"),
            .init(name: "verbose", value: "false"),
            .init(name: "minpowerkw", value: String(Int(minPowerKW)))
        ]
        if !operatorIDs.isEmpty {
            q.append(.init(name: "operatorid", value: operatorIDs.sorted().map(String.init).joined(separator: ",")))
        }
        let data = try await get("poi/", query: q)
        let pois = try JSONDecoder().decode([OCMPOI].self, from: data)
        return pois.compactMap { $0.toStation(operators: operators) }
    }

    /// Stationen entlang einer Route (Korridor). Fragt abschnittsweise ab und filtert per Projektion.
    public func fetchStations(along route: RouteGeometry, corridorKm: Double, minPowerKW: Double,
                              operatorIDs: Set<Int> = [], operators: [Int: String] = [:]) async throws -> [ChargingStation] {
        let boxes = route.corridorBoxes(chunkKm: 80, paddingKm: corridorKm)
        var all: [Int: ChargingStation] = [:]
        // Begrenzte Parallelität, um die API nicht zu überlasten.
        let batchSize = 3
        var index = 0
        while index < boxes.count {
            let batch = boxes[index..<min(index + batchSize, boxes.count)]
            try await withThrowingTaskGroup(of: [ChargingStation].self) { group in
                for box in batch {
                    group.addTask {
                        try await self.fetchStations(in: box, minPowerKW: minPowerKW, operatorIDs: operatorIDs,
                                                     maxResults: 1000, operators: operators)
                    }
                }
                for try await list in group {
                    for s in list { all[s.id] = s }
                }
            }
            index += batchSize
        }
        return all.values.filter { route.project($0.location).offset <= corridorKm * 1000 }
    }

    private func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        guard !apiKey.isEmpty else { throw ClientError.missingKey }
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query + [.init(name: "output", value: "json"), .init(name: "key", value: apiKey)]
        var req = URLRequest(url: comps.url!)
        req.setValue("ID7Route/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ClientError.http(http.statusCode)
        }
        return data
    }
}

// MARK: - API-Modelle (bewusst tolerant: alle Felder optional)

struct OCMReferenceData: Decodable {
    struct Op: Decodable { let ID: Int; let Title: String? }
    let Operators: [Op]?
}

struct OCMPOI: Decodable {
    struct Address: Decodable {
        let Title: String?
        let AddressLine1: String?
        let Town: String?
        let Postcode: String?
        let Latitude: Double?
        let Longitude: Double?
    }
    struct Connection: Decodable {
        let ConnectionTypeID: Int?
        let CurrentTypeID: Int?
        let PowerKW: Double?
        let Quantity: Int?
        let StatusTypeID: Int?
    }
    let ID: Int
    let OperatorID: Int?
    let UsageCost: String?
    let AddressInfo: Address?
    let Connections: [Connection]?
    let NumberOfPoints: Int?
    let StatusTypeID: Int?
    let DateLastVerified: String?

    /// Bekannte IDs der OCM-Referenzdaten. Unbekannte IDs landen bei `.other`.
    static func kind(for connectionTypeID: Int?) -> ConnectorKind {
        switch connectionTypeID {
        case 33: return .ccs2                 // CCS (Type 2)
        case 25, 1036: return .type2          // Type 2 Socket / Tethered
        case 2: return .chademo
        case 27, 30: return .tesla
        default: return .other
        }
    }

    func toStation(operators: [Int: String]) -> ChargingStation? {
        guard let a = AddressInfo, let lat = a.Latitude, let lon = a.Longitude else { return nil }
        let conns: [Connector] = (Connections ?? []).map { c in
            let kind = OCMPOI.kind(for: c.ConnectionTypeID)
            let isDC = c.CurrentTypeID == 30 || kind == .ccs2 || kind == .chademo
            return Connector(kind: kind, powerKW: c.PowerKW ?? 0, isDC: isDC, quantity: c.Quantity ?? 1)
        }
        // StatusTypeID: 50 = in Betrieb; 100/150/200 = nicht in Betrieb / geplant / entfernt; sonst unbekannt.
        let operational: Bool?
        switch StatusTypeID {
        case 50, 75: operational = true
        case 100, 150, 200, 210: operational = false
        default: operational = nil
        }
        let opName = OperatorID.flatMap { operators[$0] } ?? "Unbekannter Betreiber"
        let address = [a.AddressLine1, [a.Postcode, a.Town].compactMap { $0 }.joined(separator: " ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        return ChargingStation(
            id: ID, name: a.Title ?? opName,
            operatorID: (OperatorID == 1 ? nil : OperatorID), // 1 = „(Unknown Operator)“
            operatorName: opName,
            location: GeoPoint(latitude: lat, longitude: lon), address: address,
            connectors: conns, numberOfPoints: NumberOfPoints, isOperational: operational,
            usageCost: UsageCost, lastVerified: DateLastVerified.flatMap(OCMPOI.parseDate))
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
