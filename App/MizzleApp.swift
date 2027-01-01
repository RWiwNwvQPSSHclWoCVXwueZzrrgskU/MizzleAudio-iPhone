import SwiftUI
import UniformTypeIdentifiers

/// Which layout an open iPhone Duo is using. Nothing here matters on a smaller screen.
@MainActor
final class Stage: ObservableObject {
    @Published var room = Room()
    @Published var tall = true
    /// Songs to put in a playlist. Home shows the list to choose from.
    @Published var adding: Adding?
    /// The song whose information is showing.
    @Published var inspecting: Track?
    /// Albums are being ticked, on whichever pages are opened, until something is done with them.
    @Published var picking = false
    @Published var picks = Picks()
    func stopPicking() { picking = false; picks = Picks() }
    @Published var tab = 0
    /// Set to bring the player up from somewhere else. Home does it.
    @Published var wantsPlayer = false
    /// The pages open in the Library, one on top of the other.
    @Published var path: [Stop] = []
    /// Opens a page in the Library from somewhere else. Back returns to whatever was there before.
    func open(_ stop: Stop) {
        tab = 0
        if path.last != stop { path.append(stop) }
        if spread != .split { show(.split) }
    }
    @Published private(set) var spread = Spread(rawValue: UserDefaults.standard.string(forKey: "spread") ?? "") ?? .split
    @Published var playerOnLeft = UserDefaults.standard.bool(forKey: "playerOnLeft") {
        didSet { UserDefaults.standard.set(playerOnLeft, forKey: "playerOnLeft") }
    }
    var wide: Bool { room.isWide && tall }
    func show(_ next: Spread) {
        guard next != spread else { return }
        UserDefaults.standard.set(next.rawValue, forKey: "spread")
        withAnimation(.easeInOut(duration: 0.25)) { spread = next }
    }
    func startAgain() {
        playerOnLeft = false
        path = []
        show(.split)
    }
}

/// iPhones stay upright. An open iPhone Duo can be turned any way.
final class Turning: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard let traits = window?.traitCollection else { return .portrait }
        return traits.horizontalSizeClass == .regular && traits.verticalSizeClass == .regular ? .all : .portrait
    }
    @MainActor static func update() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
    }
}

@main
@MainActor
struct MizzleApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @StateObject private var look = Look()
    @StateObject private var stage = Stage()
    @StateObject private var link = MacLink()
    @StateObject private var keeper = Keeper()
    @UIApplicationDelegateAdaptor(Turning.self) private var turning
    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(look)
                .environmentObject(stage)
                .environmentObject(link)
                .environmentObject(keeper)
                .preferredColorScheme(.dark)
        }
    }
}

