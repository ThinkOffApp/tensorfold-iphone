import SwiftUI

@main
struct TensorFoldApp: App {
    // Only for the background model download: the system hands finished transfers to the app delegate.
    @UIApplicationDelegateAdaptor(TensorFoldAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
