import SwiftUI

/// Which of the Mac's songs are kept on this iPhone. They stay until they're taken off, and play with no Mac and no Wi-Fi.
struct KeptList: Codable, Equatable, Sendable {
    /// The song's place in the Mac's list, and the name of the file it's kept in here.
    private(set) var files: [String: String] = [:]

    /// The name of the file, and where it goes in the Mizzle folder: the same place as on the Mac.
    var places: [String: String] { Dictionary(files.map { ($0.value, $0.key) }, uniquingKeysWith: { min($0, $1) }) }
    mutating func add(_ path: String, _ name: String) { files[path] = name }
    mutating func remove(_ paths: [String]) { for path in paths { files[path] = nil } }
    /// A new list has come. A song that has changed on the Mac is fetched again. One that isn't listed at the moment,
    /// such as when its drive is unplugged, stays as it is.
    mutating func follow(_ name: (String) -> String?) {
        for (path, old) in files { if let new = name(path), new != old { files[path] = new } }
    }
}

@MainActor
final class Keeper: ObservableObject {
    enum Stage: Equatable { case none, some(Int, of: Int), all }

    @Published private(set) var list = KeptList()
    /// The kept songs that have arrived, by path.
    @Published private(set) var here = Set<String>()
    @Published private(set) var size: Int64 = 0
    @Published private(set) var copying = Copying()
    /// The one on its way now.
    private(set) var coming: MacSong?
    /// Why it stopped, when it did.
    @Published var trouble: String?
    @Published private var work: Task<Void, Never>?
    private var root: MusicRoot?
    private var songs: [String: Track] = [:]
    /// Songs have come to or gone from the Mizzle folder, so the iPhone's own library is out of date.
    var moved: (() -> Void)?
    static let stale = "keptChanged"
    private static let file = Store.folder.appendingPathComponent("Kept from the Mac.json")

    init() {
        list = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(KeptList.self, from: $0) } ?? KeptList()
        changed()
    }
    var isEmpty: Bool { list.files.isEmpty }
    var isBusy: Bool { work != nil }
    /// How many are still to come.
    var left: Int { list.files.keys.reduce(0) { $0 + (songs[$1] != nil && !here.contains($1) ? 1 : 0) } }

    func stage(_ wanted: [Track]) -> Stage {
        let kept = wanted.filter { list.files[$0.path] != nil }
        guard !kept.isEmpty else { return .none }
        let done = kept.filter { here.contains($0.path) }.count
        return done == wanted.count ? .all : .some(done, of: wanted.count)
    }
    func keep(_ wanted: [Track], root: MusicRoot) {
        guard root.mac else { return }
        trouble = nil
        self.root = root
        // One an iPhone can't play is no use here.
        var again = Set<String>()
        for song in wanted where Track.formats.contains(song.format.lowercased()) {
            let name = root.onMac(song).name
            list.add(song.path, name)
            again.insert(name)
        }
        copying.ask(wanted.filter { list.files[$0.path] != nil && !here.contains($0.path) })
        changed(again)
    }
    func remove(_ wanted: [Track]) { remove(paths: wanted.map(\.path)) }
    /// By their places in the Mac's list, which are also their places in the Mizzle folder.
    func remove(paths: [String]) {
        list.remove(paths)
        copying.drop(paths)
        trouble = nil
        changed()
    }
    /// Gives up on what hasn't arrived. What has arrived stays.
    func stopCopying() { remove(paths: copying.asked.keys.filter { !copying.arrived.contains($0) }) }
    func seenFinish() { copying.seen(); trouble = nil }
    func removeAll() {
        list = KeptList()
        copying = Copying()
        trouble = nil
        changed()
    }
    /// The Mac's list is showing, or has a newer version.
    func follow(_ root: MusicRoot, _ songs: [String: Track]) {
        guard root.mac else { return }
        self.root = root
        self.songs = songs
        list.follow { path in songs[path].map { root.onMac($0).name } }
        changed()
    }
    func tryAgain() { trouble = nil; copying.retry(); changed() }

    private func changed(_ again: Set<String> = []) {
        try? JSONEncoder().encode(list).write(to: Self.file, options: .atomic)
        work?.cancel()
        let places = list.places
        guard let root else {
            work = Task { [weak self] in
                let result = await MacSongs.shared.keep(places, again: again)
                guard let self, !Task.isCancelled else { return }
                settle(result)
                size = await MacSongs.shared.keptSize()
                if !Task.isCancelled { work = nil }
            }
            return
        }
        let all = list.files.keys.compactMap { songs[$0] }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        work = Task { [weak self] in
            let result = await MacSongs.shared.keep(places, again: again)
            guard let self, !Task.isCancelled else { return }
            settle(result)
            let wanted = all.filter { self.list.files[$0.path] != nil }
            let there = await Task.detached { wanted.filter { root.readable($0) != nil }.map(\.path) }.value
            guard !Task.isCancelled else { return }
            here = Set(there)
            copying.begin(wanted, here: here)
            size = await MacSongs.shared.keptSize()
            var came = false
            defer { if came { moved?() } }
            for song in wanted where !here.contains(song.path) {
                do {
                    let one = root.onMac(song)
                    coming = one
                    _ = try await MacSongs.shared.get(one, early: true)
                    try Task.checkCancellation()
                    here.insert(song.path)
                    copying.came(song.path)
                    came = true
                    UserDefaults.standard.set(true, forKey: Self.stale)
                    size += song.bytes
                } catch let issue as MacSongIssue where issue == .space {
                    trouble = "There isn’t enough free space on this iPhone for the rest."
                    break
                } catch {
                    if Task.isCancelled { return }
                    // This one has changed or can't be read. The others may be fine.
                    trouble = "\(song.title): \(error.localizedDescription)"
                }
            }
            if !Task.isCancelled { work = nil; coming = nil; copying.end() }
        }
    }
    private func settle(_ result: (moved: Bool, lost: Set<String>)) {
        if !result.lost.isEmpty {
            // Deleted in Files, so it isn't fetched again.
            list.remove(list.files.filter { result.lost.contains($0.value) }.map(\.key))
            try? JSONEncoder().encode(list).write(to: Self.file, options: .atomic)
        }
        if result.moved {
            UserDefaults.standard.set(true, forKey: Self.stale)
            moved?()
        }
    }
}