struct Home: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var link: MacLink
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var tallness
    @Environment(\.horizontalSizeClass) private var wideness
    @State private var picker = false
    @State private var full = false
    @State private var message: String?
    private var spread: Spread { stage.spread.shown(hasSong: player.track != nil || link.onMac) }
    private var beside: Bool { stage.wide && spread == .split }
    var body: some View {
        Group {
            if library.root == nil {
                Welcome(picker: $picker)
            } else {
                // The two sides change places by turning the row around, so the library keeps its place.
                HStack(spacing: 0) {
                TabView(selection: $stage.tab) {
                    withPlayer(NavigationStack(path:$stage.path) {
                        Browser(picker:$picker).opensStops()
                    })
                        .tabItem { Label("Library", systemImage:"square.grid.2x2.fill") }.tag(0)
                    stack { Collections() }
                        .tabItem { Label("Playlists",systemImage:"music.note.list") }.tag(1)
                    stack { ToneControls() }
                        .tabItem { Label("Equaliser",systemImage:"slider.vertical.3") }.tag(2)
                    stack { Options(picker:$picker) }
                        .tabItem { Label("Settings",systemImage:"gearshape.fill") }.tag(3)
                }
                .id(library.root?.key)
                .environment(\.horizontalSizeClass, beside ? .compact : wideness)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityHidden(stage.wide && spread == .player)
                if beside {
                    PlayingView(place: .beside)
                        .frame(width: stage.room.half(onLeft: stage.playerOnLeft))
                        .environment(\.layoutDirection, .leftToRight)
                }
                }
                .environment(\.layoutDirection, stage.playerOnLeft && beside ? .rightToLeft : .leftToRight)
                .overlay { if stage.wide && spread == .player { PlayingView(place: .full).transition(.opacity) } }
            }
        }
        .background {
            GeometryReader { geo in
                let now = Room(width: geo.size.width, leading: geo.safeAreaInsets.leading, trailing: geo.safeAreaInsets.trailing)
                Color.clear
                    .onAppear { stage.room = now }
                    .onChange(of: now) { _, next in stage.room = next }
            }
        }
        .onAppear { stage.tall = tallness != .compact }
        .onChange(of: tallness) { _, next in stage.tall = next != .compact }
        .onChange(of: stage.wide) { _, wide in
            Turning.update()
            // Opening or closing the phone carries on with the same thing.
            if wide {
                if full { full = false; if spread == .albums { stage.show(.split) } }
            } else if spread == .player { stage.show(.split); full = true }
        }
        .onChange(of: stage.spread) { _, next in if next == .albums && stage.wide { stage.tab = 0 } }
        .tint(look.accent)
        .onAppear {
            player.played = { [weak library = library] in library?.played($0) }
            library.listChanged = { [weak library = library, weak player = player] id, old, new in
                guard let library else { return }
                player?.listChanged(id, from: old, to: new.compactMap { library.catalogue.byPath[$0] })
            }
            library.start()
        }
        .onChange(of: phase) { _, next in if next != .active { player.savePlace(); PlayLog.rewindLog.flush() } else { library.reconnect() } }
        .modifier(WithMac(showing: !full))
        .onChange(of: stage.wantsPlayer) { _, wanted in
            guard wanted else { return }
            stage.wantsPlayer = false
            if stage.wide { stage.show(.split) } else { full = true }
        }
        .onChange(of: library.date) { _, date in
            player.adopt(library.root)
            player.restore(library.catalogue.byPath, root: library.root, stamp: date)
        }
        .onChange(of: library.root?.key) { previous, next in
            if previous != next { stage.stopPicking() }
            if previous != nil && previous != next { player.clear(); stage.tab = 0; stage.path = []; full = false }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder], allowsMultipleSelection:false) { result in
            do { if let url = try result.get().first { library.add(url) } }
            catch { message = error.localizedDescription }
        }
        .sheet(item:$stage.inspecting) { TrackInfo(track:$0) }
        .sheet(item:$stage.adding) { PlaylistPicker(adding:$0) }
        .sheet(isPresented:$full) { PlayingView().modifier(MacNotice(showing:true)).presentationDragIndicator(.visible) }
        .onReceive(library.$problem) { if let value = $0 { message = value } }
        .onReceive(player.$error) { if let value = $0 { message = value } }
        .alert("Mizzle Audio", isPresented: Binding(get:{ message != nil && !full },set:{ if !$0 { message = nil } })) {
            Button("OK") { library.problem = nil; player.error = nil }
        } message: { Text(message ?? "") }
    }
    private func stack<BodyContent:View>(@ViewBuilder content: () -> BodyContent) -> some View {
        withPlayer(NavigationStack { content().opensStops() })
    }
    private func withPlayer<Pages:View>(_ pages: Pages) -> some View {
        // The page ends where the player bar begins, so the last row can always be reached.
        VStack(spacing:0) {
            pages
            CopyBar()
            if stage.picking { PickBar() }
            else if (player.track != nil || link.onMac) && !beside {
                MiniPlayer { if stage.wide { stage.show(.split) } else { full = true } }
            }
        }
    }
}

