import Foundation
import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers
import CryptoKit
import Darwin
import Speech

@MainActor
final class VYBEWebBridge: ObservableObject {
    weak var webView: WKWebView?
    var sync: (() -> Void)?
    var play: ((String, String, String, String, Double) -> Void)?
    var toggle: (() -> Void)?
    var setHaptics: ((Bool) -> Void)?
    var seek: ((Double) -> Void)?
    var setSleepTimer: ((Double) -> Void)?
    var editMetadata: (([String: Any]) -> Void)?
    var syncLyrics: (([String: Any]) -> Void)?

    func send(_ function: String, payload: Any) {
        guard let webView else {
            reportBridgeError("Web view is not available.")
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed]),
              let json = String(data: data, encoding: .utf8) else {
            reportBridgeError("Could not encode the music library response.")
            return
        }
        let script = "if (window.VYBE && typeof window.VYBE.\(function) === 'function') { window.VYBE.\(function)(\(json)); } else { throw new Error('VYBE JavaScript callback \\\(function) is unavailable'); }"
        webView.evaluateJavaScript(script) { _, error in
            guard let error else { return }
            let message = "Library sync failed: " + error.localizedDescription
            let escaped = message.replacingOccurrences(of: "\\\\", with: "\\\\\\\\").replacingOccurrences(of: "'", with: "\\\\'")
            webView.evaluateJavaScript("['syncStatus','settingsSyncStatus'].forEach(id => { const el=document.getElementById(id); if(el) el.textContent='\\(escaped)'; });")
        }
    }

    private func reportBridgeError(_ message: String) {
        let escaped = message.replacingOccurrences(of: "'", with: "\\\\'")
        webView?.evaluateJavaScript("['syncStatus','settingsSyncStatus'].forEach(id => { const el=document.getElementById(id); if(el) el.textContent='\\(escaped)'; });")
    }
}

struct VYBEWebView: UIViewRepresentable {
    @ObservedObject var bridge: VYBEWebBridge
    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        ["syncLibrary", "webReady", "syncAck", "playTrack", "togglePlayback", "setHapticsEnabled", "seekPlayback", "setSleepTimer", "updateMetadata", "importLyrics", "syncLyrics", "importMusic"].forEach {
            content.add(context.coordinator, name: $0)
        }
        let config = WKWebViewConfiguration()
        config.userContentController = content
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 8/255, green: 7/255, blue: 13/255, alpha: 1)
        view.scrollView.backgroundColor = view.backgroundColor
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.contentInset = .zero
        view.scrollView.scrollIndicatorInsets = .zero
        view.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        bridge.webView = view
        if let file = Bundle.main.url(forResource: "index", withExtension: "html") {
            view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let bridge: VYBEWebBridge
        var lyricsPicker: LyricsDocumentPicker?
        var musicPicker: MusicDocumentPicker?
        init(bridge: VYBEWebBridge) { self.bridge = bridge }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "syncLibrary": bridge.sync?()
            case "webReady": bridge.sync?()
            case "importMusic":
                guard let webView = bridge.webView else { return }
                let picker = MusicDocumentPicker { [weak bridge] count, error in
                    bridge?.send("musicImportResult", payload: ["count": count, "error": error ?? ""])
                    bridge?.sync?()
                }
                musicPicker = picker
                picker.present(from: webView)
            case "syncAck":
                if let body = message.body as? [String: Any] {
                    FileLibraryManager.shared.acknowledge(ids: body["ids"] as? [String] ?? [])
                }
            case "togglePlayback": bridge.toggle?()
            case "seekPlayback":
                if let body = message.body as? [String: Any], let seconds = body["seconds"] as? Double {
                    bridge.seek?(seconds)
                }
            case "setSleepTimer":
                if let body = message.body as? [String: Any], let seconds = body["seconds"] as? Double {
                    bridge.setSleepTimer?(seconds)
                }
            case "setHapticsEnabled":
                if let body = message.body as? [String: Any] {
                    bridge.setHaptics?(body["enabled"] as? Bool ?? false)
                }
            case "playTrack":
                guard let body = message.body as? [String: Any],
                      let url = body["url"] as? String,
                      let title = body["title"] as? String else { return }
                bridge.play?(url, title, body["artist"] as? String ?? "Unknown Artist", body["artwork"] as? String ?? "", body["crossfade"] as? Double ?? 0)
            case "updateMetadata":
                if let body = message.body as? [String: Any] { bridge.editMetadata?(body) }
            case "importLyrics":
                guard let body = message.body as? [String: Any], let id = body["id"] as? String,
                      let webView = bridge.webView else { return }
                let picker = LyricsDocumentPicker { [weak bridge] text in
                    bridge?.send("lyricsFileImported", payload: ["id": id, "text": text])
                }
                lyricsPicker = picker
                picker.present(from: webView)
            case "syncLyrics":
                if let body = message.body as? [String: Any] { bridge.syncLyrics?(body) }
            default: break
            }
        }
    }
}

