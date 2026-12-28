import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
struct MizzleApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @StateObject private var look = Look()
    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(look)
                .preferredColorScheme(.dark)
        }
    }
}

struct Home: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    @Environment(\.scenePhase) private var phase
    @State private var picker = false
    @State private var full = false
    @State private var tab = 0
    @State private var message: String?
    var body: some View {
        Group {
            if library.root == nil {
                Welcome(picker: $picker)
            } else {
                TabView(selection: $tab) {
                    stack { Browser() }
                        .tabItem { Label("Library", systemImage:"square.grid.2x2.fill") }.tag(0)
                    stack { Collections() }
                        .tabItem { Label("Playlists",systemImage:"music.note.list") }.tag(1)
                    stack { ToneControls() }
                        .tabItem { Label("Equaliser",systemImage:"slider.vertical.3") }.tag(2)
                    stack { Options(picker:$picker) }
                        .tabItem { Label("Settings",systemImage:"gearshape.fill") }.tag(3)
                }
                .id(library.date)
            }
        }
        .tint(look.accent)
        .onAppear { library.start() }
        .onReceive(player.$cover) { look.take($0) }
        .onChange(of: phase) { _, next in if next != .active { player.savePlace() } }
        .onChange(of: library.date) { _, date in
            player.restore(library.catalogue.byPath, root: library.root, stamp: date)
        }
        .onChange(of: library.root?.key) { previous, next in
            if previous != nil && previous != next { player.clear(); tab = 0; full = false }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder], allowsMultipleSelection:false) { result in
            do { if let url = try result.get().first { library.choose(url) } }
            catch { message = error.localizedDescription }
        }
        .sheet(isPresented:$full) { PlayingView().presentationDragIndicator(.visible) }
        .onReceive(library.$problem) { if let value = $0 { message = value } }
        .onReceive(player.$error) { if let value = $0 { message = value } }
        .alert("Mizzle Audio", isPresented: Binding(get:{ message != nil && !full },set:{ if !$0 { message = nil } })) {
            Button("OK") { library.problem = nil; player.error = nil }
        } message: { Text(message ?? "") }
    }
    private func stack<BodyContent:View>(@ViewBuilder content: () -> BodyContent) -> some View {
        // The page ends where the player bar begins, so the last row can always be reached.
        VStack(spacing:0) {
            NavigationStack { content() }
            if player.track != nil { MiniPlayer { full = true } }
        }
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
                else {
                    Text("Choose your music folder in Files. For nPlayer, look in On My iPhone and select the folder containing your albums.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button { picker = true } label: {
                        Label("Choose music folder",systemImage:"folder.fill").font(.headline)
                            .frame(maxWidth:.infinity).padding(.vertical,9)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                    Label("Plays in place. Your files stay untouched.",systemImage:"lock.fill")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(28).padding(.bottom,22)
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

struct Options: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var look: Look
    @Binding var picker: Bool
    @State private var confirmRefresh = false
    @State private var confirmFolder = false
    @State private var confirmReset = false
    var body: some View {
        Form {
            Group { sections }.listRowBackground(look.surface)
        }
        .navigationTitle("Settings")
        .skinned()
    }
    @ViewBuilder private var sections: some View {
            Section {
                SkinPicker()
            } header: { Text("Skin") } footer: { Text("Cover takes its colours from the album that is playing.") }
            Section {
                Toggle("No gap between songs", isOn: $player.noGap)
            } header: { Text("Playback") } footer: {
                Text("Live albums and mixes run straight on where the files allow it. Songs with different sample rates still have a short gap.")
            }
            Section("Music folder") {
                Label(library.root?.url.lastPathComponent ?? "",systemImage:"folder.fill")
                LabeledContent("Tracks",value:library.catalogue.tracks.count.formatted())
                if let titles = library.titles {
                    LabeledContent("Albums",value:titles.albums.count.formatted())
                }
                LabeledContent("Album folders",value:library.catalogue.albums.count.formatted())
                LabeledContent("Music size",value:ByteCountFormatter.string(fromByteCount:library.catalogue.size,countStyle:.file))
                if let date = library.date { LabeledContent("Indexed",value:date.formatted(date:.abbreviated,time:.shortened)) }
                if library.scanning { ScanStatus() }
                else {
                    Button("Rescan music folder") { library.rescan() }
                    Button("Choose another folder") { confirmFolder = true }
                        .confirmationDialog("Switch to another music folder?", isPresented: $confirmFolder, titleVisibility: .visible) {
                            Button("Choose folder") {
                                // Let this message close before Files opens.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { picker = true }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Its albums replace the ones you see now. Your music files stay where they are. Playlists and favourites belong to each folder, and come back when you choose it again.")
                        }
                }
            }
            Section("Albums") {
                Picker("Group by", selection: Binding(get: { library.useTitles }, set: { library.setGrouping($0) })) {
                    Text("Album title (Mac)").tag(true)
                    Text("Folder").tag(false)
                }
                if let done = library.titleProgress {
                    AlbumProgress(done: done, total: library.catalogue.tracks.count)
                    Text("You can play music while this runs, though it reads more slowly then. Keep Mizzle open to finish reading the tags.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if library.refreshing { Button("Stop refreshing") { library.stopRefresh() } }
                } else if library.useTitles && library.titles != nil {
                    if library.tagsSaved { LabeledContent("Album tags", value: "Saved on this iPhone") }
                    Button("Refresh album tags") { confirmRefresh = true }
                        .disabled(library.scanning)
                        .confirmationDialog("Read the tags of all \(library.catalogue.tracks.count.formatted()) songs again?",
                                            isPresented: $confirmRefresh, titleVisibility: .visible) {
                            Button("Refresh album tags") { library.refreshTags() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("You only need this if albums look wrong. Rescan music folder already picks up new and changed songs.")
                        }
                }
                if let index = library.titles {
                    if index.missingTitle > 0 {
                        LabeledContent("Tracks in Unknown album", value: index.missingTitle.formatted())
                    }
                    if index.unreadable > 0 && library.titleProgress == nil {
                        Text("Couldn’t read tags for \(index.unreadable.formatted()) tracks. Using folder names for those tracks. Rescan to retry.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                Text("Album title combines matching titles across folders and artists, like Mizzle on Mac. Tracks with no album tag share Unknown album. Songs play in track number order. Choose Folder to keep separate editions apart, in file name order.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("About this library") {
                Text("Search matches folders and file names. In album title view it also matches album and artist tags.")
                Text("Rescan after adding or moving music. Newest goes by each file’s date. Playlists and favourites refer to paths in the selected folder. Keep the original app and folder on your phone.")
                Text("The music stays in place. Only the index, artwork cache and your settings are stored here.")
            }.font(.subheadline).foregroundStyle(.secondary)
            Section {
                Button("Start again", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Start Mizzle Audio from the beginning?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Erase and start again", role: .destructive) {
                            player.startAgain()
                            look.skin = .mizzle
                            library.startAgain()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This erases your playlists, favourites, saved album tags and settings in Mizzle, and can’t be undone. Your music files are not touched.")
                    }
            } footer: { Text("Takes Mizzle back to how it was when it was first installed. Your music files are never deleted.") }
            Section {
                LabeledContent("Mizzle Audio for iPhone",value:"0.1.8")
            }
    }
}
