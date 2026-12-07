import Foundation
import EVRouteCore

/// Persistente Einstellungen (UserDefaults). Der API-Key liegt in der Keychain.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var vehicle: VehicleProfile { didSet { save(vehicle, "vehicle") } }
    @Published var conditions: DrivingConditions { didSet { save(conditions, "conditions") } }
    /// Manuelle Temperatur statt Prognose/Schätzung verwenden
    @Published var useManualTemperature: Bool { didSet { defaults.set(useManualTemperature, forKey: "manualTemp") } }
    @Published var planner: PlannerSettings { didSet { save(planner, "planner") } }
    @Published var baseFilter: StationFilter { didSet { save(baseFilter, "filter") } }
    @Published var providers: [ChargingProvider] { didSet { save(providers, "providers") } }
    /// Gecachte Betreiberliste aus Open Charge Map
    @Published var operators: [ChargingOperator] { didSet { save(operators, "operators") } }
    @Published var ocmAPIKey: String { didSet { Keychain.set(ocmAPIKey, for: "ocmAPIKey") } }
    @Published var voiceGuidance: Bool { didSet { defaults.set(voiceGuidance, forKey: "voice") } }
    @Published var routingProvider: RoutingProviderKind { didSet { defaults.set(routingProvider.rawValue, forKey: "router") } }
    @Published var tomtomAPIKey: String { didSet { Keychain.set(tomtomAPIKey, for: "tomtomAPIKey") } }
    @Published var googleAPIKey: String { didSet { Keychain.set(googleAPIKey, for: "googleAPIKey") } }

    private let defaults = UserDefaults.standard

    init() {
        vehicle = Self.load("vehicle") ?? .id7ProS
        conditions = Self.load("conditions") ?? DrivingConditions()
        useManualTemperature = UserDefaults.standard.bool(forKey: "manualTemp")
        planner = Self.load("planner") ?? PlannerSettings()
        baseFilter = Self.load("filter") ?? StationFilter()
        providers = Self.load("providers") ?? []
        operators = Self.load("operators") ?? []
        ocmAPIKey = Keychain.get("ocmAPIKey") ?? ""
        voiceGuidance = UserDefaults.standard.object(forKey: "voice") as? Bool ?? true
        routingProvider = UserDefaults.standard.string(forKey: "router").flatMap(RoutingProviderKind.init(rawValue:)) ?? .tomtom
        tomtomAPIKey = Keychain.get("tomtomAPIKey") ?? ""
        googleAPIKey = Keychain.get("googleAPIKey") ?? ""
    }

    /// Gewählter Routing-Anbieter. Ohne Key: Apple Karten.
    var router: RoutingProvider {
        switch routingProvider {
        case .tomtom where !tomtomAPIKey.isEmpty: return TomTomRoutingProvider(apiKey: tomtomAPIKey)
        case .google where !googleAPIKey.isEmpty: return GoogleRoutesProvider(apiKey: googleAPIKey)
        default: return AppleRoutingProvider()
        }
    }

    /// Aktiver Filter: Basisfilter + Betreiber aus den aktivierten Ladekarten.
    var effectiveFilter: StationFilter {
        StationFilter.from(providers: providers, base: baseFilter)
    }

    var operatorNames: [Int: String] {
        Dictionary(operators.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// Minimaler Keychain-Wrapper für den API-Key.
enum Keychain {
    static func set(_ value: String, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
