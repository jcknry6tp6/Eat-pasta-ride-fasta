import XCTest
@testable import EVRouteCore

final class VehicleTests: XCTestCase {
    func testChargeTime10to80MatchesManufacturerRoughly() {
        // VW-Angaben (zu prüfen): Pro ≈ 28 min, Pro S ≈ 26 min an ausreichend starker Säule.
        let pro = VehicleProfile.id7Pro.chargeDuration(from: 0.1, to: 0.8, stationPowerKW: 350) / 60
        let proS = VehicleProfile.id7ProS.chargeDuration(from: 0.1, to: 0.8, stationPowerKW: 350) / 60
        XCTAssert((23...33).contains(pro), "Pro: \(pro) min")
        XCTAssert((21...31).contains(proS), "Pro S: \(proS) min")
    }

    func testStationPowerLimitsCharging() {
        let v = VehicleProfile.id7ProS
        let fast = v.chargeDuration(from: 0.1, to: 0.8, stationPowerKW: 300)
        let slow = v.chargeDuration(from: 0.1, to: 0.8, stationPowerKW: 50)
        XCTAssertGreaterThan(slow, fast * 2)
    }

    func testCumulativeTableMatchesDirectIntegration() {
        let v = VehicleProfile.id7Pro
        let t = v.cumulativeChargeTable(stationPowerKW: 150)
        XCTAssertEqual(t[80] - t[20], v.chargeDuration(from: 0.2, to: 0.8, stationPowerKW: 150), accuracy: 5)
    }
}

final class ConsumptionTests: XCTestCase {
    func testHighwayConsumptionPlausible() {
        let m = ConsumptionModel(vehicle: .id7ProS, conditions: DrivingConditions(temperatureC: 15))
        let c130 = m.kWhPerKm(avgSpeedKmh: 130) * 100
        let c100 = m.kWhPerKm(avgSpeedKmh: 100) * 100
        // Grobe Plausibilität: realistische Werte liegen bei ~15–24 kWh/100 km
        XCTAssert((17...25).contains(c130), "130 km/h: \(c130)")
        XCTAssert((13...20).contains(c100), "100 km/h: \(c100)")
        XCTAssertGreaterThan(c130, c100)
    }

    func testColdIncreasesConsumption() {
        let warm = ConsumptionModel(vehicle: .id7Pro, conditions: DrivingConditions(temperatureC: 20))
        let cold = ConsumptionModel(vehicle: .id7Pro, conditions: DrivingConditions(temperatureC: -5))
        XCTAssertGreaterThan(cold.kWhPerKm(avgSpeedKmh: 110), warm.kWhPerKm(avgSpeedKmh: 110) * 1.1)
    }

    func testCruiseCapLimitsSpeed() {
        let capped = ConsumptionModel(vehicle: .id7Pro, conditions: DrivingConditions(maxCruiseKmh: 110))
        XCTAssertEqual(capped.kWhPerKm(avgSpeedKmh: 150), capped.kWhPerKm(avgSpeedKmh: 110), accuracy: 1e-9)
    }
}

final class GeoTests: XCTestCase {
    func testProjection() {
        // Gerade Linie entlang des 50. Breitengrads
        let pts = (0...100).map { GeoPoint(latitude: 50, longitude: 8 + Double($0) * 0.01) }
        let r = RouteGeometry(points: pts)
        let p = r.project(GeoPoint(latitude: 50.01, longitude: 8.5))
        XCTAssertEqual(p.offset, 1_105, accuracy: 30)
        XCTAssertEqual(p.along, r.length / 2, accuracy: 300)
    }

    func testCorridorBoxesCoverRoute() {
        let pts = (0...600).map { GeoPoint(latitude: 48 + Double($0) * 0.01, longitude: 9) }
        let r = RouteGeometry(points: pts)
        let boxes = r.corridorBoxes(chunkKm: 80, paddingKm: 5)
        XCTAssertGreaterThanOrEqual(boxes.count, 8)
        for p in pts { XCTAssert(boxes.contains { $0.contains(p) }) }
    }
}

