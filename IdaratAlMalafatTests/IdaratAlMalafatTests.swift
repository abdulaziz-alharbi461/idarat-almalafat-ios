import XCTest
@testable import IdaratAlMalafat

final class IdaratAlMalafatTests: XCTestCase {

    func testFileCategoryDetection() {
        XCTAssertEqual(FileCategory.detect(for: URL(fileURLWithPath: "/tmp/clip.mp4"), isDirectory: false), .video)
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

    func testExtractorPlatformClassificationAndShareTextParsing() async {
        let tiktokShort = URL(string: "https://vt.tiktok.com/ZSscdUnd2/")!
        let directMP4 = URL(string: "https://cdn.example.com/videos/sample.mp4")!

        let socialDetected = await ExtractorClient.shared.isLikelySocialPlatformPage(tiktokShort)
        let directSocial = await ExtractorClient.shared.isLikelySocialPlatformPage(directMP4)
        let isDirectAsset = await ExtractorClient.shared.isLikelyDirectAssetURL(directMP4)

        XCTAssertEqual(socialDetected, "TikTok")
        XCTAssertNil(directSocial)
        XCTAssertTrue(isDirectAsset)

        let extracted = ExtractorClient.shared.extractFirstHTTPURL(from: "شاهد المقطع الرهيب https://vt.tiktok.com/ZSscdUnd2/ الآن")
        XCTAssertEqual(extracted?.absoluteString, "https://vt.tiktok.com/ZSscdUnd2/")
    }

    @MainActor
    func testDefaultBackendPort8090AndCandidateEndpoints() {
        XCTAssertEqual(AppSettings.defaultBackendURL, "http://192.168.8.30:8090")
        let candidates = AppSettings.shared.candidateBackendURLs
        XCTAssertTrue(candidates.contains("http://192.168.8.30:8090"))
        XCTAssertTrue(candidates.contains("http://172.20.10.11:8090"))
    }

    @MainActor
    func testDownloadItemFormattedProgress() {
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
    }
}
