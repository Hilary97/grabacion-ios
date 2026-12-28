import SwiftUI

@main
struct GrabacionApp: App {
    @State private var model = RecorderModel()

    var body: some Scene {
        WindowGroup {
            RecorderView(model: model)
                .preferredColorScheme(.dark)
                .tint(.stripLabel)
        }
    }
}
