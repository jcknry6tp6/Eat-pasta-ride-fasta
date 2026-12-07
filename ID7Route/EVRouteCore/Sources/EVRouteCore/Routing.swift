import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Anbieterneutrales Routenmodell

/// Manövertyp, vereinheitlicht über alle Routing-Anbieter.
public enum ManeuverKind: String, Codable, Sendable {
    case depart, straight, slightLeft, slightRight, turnLeft, turnRight, sharpLeft, sharpRight
    case uTurn, keepLeft, keepRight, rampLeft, rampRight, merge, roundabout, ferry, arrive, waypoint, unknown

    /// SF-Symbol für Anzeige auf iPhone und CarPlay.
    public var symbol: String {
        switch self {
        case .depart, .straight, .unknown, .merge: return "arrow.up"
        case .slightLeft, .keepLeft: return "arrow.up.left"
        case .slightRight, .keepRight: return "arrow.up.right"
        case .turnLeft, .sharpLeft: return "arrow.turn.up.left"
        case .turnRight, .sharpRight: return "arrow.turn.up.right"
        case .uTurn: return "arrow.uturn.left"
        case .rampLeft: return "arrow.up.left"
        case .rampRight: return "arrow.up.right"
        case .roundabout: return "arrow.triangle.turn.up.right.circle"
        case .ferry: return "ferry"
        case .arrive, .waypoint: return "flag.checkered"
        }
    }

    /// Codes von TomTom (`guidance.instructions[].maneuver`) und Google (`navigationInstruction.maneuver`).
    public static func fromProviderCode(_ code: String?) -> ManeuverKind {
        guard let c = code?.uppercased(), !c.isEmpty else { return .unknown }
        if c.contains("ROUNDABOUT") { return .roundabout }
        if c.contains("UTURN") || c.contains("U_TURN") { return .uTurn }
        if c.contains("FERRY") { return .ferry }
        if c.hasPrefix("ARRIVE") { return .arrive }
        if c.hasPrefix("WAYPOINT") { return .waypoint }
        if c == "DEPART" { return .depart }
        if c.contains("MERGE") || c.contains("ENTER_") { return .merge }
        let left = c.contains("LEFT"), right = c.contains("RIGHT")
        if c.contains("EXIT") || c.contains("RAMP") { return left ? .rampLeft : .rampRight }
        if c.contains("SHARP") { return left ? .sharpLeft : .sharpRight }
        if c.contains("SLIGHT") || c.contains("BEAR") { return left ? .slightLeft : .slightRight }
        if c.contains("KEEP") || c.contains("FORK") { return left ? .keepLeft : .keepRight }
        if c.contains("TURN") { return left ? .turnLeft : (right ? .turnRight : .unknown) }
        if c.contains("STRAIGHT") || c.contains("FOLLOW") || c == "NAME_CHANGE" { return .straight }
        return .unknown
    }

    /// Für Anbieter ohne Manövercode (Apple Karten): aus dem Anweisungstext ableiten. Heuristik.
    public static func fromInstructionText(_ text: String) -> ManeuverKind {
        let s = text.lowercased()
        if s.contains("kreisverkehr") || s.contains("roundabout") { return .roundabout }
        if s.contains("wenden") || s.contains("u-turn") { return .uTurn }
        if s.contains("ausfahrt") || s.contains("exit") { return s.contains("links") || s.contains("left") ? .rampLeft : .rampRight }
        if s.contains("halb links") || s.contains("slight left") { return .slightLeft }
        if s.contains("halb rechts") || s.contains("slight right") { return .slightRight }
        if s.contains("links halten") || s.contains("keep left") { return .keepLeft }
        if s.contains("rechts halten") || s.contains("keep right") { return .keepRight }
        if s.contains("links") || s.contains("left") { return .turnLeft }
        if s.contains("rechts") || s.contains("right") { return .turnRight }
        if s.contains("ziel") || s.contains("destination") { return .arrive }
        return .straight
    }
}

/// Ein Manöver auf einer Teilstrecke.
public struct RouteManeuver: Codable, Hashable, Sendable {
    /// Position des Manövers ab Beginn der Teilstrecke (m)
    public var offsetMeters: Double
    public var instruction: String
    public var kind: ManeuverKind
    public var location: GeoPoint?
    public init(offsetMeters: Double, instruction: String, kind: ManeuverKind, location: GeoPoint?) {
        self.offsetMeters = offsetMeters; self.instruction = instruction; self.kind = kind; self.location = location
    }
}

/// Eine Teilstrecke (Start → Ziel bzw. → Ladestopp).
public struct RouteLeg: Codable, Hashable, Sendable {
    public var points: [GeoPoint]
    public var distanceMeters: Double
    /// Fahrzeit inkl. Verkehr (bei Abfahrt in der Zukunft: Prognose des Anbieters)
    public var durationSeconds: TimeInterval
    /// Verzögerung durch Verkehr, falls der Anbieter sie liefert
    public var trafficDelaySeconds: TimeInterval?
    public var maneuvers: [RouteManeuver]
    public var provider: String

