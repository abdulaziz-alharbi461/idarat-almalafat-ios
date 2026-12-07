import Foundation
import OSLog

enum ExtractorError: LocalizedError {
    case invalidURL
    case backendUnreachable(String)
    case directModeSocialLinkRequiresBrowserOrHybrid(String)
    case htmlPageNotMediaFile(String)
    case serverReturnedError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "الرابط المُدخل غير صالح. تأكد من أنه يحتوي على رابط يبدأ بـ http أو https."
        case .backendUnreachable(let details):
            return "تعذر الاتصال بمحرك الاستخراج المحلي (FastAPI:8090). تأكد من تشغيل الخادم على الكمبيوتر أو اتصال الشبكة. (\(details))"
        case .directModeSocialLinkRequiresBrowserOrHybrid(let platform):
            return "هذا رابط صفحة \(platform) وليس ملف فيديو مباشر. فعّل «الوضع الهجين» في الإعدادات أو افتح المقطع في تبويب «المتصفح»."
        case .htmlPageNotMediaFile(let host):
            return "الرابط من (\(host)) أعاد صفحة ويب HTML وليس ملف فيديو أو صوت صالحاً للتحميل."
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

private struct TikWMResponse: Decodable {
    struct TikWMData: Decodable {
        let id: String?
        let title: String?
        let cover: String?
        let origin_cover: String?
        let play: String?
        let hdplay: String?
        let music: String?
        let size: Int64?
        let hd_size: Int64?
        let music_info: MusicInfo?

        struct MusicInfo: Decodable {
            let play: String?
            let title: String?
        }
    }

    let code: Int
    let msg: String?
    let data: TikWMData?
}

actor ExtractorClient {
    static let shared = ExtractorClient()

    private let logger = Logger(subsystem: "com.personal.idaratalmalafat", category: "Extractor")

    private let directFileExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "m3u8",
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus",
        "pdf", "zip", "rar", "7z", "ipa", "png", "jpg", "jpeg", "webp", "gif", "txt", "json"
    ]

