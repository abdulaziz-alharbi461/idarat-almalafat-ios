import Foundation
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    nonisolated static let defaultBackendURL = "http://192.168.8.30:8090"
    nonisolated static let customPhotosAlbumName = "إدارة الملفات"
    nonisolated static let cloudTunnelDiscoveryURL = "https://raw.githubusercontent.com/abdulaziz-alharbi461/idarat-almalafat-ios/tunnel-config/endpoint.json"

    @AppStorage("engine_mode") var engineModeRaw: String = DownloadEngineMode.hybrid.rawValue
    @AppStorage("backend_base_url") var backendBaseURL: String = AppSettings.defaultBackendURL
    @AppStorage("preferred_quality") var preferredQualityRaw: String = PreferredVideoQuality.best.rawValue
    @AppStorage("auto_clipboard_detect") var autoDetectClipboard: Bool = true
    @AppStorage("use_server_fallback") var useServerFallback: Bool = true
    @AppStorage("browser_home_url") var browserHomeURL: String = "https://www.tiktok.com"
    @AppStorage("save_to_downloads_subfolder") var saveToDownloadsSubfolder: Bool = true
    @AppStorage("auto_save_to_photos_album") var autoSaveToPhotosAlbum: Bool = true

    private init() {
        let legacyDefaults: Set<String> = [
            "http://192.168.1.100:8000",
            "http://192.168.8.30:8000",
            ""
        ]
        let current = backendBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if legacyDefaults.contains(current) {
            backendBaseURL = Self.defaultBackendURL
        }
        syncExternalBackendConfigIfPresent()
    }

    func syncExternalBackendConfigIfPresent() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let configFile = docs.appendingPathComponent(".backend_url.txt")
        guard FileManager.default.fileExists(atPath: configFile.path),
              let raw = try? String(contentsOf: configFile, encoding: .utf8) else {
            return
        }
        let cleaned = Self.normalizeBaseURL(raw)
        if !cleaned.isEmpty && cleaned != normalizedBackendURL {
            backendBaseURL = cleaned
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

    var candidateBackendURLs: [String] {
        syncExternalBackendConfigIfPresent()
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let syncedURL = (try? String(contentsOf: docs.appendingPathComponent(".backend_url.txt"), encoding: .utf8))
            .map { Self.normalizeBaseURL($0) } ?? ""
        let candidates = [
            syncedURL,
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