    public init(points: [GeoPoint], distanceMeters: Double, durationSeconds: TimeInterval,
                trafficDelaySeconds: TimeInterval?, maneuvers: [RouteManeuver], provider: String) {
        self.points = points; self.distanceMeters = distanceMeters; self.durationSeconds = durationSeconds
        self.trafficDelaySeconds = trafficDelaySeconds; self.maneuvers = maneuvers.sorted { $0.offsetMeters < $1.offsetMeters }
        self.provider = provider
    }
}

public enum RoutingError: Error, LocalizedError {
    case missingKey(String)
    case http(String, Int, String)
    case noRoute(String)
    public var errorDescription: String? {
        switch self {
        case .missingKey(let p): return "Kein API-Key für \(p) hinterlegt."
        case .http(let p, let code, let body): return "\(p) antwortet mit HTTP \(code). \(body.prefix(200))"
        case .noRoute(let p): return "\(p) hat keine Route gefunden."
        }
    }
}

public protocol RoutingProvider: Sendable {
    var name: String { get }
    /// - Parameter departure: `nil` = jetzt; ein Zeitpunkt in der Zukunft nutzt die Verkehrsprognose.
    func route(from: GeoPoint, to: GeoPoint, departure: Date?) async throws -> RouteLeg
}

// MARK: - TomTom Routing API

/// TomTom Routing API (`calculateRoute`). Verkehr (live + historisch), Abfahrt in der Zukunft (`departAt`),
/// Abbiegehinweise auf Deutsch mit Manövercodes.
public struct TomTomRoutingProvider: RoutingProvider {
    public let name = "TomTom"
    public var apiKey: String
    public var language: String

    public init(apiKey: String, language: String = "de-DE") {
        self.apiKey = apiKey; self.language = language
    }

    public func route(from: GeoPoint, to: GeoPoint, departure: Date?) async throws -> RouteLeg {
        guard !apiKey.isEmpty else { throw RoutingError.missingKey(name) }
        let locs = "\(from.latitude),\(from.longitude):\(to.latitude),\(to.longitude)"
        var c = URLComponents(string: "https://api.tomtom.com/routing/1/calculateRoute/\(locs)/json")!
        var q: [URLQueryItem] = [
            .init(name: "key", value: apiKey),
            .init(name: "travelMode", value: "car"),
            .init(name: "routeType", value: "fastest"),
            .init(name: "traffic", value: "true"),
            .init(name: "instructionsType", value: "text"),
            .init(name: "language", value: language),
            .init(name: "routeRepresentation", value: "polyline")
        ]
        if let d = departure, d > Date().addingTimeInterval(60) {
            q.append(.init(name: "departAt", value: RoutingDates.iso8601(d)))
        }
        c.queryItems = q
        let data = try await HTTP.get(c.url!, provider: name)
        return try Self.parse(data)
    }

    struct Response: Decodable {
        struct Route: Decodable {
            struct Summary: Decodable { let lengthInMeters: Double; let travelTimeInSeconds: Double; let trafficDelayInSeconds: Double? }
            struct Leg: Decodable { struct P: Decodable { let latitude: Double; let longitude: Double }; let points: [P] }
            struct Guidance: Decodable {
                struct Instruction: Decodable {
                    let routeOffsetInMeters: Double?
                    let maneuver: String?
                    let message: String?
                    let point: Leg.P?
                }
                let instructions: [Instruction]?
            }
            let summary: Summary
            let legs: [Leg]
            let guidance: Guidance?
        }
        let routes: [Route]
    }

    public static func parse(_ data: Data) throws -> RouteLeg {
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard let route = r.routes.first else { throw RoutingError.noRoute("TomTom") }
        let points = route.legs.flatMap { $0.points.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) } }
        let maneuvers = (route.guidance?.instructions ?? []).compactMap { i -> RouteManeuver? in
            guard let off = i.routeOffsetInMeters else { return nil }
            return RouteManeuver(offsetMeters: off, instruction: i.message ?? "",
                                 kind: ManeuverKind.fromProviderCode(i.maneuver),
                                 location: i.point.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) })
        }
        return RouteLeg(points: points, distanceMeters: route.summary.lengthInMeters,
                        durationSeconds: route.summary.travelTimeInSeconds,
                        trafficDelaySeconds: route.summary.trafficDelayInSeconds,
                        maneuvers: maneuvers, provider: "TomTom")
    }
}

// MARK: - Google Routes API

/// Google Routes API (`computeRoutes`, v2) mit `TRAFFIC_AWARE_OPTIMAL`.
///
/// Achtung Nutzungsbedingungen: Für Kunden im EWR schränken Googles Bedingungen (Stand Juli 2025) die
/// Anzeige von Routenschritten/-beschreibungen zusammen mit einer Karte ein. Vor Nutzung die für dich
/// geltenden Google-Maps-Platform-Bedingungen prüfen.
public struct GoogleRoutesProvider: RoutingProvider {
    public let name = "Google"
    public var apiKey: String
    public var language: String

