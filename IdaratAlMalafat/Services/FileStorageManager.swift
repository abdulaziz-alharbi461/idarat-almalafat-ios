import Foundation
import OSLog
import Photos
import UIKit

/// Serializes custom Photos album creation & asset insertion so concurrent Carousel downloads
/// never create duplicate albums and always place media into the single «إدارة الملفات» album.
actor CustomPhotosAlbumSaver {
    static let shared = CustomPhotosAlbumSaver()

    private let logger = Logger(subsystem: "com.personal.idaratalmalafat", category: "PhotosAlbum")

    func saveMedia(at fileURL: URL, toAlbumNamed albumTitle: String) async throws {
        let category = FileCategory.detect(for: fileURL, isDirectory: false)
        guard category == .video || category == .image else {
            return
        }

        // Request full Read/Write authorization so we can locate or create the custom album «إدارة الملفات»
        let rwStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if rwStatus == .authorized || rwStatus == .limited {
            let album = try await findOrCreateAlbum(named: albumTitle)
            try await insertAsset(fileURL: fileURL, category: category, into: album)
            logger.info("[IDARAT-PHOTOS] Saved '\(fileURL.lastPathComponent, privacy: .public)' into custom album '\(albumTitle, privacy: .public)'")
            return
        }

        // Graceful fallback if user only granted Add-Only permission
        let addStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard addStatus == .authorized || addStatus == .limited else {
            throw NSError(
                domain: "PhotosExport",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "لم يتم منح صلاحية الوصول إلى تطبيق الصور. فعّل إذن الصور من إعدادات الجهاز لحفظ الوسائط في ألبوم «\(albumTitle)»."]
            )
        }
        try await insertAsset(fileURL: fileURL, category: category, into: nil)
    }

    private func findExistingAlbum(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options)
        return result.firstObject
    }

    private func findOrCreateAlbum(named title: String) async throws -> PHAssetCollection? {
        if let existing = findExistingAlbum(named: title) {
            return existing
        }

        var createdIdentifier: String?
        try await PHPhotoLibrary.shared().performChanges {
            let createRequest = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            createdIdentifier = createRequest.placeholderForCreatedAssetCollection.localIdentifier
        }

        if let id = createdIdentifier {
            let fetched = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil)
            if let album = fetched.firstObject {
                return album
            }
        }
        return findExistingAlbum(named: title)
    }

    private func insertAsset(fileURL: URL, category: FileCategory, into album: PHAssetCollection?) async throws {
        // WebP images sometimes require UIImage rasterization before PhotoKit accepts them
        let ext = fileURL.pathExtension.lowercased()
        var tempNormalizedImageURL: URL?
        if category == .image && ext == "webp",
           let decodedImage = UIImage(contentsOfFile: fileURL.path),
           let pngData = decodedImage.pngData() {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            try? pngData.write(to: tmp)
            tempNormalizedImageURL = tmp
        }
        defer {
            if let tmp = tempNormalizedImageURL {
                try? FileManager.default.removeItem(at: tmp)
            }
        }

        let sourceURL = tempNormalizedImageURL ?? fileURL

        try await PHPhotoLibrary.shared().performChanges {
            let assetRequest: PHAssetChangeRequest?
            switch category {
            case .video:
                assetRequest = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: sourceURL)
            case .image:
                if let fromFile = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: sourceURL) {
                    assetRequest = fromFile
                } else if let img = UIImage(contentsOfFile: sourceURL.path) {
                    assetRequest = PHAssetChangeRequest.creationRequestForAsset(from: img)
                } else {
                    assetRequest = nil
                }
            default:
                assetRequest = nil
            }

            guard let placeholder = assetRequest?.placeholderForCreatedAsset else {
                return
            }

            if let targetAlbum = album,
               let albumChangeRequest = PHAssetCollectionChangeRequest(for: targetAlbum) {
                let assets: NSArray = [placeholder]
                albumChangeRequest.addAssets(assets)
            }
        }
    }
}

@MainActor
final class FileStorageManager: ObservableObject {
    static let shared = FileStorageManager()

    @Published var refreshTrigger: UUID = UUID()

