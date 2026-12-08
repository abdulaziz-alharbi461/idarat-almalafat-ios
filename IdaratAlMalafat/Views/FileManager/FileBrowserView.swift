import QuickLook
import SwiftUI

struct FileBrowserView: View {
    @EnvironmentObject private var storage: FileStorageManager
    @EnvironmentObject private var security: SecurityManager
    @EnvironmentObject private var player: MediaPlayerManager

    let directoryURL: URL
    let isRoot: Bool

    @State private var searchQuery: String = ""
    @State private var sortOption: FileSortOption = .dateNewest
    @State private var showCreateFolderAlert = false
    @State private var newFolderName = ""

    @State private var itemToRename: FileItem?
    @State private var renameText = ""

    @State private var transferContext: FolderTransferContext?
    @State private var passcodePromptMode: PasscodeMode?
    @State private var unlockedFolderDestination: URL?
    @State private var quickLookURL: URL?
    @State private var feedbackBanner: String?

    init(directoryURL: URL? = nil, isRoot: Bool = true) {
        self.directoryURL = directoryURL ?? FileStorageManager.shared.rootDirectory
        self.isRoot = isRoot
    }

    private var displayedItems: [FileItem] {
        _ = storage.refreshTrigger
        return storage.listItems(
            in: directoryURL,
            searchQuery: searchQuery,
            sortBy: sortOption,
            security: security
        )
    }

    var body: some View {
        ZStack {
            CrimsonTheme.backgroundPrimary.ignoresSafeArea()

            VStack(spacing: 0) {
                storageHeaderStrip

                if displayedItems.isEmpty {
                    emptyFolderPlaceholder
                } else {
                    List {
                        ForEach(displayedItems) { item in
                            fileRow(item)
                                .listRowBackground(CrimsonTheme.cardBackground)
                                .listRowSeparatorTint(CrimsonTheme.metallicStroke.opacity(0.45))
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .padding(.bottom, player.currentFileURL != nil ? 76 : 0)
                }
            }
        }
        .navigationTitle(isRoot ? "ملفاتي" : directoryURL.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "ابحث في الملفات والمجلدات...")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("فرز حسب", selection: $sortOption) {
                        ForEach(FileSortOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                } label: {
                    Label("فرز", systemImage: "arrow.up.arrow.down.circle")
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newFolderName = ""
                    showCreateFolderAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .foregroundStyle(CrimsonTheme.crimsonGlow)
                }
            }
        }
        .navigationDestination(item: $unlockedFolderDestination) { folderURL in
            FileBrowserView(directoryURL: folderURL, isRoot: false)
        }
        .alert("إنشاء مجلد جديد", isPresented: $showCreateFolderAlert) {
            TextField("اسم المجلد", text: $newFolderName)
            Button("إنشاء") {
                do {
                    _ = try storage.createFolder(named: newFolderName, in: directoryURL)
                    showBanner("تم إنشاء المجلد بنجاح")
                } catch {
                    showBanner(error.localizedDescription)
                }
            }
            Button("إلغاء", role: .cancel) {}
        }
        .alert("إعادة تسمية", isPresented: Binding(
            get: { itemToRename != nil },
            set: { if !$0 { itemToRename = nil } }
        )) {
            TextField("الاسم الجديد", text: $renameText)
            Button("حفظ") {
                if let item = itemToRename {
                    do {
                        _ = try storage.renameItem(item, to: renameText)
                        showBanner("تمت إعادة التسمية")
                    } catch {
                        showBanner(error.localizedDescription)
                    }
                }
                itemToRename = nil
            }
            Button("إلغاء", role: .cancel) { itemToRename = nil }
        }
        .sheet(item: $transferContext) { ctx in
            FolderDestinationPickerSheet(context: ctx) { message in
                showBanner(message)
            }
        }
        .sheet(item: $passcodePromptMode) { mode in
            PasscodeLockView(mode: mode)
        }
        .quickLookPreview($quickLookURL)
        .overlay(alignment: .top) {
            if let feedbackBanner {
                Text(feedbackBanner)
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(CrimsonTheme.elevatedSurface))
                    .overlay(Capsule().stroke(CrimsonTheme.crimsonGlow, lineWidth: 1))
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    // MARK: - Subviews

    private var storageHeaderStrip: some View {
        HStack {
            Label("\(displayedItems.count) عنصر", systemImage: "square.stack.3d.up.fill")
                .font(.caption.bold())
                .foregroundStyle(CrimsonTheme.metallicSilver)
            Spacer()
            if isRoot {
                let used = ByteCountFormatter.string(fromByteCount: storage.totalUsedBytes(), countStyle: .file)
                Text("المساحة المستخدمة: \(used)")
                    .font(.caption2)
                    .foregroundStyle(CrimsonTheme.metallicMuted)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(CrimsonTheme.backgroundSecondary)
    }

    private var emptyFolderPlaceholder: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "folder.fill.badge.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(CrimsonTheme.metallicMuted)
            Text(searchQuery.isEmpty ? "هذا المجلد فارغ" : "لا توجد نتائج مطابقة للبحث")
                .font(.headline)
                .foregroundStyle(.white)
            Text("يمكنك إنشاء مجلدات جديدة أو تحميل المقاطع لتظهر هنا مباشرة.")
                .font(.caption)
                .foregroundStyle(CrimsonTheme.metallicMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
    }

    private func fileRow(_ item: FileItem) -> some View {
        Button {
            handleItemTap(item)
        } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(item.isDirectory ? CrimsonTheme.crimsonDeep.opacity(0.65) : CrimsonTheme.elevatedSurface)
                        .frame(width: 46, height: 46)
                    Image(systemName: item.category.iconName)
                        .font(.title3)
                        .foregroundStyle(item.isDirectory ? CrimsonTheme.crimsonGlow : CrimsonTheme.metallicSilver)
                        .frame(width: 46, height: 46)

                    if item.isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Circle().fill(CrimsonTheme.crimsonPrimary))
                            .offset(x: 3, y: 3)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text(item.formattedSize)
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicSilver)
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicMuted)
                        Text(item.modifiedDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicMuted)
                    }
                }

                Spacer()

                Menu {
                    contextActions(for: item)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                        .padding(.leading, 6)
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .contextMenu {
            contextActions(for: item)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                try? storage.deleteItem(item)
                showBanner("تم حذف «\(item.name)»")
            } label: {
                Label("حذف", systemImage: "trash")
            }

            Button {
                renameText = item.isDirectory ? item.name : item.url.deletingPathExtension().lastPathComponent
                itemToRename = item
            } label: {
                Label("تسمية", systemImage: "pencil")
            }
            .tint(CrimsonTheme.warningAmber)
        }
    }

