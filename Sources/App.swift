import SwiftUI

@main
struct OpenCodeMobileApp: App {
    // The background keeper is started by `NativeChatStore` when a session becomes
    // busy; an audio session at launch would run forever for no reason.
    var body: some Scene {
        WindowGroup {
            // No `.ignoresSafeArea()` here: on the whole `TabView` it disables
            // keyboard avoidance. The background colour inside `RootView` already
            // extends under the safe area.
            RootView()
        }
    }
}
