import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

@MainActor
final class MediaPlayerManager: ObservableObject {
    static let shared = MediaPlayerManager()

    @Published var currentFileURL: URL?
    @Published var currentTitle: String = ""
    @Published var isVideoFile: Bool = false
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Float = 1.0
    @Published var isPresentingFullPlayer: Bool = false
    @Published var isExtractingAudio: Bool = false
    @Published var extractionStatusMessage: String?

    let supportedRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    private(set) var player: AVPlayer = AVPlayer()
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var remoteCommandsConfigured = false

    private init() {
        configureAudioSession()
        configureRemoteCommandsIfNeeded()
    }

    func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            // Audio session activation may retry when playback starts
        }
    }

    func playFile(url: URL, presentSheet: Bool = true) {
        configureAudioSession()

        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObs = endObserver {
            NotificationCenter.default.removeObserver(endObs)
            endObserver = nil
        }

        let category = FileCategory.detect(for: url, isDirectory: false)
        currentFileURL = url
        currentTitle = url.deletingPathExtension().lastPathComponent
        isVideoFile = (category == .video)
        currentTime = 0
        duration = 0

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        if presentSheet {
            isPresentingFullPlayer = true
        }

        Task {
            let asset = AVURLAsset(url: url)
            if let cmDuration = try? await asset.load(.duration) {
                let seconds = CMTimeGetSeconds(cmDuration)
                if seconds.isFinite && seconds > 0 {
                    self.duration = seconds
                    self.updateNowPlayingInfo()
                }
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let secs = CMTimeGetSeconds(time)
                if secs.isFinite {
                    self.currentTime = secs
                }
                if let itemDur = self.player.currentItem?.duration {
                    let total = CMTimeGetSeconds(itemDur)
                    if total.isFinite && total > 0 {
                        self.duration = total
                    }
                }
                self.isPlaying = self.player.timeControlStatus == .playing
                self.updateNowPlayingInfo()
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.player.seek(to: .zero)
                self.currentTime = 0
                self.updateNowPlayingInfo()
            }
        }

        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            configureAudioSession()
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlayingInfo()
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player.rate = rate
        }
        updateNowPlayingInfo()
    }

    func stopAndDismiss() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        isPresentingFullPlayer = false
        currentFileURL = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Lock Screen & Control Center

    private func configureRemoteCommandsIfNeeded() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.togglePlayPause()
            }
            return .success
        }

        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [15]
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.skip(by: 15)
            }
            return .success
        }

        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.skip(by: -15)
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.seek(to: posEvent.positionTime)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard currentFileURL != nil else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTitle,
            MPMediaItemPropertyArtist: "إدارة الملفات",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0
        ]
        if let appIcon = UIImage(named: "AppIcon") {
            let artwork = MPMediaItemArtwork(boundsSize: appIcon.size) { _ in appIcon }
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Local Audio Extraction (Video -> M4A)

    func extractAudioToM4A(from videoURL: URL, outputDirectory: URL? = nil) async throws -> URL {
        isExtractingAudio = true
        defer { isExtractingAudio = false }

        let asset = AVURLAsset(url: videoURL)
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "AudioExtract", code: 1, userInfo: [NSLocalizedDescriptionKey: "تعذر تهيئة محرك استخراج الصوت لهذا المقطع."])
        }

        let targetDir = outputDirectory ?? FileStorageManager.shared.audioDirectory
        let baseName = videoURL.deletingPathExtension().lastPathComponent
        let proposedOutput = targetDir.appendingPathComponent("\(baseName).m4a")
        let outputURL = FileStorageManager.shared.uniqueDestinationURL(for: proposedOutput)

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .m4a
        exportSession.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously {
                continuation.resume()
            }
        }

        switch exportSession.status {
        case .completed:
            FileStorageManager.shared.notifyChanged()
            extractionStatusMessage = "تم استخراج الصوت وحفظه في «الصوتيات»: \(outputURL.lastPathComponent)"
            return outputURL
        default:
            let reason = exportSession.error?.localizedDescription ?? "فشل تصدير المسار الصوتي."
            throw NSError(domain: "AudioExtract", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }
}
