import Foundation
import SwiftUI
import AVFoundation
import CryptoKit
import Darwin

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
            Task { @MainActor in self?.onChange?() }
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
                self.onChange?()
                self.armWatcher()
            }
            self.debounce = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: item)
        }
        watcher.setCancelHandler { close(fd) }
        source = watcher
        watcher.resume()
    }

    func scanAndDeliver(to bridge: VYBEWebBridge) {
        bridge.send("scanStarted", payload: ["folder": "On My iPhone/VYBE/VYBE Music"])
        let folder = musicFolder
        let allowedExtensions = audioExtensions
        Task { [weak self, weak bridge] in
            let current = await Task.detached(priority: .utility) {
                Self.scanTracks(in: folder, allowedExtensions: allowedExtensions)
            }.value
            guard let self, let bridge else { return }
            self.deliver(current, to: bridge)
        }
    }

    private func deliver(_ current: [[String: String]], to bridge: VYBEWebBridge) {
        let old = defaults.dictionary(forKey: snapshotKey) as? [String: String] ?? [:]
        let currentIDs = Set(current.compactMap { $0["id"] })
        let deleted = old.keys.filter { !currentIDs.contains($0) }
        var next: [String: String] = [:]
        for track in current {
            guard let id = track["id"], let path = track["url"] else { continue }
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            next[id] = "\((attrs?[.size] as? NSNumber)?.stringValue ?? "0")-\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        defaults.set(next, forKey: snapshotKey)
        bridge.send("applyFileChanges", payload: [
            "upserts": current,
            "deleted": deleted,
            "folder": "On My iPhone/VYBE/VYBE Music",
            "count": current.count
        ])
    }

    func importAudioFiles(_ urls: [URL]) -> (count: Int, error: String?) {
        var imported = 0
        var failures: [String] = []
        let allowed = audioExtensions
        for source in urls {
            guard allowed.contains(source.pathExtension.lowercased()) else {
                failures.append(source.lastPathComponent + " (unsupported format)")
                continue
            }
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            var destination = musicFolder.appendingPathComponent(source.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                let stem = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                var suffix = 2
                repeat {
                    destination = musicFolder.appendingPathComponent("\(stem) (\(suffix)).\(ext)")
                    suffix += 1
                } while FileManager.default.fileExists(atPath: destination.path)
            }
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                imported += 1
            } catch {
                failures.append(source.lastPathComponent + " (" + error.localizedDescription + ")")
            }
        }
        let message = failures.isEmpty ? nil : failures.joined(separator: ", ")
        return (imported, message)
    }

    func acknowledge(ids: [String]) {
        var pending = defaults.dictionary(forKey: pendingKey) as? [String: Data] ?? [:]
        ids.forEach { pending.removeValue(forKey: $0) }
        defaults.set(pending, forKey: pendingKey)
    }

    nonisolated private static func scanTracks(in folder: URL, allowedExtensions: Set<String>) -> [[String: String]] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var tracks: [[String: String]] = []
        for case let url as URL in enumerator {
            guard allowedExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let relative = String(url.path.dropFirst(folder.path.count + 1))
            let id = SHA256.hash(data: Data(relative.utf8)).map { String(format: "%02x", $0) }.joined()
            var title = url.deletingPathExtension().lastPathComponent
            var artist = "Unknown Artist"
            var album = ""
            var artwork = ""
            let asset = AVURLAsset(url: url)
            for item in asset.commonMetadata {
                guard let key = item.commonKey?.rawValue else { continue }
                if key == AVMetadataKey.commonKeyTitle.rawValue, let value = item.stringValue { title = value }
                if key == AVMetadataKey.commonKeyArtist.rawValue, let value = item.stringValue { artist = value }
                if key == AVMetadataKey.commonKeyAlbumName.rawValue, let value = item.stringValue { album = value }
                if key == AVMetadataKey.commonKeyArtwork.rawValue, let data = item.dataValue { artwork = data.base64EncodedString() }
            }
            tracks.append(["id": id, "title": title, "artist": artist, "album": album, "url": url.path,
                           "fileName": url.lastPathComponent, "provider": "Local", "artwork": artwork])
        }
        return tracks.sorted { ($0["title"] ?? "").localizedCaseInsensitiveCompare($1["title"] ?? "") == .orderedAscending }
    }

    func updateMetadata(_ body: [String: Any], bridge: VYBEWebBridge) {
        bridge.send("metadataUpdateFailed", payload: [
            "id": body["id"] as? String ?? "",
            "message": "Writing embedded audio tags is not available in this build yet. Your original audio file has not been changed."
        ])
    }
}
