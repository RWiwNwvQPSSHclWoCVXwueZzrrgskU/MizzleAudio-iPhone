import SwiftUI

/// Which of the Mac's songs are kept on this iPhone. They stay until they're taken off, and play with no Mac and no Wi-Fi.
struct KeptList: Codable, Equatable, Sendable {
    /// The song's place in the Mac's list, and the name of the file it's kept in here.
    private(set) var files: [String: String] = [:]

    var names: Set<String> { Set(files.values) }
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
    /// Why it stopped, when it did.
    @Published var trouble: String?
    @Published private var work: Task<Void, Never>?
    private var root: MusicRoot?
    private var songs: [String: Track] = [:]
    private static let file = Store.folder.appendingPathComponent("Kept from the Mac.json")

    init() {
        list = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(KeptList.self, from: $0) } ?? KeptList()
        let names = list.names
        Task { await MacSongs.shared.keep(names) }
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
        // One an iPhone can't play is no use here.
        for song in wanted where Track.formats.contains(song.format.lowercased()) { list.add(song.path, root.onMac(song).name) }
        changed()
    }
    func remove(_ wanted: [Track]) {
        list.remove(wanted.map(\.path))
        trouble = nil
        changed()
    }
    func removeAll() {
        list = KeptList()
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
    func tryAgain() { trouble = nil; changed() }

    private func changed() {
        try? JSONEncoder().encode(list).write(to: Self.file, options: .atomic)
        work?.cancel()
        let names = list.names
        guard let root else { work = nil; Task { await MacSongs.shared.keep(names) }; return }
        let wanted = list.files.keys.compactMap { songs[$0] }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        work = Task { [weak self] in
            await MacSongs.shared.keep(names)
            let there = await Task.detached { wanted.filter { root.readable($0) != nil }.map(\.path) }.value
            guard let self, !Task.isCancelled else { return }
            here = Set(there)
            size = await MacSongs.shared.keptSize()
            for song in wanted where !here.contains(song.path) {
                do {
                    _ = try await MacSongs.shared.get(root.onMac(song), early: true)
                    try Task.checkCancellation()
                    here.insert(song.path)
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
            if !Task.isCancelled { work = nil }
        }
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

/// The albums that play without the Mac.
struct KeptView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var keeper: Keeper
    var body: some View {
        let albums = library.shelf.albums.filter { album in album.songs.contains { keeper.list.files[$0.path] != nil } }
        VStack(spacing:8) {
            if keeper.isEmpty {
                ContentUnavailableView("Nothing kept yet",systemImage:"arrow.down.circle",description:Text("Open one of the Mac’s albums and tap Keep on this iPhone."))
            } else {
                KeptStatus().padding(.horizontal)
                AlbumGrid(albums:albums)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .navigationTitle("Kept on this iPhone")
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
