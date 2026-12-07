import SwiftUI

@main
struct ID7RouteApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
