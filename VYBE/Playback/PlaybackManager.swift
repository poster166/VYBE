import Foundation
import AVFoundation
import MediaPlayer
import Observation
import UIKit
import CoreHaptics

@MainActor
@Observable
final class PlaybackManager {
    static let shared = PlaybackManager()

    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var hapticEngine: CHHapticEngine?
    private var remoteCommandsConfigured = false
    private var hapticsAvailable = false
    private var hapticsEnabled = false
    private var previousLevel = 0.0
    private var lastHapticTime = Date.distantPast
    private var sleepTimer: Timer?
    private var lastPlaybackSampleAt: Date?

    var onListeningTime: ((Double) -> Void)?
    var onAudioLevel: ((Double) -> Void)?
    var onPlaybackProgress: ((Double, Double, Bool) -> Void)?
    var isPlaying = false
    var currentTitle = "Choose something to play"
    var currentArtist = "Your library is waiting"
    var progress: Double = 0

    private init() {
        configureAudioSession()
        configureRemoteCommands()
        configureHaptics()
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

    private func configureHaptics() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        hapticsAvailable = true
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.hapticEngine?.start()
                }
            }
            try engine.start()
            hapticEngine = engine
        } catch {
            print("VYBE haptics unavailable: \(error.localizedDescription)")
        }
    }

    func setHapticsEnabled(_ enabled: Bool) {
        hapticsEnabled = enabled && hapticsAvailable
        if hapticsEnabled, hapticEngine == nil {
            configureHaptics()
        }
        if hapticsEnabled {
            try? hapticEngine?.start()
        }
    }

    private func playHaptic(intensity: Float) {
        guard hapticsEnabled, let hapticEngine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, max(0.15, intensity))),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.45)
            ],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try hapticEngine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            print("VYBE haptic pulse error: \(error.localizedDescription)")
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
        if let player {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func play(url: URL, title: String, artist: String, artworkBase64: String? = nil) {
        stop()
        configureAudioSession()
        currentTitle = title
        currentArtist = artist
        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.isMeteringEnabled = true
            audioPlayer.prepareToPlay()
            player = audioPlayer
            if let artworkBase64,
               let data = Data(base64Encoded: artworkBase64),
               let image = UIImage(data: data) {
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = [
                    MPMediaItemPropertyTitle: title,
                    MPMediaItemPropertyArtist: artist,
                    MPMediaItemPropertyArtwork: artwork
                ]
            }
            audioPlayer.play()
            isPlaying = true
            updateNowPlayingInfo()
            startMetering()
        } catch {
            print("VYBE playback error: \(error.localizedDescription)")
            isPlaying = false
        }
    }

    private func startMetering() {
        lastPlaybackSampleAt = Date()
        meterTimer?.invalidate()
        previousLevel = 0
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleAudio() }
        }
    }

    private func sampleAudio() {
        guard let player, player.isPlaying else {
            lastPlaybackSampleAt = nil
            onAudioLevel?(0)
            return
        }
        let now = Date()
        if let lastPlaybackSampleAt {
            let elapsed = min(2.0, max(0, now.timeIntervalSince(lastPlaybackSampleAt)))
            if elapsed > 0 { onListeningTime?(elapsed) }
        }
        lastPlaybackSampleAt = now
        player.updateMeters()
        let power = Double(player.averagePower(forChannel: 0))
        let level = min(1, max(0, pow(10, power / 20)))
        onAudioLevel?(level)

        let now = Date()
        let risingBeat = level > 0.30 && previousLevel < 0.18
        if risingBeat && now.timeIntervalSince(lastHapticTime) > 0.22 {
            playHaptic(intensity: Float(min(1, level * 1.8)))
            lastHapticTime = now
        }
        previousLevel = level
        progress = player.duration > 0 ? player.currentTime / player.duration : 0
        onPlaybackProgress?(player.currentTime, player.duration, player.isPlaying)
    }

    private func resume() {
        guard let player else { return }
        configureAudioSession()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
        startMetering()
    }

    private func pause() {
        player?.pause()
        meterTimer?.invalidate()
        meterTimer = nil
        lastPlaybackSampleAt = nil
        onAudioLevel?(0)
        isPlaying = false
        if let player { onPlaybackProgress?(player.currentTime, player.duration, false) }
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        guard let player, player.duration.isFinite, player.duration > 0 else { return }
        player.currentTime = min(max(0, seconds), player.duration)
        progress = player.currentTime / player.duration
        updateNowPlayingInfo()
        onPlaybackProgress?(player.currentTime, player.duration, player.isPlaying)
    }

    func togglePlayback() {
        guard player != nil else { return }
        isPlaying ? pause() : resume()
    }

    func scheduleSleepTimer(seconds: Double) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard seconds > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.pause()
                self?.sleepTimer = nil
            }
        }
    }

    func stop() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        meterTimer?.invalidate()
        meterTimer = nil
        lastPlaybackSampleAt = nil
        player?.stop()
        player = nil
        isPlaying = false
        progress = 0
        onAudioLevel?(0)
        onPlaybackProgress?(0, 0, false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
