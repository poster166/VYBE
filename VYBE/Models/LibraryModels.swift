import Foundation
import SwiftData

@Model
final class Track {
    @Attribute(.unique) var id: UUID
    var title: String
    var artist: String
    var album: String
    var artworkData: Data?
    var localFileURL: URL?
    var dateAdded: Date

    init(title: String, artist: String, album: String = "", artworkData: Data? = nil, localFileURL: URL? = nil) {
        self.id = UUID()
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkData = artworkData
        self.localFileURL = localFileURL
        self.dateAdded = .now
    }
}

@Model
final class Playlist {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    @Relationship(deleteRule: .nullify) var tracks: [Track]

    init(name: String, tracks: [Track] = []) {
        self.id = UUID()
        self.name = name
        self.createdAt = .now
        self.tracks = tracks
    }
}
