import Foundation

enum ExtractorError: LocalizedError {
    case invalidURL
    case backendUnreachable(String)
    case directModeSocialLinkRequiresBrowserOrHybrid(String)
    case serverReturnedError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "الرابط المُدخل غير صالح. تأكد من أنه يبدأ بـ http أو https."
        case .backendUnreachable(let details):
            return "تعذر الاتصال بمحرك الاستخراج (FastAPI). تحقق من تشغيل start_server.bat أو عنوان الخادم في الإعدادات. (\(details))"
        case .directModeSocialLinkRequiresBrowserOrHybrid(let platform):
            return "أنت تستخدم الوضع المباشر، وهذا رابط صفحة \(platform) وليس ملف فيديو مباشر. افتح الرابط في تبويب «المتصفح» لالتقاط الفيديو مباشرة أو فعّل «الوضع الهجين» في الإعدادات."
        case .serverReturnedError(let message):
            return message
        }
    }
}

struct ResolvedDownloadSpec {
    let sourceURL: String
    let directURL: String
    let serverFallbackURL: String?
    let title: String
    let filename: String
    let platform: String
    let thumbnailURL: String?
    let resolution: String
    let expectedBytes: Int64
    let httpHeaders: [String: String]
}

actor ExtractorClient {
    static let shared = ExtractorClient()

    private let directFileExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "m3u8",
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus",
        "pdf", "zip", "rar", "7z", "ipa", "png", "jpg", "jpeg", "webp", "gif", "txt", "json"
    ]

    func isLikelySocialPlatformPage(_ url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        let pathExt = url.pathExtension.lowercased()
        if directFileExtensions.contains(pathExt) {
            return nil
        }
        // CDN domains (e.g., tiktokcdn, fbcdn, cdninstagram, googlevideo, twimg) are direct streams!
        let cdnHints = ["tiktokcdn", "byteoversea", "ibyteimg", "muscdn", "cdninstagram", "fbcdn.net", "googlevideo.com", "twimg.com", "akamaihd"]
        if cdnHints.contains(where: { host.contains($0) }) {
            return nil
        }
        if host.contains("tiktok.com") { return "TikTok" }
        if host.contains("instagram.com") { return "Instagram" }
        if host.contains("twitter.com") || host == "x.com" || host.hasSuffix(".x.com") || host == "t.co" { return "X (Twitter)" }
        if host.contains("youtube.com") || host.contains("youtu.be") { return "YouTube" }
        return nil
    }

    func isLikelyDirectAssetURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if directFileExtensions.contains(ext) {
            return true
        }
        let host = (url.host ?? "").lowercased()
        let cdnHints = ["tiktokcdn", "byteoversea", "cdninstagram", "fbcdn.net", "googlevideo.com", "twimg.com"]
        if cdnHints.contains(where: { host.contains($0) }) {
            return true
        }
        let query = (url.query ?? "").lowercased()
        if query.contains("mime=video") || query.contains("mime_type=video") || query.contains("mime=audio") {
            return true
        }
        return false
    }

    func resolve(
        rawURL: String,
        mode: DownloadEngineMode,
        backendBaseURL: String,
        mediaType: RequestedMediaType,
        quality: PreferredVideoQuality,
        customHeaders: [String: String] = [:]
    ) async throws -> ResolvedDownloadSpec {
        let cleaned = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ExtractorError.invalidURL
        }

        // If URL is already a direct media/file link (or captured video stream from WKWebView), handle directly!
        if mode == .direct || isLikelyDirectAssetURL(url) {
            if mode == .direct, let socialName = isLikelySocialPlatformPage(url) {
                throw ExtractorError.directModeSocialLinkRequiresBrowserOrHybrid(socialName)
            }
            return try await inspectDirectURL(url: url, mediaType: mediaType, customHeaders: customHeaders)
        }

        // Hybrid Mode -> Query personal FastAPI + yt-dlp engine
        return try await extractViaBackend(
            targetURL: cleaned,
            backendBaseURL: backendBaseURL,
            mediaType: mediaType,
            quality: quality
        )
    }

    func inspectDirectURL(
        url: URL,
        mediaType: RequestedMediaType,
        customHeaders: [String: String] = [:]
    ) async throws -> ResolvedDownloadSpec {
        var headers = customHeaders
        if headers["User-Agent"] == nil {
            headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        }

        var headRequest = URLRequest(url: url)
        headRequest.httpMethod = "HEAD"
        headRequest.timeoutInterval = 12
        for (k, v) in headers { headRequest.setValue(v, forHTTPHeaderField: k) }

        var contentLength: Int64 = 0
        var mimeType: String = ""
        var suggestedFilename: String?

        if let (_, response) = try? await URLSession.shared.data(for: headRequest),
           let http = response as? HTTPURLResponse,
           (200..<400).contains(http.statusCode) {
            contentLength = max(0, http.expectedContentLength)
            mimeType = (http.mimeType ?? "").lowercased()
            suggestedFilename = http.suggestedFilename

            // Reject HTML webpages accidentally pasted into Direct Mode
            if mimeType.contains("text/html") && !directFileExtensions.contains(url.pathExtension.lowercased()) {
                throw ExtractorError.directModeSocialLinkRequiresBrowserOrHybrid(url.host ?? "الويب")
            }
        }

        let rawBaseName: String
        if let suggested = suggestedFilename, !suggested.isEmpty, suggested != "unknown" {
            rawBaseName = (suggested as NSString).deletingPathExtension
        } else if !url.lastPathComponent.isEmpty && url.lastPathComponent != "/" {
            rawBaseName = url.deletingPathExtension().lastPathComponent
        } else {
            rawBaseName = "ملف_مباشر_\(Int(Date().timeIntervalSince1970))"
        }

        let detectedExt = inferExtension(url: url, mimeType: mimeType, suggested: suggestedFilename, mediaType: mediaType)
        let cleanTitle = sanitizeTitle(rawBaseName.removingPercentEncoding ?? rawBaseName)
        let finalFilename = "\(cleanTitle).\(detectedExt)"

        return ResolvedDownloadSpec(
            sourceURL: url.absoluteString,
            directURL: url.absoluteString,
            serverFallbackURL: nil,
            title: cleanTitle,
            filename: finalFilename,
            platform: "مباشر (Direct)",
            thumbnailURL: nil,
            resolution: mediaType.isAudioOnly ? "صوت مباشر" : detectedExt.uppercased(),
            expectedBytes: contentLength,
            httpHeaders: headers
        )
    }

    func extractViaBackend(
        targetURL: String,
        backendBaseURL: String,
        mediaType: RequestedMediaType,
        quality: PreferredVideoQuality
    ) async throws -> ResolvedDownloadSpec {
        guard !backendBaseURL.isEmpty,
              let endpoint = URL(string: "\(backendBaseURL)/api/extract") else {
            throw ExtractorError.backendUnreachable("عنوان الخادم فارغ")
        }

        let reqBody = ExtractRequestPayload(
            url: targetURL,
            media_type: mediaType.isAudioOnly ? "audio" : "video",
            audio_format: mediaType.preferredAudioExt,
            preferred_quality: quality.rawValue
        )

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(reqBody)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ExtractorError.backendUnreachable(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ExtractorError.backendUnreachable("استجابة غير معروفة")
        }

        if !(200..<300).contains(http.statusCode) {
            if let errObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = errObj["detail"] as? String {
                throw ExtractorError.serverReturnedError(detail)
            }
            throw ExtractorError.serverReturnedError("فشل الاستخراج من الخادم (رمز \(http.statusCode))")
        }

        let decoded = try JSONDecoder().decode(ExtractResponsePayload.self, from: data)
        return ResolvedDownloadSpec(
            sourceURL: targetURL,
            directURL: decoded.direct_url,
            serverFallbackURL: decoded.server_stream_url,
            title: decoded.title,
            filename: decoded.sanitized_filename,
            platform: decoded.platform,
            thumbnailURL: decoded.thumbnail,
            resolution: decoded.resolution,
            expectedBytes: decoded.filesize ?? 0,
            httpHeaders: decoded.http_headers
        )
    }

    func checkHealth(backendBaseURL: String) async throws -> BackendHealthResponse {
        guard !backendBaseURL.isEmpty,
              let url = URL(string: "\(backendBaseURL)/api/health") else {
            throw ExtractorError.backendUnreachable("عنوان الخادم غير صالح")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ExtractorError.backendUnreachable("الخادم لا يستجيب")
        }
        return try JSONDecoder().decode(BackendHealthResponse.self, from: data)
    }

    func updateYtDlp(backendBaseURL: String) async throws -> BackendUpdateResponse {
        guard !backendBaseURL.isEmpty,
              let url = URL(string: "\(backendBaseURL)/api/update-ytdlp") else {
            throw ExtractorError.backendUnreachable("عنوان الخادم غير صالح")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ExtractorError.serverReturnedError("تعذر تحديث yt-dlp على الخادم")
        }
        return try JSONDecoder().decode(BackendUpdateResponse.self, from: data)
    }

    private func inferExtension(url: URL, mimeType: String, suggested: String?, mediaType: RequestedMediaType) -> String {
        let urlExt = url.pathExtension.lowercased()
        if directFileExtensions.contains(urlExt) {
            return urlExt
        }
        if let suggested = suggested {
            let sExt = (suggested as NSString).pathExtension.lowercased()
            if directFileExtensions.contains(sExt) {
                return sExt
            }
        }
        if mimeType.contains("video/quicktime") { return "mov" }
        if mimeType.contains("video/") { return "mp4" }
        if mimeType.contains("audio/mpeg") { return "mp3" }
        if mimeType.contains("audio/") { return "m4a" }
        if mimeType.contains("application/pdf") { return "pdf" }
        if mimeType.contains("application/zip") { return "zip" }
        if mimeType.contains("image/png") { return "png" }
        if mimeType.contains("image/jpeg") { return "jpg" }
        return mediaType.isAudioOnly ? mediaType.preferredAudioExt : "mp4"
    }

    private func sanitizeTitle(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let joined = raw.components(separatedBy: forbidden).joined(separator: " ")
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "وسائط_\(Int(Date().timeIntervalSince1970))" : String(trimmed.prefix(80))
    }
}