final class PlannerTests: XCTestCase {
    /// Künstliche, gerade 800-km-Route nach Norden mit Säulen alle ~50 km.
    func makeRoute(km: Double = 800) -> RouteGeometry {
        let steps = Int(km)
        return RouteGeometry(points: (0...steps).map { GeoPoint(latitude: 45 + Double($0) / 111.0, longitude: 10) })
    }

    func station(id: Int, km: Double, power: Double, offsetKm: Double = 0.3, op: Int? = 10) -> ChargingStation {
        ChargingStation(id: id, name: "S\(id)", operatorID: op, operatorName: "Op\(op ?? 0)",
                        location: GeoPoint(latitude: 45 + km / 111.0, longitude: 10 + offsetKm / 78.7),
                        address: "", connectors: [Connector(kind: .ccs2, powerKW: power, isDC: true, quantity: 4)],
                        numberOfPoints: 4, isOperational: true, usageCost: nil, lastVerified: nil)
    }

    func testShortTripNeedsNoStop() throws {
        let planner = ChargePlanner(vehicle: .id7ProS, conditions: .init(), settings: .init(startSoC: 0.9))
        let plan = try planner.plan(route: makeRoute(km: 150), routeDuration: 150 / 110 * 3600, stations: [],
                                    departure: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(plan.stops.isEmpty)
        XCTAssertGreaterThanOrEqual(plan.arrivalSoC, 0.15)
    }

    func testLongTripPlansStopsAndRespectsReserves() throws {
        let stations = stride(from: 50.0, to: 800, by: 50).enumerated().map { station(id: $0.offset, km: $0.element, power: 150) }
        let settings = PlannerSettings(startSoC: 0.9, minSoCAtCharger: 0.1, minSoCAtDestination: 0.15, maxChargeSoC: 0.85)
        let planner = ChargePlanner(vehicle: .id7ProS, conditions: .init(), settings: settings)
        let plan = try planner.plan(route: makeRoute(), routeDuration: 800 / 115 * 3600, stations: stations,
                                    departure: Date(timeIntervalSince1970: 0))
        XCTAssertGreaterThanOrEqual(plan.stops.count, 1)
        XCTAssertLessThanOrEqual(plan.stops.count, 4)
        for s in plan.stops {
            XCTAssertGreaterThanOrEqual(s.arrivalSoC, 0.10 - 1e-9)
            XCTAssertLessThanOrEqual(s.departureSoC, 0.85 + 1e-9)
            XCTAssertGreaterThan(s.departureSoC, s.arrivalSoC)
        }
        XCTAssertGreaterThanOrEqual(plan.arrivalSoC, 0.15 - 1e-9)
        XCTAssertEqual(plan.totalDuration, plan.driveDuration + plan.chargeDuration, accuracy: 1)
    }

    func testPrefersFastCharger() throws {
        // Bei km 350 eine langsame und eine schnelle Säule fast am selben Ort.
        let stations = [station(id: 1, km: 350, power: 50), station(id: 2, km: 360, power: 300)]
        let settings = PlannerSettings(startSoC: 0.9)
        let planner = ChargePlanner(vehicle: .id7ProS, conditions: .init(), settings: settings)
        let plan = try planner.plan(route: makeRoute(km: 600), routeDuration: 600 / 115 * 3600, stations: stations,
                                    departure: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(plan.stops.map(\.station.id), [2])
    }

    func testUnreachableWhenGapTooLarge() {
        let planner = ChargePlanner(vehicle: .id7Pro, conditions: .init(), settings: .init(startSoC: 0.5))
        XCTAssertThrowsError(try planner.plan(route: makeRoute(km: 900), routeDuration: 900 / 115 * 3600,
                                              stations: [station(id: 1, km: 100, power: 150)],
                                              departure: Date()))
    }

    func testFilterByOperator() {
        let f = StationFilter.from(providers: [ChargingProvider(name: "Karte A", operatorIDs: [10])], base: .init())
        XCTAssertTrue(f.matches(station(id: 1, km: 0, power: 150, op: 10)))
        XCTAssertFalse(f.matches(station(id: 2, km: 0, power: 150, op: 11)))
        XCTAssertFalse(f.matches(station(id: 3, km: 0, power: 150, op: nil)))
        XCTAssertFalse(f.matches(station(id: 4, km: 0, power: 22, op: 10)))
    }

    func testOCMDecoding() throws {
        let json = """
        [{"ID":42,"OperatorID":3534,"UsageCost":"0,59 €/kWh","StatusTypeID":50,"NumberOfPoints":6,
          "DateLastVerified":"2024-03-01T12:00:00Z",
          "AddressInfo":{"Title":"Rasthof X","AddressLine1":"A7","Town":"Kassel","Postcode":"34000","Latitude":51.3,"Longitude":9.5},
          "Connections":[{"ConnectionTypeID":33,"CurrentTypeID":30,"PowerKW":350,"Quantity":6},
                         {"ConnectionTypeID":25,"CurrentTypeID":20,"PowerKW":22,"Quantity":2}]}]
        """.data(using: .utf8)!
        let pois = try JSONDecoder().decode([OCMPOI].self, from: json)
        let s = try XCTUnwrap(pois.first?.toStation(operators: [3534: "IONITY"]))
        XCTAssertEqual(s.operatorName, "IONITY")
        XCTAssertEqual(s.maxCCSPowerKW, 350)
        XCTAssertEqual(s.isOperational, true)
        XCTAssertNotNil(s.lastVerified)
    }
}

final class RefineTests: XCTestCase {
    func testRefineWithSlowerTrafficShiftsArrival() throws {
        let t = Fixtures.self
        let stations = stride(from: 50.0, to: 600, by: 50).enumerated().map { t.station(id: $0.offset, km: $0.element, power: 150) }
        let planner = ChargePlanner(vehicle: .id7ProS, conditions: .init(), settings: .init(startSoC: 0.9))
        let plan = try planner.plan(route: t.makeRoute(km: 600), routeDuration: 600 / 115 * 3600, stations: stations,
                                    departure: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(plan.stops.isEmpty)
        // Gleiche Distanzen, aber 20 % mehr Fahrzeit (Stau)
        var legs: [LegMeasurement] = []
        var last = 0.0
        for s in plan.stops { legs.append(.init(distanceMeters: s.distanceAlongRoute - last, duration: (s.distanceAlongRoute - last) / (115 / 3.6) * 1.2)); last = s.distanceAlongRoute }
        legs.append(.init(distanceMeters: plan.distanceMeters - last, duration: (plan.distanceMeters - last) / (115 / 3.6) * 1.2))
        let (refined, warnings) = planner.refine(plan, legs: legs)
        XCTAssertGreaterThan(refined.arrival, plan.arrival)
        XCTAssertTrue(warnings.isEmpty, "\(warnings)")
    }
}

enum Fixtures {
    static func makeRoute(km: Double = 800) -> RouteGeometry {
        RouteGeometry(points: (0...Int(km)).map { GeoPoint(latitude: 45 + Double($0) / 111.0, longitude: 10) })
    }
    static func station(id: Int, km: Double, power: Double) -> ChargingStation {
        ChargingStation(id: id, name: "S\(id)", operatorID: 10, operatorName: "Op",
                        location: GeoPoint(latitude: 45 + km / 111.0, longitude: 10.004), address: "",
                        connectors: [Connector(kind: .ccs2, powerKW: power, isDC: true, quantity: 4)],
                        numberOfPoints: 4, isOperational: true, usageCost: nil, lastVerified: nil)
    }
}
