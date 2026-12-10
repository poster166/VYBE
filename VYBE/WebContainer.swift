import SwiftUI
import WebKit
import UniformTypeIdentifiers

@MainActor
final class VYBEWebBridge: ObservableObject {
    weak var webView: WKWebView?
    var requestImport: (() -> Void)?
    var play: ((String, String, String, [String: String]) -> Void)?
    var toggle: (() -> Void)?

    func receiveImported(_ tracks: [[String: String]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: tracks),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.VYBE.addImportedTracks(\(json))")
    }
}

struct VYBEWebView: UIViewRepresentable {
    @ObservedObject var bridge: VYBEWebBridge

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    func makeUIView(context: Context) -> WKWebView {
        let content = WKUserContentController()
        content.add(context.coordinator, name: "importAudio")
        content.add(context.coordinator, name: "playTrack")
        content.add(context.coordinator, name: "togglePlayback")
        let config = WKWebViewConfiguration()
        config.userContentController = content
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 8/255, green: 7/255, blue: 13/255, alpha: 1)
        view.scrollView.backgroundColor = view.backgroundColor
        bridge.webView = view
        if let file = Bundle.main.url(forResource: "index", withExtension: "html") {
            view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let bridge: VYBEWebBridge
        init(bridge: VYBEWebBridge) { self.bridge = bridge }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "importAudio": bridge.requestImport?()
            case "togglePlayback": bridge.toggle?()
            case "playTrack":
                guard let body = message.body as? [String: Any],
                      let url = body["url"] as? String,
                      let title = body["title"] as? String else { return }
                let artist = body["artist"] as? String ?? "Unknown Artist"
                let headers = body["headers"] as? [String: String] ?? [:]
                bridge.play?(url, title, artist, headers)
            default: break
            }
        }
    }
}

struct VYBEWebRoot: View {
    @StateObject private var bridge = VYBEWebBridge()
    @State private var showingImporter = false

    var body: some View {
        VYBEWebView(bridge: bridge)
            .ignoresSafeArea()
            .background(Color.black)
            .fileImporter(isPresented: $showingImporter,
                          allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff],
                          allowsMultipleSelection: true,
                          onCompletion: importFiles)
            .onAppear {
                bridge.requestImport = { showingImporter = true }
                bridge.toggle = { PlaybackManager.shared.togglePlayback() }
                bridge.play = { path, title, artist, headers in
                    let url = URL(string: path).flatMap { $0.scheme == "https" || $0.scheme == "http" ? $0 : nil }
                        ?? URL(fileURLWithPath: path)
                    PlaybackManager.shared.play(url: url, title: title, artist: artist, headers: headers)
                }
            }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VYBEAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var imported: [[String: String]] = []
        for source in urls {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            let id = UUID().uuidString
            let ext = source.pathExtension.isEmpty ? "audio" : source.pathExtension
            let destination = folder.appendingPathComponent("\(id).\(ext)")
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: source, to: destination)
                imported.append([
                    "id": id,
                    "title": source.deletingPathExtension().lastPathComponent,
                    "artist": "Unknown Artist",
                    "album": "",
                    "url": destination.path
                ])
            } catch {
                print("VYBE import failed: \(error.localizedDescription)")
            }
        }
        bridge.receiveImported(imported)
    }
}
