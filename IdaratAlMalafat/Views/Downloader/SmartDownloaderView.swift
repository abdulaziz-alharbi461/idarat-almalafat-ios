import SwiftUI
import UIKit

struct SmartDownloaderView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var storageManager: FileStorageManager
    @EnvironmentObject private var playerManager: MediaPlayerManager
    @Environment(\.scenePhase) private var scenePhase

    @Binding var selectedTab: AppTab
    @Binding var browserPendingURL: String?

    @State private var urlInput: String = ""
    @State private var selectedMediaType: RequestedMediaType = .videoMP4
    @State private var clipboardDetectedURL: String?
    @State private var toastText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                CrimsonTheme.backgroundPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        heroHeaderCard
                        inputComposerCard
                        if let clip = clipboardDetectedURL, clip != urlInput {
                            clipboardSuggestionBanner(clip)
                        }
                        downloadsQueueSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, playerManager.currentFileURL != nil ? 95 : 30)
                }
            }
            .navigationTitle("التنزيلات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    modeBadgePill
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if downloadManager.items.contains(where: { $0.status == .completed }) {
                        Button("مسح المكتمل") {
                            downloadManager.clearCompleted()
                        }
                        .font(.caption.bold())
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                    }
                }
            }
            .onAppear {
                inspectClipboardIfAllowed()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    inspectClipboardIfAllowed()
                }
            }
            .onChange(of: downloadManager.bannerMessage) { _, newMsg in
                guard let newMsg else { return }
                showToast(newMsg)
                downloadManager.bannerMessage = nil
            }
            .overlay(alignment: .top) {
                if let toastText {
                    Text(toastText)
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(CrimsonTheme.elevatedSurface))
                        .overlay(Capsule().stroke(CrimsonTheme.crimsonPrimary.opacity(0.7), lineWidth: 1))
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }

    // MARK: - Subviews

    private var modeBadgePill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(settings.engineMode == .hybrid ? CrimsonTheme.crimsonGlow : CrimsonTheme.metallicSilver)
                .frame(width: 8, height: 8)
            Text(settings.engineMode == .hybrid ? "هجين" : "مباشر")
                .font(.caption.bold())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(CrimsonTheme.cardBackground))
        .overlay(Capsule().stroke(CrimsonTheme.metallicStroke, lineWidth: 0.8))
    }

    private var heroHeaderCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(CrimsonTheme.crimsonGradient)
                    .frame(width: 54, height: 54)
                    .shadow(color: CrimsonTheme.crimsonPrimary.opacity(0.55), radius: 10)
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("التنزيل الشامل لكل المنصات والملفات")
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                Text("YouTube • Instagram • TikTok • X • Snapchat • Pinterest • PDF/ZIP")
                    .font(.caption)
                    .foregroundStyle(CrimsonTheme.metallicSilver)
            }
            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(CrimsonTheme.headerBannerGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(CrimsonTheme.cardBorderGradient, lineWidth: 1)
        )
    }

    private var inputComposerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .foregroundStyle(CrimsonTheme.crimsonGlow)
                TextField("ألصق رابط المقطع أو الملف هنا...", text: $urlInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .foregroundStyle(.white)
                    .environment(\.layoutDirection, .leftToRight)
                    .multilineTextAlignment(.leading)

                if !urlInput.isEmpty {
                    Button {
                        urlInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(CrimsonTheme.metallicMuted)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(CrimsonTheme.backgroundSecondary)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(CrimsonTheme.metallicStroke, lineWidth: 0.9)
            )

            // Media Type Picker
            HStack(spacing: 8) {
                ForEach(RequestedMediaType.allCases) { type in
                    let isSelected = (selectedMediaType == type)
                    Button {
                        withAnimation(.snappy) { selectedMediaType = type }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: type.iconName)
                                .font(.caption)
                            Text(type.title)
                                .font(.caption.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .foregroundStyle(isSelected ? .white : CrimsonTheme.metallicSilver)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? AnyShapeStyle(CrimsonTheme.crimsonGradient) : AnyShapeStyle(CrimsonTheme.backgroundSecondary))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isSelected ? CrimsonTheme.crimsonGlow : CrimsonTheme.metallicStroke.opacity(0.6), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Quality Selector (when video is chosen)
            if !selectedMediaType.isAudioOnly {
                HStack {
                    Label("الجودة المفضلة:", systemImage: "sparkles.tv")
                        .font(.caption)
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                    Spacer()
                    Picker("الجودة", selection: Binding(
                        get: { settings.preferredQuality },
                        set: { settings.preferredQuality = $0 }
                    )) {
                        ForEach(PreferredVideoQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                    .tint(CrimsonTheme.crimsonGlow)
                }
            }

            // Action Buttons: Paste & Download + Direct Start
            HStack(spacing: 10) {
                Button {
                    pasteAndDownloadImmediately()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard.fill")
                        Text("لصق وتحميل")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(CrimsonPrimaryButtonStyle())

                if !urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        triggerDownload(for: urlInput)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("تحميل")
                        }
                    }
                    .buttonStyle(CrimsonPrimaryButtonStyle())
                }
            }
        }
        .padding(16)
        .crimsonCard(highlight: true)
    }

    private func clipboardSuggestionBanner(_ detected: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .foregroundStyle(CrimsonTheme.crimsonGlow)
            VStack(alignment: .leading, spacing: 2) {
                Text("تم اكتشاف رابط منسوخ في الحافظة")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                Text(detected)
                    .font(.caption2)
                    .foregroundStyle(CrimsonTheme.metallicSilver)
                    .lineLimit(1)
            }
            Spacer()
            Button("تحميل فوري") {
                urlInput = detected
                triggerDownload(for: detected)
            }
            .buttonStyle(CrimsonPrimaryButtonStyle(isCompact: true))
        }
        .padding(12)
        .crimsonCard(cornerRadius: 14)
    }

    private var downloadsQueueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("قائمة التنزيلات (\(downloadManager.items.count))")
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                Spacer()
            }

            if downloadManager.items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 38))
                        .foregroundStyle(CrimsonTheme.metallicMuted)
                    Text("لا توجد تنزيلات حالية")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                    Text("انسخ أي رابط مقطع ثم اضغط «لصق وتحميل»، أو تصفح المنصات من المتصفح الداخلي.")
                        .font(.caption)
                        .foregroundStyle(CrimsonTheme.metallicMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .padding(.horizontal, 16)
                .crimsonCard()
            } else {
                ForEach(downloadManager.items) { item in
                    downloadRowCard(item)
                }
            }
        }
    }

    private func downloadRowCard(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                thumbnailView(for: item)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(item.platform)
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(CrimsonTheme.crimsonDeep))
                            .foregroundStyle(CrimsonTheme.crimsonGlow)

                        Text(item.resolution)
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicSilver)

                        Spacer()

                        Text(item.status.arabicLabel)
                            .font(.caption2.bold())
                            .foregroundStyle(statusColor(item.status))
                    }
                }
            }

            if item.status == .downloading || item.status == .paused || item.status == .preparing || item.status == .convertingAudio {
                VStack(spacing: 6) {
                    if item.status == .preparing || item.status == .convertingAudio || (item.status == .downloading && item.totalBytes <= 0 && item.progress <= 0.001) {
                        HStack(spacing: 8) {
                            ProgressView()
                                .tint(CrimsonTheme.crimsonGlow)
                            Text(item.downloadedBytes > 0 ? "جاري استلام البيانات (\(item.formattedSizeProgress))..." : item.status.arabicLabel)
                                .font(.caption2)
                                .foregroundStyle(CrimsonTheme.metallicSilver)
                            Spacer()
                        }
                    } else {
                        ProgressView(value: item.progress)
                            .tint(CrimsonTheme.crimsonGlow)
                    }

                    HStack {
                        Text(item.formattedSizeProgress)
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicMuted)
                        Spacer()
                        if !item.formattedSpeed.isEmpty {
                            Text(item.formattedSpeed)
                                .font(.caption2.monospacedDigit().bold())
                                .foregroundStyle(CrimsonTheme.crimsonGlow)
                        }
                        Text("\(Int(item.progress * 100))%")
                            .font(.caption2.monospacedDigit().bold())
                            .foregroundStyle(.white)
                    }
                }
            }

            if let err = item.errorMessage, item.status == .failed {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(CrimsonTheme.crimsonGlow)
                    .lineLimit(3)
            }

            // Action bar
            HStack(spacing: 10) {
                switch item.status {
                case .downloading:
                    Button {
                        downloadManager.pauseDownload(id: item.id)
                    } label: {
                        Label("إيقاف مؤقت", systemImage: "pause.fill")
                            .font(.caption.bold())
                    }
                    .tint(CrimsonTheme.warningAmber)

                case .paused:
                    Button {
                        downloadManager.resumeDownload(id: item.id)
                    } label: {
                        Label("استئناف", systemImage: "play.fill")
                            .font(.caption.bold())
                    }
                    .tint(CrimsonTheme.successGreen)

                case .failed:
                    Button {
                        downloadManager.retryDownload(id: item.id, settings: settings)
                    } label: {
                        Label("إعادة المحاولة", systemImage: "arrow.clockwise")
                            .font(.caption.bold())
                    }
                    .tint(CrimsonTheme.crimsonGlow)

                    Button {
                        browserPendingURL = item.sourceURL
                        selectedTab = .browser
                    } label: {
                        Label("فتح بالمتصفح", systemImage: "safari")
                            .font(.caption.bold())
                    }
                    .tint(CrimsonTheme.metallicSilver)

                case .completed:
                    if let rel = item.savedRelativePath {
                        let fileURL = storageManager.resolveRelativePath(rel)
                        if FileManager.default.fileExists(atPath: fileURL.path) {
                            let category = FileCategory.detect(for: fileURL, isDirectory: false)
                            if category == .video || category == .audio {
                                Button {
                                    playerManager.playFile(url: fileURL)
                                } label: {
                                    Label("تشغيل", systemImage: "play.circle.fill")
                                        .font(.caption.bold())
                                }
                                .tint(CrimsonTheme.crimsonGlow)
                            }

                            if category == .video || category == .image {
                                if item.savedToPhotosAlbum {
                                    Label("في ألبوم إدارة الملفات", systemImage: "checkmark.seal.fill")
                                        .font(.caption2.bold())
                                        .foregroundStyle(CrimsonTheme.successGreen)
                                } else {
                                    Button {
                                        Task {
                                            do {
                                                try await storageManager.saveMediaToPhotosLibrary(fileURL: fileURL)
                                                showToast("تم الحفظ في ألبوم «إدارة الملفات» بالصور")
                                            } catch {
                                                showToast(error.localizedDescription)
                                            }
                                        }
                                    } label: {
                                        Label("حفظ للألبوم", systemImage: "photo.badge.arrow.down")
                                            .font(.caption.bold())
                                    }
                                    .tint(CrimsonTheme.metallicSilver)
                                }
                            }

                            ShareLink(item: fileURL) {
                                Label("مشاركة", systemImage: "square.and.arrow.up")
                                    .font(.caption.bold())
                            }
                            .tint(CrimsonTheme.metallicSilver)
                        }
                    }

                case .preparing, .convertingAudio:
                    EmptyView()
                }

                Spacer()

                Button(role: .destructive) {
                    downloadManager.removeDownloadEntry(id: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(CrimsonTheme.metallicMuted)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .crimsonCard(cornerRadius: 16)
    }

    @ViewBuilder
    private func thumbnailView(for item: DownloadItem) -> some View {
        if let thumb = item.thumbnailURL, let url = URL(string: thumb) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    fallbackThumb(item)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            fallbackThumb(item)
                .frame(width: 64, height: 64)
        }
    }

    private func fallbackThumb(_ item: DownloadItem) -> some View {
        let icon: String = {
            if item.mediaType.isAudioOnly || item.detectedKind == .audio {
                return "waveform.circle.fill"
            }
            switch item.detectedKind {
            case .image: return "photo.stack.fill"
            case .document: return "doc.richtext.fill"
            case .audio: return "waveform.circle.fill"
            case .video: return "film.stack.fill"
            }
        }()
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(CrimsonTheme.elevatedSurface)
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(CrimsonTheme.crimsonGlow)
        }
    }

    private func statusColor(_ status: DownloadStatus) -> Color {
        switch status {
        case .completed: return CrimsonTheme.successGreen
        case .failed: return CrimsonTheme.crimsonGlow
        case .paused: return CrimsonTheme.warningAmber
        default: return CrimsonTheme.metallicSilver
        }
    }

    // MARK: - Actions

    private func inspectClipboardIfAllowed() {
        guard settings.autoDetectClipboard, UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings else {
            return
        }
        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           (str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://")),
           URL(string: str) != nil {
            clipboardDetectedURL = str
        }
    }

    private func pasteAndDownloadImmediately() {
        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !str.isEmpty {
            urlInput = str
            triggerDownload(for: str)
        } else if !urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerDownload(for: urlInput)
        } else {
            showToast("الحافظة فارغة ولا تحتوي على رابط")
        }
    }

    private func triggerDownload(for target: String) {
        let link = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Task {
            await downloadManager.startSmartDownload(
                rawURL: link,
                mediaType: selectedMediaType,
                quality: settings.preferredQuality,
                settings: settings
            )
            if clipboardDetectedURL == link {
                clipboardDetectedURL = nil
            }
            urlInput = ""
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toastText = text }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if toastText == text {
                withAnimation { toastText = nil }
            }
        }
    }
}
