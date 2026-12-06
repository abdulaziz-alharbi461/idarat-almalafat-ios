import Foundation
import Photos
import UIKit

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
        let dir = rootDirectory.appendingPathComponent("التنزيلات", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    var audioDirectory: URL {
        let dir = rootDirectory.appendingPathComponent("الصوتيات", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func bootstrapStarterFoldersIfNeeded() {
        let starterNames = ["التنزيلات", "الصوتيات", "المفضلة", "خزنة خاصة"]
        let initializedKey = "did_bootstrap_starter_folders_v1"
        guard !UserDefaults.standard.bool(forKey: initializedKey) else { return }
        for folder in starterNames {
            let folderURL = rootDirectory.appendingPathComponent(folder, isDirectory: true)
            if !fm.fileExists(atPath: folderURL.path) {
                try? fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
            }
        }
        UserDefaults.standard.set(true, forKey: initializedKey)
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
            // Keep folders grouped cleanly on top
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

    // MARK: - Save to Photos Library

    func saveMediaToPhotosLibrary(fileURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(
                domain: "PhotosExport",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "لم يتم منح صلاحية الإضافة إلى ألبوم الصور من الإعدادات."]
            )
        }

        let category = FileCategory.detect(for: fileURL, isDirectory: false)
        try await PHPhotoLibrary.shared().performChanges {
            switch category {
            case .video:
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            case .image:
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            default:
                break
            }
        }
    }

    func sanitizeName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let parts = raw.components(separatedBy: invalid)
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
