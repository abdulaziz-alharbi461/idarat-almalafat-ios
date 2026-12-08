import SwiftUI

enum AppTab: String, Hashable {
    case downloader
    case browser
    case files
    case settings
}

struct RootContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var security: SecurityManager
    @EnvironmentObject private var downloadManager: DownloadManager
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
        .onAppear {
            downloadManager.checkPendingAutomationDownload(settings: settings)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                security.lockAppIfNeeded()
            } else if newPhase == .active {
                downloadManager.checkPendingAutomationDownload(settings: settings)
            }
        }
        .onOpenURL { incomingURL in
            guard incomingURL.scheme?.lowercased() == "idaratalmalafat" else { return }
            if let comps = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false) {
                if let newBackend = comps.queryItems?.first(where: { $0.name == "backend" })?.value,
                   !newBackend.isEmpty {
                    settings.backendBaseURL = AppSettings.normalizeBaseURL(newBackend)
                }
                if let target = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                   !target.isEmpty {
                    selectedTab = .downloader
                    Task {
                        await downloadManager.startSmartDownload(
                            rawURL: target,
                            mediaType: .videoMP4,
                            quality: settings.preferredQuality,
                            settings: settings
                        )
                    }
                }
            }
        }
    }
}
