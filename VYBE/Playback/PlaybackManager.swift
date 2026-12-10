import Foundation
import AVFoundation
import MediaPlayer
import Observation
import UIKit

@MainActor
@Observable
final class PlaybackManager {
    static let shared = PlaybackManager()

    private var player: AVPlayer?
    private var remoteCommandsConfigured = false
    var isPlaying = false
    var currentTitle = "Choose something to play"
    var currentArtist = "Your library is waiting"
    var progress: Double = 0

    private init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            print("VYBE audio session error: \(error.localizedDescription)")
        }
    }

    private func configureRemoteCommands() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = true
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayback() }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTitle,
            MPMediaItemPropertyArtist: currentArtist,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let item = player?.currentItem {
            let duration = item.duration.seconds
            if duration.isFinite && duration > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = duration
            }
            let elapsed = player?.currentTime().seconds ?? 0
            if elapsed.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func play(url: URL, title: String, artist: String, artworkBase64: String? = nil) {
        configureAudioSession()
        currentTitle = title
        currentArtist = artist
        let asset = AVURLAsset(url: url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        if let artworkBase64,
           let data = Data(base64Encoded: artworkBase64),
           let image = UIImage(data: data) {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [
                MPMediaItemPropertyTitle: title,
                MPMediaItemPropertyArtist: artist,
                MPMediaItemPropertyArtwork: artwork
            ]
        } else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
        player?.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func resume() {
        guard let player else { return }
        configureAudioSession()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func pause() {
        player?.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func togglePlayback() {
        guard player != nil else { return }
        isPlaying ? pause() : resume()
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
