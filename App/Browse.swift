import SwiftUI

struct Sleeve: View {
    let tracks: [Track]
    var preferEmbedded = false
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var library: Library
    @State private var image: UIImage?
    var body: some View {
        look.surface.aspectRatio(1,contentMode:.fit)
            .overlay {
                if let image { Image(uiImage:image).resizable().scaledToFill() }
                else {
                    LinearGradient(colors:[look.accent.opacity(0.24),.clear],startPoint:.topLeading,endPoint:.bottomTrailing)
                    Image(systemName:"music.note").font(.title).foregroundStyle(look.accent)
                }
            }.clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .task(id:tracks.first?.revision) {
                image = nil
                guard let root = library.root, let date = library.date else { return }
                let art = await Artwork.shared.load(tracks, root:root, stamp:date, preferEmbedded:preferEmbedded)
                if !Task.isCancelled { image = art }
            }
    }
}

struct AlbumTile: View {
    let album: Album
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        NavigationLink {
            AlbumView(album:album)
        } label: {
            VStack(alignment:.leading,spacing:4) {
                Sleeve(tracks:album.songs, preferEmbedded:album.preferEmbedded).padding(.bottom,3)
                Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(album.artist.isEmpty ? "\(album.songs.count) tracks" : album.artist)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { player.play(album.songs,root:library.root,stamp:library.date) } label: { Label("Play",systemImage:"play") }
            Button { player.playNext(album.songs,root:library.root,stamp:library.date) } label: {
                Label("Play next",systemImage:"text.line.first.and.arrowtriangle.forward")
            }
            Button { player.addToEnd(album.songs,root:library.root,stamp:library.date) } label: {
                Label("Add to end of queue",systemImage:"text.line.last.and.arrowtriangle.forward")
            }
        }
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    var letters: [Letter] = []
    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:140),spacing:14)],alignment:.leading,spacing:20) {
                    ForEach(albums) { album in AlbumTile(album:album) }
                }
                .padding(.leading)
                .padding(.trailing, letters.count > 1 ? 30 : 16)
                .padding(.vertical,8)
            }
            .overlay(alignment:.trailing) {
                if letters.count > 1 { LetterStrip(letters:letters) { reader.scrollTo($0,anchor:.top) }.padding(.trailing,2) }
            }
        }
    }
}

