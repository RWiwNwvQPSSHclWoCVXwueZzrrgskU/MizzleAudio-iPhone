import SwiftUI

struct Sleeve: View {
    let tracks: [Track]
    var preferEmbedded = false
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var library: Library
    @State private var image: UIImage?
    @State private var shown: String?
    var body: some View {
        look.surface.aspectRatio(1,contentMode:.fit)
            .overlay {
                if let image { Image(uiImage:image).resizable().scaledToFill() }
                else {
                    LinearGradient(colors:[look.accent.opacity(0.24),.clear],startPoint:.topLeading,endPoint:.bottomTrailing)
                    Image(systemName:"music.note").font(.title).foregroundStyle(look.accent)
                }
            }.clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .task(id:"\(library.pictures)|\(tracks.first?.revision ?? "")") {
                if shown != tracks.first?.revision { image = nil }
                shown = tracks.first?.revision
                guard let root = library.root, let date = library.date else { return }
                let art = await Artwork.shared.load(tracks, root:root, stamp:date, preferEmbedded:preferEmbedded)
                if !Task.isCancelled && (art != nil || !root.mac) { image = art }
            }
    }
}

struct AlbumTile: View {
    @EnvironmentObject private var stage: Stage
    let album: Album
    var across = 2
    private var small: Bool { across == 3 }
    private var count: String { album.songs.count == 1 ? "1 song" : "\(album.songs.count) songs" }
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var keeper: Keeper
    var body: some View {
        Group {
            if stage.picking {
                Button { stage.picks.toggle(album) } label: { face }.accessibilityAddTraits(stage.picks.has(album) ? .isSelected : [])
            } else { NavigationLink(value:Stop.album(album)) { face } }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { stage.picking = true; stage.picks.add([album]) } label: { Label("Select albums",systemImage:"checkmark.circle") }
            Button { player.play(album.songs,root:library.root,stamp:library.date) } label: { Label("Play",systemImage:"play") }
            Button { player.playNext(album.songs,root:library.root,stamp:library.date) } label: {
                Label("Play next",systemImage:"text.line.first.and.arrowtriangle.forward")
            }
            Button { player.addToEnd(album.songs,root:library.root,stamp:library.date) } label: {
                Label("Add to end of queue",systemImage:"text.line.last.and.arrowtriangle.forward")
            }
            Button { stage.adding = Adding(songs:album.songs,name:album.title) } label: { Label("Add to playlist…",systemImage:"text.badge.plus") }
            if let root = library.root, root.mac {
                if keeper.stage(album.songs) == .none {
                    Button { keeper.keep(album.songs,root:root) } label: { Label("Keep on this iPhone",systemImage:"arrow.down.circle") }
                } else {
                    Button(role:.destructive) { keeper.remove(album.songs) } label: { Label("Take off this iPhone",systemImage:"minus.circle") }
                }
            }
        }
    }
    private var tick: some View {
        let on = stage.picks.has(album)
        return Image(systemName:on ? "checkmark.circle.fill" : "circle").font(small ? .title3 : .title2).symbolRenderingMode(.palette)
            .foregroundStyle(Color.white,Color.blue).shadow(radius:3)
    }
    /// Kept here, or how much of it has arrived so far.
    @ViewBuilder private var badge: some View {
        if library.showsMac && !keeper.isEmpty {
            switch keeper.stage(album.songs) {
            case .all:
                // A white arrow on a dark circle, so it shows on pale covers too.
                Image(systemName:"arrow.down.circle.fill").font(small ? .caption : .body).symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white,Color.black.opacity(0.7))
                    .shadow(radius:3).accessibilityLabel("Kept on this iPhone")
            case .some(let done, let all) where keeper.copying.isGoing:
                Text("\(done)/\(all)").font(.caption2.bold().monospacedDigit()).foregroundStyle(Color.white)
                    .padding(.horizontal,7).padding(.vertical,3).background(Color.black.opacity(0.7),in:Capsule())
                    .accessibilityLabel("\(done) of \(all) songs copied")
            default: EmptyView()
            }
        }
    }
    @ViewBuilder private var face: some View {
            if across == 1 {
                HStack(spacing:14) {
                    if stage.picking { tick }
                    Sleeve(tracks:album.songs, preferEmbedded:album.preferEmbedded).frame(width:58,height:58)
                    VStack(alignment:.leading,spacing:4) {
                        Text(album.title).font(.body.weight(.semibold)).lineLimit(1)
                        Text(album.artist.isEmpty ? count : "\(album.artist) · \(count)")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:0)
                    badge
                }.contentShape(Rectangle())
            } else {
            VStack(alignment:.leading,spacing:4) {
                Sleeve(tracks:album.songs, preferEmbedded:album.preferEmbedded)
                    .overlay(alignment:.bottomTrailing) { badge.padding(7) }
                    .overlay(alignment:.topTrailing) { if stage.picking { tick.padding(7) } }
                    .padding(.bottom,3)
                Text(album.title).font(small ? .caption.weight(.semibold) : .subheadline.weight(.semibold)).lineLimit(1)
                Text(album.artist.isEmpty ? "\(album.songs.count) tracks" : album.artist)
                    .font(small ? .caption2 : .caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            }
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    var letters: [Letter] = []
    @EnvironmentObject private var stage: Stage
    @AppStorage("albumsAcross") private var across = 2
    private var columns: [GridItem] {
        let gap: CGFloat = across == 3 ? 10 : (across == 1 ? 24 : 14)
        // All the covers on an open iPhone Duo: as many as fit, in the size chosen.
        if stage.wide && stage.spread == .albums { return [GridItem(.adaptive(minimum:across == 3 ? 100 : (across == 1 ? 280 : 140)),spacing:gap)] }
        return Array(repeating:GridItem(.flexible(),spacing:gap),count:min(max(across,1),3))
    }
    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                if stage.picking && !albums.isEmpty {
                    let every = albums.allSatisfy { stage.picks.has($0) }
                    Button { if every { stage.picks.drop(albums) } else { stage.picks.add(albums) } } label: {
                        Label(every ? "Select none of these" : "Select all \(albums.count.formatted()) here",systemImage:every ? "circle" : "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium)).frame(maxWidth:.infinity).frame(height:28)
                    }.buttonStyle(.bordered).padding(.horizontal).padding(.top,4)
                }
                LazyVGrid(columns:columns,alignment:.leading,spacing:across == 2 ? 20 : 14) {
                    ForEach(albums) { album in AlbumTile(album:album,across:across) }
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
                NavigationLink(value:Stop.artist(artist)) {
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
        .toolbar { ToolbarItem(placement:.topBarTrailing) { SelectButton() } }
        .skinned()
    }
}

extension View {
    /// Albums, artists and genres can be opened from any page in this tab.
    func opensStops() -> some View {
        navigationDestination(for:Stop.self) { stop in
            switch stop {
            case .album(let album): AlbumView(album:album)
            case .artist(let artist): ArtistView(artist:artist)
            case .genre(let genre): GenreView(genre:genre)
            }
        }
    }
}

struct GenreView: View {
    let genre: Genre
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    var body: some View {
        VStack(spacing:8) {
            Text(GenreRow.count(genre)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            AlbumGrid(albums:genre.albums,letters:genre.albums.count > 30 ? Letter.stops(genre.albums.map { ($0.title,$0.id) }) : [])
        }
        .navigationTitle(genre.name)
        .navigationBarTitleDisplayMode(.inline)
        .skinned()
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) { SelectButton() }
            ToolbarItem(placement:.topBarTrailing) {
                Button { player.play(genre.songs,root:library.root,stamp:library.date,shuffle:true) } label: { Label("Shuffle",systemImage:"shuffle") }
            }
        }
    }
}

struct GenreRow: View {
    let genre: Genre
    static func count(_ genre: Genre) -> String {
        (genre.albums.count == 1 ? "1 album" : "\(genre.albums.count.formatted()) albums") + " · " + (genre.songs.count == 1 ? "1 song" : "\(genre.songs.count.formatted()) songs")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            Text(genre.name).lineLimit(1)
            Text(Self.count(genre)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Every genre, in Playlists.
struct GenresView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var look: Look
    @State private var query = ""
    private var needle: String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    var body: some View {
        let shelf = library.shelf
        let shown = needle.isEmpty ? shelf.genres : shelf.genres(for:needle)
        List {
            if !library.useTitles {
                Text("Genres need albums grouped by title. Change Group by in Settings.").foregroundStyle(.secondary).listRowBackground(look.surface)
            } else if library.showsMac && shelf.unasked > 0 {
                Text("Update Mizzle Audio on your Mac to see its genres here.").foregroundStyle(.secondary).listRowBackground(look.surface)
            } else if let done = library.titleProgress {
                AlbumProgress(done:done,total:library.catalogue.tracks.count).listRowBackground(look.surface)
                Text("Genres appear when it’s finished. Keep Mizzle open. If you close it, it carries on next time.")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(look.surface)
                Button("Stop for now") { library.stopRefresh() }.listRowBackground(look.surface)
            } else if shelf.unasked > shelf.noGenre + shelf.genres.reduce(0,{ $0 + $1.songs.count }) / 20 {
                Section {
                    Button("Find genres") { library.findGenres() }.disabled(library.scanning)
                } footer: {
                    Text("Mizzle hasn’t looked for genres in \(shelf.unasked.formatted()) of your songs yet. It only needs to do this once, and you can listen while it runs. A big library takes a while.")
                }.listRowBackground(look.surface)
            }
            ForEach(shown) { genre in NavigationLink(value:Stop.genre(genre)) { GenreRow(genre:genre) } }.listRowBackground(look.surface)
            if needle.isEmpty && !shelf.genres.isEmpty && shelf.noGenre > 0 {
                Text("\(shelf.noGenre == 1 ? "1 song has" : "\(shelf.noGenre.formatted()) songs have") no genre in \(shelf.noGenre == 1 ? "its" : "their") tags.")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Genres")
        .skinned()
        .searchable(text:$query,prompt:"Search genres")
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
    @State private var listeningTool: LibraryTool?
    @State private var smartOpen = false
    @Binding var picker: Bool
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var keeper: Keeper
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var albumResults: [Album] = []
    @AppStorage("searchShowsSongs") private var showSongs = false
    @State private var searching = false
    @State private var mode = 0
    @FocusState private var typing: Bool
    @State private var pressed: String?
    @State private var fading: Task<Void,Never>?
    private struct SearchKey: Hashable {
        let text: String
        let grouped: Bool
        let albums: Int
    }
    private var all: [Track] { library.catalogue.tracks }
    var body: some View {
        VStack(spacing:10) {
            searchLine
            if query.isEmpty {
                HStack(spacing:8) {
                Picker("Show",selection:$mode) {
                    Text(library.shelf.titled ? "Albums" : "Folders").tag(0)
                    Text("Artists").tag(1)
                    Text("Newest").tag(2)
                    Text("Tracks").tag(3)
                }.pickerStyle(.segmented)
                if mode == 0 || mode == 2 { SelectButton().buttonStyle(.plain).foregroundStyle(look.accent) }
                Menu {
                    Button("Music Library Statistics") { listeningTool = .statistics }
                    Button("Time-based playback") { listeningTool = .timed }
                    Button("Smart Playlists") { smartOpen = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 32, height: 36)
                }.accessibilityLabel("Library tools")
                fill
                }.padding(.horizontal)
            } else if !searching {
                HStack(spacing:8) {
                Picker("Results",selection:$showSongs) {
                    Text("Albums · \(albumResults.count.formatted())").tag(false)
                    Text("Songs · \(results.count.formatted())").tag(true)
                }.pickerStyle(.segmented)
                if !showSongs { SelectButton().buttonStyle(.plain).foregroundStyle(look.accent) }
                fill
                }.padding(.horizontal)
                ForEach(library.shelf.genres(for:query).prefix(2)) { genre in
                    NavigationLink(value:Stop.genre(genre)) {
                        HStack {
                            Image(systemName:"guitars.fill").foregroundStyle(look.accent).frame(width:26)
                            GenreRow(genre:genre)
                            Spacer()
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }.padding(.horizontal,14).padding(.vertical,8).background(look.surface,in:RoundedRectangle(cornerRadius:12)).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.horizontal)
                }
            }
            if library.scanning { ScanStatus().padding(.horizontal) }
            else if let done = library.titleProgress {
                AlbumProgress(done: done, total: all.count).padding(.horizontal)
            }
            content.scrollDismissesKeyboard(.immediately)
        }
        .padding(.top,6)
        // The search line takes the place of the bar at the top, so the space goes to the albums.
        .navigationTitle("Library")
        .sheet(item: $listeningTool) { tool in ListeningTools(tool: tool) }
        .sheet(isPresented: $smartOpen) { SmartPlaylistPage() }
        .toolbar(.hidden,for:.navigationBar)
        .skinned()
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
    /// The search box, with the buttons beside it. It stretches over them while you type.
    private var searchLine: some View {
        HStack(spacing:10) {
            if link.mac != nil && !typing { WhichMusic().transition(.opacity) }
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search music",text:$query)
                    .focused($typing).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .frame(maxHeight:.infinity)
                if typing || !query.isEmpty {
                    Button { query = ""; typing = false } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary).frame(width:36,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close search")
                }
            }
            .padding(.leading,14).padding(.trailing,6).frame(height:44)
            .background(look.surface,in:Capsule())
            .contentShape(Capsule()).onTapGesture { typing = true }
            if !typing {
                HStack(spacing:0) {
                    if stage.wide && stage.spread == .albums {
                        key("Show the player","rectangle.split.2x1") { stage.show(.split) }
                    }
                    key("Forgotten music","archivebox") { digOut() }.disabled(library.shelf.albums.isEmpty)
                    key("Surprise me","dice") { surprise() }.disabled(library.shelf.albums.isEmpty)
                    key("Shuffle library","shuffle") { player.play(away ? all.filter { keeper.here.contains($0.path) } : all,root:library.root,stamp:library.date,shuffle:true) }.disabled(all.isEmpty)
                }
                .padding(.horizontal,4).background(look.surface,in:Capsule()).transition(.opacity)
            }
        }
        .padding(.horizontal)
        .animation(.easeInOut(duration:0.2),value:typing)
    }
    /// Beside the player on an open iPhone Duo. The player has a button for this too, but this is where the albums are.
    @ViewBuilder private var fill: some View {
        if stage.wide && stage.spread.shown(hasSong:player.track != nil || link.onMac) == .split {
            Button { typing = false; stage.show(.albums) } label: {
                Image(systemName:"arrow.up.left.and.arrow.down.right").font(.body.weight(.semibold)).foregroundStyle(look.accent)
                    .frame(width:40,height:32).background(look.surface,in:Capsule()).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Fill the screen with albums")
        }
    }
    private func key(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        let lit = pressed == name
        return Button {
            act()
            light(name)
        } label: {
            Image(systemName:symbol).font(.title3).foregroundStyle(lit ? Look.pressed : look.accent)
                .frame(width:42,height:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }
    /// Turns the button just pressed red for three seconds, so it's plain which one it was.
    private func light(_ name: String) {
        fading?.cancel()
        withAnimation(.easeInOut(duration:0.1)) { pressed = name }
        fading = Task { @MainActor in
            do { try await Task.sleep(nanoseconds:3_000_000_000) } catch { return }
            withAnimation(.easeInOut(duration:0.5)) { pressed = nil }
        }
    }
    /// Plays an album that's never been played. Once they all have been, one that hasn't been heard for the longest.
    private func digOut() {
        let on = player.track
        let albums = library.plays.forgotten(library.shelf.albums.filter { album in reachable(album) && !album.songs.contains { $0.id == on?.id } })
        guard let album = albums.randomElement() else { return }
        player.play(album.songs,root:library.root,stamp:library.date)
    }
    /// Away from the Mac, only what's kept here can play.
    private var away: Bool { library.showsMac && !link.onMac && link.phase != .ready && !keeper.here.isEmpty }
    private func reachable(_ album: Album) -> Bool { !away || keeper.stage(album.songs) == .all }
    /// Plays a whole album picked at random, but not the one that's on.
    private func surprise() {
        let on = player.track
        let albums = library.shelf.albums
        let others = albums.filter { album in reachable(album) && !album.songs.contains { $0.id == on?.id } }
        guard let album = others.randomElement() ?? albums.randomElement() else { return }
        player.play(album.songs,root:library.root,stamp:library.date)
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
    @EnvironmentObject private var stage: Stage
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
        if let last = library.latest, !last.holds([track.path]) {
            Button { library.toggle([track],in:last.id) } label: { Label("Add to “\(last.name)”",systemImage:"plus.circle") }
        }
        Button { stage.adding = Adding(songs:[track],name:track.title) } label: { Label("Add to playlist…",systemImage:"text.badge.plus") }
        Button { stage.inspecting = track } label: { Label("Track information",systemImage:"info.circle") }
    }
}

/// Songs waiting for a playlist to be chosen.
struct Adding: Identifiable {
    let id = UUID()
    let songs: [Track]
    let name: String
}

/// Every playlist with a tick beside it, and a box at the top for a new one.
struct PlaylistPicker: View {
    let adding: Adding
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var look: Look
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    private var empty: Bool { name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New playlist",text:$name).submitLabel(.done).onSubmit { create() }
                        Button("Create") { create() }.disabled(empty)
                    }
                } header: {
                    Text(adding.songs.count == 1 ? adding.name : "\(adding.name) · \(adding.songs.count) songs").lineLimit(1)
                }.listRowBackground(look.surface)
                if !library.lists.isEmpty {
                    Section {
                        ForEach(library.lists) { list in
                            let on = list.holds(adding.songs.map(\.path))
                            Button { library.toggle(adding.songs,in:list.id) } label: {
                                HStack(spacing:12) {
                                    Image(systemName:on ? "checkmark.circle.fill" : "circle").font(.title3)
                                        .foregroundStyle(on ? look.accent : Color.secondary)
                                    Text(list.name).foregroundStyle(.primary).lineLimit(1)
                                    Spacer()
                                    Text("\(list.paths.count)").foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("\(list.name), \(on ? "added" : "not added")")
                        }
                    } footer: { Text("Tap a playlist to add, and tap it again to take out.") }
                        .listRowBackground(look.surface)
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .skinned()
            .toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .tint(look.accent)
    }
    private func create() {
        guard !empty else { return }
        library.addList(name,songs:adding.songs)
        dismiss()
    }
}

/// The wave beside the song that's on, here or on the Mac. A view of its own, so news from the Mac doesn't redraw the rows.
struct SongMark: View {
    let song: Track
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    private var on: Bool {
        guard link.onMac else { return player.track?.id == song.id }
        return OnNow.same(link.state.title, link.state.album, name: library.root?.names[song.path]?.title,
                          file: song.title, in: library.titles?.byPath[song.path]?.title)
    }
    var body: some View {
        Image(systemName:on ? "waveform" : "music.note").foregroundStyle(on ? look.accent : Color.secondary).frame(width:20)
    }
}

struct SongRow: View {
    @EnvironmentObject private var stage: Stage
    let song: Track
    let songs: [Track]
    /// The playlist these are from, when all of it is showing.
    var list: UUID? = nil
    /// Shown in Most played.
    var plays: Int? = nil
    private var albumName: String {
        guard let tag = library.titles?.byPath[song.path] else { return song.album }
        return TitleIndex.displayTitle(tag.title)
    }
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var keeper: Keeper
    var body: some View {
        HStack {
            Button { player.play(songs,start:song,root:library.root,stamp:library.date,list:list) } label: {
                HStack(spacing:12) {
                    SongMark(song:song)
                    VStack(alignment:.leading,spacing:4) {
                        Text(song.title).font(.body).lineLimit(2).multilineTextAlignment(.leading)
                        Text("\(albumName)  ·  \(song.format)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let plays {
                        Text(plays == 1 ? "1 play" : "\(plays.formatted()) plays").font(.caption.monospacedDigit())
                            .foregroundStyle(look.accent).lineLimit(1).fixedSize()
                    }
                    if keeper.here.contains(song.path) && library.showsMac {
                        Image(systemName:"arrow.down.circle.fill").foregroundStyle(.secondary).font(.caption).accessibilityLabel("Kept on this iPhone")
                    }
                    if library.favourites.contains(song.path) { Image(systemName:"heart.fill").foregroundStyle(look.accent).font(.caption) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { SongMenu(track:song) } label: { Image(systemName:"ellipsis").frame(width:38,height:44) }
                .accessibilityLabel("Options for \(song.title)")
        }
        .swipeActions(edge:.leading,allowsFullSwipe:true) {
            Button { stage.adding = Adding(songs:[song],name:song.title) } label: { Label("Playlist",systemImage:"text.badge.plus") }.tint(.blue)
        }
    }
}

struct TrackList: View {
    let songs: [Track]
    var list: UUID? = nil
    var counts: [String: Int] = [:]
    var body: some View {
        List(songs) { song in SongRow(song:song,songs:songs,list:list,plays:counts[song.path]).listRowBackground(Color.clear) }
            .listStyle(.plain)
    }
}

struct AlbumView: View {
    let album: Album
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var upNext = false
    @State private var time: String?
    var body: some View {
        List {
            VStack(spacing:12) {
                Sleeve(tracks:album.songs, preferEmbedded:album.preferEmbedded).frame(maxWidth:220).shadow(radius:12)
                Text(album.title).font(.title2.bold()).multilineTextAlignment(.center)
                if !album.artist.isEmpty { Text(album.artist).foregroundStyle(.secondary) }
                // The number of songs shows at once. The time joins it as soon as it's known.
                Text((album.songs.count == 1 ? "1 song" : "\(album.songs.count.formatted()) songs") + (time.map { " · " + $0 } ?? ""))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                HStack(spacing:10) {
                    Button { play(false) } label: { Label("Play",systemImage:"play.fill").frame(maxWidth:.infinity) }
                    Button { play(true) } label: { Label("Shuffle",systemImage:"shuffle").frame(maxWidth:.infinity) }
                }.controlSize(.large).buttonStyle(.bordered)
                HStack(spacing:10) {
                    Button { stage.adding = Adding(songs:album.songs,name:album.title) } label: {
                        Label("Add to playlist",systemImage:"text.badge.plus").font(.footnote.weight(.medium)).lineLimit(1).frame(maxWidth:.infinity).frame(height:20)
                    }.accessibilityLabel("Add album to playlist")
                    Button { upNext = true } label: {
                        Label("Up next",systemImage:"list.bullet").font(.footnote.weight(.medium)).lineLimit(1).frame(maxWidth:.infinity).frame(height:20)
                    }.disabled(player.track == nil)
                }.controlSize(.small).buttonStyle(.bordered)
                if library.showsMac { KeepButton(songs:album.songs) } else { TakeOffButton(songs:album.songs) }
            }.frame(maxWidth:.infinity).padding(.bottom,12).listRowSeparator(.hidden).listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top:0,leading:16,bottom:11,trailing:16))
            ForEach(album.songs) { song in SongRow(song:song,songs:album.songs).listRowBackground(Color.clear) }
        }.listStyle(.plain).navigationBarTitleDisplayMode(.inline).skinned()
        // On the line with the back button. An open iPhone Duo has the player beside the album, with the same switch.
        .toolbar {
            if link.mac != nil && !stage.wide {
                ToolbarItem(placement:.principal) {
                    ThinSwitch(onMac:$link.onMac).disabled(link.transferring)
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Menu { TransferButtons().environmentObject(link).environmentObject(player).environmentObject(library) } label: {
                        if link.transferring { ProgressView() } else { Image(systemName:"arrow.left.arrow.right") }
                    }.accessibilityLabel("Continue on another device").disabled(link.transferring)
                }
            }
        }
        .sheet(isPresented:$upNext) { QueueView() }
        .task(id:album.songs.map(\.revision)) {
            guard let root = library.root else { return }
            let (seconds, missing) = await Lengths.shared.total(album.songs,root)
            guard !Task.isCancelled, missing < album.songs.count else { return }
            time = (missing > 0 ? "at least " : "") + FileFacts.total(seconds)
        }
        // On an open iPhone Duo, choosing a cover brings in the player. Going back to all the covers closes the album.
        .onAppear { if stage.spread == .albums { stage.show(.split) } }
        .onChange(of:stage.spread) { _, next in if next == .albums && stage.wide { dismiss() } }
    }
    private func play(_ shuffle: Bool) {
        player.play(album.songs,root:library.root,stamp:library.date,shuffle:shuffle)
    }
}

/// Shows or hides the handles for dragging.
struct MoveButton: View {
    let name: String
    @Binding var moving: Bool
    var body: some View {
        Button { withAnimation(.easeInOut(duration:0.2)) { moving.toggle() } } label: {
            Label(moving ? "Finish moving" : name,systemImage:moving ? "checkmark" : "arrow.up.arrow.down")
        }
    }
}

struct Collections: View {
    @State private var smartOpen = false
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var look: Look
    @State private var adding = false
    @State private var moving = false
    @State private var name = ""
    @State private var query = ""
    private var needle: String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    /// Every song in a playlist or favourite that matches.
    private var found: [Track] {
        var seen = Set<String>()
        let paths = library.lists.flatMap(\.paths) + library.favourites.sorted()
        let songs = paths.filter { seen.insert($0).inserted }.compactMap { library.catalogue.byPath[$0] }
        return Catalogue(sorted:songs).matching(needle,titles:library.titles)
    }
    var body: some View {
        Group {
            if needle.isEmpty { all } else { results }
        }
        .navigationTitle("Playlists")
        .sheet(isPresented: $smartOpen) { SmartPlaylistPage() }
        .skinned()
        .searchable(text:$query,prompt:"Playlists and the songs in them")
        .alert("New playlist",isPresented:$adding) {
            TextField("Name",text:$name)
            Button("Cancel",role:.cancel) {}
            Button("Create") { library.addList(name) }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }
    private var all: some View {
        List {
            Section {
                Button { smartOpen = true } label: { Label("Smart Playlists", systemImage: "wand.and.stars") }
                NavigationLink { MixView(kind:.favourites) } label: { Label("Favourites",systemImage:"heart.fill") }
                NavigationLink { GenresView() } label: { Label("Genres",systemImage:"guitars.fill") }
                NavigationLink { ContinueView() } label: { Label("Continue listening",systemImage:"play.circle") }
                NavigationLink { MixView(kind:.recent) } label: { Label("Recently played",systemImage:"clock.arrow.circlepath") }
                NavigationLink { MixView(kind:.most) } label: { Label("Most played",systemImage:"chart.bar.fill") }
                if library.showsMac || !keeper.isEmpty { NavigationLink { KeptView() } label: { Label("Kept on this iPhone",systemImage:"arrow.down.circle.fill") } }
            }.listRowBackground(look.surface)
            Section {
                ForEach(library.lists) { list in
                    NavigationLink { MixView(kind:.list(list.id)) } label: { Label(list.name,systemImage:"music.note.list") }
                }
                .onMove { library.moveLists($0,to:$1) }
                .onDelete { library.removeList($0) }
                Button { name = ""; adding = true } label: { Label("New playlist",systemImage:"plus.circle.fill") }
            } footer: { Text("To add a song, swipe it to the right, or tap the playlist button in the player. Hold a playlist and drag it to move it, or swipe it left to delete it. Songs stay in your music folder.") }
                .listRowBackground(look.surface)
        }
        .environment(\.editMode,.constant(moving ? .active : .inactive))
        .toolbar {
            if library.lists.count > 1 {
                ToolbarItem(placement:.topBarTrailing) { MoveButton(name:"Move playlists",moving:$moving) }
            }
        }
    }
    @ViewBuilder private var results: some View {
        let songs = found
        let lists = library.lists.filter { $0.name.localizedStandardContains(needle) }
        if songs.isEmpty && lists.isEmpty { ContentUnavailableView.search(text:needle).frame(maxWidth:.infinity,maxHeight:.infinity) }
        else {
            List {
                ForEach(lists) { list in
                    NavigationLink { MixView(kind:.list(list.id)) } label: { Label(list.name,systemImage:"music.note.list") }
                }.listRowBackground(look.surface)
                ForEach(songs) { song in SongRow(song:song,songs:songs) }.listRowBackground(Color.clear)
            }
        }
    }
}

/// Long recordings that were stopped partway, with how far they got.
struct ContinueView: View {
    private struct Item: Identifiable {
        let song: Track
        let seconds: Double
        var duration: Double?
        var id: String { song.path }
    }
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    @State private var items: [Item] = []
    @State private var loaded = false
    var body: some View {
        Group {
            if items.isEmpty && loaded { ContentUnavailableView("Nothing unfinished",systemImage:"play.circle") }
            else {
                List {
                    Section {
                        ForEach(items) { item in
                            Button { player.play([item.song],root:library.root,stamp:library.date) } label: { row(item) }
                                .buttonStyle(.plain)
                        }
                        .onDelete { places in
                            guard let key = library.root?.key else { return }
                            for place in places { player.forgetSpot(items[place].song.path,key:key) }
                            items.remove(atOffsets:places)
                        }
                    } footer: { Text("Recordings over 20 minutes that you stopped partway. Tap one to carry on. Swipe left to forget your place. The file isn’t deleted.") }
                }.listStyle(.plain)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle("Continue listening")
        .skinned()
        .task(id:player.track?.id) { await load() }
    }
    private func row(_ item: Item) -> some View {
        HStack(spacing:14) {
            Sleeve(tracks:[item.song],preferEmbedded:true).frame(width:64,height:64)
            VStack(alignment:.leading,spacing:6) {
                Text(item.song.title).font(.body.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                if let duration = item.duration, duration > 0 {
                    ProgressView(value:min(item.seconds,duration),total:duration).tint(look.accent)
                    Text("\(FileFacts.total(duration - item.seconds)) left").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("Stopped at \(FileFacts.length(item.seconds))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength:0)
            if player.track?.id == item.song.id { Image(systemName:"waveform").foregroundStyle(look.accent) }
        }.contentShape(Rectangle())
    }
    private func load() async {
        guard let root = library.root else { return }
        player.savePlace()
        let spots = Player.savedSpots(root.key)
        items = spots.unfinished.compactMap { path in
            guard let song = library.catalogue.byPath[path], let spot = spots.at[path] else { return nil }
            return Item(song:song,seconds:spot.seconds,duration:spot.duration)
        }
        loaded = true
        // Places saved by older versions don't say how long the recording is.
        for item in items where item.duration == nil {
            let (seconds, missing) = await Lengths.shared.total([item.song],root)
            if Task.isCancelled { return }
            if missing == 0, let i = items.firstIndex(where:{ $0.id == item.id }) { items[i].duration = seconds }
        }
    }
}

/// The files behind a count in Settings, so they can be found and fixed.
struct ProblemFiles: View {
    enum Kind { case unread, untitled }
    let kind: Kind
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var stage: Stage
    var body: some View {
        let tracks = library.catalogue.tracks
        let songs = kind == .unread ? library.titles?.unread(in:tracks) ?? [] : library.titles?.untitled(in:tracks) ?? []
        List {
            Section {
                ForEach(songs) { song in
                    Button { stage.inspecting = song } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Text((song.path as NSString).lastPathComponent).foregroundStyle(Color.primary)
                            Text(library.root?.location(song) ?? "").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }
                }
            } header: { Text(songs.count == 1 ? "1 file" : "\(songs.count.formatted()) files") } footer: {
                Text(kind == .unread ? "Mizzle couldn’t read these files’ tags, so it goes by their folder names. They may be damaged, or their drive may have been unplugged. Tap one for more."
                                     : "These files have no album name in their tags, so they’re grouped as Unknown album. Add one in a tag editor on your Mac, then rescan. Tap one for more.")
            }.listRowBackground(look.surface)
            if kind == .unread && !songs.isEmpty {
                Button("Try reading them again") { library.rescan() }.disabled(library.scanning).listRowBackground(look.surface)
            }
        }
        .navigationTitle(kind == .unread ? "Couldn’t be read" : "Unknown album")
        .navigationBarTitleDisplayMode(.inline)
        .skinned()
    }
}

struct MixView: View {
    enum Kind: Equatable { case favourites, recent, most, list(UUID) }
    let kind: Kind
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var time: String?
    @State private var moving = false
    @State private var query = ""
    private var list: Mix? {
        guard case .list(let id) = kind else { return nil }
        return library.lists.first { $0.id == id }
    }
    private var paths: [String] {
        switch kind {
        case .favourites: return library.favourites.sorted()
        case .recent: return library.plays.recent
        case .most: return library.mostPlayed
        case .list: return list?.paths ?? []
        }
    }
    private var title: String {
        switch kind {
        case .favourites: return "Favourites"
        case .recent: return "Recently played"
        case .most: return "Most played"
        case .list: return list?.name ?? "Playlist"
        }
    }
    private var needle: String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    /// Songs picked out by a search are played as they are. A whole playlist is followed as it changes.
    private var following: UUID? {
        guard needle.isEmpty else { return nil }
        return kind == .favourites ? Mix.favourites : list?.id
    }
    var body: some View {
        let paths = self.paths
        let all = paths.compactMap { library.catalogue.byPath[$0] }
        let songs = needle.isEmpty ? all : Catalogue(sorted:all).matching(needle,titles:library.titles)
        VStack {
            if !all.isEmpty {
                Text("\(all.count == 1 ? "1 song" : "\(all.count.formatted()) songs") · \(time ?? "adding up the time…")")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            if library.showsMac && !all.isEmpty { KeepButton(songs:all) }
            if paths.count > all.count {
                Text("\(paths.count - all.count) not in your library right now").font(.caption).foregroundStyle(.secondary)
            }
            if all.isEmpty { ContentUnavailableView(kind == .recent || kind == .most ? "Nothing played yet" : "No songs yet",systemImage:"music.note.list") }
            else if songs.isEmpty { ContentUnavailableView.search(text:needle) }
            else if let list {
                List {
                    Section {
                    ForEach(songs) { song in SongRow(song:song,songs:songs,list:following).listRowBackground(Color.clear) }
                        .onMove(perform:needle.isEmpty ? { library.move(songs.map(\.path),from:$0,to:$1,in:list.id) } : nil)
                        .onDelete { places in library.drop(places.map { songs[$0].path },from:list.id) }
                    } footer: {
                        if needle.isEmpty { Text("To change the order, hold a song and drag it, or tap the arrows at the top. Swipe left to take one out.").listRowBackground(Color.clear) }
                    }
                }.listStyle(.plain).environment(\.editMode,.constant(moving && needle.isEmpty ? .active : .inactive))
            }
            else { TrackList(songs:songs,list:following,counts:kind == .most ? library.plays.counts : [:]) }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle(title)
        .skinned()
        .searchable(text:$query,prompt:"Search \(title)")
        .task(id:all.map(\.revision)) {
            guard let root = library.root, !all.isEmpty else { return }
            let (seconds, missing) = await Lengths.shared.total(all,root)
            guard !Task.isCancelled else { return }
            if missing == all.count { time = "time not known" }
            else { time = (missing > 0 ? "at least " : "") + FileFacts.total(seconds) }
        }
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Button { player.play(songs,root:library.root,stamp:library.date,shuffle:true,list:following) }
                label: { Label("Shuffle",systemImage:"shuffle") }.disabled(songs.isEmpty)
            }
            if list != nil && !songs.isEmpty && needle.isEmpty {
                ToolbarItem(placement:.topBarTrailing) { MoveButton(name:"Move songs",moving:$moving) }
            }
        }
    }
}
