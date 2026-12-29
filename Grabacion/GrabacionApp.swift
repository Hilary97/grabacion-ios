import SwiftUI

@main
struct GrabacionApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientation
    @State private var model = RecorderModel()

    var body: some Scene {
        WindowGroup {
            RecorderView(model: model)
                .preferredColorScheme(.dark)
                .tint(.stripLabel)
        }
    }
}
