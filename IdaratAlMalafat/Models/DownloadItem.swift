import Foundation

enum DownloadStatus: String, Codable, Equatable {
    case preparing = "preparing"
    case downloading = "downloading"
    case paused = "paused"
    case convertingAudio = "converting_audio"
    case completed = "completed"
    case failed = "failed"

    var arabicLabel: String {
        switch self {
        case .preparing: return "جاري الاستخراج..."
        case .downloading: return "جاري التحميل"
        case .paused: return "متوقف مؤقتاً"
        case .convertingAudio: return "جاري استخراج الصوت..."
        case .completed: return "اكتمل التحميل"
        case .failed: return "فشل التحميل"
        }
    }
}

struct DownloadItem: Identifiable, Codable, Equatable {
    let id: UUID
    var sourceURL: String
    var resolvedURL: String
    var serverFallbackURL: String?
    var title: String
    var filename: String
    var platform: String
    var thumbnailURL: String?
    var resolution: String
    var mediaType: RequestedMediaType
    var status: DownloadStatus
    var progress: Double
    var downloadedBytes: Int64
    var totalBytes: Int64
    var speedBytesPerSec: Double
    var errorMessage: String?
    var savedRelativePath: String?
    var createdAt: Date
    var httpHeaders: [String: String]
    var didTryServerFallback: Bool

    init(
        id: UUID = UUID(),
        sourceURL: String,
        resolvedURL: String,
        serverFallbackURL: String? = nil,
        title: String,
        filename: String,
        platform: String,
        thumbnailURL: String? = nil,
        resolution: String = "HD",
        mediaType: RequestedMediaType = .videoMP4,
        status: DownloadStatus = .preparing,
        progress: Double = 0,
        downloadedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        speedBytesPerSec: Double = 0,
        errorMessage: String? = nil,
        savedRelativePath: String? = nil,
        createdAt: Date = Date(),
        httpHeaders: [String: String] = [:],
        didTryServerFallback: Bool = false
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.resolvedURL = resolvedURL
        self.serverFallbackURL = serverFallbackURL
        self.title = title
        self.filename = filename
        self.platform = platform
        self.thumbnailURL = thumbnailURL
        self.resolution = resolution
        self.mediaType = mediaType
        self.status = status
        self.progress = progress
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.speedBytesPerSec = speedBytesPerSec
        self.errorMessage = errorMessage
        self.savedRelativePath = savedRelativePath
        self.createdAt = createdAt
        self.httpHeaders = httpHeaders
        self.didTryServerFallback = didTryServerFallback
    }

    var formattedSizeProgress: String {
        let downloaded = ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)
        if totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(downloaded) من \(total)"
        }
        return downloadedBytes > 0 ? downloaded : "غير معروف الحجم"
    }

    var formattedSpeed: String {
        guard speedBytesPerSec > 10 else { return "" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(speedBytesPerSec), countStyle: .file)
        return "\(formatted)/ث"
    }
}
