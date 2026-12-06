import SwiftUI
import WebKit

struct DetectedWebMedia: Equatable, Identifiable {
    var id: String { mediaURL }
    let mediaURL: String
    let pageURL: String
    let pageTitle: String
    let isDirectStream: Bool
    let cookies: String
    let userAgent: String
}

@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var addressText: String = "https://www.tiktok.com"
    @Published var currentPageTitle: String = "المتصفح"
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var detectedMedia: DetectedWebMedia?

    fileprivate weak var webView: WKWebView?

    func loadInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetURL: URL?
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            targetURL = URL(string: trimmed)
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            targetURL = URL(string: "https://\(trimmed)")
        } else {
            let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            targetURL = URL(string: "https://www.google.com/search?q=\(encoded)")
        }

        if let url = targetURL {
            detectedMedia = nil
            addressText = url.absoluteString
            webView?.load(URLRequest(url: url))
        }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }
}

struct InAppBrowserView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var playerManager: MediaPlayerManager

    @Binding var selectedTab: AppTab
    @Binding var pendingExternalURL: String?

    @StateObject private var viewModel = BrowserViewModel()
    @State private var showDownloadOptionsDialog = false

    private let quickSites: [(name: String, icon: String, url: String)] = [
        ("TikTok", "music.quarternote.3", "https://www.tiktok.com"),
        ("Instagram", "camera.aperture", "https://www.instagram.com"),
        ("X", "sparkles", "https://x.com"),
        ("YouTube", "play.rectangle.fill", "https://m.youtube.com")
    ]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                CrimsonTheme.backgroundPrimary.ignoresSafeArea()

                VStack(spacing: 0) {
                    browserToolbar
                    if viewModel.isLoading {
                        ProgressView(value: max(0.08, viewModel.estimatedProgress))
                            .tint(CrimsonTheme.crimsonGlow)
                            .scaleEffect(x: 1, y: 0.7, anchor: .center)
                    }
                    quickBookmarksBar

                    WebViewContainer(viewModel: viewModel, initialURL: settings.browserHomeURL)
                        .ignoresSafeArea(edges: .bottom)
                }

                // زر عائم "تحميل بدون حقوق" عند اكتشاف فيديو مشغّل بالصفحة
                if let detected = viewModel.detectedMedia {
                    floatingCaptureButton(detected)
                        .padding(.bottom, playerManager.currentFileURL != nil ? 86 : 18)
                        .padding(.horizontal, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("المتصفح الذكي")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let pending = pendingExternalURL {
                    viewModel.loadInput(pending)
                    pendingExternalURL = nil
                }
            }
            .onChange(of: pendingExternalURL) { _, newValue in
                if let pending = newValue {
                    viewModel.loadInput(pending)
                    pendingExternalURL = nil
                }
            }
            .confirmationDialog(
                "اختر صيغة التحميل بدون علامة مائية",
                isPresented: $showDownloadOptionsDialog,
                titleVisibility: .visible
            ) {
                Button("تحميل فيديو بأعلى دقة (MP4)") {
                    triggerCapturedDownload(mediaType: .videoMP4)
                }
                Button("تحميل كملف صوتي (M4A)") {
                    triggerCapturedDownload(mediaType: .audioM4A)
                }
                Button("إلغاء", role: .cancel) {}
            }
        }
    }

    private var browserToolbar: some View {
        HStack(spacing: 8) {
            Button { viewModel.goBack() } label: {
                Image(systemName: "chevron.right")
                    .foregroundStyle(viewModel.canGoBack ? .white : CrimsonTheme.metallicMuted.opacity(0.4))
            }
            .disabled(!viewModel.canGoBack)

            Button { viewModel.goForward() } label: {
                Image(systemName: "chevron.left")
                    .foregroundStyle(viewModel.canGoForward ? .white : CrimsonTheme.metallicMuted.opacity(0.4))
            }
            .disabled(!viewModel.canGoForward)

            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.caption)
                    .foregroundStyle(CrimsonTheme.crimsonGlow)

                TextField("ابحث أو أدخل عنوان موقع...", text: $viewModel.addressText)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .environment(\.layoutDirection, .leftToRight)
                    .onSubmit {
                        viewModel.loadInput(viewModel.addressText)
                    }

                Button {
                    viewModel.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.bold())
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(CrimsonTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(CrimsonTheme.metallicStroke, lineWidth: 0.8)
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(CrimsonTheme.backgroundSecondary)
    }

    private var quickBookmarksBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickSites, id: \.name) { site in
                    Button {
                        viewModel.loadInput(site.url)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: site.icon)
                                .font(.caption2)
                                .foregroundStyle(CrimsonTheme.crimsonGlow)
                            Text(site.name)
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(CrimsonTheme.cardBackground))
                        .overlay(Capsule().stroke(CrimsonTheme.metallicStroke.opacity(0.7), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(CrimsonTheme.backgroundSecondary.opacity(0.95))
    }

    private func floatingCaptureButton(_ media: DetectedWebMedia) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("تم رصد فيديو قيد التشغيل")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                Text(media.pageTitle.isEmpty ? media.mediaURL : media.pageTitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                showDownloadOptionsDialog = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line.circle.fill")
                        .font(.headline)
                    Text("تحميل بدون حقوق")
                        .font(.subheadline.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule().fill(CrimsonTheme.crimsonGradient)
                )
                .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
                .shadow(color: CrimsonTheme.crimsonPrimary.opacity(0.65), radius: 10, y: 4)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(CrimsonTheme.elevatedSurface.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(CrimsonTheme.crimsonGlow, lineWidth: 1.3)
        )
        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
    }

    private func triggerCapturedDownload(mediaType: RequestedMediaType) {
        guard let media = viewModel.detectedMedia else { return }
        var headers: [String: String] = [
            "Referer": media.pageURL
        ]
        if !media.userAgent.isEmpty {
            headers["User-Agent"] = media.userAgent
        }
        if !media.cookies.isEmpty {
            headers["Cookie"] = media.cookies
        }

        // In Hybrid mode on social pages, pass pageURL to FastAPI yt-dlp for highest-res clean stream;
        // in Direct mode (or when a direct MP4 stream was captured and mode == .direct), download mediaURL directly!
        let useDirectCapturedStream = (settings.engineMode == .direct && media.isDirectStream)
        let targetLink = useDirectCapturedStream ? media.mediaURL : (settings.engineMode == .hybrid ? media.pageURL : media.mediaURL)

        Task {
            await downloadManager.startSmartDownload(
                rawURL: targetLink,
                mediaType: mediaType,
                quality: settings.preferredQuality,
                settings: settings,
                customHeaders: headers,
                forceDirect: useDirectCapturedStream
            )
            selectedTab = .downloader
        }
    }
}