    let rootDirectory: URL
    private let fm = FileManager.default

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.rootDirectory = docs
        bootstrapStarterFoldersIfNeeded()
    }

    var downloadsDirectory: URL {
        ensureSubfolder(named: "التنزيلات")
    }

    var audioDirectory: URL {
        ensureSubfolder(named: "الصوتيات")
    }

    var documentsDirectory: URL {
        ensureSubfolder(named: "المستندات")
    }

    private func ensureSubfolder(named name: String) -> URL {
        let dir = rootDirectory.appendingPathComponent(name, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func bootstrapStarterFoldersIfNeeded() {
        let starterNames = ["التنزيلات", "الصوتيات", "المستندات", "المفضلة", "خزنة خاصة"]
        let initializedKey = "did_bootstrap_starter_folders_v2"
        guard !UserDefaults.standard.bool(forKey: initializedKey) else { return }
        for folder in starterNames {
            _ = ensureSubfolder(named: folder)
        }
        UserDefaults.standard.set(true, forKey: initializedKey)
    }

    func targetFolder(for kind: DetectedMediaKind, fileURLHint: String, useSubfolders: Bool) -> URL {
        switch kind {
        case .audio:
            return audioDirectory
        case .document:
            return documentsDirectory
        case .video, .image:
            return useSubfolders ? downloadsDirectory : rootDirectory
        }
    }

    func notifyChanged() {
        refreshTrigger = UUID()
    }

    func listItems(
        in directory: URL,
        searchQuery: String = "",
        sortBy: FileSortOption = .dateNewest,
        security: SecurityManager
    ) -> [FileItem] {
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .isHiddenKey
        ]
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var items: [FileItem] = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            let name = url.lastPathComponent
            if !trimmedQuery.isEmpty && !name.lowercased().contains(trimmedQuery) {
                return nil
            }
            let modDate = values?.contentModificationDate ?? values?.creationDate ?? Date.distantPast
            let fileSize = Int64(values?.fileSize ?? 0)
            let childCount: Int
            if isDir {
                childCount = (try? fm.contentsOfDirectory(atPath: url.path))?.filter { !$0.hasPrefix(".") }.count ?? 0
            } else {
                childCount = 0
            }
            let locked = isDir ? security.isFolderLocked(url, rootURL: rootDirectory) : false
            return FileItem(
                url: url,
                name: name,
                isDirectory: isDir,
                size: fileSize,
                modifiedDate: modDate,
                category: FileCategory.detect(for: url, isDirectory: isDir),
                childCount: childCount,
                isLocked: locked
            )
        }

        items.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            switch sortBy {
            case .dateNewest:
                return lhs.modifiedDate > rhs.modifiedDate
            case .dateOldest:
                return lhs.modifiedDate < rhs.modifiedDate
            case .sizeLargest:
                return lhs.size > rhs.size
            case .nameAZ:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
        return items
    }

    func allDirectories(excluding excludedURL: URL? = nil) -> [URL] {
        var result: [URL] = [rootDirectory]
        if let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    if let ex = excludedURL, fileURL.standardizedFileURL.path.hasPrefix(ex.standardizedFileURL.path) {
                        continue
                    }
                    result.append(fileURL)
                }
            }
        }
        return result
    }

    func createFolder(named rawName: String, in parent: URL) throws -> URL {
        let clean = sanitizeName(rawName)
        guard !clean.isEmpty else {
            throw NSError(domain: "FileStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: "يرجى إدخال اسم مجلد صالح."])
        }
        let target = uniqueDestinationURL(for: parent.appendingPathComponent(clean, isDirectory: true))
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        notifyChanged()
        return target
    }

    func renameItem(_ item: FileItem, to newRawName: String) throws -> URL {
        let clean = sanitizeName(newRawName)
        guard !clean.isEmpty else {
            throw NSError(domain: "FileStorage", code: 2, userInfo: [NSLocalizedDescriptionKey: "الاسم الجديد غير صالح."])
        }
        let finalName: String
        if !item.isDirectory && URL(fileURLWithPath: clean).pathExtension.isEmpty && !item.url.pathExtension.isEmpty {
            finalName = "\(clean).\(item.url.pathExtension)"
        } else {
            finalName = clean
        }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(finalName, isDirectory: item.isDirectory)
        guard dest.standardizedFileURL != item.url.standardizedFileURL else { return item.url }
        let safeDest = uniqueDestinationURL(for: dest)
        try fm.moveItem(at: item.url, to: safeDest)
        notifyChanged()
        return safeDest
    }

    func moveItem(_ item: FileItem, to destinationFolder: URL) throws -> URL {
        let candidate = destinationFolder.appendingPathComponent(item.name, isDirectory: item.isDirectory)
        guard candidate.standardizedFileURL != item.url.standardizedFileURL else { return item.url }
        let safeDest = uniqueDestinationURL(for: candidate)
        try fm.moveItem(at: item.url, to: safeDest)
        notifyChanged()
        return safeDest
    }

    func copyItem(_ item: FileItem, to destinationFolder: URL) throws -> URL {
        let candidate = destinationFolder.appendingPathComponent(item.name, isDirectory: item.isDirectory)
        let safeDest = uniqueDestinationURL(for: candidate)
        try fm.copyItem(at: item.url, to: safeDest)
        notifyChanged()
        return safeDest
    }

    func deleteItem(_ item: FileItem) throws {
        try fm.removeItem(at: item.url)
        notifyChanged()
    }

    func uniqueDestinationURL(for proposedURL: URL) -> URL {
        if !fm.fileExists(atPath: proposedURL.path) {
            return proposedURL
        }
        let dir = proposedURL.deletingLastPathComponent()
        let ext = proposedURL.pathExtension
        let baseName = ext.isEmpty ? proposedURL.lastPathComponent : proposedURL.deletingPathExtension().lastPathComponent

        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(baseName) (\(counter))" : "\(baseName) (\(counter)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    func relativePathFromRoot(_ url: URL) -> String {
        let rootPath = rootDirectory.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath.hasPrefix(rootPath) {
            var rel = String(fullPath.dropFirst(rootPath.count))
            while rel.hasPrefix("/") { rel.removeFirst() }
            return rel
        }
        return url.lastPathComponent
    }

    func resolveRelativePath(_ relativePath: String) -> URL {
        rootDirectory.appendingPathComponent(relativePath)
    }

    func totalUsedBytes() -> Int64 {
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: rootDirectory, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) {
            for case let url as URL in enumerator {
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if vals?.isDirectory == false {
                    total += Int64(vals?.fileSize ?? 0)
                }
            }
        }
        return total
    }

    // MARK: - Save to Custom Photos Album «إدارة الملفات»

    func saveMediaToPhotosLibrary(fileURL: URL, albumTitle: String = AppSettings.customPhotosAlbumName) async throws {
        try await CustomPhotosAlbumSaver.shared.saveMedia(at: fileURL, toAlbumNamed: albumTitle)
    }

    func sanitizeName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let parts = raw.components(separatedBy: invalid)
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
