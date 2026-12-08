import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var security: SecurityManager
    @EnvironmentObject private var storage: FileStorageManager

    @State private var healthStatusText: String?
    @State private var isCheckingHealth: Bool = false
    @State private var isUpdatingYtDlp: Bool = false
    @State private var passcodeSheetMode: PasscodeMode?

    var body: some View {
        NavigationStack {
            ZStack {
                CrimsonTheme.backgroundPrimary.ignoresSafeArea()

                Form {
                    // 1. Engine Mode Section
                    Section {
                        Picker("وضع التحميل", selection: Binding(
                            get: { settings.engineMode },
                            set: { settings.engineMode = $0 }
                        )) {
                            ForEach(DownloadEngineMode.allCases) { mode in
                                Text(mode.arabicTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()

                        Text(settings.engineMode.arabicSubtitle)
                            .font(.caption)
                            .foregroundStyle(CrimsonTheme.metallicSilver)
                    } header: {
                        Text("محرك استخراج الوسائط")
                    }
                    .listRowBackground(CrimsonTheme.cardBackground)

                    // 2. Hybrid Backend Configuration
                    if settings.engineMode == .hybrid {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("رابط خادم FastAPI (محلي أو Cloudflare Tunnel)")
                                    .font(.caption.bold())
                                    .foregroundStyle(CrimsonTheme.metallicSilver)

                                TextField("http://192.168.8.30:8090", text: $settings.backendBaseURL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.URL)
                                    .environment(\.layoutDirection, .leftToRight)
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(CrimsonTheme.backgroundSecondary))
                            }

                            Toggle("تحويل تلقائي عبر الخادم عند حظر CDN", isOn: $settings.useServerFallback)
                                .tint(CrimsonTheme.crimsonGlow)

                            HStack(spacing: 12) {
                                Button {
                                    testBackendConnection()
                                } label: {
                                    HStack(spacing: 6) {
                                        if isCheckingHealth {
                                            ProgressView().tint(.white)
                                        } else {
                                            Image(systemName: "antenna.radiowaves.left.and.right")
                                        }
                                        Text("فحص الاتصال")
                                    }
                                }
                                .buttonStyle(CrimsonPrimaryButtonStyle(isCompact: true))
                                .disabled(isCheckingHealth)

                                Button {
                                    triggerYtDlpUpdate()
                                } label: {
                                    HStack(spacing: 6) {
                                        if isUpdatingYtDlp {
                                            ProgressView().tint(.white)
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                        }
                                        Text("تحديث yt-dlp")
                                    }
                                }
                                .buttonStyle(CrimsonPrimaryButtonStyle(isCompact: true))
                                .disabled(isUpdatingYtDlp)
                            }
                            .padding(.vertical, 4)

                            if let healthStatusText {
                                Text(healthStatusText)
                                    .font(.caption)
                                    .foregroundStyle(CrimsonTheme.metallicSilver)
                            }
                        } header: {
                            Text("إعدادات الخادم الشخصي (FastAPI + yt-dlp)")
                        }
                        .listRowBackground(CrimsonTheme.cardBackground)
                    }

                    // 3. Downloader & Browser Preferences
                    Section {
                        Toggle("الحفظ التلقائي في ألبوم «إدارة الملفات» بالصور", isOn: $settings.autoSaveToPhotosAlbum)
                            .tint(CrimsonTheme.crimsonGlow)

                        Toggle("اكتشاف الروابط تلقائياً من الحافظة", isOn: $settings.autoDetectClipboard)
                            .tint(CrimsonTheme.crimsonGlow)

                        Toggle("تصنيف الملفات في مجلدات (التنزيلات / الصوتيات / المستندات)", isOn: $settings.saveToDownloadsSubfolder)
                            .tint(CrimsonTheme.crimsonGlow)

                        Picker("الجودة الافتراضية", selection: Binding(
                            get: { settings.preferredQuality },
                            set: { settings.preferredQuality = $0 }
                        )) {
                            ForEach(PreferredVideoQuality.allCases) { q in
                                Text(q.title).tag(q)
                            }
                        }
                    } header: {
                        Text("خيارات التحميل وألبوم الصور")
                    } footer: {
                        Text("عند تفعيل الحفظ التلقائي، تُحفظ الفيديوهات والصور فوراً داخل ألبوم مستقل باسم «إدارة الملفات» في تطبيق الصور بالآيفون، بينما تُحفظ الصوتيات والمستندات في مجلداتها داخل «ملفاتي».")
                    }
                    .listRowBackground(CrimsonTheme.cardBackground)

                    // 4. Security & Biometrics (Passcode + Face ID)
                    Section {
                        if security.hasConfiguredPasscode {
                            Toggle("قفل التطبيق عند الفتح", isOn: Binding(
                                get: { security.isAppLockEnabled },
                                set: { security.setAppLockEnabled($0) }
                            ))
                            .tint(CrimsonTheme.crimsonGlow)

                            Toggle("تفعيل بصمة الوجه (Face ID)", isOn: Binding(
                                get: { security.isBiometricsEnabled },
                                set: { security.setBiometricsEnabled($0) }
                            ))
                            .tint(CrimsonTheme.crimsonGlow)

                            Button("تغيير الرمز السري") {
                                passcodeSheetMode = .createNew(enableAppLock: security.isAppLockEnabled) {}
                            }
                            .foregroundStyle(CrimsonTheme.metallicSilver)

                            Button("إلغاء الرمز السري وقفل المجلدات", role: .destructive) {
                                security.disablePasscode()
                                storage.notifyChanged()
                            }
                        } else {
                            Button {
                                passcodeSheetMode = .createNew(enableAppLock: true) {
                                    storage.notifyChanged()
                                }
                            } label: {
                                Label("إعداد رمز سري وتفعيل Face ID", systemImage: "faceid")
                                    .foregroundStyle(CrimsonTheme.crimsonGlow)
                            }
                        }
                    } header: {
                        Text("الحماية والخصوصية (Face ID)")
                    } footer: {
                        Text("يمكنك أيضاً قفل أي مجلد على حدة من قائمة خيارات المجلد داخل تبويب «ملفاتي».")
                    }
                    .listRowBackground(CrimsonTheme.cardBackground)

                    // 5. About Card
                    Section {
                        HStack {
                            Text("اسم التطبيق")
                            Spacer()
                            Text("إدارة الملفات")
                                .foregroundStyle(CrimsonTheme.metallicSilver)
                        }
                        HStack {
                            Text("الهوية البصرية")
                            Spacer()
                            Text("Crimson Moon • Arlecchino")
                                .foregroundStyle(CrimsonTheme.crimsonGlow)
                        }
                        HStack {
                            Text("التوافق")
                            Spacer()
                            Text("iOS 17+ • SideStore Ready")
                                .foregroundStyle(CrimsonTheme.metallicSilver)
                        }
                    } header: {
                        Text("حول التطبيق")
                    }
                    .listRowBackground(CrimsonTheme.cardBackground)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("الإعدادات")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $passcodeSheetMode) { mode in
                PasscodeLockView(mode: mode)
            }
        }
    }

    private func testBackendConnection() {
        isCheckingHealth = true
        healthStatusText = nil
        Task {
            do {
                let targetBase: String
                if let discovered = await ExtractorClient.shared.findReachableBackend(candidates: settings.candidateBackendURLs) {
                    targetBase = discovered
                    if settings.normalizedBackendURL != discovered {
                        settings.backendBaseURL = discovered
                    }
                } else {
                    targetBase = settings.normalizedBackendURL
                }
                let res = try await ExtractorClient.shared.checkHealth(backendBaseURL: targetBase)
                healthStatusText = "✅ متصل بنجاح (\(targetBase)) • إصدار yt-dlp: \(res.yt_dlp_version) • FFmpeg: \(res.ffmpeg_installed ? "متوفر" : "غير مثبت")"
            } catch {
                healthStatusText = "❌ \(error.localizedDescription)"
            }
            isCheckingHealth = false
        }
    }

    private func triggerYtDlpUpdate() {
        isUpdatingYtDlp = true
        healthStatusText = "جاري تحديث yt-dlp على الخادم..."
        Task {
            do {
                let res = try await ExtractorClient.shared.updateYtDlp(backendBaseURL: settings.normalizedBackendURL)
                healthStatusText = "✅ \(res.message)"
            } catch {
                healthStatusText = "❌ \(error.localizedDescription)"
            }
            isUpdatingYtDlp = false
        }
    }
}
