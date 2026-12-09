import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import AVFoundation

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Playlist.createdAt, order: .reverse) private var playlists: [Playlist]
    @State private var selectedTab = 0
    @State private var showingImporter = false
    @State private var showingNewPlaylist = false
    @State private var playlistName = ""
    @State private var searchText = ""
    @State private var player = PlaybackManager.shared

    private let accent = Color(red: 0.68, green: 0.43, blue: 1.0)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case 0: home
                    case 1: search
                    case 2: charts
                    default: settings
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if player.currentTitle != "Choose something to play" {
                    miniPlayer
                }
                tabBar
            }
        }
        .tint(accent)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff], allowsMultipleSelection: true, onCompletion: importFiles)
        .alert("New playlist", isPresented: $showingNewPlaylist) {
            TextField("Playlist name", text: $playlistName)
            Button("Create") {
                let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { modelContext.insert(Playlist(name: name)); playlistName = "" }
            }
            Button("Cancel", role: .cancel) { playlistName = "" }
        }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hi Gautam,").font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                        Text("Ready for the vibe").font(.system(size: 30, weight: .bold, design: .rounded))
                    }
                    Spacer()
                    Image(systemName: "waveform").font(.title2).foregroundStyle(accent)
                }
                searchField
                HStack {
                    Text("Your playlists").font(.title2.bold())
                    Spacer()
                    Button { showingNewPlaylist = true } label: { Image(systemName: "plus").font(.headline) }
                }
                if playlists.isEmpty {
                    emptyCard(icon: "music.note.list", title: "Make it yours", detail: "Create a playlist or bring in music from Files.")
                } else {
                    ForEach(playlists) { list in
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)).frame(width: 54, height: 54)
                                .overlay(Image(systemName: "music.note.list").foregroundStyle(accent))
                            VStack(alignment: .leading) {
                                Text(list.name).font(.headline)
                                Text("\(list.tracks.count) songs").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(12).background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                Text("Start listening").font(.title2.bold())
                Button { showingImporter = true } label: {
                    Label("Import music from Files", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity).padding(17)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }
            }.padding(22)
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Search").font(.largeTitle.bold())
            searchField
            emptyCard(icon: "magnifyingglass", title: "Find your sound", detail: "Search your imported library here. Streaming sources can be connected in a later build.")
            Spacer()
        }.padding(22)
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Charts").font(.largeTitle.bold())
            emptyCard(icon: "chart.line.uptrend.xyaxis", title: "Your charts", detail: "Trending and new-release charts will appear when a supported music source is connected.")
            Spacer()
        }.padding(22)
    }

    private var settings: some View {
        List {
            Section("Personalization") {
                Label("Appearance · Dark", systemImage: "moon.stars")
                Label("Accent · Violet", systemImage: "paintpalette")
            }
            Section("Audio") {
                Label("Playback engine", systemImage: "waveform")
                Label("Local music library", systemImage: "folder")
            }
            Section {
                Text("VYBE · Your music. Your world.").foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Songs, artists, albums", text: $searchText)
                .textInputAutocapitalization(.never)
        }
        .padding(15).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
    }

    private var miniPlayer: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)).frame(width: 42, height: 42)
                .overlay(Image(systemName: "music.note").foregroundStyle(accent))
            VStack(alignment: .leading, spacing: 3) {
                Text(player.currentTitle).font(.subheadline.bold()).lineLimit(1)
                Text(player.currentArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { player.togglePlayback() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
            }
        }
        .padding(12).background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 15))
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tab(0, "house.fill", "Home")
            tab(1, "magnifyingglass", "Search")
            tab(2, "chart.bar.fill", "Charts")
            tab(3, "gearshape.fill", "Settings")
        }
        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 6)
        .background(.black)
    }

    private func tab(_ index: Int, _ icon: String, _ title: String) -> some View {
        Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { selectedTab = index } } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                if selectedTab == index {
                    Text(title).font(.system(size: 13, weight: .semibold)).transition(.opacity.combined(with: .scale))
                }
            }
            .foregroundStyle(selectedTab == index ? accent : .white.opacity(0.48))
            .frame(maxWidth: .infinity).frame(height: 42)
            .background(selectedTab == index ? accent.opacity(0.14) : .clear, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func emptyCard(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(accent)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(26)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            let asset = AVURLAsset(url: url)
            let title = url.deletingPathExtension().lastPathComponent
            modelContext.insert(Track(title: title, artist: "Unknown Artist", album: "", localFileURL: url))
            _ = asset
        }
    }
}