/// Above the player on every screen: how the copying is going, and when it has finished.
struct CopyBar: View {
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var look: Look
    @State private var part = 0.0
    @State private var confirm = false
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount:max(bytes,0),countStyle:.file) }
    var body: some View {
        let now = keeper.copying
        if now.isGoing {
            let done = Double(now.bytesDone) + part * Double(keeper.coming?.bytes ?? 0), all = Double(max(now.bytes,1))
            let share = min(max(done / all,0),1)
            box {
                VStack(alignment:.leading,spacing:6) {
                    Text("Copying to this iPhone · \(now.done.formatted()) of \(now.total.formatted()) songs").font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
                    ProgressView(value:share,total:1).tint(look.accent)
                    Text(link.phase == .ready ? "\(Int(share * 100))% · \(size(now.bytes - Int64(done))) to go" : "Waiting for your Mac. It carries on when it’s back.")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                close("Stop copying") { confirm = true }
            }
            .confirmationDialog("Stop copying?",isPresented:$confirm,titleVisibility:.visible) {
                Button("Stop copying",role:.destructive) { keeper.stopCopying() }
                Button("Carry on",role:.cancel) {}
            } message: { Text("The songs that have arrived stay on this iPhone.") }
            .task {
                while !Task.isCancelled {
                    if let one = keeper.coming { part = await MacSongs.shared.progress(one) ?? 0 } else { part = 0 }
                    try? await Task.sleep(nanoseconds:400_000_000)
                }
            }
        } else if let end = now.finished {
            box {
                Image(systemName:end.missed == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.title2)
                    .foregroundStyle(end.missed == 0 ? Color.green : Color.orange)
                VStack(alignment:.leading,spacing:3) {
                    Text(end.missed == 0 ? "Finished copying" : "\(end.missed == 1 ? "1 song" : "\(end.missed.formatted()) songs") couldn’t be copied").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(end.missed > 0 ? keeper.trouble ?? "The rest are on this iPhone." : (end.songs == 1 ? "1 song is" : "\(end.songs.formatted()) songs are") + " on this iPhone and ready to play.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength:0)
                if end.missed > 0 { Button("Try again") { keeper.tryAgain() }.font(.footnote.weight(.semibold)) }
                close("Close") { keeper.seenFinish() }
            }
        }
    }
    private func close(_ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action:act) { Image(systemName:"xmark").font(.footnote.bold()).foregroundStyle(.secondary).frame(width:36,height:40).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(name)
    }
    private func box<Inside: View>(@ViewBuilder _ inside: () -> Inside) -> some View {
        VStack(spacing:0) {
            Divider()
            HStack(spacing:10) { inside() }.padding(.leading,16).padding(.trailing,8).padding(.vertical,8)
        }.barBackground()
    }
}

/// While albums are being picked: how many, and what to do with them.
struct PickBar: View {
    @EnvironmentObject private var stage: Stage
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var look: Look
    @State private var confirm = false
    @State private var full: String?
    private var count: Int { stage.picks.albums.count }
    private var name: String { count == 1 ? stage.picks.albums[0].title : "\(count.formatted()) albums" }
    private var some: Bool { count > 0 }
    var body: some View {
        VStack(spacing:0) {
            Divider()
            HStack {
                Text(some ? "\(count == 1 ? "1 album" : name) · \(ByteCountFormatter.string(fromByteCount:stage.picks.bytes,countStyle:.file))" : "Tap the albums you want")
                    .font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1)
                Spacer()
                Button("Cancel") { stage.stopPicking() }.font(.subheadline)
            }.padding(.horizontal,16).padding(.top,10)
            HStack(spacing:0) {
                if library.showsMac { act("Keep","arrow.down.circle") { keep() } }
                if canTakeOff { act("Take off","minus.circle") { confirm = true } }
                act("Playlist","text.badge.plus") {
                    stage.adding = Adding(songs:stage.picks.songs,name:name)
                    stage.stopPicking()
                }
                act("Play","play.fill") {
                    player.play(stage.picks.songs,root:library.root,stamp:library.date)
                    stage.stopPicking()
                }
                act("Play next","text.line.first.and.arrowtriangle.forward") {
                    player.playNext(stage.picks.songs,root:library.root,stamp:library.date)
                    stage.stopPicking()
                }
            }.padding(.horizontal,8).padding(.vertical,6)
        }
        .barBackground()
        .confirmationDialog("Take these off this iPhone?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Take them off",role:.destructive) { takeOff() }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Only the copies kept from your Mac are removed. The files on your Mac aren’t touched.") }
        .alert("Not enough space",isPresented:Binding(get:{ full != nil },set:{ if !$0 { full = nil } })) { Button("OK") {} } message: { Text(full ?? "") }
    }
    private func act(_ word: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action:run) {
            VStack(spacing:4) {
                Image(systemName:symbol).font(.title3).frame(height:24)
                Text(word).font(.caption2).lineLimit(1)
            }.frame(maxWidth:.infinity).frame(height:48).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(some ? look.accent : Color.secondary).disabled(!some)
    }
    private var canTakeOff: Bool {
        if library.showsMac ? keeper.isEmpty : library.kept.isEmpty { return false }
        return stage.picks.albums.contains { $0.songs.contains { library.showsMac ? keeper.list.files[$0.path] != nil : library.kept[$0.path] != nil } }
    }
    private func keep() {
        guard let root = library.root else { return }
        let songs = stage.picks.songs.filter { !keeper.here.contains($0.path) }
        let needed = songs.reduce(Int64(0)) { $0 + $1.bytes }
        if let free = try? OwnFolder.url.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity, needed + 300_000_000 > Int64(free) {
            func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
            full = "These need \(size(needed)), and this iPhone has \(size(Int64(free))) free. Pick fewer albums."
            return
        }
        keeper.keep(stage.picks.songs,root:root)
        stage.stopPicking()
    }
    private func takeOff() {
        let songs = stage.picks.songs
        if library.showsMac { keeper.remove(songs) } else {
            let paths = Set(songs.map(\.path))
            player.forget { library.isKeptCopy($0) && paths.contains($0.path) }
            keeper.remove(paths:songs.compactMap { library.kept[$0.path] })
        }
        stage.stopPicking()
    }
}

/// Starts picking albums.
struct SelectButton: View {
    @EnvironmentObject private var stage: Stage
    var body: some View {
        Button { if stage.picking { stage.stopPicking() } else { stage.picking = true } } label: {
            Image(systemName:stage.picking ? "checkmark.circle.fill" : "checkmark.circle").font(.title3).frame(width:36,height:32).contentShape(Rectangle())
        }.accessibilityLabel(stage.picking ? "Stop selecting" : "Select albums")
    }
}

/// On an album or playlist of the Mac's.
struct KeepButton: View {
    let songs: [Track]
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var look: Look
    @State private var confirm = false
    var body: some View {
        let stage = keeper.stage(songs)
        Button {
            guard let root = library.root else { return }
            if stage == .none { keeper.keep(songs,root:root) } else { confirm = true }
        } label: {
            Group {
                switch stage {
                case .none: Label("Keep on this iPhone",systemImage:"arrow.down.circle")
                case .some(let done, let all): Label("Keeping · \(done) of \(all)",systemImage:"arrow.down.circle.dotted")
                case .all: Label("Kept on this iPhone",systemImage:"checkmark.circle.fill").foregroundStyle(look.accent)
                }
            }.font(.footnote.weight(.medium).monospacedDigit()).lineLimit(1).frame(height:20)
        }
        .controlSize(.small).buttonStyle(.bordered)
        .confirmationDialog("Take these off this iPhone?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Take them off",role:.destructive) { keeper.remove(songs) }
            if case .some = stage, let root = library.root { Button("Keep all of them") { keeper.keep(songs,root:root) } }
            Button("Cancel",role:.cancel) {}
        } message: { Text("The files on your Mac aren’t touched. You can keep them again whenever the Mac is there.") }
    }
}

