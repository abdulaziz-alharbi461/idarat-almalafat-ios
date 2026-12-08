import AVFoundation
import Foundation
import OSLog
import UIKit

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var items: [DownloadItem] = []
    @Published var bannerMessage: String?

    var backgroundCompletionHandler: (() -> Void)?

    private let logger = Logger(subsystem: "com.personal.idaratalmalafat", category: "Downloader")
    private var activeTasks: [UUID: URLSessionDownloadTask] = [:]
    private var bgTaskIdentifiers: [UUID: UIBackgroundTaskIdentifier] = [:]
    private var resumeDataStore: [UUID: Data] = [:]
    private var speedSamples: [UUID: (timestamp: TimeInterval, bytes: Int64)] = [:]
    private let persistenceURL: URL

    private lazy var downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 1200
        config.allowsCellularAccess = true
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.persistenceURL = appSupport.appendingPathComponent("downloads_history.json")
        super.init()
        _ = downloadSession
        loadPersistedItems()
    }

    // MARK: - Automation & Shortcut Trigger

    func checkPendingAutomationDownload(settings: AppSettings) {
        settings.syncExternalBackendConfigIfPresent()
        let triggerFile = FileStorageManager.shared.rootDirectory.appendingPathComponent(".autostart_download.txt")
        guard FileManager.default.fileExists(atPath: triggerFile.path),
              let content = try? String(contentsOf: triggerFile, encoding: .utf8) else {
            return
        }
        try? FileManager.default.removeItem(at: triggerFile)
        let urls = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !urls.isEmpty else { return }
        Task {
            for target in urls {
                logger.info("[IDARAT-DL] Autostart trigger detected for URL: \(target, privacy: .public)")
                await startSmartDownload(
                    rawURL: target,
                    mediaType: .videoMP4,
                    quality: settings.preferredQuality,
                    settings: settings
                )
            }
        }
    }

    // MARK: - Enqueue Download (Single & Multi-Item Carousels)

    func startSmartDownload(
        rawURL: String,
        mediaType: RequestedMediaType,
        quality: PreferredVideoQuality,
        settings: AppSettings,
        customHeaders: [String: String] = [:],
        forceDirect: Bool = false
    ) async {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            bannerMessage = "يرجى إدخال رابط أولاً أو لصقه من الحافظة."
            return
        }

        logger.info("[IDARAT-DL] Starting universal download for: \(trimmed, privacy: .public)")

        let placeholder = DownloadItem(
            sourceURL: trimmed,
            resolvedURL: trimmed,
            title: "جاري فحص الرابط...",
            filename: "media.mp4",
            platform: forceDirect ? "المتصفح الداخلي" : settings.engineMode.arabicTitle,
            mediaType: mediaType,
            detectedKind: mediaType.isAudioOnly ? .audio : .video,
            status: .preparing
        )
        items.insert(placeholder, at: 0)
        persistItems()

        let effectiveMode: DownloadEngineMode = forceDirect ? .direct : settings.engineMode

        do {
            let resolvedSpecs = try await ExtractorClient.shared.resolveAll(
                rawURL: trimmed,
                mode: effectiveMode,
                backendBaseURL: settings.normalizedBackendURL,
                candidateBackends: settings.candidateBackendURLs,
                mediaType: mediaType,
                quality: quality,
                customHeaders: customHeaders
            )

            guard let firstSpec = resolvedSpecs.first else {
                markFailed(id: placeholder.id, message: "لم يتم العثور على ملفات قابلة للتحميل.")
                return
            }

            if let resolvedURLObj = URL(string: firstSpec.directURL),
               let host = resolvedURLObj.host,
               let scheme = resolvedURLObj.scheme {
                if host.hasSuffix(".trycloudflare.com") {
                    let discoveredTunnel = "\(scheme)://\(host)"
                    if settings.normalizedBackendURL != discoveredTunnel {
                        settings.backendBaseURL = discoveredTunnel
                    }
                } else if let port = resolvedURLObj.port, (host == "192.168.8.30" || host == "172.20.10.11") {
                    let discoveredBase = "\(scheme)://\(host):\(port)"
                    if settings.normalizedBackendURL != discoveredBase {
                        settings.backendBaseURL = discoveredBase
                    }
                }
            }

            // Update placeholder with the first resolved item
            if let index = items.firstIndex(where: { $0.id == placeholder.id }) {
                applySpec(firstSpec, to: &items[index], settings: settings)
                launchDownloadTask(for: items[index])
            }

            // If this post is a multi-item Carousel (e.g. Instagram / X / TikTok slideshow), enqueue all remaining items!
            if resolvedSpecs.count > 1 {
                for extraSpec in resolvedSpecs.dropFirst().reversed() {
                    var extraItem = DownloadItem(
                        sourceURL: trimmed,
                        resolvedURL: extraSpec.directURL,
                        title: extraSpec.title,
                        filename: extraSpec.filename,
                        platform: extraSpec.platform,
                        mediaType: mediaType,
                        detectedKind: extraSpec.detectedKind,
                        status: .downloading
                    )
                    applySpec(extraSpec, to: &extraItem, settings: settings)
                    items.insert(extraItem, at: 0)
                    launchDownloadTask(for: extraItem)
                }
            }
            persistItems()
        } catch {
            logger.error("[IDARAT-DL] Resolve failed: \(error.localizedDescription, privacy: .public)")
            if let index = items.firstIndex(where: { $0.id == placeholder.id }) {
                items[index].status = .failed
                items[index].errorMessage = error.localizedDescription
                persistItems()
            }
            bannerMessage = error.localizedDescription
        }
    }

    private func applySpec(_ spec: ResolvedDownloadSpec, to item: inout DownloadItem, settings: AppSettings) {
        item.resolvedURL = spec.directURL
        item.serverFallbackURL = settings.useServerFallback ? spec.serverFallbackURL : nil
        item.title = spec.title
        item.filename = spec.filename
        item.platform = spec.platform
        item.detectedKind = spec.detectedKind
        item.thumbnailURL = spec.thumbnailURL
        item.resolution = spec.resolution
        item.totalBytes = spec.expectedBytes
        item.httpHeaders = spec.httpHeaders
        item.status = .downloading
    }

    private func launchDownloadTask(for item: DownloadItem, overrideURL: String? = nil) {
        let targetString = overrideURL ?? item.resolvedURL
        guard let url = URL(string: targetString) else {
            markFailed(id: item.id, message: "رابط التحميل المستخرج غير صالح.")
            return
        }

        beginOSBackgroundKeepAlive(for: item.id)

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if overrideURL == nil {
            for (header, value) in item.httpHeaders {
                request.setValue(value, forHTTPHeaderField: header)
            }
        }

        let task = downloadSession.downloadTask(with: request)
        task.taskDescription = item.id.uuidString
        activeTasks[item.id] = task
        speedSamples[item.id] = (Date().timeIntervalSinceReferenceDate, 0)
        logger.info("[IDARAT-DL] Launched URLSessionDownloadTask id=\(item.id.uuidString, privacy: .public) kind=\(item.detectedKind.rawValue, privacy: .public)")
        task.resume()
    }

    private func beginOSBackgroundKeepAlive(for id: UUID) {
        endOSBackgroundKeepAlive(for: id)
        let bgID = UIApplication.shared.beginBackgroundTask(withName: "IdaratDownload-\(id.uuidString)") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endOSBackgroundKeepAlive(for: id)
            }
        }
        if bgID != .invalid {
            bgTaskIdentifiers[id] = bgID
        }
    }

    private func endOSBackgroundKeepAlive(for id: UUID) {
        if let bgID = bgTaskIdentifiers.removeValue(forKey: id), bgID != .invalid {
            UIApplication.shared.endBackgroundTask(bgID)
        }
    }

    // MARK: - Pause / Resume / Retry / Delete

    func pauseDownload(id: UUID) {
        guard let task = activeTasks.removeValue(forKey: id) else { return }
        endOSBackgroundKeepAlive(for: id)
        task.cancel { [weak self] resumeData in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let data = resumeData {
                    self.resumeDataStore[id] = data
                }
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].status = .paused
                    self.items[idx].speedBytesPerSec = 0
                    self.persistItems()
                }
            }
        }
    }

    func resumeDownload(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .downloading
        items[idx].errorMessage = nil
        persistItems()

        if let resumeData = resumeDataStore.removeValue(forKey: id) {
            beginOSBackgroundKeepAlive(for: id)
            let task = downloadSession.downloadTask(withResumeData: resumeData)
            task.taskDescription = id.uuidString
            activeTasks[id] = task
            speedSamples[id] = (Date().timeIntervalSinceReferenceDate, items[idx].downloadedBytes)
            task.resume()
        } else {
            launchDownloadTask(for: items[idx])
        }
    }

    func retryDownload(id: UUID, settings: AppSettings) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let old = items.remove(at: idx)
        persistItems()
        Task {
            await startSmartDownload(
                rawURL: old.sourceURL,
                mediaType: old.mediaType,
                quality: settings.preferredQuality,
                settings: settings,
                customHeaders: old.httpHeaders
            )
        }
    }

    func removeDownloadEntry(id: UUID) {
        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel()
        }
        endOSBackgroundKeepAlive(for: id)
        resumeDataStore.removeValue(forKey: id)
        items.removeAll { $0.id == id }
        persistItems()
    }

    func clearCompleted() {
        items.removeAll { $0.status == .completed }
        persistItems()
    }

    private func markFailed(id: UUID, message: String) {
        endOSBackgroundKeepAlive(for: id)
        logger.error("[IDARAT-DL] Download failed id=\(id.uuidString, privacy: .public): \(message, privacy: .public)")
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].status = .failed
            items[idx].speedBytesPerSec = 0
            items[idx].errorMessage = message
            persistItems()
        }
    }

    // MARK: - Persistence

    private func loadPersistedItems() {
        guard let data = try? Data(contentsOf: persistenceURL),
              let decoded = try? JSONDecoder().decode([DownloadItem].self, from: data) else {
            return
        }
        self.items = decoded.map { item in
            var copy = item
            if copy.status == .downloading || copy.status == .preparing {
                copy.status = .paused
                copy.speedBytesPerSec = 0
            }
            return copy
        }
    }

    private func persistItems() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let desc = downloadTask.taskDescription, let itemID = UUID(uuidString: desc) else { return }
        let now = Date().timeIntervalSinceReferenceDate

        Task { @MainActor [weak self] in
            guard let self, let idx = self.items.firstIndex(where: { $0.id == itemID }) else { return }
            self.items[idx].downloadedBytes = totalBytesWritten

            let knownTotal = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : self.items[idx].totalBytes
            if knownTotal > 0 {
                self.items[idx].totalBytes = knownTotal
                self.items[idx].progress = min(0.99, Double(totalBytesWritten) / Double(knownTotal))
            }

            if let sample = self.speedSamples[itemID] {
                let elapsed = now - sample.timestamp
                if elapsed >= 0.4 {
                    let deltaBytes = max(0, totalBytesWritten - sample.bytes)
                    self.items[idx].speedBytesPerSec = Double(deltaBytes) / elapsed
                    self.speedSamples[itemID] = (now, totalBytesWritten)
                }
            } else {
                self.speedSamples[itemID] = (now, totalBytesWritten)
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let desc = downloadTask.taskDescription, let itemID = UUID(uuidString: desc) else { return }

        let httpResp = downloadTask.response as? HTTPURLResponse
        let statusCode = httpResp?.statusCode ?? 200
        let mimeType = (httpResp?.mimeType ?? "").lowercased()

        if statusCode >= 400 {
            Task { @MainActor [weak self] in
                self?.handleHTTPErrorOrFallback(itemID: itemID, statusCode: statusCode)
            }
            return
        }

        let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("idarat_staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let stagedURL = stagingDir.appendingPathComponent(UUID().uuidString + ".tmp")

        do {
            if FileManager.default.fileExists(atPath: stagedURL.path) {
                try FileManager.default.removeItem(at: stagedURL)
            }
            try FileManager.default.moveItem(at: location, to: stagedURL)
        } catch {
            Task { @MainActor [weak self] in
                self?.markFailed(id: itemID, message: "تعذر نقل الملف المحمّل: \(error.localizedDescription)")
            }
            return
        }

        let responseSuggestedName = downloadTask.response?.suggestedFilename

        Task { @MainActor [weak self] in
            await self?.finalizeStagedDownload(
                itemID: itemID,
                stagedURL: stagedURL,
                mimeType: mimeType,
                suggestedName: responseSuggestedName
            )
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError?,
              let desc = task.taskDescription,
              let itemID = UUID(uuidString: desc) else { return }
        if error.code == NSURLErrorCancelled {
            if let resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                Task { @MainActor [weak self] in
                    self?.resumeDataStore[itemID] = resumeData
                }
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            if let idx = self.items.firstIndex(where: { $0.id == itemID }),
               self.items[idx].status != .completed {
                await self.attemptFallbackOrFail(itemID: itemID, reason: error.localizedDescription)
            }
        }
    }

    private func handleHTTPErrorOrFallback(itemID: UUID, statusCode: Int) {
        Task {
            await attemptFallbackOrFail(itemID: itemID, reason: "رفض المصدر التحميل المباشر (رمز HTTP \(statusCode)).")
        }
    }

    private func attemptFallbackOrFail(itemID: UUID, reason: String) async {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        if !items[idx].didTryServerFallback,
           let fallback = items[idx].serverFallbackURL,
           fallback != items[idx].resolvedURL {
            logger.warning("[IDARAT-DL] Primary download failed (\(reason, privacy: .public)); retrying via serverFallbackURL")
            items[idx].didTryServerFallback = true
            items[idx].downloadedBytes = 0
            items[idx].progress = 0
            launchDownloadTask(for: items[idx], overrideURL: fallback)
            return
        }

        if items[idx].platform == "TikTok",
           !items[idx].resolvedURL.contains("tikwm"),
           let onDeviceSpecs = try? await ExtractorClient.shared.extractTikTokOnDevice(
               targetURL: items[idx].sourceURL,
               mediaType: items[idx].mediaType
           ),
           let onDevice = onDeviceSpecs.first {
            logger.info("[IDARAT-DL] Retrying TikTok via on-device direct stream")
            items[idx].didTryServerFallback = true
            items[idx].resolvedURL = onDevice.directURL
            items[idx].httpHeaders = onDevice.httpHeaders
            items[idx].downloadedBytes = 0
            items[idx].progress = 0
            launchDownloadTask(for: items[idx])
            return
        }

        markFailed(id: itemID, message: reason)
    }

    private func finalizeStagedDownload(
        itemID: UUID,
        stagedURL: URL,
        mimeType: String,
        suggestedName: String?
    ) async {
        defer { endOSBackgroundKeepAlive(for: itemID) }

        guard let idx = items.firstIndex(where: { $0.id == itemID }) else {
            try? FileManager.default.removeItem(at: stagedURL)
            return
        }

        activeTasks.removeValue(forKey: itemID)

        let stagedSize = (try? stagedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if stagedSize == 0 {
            try? FileManager.default.removeItem(at: stagedURL)
            await attemptFallbackOrFail(itemID: itemID, reason: "الملف المستلم فارغ (0 بايت).")
            return
        }

        if let handle = try? FileHandle(forReadingFrom: stagedURL) {
            let headData = (try? handle.read(upToCount: 160)) ?? Data()
            try? handle.close()
            let prefixStr = String(decoding: headData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let expectedExt = (items[idx].filename as NSString).pathExtension.lowercased()
            if expectedExt != "html" && (mimeType.contains("text/html") || prefixStr.hasPrefix("<!doctype html") || prefixStr.hasPrefix("<html")) {
                try? FileManager.default.removeItem(at: stagedURL)
                await attemptFallbackOrFail(itemID: itemID, reason: "أعاد المصدر صفحة HTML بدلاً من الملف المطلوب.")
                return
            }
        }

        let storage = FileStorageManager.shared
        let settings = AppSettings.shared
        let item = items[idx]

        var desiredName = item.filename
        if let suggested = suggestedName,
           items[idx].didTryServerFallback,
           !suggested.isEmpty,
           suggested != "unknown",
           !suggested.lowercased().hasSuffix(".html") {
            desiredName = storage.sanitizeName(suggested)
        }

        // Refine detected kind from final file extension + HTTP Content-Type
        let finalExt = (desiredName as NSString).pathExtension.lowercased()
        let effectiveKind: DetectedMediaKind
        if item.mediaType.isAudioOnly {
            effectiveKind = .audio
        } else if !finalExt.isEmpty {
            effectiveKind = ExtractorClient.shared.classifyMediaKind(ext: finalExt, mimeType: mimeType)
        } else {
            effectiveKind = item.detectedKind
        }

        // Route into categorized folder:
        // - Audio (MP3/M4A) -> الصوتيات
        // - Documents/Archives (PDF/ZIP/...) -> المستندات
        // - Video & Images -> التنزيلات (+ auto-save to «إدارة الملفات» album in iOS Photos!)
        let targetFolder = storage.targetFolder(
            for: effectiveKind,
            fileURLHint: desiredName,
            useSubfolders: settings.saveToDownloadsSubfolder
        )

        let destinationURL = storage.uniqueDestinationURL(for: targetFolder.appendingPathComponent(desiredName))

        do {
            try FileManager.default.moveItem(at: stagedURL, to: destinationURL)
            var finalSavedURL = destinationURL

            let savedCategory = FileCategory.detect(for: destinationURL, isDirectory: false)
            if item.mediaType.isAudioOnly && savedCategory == .video {
                items[idx].status = .convertingAudio
                if let convertedURL = try? await MediaPlayerManager.shared.extractAudioToM4A(from: destinationURL, outputDirectory: storage.audioDirectory) {
                    try? FileManager.default.removeItem(at: destinationURL)
                    finalSavedURL = convertedURL
                }
            }

            let finalCategory = FileCategory.detect(for: finalSavedURL, isDirectory: false)
            var didSaveToPhotos = false

            // Automatic save into custom Photos album «إدارة الملفات» for Videos and Images!
            if settings.autoSaveToPhotosAlbum && (finalCategory == .video || finalCategory == .image) {
                do {
                    try await storage.saveMediaToPhotosLibrary(
                        fileURL: finalSavedURL,
                        albumTitle: AppSettings.customPhotosAlbumName
                    )
                    didSaveToPhotos = true
                } catch {
                    logger.warning("[IDARAT-DL] Auto-save to Photos album skipped/failed: \(error.localizedDescription, privacy: .public)")
                }
            }

            let fileSize = (try? finalSavedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? stagedSize
            guard let finalIdx = items.firstIndex(where: { $0.id == itemID }) else { return }
            items[finalIdx].filename = finalSavedURL.lastPathComponent
            items[finalIdx].detectedKind = effectiveKind
            items[finalIdx].downloadedBytes = fileSize
            items[finalIdx].totalBytes = max(items[finalIdx].totalBytes, fileSize)
            items[finalIdx].progress = 1.0
            items[finalIdx].speedBytesPerSec = 0
            items[finalIdx].status = .completed
            items[finalIdx].savedRelativePath = storage.relativePathFromRoot(finalSavedURL)
            items[finalIdx].savedToPhotosAlbum = didSaveToPhotos
            persistItems()
            storage.notifyChanged()

            if didSaveToPhotos {
                bannerMessage = "تم الحفظ تلقائياً في ألبوم «\(AppSettings.customPhotosAlbumName)» بالصور"
            } else {
                bannerMessage = "تم حفظ «\(finalSavedURL.lastPathComponent)» في \(targetFolder.lastPathComponent)"
            }
            logger.info("[IDARAT-DL] Completed saved=\(finalSavedURL.lastPathComponent, privacy: .public) bytes=\(fileSize) photosAlbum=\(didSaveToPhotos)")
        } catch {
            try? FileManager.default.removeItem(at: stagedURL)
            markFailed(id: itemID, message: "فشل حفظ الملف النهائي: \(error.localizedDescription)")
        }
    }
}