    public init(apiKey: String, language: String = "de-DE") {
        self.apiKey = apiKey; self.language = language
    }

    static let fieldMask = [
        "routes.distanceMeters", "routes.duration", "routes.staticDuration",
        "routes.polyline.encodedPolyline",
        "routes.legs.steps.distanceMeters", "routes.legs.steps.startLocation",
        "routes.legs.steps.navigationInstruction"
    ].joined(separator: ",")

    public func route(from: GeoPoint, to: GeoPoint, departure: Date?) async throws -> RouteLeg {
        guard !apiKey.isEmpty else { throw RoutingError.missingKey(name) }
        func wp(_ p: GeoPoint) -> [String: Any] {
            ["location": ["latLng": ["latitude": p.latitude, "longitude": p.longitude]]]
        }
        var body: [String: Any] = [
            "origin": wp(from), "destination": wp(to),
            "travelMode": "DRIVE",
            "routingPreference": "TRAFFIC_AWARE_OPTIMAL",
            "polylineQuality": "HIGH_QUALITY",
            "languageCode": language,
            "units": "METRIC"
        ]
        if let d = departure, d > Date().addingTimeInterval(60) {
            body["departureTime"] = RoutingDates.rfc3339UTC(d)
        }
        var req = URLRequest(url: URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(Self.fieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await HTTP.send(req, provider: name)
        return try Self.parse(data)
    }

    struct Response: Decodable {
        struct Route: Decodable {
            struct Polyline: Decodable { let encodedPolyline: String? }
            struct Leg: Decodable {
                struct Step: Decodable {
                    struct Loc: Decodable { struct LL: Decodable { let latitude: Double; let longitude: Double }; let latLng: LL? }
                    struct Nav: Decodable { let maneuver: String?; let instructions: String? }
                    let distanceMeters: Double?
                    let startLocation: Loc?
                    let navigationInstruction: Nav?
                }
                let steps: [Step]?
            }
            let distanceMeters: Double?
            let duration: String?
            let staticDuration: String?
            let polyline: Polyline?
            let legs: [Leg]?
        }
        let routes: [Route]?
    }

    public static func parse(_ data: Data) throws -> RouteLeg {
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard let route = r.routes?.first, let enc = route.polyline?.encodedPolyline else { throw RoutingError.noRoute("Google") }
        let points = Polyline.decode(enc)
        var offset = 0.0
        var maneuvers: [RouteManeuver] = []
        for step in route.legs?.flatMap({ $0.steps ?? [] }) ?? [] {
            // Google: Anweisung beschreibt das Manöver am Anfang des Schritts
            if let nav = step.navigationInstruction {
                maneuvers.append(RouteManeuver(offsetMeters: offset, instruction: nav.instructions ?? "",
                                               kind: ManeuverKind.fromProviderCode(nav.maneuver),
                                               location: step.startLocation?.latLng.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }))
            }
            offset += step.distanceMeters ?? 0
        }
        let distance = route.distanceMeters ?? offset
        maneuvers.append(RouteManeuver(offsetMeters: distance, instruction: "Ziel erreicht", kind: .arrive, location: points.last))
        let duration = RoutingDates.seconds(route.duration) ?? 0
        let staticD = RoutingDates.seconds(route.staticDuration)
        return RouteLeg(points: points, distanceMeters: distance, durationSeconds: duration,
                        trafficDelaySeconds: staticD.map { max(0, duration - $0) },
                        maneuvers: maneuvers.filter { $0.kind != .depart }, provider: "Google")
    }
}

// MARK: - Hilfen

/// Google Encoded Polyline (Genauigkeit 1e-5).
public enum Polyline {
    public static func decode(_ s: String, precision: Double = 1e5) -> [GeoPoint] {
        var points: [GeoPoint] = []
        let bytes = Array(s.utf8)
        var i = 0, lat = 0, lon = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : (result >> 1) }
            }
            return nil
        }
        while i < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat; lon += dLon
            points.append(GeoPoint(latitude: Double(lat) / precision, longitude: Double(lon) / precision))
        }
        return points
    }
}

enum RoutingDates {
    /// TomTom `departAt`: ISO-8601 mit Zeitzonen-Offset
    static func iso8601(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone.current
        return f.string(from: d)
    }

    static func rfc3339UTC(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    /// Google-Dauer "1234s" → 1234
    static func seconds(_ s: String?) -> TimeInterval? {
        guard let s, s.hasSuffix("s") else { return nil }
        return TimeInterval(s.dropLast())
    }
}

enum HTTP {
    static func get(_ url: URL, provider: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        return try await send(req, provider: provider)
    }

    static func send(_ req: URLRequest, provider: String) async throws -> Data {
        var req = req
        req.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RoutingError.http(provider, http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }
}