/// On an album in the iPhone's own library that has songs kept from the Mac.
struct TakeOffButton: View {
    let songs: [Track]
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var look: Look
    @State private var confirm = false
    var body: some View {
        let places = songs.compactMap { library.kept[$0.path] }
        if !places.isEmpty {
            Button { confirm = true } label: {
                Label("Kept from your Mac",systemImage:"checkmark.circle.fill").foregroundStyle(look.accent)
                    .font(.footnote.weight(.medium)).lineLimit(1).frame(height:20)
            }
            .controlSize(.small).buttonStyle(.bordered)
            .confirmationDialog("Take these off this iPhone?",isPresented:$confirm,titleVisibility:.visible) {
                Button("Take them off",role:.destructive) {
                    player.forget { library.isKeptCopy($0) && songs.contains($0) }
                    keeper.remove(paths:places)
                }
                Button("Cancel",role:.cancel) {}
            } message: { Text("Only the copies kept from your Mac are removed. The files on your Mac aren’t touched.") }
        }
    }
}

/// The albums that play without the Mac.
struct KeptView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    var body: some View { if library.showsMac { fromMac } else { here } }
    /// In the iPhone's own library, where they're ordinary songs in the Mizzle folder.
    private var here: some View {
        let albums = library.shelf.albums.compactMap { album -> Album? in
            let songs = album.songs.filter { library.kept[$0.path] != nil }
            if songs.isEmpty { return nil }
            return songs.count == album.songs.count ? album : Album(id:"kept|" + album.id,songs:songs,title:album.title,artist:album.artist,preferEmbedded:album.preferEmbedded)
        }
        let songs = albums.flatMap(\.songs)
        return VStack(spacing:8) {
            if !albums.isEmpty {
                Text((songs.count == 1 ? "1 song" : "\(songs.count.formatted()) songs") + " · " + ByteCountFormatter.string(fromByteCount:songs.reduce(0) { $0 + $1.bytes },countStyle:.file))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                if keeper.isBusy && keeper.left > 0 { Text("\(keeper.left.formatted()) more on the way").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                AlbumGrid(albums:albums)
            } else if library.scanning || keeper.isBusy {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if !keeper.isEmpty && !library.followsOwn {
                ContentUnavailableView {
                    Label("Not in your library",systemImage:"folder.badge.questionmark")
                } description: { Text("Kept songs are in Mizzle’s own folder, and you’re not using that folder at the moment.") } actions: {
                    Button("Use Mizzle’s own folder") { library.useKept() }
                }
            } else {
                ContentUnavailableView("Nothing kept yet",systemImage:"arrow.down.circle",description:Text("Show the Mac’s music, open an album and tap Keep on this iPhone."))
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle("Kept on this iPhone")
        .toolbar { ToolbarItem(placement:.topBarTrailing) { SelectButton() } }
        .skinned()
    }
    private var fromMac: some View {
        let albums = library.shelf.albums.filter { album in album.songs.contains { keeper.list.files[$0.path] != nil } }
        return VStack(spacing:8) {
            if keeper.isEmpty {
                ContentUnavailableView("Nothing kept yet",systemImage:"arrow.down.circle",description:Text("Open one of the Mac’s albums and tap Keep on this iPhone."))
            } else {
                KeptStatus().padding(.horizontal)
                AlbumGrid(albums:albums)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle("Kept on this iPhone")
        .toolbar { ToolbarItem(placement:.topBarTrailing) { SelectButton() } }
        .skinned()
    }
}

struct KeptStatus: View {
    @EnvironmentObject private var keeper: Keeper
    @EnvironmentObject private var link: MacLink
    var body: some View {
        VStack(spacing:4) {
            Text("\(keeper.here.count == 1 ? "1 song" : "\(keeper.here.count.formatted()) songs") · \(ByteCountFormatter.string(fromByteCount:keeper.size,countStyle:.file))")
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            if let trouble = keeper.trouble {
                Text(trouble).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
                Button("Try again") { keeper.tryAgain() }.font(.caption)
            } else if keeper.left > 0 {
                Text(link.phase == .ready ? "\(keeper.left.formatted()) more on the way. Keep Mizzle open until they’re done." : "\(keeper.left.formatted()) more will come when your Mac is there.")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }
}