// MARK: - WKWebView Representable + Video Sniffer JS

private struct WebViewContainer: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel
    let initialURL: String

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "videoSniffer")

        let snifferScript = WKUserScript(
            source: Self.videoDetectionJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        contentController.addUserScript(snifferScript)
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.06, alpha: 1)

        context.coordinator.bindObservers(to: webView)
        viewModel.webView = webView

        if let startURL = URL(string: initialURL) {
            webView.load(URLRequest(url: startURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static let videoDetectionJS = """
    (function() {
        if (window.__idaratVideoSnifferInstalled) return;
        window.__idaratVideoSnifferInstalled = true;

        var lastReported = "";

        function isSocialVideoPage(href) {
            return /tiktok\\.com\\/@[^/]+\\/video\\/|instagram\\.com\\/(reel|p)\\/|youtube\\.com\\/(watch|shorts)|youtu\\.be\\/|x\\.com\\/[^/]+\\/status\\/|twitter\\.com\\/[^/]+\\/status\\//i.test(href);
        }

        function notifySwift(src, isDirect) {
            var key = src + "|" + location.href;
            if (key === lastReported) return;
            lastReported = key;
            try {
                window.webkit.messageHandlers.videoSniffer.postMessage({
                    mediaURL: src,
                    pageURL: location.href,
                    pageTitle: document.title || "",
                    isDirectStream: !!isDirect,
                    cookies: document.cookie || "",
                    userAgent: navigator.userAgent || ""
                });
            } catch (e) {}
        }

        function inspectVideoElement(v) {
            if (!v) return;
            var src = v.currentSrc || v.src || "";
            if (!src) {
                var sourceEl = v.querySelector("source");
                if (sourceEl && sourceEl.src) src = sourceEl.src;
            }
            if (src && /^https?:\\/\\//i.test(src)) {
                notifySwift(src, true);
            } else if (src && /^blob:/i.test(src) && isSocialVideoPage(location.href)) {
                notifySwift(location.href, false);
            } else if (!v.paused && isSocialVideoPage(location.href)) {
                notifySwift(location.href, false);
            }
        }

        document.addEventListener("play", function(e) {
            if (e.target && e.target.tagName === "VIDEO") {
                inspectVideoElement(e.target);
            }
        }, true);

        document.addEventListener("loadedmetadata", function(e) {
            if (e.target && e.target.tagName === "VIDEO") {
                inspectVideoElement(e.target);
            }
        }, true);

        setInterval(function() {
            var videos = document.querySelectorAll("video");
            for (var i = 0; i < videos.length; i++) {
                var v = videos[i];
                if (!v.paused || v.readyState >= 2) {
                    inspectVideoElement(v);
                    break;
                }
            }
            if (videos.length === 0 && isSocialVideoPage(location.href)) {
                notifySwift(location.href, false);
            }
        }, 1800);
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let viewModel: BrowserViewModel
        private var observations: [NSKeyValueObservation] = []

        init(viewModel: BrowserViewModel) {
            self.viewModel = viewModel
        }

        func bindObservers(to webView: WKWebView) {
            observations = [
                webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor [weak self] in
                        self?.viewModel.estimatedProgress = wv.estimatedProgress
                    }
                },
                webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor [weak self] in
                        self?.viewModel.isLoading = wv.isLoading
                    }
                },
                webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor [weak self] in
                        self?.viewModel.canGoBack = wv.canGoBack
                    }
                },
                webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor [weak self] in
                        self?.viewModel.canGoForward = wv.canGoForward
                    }
                },
                webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                    Task { @MainActor [weak self] in
                        if let u = wv.url?.absoluteString {
                            self?.viewModel.addressText = u
                        }
                    }
                }
            ]
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                viewModel.detectedMedia = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                viewModel.currentPageTitle = webView.title ?? "المتصفح"
                if let urlStr = webView.url?.absoluteString {
                    viewModel.addressText = urlStr
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "videoSniffer",
                  let dict = message.body as? [String: Any],
                  let mediaURL = dict["mediaURL"] as? String,
                  let pageURL = dict["pageURL"] as? String else {
                return
            }
            let title = (dict["pageTitle"] as? String) ?? ""
            let isDirect = (dict["isDirectStream"] as? Bool) ?? false
            let cookies = (dict["cookies"] as? String) ?? ""
            let ua = (dict["userAgent"] as? String) ?? ""

            Task { @MainActor in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    viewModel.detectedMedia = DetectedWebMedia(
                        mediaURL: mediaURL,
                        pageURL: pageURL,
                        pageTitle: title,
                        isDirectStream: isDirect,
                        cookies: cookies,
                        userAgent: ua
                    )
                }
            }
        }
    }
}
