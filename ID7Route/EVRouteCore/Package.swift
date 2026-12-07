// swift-tools-version:5.9
// Plattformunabhängiger Kern (Fahrzeugmodell, Ladeplanung, Datenquellen).
// Wird von der iOS-App eingebunden und lässt sich auch unter Linux/macOS testen:
//   swift test
import PackageDescription

let package = Package(
    name: "EVRouteCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EVRouteCore", targets: ["EVRouteCore"])
    ],
    targets: [
        .target(name: "EVRouteCore", path: "Sources/EVRouteCore"),
        .testTarget(name: "EVRouteCoreTests", dependencies: ["EVRouteCore"], path: "Tests/EVRouteCoreTests")
    ]
)
