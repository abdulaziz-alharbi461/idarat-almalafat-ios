import AVFoundation
import Foundation
import UIKit

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var items: [DownloadItem] = []
    @Published var bannerMessage: String?

    var backgroundCompletionHandler: (() -> Void)?

    private var activeTasks: [UUID: URLSessionDownloadTask] = [:]
    private var resumeDataStore: [UUID: Data] = [:]
    private var speedSamples: [UUID: (timestamp: TimeInterval, bytes: Int64)] = [:]
    private let persistenceURL: URL

    private lazy var backgroundSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.personal.idaratalmalafat.bgdownloads.v1")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = true
        config.waitsForConnectivity = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.persistenceURL = appSupport.appendingPathComponent("downloads_history.json")
        super.init()
        _ = backgroundSession
        loadPersistedItems()
    }

    // MARK: - Enqueue Download

    @MainActor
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

        let placeholder = DownloadItem(
            sourceURL: trimmed,
            resolvedURL: trimmed,
            title: "جاري فحص الرابط...",
            filename: "media.mp4",
            platform: forceDirect ? "المتصفح الداخلي" : settings.engineMode.arabicTitle,
            mediaType: mediaType,
            status: .preparing
        )
        items.insert(placeholder, at: 0)
        persistItems()

        let effectiveMode: DownloadEngineMode = forceDirect ? .direct : settings.engineMode

        do {
            let resolved = try await ExtractorClient.shared.resolve(
                rawURL: trimmed,
                mode: effectiveMode,
                backendBaseURL: settings.normalizedBackendURL,
                mediaType: mediaType,
                quality: quality,
                customHeaders: customHeaders
            )

            guard let index = items.firstIndex(where: { $0.id == placeholder.id }) else { return }
            items[index].resolvedURL = resolved.directURL
            items[index].serverFallbackURL = settings.useServerFallback ? resolved.serverFallbackURL : nil
            items[index].title = resolved.title
            items[index].filename = resolved.filename
            items[index].platform = resolved.platform
            items[index].thumbnailURL = resolved.thumbnailURL
            items[index].resolution = resolved.resolution
            items[index].totalBytes = resolved.expectedBytes
            items[index].httpHeaders = resolved.httpHeaders
            items[index].status = .downloading
            persistItems()

            launchDownloadTask(for: items[index])
        } catch {
            if let index = items.firstIndex(where: { $0.id == placeholder.id }) {
                items[index].status = .failed
                items[index].errorMessage = error.localizedDescription
                persistItems()
            }
            bannerMessage = error.localizedDescription
        }
    }

    @MainActor
    private func launchDownloadTask(for item: DownloadItem, overrideURL: String? = nil) {
        let targetString = overrideURL ?? item.resolvedURL
        guard let url = URL(string: targetString) else {
            markFailed(id: item.id, message: "رابط التحميل المستخرج غير صالح.")
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        if overrideURL == nil {
            for (header, value) in item.httpHeaders {
                request.setValue(value, forHTTPHeaderField: header)
            }
        }

        let task = backgroundSession.downloadTask(with: request)
        task.taskDescription = item.id.uuidString
        activeTasks[item.id] = task
        speedSamples[item.id] = (Date().timeIntervalSinceReferenceDate, 0)
        task.resume()
    }

    // MARK: - Pause / Resume / Retry / Delete

    func pauseDownload(id: UUID) {
        guard let task = activeTasks[id] else { return }
        activeTasks.removeValue(forKey: id)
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
            let task = backgroundSession.downloadTask(withResumeData: resumeData)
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
        resumeDataStore.removeValue(forKey: id)
        items.removeAll { $0.id == id }
        persistItems()
    }

    func clearCompleted() {
        items.removeAll { $0.status == .completed }
        persistItems()
    }

    private func markFailed(id: UUID, message: String) {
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
            if totalBytesExpectedToWrite > 0 {
                self.items[idx].totalBytes = totalBytesExpectedToWrite
                self.items[idx].progress = min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            }

            if let sample = self.speedSamples[itemID] {
                let elapsed = now - sample.timestamp
                if elapsed >= 0.6 {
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

        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        if statusCode >= 400 {
            Task { @MainActor [weak self] in
                self?.handleHTTPErrorOrFallback(itemID: itemID, statusCode: statusCode)
            }
            return
        }

        // Synchronously stage temporary file BEFORE URLSession cleans up `location`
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
                if !self.items[idx].didTryServerFallback,
                   let fallback = self.items[idx].serverFallbackURL {
                    self.items[idx].didTryServerFallback = true
                    self.launchDownloadTask(for: self.items[idx], overrideURL: fallback)
                } else {
                    self.markFailed(id: itemID, message: error.localizedDescription)
                }
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }

    @MainActor
    private func handleHTTPErrorOrFallback(itemID: UUID, statusCode: Int) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        if !items[idx].didTryServerFallback, let fallback = items[idx].serverFallbackURL {
            items[idx].didTryServerFallback = true
            items[idx].downloadedBytes = 0
            items[idx].progress = 0
            launchDownloadTask(for: items[idx], overrideURL: fallback)
        } else {
            markFailed(id: itemID, message: "رفض المصدر التحميل المباشر (رمز HTTP \(statusCode)).")
        }
    }

    @MainActor
    private func finalizeStagedDownload(itemID: UUID, stagedURL: URL, suggestedName: String?) async {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else {
            try? FileManager.default.removeItem(at: stagedURL)
            return
        }

        activeTasks.removeValue(forKey: itemID)
        let storage = FileStorageManager.shared
        let item = items[idx]

        let targetFolder: URL = item.mediaType.isAudioOnly
            ? storage.audioDirectory
            : (AppSettings.shared.saveToDownloadsSubfolder ? storage.downloadsDirectory : storage.rootDirectory)

        var desiredName = item.filename
        if let suggested = suggestedName,
           items[idx].didTryServerFallback,
           !suggested.isEmpty,
           suggested != "unknown" {
            desiredName = storage.sanitizeName(suggested)
        }

        let destinationURL = storage.uniqueDestinationURL(for: targetFolder.appendingPathComponent(desiredName))

        do {
            try FileManager.default.moveItem(at: stagedURL, to: destinationURL)
            var finalSavedURL = destinationURL

            // If user asked for audio-only in Direct Mode from a video source, convert locally to M4A
            let savedCategory = FileCategory.detect(for: destinationURL, isDirectory: false)
            if item.mediaType.isAudioOnly && savedCategory == .video {
                items[idx].status = .convertingAudio
                if let convertedURL = try? await MediaPlayerManager.shared.extractAudioToM4A(from: destinationURL, outputDirectory: storage.audioDirectory) {
                    try? FileManager.default.removeItem(at: destinationURL)
                    finalSavedURL = convertedURL
                }
            }

            let fileSize = (try? finalSavedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? items[idx].downloadedBytes
            items[idx].filename = finalSavedURL.lastPathComponent
            items[idx].downloadedBytes = fileSize
            items[idx].totalBytes = max(items[idx].totalBytes, fileSize)
            items[idx].progress = 1.0
            items[idx].speedBytesPerSec = 0
            items[idx].status = .completed
            items[idx].savedRelativePath = storage.relativePathFromRoot(finalSavedURL)
            persistItems()
            storage.notifyChanged()
            bannerMessage = "تم حفظ «\(finalSavedURL.lastPathComponent)» بنجاح"
        } catch {
            try? FileManager.default.removeItem(at: stagedURL)
            markFailed(id: itemID, message: "فشل حفظ الملف النهائي: \(error.localizedDescription)")
        }
    }
}
