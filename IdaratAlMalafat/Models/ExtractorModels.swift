import Foundation

enum DownloadEngineMode: String, CaseIterable, Codable, Identifiable {
    case hybrid = "hybrid"
    case direct = "direct"

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .hybrid:
            return "الوضع الهجين (FastAPI + yt-dlp)"
        case .direct:
            return "الوضع المباشر (داخل iOS)"
        }
    }

    var arabicSubtitle: String {
        switch self {
        case .hybrid:
            return "يتصل بخادمك الشخصي لاستخراج مقاطع TikTok و Instagram و X و YouTube بدون علامة مائية وبأعلى دقة."
        case .direct:
            return "يحمل روابط الفيديو والملفات المباشرة (MP4, MOV, MP3, M4A, PDF, ZIP) ومقاطع المتصفح الداخلي دون الحاجة لخادم."
        }
    }
}

enum RequestedMediaType: String, CaseIterable, Codable, Identifiable {
    case videoMP4 = "video_mp4"
    case audioM4A = "audio_m4a"
    case audioMP3 = "audio_mp3"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videoMP4: return "فيديو (MP4)"
        case .audioM4A: return "صوت (M4A)"
        case .audioMP3: return "صوت (MP3)"
        }
    }

    var iconName: String {
        switch self {
        case .videoMP4: return "film.fill"
        case .audioM4A, .audioMP3: return "waveform"
        }
    }

    var isAudioOnly: Bool {
        self != .videoMP4
    }

    var preferredAudioExt: String {
        self == .audioMP3 ? "mp3" : "m4a"
    }
}

enum PreferredVideoQuality: String, CaseIterable, Codable, Identifiable {
    case best = "best"
    case q1080 = "1080"
    case q720 = "720"
    case q480 = "480"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .best: return "أعلى جودة متاحة"
        case .q1080: return "1080p Full HD"
        case .q720: return "720p HD"
        case .q480: return "480p متوسطة"
        }
    }
}

struct ExtractRequestPayload: Codable {
    let url: String
    let media_type: String
    let audio_format: String
    let preferred_quality: String
}

struct ExtractedFormatOption: Codable, Identifiable, Equatable {
    var id: String { format_id + "_" + resolution }
    let format_id: String
    let ext: String
    let resolution: String
    let filesize: Int64?
    let vcodec: String?
    let acodec: String?
    let watermark_free: Bool
    let is_audio_only: Bool
    let direct_url: String?
}

struct ExtractResponsePayload: Codable, Equatable {
    let success: Bool
    let title: String
    let sanitized_filename: String
    let uploader: String?
    let platform: String
    let duration: Double?
    let thumbnail: String?
    let resolution: String
    let ext: String
    let filesize: Int64?
    let watermark_free: Bool
    let direct_url: String
    let server_stream_url: String
    let http_headers: [String: String]
    let formats: [ExtractedFormatOption]
}

struct BackendHealthResponse: Codable {
    let status: String
    let service: String
    let yt_dlp_version: String
    let python_version: String
    let ffmpeg_installed: Bool
}

struct BackendUpdateResponse: Codable {
    let success: Bool
    let old_version: String
    let new_version: String
    let updated: Bool
    let message: String
}
