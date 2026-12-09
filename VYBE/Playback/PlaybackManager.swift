import Foundation
import AVFoundation
import Observation

@MainActor
@Observable
final class PlaybackManager {
    static let shared = PlaybackManager()
    private var player: AVPlayer?
    var isPlaying = false
    var currentTitle = "Choose something to play"
    var currentArtist = "Your library is waiting"
    var progress: Double = 0

    private init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func play(url: URL, title: String, artist: String) {
        player = AVPlayer(url: url)
        currentTitle = title
        currentArtist = artist
        player?.play()
        isPlaying = true
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
    }
}
