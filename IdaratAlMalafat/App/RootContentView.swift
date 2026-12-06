import SwiftUI

enum AppTab: String, Hashable {
    case downloader
    case browser
    case files
    case settings
}

struct RootContentView: View {
    @EnvironmentObject private var security: SecurityManager
    @EnvironmentObject private var playerManager: MediaPlayerManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: AppTab = .downloader
    @State private var browserPendingURL: String?

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                SmartDownloaderView(
                    selectedTab: $selectedTab,
                    browserPendingURL: $browserPendingURL
                )
                .tabItem {
                    Label("التنزيلات", systemImage: "arrow.down.circle.fill")
                }
                .tag(AppTab.downloader)

                InAppBrowserView(
                    selectedTab: $selectedTab,
                    pendingExternalURL: $browserPendingURL
                )
                .tabItem {
                    Label("المتصفح", systemImage: "safari.fill")
                }
                .tag(AppTab.browser)

                NavigationStack {
                    FileBrowserView(isRoot: true)
                }
                .tabItem {
                    Label("ملفاتي", systemImage: "folder.fill")
                }
                .tag(AppTab.files)

                SettingsView()
                    .tabItem {
                        Label("الإعدادات", systemImage: "gearshape.fill")
                    }
                    .tag(AppTab.settings)
            }
            .tint(CrimsonTheme.crimsonGlow)
            .safeAreaInset(edge: .bottom) {
                if playerManager.currentFileURL != nil && !playerManager.isPresentingFullPlayer {
                    MiniPlayerBar()
                        .padding(.bottom, 54)
                }
            }
            .sheet(isPresented: $playerManager.isPresentingFullPlayer) {
                MediaPlayerSheet()
            }

            // قفل التطبيق الكامل عند تفعيله
            if !security.isAppUnlocked {
                PasscodeLockView(mode: .unlockApp)
                    .transition(.opacity)
                    .zIndex(50)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                security.lockAppIfNeeded()
            }
        }
    }
}
