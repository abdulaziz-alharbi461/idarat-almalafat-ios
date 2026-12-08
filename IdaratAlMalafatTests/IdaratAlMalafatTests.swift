import XCTest
@testable import IdaratAlMalafat

final class IdaratAlMalafatTests: XCTestCase {

    func testFileCategoryDetection() {
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/clip.mp4"), isDirectory: false), .video)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/photo.heic"), isDirectory: false), .image)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/photo.webp"), isDirectory: false), .image)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/song.m4a"), isDirectory: false), .audio)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/book.pdf"), isDirectory: false), .document)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/archive.zip"), isDirectory: false), .archive)
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/folder"), isDirectory: true), .folder)
    }

    @MainActor
    func testSanitizeFileNameRemovesIllegalCharacters() {
        let raw = "مقطع: تجربة / فيديو *جديد*؟"
        let clean = FileStorageManager.shared.sanitizeName(raw)
        XCTAssertFalse(clean.contains("/"))
        XCTAssertFalse(clean.contains(":"))
        XCTAssertFalse(clean.contains("*"))
        XCTAssertTrue(clean.contains("مقطع"))
    }

    func testUniversalPlatformClassificationAndMediaKinds() async {
        let cases: [(String, String?)] = [
            ("https://vt.tiktok.com/ZSscdUnd2/", "TikTok"),
            ("https://www.youtube.com/shorts/abc123", "YouTube"),
            ("https://youtu.be/jNQXAC9IVRw", "YouTube"),
            ("https://www.instagram.com/reel/C9xyz/", "Instagram"),
            ("https://x.com/user/status/123456", "X (Twitter)"),
            ("https://www.facebook.com/watch/?v=123", "Facebook"),
            ("https://www.snapchat.com/spotlight/W7_EDlXWTBiXAEEniNoMPwAAY", "Snapchat"),
            ("https://www.pinterest.com/pin/123456789/", "Pinterest"),
            ("https://cdn.example.com/files/report.pdf", nil),
            ("https://cdn.example.com/videos/sample.mp4", nil)
        ]

        for (raw, expectedPlatform) in cases {
            let url = URL(string: raw)!
            let detected = await ExtractorClient.shared.isLikelySocialPlatformPage(url)
            XCTAssertEqual(detected, expectedPlatform, "Mismatch for \(raw)")
        }

        let directPDF = URL(string: "https://cdn.example.com/files/report.pdf")!
        let isDirectPDF = await ExtractorClient.shared.isLikelyDirectAssetURL(directPDF)
        XCTAssertTrue(isDirectPDF)

        XCTAssertEqual(ExtractorClient.shared.classifyMediaKind(ext: "mp4"), .video)
        XCTAssertEqual(ExtractorClient.shared.classifyMediaKind(ext: "webp"), .image)
        XCTAssertEqual(ExtractorClient.shared.classifyMediaKind(ext: "mp3"), .audio)
        XCTAssertEqual(ExtractorClient.shared.classifyMediaKind(ext: "pdf"), .document)
        XCTAssertEqual(ExtractorClient.shared.classifyMediaKind(ext: "zip"), .document)

        let extracted = ExtractorClient.shared.extractFirstHTTPURL(from: "شاهد المقطع الرهيب https://vt.tiktok.com/ZSscdUnd2/ الآن")
        XCTAssertEqual(extracted?.absoluteString, "https://vt.tiktok.com/ZSscdUnd2/")
    }

    @MainActor
    func testCustomPhotosAlbumDefaultAndFolderRouting() {
        XCTAssertEqual(AppSettings.customPhotosAlbumName, "إدارة الملفات")
        XCTAssertEqual(AppSettings.defaultBackendURL, "http://192.168.8.30:8090")
        XCTAssertTrue(AppSettings.shared.autoSaveToPhotosAlbum)

        let candidates = AppSettings.shared.candidateBackendURLs
        XCTAssertTrue(candidates.contains("http://192.168.8.30:8090"))
        XCTAssertTrue(candidates.contains("http://172.20.10.11:8090"))

        let storage = FileStorageManager.shared
        XCTAssertEqual(storage.targetFolder(for: .audio, fileURLHint: "song.mp3", useSubfolders: true).lastPathComponent, "الصوتيات")
        XCTAssertEqual(storage.targetFolder(for: .document, fileURLHint: "doc.pdf", useSubfolders: true).lastPathComponent, "المستندات")
        XCTAssertEqual(storage.targetFolder(for: .video, fileURLHint: "vid.mp4", useSubfolders: true).lastPathComponent, "التنزيلات")
        XCTAssertEqual(storage.targetFolder(for: .image, fileURLHint: "pic.jpg", useSubfolders: true).lastPathComponent, "التنزيلات")
    }

    @MainActor
    func testDownloadItemFormattedProgressAndBackwardCompatibleDecode() throws {
        let item = DownloadItem(
            sourceURL: "https://example.com/v.mp4",
            resolvedURL: "https://example.com/v.mp4",
            title: "Test",
            filename: "v.mp4",
            platform: "Direct",
            downloadedBytes: 5_242_880,
            totalBytes: 10_485_760,
            speedBytesPerSec: 1_048_576
        )
        XCTAssertFalse(item.formattedSizeProgress.isEmpty)
        XCTAssertFalse(item.formattedSpeed.isEmpty)

        // Verify legacy v1.1.0 JSON without detectedKind / savedToPhotosAlbum decodes cleanly without losing user history
        let legacyJSON = """
        {
          "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
          "sourceURL": "https://vt.tiktok.com/ZSscdUnd2/",
          "resolvedURL": "https://cdn.example.com/video.mp4",
          "title": "Legacy Video",
          "filename": "Legacy.mp4",
          "platform": "TikTok",
          "resolution": "HD",
          "mediaType": "video_mp4",
          "status": "completed",
          "progress": 1.0,
          "downloadedBytes": 622599,
          "totalBytes": 622599,
          "speedBytesPerSec": 0,
          "createdAt": 0
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(DownloadItem.self, from: legacyJSON)
        XCTAssertEqual(decoded.detectedKind, .video)
        XCTAssertFalse(decoded.savedToPhotosAlbum)
    }
}
