import Foundation

enum FileCategory: String, CaseIterable {
    case folder
    case video
    case audio
    case image
    case document
    case archive
    case other

    var iconName: String {
        switch self {
        case .folder: return "folder.fill"
        case .video: return "play.rectangle.fill"
        case .audio: return "music.note"
        case .image: return "photo.fill"
        case .document: return "doc.richtext.fill"
        case .archive: return "doc.zipper"
        case .other: return "doc.fill"
        }
    }

    var arabicName: String {
        switch self {
        case .folder: return "مجلد"
        case .video: return "فيديو"
        case .audio: return "صوت"
        case .image: return "صورة"
        case .document: return "مستند"
        case .archive: return "ملف مضغوط"
        case .other: return "ملف"
        }
    }

    static func detect(for url: URL, isDirectory: Bool) -> FileCategory {
        if isDirectory { return .folder }
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "mkv", "avi", "webm":
            return .video
        case "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus":
            return .audio
        case "jpg", "jpeg", "png", "webp", "heic", "gif":
            return .image
        case "pdf", "txt", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "md":
            return .document
        case "zip", "rar", "7z", "tar", "gz", "ipa":
            return .archive
        default:
            return .other
        }
    }
}

enum FileSortOption: String, CaseIterable, Identifiable {
    case dateNewest = "date_desc"
    case dateOldest = "date_asc"
    case sizeLargest = "size_desc"
    case nameAZ = "name_asc"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateNewest: return "الأحدث أولاً"
        case .dateOldest: return "الأقدم أولاً"
        case .sizeLargest: return "الأكبر حجماً"
        case .nameAZ: return "الاسم (أ - ي)"
        }
    }
}

struct FileItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modifiedDate: Date
    let category: FileCategory
    let childCount: Int
    var isLocked: Bool

    var formattedSize: String {
        if isDirectory {
            return "\(childCount) عنصر"
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var isPlayableMedia: Bool {
        category == .video || category == .audio
    }
}