    /// Extracts the first clean HTTP/HTTPS URL even if the user pasted surrounding share caption text.
    nonisolated func extractFirstHTTPURL(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = URL(string: trimmed),
           let scheme = direct.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           direct.host != nil {
            return direct
        }

        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            for match in detector.matches(in: trimmed, options: [], range: range) {
                if let url = match.url,
                   let scheme = url.scheme?.lowercased(),
                   (scheme == "http" || scheme == "https") {
                    return url
                }
            }
        }
        return nil
    }

    func isLikelySocialPlatformPage(_ url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        let pathExt = url.pathExtension.lowercased()
        if directFileExtensions.contains(pathExt) {
            return nil
        }
        let cdnHints = [
            "tiktokcdn", "byteoversea", "ibyteimg", "muscdn", "tikwm.com",
            "cdninstagram", "fbcdn.net", "googlevideo.com", "twimg.com", "akamaihd"
        ]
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
        candidateBackends: [String] = [],
        mediaType: RequestedMediaType,
        quality: PreferredVideoQuality,
        customHeaders: [String: String] = [:]
    ) async throws -> ResolvedDownloadSpec {
        guard let url = extractFirstHTTPURL(from: rawURL) else {
            logger.error("[IDARAT-EXT] Invalid URL input: \(rawURL, privacy: .public)")
            throw ExtractorError.invalidURL
        }
        let cleanURLString = url.absoluteString
        let socialPlatform = isLikelySocialPlatformPage(url)
        logger.info("[IDARAT-EXT] Resolving URL=\(cleanURLString, privacy: .public) mode=\(mode.rawValue, privacy: .public) platform=\(socialPlatform ?? "direct", privacy: .public)")

        // 1. Direct media asset URL -> inspect directly without backend overhead
        if isLikelyDirectAssetURL(url) {
            return try await inspectDirectURL(url: url, mediaType: mediaType, customHeaders: customHeaders)
        }

        // 2. Direct Mode -> support native on-device TikTok extraction, or direct non-HTML files
        if mode == .direct {
            if socialPlatform == "TikTok" {
                logger.info("[IDARAT-EXT] Direct mode TikTok link detected -> using on-device TikTok extractor")
                return try await extractTikTokOnDevice(targetURL: cleanURLString, mediaType: mediaType)
            }
            if let socialName = socialPlatform {
                throw ExtractorError.directModeSocialLinkRequiresBrowserOrHybrid(socialName)
            }
            return try await inspectDirectURL(url: url, mediaType: mediaType, customHeaders: customHeaders)
        }

        // 3. Hybrid Mode -> Probe candidate FastAPI endpoints quickly (~2.8s) to avoid 45s dead-IP freeze
        let allCandidates = candidateBackends.isEmpty ? [backendBaseURL] : candidateBackends
        if let activeBackend = await findReachableBackend(candidates: allCandidates) {
            logger.info("[IDARAT-EXT] Found reachable FastAPI backend at \(activeBackend, privacy: .public)")
            do {
                return try await extractViaBackend(
                    targetURL: cleanURLString,
                    backendBaseURL: activeBackend,
                    mediaType: mediaType,
                    quality: quality
                )
            } catch {
                logger.warning("[IDARAT-EXT] Backend extract failed (\(error.localizedDescription, privacy: .public)); checking on-device fallback")
                if socialPlatform == "TikTok",
                   let fallbackSpec = try? await extractTikTokOnDevice(targetURL: cleanURLString, mediaType: mediaType) {
                    return fallbackSpec
                }
                throw error
            }
        }

        // 4. Automatic On-Device Fallback when local FastAPI PC server is offline/unreachable!
        logger.warning("[IDARAT-EXT] No FastAPI backend reachable among \(allCandidates.joined(separator: ","), privacy: .public)")
        if socialPlatform == "TikTok" {
            logger.info("[IDARAT-EXT] Falling back to built-in on-device TikTok watermark-free extractor")
            return try await extractTikTokOnDevice(targetURL: cleanURLString, mediaType: mediaType)
        }

        if socialPlatform == nil {
            return try await inspectDirectURL(url: url, mediaType: mediaType, customHeaders: customHeaders)
        }

        throw ExtractorError.backendUnreachable("لم يستجب الخادم على \(backendBaseURL)")
    }

    // MARK: - Fast Parallel Backend Discovery

    func findReachableBackend(candidates: [String]) async -> String? {
        let valid = candidates.map { AppSettings.normalizeBaseURL($0) }.filter { !$0.isEmpty }
        guard !valid.isEmpty else { return nil }

        // Probe primary candidate first with tight 2.5s timeout so user preference wins if online
        if let first = valid.first, await probeSingleBackend(first, timeout: 2.5) {
            return first
        }

        let remaining = Array(valid.dropFirst())
        guard !remaining.isEmpty else { return nil }

        return await withTaskGroup(of: String?.self) { group in
            for base in remaining {
                group.addTask {
                    let ok = await self.probeSingleBackend(base, timeout: 2.5)
                    return ok ? base : nil
                }
            }
            for await result in group {
                if let winner = result {
                    group.cancelAll()
                    return winner
                }
            }
            return nil
        }
    }

    private func probeSingleBackend(_ baseURL: String, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "\(baseURL)/api/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return false
            }
            let decoded = try? JSONDecoder().decode(BackendHealthResponse.self, from: data)
            return decoded?.status == "ok"
        } catch {
            return false
        }
    }

    // MARK: - Native On-Device TikTok Watermark-Free Fallback

    func extractTikTokOnDevice(targetURL: String, mediaType: RequestedMediaType) async throws -> ResolvedDownloadSpec {
        guard let apiEndpoint = URL(string: "https://www.tikwm.com/api/") else {
            throw ExtractorError.invalidURL
        }

        var request = URLRequest(url: apiEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        let encodedTarget = targetURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? targetURL
        request.httpBody = "url=\(encodedTarget)&hd=1".data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ExtractorError.serverReturnedError("تعذر استخراج مقطع TikTok عبر المحرك المباشر.")
        }

        let decoded = try JSONDecoder().decode(TikWMResponse.self, from: data)
        guard decoded.code == 0, let item = decoded.data else {
            throw ExtractorError.serverReturnedError(decoded.msg ?? "لم يتم العثور على رابط الفيديو الخالي من العلامة المائية.")
        }

        let rawTitle = (item.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "TikTok_\(item.id ?? String(Int(Date().timeIntervalSince1970)))"
        let cleanTitle = sanitizeTitle(rawTitle)

        if mediaType.isAudioOnly {
            if let musicURL = item.music ?? item.music_info?.play, !musicURL.isEmpty {
                return ResolvedDownloadSpec(
                    sourceURL: targetURL,
                    directURL: normalizeRelativeTikWMURL(musicURL),
                    serverFallbackURL: nil,
                    title: cleanTitle,
                    filename: "\(cleanTitle).mp3",
                    platform: "TikTok",
                    thumbnailURL: item.origin_cover ?? item.cover,
                    resolution: "صوت فقط (Audio)",
                    expectedBytes: 0,
                    httpHeaders: ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)"]
                )
            }
        }

        guard let videoStream = item.hdplay ?? item.play, !videoStream.isEmpty else {
            throw ExtractorError.serverReturnedError("تعذر الحصول على مسار الفيديو الخالي من العلامة المائية.")
        }

        let expectedSize = item.hd_size ?? item.size ?? 0
        let streamURL = normalizeRelativeTikWMURL(videoStream)
        logger.info("[IDARAT-EXT] On-device TikTok resolved stream size=\(expectedSize)")

        return ResolvedDownloadSpec(
            sourceURL: targetURL,
            directURL: streamURL,
            serverFallbackURL: item.play.map { normalizeRelativeTikWMURL($0) },
            title: cleanTitle,
            filename: "\(cleanTitle).mp4",
            platform: "TikTok",
            thumbnailURL: item.origin_cover ?? item.cover,
            resolution: item.hdplay != nil ? "HD بدون علامة" : "بدون علامة",
            expectedBytes: expectedSize,
            httpHeaders: ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)"]
        )
    }

    private func normalizeRelativeTikWMURL(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            return raw
        }
        if raw.hasPrefix("/") {
            return "https://www.tikwm.com\(raw)"
        }
        return "https://www.tikwm.com/\(raw)"
    }

    // MARK: - Direct File Inspector (Rejects HTML Webpages)

    func inspectDirectURL(
        url: URL,
        mediaType: RequestedMediaType,
        customHeaders: [String: String] = [:]
    ) async throws -> ResolvedDownloadSpec {
        var headers = customHeaders
        if headers["User-Agent"] == nil {
            headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        }

        var contentLength: Int64 = 0
        var mimeType: String = ""
        var suggestedFilename: String?
        var gotProbeResponse = false

        var headRequest = URLRequest(url: url)
        headRequest.httpMethod = "HEAD"
        headRequest.timeoutInterval = 10
        for (k, v) in headers { headRequest.setValue(v, forHTTPHeaderField: k) }

        if let (_, response) = try? await URLSession.shared.data(for: headRequest),
           let http = response as? HTTPURLResponse,
           (200..<400).contains(http.statusCode) {
            gotProbeResponse = true
            contentLength = max(0, http.expectedContentLength)
            mimeType = (http.mimeType ?? "").lowercased()
            suggestedFilename = http.suggestedFilename
        }

        // Fallback ranged GET probe if server rejected HEAD (405/403) so HTML pages never sneak through!
        if !gotProbeResponse || mimeType.isEmpty {
            var rangeReq = URLRequest(url: url)
            rangeReq.httpMethod = "GET"
            rangeReq.timeoutInterval = 10
            for (k, v) in headers { rangeReq.setValue(v, forHTTPHeaderField: k) }
            rangeReq.setValue("bytes=0-511", forHTTPHeaderField: "Range")

            if let (sampleData, response) = try? await URLSession.shared.data(for: rangeReq),
               let http = response as? HTTPURLResponse,
               (200..<400).contains(http.statusCode) {
                mimeType = (http.mimeType ?? "").lowercased()
                if suggestedFilename == nil { suggestedFilename = http.suggestedFilename }
                let samplePrefix = String(decoding: sampleData.prefix(200), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if samplePrefix.hasPrefix("<!doctype html") || samplePrefix.hasPrefix("<html") {
                    throw ExtractorError.htmlPageNotMediaFile(url.host ?? "الويب")
                }
            }
        }

        if mimeType.contains("text/html") && url.pathExtension.lowercased() != "html" {
            throw ExtractorError.htmlPageNotMediaFile(url.host ?? "الويب")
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

    // MARK: - Hybrid FastAPI + yt-dlp Backend Client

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
        request.timeoutInterval = 30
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
        logger.info("[IDARAT-EXT] Backend extracted '\(decoded.title, privacy: .public)' direct=\(decoded.direct_url, privacy: .public)")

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
        req.timeoutInterval = 5
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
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
