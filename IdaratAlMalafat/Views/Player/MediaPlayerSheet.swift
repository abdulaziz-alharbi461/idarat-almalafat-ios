import AVKit
import SwiftUI

struct MediaPlayerSheet: View {
    @EnvironmentObject private var playerManager: MediaPlayerManager
    @EnvironmentObject private var storageManager: FileStorageManager
    @Environment(\.dismiss) private var dismiss

    @State private var isDraggingSlider = false
    @State private var sliderValue: Double = 0
    @State private var toastMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                CrimsonTheme.backgroundPrimary.ignoresSafeArea()

                VStack(spacing: 22) {
                    mediaStage
                        .frame(maxWidth: .infinity)
                        .frame(height: playerManager.isVideoFile ? 290 : 240)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(CrimsonTheme.cardBorderGradient, lineWidth: 1)
                        )
                        .padding(.horizontal, 16)

                    // Title & Background Badge
                    VStack(spacing: 6) {
                        Text(playerManager.currentTitle)
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 20)

                        Label("يدعم التشغيل في الخلفية وشاشة القفل", systemImage: "airplayaudio")
                            .font(.caption2)
                            .foregroundStyle(CrimsonTheme.metallicSilver)
                    }

                    // Timeline Scrubber
                    VStack(spacing: 6) {
                        Slider(
                            value: Binding(
                                get: { isDraggingSlider ? sliderValue : playerManager.currentTime },
                                set: { newVal in
                                    sliderValue = newVal
                                    isDraggingSlider = true
                                }
                            ),
                            in: 0...max(1, playerManager.duration)
                        ) { editing in
                            if !editing {
                                playerManager.seek(to: sliderValue)
                                isDraggingSlider = false
                            }
                        }
                        .tint(CrimsonTheme.crimsonGlow)

                        HStack {
                            Text(formatSeconds(isDraggingSlider ? sliderValue : playerManager.currentTime))
                            Spacer()
                            Text(formatSeconds(playerManager.duration))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                    }
                    .padding(.horizontal, 22)
                    .environment(\.layoutDirection, .leftToRight)

                    // Transport Controls
                    HStack(spacing: 34) {
                        Button {
                            playerManager.skip(by: -15)
                        } label: {
                            Image(systemName: "gobackward.15")
                                .font(.title2)
                                .foregroundStyle(.white)
                        }

                        Button {
                            playerManager.togglePlayPause()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(CrimsonTheme.crimsonGradient)
                                    .frame(width: 68, height: 68)
                                    .shadow(color: CrimsonTheme.crimsonPrimary.opacity(0.6), radius: 12)
                                Image(systemName: playerManager.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title.bold())
                                    .foregroundStyle(.white)
                            }
                        }

                        Button {
                            playerManager.skip(by: 15)
                        } label: {
                            Image(systemName: "goforward.15")
                                .font(.title2)
                                .foregroundStyle(.white)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    // Speed Picker
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(playerManager.supportedRates, id: \.self) { rate in
                                let active = abs(playerManager.playbackRate - rate) < 0.01
                                Button {
                                    playerManager.setPlaybackRate(rate)
                                } label: {
                                    Text(String(format: "%gx", rate))
                                        .font(.caption.bold())
                                        .foregroundStyle(active ? .white : CrimsonTheme.metallicSilver)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule()
                                                .fill(active ? AnyShapeStyle(CrimsonTheme.crimsonGradient) : AnyShapeStyle(CrimsonTheme.cardBackground))
                                        )
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // Extra Tools: Extract Audio / Save to Photos / Share
                    if let fileURL = playerManager.currentFileURL {
                        HStack(spacing: 10) {
                            if playerManager.isVideoFile {
                                Button {
                                    Task {
                                        do {
                                            let out = try await playerManager.extractAudioToM4A(from: fileURL)
                                            showToast("تم حفظ الصوت: \(out.lastPathComponent)")
                                        } catch {
                                            showToast(error.localizedDescription)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if playerManager.isExtractingAudio {
                                            ProgressView().tint(.white)
                                        } else {
                                            Image(systemName: "waveform.circle.fill")
                                        }
                                        Text("استخراج كملف صوتي")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(CrimsonPrimaryButtonStyle(isCompact: true))
                                .disabled(playerManager.isExtractingAudio)
                            }

                            ShareLink(item: fileURL) {
                                Label("مشاركة", systemImage: "square.and.arrow.up")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(RoundedRectangle(cornerRadius: 12).fill(CrimsonTheme.cardBackground))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(CrimsonTheme.metallicStroke, lineWidth: 1))
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    Spacer()
                }
                .padding(.top, 12)
            }
            .navigationTitle("مشغل الوسائط")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("تصغير للخلفية") {
                        dismiss()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(CrimsonTheme.metallicSilver)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("إيقاف", role: .destructive) {
                        playerManager.stopAndDismiss()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(CrimsonTheme.crimsonGlow)
                }
            }
            .overlay(alignment: .top) {
                if let toastMessage {
                    Text(toastMessage)
                        .font(.footnote.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(CrimsonTheme.elevatedSurface))
                        .overlay(Capsule().stroke(CrimsonTheme.crimsonGlow, lineWidth: 1))
                        .padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder
    private var mediaStage: some View {
        if playerManager.isVideoFile {
            VideoPlayer(player: playerManager.player)
                .background(Color.black)
        } else {
            ZStack {
                CrimsonTheme.headerBannerGradient
                Circle()
                    .stroke(CrimsonTheme.crimsonPrimary.opacity(0.35), lineWidth: 18)
                    .frame(width: 150, height: 150)
                Circle()
                    .fill(CrimsonTheme.crimsonGradient)
                    .frame(width: 108, height: 108)
                    .shadow(color: CrimsonTheme.crimsonGlow.opacity(0.55), radius: 18)
                Image(systemName: "waveform")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }

    private func formatSeconds(_ value: Double) -> String {
        guard value.isFinite && value > 0 else { return "00:00" }
        let total = Int(value)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func showToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if toastMessage == msg {
                withAnimation { toastMessage = nil }
            }
        }
    }
}
