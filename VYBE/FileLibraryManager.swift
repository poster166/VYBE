@MainActor
final class FileLibraryManager {
    static let shared = FileLibraryManager()
    private let defaults = UserDefaults.standard
    private let snapshotKey = "vybe.library.snapshot.v2"
    private let pendingKey = "vybe.library.pending.v2"
    private let audioExtensions: Set<String> = ["mp3", "m4a", "mp4", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "wma", "ape", "wv", "dsf", "dff"]
    private var source: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var onChange: (() -> Void)?
    private var lastDeliveredIDs: [String] = []

    private var musicFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent("VYBE Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private init() {}

    func startWatching(onChange: @escaping () -> Void) {
        self.onChange = onChange
        armWatcher()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scanAndDeliverCurrent() }
        }
    }

    private func armWatcher() {
        source?.cancel()
        let fd = open(musicFolder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib, .extend], queue: .main)
        watcher.setEventHandler { [weak self] in
            guard let self else { return }
            self.debounce?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.scanAndDeliverCurrent()
                self.armWatcher()
            }
            self.debounce = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: item)
        }
        watcher.setCancelHandler { close(fd) }
        source = watcher
        watcher.resume()
    }

    private func scanAndDeliverCurrent() {
        if let onChange { onChange() }
    }

    func scanAndDeliver(to bridge: VYBEWebBridge) {
        let current = scanTracks()
        let old = defaults.dictionary(forKey: snapshotKey) as? [String: String] ?? [:]
        var next: [String: String] = [:]
        var pending = defaults.dictionary(forKey: pendingKey) as? [String: Data] ?? [:]
        let currentIDs = Set(current.map { $0["id"] ?? "" })
        for track in current {
            guard let id = track["id"], let url = track["url"] else { continue }
            let attrs = (try? FileManager.default.attributesOfItem(atPath: url))
            let fingerprint = "\((attrs?[.size] as? NSNumber)?.stringValue ?? "0")-\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            next[id] = fingerprint
            if old[id] != fingerprint || old[id] == nil {
                if let data = try? JSONSerialization.data(withJSONObject: track) { pending[id] = data }
            }
        }
        for id in old.keys where !currentIDs.contains(id) { pending[id] = Data("DELETE".utf8) }
        defaults.set(next, forKey: snapshotKey)
        defaults.set(pending, forKey: pendingKey)

        var upserts: [[String: String]] = []
        var deleted: [String] = []
        for (id, data) in pending {
            if String(data: data, encoding: .utf8) == "DELETE" { deleted.append(id) }
            else if let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] { upserts.append(object) }
        }
        lastDeliveredIDs = Array(pending.keys)
        bridge.send("applyFileChanges", payload: ["upserts": upserts, "deleted": deleted, "folder": "On My iPhone/VYBE/VYBE Music", "count": current.count])
    }

    func acknowledge(ids: [String]) {
        var pending = defaults.dictionary(forKey: pendingKey) as? [String: Data] ?? [:]
        ids.forEach { pending.removeValue(forKey: $0) }
        defaults.set(pending, forKey: pendingKey)
    }

    private func scanTracks() -> [[String: String]] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: musicFolder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var tracks: [[String: String]] = []
        for case let url as URL in enumerator {
            guard audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let relative = String(url.path.dropFirst(musicFolder.path.count + 1))
            let id = SHA256.hash(data: Data(relative.utf8)).map { String(format: "%02x", $0) }.joined()
            var title = url.deletingPathExtension().lastPathComponent
            var artist = "Unknown Artist"
            var album = ""
            var artwork = ""
            if let file = AudioFile(path: url.path), file.isValid {
                title = file.tag.title.isEmpty ? title : file.tag.title
                artist = file.tag.artist.isEmpty ? artist : file.tag.artist
                album = file.tag.album
                if let picture = file.pictures.first {
                    artwork = picture.data.base64EncodedString()
                }
            }
            tracks.append(["id": id, "title": title, "artist": artist, "album": album,
                           "url": url.path, "fileName": url.lastPathComponent,
                           "provider": "Local", "artwork": artwork])
        }
        return tracks.sorted { ($0["title"] ?? "").localizedCaseInsensitiveCompare($1["title"] ?? "") == .orderedAscending }
    }

    func updateMetadata(_ body: [String: Any], bridge: VYBEWebBridge) {
        guard let id = body["id"] as? String,
              let path = body["url"] as? String,
              let file = AudioFile(path: path), file.isValid else {
            bridge.send("metadataUpdateFailed", payload: ["id": body["id"] as? String ?? "", "message": "This audio file could not be opened for metadata editing."])
            return
        }
        file.tag.title = (body["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        file.tag.artist = (body["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        file.tag.album = (body["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let base64 = body["artwork"] as? String, !base64.isEmpty,
           let data = Data(base64Encoded: base64) {
            let mime = (body["artworkMime"] as? String) ?? "image/jpeg"
            file.setPictures([Picture(data: data, mimeType: mime, description: "VYBE cover", pictureType: .frontCover)])
        }
        do {
            try file.save()
            scanAndDeliver(to: bridge)
            bridge.send("metadataUpdated", payload: ["id": id, "title": body["title"] as? String ?? "", "artist": body["artist"] as? String ?? "", "album": body["album"] as? String ?? ""])
        } catch {
            bridge.send("metadataUpdateFailed", payload: ["id": id, "message": "The file could not save its tags: \(error.localizedDescription)"])
        }
    }
}
