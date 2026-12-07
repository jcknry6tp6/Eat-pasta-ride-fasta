import Foundation

public enum ConnectorKind: String, Codable, Sendable, CaseIterable {
    case ccs2 = "CCS"
    case type2 = "Typ 2"
    case chademo = "CHAdeMO"
    case tesla = "Tesla"
    case other = "Andere"
}

public struct Connector: Codable, Hashable, Sendable {
    public var kind: ConnectorKind
    public var powerKW: Double
    public var isDC: Bool
    public var quantity: Int
    public init(kind: ConnectorKind, powerKW: Double, isDC: Bool, quantity: Int) {
        self.kind = kind; self.powerKW = powerKW; self.isDC = isDC; self.quantity = quantity
    }
}

/// Ladestandort (eine Adresse, ggf. mehrere Ladepunkte).
public struct ChargingStation: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var operatorID: Int?
    public var operatorName: String
    public var location: GeoPoint
    public var address: String
    public var connectors: [Connector]
    public var numberOfPoints: Int?
    /// `nil` = unbekannt. Kein Echtzeit-Status, sondern der in der Datenbank gepflegte Betriebsstatus.
    public var isOperational: Bool?
    public var usageCost: String?
    public var lastVerified: Date?

    public init(id: Int, name: String, operatorID: Int?, operatorName: String, location: GeoPoint, address: String,
                connectors: [Connector], numberOfPoints: Int?, isOperational: Bool?, usageCost: String?, lastVerified: Date?) {
        self.id = id; self.name = name; self.operatorID = operatorID; self.operatorName = operatorName
        self.location = location; self.address = address; self.connectors = connectors
        self.numberOfPoints = numberOfPoints; self.isOperational = isOperational
        self.usageCost = usageCost; self.lastVerified = lastVerified
    }

    /// Höchste Leistung über einen für den ID.7 nutzbaren Anschluss (CCS oder Typ 2).
    public var maxUsablePowerKW: Double {
        connectors.filter { $0.kind == .ccs2 || $0.kind == .type2 }.map(\.powerKW).max() ?? 0
    }

    public var hasCCS: Bool { connectors.contains { $0.kind == .ccs2 } }
    public var maxCCSPowerKW: Double { connectors.filter { $0.kind == .ccs2 }.map(\.powerKW).max() ?? 0 }
}

public struct ChargingOperator: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public init(id: Int, name: String) { self.id = id; self.name = name }
}

/// Ein Ladetarif/eine Ladekarte des Nutzers (z. B. „EnBW mobility+“).
///
/// Welche Betreiber eine Karte per Roaming akzeptiert, ist in keiner offenen Datenbank zuverlässig
/// hinterlegt. Deshalb ordnet der Nutzer die Betreiber selbst zu.
public struct ChargingProvider: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var operatorIDs: Set<Int>
    public var isEnabled: Bool
    public init(id: UUID = UUID(), name: String, operatorIDs: Set<Int>, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.operatorIDs = operatorIDs; self.isEnabled = isEnabled
    }
}

public struct StationFilter: Codable, Hashable, Sendable {
    /// Leer = alle Betreiber erlaubt.
    public var allowedOperatorIDs: Set<Int>
    public var minPowerKW: Double
    public var requireCCS: Bool
    /// Stationen ausblenden, die in der Datenbank als „nicht in Betrieb“ markiert sind.
    public var hideNonOperational: Bool
    /// Stationen ohne Betreiberangabe zulassen, wenn ein Betreiberfilter aktiv ist.
    public var includeUnknownOperator: Bool

    public init(allowedOperatorIDs: Set<Int> = [], minPowerKW: Double = 50, requireCCS: Bool = true,
                hideNonOperational: Bool = true, includeUnknownOperator: Bool = false) {
        self.allowedOperatorIDs = allowedOperatorIDs; self.minPowerKW = minPowerKW; self.requireCCS = requireCCS
        self.hideNonOperational = hideNonOperational; self.includeUnknownOperator = includeUnknownOperator
    }

    public static func from(providers: [ChargingProvider], base: StationFilter) -> StationFilter {
        var f = base
        f.allowedOperatorIDs = providers.filter(\.isEnabled).reduce(into: Set<Int>()) { $0.formUnion($1.operatorIDs) }
        return f
    }

    public func matches(_ s: ChargingStation) -> Bool {
        if requireCCS && !s.hasCCS { return false }
        let power = requireCCS ? s.maxCCSPowerKW : s.maxUsablePowerKW
        if power < minPowerKW { return false }
        if hideNonOperational && s.isOperational == false { return false }
        if !allowedOperatorIDs.isEmpty {
            guard let op = s.operatorID else { return includeUnknownOperator }
            if !allowedOperatorIDs.contains(op) { return false }
        }
        return true
    }
}
