import XCTest
@testable import EVRouteCore

final class RoutingTests: XCTestCase {
    func testPolylineDecodeGoogleReferenceExample() {
        // Beispiel aus Googles Dokumentation des Polyline-Formats
        let pts = Polyline.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[0].latitude, 38.5, accuracy: 1e-6)
        XCTAssertEqual(pts[0].longitude, -120.2, accuracy: 1e-6)
        XCTAssertEqual(pts[2].latitude, 43.252, accuracy: 1e-6)
        XCTAssertEqual(pts[2].longitude, -126.453, accuracy: 1e-6)
    }

    func testManeuverCodes() {
        XCTAssertEqual(ManeuverKind.fromProviderCode("TURN_LEFT"), .turnLeft)
        XCTAssertEqual(ManeuverKind.fromProviderCode("TURN_SLIGHT_RIGHT"), .slightRight)
        XCTAssertEqual(ManeuverKind.fromProviderCode("TURN_SHARP_LEFT"), .sharpLeft)
        XCTAssertEqual(ManeuverKind.fromProviderCode("BEAR_RIGHT"), .slightRight)
        XCTAssertEqual(ManeuverKind.fromProviderCode("KEEP_LEFT"), .keepLeft)
        XCTAssertEqual(ManeuverKind.fromProviderCode("MOTORWAY_EXIT_LEFT"), .rampLeft)
        XCTAssertEqual(ManeuverKind.fromProviderCode("RAMP_RIGHT"), .rampRight)
        XCTAssertEqual(ManeuverKind.fromProviderCode("ROUNDABOUT_CROSS"), .roundabout)
        XCTAssertEqual(ManeuverKind.fromProviderCode("MAKE_UTURN"), .uTurn)
        XCTAssertEqual(ManeuverKind.fromProviderCode("ENTER_MOTORWAY"), .merge)
        XCTAssertEqual(ManeuverKind.fromProviderCode("ARRIVE_RIGHT"), .arrive)
        XCTAssertEqual(ManeuverKind.fromProviderCode(nil), .unknown)
    }

    func testTomTomParse() throws {
        let json = """
        {"routes":[{"summary":{"lengthInMeters":12500,"travelTimeInSeconds":900,"trafficDelayInSeconds":120},
          "legs":[{"points":[{"latitude":52.5,"longitude":13.4},{"latitude":52.6,"longitude":13.5}]}],
          "guidance":{"instructions":[
            {"routeOffsetInMeters":0,"maneuver":"DEPART","message":"Losfahren","point":{"latitude":52.5,"longitude":13.4}},
            {"routeOffsetInMeters":800,"maneuver":"TURN_RIGHT","message":"Rechts abbiegen auf die B96"},
            {"routeOffsetInMeters":12500,"maneuver":"ARRIVE","message":"Sie haben Ihr Ziel erreicht"}]}}]}
        """.data(using: .utf8)!
        let leg = try TomTomRoutingProvider.parse(json)
        XCTAssertEqual(leg.points.count, 2)
        XCTAssertEqual(leg.distanceMeters, 12500)
        XCTAssertEqual(leg.durationSeconds, 900)
        XCTAssertEqual(leg.trafficDelaySeconds, 120)
        XCTAssertEqual(leg.maneuvers.map(\.kind), [.depart, .turnRight, .arrive])
        XCTAssertEqual(leg.maneuvers[1].offsetMeters, 800)
    }

    func testGoogleParse() throws {
        let json = """
        {"routes":[{"distanceMeters":3000,"duration":"420s","staticDuration":"360s",
          "polyline":{"encodedPolyline":"_p~iF~ps|U_ulLnnqC_mqNvxq`@"},
          "legs":[{"steps":[
            {"distanceMeters":1000,"startLocation":{"latLng":{"latitude":38.5,"longitude":-120.2}},
             "navigationInstruction":{"maneuver":"DEPART","instructions":"Richtung Norden"}},
            {"distanceMeters":2000,"startLocation":{"latLng":{"latitude":40.7,"longitude":-120.95}},
             "navigationInstruction":{"maneuver":"TURN_LEFT","instructions":"Links abbiegen"}}]}]}]}
        """.data(using: .utf8)!
        let leg = try GoogleRoutesProvider.parse(json)
        XCTAssertEqual(leg.durationSeconds, 420)
        XCTAssertEqual(leg.trafficDelaySeconds, 60)
        XCTAssertEqual(leg.points.count, 3)
        XCTAssertEqual(leg.maneuvers.map(\.kind), [.turnLeft, .arrive])
        XCTAssertEqual(leg.maneuvers[0].offsetMeters, 1000)
        XCTAssertEqual(leg.maneuvers[1].offsetMeters, 3000)
    }

    func testDateFormats() {
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(RoutingDates.rfc3339UTC(d), "2027-01-15T08:00:00Z")
        XCTAssertEqual(RoutingDates.seconds("1234s"), 1234)
        XCTAssertNil(RoutingDates.seconds("abc"))
    }
}