/// Keeps Home and the Mac in step.
private struct WithMac: ViewModifier {
    let showing: Bool
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    @Environment(\.scenePhase) private var phase
    /// Music from the Mac is playing here. iOS lets that carry on with the screen off, and the next song still has to come over.
    private var needed: Bool { (library.showsMac || keeper.copying.isGoing) && (player.playing || player.loading) }
    func body(content: Content) -> some View {
        content
            .onAppear {
                link.shelfCame = { [weak library] in library?.showMac($0) }
                link.haveStamp = { [weak library] in library?.showsMac == true ? library?.macStamp : nil }
                link.arrived = { [weak library] in library?.morePictures() }
                keeper.moved = { [weak library] in library?.keptChanged() }
                library.keptChanged()
                link.wake(true)
                player.timedList = { [weak library] id in library?.lists.first(where: { $0.id == id })?.timed == true }
                player.elsewhere = { [weak link] how, songs, root, place, timed, here in
                    link?.take(how, songs, from: root, at: place, timed: timed, here: here) ?? false
                }
            }
            .onChange(of: phase) { _, next in
                // Control Centre and the like only cover Mizzle for a moment, so the Mac stays connected.
                if next == .active { link.wake(true) } else if next == .background && !needed { link.wake(false) }
            }
            .onChange(of: needed) { _, now in if !now && phase == .background { link.wake(false) } }
            .onChange(of: library.date) { _, _ in if let root = library.root { keeper.follow(root, library.catalogue.byPath) } }
            .onChange(of: keeper.isBusy) { _, busy in link.copying = busy }
            // iOS stops Mizzle soon after the screen goes off, so it stays on until the copying is done.
            .onChange(of: keeper.copying.isGoing && link.phase == .ready) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            // One or the other: choosing the Mac pauses this iPhone, and playing something here comes back to it.
            .onChange(of: link.onMac) { _, on in if on && (player.playing || player.loading) { player.pause() } }
            .onChange(of: player.playing) { _, on in if on { link.onMac = false } }
            .modifier(MacNotice(showing: showing))
    }
}

/// What the Mac has to say. Only the screen on top shows it.
struct MacNotice: ViewModifier {
    let showing: Bool
    @EnvironmentObject private var link: MacLink
    func body(content: Content) -> some View {
        let notice = link.notice
        content.alert(notice?.title ?? "Mac", isPresented: Binding(get:{ link.notice != nil && showing },set:{ if !$0 { link.notice = nil } })) {
            if let wanted = notice?.wanted {
                Button("Play on this iPhone") { link.onMac = false; wanted() }
                Button("Cancel",role:.cancel) {}
            } else { Button("OK") {} }
        } message: { Text(notice?.text ?? "") }
    }
}

struct ScanStatus: View {
    @EnvironmentObject private var library: Library
    var body: some View {
        HStack(spacing:12) {
            ProgressView()
            Text(library.count == 0 ? "Opening library…" : "\(library.count.formatted()) tracks found")
                .font(.subheadline.monospacedDigit())
            Spacer()
            Button("Cancel") { library.cancel() }
        }
    }
}

struct Welcome: View {
    @EnvironmentObject private var library: Library
    @Binding var picker: Bool
    @State private var guide = false
    @State private var pairing = false
    @EnvironmentObject private var link: MacLink
    var body: some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.07,green:0.15,blue:0.25),.black],startPoint:.topLeading,endPoint:.bottomTrailing)
                .ignoresSafeArea()
            VStack(spacing:22) {
                Spacer()
                Image("MizzleMark").resizable().frame(width:96,height:96)
                    .clipShape(RoundedRectangle(cornerRadius:23,style:.continuous))
                    .shadow(color:.black.opacity(0.4),radius:24,y:12)
                Text("Mizzle Audio").font(.largeTitle.bold())
                Text("Your music, right where it is.").font(.title3).foregroundStyle(.secondary)
                Spacer()
                if library.scanning { ScanStatus() }
                else if link.wantsShelf {
                    ShelfStatus()
                    Button("Not now") { link.leaveShelf() }
                }
                else {
                    Text("Choose the folder that holds your music. It can be anywhere in Files, on this iPhone or on a USB drive.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button { picker = true } label: {
                        Label("Choose music folder",systemImage:"folder.fill").font(.headline)
                            .frame(maxWidth:.infinity).padding(.vertical,9)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                    Button { if !library.addOwnFolder() { guide = true } } label: {
                        Text("No music folder yet? Use Mizzle’s own").font(.subheadline.weight(.semibold))
                            .frame(maxWidth:.infinity).padding(.vertical,6)
                    }
                    Button { if link.mac == nil { pairing = true } else { link.getShelf() } } label: {
                        Text("Use the music on my Mac").font(.subheadline.weight(.semibold))
                            .frame(maxWidth:.infinity).padding(.vertical,6)
                    }
                    Label("Plays in place. Your files stay untouched.",systemImage:"lock.fill")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(28).padding(.bottom,22)
        }
        .sheet(isPresented: $pairing) { NavigationStack { PairView(first: true) } }
        .sheet(isPresented: $guide) { FolderGuide() }
    }
}

