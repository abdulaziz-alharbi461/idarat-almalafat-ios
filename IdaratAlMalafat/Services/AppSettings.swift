import Foundation
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("engine_mode") var engineModeRaw: String = DownloadEngineMode.hybrid.rawValue
    @AppStorage("backend_base_url") var backendBaseURL: String = "http://192.168.1.100:8000"
    @AppStorage("preferred_quality") var preferredQualityRaw: String = PreferredVideoQuality.best.rawValue
    @AppStorage("auto_clipboard_detect") var autoDetectClipboard: Bool = true
    @AppStorage("use_server_fallback") var useServerFallback: Bool = true
    @AppStorage("browser_home_url") var browserHomeURL: String = "https://www.tiktok.com"
    @AppStorage("save_to_downloads_subfolder") var saveToDownloadsSubfolder: Bool = true

    var engineMode: DownloadEngineMode {
        get { DownloadEngineMode(rawValue: engineModeRaw) ?? .hybrid }
        set {
            engineModeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var preferredQuality: PreferredVideoQuality {
        get { PreferredVideoQuality(rawValue: preferredQualityRaw) ?? .best }
        set {
            preferredQualityRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var normalizedBackendURL: String {
        var trimmed = backendBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.isEmpty && !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        return trimmed
    }
}