struct ArtistList: View {
    let artists: [Artist]
    let letters: [Letter]
    var body: some View {
        ScrollViewReader { reader in
            List(artists) { artist in
                NavigationLink { ArtistView(artist:artist) } label: {
                    HStack(spacing:12) {
                        Sleeve(tracks:artist.albums.first?.songs ?? [],preferEmbedded:artist.albums.first?.preferEmbedded ?? false)
                            .frame(width:46,height:46)
                        VStack(alignment:.leading,spacing:3) {
                            Text(artist.name).font(.body).lineLimit(1)
                            Text(artist.albums.count == 1 ? "1 album" : "\(artist.albums.count) albums")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .padding(.trailing, letters.count > 1 ? 14 : 0)
            }
            .listStyle(.plain)
            .scrollIndicators(letters.count > 1 ? .hidden : .automatic)
            .overlay(alignment:.trailing) {
                if letters.count > 1 { LetterStrip(letters:letters) { reader.scrollTo($0,anchor:.top) }.padding(.trailing,2) }
            }
        }
    }
}

struct ArtistView: View {
    let artist: Artist
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        VStack(spacing:10) {
            HStack {
                Button { player.play(artist.songs,root:library.root,stamp:library.date) }
                    label: { Label("Play",systemImage:"play.fill").frame(maxWidth:.infinity) }
                Button { player.play(artist.songs,root:library.root,stamp:library.date,shuffle:true) }
                    label: { Label("Shuffle",systemImage:"shuffle").frame(maxWidth:.infinity) }
            }.controlSize(.large).buttonStyle(.bordered).padding(.horizontal)
            AlbumGrid(albums:artist.albums)
        }
        .navigationTitle(artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .skinned()
    }
}

/// Shown in place of the albums when there's nothing to play.
struct EmptyLibrary: View {
    @EnvironmentObject private var library: Library
    @Binding var picker: Bool
    var body: some View {
        let away = library.awayCount > 0
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: away ? "externaldrive.badge.questionmark" : "music.note").font(.largeTitle).foregroundStyle(.secondary)
            Text(away ? "Your music isn’t connected" : "No music yet").font(.title3.bold())
            Text(away ? "Plug the drive back in, then try again. Your playlists are safe." : "Add a folder that has music in it, from this iPhone or a USB drive.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if away { Button("Try again") { library.rescan() }.buttonStyle(.borderedProminent).foregroundStyle(.black) }
            Button("Add a music folder") { picker = true }.buttonStyle(.bordered)
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Browser: View {
    @Binding var picker: Bool
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var albumResults: [Album] = []
    @AppStorage("searchShowsSongs") private var showSongs = false
    @State private var searching = false
    @State private var mode = 0
    private struct SearchKey: Hashable {
        let text: String
        let grouped: Bool
        let albums: Int
    }
    private var all: [Track] { library.catalogue.tracks }
    var body: some View {
        VStack(spacing:10) {
            if query.isEmpty {
                Picker("Show",selection:$mode) {
                    Text(library.shelf.titled ? "Albums" : "Folders").tag(0)
                    Text("Artists").tag(1)
                    Text("Newest").tag(2)
                    Text("Tracks").tag(3)
                }.pickerStyle(.segmented).padding(.horizontal)
            } else if !searching {
                Picker("Results",selection:$showSongs) {
                    Text("Albums · \(albumResults.count.formatted())").tag(false)
                    Text("Songs · \(results.count.formatted())").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal)
            }
            if library.scanning { ScanStatus().padding(.horizontal) }
            else if let done = library.titleProgress {
                AlbumProgress(done: done, total: all.count).padding(.horizontal)
            }
            content
        }
        // The tab already says Library, so the space goes to the albums.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .skinned()
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Button { player.play(all,root:library.root,stamp:library.date,shuffle:true) }
                label: { Label("Shuffle library",systemImage:"shuffle") }
            }
            if stage.wide && stage.spread == .albums {
                ToolbarItem(placement:.topBarTrailing) {
                    Button { stage.show(.split) } label: { Label("Show the player",systemImage:"rectangle.split.2x1") }
                }
            }
        }
        .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Artist, album or filename")
        .task(id: SearchKey(text: query, grouped: library.shelf.titled, albums: library.shelf.albums.count)) {
            guard !query.isEmpty else { results = []; albumResults = []; searching = false; return }
            searching = true
            let needle = query, catalog = library.catalogue, titles = library.titles, shelf = library.shelf
            do { try await Task.sleep(nanoseconds:200_000_000) } catch { return }
            let job = Task.detached(priority:.userInitiated) { () -> ([Track], [Album]) in
                let songs = catalog.matching(needle, titles: titles)
                return (songs, shelf.albums(for: needle, songs: songs))
            }
            let (songs, albums) = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
            guard !Task.isCancelled else { return }
            results = songs
            albumResults = albums
            searching = false
        }
    }
    @ViewBuilder private var content: some View {
        if !query.isEmpty {
            if searching { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
            else if results.isEmpty && albumResults.isEmpty { ContentUnavailableView.search(text:query) }
            else if showSongs { TrackList(songs:results) }
            else { AlbumGrid(albums:albumResults).id("found") }
        } else if all.isEmpty && !library.scanning {
            EmptyLibrary(picker:$picker)
        } else if mode == 3 {
            TrackList(songs:all)
        } else if library.shelf.albums.isEmpty {
            ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
        } else if mode == 1 {
            ArtistList(artists:library.shelf.artists,letters:library.shelf.artistLetters)
        } else if mode == 2 {
            AlbumGrid(albums:library.shelf.newest).id("newest")
        } else {
            AlbumGrid(albums:library.shelf.albums,letters:library.shelf.letters).id("albums")
        }
    }
}

struct SongMenu: View {
    let track: Track
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        let liked = library.favourites.contains(track.path)
        Button { player.playNext([track],root:library.root,stamp:library.date) } label: {
            Label("Play next",systemImage:"text.line.first.and.arrowtriangle.forward")
        }
        Button { player.addToEnd([track],root:library.root,stamp:library.date) } label: {
            Label("Add to end of queue",systemImage:"text.line.last.and.arrowtriangle.forward")
        }
        Button { library.star(track) } label: {
            Label(liked ? "Remove favourite" : "Favourite", systemImage:liked ? "heart.slash" : "heart")
        }
        if !library.lists.isEmpty {
            Menu("Playlists") {
                ForEach(library.lists) { list in
                    Button { library.toggle(track,in:list.id) } label: {
                        Label(list.name,systemImage:list.paths.contains(track.path) ? "checkmark.circle.fill" : "plus.circle")
                    }
                }
            }
        }
    }
}

struct SongRow: View {
    let song: Track
    let songs: [Track]
    private var albumName: String {
        guard let tag = library.titles?.byPath[song.path] else { return song.album }
        return TitleIndex.displayTitle(tag.title)
    }
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        HStack {
            Button { player.play(songs,start:song,root:library.root,stamp:library.date) } label: {
                HStack(spacing:12) {
                    Image(systemName: player.track?.id == song.id ? "waveform" : "music.note")
                        .foregroundStyle(player.track?.id == song.id ? look.accent : Color.secondary).frame(width:20)
                    VStack(alignment:.leading,spacing:4) {
                        Text(song.title).font(.body).lineLimit(2).multilineTextAlignment(.leading)
                        Text("\(albumName)  ·  \(song.format)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if library.favourites.contains(song.path) { Image(systemName:"heart.fill").foregroundStyle(look.accent).font(.caption) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { SongMenu(track:song) } label: { Image(systemName:"ellipsis").frame(width:38,height:44) }
                .accessibilityLabel("Options for \(song.title)")
        }
    }
}

struct TrackList: View {
    let songs: [Track]
    var body: some View {
        List(songs) { song in SongRow(song:song,songs:songs).listRowBackground(Color.clear) }
            .listStyle(.plain)
    }
}

struct AlbumView: View {
    let album: Album
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            VStack(spacing:12) {
                Sleeve(tracks:album.songs, preferEmbedded:album.preferEmbedded).frame(maxWidth:220).shadow(radius:12)
                Text(album.title).font(.title2.bold()).multilineTextAlignment(.center)
                if !album.artist.isEmpty { Text(album.artist).foregroundStyle(.secondary) }
                HStack {
                    Button { play(false) } label: { Label("Play",systemImage:"play.fill").frame(maxWidth:.infinity) }
                    Button { play(true) } label: { Label("Shuffle",systemImage:"shuffle").frame(maxWidth:.infinity) }
                }.controlSize(.large).buttonStyle(.bordered)
            }.frame(maxWidth:.infinity).padding(.vertical,12).listRowSeparator(.hidden).listRowBackground(Color.clear)
            ForEach(album.songs) { song in SongRow(song:song,songs:album.songs).listRowBackground(Color.clear) }
        }.listStyle(.plain).navigationBarTitleDisplayMode(.inline).skinned()
        // On an open iPhone Duo, choosing a cover brings in the player. Going back to all the covers closes the album.
        .onAppear { if stage.spread == .albums { stage.show(.split) } }
        .onChange(of:stage.spread) { _, next in if next == .albums && stage.wide { dismiss() } }
    }
    private func play(_ shuffle: Bool) {
        player.play(album.songs,root:library.root,stamp:library.date,shuffle:shuffle)
    }
}

struct Collections: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var look: Look
    @State private var adding = false
    @State private var name = ""
    var body: some View {
        List {
            NavigationLink { MixView(id:nil) } label: { Label("Favourites",systemImage:"heart.fill") }
                .listRowBackground(look.surface)
            Section {
                ForEach(library.lists) { list in
                    NavigationLink { MixView(id:list.id) } label: { Label(list.name,systemImage:"music.note.list") }
                }.onDelete { library.removeList($0) }
                Button { name = ""; adding = true } label: { Label("New playlist",systemImage:"plus.circle.fill") }
            } footer: { Text("Use ••• beside a song to add it to a playlist. Swipe left to delete a playlist. Songs stay in your music folder.") }
                .listRowBackground(look.surface)
        }
        .navigationTitle("Playlists")
        .skinned()
        .alert("New playlist",isPresented:$adding) {
            TextField("Name",text:$name)
            Button("Cancel",role:.cancel) {}
            Button("Create") { library.addList(name) }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }
}

struct MixView: View {
    let id: UUID?
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        let list = library.lists.first { $0.id == id }
        let paths = list?.paths ?? library.favourites.sorted()
        let songs = paths.compactMap { library.catalogue.byPath[$0] }
        VStack {
            if paths.count > songs.count {
                Text("\(paths.count - songs.count) not in your library right now").font(.caption).foregroundStyle(.secondary)
            }
            if songs.isEmpty { ContentUnavailableView("No songs yet",systemImage:"music.note.list") }
            else { TrackList(songs:songs) }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle(list?.name ?? "Favourites")
        .skinned()
        .toolbar {
            Button { player.play(songs,root:library.root,stamp:library.date,shuffle:true) }
            label: { Label("Shuffle",systemImage:"shuffle") }.disabled(songs.isEmpty)
        }
    }
}
