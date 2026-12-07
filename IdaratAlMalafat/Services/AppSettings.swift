import Foundation
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    nonisolated static let defaultBackendURL = "http://192.168.8.30:8090"

    @AppStorage("engine_mode") var engineModeRaw: String = DownloadEngineMode.hybrid.rawValue
    @AppStorage("backend_base_url") var backendBaseURL: String = AppSettings.defaultBackendURL
    @AppStorage("preferred_quality") var preferredQualityRaw: String = PreferredVideoQuality.best.rawValue
    @AppStorage("auto_clipboard_detect") var autoDetectClipboard: Bool = true
    @AppStorage("use_server_fallback") var useServerFallback: Bool = true
    @AppStorage("browser_home_url") var browserHomeURL: String = "https://www.tiktok.com"
    @AppStorage("save_to_downloads_subfolder") var saveToDownloadsSubfolder: Bool = true

    private init() {
        // Migrate old legacy default subnet/port to the active LAN FastAPI port 8090
        let legacyDefaults: Set<String> = [
            "http://192.168.1.100:8000",
            "http://192.168.8.30:8000",
            ""
        ]
        let current = backendBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if legacyDefaults.contains(current) {
            backendBaseURL = Self.defaultBackendURL
        }
    }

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
        Self.normalizeBaseURL(backendBaseURL)
    }

    /// Ordered candidate FastAPI endpoints (user URL, LAN Wi-Fi IP, and iOS USB Hotspot IP)
    var candidateBackendURLs: [String] {
        let candidates = [
            normalizedBackendURL,
            "http://192.168.8.30:8090",
            "http://172.20.10.11:8090",
            "http://192.168.8.30:8000",
            "http://172.20.10.11:8000"
        ]
        var seen = Set<String>()
        var unique: [String] = []
        for item in candidates where !item.isEmpty {
            let norm = Self.normalizeBaseURL(item)
            if !norm.isEmpty && !seen.contains(norm) {
                seen.insert(norm)
                unique.append(norm)
            }
        }
        return unique
    }

    nonisolated static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.isEmpty && !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        return trimmed
    }
}