struct VYBEWebRoot: View {
    @StateObject private var bridge = VYBEWebBridge()

    var body: some View {
        VYBEWebView(bridge: bridge)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .all)
            .background(Color(red: 8/255, green: 7/255, blue: 13/255))
            .onAppear {
                let library = FileLibraryManager.shared
                bridge.sync = { library.scanAndDeliver(to: bridge) }
                bridge.toggle = { PlaybackManager.shared.togglePlayback() }
                bridge.setHaptics = { PlaybackManager.shared.setHapticsEnabled($0) }
                bridge.seek = { PlaybackManager.shared.seek(to: $0) }
                bridge.setSleepTimer = { PlaybackManager.shared.scheduleSleepTimer(seconds: $0) }
                PlaybackManager.shared.onListeningTime = { [weak bridge] seconds in
                    bridge?.send("listeningTime", payload: ["seconds": seconds])
                }
                PlaybackManager.shared.onPlaybackProgress = { [weak bridge] current, duration, playing in
                    bridge?.send("playbackProgress", payload: ["current": current, "duration": duration, "playing": playing])
                }
                PlaybackManager.shared.onAudioLevel = { [weak bridge] level in
                    bridge?.send("audioLevel", payload: ["level": level])
                }
                bridge.play = { path, title, artist, artwork, crossfade in
                    PlaybackManager.shared.play(url: URL(fileURLWithPath: path), title: title, artist: artist, artworkBase64: artwork.isEmpty ? nil : artwork, crossfadeDuration: crossfade)
                }
                PlaybackManager.shared.onTrackEnded = { [weak bridge] in bridge?.send("trackEnded", payload: [:]) }
                PlaybackManager.shared.onPreviousTrack = { [weak bridge] in bridge?.send("previousTrack", payload: [:]) }
                bridge.editMetadata = { body in
                    library.updateMetadata(body, bridge: bridge)
                }
                bridge.syncLyrics = { body in
                    guard let id = body["id"] as? String,
                          let path = body["url"] as? String,
                          let lyrics = body["lyrics"] as? String else { return }
                    LyricsSyncManager.shared.synchronize(trackID: id, audioURL: URL(fileURLWithPath: path), lyrics: lyrics) { result in
                        bridge.send("lyricsSyncResult", payload: result)
                    }
                }
                library.startWatching { [weak bridge] in
                    guard let bridge else { return }
                    library.scanAndDeliver(to: bridge)
                }
            }
    }
}



final class LyricsDocumentPicker: NSObject, UIDocumentPickerDelegate {
    private let completion: (String) -> Void
    init(completion: @escaping (String) -> Void) { self.completion = completion }
    func present(from webView: WKWebView) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText, .text], asCopy: true)
        picker.delegate = self
        webView.window?.rootViewController?.present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return }
        completion(text)
    }
}

 
final class MusicDocumentPicker: NSObject, UIDocumentPickerDelegate {
    private let completion: (Int, String?) -> Void
    init(completion: @escaping (Int, String?) -> Void) { self.completion = completion }
    func present(from webView: WKWebView) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        webView.window?.rootViewController?.present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let result = FileLibraryManager.shared.importAudioFiles(urls)
        completion(result.count, result.error)
    }
}
