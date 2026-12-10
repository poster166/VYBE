import Foundation
import AVFoundation
import MediaPlayer
import Observation
import UIKit
import CoreHaptics

@MainActor
@Observable
final class PlaybackManager: NSObject, AVAudioPlayerDelegate {
    static let shared = PlaybackManager()

    private var player: AVAudioPlayer?
    private var outgoingPlayer: AVAudioPlayer?
    private var crossfadeTimer: Timer?
    var onTrackEnded: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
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

    private override init() {
        super.init()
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
        commands.nextTrackCommand.isEnabled = true
        commands.previousTrackCommand.isEnabled = true
        commands.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.onTrackEnded?() }; return .success }
        commands.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.onPreviousTrack?() }; return .success }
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

    func play(url: URL, title: String, artist: String, artworkBase64: String? = nil, crossfadeDuration: Double = 0) {
        let oldPlayer = player
        meterTimer?.invalidate(); meterTimer = nil; lastPlaybackSampleAt = nil
        crossfadeTimer?.invalidate(); crossfadeTimer = nil
        outgoingPlayer?.stop(); outgoingPlayer = nil
        sleepTimer?.invalidate(); sleepTimer = nil
        configureAudioSession()
        currentTitle = title
        currentArtist = artist
        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.isMeteringEnabled = true
            audioPlayer.delegate = self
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
            if let oldPlayer, oldPlayer.isPlaying, crossfadeDuration > 0 {
                outgoingPlayer = oldPlayer
                audioPlayer.volume = 0
                audioPlayer.play()
                player = audioPlayer
                let steps = max(1, Int(crossfadeDuration / 0.05))
                var step = 0
                crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self, weak audioPlayer, weak oldPlayer] timer in
                    guard let self, let audioPlayer, let oldPlayer else { timer.invalidate(); return }
                    step += 1
                    let fraction = min(1, Double(step) / Double(steps))
                    audioPlayer.volume = Float(fraction)
                    oldPlayer.volume = Float(1 - fraction)
                    if fraction >= 1 { timer.invalidate(); oldPlayer.stop(); self.outgoingPlayer = nil; self.crossfadeTimer = nil }
                }
            } else {
                oldPlayer?.stop()
                audioPlayer.volume = 1
                audioPlayer.play()
                player = audioPlayer
            }
            isPlaying = true
            updateNowPlayingInfo()
            startMetering()
        } catch {
            print("VYBE playback error: \(error.localizedDescription)")
            isPlaying = false
        }
    }

    func audioPlayerDidFinishPlaying(_ finishedPlayer: AVAudioPlayer, successfully flag: Bool) {
        guard finishedPlayer === player else { return }
        meterTimer?.invalidate(); meterTimer = nil; isPlaying = false; lastPlaybackSampleAt = nil
        onAudioLevel?(0)
        onPlaybackProgress?(finishedPlayer.duration, finishedPlayer.duration, false)
        updateNowPlayingInfo()
        if flag { onTrackEnded?() }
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
        crossfadeTimer?.invalidate(); crossfadeTimer = nil
        outgoingPlayer?.stop(); outgoingPlayer = nil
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