    @ViewBuilder
    private func contextActions(for item: FileItem) -> some View {
        if item.isPlayableMedia {
            Button {
                player.playFile(url: item.url)
            } label: {
                Label("تشغيل في المشغل", systemImage: "play.circle")
            }
        }

        if item.category == .video {
            Button {
                Task {
                    do {
                        let out = try await player.extractAudioToM4A(from: item.url)
                        showBanner("تم استخراج الصوت: \(out.lastPathComponent)")
                    } catch {
                        showBanner(error.localizedDescription)
                    }
                }
            } label: {
                Label("استخراج الصوت (M4A)", systemImage: "waveform.badge.plus")
            }
        }

        if item.category == .video || item.category == .image {
            Button {
                Task {
                    do {
                        try await storage.saveMediaToPhotosLibrary(fileURL: item.url)
                        showBanner("تم الحفظ في ألبوم «إدارة الملفات» بالصور")
                    } catch {
                        showBanner(error.localizedDescription)
                    }
                }
            } label: {
                Label("حفظ في ألبوم «إدارة الملفات»", systemImage: "photo.on.rectangle.angled")
            }
        }

        if !item.isDirectory {
            ShareLink(item: item.url) {
                Label("مشاركة وتصدير", systemImage: "square.and.arrow.up")
            }
        }

        if item.isDirectory {
            Button {
                toggleFolderProtection(item)
            } label: {
                Label(
                    item.isLocked ? "إلغاء قفل المجلد" : "قفل المجلد بـ Face ID / رمز",
                    systemImage: item.isLocked ? "lock.open" : "lock.shield"
                )
            }
        }

        Divider()

        Button {
            renameText = item.isDirectory ? item.name : item.url.deletingPathExtension().lastPathComponent
            itemToRename = item
        } label: {
            Label("إعادة تسمية", systemImage: "pencil")
        }

        Button {
            transferContext = FolderTransferContext(item: item, isCopy: false)
        } label: {
            Label("نقل إلى مجلد...", systemImage: "folder")
        }

        Button {
            transferContext = FolderTransferContext(item: item, isCopy: true)
        } label: {
            Label("نسخ إلى مجلد...", systemImage: "doc.on.doc")
        }

        Divider()

        Button(role: .destructive) {
            try? storage.deleteItem(item)
            showBanner("تم حذف «\(item.name)»")
        } label: {
            Label("حذف", systemImage: "trash")
        }
    }

