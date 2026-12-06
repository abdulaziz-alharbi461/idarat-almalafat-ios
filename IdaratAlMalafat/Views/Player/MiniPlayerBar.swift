import SwiftUI

struct MiniPlayerBar: View {
    @EnvironmentObject private var playerManager: MediaPlayerManager

    var body: some View {
        if playerManager.currentFileURL != nil {
            HStack(spacing: 12) {
                Button {
                    playerManager.isPresentingFullPlayer = true
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(CrimsonTheme.crimsonGradient)
                                .frame(width: 38, height: 38)
                            Image(systemName: playerManager.isVideoFile ? "film.fill" : "waveform")
                                .foregroundStyle(.white)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(playerManager.currentTitle)
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("قيد التشغيل • اضغط للتكبير")
                                .font(.caption2)
                                .foregroundStyle(CrimsonTheme.metallicSilver)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    playerManager.togglePlayPause()
                } label: {
                    Image(systemName: playerManager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(CrimsonTheme.crimsonGlow)
                }

                Button {
                    playerManager.stopAndDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(CrimsonTheme.metallicMuted)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(CrimsonTheme.elevatedSurface.opacity(0.98))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(CrimsonTheme.cardBorderGradient, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            .padding(.horizontal, 12)
        }
    }
}
