import SwiftUI
import UIKit

/// A UIKit background task that can safely be ended from any thread.
@MainActor
private final class BackgroundSaveTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        guard id == .invalid else { return }
        id = UIApplication.shared.beginBackgroundTask(withName: "ocm.session.save") { [weak self] in
            Task { @MainActor [weak self] in self?.end() }
        }
    }

    func end() {
        let current = id
        id = .invalid
        guard current != .invalid else { return }
        UIApplication.shared.endBackgroundTask(current)
    }
}

struct RootView: View {
    /// Where a link or a handed-over file leads: always the chat.
    private enum RootTab: Hashable { case chat, files, terminal, settings }

    @StateObject private var chat = NativeChatStore()
    /// The only account model: `ZenClient.onAuthEvent` has a single slot, so a second
    /// instance (a sheet) would steal the callback and leave Settings with a dead one.
    @StateObject private var account = NativeAccountModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: RootTab = .chat

    var body: some View {
        ZStack {
            OCTheme.bg.ignoresSafeArea()

            TabView(selection: $tab) {
                NativeChatView()
                    .environmentObject(chat)
                    .environmentObject(account)
                    .tabItem { Label("Чат", systemImage: "bubble.left.and.bubble.right") }
                    .tag(RootTab.chat)

                NativeFilesView()
                    .tabItem { Label("Файлы", systemImage: "folder") }
                    .tag(RootTab.files)

                NativeTerminalView()
                    .tabItem { Label("Терминал", systemImage: "terminal") }
                    .tag(RootTab.terminal)

                NativeSettingsView()
                    .environmentObject(chat)
                    .environmentObject(account)
                    .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }
                    .tag(RootTab.settings)
            }
            .tint(OCTheme.accent)
            .onOpenURL { url in
                tab = .chat
                chat.open(url)
            }
        }
        .preferredColorScheme(.dark)
        .task { await chat.bootstrap() }
        .onChange(of: scenePhase) { _, phase in
            // iOS grants only a few seconds: flush the session store right away.
            if phase == .background { persist() }
        }
    }

    @MainActor
    private func persist() {
        let task = BackgroundSaveTask()
        task.begin()
        DispatchQueue.global(qos: .userInitiated).async {
            AgentStore.shared.saveNow()
            Task { @MainActor in task.end() }
        }
    }
}