    // MARK: - Interactions

    private func handleItemTap(_ item: FileItem) {
        if item.isDirectory {
            if security.requiresFolderUnlock(item.url, rootURL: storage.rootDirectory) {
                passcodePromptMode = .unlockFolder(item.url) {
                    security.markFolderUnlockedForSession(item.url, rootURL: storage.rootDirectory)
                    unlockedFolderDestination = item.url
                }
            } else {
                unlockedFolderDestination = item.url
            }
        } else if item.isPlayableMedia {
            player.playFile(url: item.url)
        } else {
            quickLookURL = item.url
        }
    }

    private func toggleFolderProtection(_ item: FileItem) {
        if !security.hasConfiguredPasscode {
            passcodePromptMode = .createNew(enableAppLock: false) {
                security.toggleFolderLock(item.url, rootURL: storage.rootDirectory)
                storage.notifyChanged()
                showBanner("تم تفعيل قفل المجلد")
            }
        } else if item.isLocked {
            passcodePromptMode = .unlockFolder(item.url) {
                security.toggleFolderLock(item.url, rootURL: storage.rootDirectory)
                storage.notifyChanged()
                showBanner("تم إلغاء قفل المجلد")
            }
        } else {
            security.toggleFolderLock(item.url, rootURL: storage.rootDirectory)
            storage.notifyChanged()
            showBanner("تم قفل المجلد «\(item.name)»")
        }
    }

    private func showBanner(_ text: String) {
        withAnimation { feedbackBanner = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if feedbackBanner == text {
                withAnimation { feedbackBanner = nil }
            }
        }
    }
}

// MARK: - Folder Move / Copy Destination Sheet

struct FolderTransferContext: Identifiable {
    let id = UUID()
    let item: FileItem
    let isCopy: Bool
}

private struct FolderDestinationPickerSheet: View {
    @EnvironmentObject private var storage: FileStorageManager
    @Environment(\.dismiss) private var dismiss

    let context: FolderTransferContext
    let onCompleted: (String) -> Void

    var body: some View {
        NavigationStack {
            let folders = storage.allDirectories(excluding: context.item.isDirectory ? context.item.url : nil)
            List(folders, id: \.path) { folder in
                Button {
                    do {
                        if context.isCopy {
                            _ = try storage.copyItem(context.item, to: folder)
                            onCompleted("تم نسخ «\(context.item.name)» بنجاح")
                        } else {
                            _ = try storage.moveItem(context.item, to: folder)
                            onCompleted("تم نقل «\(context.item.name)» بنجاح")
                        }
                        dismiss()
                    } catch {
                        onCompleted(error.localizedDescription)
                        dismiss()
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(CrimsonTheme.crimsonGlow)
                        Text(folder == storage.rootDirectory ? "المجلد الرئيسي (ملفاتي)" : storage.relativePathFromRoot(folder))
                            .foregroundStyle(.white)
                    }
                }
                .listRowBackground(CrimsonTheme.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .background(CrimsonTheme.backgroundPrimary)
            .navigationTitle(context.isCopy ? "نسخ إلى مجلد" : "نقل إلى مجلد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
            }
        }
    }
}