/// How to put music in Mizzle's own folder.
struct FolderGuide: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("From this iPhone") {
                    Text("Open Files, tap Browse, then On My iPhone. Copy your albums into the Mizzle Audio folder.")
                }
                Section("From a Mac") {
                    Text("Connect your iPhone and choose it in the Finder’s sidebar. Click Files, then drag your albums onto Mizzle Audio.")
                }
                Section {
                    Text("Then come back here and tap Rescan music folders in Settings.")
                }
                Section {
                    Label("If you delete Mizzle Audio from your iPhone, the music in this folder is deleted with it. Keep another copy.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .navigationTitle("Mizzle’s own folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}

struct AlbumProgress: View {
    let done: Int
    let total: Int
    var body: some View {
        ProgressView(value: Double(done), total: Double(max(total, 1))) {
            Text("Reading album tags · \(done.formatted()) of \(total.formatted())")
                .font(.caption.monospacedDigit())
        }
    }
}

/// In Settings, for the music on this iPhone.
struct CoverOption: View {
    @EnvironmentObject private var library: Library
    var body: some View {
        Toggle("Gather all covers", isOn: Binding(get: { library.gathersCovers }, set: { library.setGathersCovers($0) }))
        if let covers = library.coversDone {
            ProgressView(value: Double(covers.done), total: Double(max(covers.of, 1))) {
                Text("Gathering covers · \(covers.done.formatted()) of \(covers.of.formatted())")
                    .font(.caption.monospacedDigit())
            }
        } else if library.coversReady {
            LabeledContent("Album covers", value: "Ready")
        } else if library.gathersCovers && library.titleProgress != nil {
            Text("Covers come after the album tags.").font(.footnote).foregroundStyle(.secondary)
        }
        Text("Covers normally appear as you scroll. Turn this on to have them all ready first, which helps with a big collection or a USB drive. Keep Mizzle open while it gathers them. It goes more slowly while music plays.")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct Options: View {
    private var installedVersion: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        guard let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var link: MacLink
    @Binding var picker: Bool
    @AppStorage("albumsAcross") private var across = 2
    @State private var confirmRefresh = false
    @State private var confirmReset = false
    @State private var removing: FolderRow?
    @State private var confirmSamples = false
    @State private var guide = false
    var body: some View {
        Form {
            Group { sections }.listRowBackground(look.surface)
        }
        .navigationTitle("Settings")
        .skinned()
    }
    private func explain(_ symbol: String, _ name: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(look.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var sections: some View {
            Section {
                SkinPicker()
            } header: { Text("Skin") } footer: { Text("Cover takes its colours from the album that is playing.") }
            Section {
                Toggle("No gap between songs", isOn: $player.noGap)
                Picker("Crossfade", selection: $player.crossfade) {
                    ForEach(Blend.choices, id: \.self) { Text($0 == 0 ? "Off" : "\(Int($0)) seconds").tag($0) }
                }
            } header: { Text("Playback") } footer: {
                Text("Crossfade blends the end of one song into the start of the next. With No gap on, an album playing in order isn’t blended. Live albums and mixes run straight on where the files allow it. Songs with different sample rates still have a short gap.")
            }
            MacSection()
            if library.showsMac { MacShelfSection() } else { folderSections }
            LibrarySection()
            albumSection
            explanations
            Section("About this library") {
                Text("Search matches folders and file names. In album title view it also matches album and artist tags.")
                Text("Rescan after adding or moving music. Newest goes by each file’s date. Playlists and favourites go by where each song is, so moving or renaming files takes them out.")
                Text("The music stays in place. Only the index, artwork cache and your settings are stored here.")
            }.font(.subheadline).foregroundStyle(.secondary)
            Section {
                Button("Start again", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Start Mizzle Audio from the beginning?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Erase and start again", role: .destructive) {
                            player.startAgain()
                            look.skin = .mizzle
                            stage.startAgain()
                            link.forget()
                            keeper.removeAll()
                            library.startAgain()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This erases your playlists, favourites, saved album tags and settings in Mizzle, and can’t be undone. Albums kept from your Mac are taken off. Your other music files are not touched.")
                    }
            } footer: { Text("Takes Mizzle back to how it was when it was first installed. Only albums kept from your Mac are deleted.") }
            Section {
                LabeledContent("Mizzle Audio for iPhone", value: installedVersion)
            }
    }
    @ViewBuilder private var folderSections: some View {
            Section {
                ForEach(library.folders) { folder in
                    HStack(spacing: 12) {
                        Image(systemName: folder.isOwn ? "iphone" : "folder.fill")
                            .foregroundStyle(folder.tracks == nil ? Color.secondary : look.accent).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.isOwn ? "Mizzle’s own folder" : folder.name).lineLimit(1)
                            Text(folder.tracks.map { $0 == 1 ? "1 track" : "\($0.formatted()) tracks" } ?? "Not connected")
                                .font(.caption).foregroundStyle(folder.tracks == nil ? Color.orange : Color.secondary)
                        }
                        Spacer()
                        Button { removing = folder } label: {
                            Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(Color.red)
                                .frame(width: 44, height: 36)
                        }
                        .buttonStyle(.plain)
                        .disabled(library.scanning)
                        .accessibilityLabel("Remove \(folder.name)")
                    }
                }
                if library.folders.isEmpty { Text("No folders yet").foregroundStyle(.secondary) }
                if library.scanning { ScanStatus() }
                else {
                    Button("Add a music folder") { picker = true }
                    if !library.followsOwn {
                        Button("Add Mizzle’s own folder") { if !library.addOwnFolder() { guide = true } }
                    }
                    Button("Rescan music folders") { library.rescan() }.disabled(library.folders.isEmpty)
                }
            } header: { Text("Music folders") } footer: {
                Text("Mizzle shows the music from all of these together. Removing one doesn’t delete any files.")
            }
            .confirmationDialog("Stop following \(removing?.name ?? "this folder")?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                if let folder = removing {
                    Button("Remove from Mizzle", role: .destructive) {
                        player.forget { library.holds($0, in: folder.id) }
                        library.remove(folder.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its songs leave your library, but the files stay where they are. If you add the folder again, its favourites and playlist songs come back.")
            }
            .sheet(isPresented: $guide) { FolderGuide() }
            if library.followsOwn && !library.scanning {
                Section("Mizzle’s own folder") {
                    Button("How to add your music") { guide = true }
                    if library.hasSamples {
                        Button("Delete the sample music", role: .destructive) { confirmSamples = true }
                            .confirmationDialog("Delete the sample music?", isPresented: $confirmSamples, titleVisibility: .visible) {
                                Button("Delete", role: .destructive) {
                                    player.forget { library.holds($0, in: OwnFolder.key) && $0.path.contains(Samples.folder + "/") }
                                    library.removeSamples()
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Only the tunes that came with Mizzle are deleted. Your own music stays.")
                            }
                    }
                }
            }
    }
    @ViewBuilder private var albumSection: some View {
            Section("Albums") {
                Picker("Albums across", selection: $across) {
                    Text("1, as a list").tag(1)
                    Text("2").tag(2)
                    Text("3").tag(3)
                }
                Picker("Group by", selection: Binding(get: { library.useTitles }, set: { library.setGrouping($0) })) {
                    Text("Album title (Mac)").tag(true)
                    Text("Folder").tag(false)
                }
                if let done = library.titleProgress {
                    AlbumProgress(done: done, total: library.catalogue.tracks.count)
                    Text("You can play music while this runs, though it reads more slowly then. Keep Mizzle open to finish reading the tags.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if library.refreshing { Button("Stop refreshing") { library.stopRefresh() } }
                } else if library.useTitles && library.titles != nil && !library.showsMac {
                    if library.tagsSaved { LabeledContent("Album tags", value: "Saved on this iPhone") }
                    Button("Refresh album tags") { confirmRefresh = true }
                        .disabled(library.scanning)
                        .confirmationDialog("Read the tags of all \(library.catalogue.tracks.count.formatted()) songs again?",
                                            isPresented: $confirmRefresh, titleVisibility: .visible) {
                            Button("Refresh album tags") { library.refreshTags() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("You only need this if albums look wrong. Rescan music folders already picks up new and changed songs.")
                        }
                }
                if !library.showsMac { CoverOption() }
                if let index = library.titles {
                    if index.missingTitle > 0 && !library.showsMac {
                        NavigationLink { ProblemFiles(kind: .untitled) } label: {
                            LabeledContent("Tracks in Unknown album", value: index.missingTitle.formatted())
                        }
                    }
                    if index.unreadable > 0 && library.titleProgress == nil {
                        NavigationLink { ProblemFiles(kind: .unread) } label: {
                            LabeledContent("Tracks that couldn’t be read", value: index.unreadable.formatted()).foregroundStyle(.orange)
                        }
                    }
                }
                Text("Album title combines matching titles across folders and artists, like Mizzle on Mac. Tracks with no album tag share Unknown album. Songs play in track number order. Choose Folder to keep separate editions apart, in file name order.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
    }
    @ViewBuilder private var explanations: some View {
            Section("What the buttons do") {
                explain("archivebox", "Forgotten music, in the Library", "Picks an album you’ve never played in Mizzle. Once you’ve played them all, it picks one you haven’t heard for a long time.")
                explain("dice", "Surprise me, in the Library", "Picks one album at random and plays it in order.")
                explain("shuffle", "Shuffle, in the Library", "Plays every song you have, all mixed up.")
                explain("shuffle", "Shuffle, in the player", "Mixes up the songs that are lined up. It’s red when it’s on. Tap it again to go back to their usual order.")
                explain("repeat", "Repeat, in the player", "Tap once to repeat everything that’s lined up, and again to repeat just this song, which shows a small 1. A third tap turns it off. It’s red when it’s on.")
            }
            Section("Finding what’s playing") {
                explain("guitars", "Genres, in Playlists", "Every genre in your songs’ tags, with its albums. Searching in the Library finds genres too.")
                explain("rectangle.stack", "Album name, in the player", "Tap it to open the album that song is on.")
                explain("music.mic", "Artist name, in the player", "Tap it to see everything you have by them. The song keeps playing.")
            }
            Section("More about a song") {
                explain("info.circle", "Track information", "Tap the format in the player, or ••• beside a song, to see where the file is and how good it is.")
                explain("arrow.up.arrow.down", "Moving songs", "In a playlist or Up Next, hold a song and drag it, or tap this button for handles. Playlists keep their new order. Moving songs in Up Next leaves the playlist as it was.")
            }
            Section("Playing on your Mac") {
                explain("desktopcomputer", "This iPhone or your Mac, in the player", "Once they’re paired, this switch turns the player into a remote for Mizzle on your Mac. While the Mac is chosen, any album, song or playlist you tap plays there. Choose this iPhone to hear it here instead. The Mac’s music comes over your Wi-Fi, one song ahead.")
                explain("iphone", "Beside the search box, in the Library", "Changes between this iPhone’s music and your Mac’s. The Mac’s whole library can be looked through here, even with no music on this iPhone. Your own library, playlists and history are kept, and come back when you change to it.")
                explain("checkmark.circle", "Select, on the album screens", "Tick as many albums as you like, on one page or several, then keep them on this iPhone, add them to a playlist or play them. You can also hold an album and choose Select albums. While albums are copying, a bar above the player shows how far it’s got and says when it’s finished.")
                explain("arrow.down.circle", "Keep on this iPhone, on the Mac’s albums", "Copies an album or playlist here, so it plays without your Mac or Wi-Fi. They’re all listed in Playlists, and join this iPhone’s own albums. In the Files app they’re in Mizzle Audio, in From the Mac.")
            }
            Section("Adding to a playlist") {
                explain("text.badge.plus", "From the player", "Tap this button to put the song that’s playing in a playlist, or start a new one.")
                explain("hand.draw", "From a list of songs", "Swipe a song to the right. The ••• menu also offers the playlist you used last.")
                explain("square.stack", "A whole album", "Open the album and tap Add to playlist, or hold down its cover.")
            }
    }
}

private struct LibrarySection: View {
    @EnvironmentObject private var library: Library
    var body: some View {
            Section("Library") {
                LabeledContent("Tracks",value:library.catalogue.tracks.count.formatted())
                if let titles = library.titles {
                    LabeledContent("Albums",value:titles.albums.count.formatted())
                }
                LabeledContent("Album folders",value:library.catalogue.albums.count.formatted())
                LabeledContent("Music size",value:ByteCountFormatter.string(fromByteCount:library.catalogue.size,countStyle:.file))
                if let date = library.indexed { LabeledContent(library.showsMac ? "List from the Mac" : "Last scanned",value:date.formatted(date:.abbreviated,time:.shortened)) }
            }
    }
}
