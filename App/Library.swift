import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// Mizzle's own folder, shown in Files under On My iPhone. An option for people with no music folder yet.
enum OwnFolder {
    static let key = "own"
    static let name = "Mizzle Audio"
    // The real path, so that it matches the paths found when the folder is read.
    static let url: URL = {
        let found = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let real = realpath(found.path, nil) else { return found }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }()
    static let samples = Bundle.main.url(forResource: "Sample", withExtension: nil)

    static func holds(_ other: URL) -> Bool {
        guard let real = realpath(other.path, nil) else { return false }
        defer { free(real) }
        let path = String(cString: real)
        return path == url.path || path.hasPrefix(url.path + "/")
    }
    static var isEmpty: Bool {
        !(FileManager.default.subpaths(atPath: url.path) ?? []).contains { Track.formats.contains(($0 as NSString).pathExtension.lowercased()) }
    }
}

/// Albums kept from the Mac, in Mizzle's own folder where Files shows them.
enum KeptFolder {
    static let name = "From the Mac"
    static let url = OwnFolder.url.appendingPathComponent(name, isDirectory: true)
    /// The song's place on the Mac, or nil when it isn't one of these.
    static func place(_ path: String) -> String? { path.hasPrefix(name + "/") ? String(path.dropFirst(name.count + 1)) : nil }
    /// What stays the same wherever a song's folder is put: its album folder, its name and its size.
    static func mark(_ track: Track, _ path: String) -> String { path.split(separator: "/").suffix(2).joined(separator: "/") + "|\(track.bytes)" }

    /// Songs the person has in another folder already aren't shown a second time. `kept` has what to show, and its place on the Mac.
    static func merge(_ parts: [Part]) -> (songs: [Track], kept: [String: String]) {
        let own = parts.first { $0.folder.key == OwnFolder.key }
        let mine = (own?.tracks ?? []).filter { place($0.path) != nil }
        if mine.isEmpty { return (parts.flatMap { part in part.tracks.map { $0.marked(part.mark) } }, [:]) }
        let wanted = Set(mine.map { mark($0, $0.path) })
        var twins: [String: String] = [:]
        var songs: [Track] = []
        for part in parts {
            for track in part.tracks where part.folder.key != OwnFolder.key || place(track.path) == nil {
                let shown = track.marked(part.mark)
                songs.append(shown)
                let m = mark(track, track.path)
                if wanted.contains(m), twins[m] == nil { twins[m] = shown.path }
            }
        }
        var kept: [String: String] = [:]
        for track in mine {
            if let twin = twins[mark(track, track.path)] { kept[twin] = place(track.path) }
            else {
                let shown = track.marked(own?.mark ?? "")
                songs.append(shown)
                kept[shown.path] = place(track.path)
            }
        }
        return (songs, kept)
    }
}

/// One folder, with permission to read it for as long as this is kept.
final class MusicFolder: @unchecked Sendable {
    let url: URL
    let key: String
    // Mizzle's own folder needs no permission from Files.
    private let borrowed: Bool
    init(_ url: URL, key: String) throws {
        self.url = url
        self.key = key
        borrowed = url.startAccessingSecurityScopedResource()
        guard borrowed || OwnFolder.holds(url) else { throw AccessIssue.noAccess }
    }
    /// A folder on the Mac. Nothing in it can be opened from here. It only says where things are.
    init(onMac path: String, key: String) {
        url = URL(fileURLWithPath: path, isDirectory: true)
        self.key = key
        borrowed = false
    }
    deinit { if borrowed { url.stopAccessingSecurityScopedResource() } }
    func file(_ path: String) -> URL { url.appendingPathComponent(path, isDirectory: false) }
    func bookmark() throws -> Data {
        if key == OwnFolder.key { return Data() }
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    var isThere: Bool { (try? url.checkResourceIsReachable()) ?? false }
    var realPath: String {
        guard let real = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(real) }
        return String(cString: real)
    }
}

/// One followed folder, ready to use, with the songs found in it.
struct Part: Sendable {
    let folder: MusicFolder
    let mark: String
    let tracks: [Track]          // as they are named inside the folder
    let date: Date
}

/// Every followed folder that can be reached, as one library.
final class MusicRoot: @unchecked Sendable {
    let key: String
    let parts: [Part]
    private let marks: [String]
    /// The Mac's library, shown here from its list. Its songs play on the Mac.
    let mac: Bool
    /// How long the Mac's songs are, by path.
    let lengths: [String: Double]
    /// What the player shows for them, by path.
    let names: [String: Tags]
    init(key: String, parts: [Part], mac: Bool = false, lengths: [String: Double] = [:], names: [String: Tags] = [:]) {
        self.key = key
        self.mac = mac
        self.lengths = lengths
        self.names = names
        self.parts = parts
        marks = parts.map(\.mark)
    }
    func part(of track: Track) -> Part? { FolderBook.owner(of: track.path, marks: marks).map { parts[$0.index] } }
    /// Where a song is, starting from the folder being followed.
    func location(_ track: Track) -> String {
        guard let (i, path) = FolderBook.owner(of: track.path, marks: marks) else { return "Not in your library right now" }
        let folder = parts[i].folder
        let first = folder.key == OwnFolder.key ? OwnFolder.name : folder.url.lastPathComponent
        return ([first] + path.split(separator: "/").dropLast().map(String.init)).joined(separator: " › ")
    }
    /// How the Mac is told which song is meant.
    func sending(_ track: Track) -> RemoteSong {
        guard let (i, path) = FolderBook.owner(of: track.path, marks: marks) else { return RemoteSong(path: track.path, folder: "", bytes: track.bytes) }
        if mac { return RemoteSong(path: parts[i].folder.file(path).path, folder: RemoteSong.onMac, bytes: track.bytes) }
        // One kept from the Mac is looked for where it came from.
        if parts[i].folder.key == OwnFolder.key, let place = KeptFolder.place(path) { return RemoteSong(path: place, folder: "", bytes: track.bytes) }
        return RemoteSong(path: path, folder: parts[i].folder.url.lastPathComponent, bytes: track.bytes)
    }
    /// The Mac's own copy, for bringing it over.
    func onMac(_ track: Track) -> MacSong { MacSong(path: file(track).path, bytes: track.bytes, revision: track.revision) }
    /// Where the song can be read from right now. nil for one that is still on the Mac.
    func readable(_ track: Track) -> URL? { mac ? MacSongs.shared.here(onMac(track)) : file(track) }
    func file(_ track: Track) -> URL {
        guard let (i, path) = FolderBook.owner(of: track.path, marks: marks) else {
            return URL(fileURLWithPath: "/nowhere/" + track.path)
        }
        return parts[i].folder.file(path)
    }
}

/// The Mac's list, made ready to show.
struct MacShelf: Sendable {
    let stamp: String
    let base: String
    let tracks: [Track]
    let tags: [String: AlbumTag]        // by revision, as they are for songs on the iPhone
    let lengths: [String: Double]
    let names: [String: Tags]
    static let file = Store.folder.appendingPathComponent("Mac library.json")

    init(_ data: Data) throws {
        let list = try JSONDecoder().decode(RemoteShelf.self, from: data)
        guard list.isSound else { throw RemoteIssue.garbled }
        stamp = list.stamp
        base = list.base
        var tracks: [Track] = [], tags: [String: AlbumTag] = [:], lengths: [String: Double] = [:], names: [String: Tags] = [:]
        var seen = Set<String>()
        for i in list.file.indices {
            let path = list.inside(i)
            guard Track.safe(path), seen.insert(path).inserted else { continue }
            let track = Track(path: path, bytes: max(0, list.bytes[i]), modified: Double(list.modified[i]))
            tracks.append(track)
            let number = list.number[i], disc = list.disc?[i] ?? 0
            tags[track.revision] = AlbumTag(title: list.albums[list.album[i]], artist: list.artists[list.artist[i]],
                                            number: number > 0 ? number : nil,
                                            disc: disc > 0 ? disc : AlbumOrder.disc(inFile: list.file[i], number: number),
                                            genre: list.genre.flatMap { which in list.genres.map { $0[which[i]] } })
            func some(_ text: String) -> String? { text.isEmpty ? nil : text }
            names[path] = Tags(title: some(list.title[i]), artist: some(list.artists[list.artist[i]]), album: some(list.albums[list.album[i]]))
            if list.seconds[i] > 0 { lengths[path] = Double(list.seconds[i]) }
        }
        self.tracks = tracks.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        self.tags = tags
        self.lengths = lengths
        self.names = names
    }
}

/// What Settings shows for each folder.
struct FolderRow: Identifiable, Sendable {
    let id: String
    let name: String
    let tracks: Int?             // nil while it can't be reached
    var isOwn: Bool { id == OwnFolder.key }
}

enum AccessIssue: LocalizedError {
    case noAccess, nothing, incomplete(Int), unavailable, already(String), inside(String), around(String), empty(String)
    var errorDescription: String? {
        switch self {
        case .noAccess: return "Choose your music folder again to allow access in Files."
        case .nothing: return "No supported audio files were found. Choose the folder containing the albums."
        case .incomplete(let n): return "Couldn’t read \(n) items. The last complete index was kept. Check folder access and rescan."
        case .already(let name): return "Mizzle is already following \(name)."
        case .inside(let name): return "That folder is inside \(name), which Mizzle is already following. Rescan to pick up new music."
        case .around(let name): return "That folder has \(name) inside it. Remove \(name) first, so its songs aren’t listed twice."
        case .empty(let name): return "No music was found in \(name) this time, so its songs were left as they were. Check that it’s connected, then rescan."
        case .unavailable: return "This folder is unavailable. Check it in Files, then choose it again."
        }
    }
}

/// Where the index and tags are kept. iOS may empty the caches folder when space is short, so they live
/// in Application Support, left out of backups because they can be made again.
enum Store {
    static let folder: URL = {
        let fm = FileManager.default
        var url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mizzle", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    static let old = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    /// Drops the index and tags of folders that are no longer remembered. Never touches music.
    static func tidy(keeping keys: [String]) {
        let fm = FileManager.default
        for place in [folder, old] {
            for name in (try? fm.contentsOfDirectory(atPath: place.path)) ?? []
            where (name.hasPrefix("Index-") || name.hasPrefix("AlbumTags-") || name.hasPrefix("Queue-")) && !keys.contains(where: { name.contains($0) }) {
                try? fm.removeItem(at: place.appendingPathComponent(name))
            }
        }
    }
}

/// What's been played. There's no limit on how many songs it covers. It can't be made again, so unlike the index
/// it's kept where iPhone backups include it.
enum PlayLog {
    static let rewindLog = RewindRecorder(folder: folder, queue: queue)
    private static let queue = DispatchQueue(label: "mizzle.plays", qos: .utility)
    static let folder: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mizzle History", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private static func file(_ key: String) -> URL { folder.appendingPathComponent("Plays-" + key + ".plist") }

    static func load(_ key: String) -> Plays {
        queue.sync {
            if let data = try? Data(contentsOf: file(key)), let found = try? PropertyListDecoder().decode(Plays.self, from: data) { return found }
            // Before 0.6.7 it was kept with the settings, and only covered 5,000 songs.
            let old = "plays-" + key
            guard let data = UserDefaults.standard.data(forKey: old), let found = try? JSONDecoder().decode(Plays.self, from: data) else { return Plays() }
            if write(found, key) { UserDefaults.standard.removeObject(forKey: old) }
            return found
        }
    }
    static func save(_ plays: Plays, _ key: String) { queue.async { _ = write(plays, key) } }
    static func clear() {
        queue.sync {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }
    private static func write(_ plays: Plays, _ key: String) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(plays) else { return false }
        return (try? data.write(to: file(key), options: .atomic)) != nil
    }
}

struct Snapshot: Codable {
    let date: Date
    let tracks: [Track]
    static func destination(_ key: String) -> URL {
        Store.folder.appendingPathComponent("Index-" + key + ".plist")
    }
    static func restore(_ key: String) -> Snapshot? {
        let before = Store.old.appendingPathComponent("Index-" + key + ".plist")
        if !FileManager.default.fileExists(atPath: destination(key).path) {
            try? FileManager.default.moveItem(at: before, to: destination(key))
        }
        guard let data = try? Data(contentsOf: destination(key), options: .mappedIfSafe),
              let snapshot = try? PropertyListDecoder().decode(Self.self, from: data),
              !snapshot.tracks.isEmpty, snapshot.tracks.allSatisfy({ Track.safe($0.path) && $0.bytes >= 0 }) else { return nil }
        return snapshot
    }
}

enum Indexer {
    static func scan(_ root: MusicFolder, progress: (Int) -> Void) throws -> Snapshot {
        var problem: NSError?
        var skipped = 0
        var tracks: [Track] = []
        var seen = Set<String>()
        var aborted = false
        NSFileCoordinator().coordinate(readingItemAt: root.url, options: .withoutChanges, error: &problem) { folder in
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
            let fm = FileManager.default
            guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _,_ in
                skipped += 1
                return !Task.isCancelled
            }) else { skipped += 1; return }
            for case let url as URL in files {
                if Task.isCancelled { aborted = true; break }
                autoreleasepool {
                    guard Track.formats.contains(url.pathExtension.lowercased()) else { return }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let values = try? url.resourceValues(forKeys: Set(keys)) else { skipped += 1; return }
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { return }
                    guard url.path.hasPrefix(prefix) else { skipped += 1; return }
                    let name = String(url.path.dropFirst(prefix.count))
                    guard Track.safe(name), seen.insert(name).inserted else { skipped += 1; return }
                    tracks.append(Track(path: name, bytes: Int64(values.fileSize ?? 0),
                                        modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0))
                    if tracks.count % 500 == 0 { progress(tracks.count) }
                }
            }
        }
        if aborted || Task.isCancelled { throw CancellationError() }
        if let problem { throw problem }
        if skipped != 0 { throw AccessIssue.incomplete(skipped) }
        tracks.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return Snapshot(date: Date(), tracks: tracks)
    }
}

// The first answer wins, whether it comes from the file or from the time limit.
final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Value?, Never>?
    init(_ waiting: CheckedContinuation<Value?, Never>) { self.waiting = waiting }
    /// What `work` finds, or nil if it takes longer than this.
    static func within(_ seconds: Double, _ work: @escaping @Sendable () async -> Value?) async -> Value? {
        await withCheckedContinuation { waiting in
            let answer = FirstAnswer(waiting)
            let limit = Task.detached {
                do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
                answer.give(nil)
            }
            Task.detached(priority: .utility) {
                answer.give(await work())
                limit.cancel()
            }
        }
    }
    func give(_ tag: Value?) {
        lock.lock()
        let next = waiting
        waiting = nil
        lock.unlock()
        next?.resume(returning: tag)
    }
}

private enum AlbumReader {
    // AVFoundation can hang on a damaged file. One bad song must not hold up the rest.
    private static func bounded(_ track: Track, root: MusicFolder) async -> AlbumTag? {
        // Music comes first. Reading slows down while a song is playing.
        if Quiet.shared.needed { try? await Task.sleep(nanoseconds: 45_000_000) }
        guard !Task.isCancelled else { return nil }
        return await FirstAnswer.within(20) { await read(track, root: root) }
    }

    private static func read(_ track: Track, root: MusicFolder) async -> AlbumTag? {
        guard !Task.isCancelled else { return nil }
        let url = root.file(track.path)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        do {
            let items = try await asset.load(.commonMetadata)
            var title = ""
            var artist = ""
            for item in items {
                if item.commonKey == .commonKeyAlbumName {
                    title = try await item.load(.stringValue) ?? ""
                } else if item.commonKey == .commonKeyArtist {
                    artist = (try? await item.load(.stringValue)) ?? ""
                }
            }
            var number: Int?
            var disc: Int?
            var genre = ""
            for item in (try? await asset.load(.metadata)) ?? [] {
                if genre.isEmpty, GenreName.isGenre(item.identifier?.rawValue ?? "") { genre = await kind(item); continue }
                guard let kind = TagNumber.kind(item.identifier?.rawValue ?? "") else { continue }
                if kind == .track, number == nil { number = await value(item) }
                if kind == .disc, disc == nil { disc = await value(item) }
            }
            return AlbumTag(title: title, artist: artist, number: number, disc: disc, genre: genre)
        } catch { return nil }
    }

    private static func kind(_ item: AVMetadataItem) async -> String {
        if let text = (try? await item.load(.stringValue)) ?? nil {
            let name = GenreName.value(text)
            if !name.isEmpty { return name }
        }
        if let data = (try? await item.load(.dataValue)) ?? nil { return GenreName.value(data) ?? "" }
        return ""
    }
    private static func value(_ item: AVMetadataItem) async -> Int? {
        if let text = (try? await item.load(.stringValue)) ?? nil, let n = TagNumber.value(text) { return n }
        if let data = (try? await item.load(.dataValue)) ?? nil { return TagNumber.value(data) }
        return nil
    }

    /// The library's albums from the tags already saved. nil until one folder has nearly all of its tags,
    /// so adding a folder doesn't change how the others look while the new one is read.
    static func opening(_ parts: [Part], _ library: Catalogue) -> TitleIndex? {
        var tags: [String: AlbumTag] = [:]
        var ready = false
        for part in parts {
            let saved = saved(part.tracks, key: part.folder.key)
            ready = ready || saved.ready(for: part.tracks)
            tags.merge(saved.marked(part.tracks, part.mark)) { first, _ in first }
        }
        guard ready else { return nil }
        return TitleIndex(tracks: library.tracks, cache: tags)
    }

    // Only the scanner mutates the cache. Keep the number of open assets bounded.
    static func build(_ parts: [Part], library: Catalogue, retry: Bool, refresh: Bool, genres: Bool, shown: Bool,
                      progress: @Sendable (Int) async -> Void) async throws -> (TitleIndex?, Bool) {
        var tags: [String: AlbumTag] = [:]
        var written = true, changed = false
        var before = 0
        for part in parts {
            let (found, saved, read) = try await fill(part, retry: retry, refresh: refresh, genres: genres) { [before] in await progress(before + $0) }
            tags.merge(found.marked(part.tracks, part.mark)) { first, _ in first }
            written = written && saved
            changed = changed || read
            before += part.tracks.count
        }
        try Task.checkCancellation()
        return (shown && !changed ? nil : TitleIndex(tracks: library.tracks, cache: tags), written)
    }

    /// Reads the tags that are missing from one folder.
    private static func fill(_ part: Part, retry: Bool, refresh: Bool, genres: Bool,
                             progress: @Sendable (Int) async -> Void) async throws -> (SavedTags, Bool, Bool) {
        let tracks = part.tracks, root = part.folder
        var cache = saved(tracks, key: root.key)
        try Task.checkCancellation()
        let pending = cache.pending(tracks, retry: retry, refresh: refresh, genres: genres)
        if pending.isEmpty { return (cache, true, false) }
        var done = tracks.count - pending.count
        await progress(done)
        var written = true
        var checkpoint = done
        for start in stride(from: 0, to: pending.count, by: 128) {
            try Task.checkCancellation()
            let end = min(start + 128, pending.count)
            let batch = pending[start..<end]
            await withTaskGroup(of: (String, AlbumTag?).self) { group in
                var todo = batch.makeIterator()
                for _ in 0..<3 {
                    if let track = todo.next() {
                        group.addTask { (track.revision, await bounded(track, root: root)) }
                    }
                }
                for await (revision, result) in group {
                    cache.record(revision, result)
                    if !Task.isCancelled, let track = todo.next() {
                        group.addTask { (track.revision, await bounded(track, root: root)) }
                    }
                }
            }
            try Task.checkCancellation()
            done += batch.count
            await progress(done)
            if done == tracks.count || done - checkpoint >= 1024 {
                written = write(cache, key: root.key)
                checkpoint = done
            }
        }
        try Task.checkCancellation()
        return (cache, written, true)
    }

    private static func file(_ key: String) -> URL {
        Store.folder.appendingPathComponent("AlbumTags-v3-" + key + ".plist")
    }
    // 0.1.2 kept its tags in the caches folder. Use them, so nothing has to be read again.
    private static func earlier(_ key: String) -> URL {
        Store.old.appendingPathComponent("AlbumTags-v2-" + key + ".plist")
    }
    static func saved(_ tracks: [Track], key: String) -> SavedTags {
        let decoder = PropertyListDecoder()
        if let bytes = try? Data(contentsOf: file(key), options: .mappedIfSafe),
           let found = try? decoder.decode(SavedTags.self, from: bytes) { return found.kept(for: tracks) }
        if let bytes = try? Data(contentsOf: earlier(key), options: .mappedIfSafe),
           let found = try? decoder.decode([String: AlbumTag].self, from: bytes) {
            let moved = SavedTags(tags: found).kept(for: tracks)
            if !moved.tags.isEmpty { _ = write(moved, key: key) }
            return moved
        }
        return SavedTags()
    }
    private static func write(_ tags: SavedTags, key: String) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let bytes = try? encoder.encode(tags), !Task.isCancelled else { return false }
        do { try bytes.write(to: file(key), options: .atomic) } catch { return false }
        try? FileManager.default.removeItem(at: earlier(key))
        return true
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var root: MusicRoot?
    @Published private(set) var catalogue = Catalogue()
    @Published private(set) var date: Date?
    @Published private(set) var useTitles = (UserDefaults.standard.object(forKey: "groupByAlbumTitle") as? Bool) ?? true
    @Published private(set) var titles: TitleIndex?
    @Published private(set) var titleProgress: Int?
    @Published private(set) var tagsSaved = false
    @Published private(set) var refreshing = false
    private var retryFailed = false
    private var albumWork: Task<Void, Never>?
    private var albumTicket = UUID()
    @Published private(set) var shelf = Shelf()
    private var arranging = UUID()
    private var arranged = false

    // MARK: Covers

    /// Whether every cover is read after the album tags, instead of as each one comes on screen.
    @Published private(set) var gathersCovers = UserDefaults.standard.bool(forKey: "gathersCovers")
    /// Covers looked for so far, while they're being gathered.
    @Published private(set) var coversDone: (done: Int, of: Int)?
    @Published private(set) var coversReady = false
    private var coverWork: Task<Void, Never>?

    func setGathersCovers(_ on: Bool) {
        gathersCovers = on
        defaults.set(on, forKey: "gathersCovers")
        defaults.removeObject(forKey: "coversFor")
        stopCovers()
        gatherCovers()
    }
    private func stopCovers() {
        coverWork?.cancel()
        coverWork = nil
        coversDone = nil
        coversReady = false
    }
    /// Waits for the album tags, because they decide which albums there are.
    private func gatherCovers() {
        guard gathersCovers, arranged, !scanning, albumWork == nil, coverWork == nil, !coversReady,
              let root, let date, !root.mac else { return }
        let albums = shelf.albums
        guard !albums.isEmpty else { return }
        // Nothing has changed since they were all gathered.
        let state = root.parts.map { "\($0.folder.key)|\($0.date.timeIntervalSince1970)" }.joined(separator: ",") + "|\(useTitles)|\(albums.count)"
        if defaults.string(forKey: "coversFor") == state { coversReady = true; return }
        coversDone = (0, albums.count)
        coverWork = Task(priority: .utility) {
            for (n, album) in albums.enumerated() {
                // Music comes first, as with the tags.
                if Quiet.shared.needed { try? await Task.sleep(nanoseconds: 120_000_000) }
                guard !Task.isCancelled else { return }
                await Artwork.shared.prepare(album.songs, root: root, stamp: date, preferEmbedded: album.preferEmbedded)
                guard !Task.isCancelled else { return }
                if (n + 1) % 10 == 0 { coversDone = (n + 1, albums.count) }
            }
            defaults.set(state, forKey: "coversFor")
            coversDone = nil
            coverWork = nil
            coversReady = true
        }
    }

    /// Sorts the albums, artists and letters away from the screen, then shows them together.
    private func arrange() {
        let ticket = UUID()
        arranging = ticket
        arranged = false
        stopCovers()
        let albums = titles?.albums ?? catalogue.albums
        let tags = titles?.byPath
        Task {
            let next = await Task.detached(priority: .userInitiated) { Shelf(albums: albums, tags: tags) }.value
            if arranging == ticket { shelf = next; arranged = true; gatherCovers() }
        }
    }

    func setGrouping(_ byTitle: Bool) {
        guard byTitle != useTitles else { return }
        useTitles = byTitle
        defaults.set(byTitle, forKey: "groupByAlbumTitle")
        cancelAlbums()
        titles = byTitle ? macTitles : nil
        arrange()
        if !scanning { readAlbums() }
    }

    private func cancelAlbums() {
        stopCovers()
        albumTicket = UUID()
        albumWork?.cancel()
        albumWork = nil
        titleProgress = nil
        refreshing = false
    }

    /// Reads every song's tags again. The albums on screen and the saved tags stay until new ones replace them.
    func refreshTags() {
        guard useTitles, root != nil, !showsMac, !scanning else { return }
        cancelAlbums()
        readAlbums(refresh: true)
    }
    func stopRefresh() { cancelAlbums(); gatherCovers() }
    /// Looks for genres in songs that were read before Mizzle kept them. If it's interrupted, it carries on next time.
    func findGenres() {
        guard useTitles, root != nil, !showsMac, !scanning else { return }
        defaults.set(true, forKey: "genres")
        cancelAlbums()
        retryFailed = true
        readAlbums()
    }

    private func readAlbums(refresh: Bool = false) {
        guard useTitles, !showsMac, let scope = root, albumWork == nil else { return }
        let ticket = albumTicket
        let library = catalogue
        guard !library.tracks.isEmpty else { return }
        let retry = retryFailed
        let shown = titles != nil, genres = defaults.bool(forKey: "genres")
        retryFailed = false
        refreshing = refresh
        let worker = Task.detached(priority: .utility) { [weak self] in
            try await AlbumReader.build(scope.parts, library: library, retry: retry, refresh: refresh, genres: genres, shown: shown) { [weak self] value in
                await self?.showProgress(value, for: ticket)
            }
        }
        albumWork = Task {
            defer {
                if ticket == albumTicket { titleProgress = nil; albumWork = nil; refreshing = false; gatherCovers() }
            }
            do {
                let (result, saved) = try await withTaskCancellationHandler(operation: {
                    try await worker.value
                }, onCancel: { worker.cancel() })
                guard ticket == albumTicket else { return }
                if let result { titles = result; arrange() }
                tagsSaved = saved
                if !saved { problem = "Albums are ready, but their tags couldn’t be saved. Check free space." }
            } catch {
                if ticket == albumTicket && !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func showProgress(_ value: Int, for ticket: UUID) {
        if ticket == albumTicket { titleProgress = value }
    }

    @Published private(set) var scanning = false
    @Published private(set) var count = 0
    @Published private(set) var favourites = Set<String>()
    @Published private(set) var listeningExtras = ListeningExtras()
    private var extrasKey: String?
    func storeExtras(_ updated: ListeningExtras, key: String) -> Bool {
        guard root?.key == key, extrasKey == key, !leaving,
              let bytes = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(bytes, forKey: "listeningExtras-" + key)
        listeningExtras = updated
        return true
    }
    @Published private(set) var lists: [Mix] = []
    @Published private(set) var plays = Plays() {
        didSet { mostPlayed = plays.most }
    }
    /// Worked out once after each song, because sorting a big collection takes a moment.
    private(set) var mostPlayed: [String] = []
    @Published var problem: String?
    /// Told when a playlist changes: which one, what was in it, and what is now.
    var listChanged: ((UUID, [String], [String]) -> Void)?
    private var work: Task<Void,Never>?
    private var operation = UUID()
    private var began = false
    private let defaults = UserDefaults.standard

    // MARK: Folders

    @Published private(set) var folders: [FolderRow] = []
    /// When the folders were last looked through.
    @Published private(set) var indexed: Date?
    private var book = FolderBook()
    private var parts: [String: Part] = [:]      // by folder key. A folder that can't be reached isn't here.

    var followsOwn: Bool { book.followed.contains { $0.key == OwnFolder.key } }
    var hasSamples: Bool {
        guard followsOwn, let samples = OwnFolder.samples else { return false }
        return Samples.any(from: samples, in: OwnFolder.url)
    }
    var awayCount: Int { folders.filter { $0.tracks == nil }.count }

    private func decode<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        defaults.data(forKey: name).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    private func saveBook() {
        if let data = try? JSONEncoder().encode(book) { defaults.set(data, forKey: "book") }
        Store.tidy(keeping: book.keys)
    }

    func start() {
        guard !began else { return }
        began = true
        if let saved = decode(FolderBook.self, "book") { book = saved }
        else {
            // Before 0.3 there was one folder at a time.
            book = FolderBook(current: decode(Source.self, "folder"), remembered: decode([Source].self, "folders") ?? [])
            if !book.followed.isEmpty { saveBook() }
        }
        if defaults.bool(forKey: "showsMac"), FileManager.default.fileExists(atPath: MacShelf.file.path) { showMac(nil); return }
        if !book.key.isEmpty { readLists(book.key) }
        openPhone()
    }
    /// The iPhone's own library, looking in Mizzle's folder first if albums have been kept or taken off since.
    private func openPhone() {
        let stale = defaults.bool(forKey: Keeper.stale)
        if stale && !followsOwn {
            if FileManager.default.fileExists(atPath: KeptFolder.url.path) { useKept(); return }
            defaults.set(false, forKey: Keeper.stale)
        }
        if !book.key.isEmpty { gather(scan: stale && followsOwn ? [OwnFolder.key] : []) }
    }
    /// Follows Mizzle's own folder for the kept albums, without adding the sample music.
    func useKept() {
        guard let folder = try? MusicFolder(OwnFolder.url, key: OwnFolder.key) else { return }
        gather(scan: [OwnFolder.key], adding: (Source(key: OwnFolder.key, bookmark: Data(), name: OwnFolder.name), folder))
    }
    /// Albums have been kept or taken off. While the Mac's library is showing it can wait.
    func keptChanged() {
        guard began, !defaults.bool(forKey: "showsMac"), !scanning, defaults.bool(forKey: Keeper.stale) else { return }
        openPhone()
    }
    /// Songs kept from the Mac, by path in this library, with their place on the Mac.
    @Published private(set) var kept: [String: String] = [:]
    /// Whether this is the kept copy itself, not one the person already had.
    func isKeptCopy(_ track: Track) -> Bool {
        guard kept[track.path] != nil, let part = root?.part(of: track), part.folder.key == OwnFolder.key else { return false }
        return root?.file(track).path.hasPrefix(KeptFolder.url.path + "/") == true
    }
    private func readLists(_ key: String) {
        extrasKey = key
        listeningExtras = decode(ListeningExtras.self, "listeningExtras-" + key) ?? ListeningExtras()
        favourites = Set(defaults.stringArray(forKey: "stars-" + key) ?? [])
        lists = decode([Mix].self, "lists-" + key) ?? []
        plays = PlayLog.load(key)
    }

    // MARK: The Mac's library

    /// The Mac's list has its own favourites, playlists and history, so the two libraries never mix.
    private static let macKey = "mac"
    private var macTitles: TitleIndex?
    private(set) var macStamp: String?
    /// Goes up when covers that couldn't be fetched are worth asking for again.
    @Published private(set) var pictures = 0
    var showsMac: Bool { root?.mac == true }
    /// On the way back to this iPhone's own music, when nothing should be saved under the old name.
    private var leaving: Bool { showsMac && !defaults.bool(forKey: "showsMac") }

    /// Shows the Mac's library from a list that has just arrived, or from the one saved last time.
    func showMac(_ new: Data?) {
        stopScan()
        cancelAlbums()
        let ticket = operation
        scanning = true
        count = 0
        defaults.set(true, forKey: "showsMac")
        work = Task {
            let made = await Task.detached(priority: .userInitiated) { () -> (MacShelf, Catalogue, TitleIndex, Date)? in
                guard let data = new ?? (try? Data(contentsOf: MacShelf.file)), let shelf = try? MacShelf(data) else { return nil }
                if new != nil { try? data.write(to: MacShelf.file, options: .atomic) }
                let date = (try? FileManager.default.attributesOfItem(atPath: MacShelf.file.path)[.modificationDate]) as? Date
                return (shelf, Catalogue(sorted: shelf.tracks), TitleIndex(tracks: shelf.tracks, cache: shelf.tags), date ?? Date())
            }.value
            guard operation == ticket else { return }
            scanning = false
            work = nil
            guard let (shelf, library, index, day) = made else {
                problem = "The Mac’s list couldn’t be read. Try again."
                if !showsMac { usePhone() }
                return
            }
            if !showsMac { readLists(Self.macKey) }
            let folder = MusicFolder(onMac: shelf.base, key: Self.macKey)
            root = MusicRoot(key: Self.macKey, parts: [Part(folder: folder, mark: "", tracks: shelf.tracks, date: Date(timeIntervalSince1970: 0))],
                             mac: true, lengths: shelf.lengths, names: shelf.names)
            macStamp = shelf.stamp
            kept = [:]
            macTitles = index
            titles = useTitles ? index : nil
            tagsSaved = false
            indexed = day
            catalogue = library
            date = Date()
            arrange()
        }
    }
    /// Goes back to the music on this iPhone, or to the welcome screen when there isn't any.
    func usePhone() {
        defaults.set(false, forKey: "showsMac")
        let new = defaults.bool(forKey: Keeper.stale) && FileManager.default.fileExists(atPath: KeptFolder.url.path)
        guard book.key.isEmpty && !new else { openPhone(); return }
        stopScan()
        cancelAlbums()
        arranging = UUID()
        root = nil
        titles = nil
        catalogue = Catalogue()
        shelf = Shelf()
        date = nil
        forgetMac()
    }
    /// Deletes the saved list. The playlists made from it stay, in case the same Mac comes back.
    func forgetMacList() {
        try? FileManager.default.removeItem(at: MacShelf.file)
        macStamp = nil
        Task { await MacSongs.shared.clear(all: true) }
        if showsMac { usePhone() }
    }
    private func forgetMac() { macTitles = nil }
    func morePictures() { if showsMac { pictures += 1 } }

    /// Opens a followed folder. nil when it isn't there, such as a drive that's been unplugged.
    private func open(_ source: Source) -> MusicFolder? {
        if source.key == OwnFolder.key { return try? MusicFolder(OwnFolder.url, key: source.key) }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: source.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
              let folder = try? MusicFolder(url, key: source.key), folder.isThere else { return nil }
        if stale, let fresh = try? folder.bookmark(), let i = book.followed.firstIndex(where: { $0.key == source.key }) {
            book.followed[i].bookmark = fresh
            saveBook()
        }
        return folder
    }

    /// Adds a folder chosen in Files.
    func add(_ url: URL) {
        do {
            let picked = try MusicFolder(url, key: UUID().uuidString)
            let path = picked.realPath
            if FolderBook.overlap(path, with: OwnFolder.url.path) == .same { _ = addOwnFolder(); return }
            for source in book.followed {
                guard let old = parts[source.key]?.folder else { continue }
                switch FolderBook.overlap(path, with: old.realPath) {
                case .none: continue
                case .same: throw AccessIssue.already(source.name)
                case .inside: throw AccessIssue.inside(source.name)
                case .around: throw AccessIssue.around(source.name)
                }
            }
            let name = url.lastPathComponent
            // One followed before, or one that has lost its connection, gets its playlists and tags back.
            let before = (book.followed.filter { parts[$0.key] == nil } + book.known).first { old in
                if old.key == OwnFolder.key { return false }
                var stale = false
                let place = try? URL(resolvingBookmarkData: old.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
                return place?.standardizedFileURL.path == url.standardizedFileURL.path
            } ?? (book.followed.filter { parts[$0.key] == nil } + book.known).first { old in
                // iOS can lose track of a drive. The same name and the same songs mean it's the same folder.
                guard old.key != OwnFolder.key, old.name == name, let songs = Snapshot.restore(old.key)?.tracks else { return false }
                let some = stride(from: 0, to: songs.count, by: max(1, songs.count / 12)).map { songs[$0] }
                let there = some.filter { FileManager.default.fileExists(atPath: picked.file($0.path).path) }.count
                return there * 2 > some.count
            }
            let folder = try MusicFolder(url, key: before?.key ?? picked.key)
            let source = Source(key: folder.key, bookmark: try folder.bookmark(), name: name)
            gather(scan: [folder.key], adding: (source, folder))
        } catch { problem = error.localizedDescription }
    }

    /// Follows Mizzle's own folder. The first time, the sample music is put in it.
    /// Returns false when there's no music in it yet.
    func addOwnFolder() -> Bool {
        do {
            if !defaults.bool(forKey: "samplesGiven"), let samples = OwnFolder.samples {
                try Samples.add(from: samples, to: OwnFolder.url)
                defaults.set(true, forKey: "samplesGiven")
            }
            let folder = try MusicFolder(OwnFolder.url, key: OwnFolder.key)
            gather(scan: [OwnFolder.key], adding: (Source(key: OwnFolder.key, bookmark: Data(), name: OwnFolder.name), folder))
        } catch { problem = error.localizedDescription }
        return !OwnFolder.isEmpty
    }

    /// Whether a song is in this folder.
    func holds(_ track: Track, in key: String) -> Bool { root?.part(of: track)?.folder.key == key }

    /// Stops following a folder. No files are deleted, and its playlists are kept in case it comes back.
    func remove(_ key: String) {
        stopScan()
        cancelAlbums()
        book.unfollow(key)
        parts[key] = nil
        saveBook()
        assemble(operation)
    }

    func removeSamples() {
        guard let samples = OwnFolder.samples else { return }
        do { try Samples.remove(from: samples, in: OwnFolder.url) } catch { problem = error.localizedDescription }
        gather(scan: [OwnFolder.key])
    }

    func rescan() { gather(scan: Set(book.followed.map(\.key))) }

    /// Looks again for folders that couldn't be reached, such as a drive that's just been plugged in.
    func reconnect() {
        guard root != nil, !showsMac, !scanning, awayCount > 0 else { return }
        if book.followed.contains(where: { parts[$0.key] == nil && open($0) != nil }) { gather(scan: []) }
    }

    /// Forgets everything Mizzle has saved and goes back to the welcome screen. The music itself is never touched.
    func startAgain() {
        stopScan()
        cancelAlbums()
        arranging = UUID()
        root = nil
        book = FolderBook()
        parts = [:]
        folders = []
        indexed = nil
        titles = nil
        catalogue = Catalogue()
        shelf = Shelf()
        date = nil
        favourites = []
        lists = []
        plays = Plays()
        PlayLog.rewindLog.discard()
        listeningExtras = ListeningExtras()
        extrasKey = nil
        PlayLog.clear()
        problem = nil
        tagsSaved = false
        useTitles = true
        gathersCovers = false
        if let name = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: name) }
        Store.tidy(keeping: [])
        try? FileManager.default.removeItem(at: MacShelf.file)
        macStamp = nil
        forgetMac()
        Task {
            await Artwork.shared.clear()
            await Lengths.shared.clear()
            await ListeningScan.shared.clear()
            await MacSongs.shared.clear(all: true)
        }
    }

    func cancel() {
        stopScan()
        readAlbums()
        gatherCovers()
    }
    private func stopScan() {
        operation = UUID()
        work?.cancel()
        work = nil
        scanning = false
    }

    private struct Found: Sendable {
        let folder: MusicFolder
        let tracks: [Track]
        let date: Date
        let saved: Bool
        let trouble: String?
    }

    /// Looks through the folders in `scan`, and uses what's already known about the rest.
    private func gather(scan: Set<String>, adding: (source: Source, folder: MusicFolder)? = nil) {
        stopScan()
        cancelAlbums()
        let ticket = operation
        scanning = true
        count = 0
        var jobs: [(folder: MusicFolder, known: Part?)] = []
        for source in book.followed where source.key != adding?.source.key {
            let old = parts[source.key]
            // Rescan also notices a drive that has gone or come back.
            if let folder = old == nil || scan.contains(source.key) ? open(source) : old?.folder { jobs.append((folder, old)) }
        }
        let there = Set(jobs.map(\.folder.key))
        if let adding { jobs.append((adding.folder, nil)) }
        let new = adding?.folder.key
        let list = jobs
        // Cleared before looking, so a song that arrives during the scan asks for another.
        let looks = scan.contains(OwnFolder.key) && defaults.bool(forKey: Keeper.stale)
        if looks { defaults.set(false, forKey: Keeper.stale) }
        let worker = Task.detached(priority: .utility) { [weak self] () throws -> [Found] in
            var results: [Found] = []
            var before = 0
            for (folder, known) in list {
                try Task.checkCancellation()
                let old = known.map { ($0.tracks, $0.date) } ?? (folder.key == new ? nil : Snapshot.restore(folder.key).map { ($0.tracks, $0.date) })
                if !scan.contains(folder.key), let old {
                    results.append(Found(folder: folder, tracks: old.0, date: old.1, saved: true, trouble: nil))
                    continue
                }
                let base = before
                do {
                    let found = try Indexer.scan(folder) { [weak self] n in
                        Task { @MainActor in
                            guard let self, self.operation == ticket, self.scanning else { return }
                            self.count = base + n
                        }
                    }
                    if found.tracks.isEmpty && folder.key != OwnFolder.key {
                        if folder.key == new { throw AccessIssue.nothing }
                        if let old, !old.0.isEmpty { throw AccessIssue.empty(folder.url.lastPathComponent) }
                    }
                    before += found.tracks.count
                    try Task.checkCancellation()
                    let saved = (try? PropertyListEncoder().encode(found).write(to: Snapshot.destination(folder.key), options: .atomic)) != nil
                    results.append(Found(folder: folder, tracks: found.tracks, date: found.date, saved: saved, trouble: nil))
                } catch {
                    // A new folder that can't be read isn't added. An old one keeps the songs it had.
                    if error is CancellationError || folder.key == new { throw error }
                    results.append(Found(folder: folder, tracks: old?.0 ?? [], date: old?.1 ?? Date(), saved: true, trouble: error.localizedDescription))
                }
            }
            return results
        }
        work = Task {
            do {
                let results = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard operation == ticket else { if looks { defaults.set(true, forKey: Keeper.stale) }; return }
                if showsMac {
                    defaults.set(false, forKey: "showsMac")
                    readLists(book.key)
                    forgetMac()
                }
                if let adding { follow(adding.source) }
                for key in parts.keys where !there.contains(key) { parts[key] = nil }
                for found in results {
                    let mark = book.followed.first { $0.key == found.folder.key }?.mark ?? ""
                    parts[found.folder.key] = Part(folder: found.folder, mark: mark, tracks: found.tracks, date: found.date)
                }
                retryFailed = !scan.isEmpty
                if let trouble = results.compactMap(\.trouble).first { problem = trouble }
                else if results.contains(where: { !$0.saved }) { problem = "Music is ready, but the index couldn’t be saved. Check free space." }
                assemble(ticket)
            } catch {
                if looks { defaults.set(true, forKey: Keeper.stale) }
                guard operation == ticket else { return }
                scanning = false
                work = nil
                if !(error is CancellationError) { problem = error.localizedDescription }
                readAlbums()
                gatherCovers()
            }
        }
    }

    /// Records a new folder, with the playlists it had when it was the only one.
    private func follow(_ source: Source) {
        let top = Set((book.followed + book.known).filter { $0.mark == "" }.flatMap { first in
            (parts[first.key]?.tracks ?? []).compactMap { $0.path.split(separator: "/").first.map(String.init) }
        })
        let first = book.key.isEmpty
        let bring = book.follow(source, avoiding: top)
        if first { readLists(book.key) }
        if bring, let mark = book.followed.first(where: { $0.key == source.key })?.mark {
            favourites.formUnion((defaults.stringArray(forKey: "stars-" + source.key) ?? []).map { Source.path(mark, $0) })
            for var list in decode([Mix].self, "lists-" + source.key) ?? [] {
                list.paths = list.paths.map { Source.path(mark, $0) }
                lists.append(list)
            }
            if let extras = decode(ListeningExtras.self, "listeningExtras-" + source.key) {
                listeningExtras.bring(extras) { Source.path(mark, $0) }
                defaults.set(try? JSONEncoder().encode(listeningExtras), forKey: "listeningExtras-" + book.key)
            }
            defaults.set(Array(favourites), forKey: "stars-" + book.key)
            defaults.set(try? JSONEncoder().encode(lists), forKey: "lists-" + book.key)
        }
        saveBook()
    }

    /// Puts the followed folders together as one library.
    private func assemble(_ ticket: UUID) {
        let ready = book.followed.compactMap { parts[$0.key] }
        let next = MusicRoot(key: book.key, parts: ready)
        let wanted = useTitles
        work = Task {
            let (library, index, fromMac) = await Task.detached(priority: .userInitiated) { () -> (Catalogue, TitleIndex?, [String: String]) in
                let merged = KeptFolder.merge(ready)
                let library = Catalogue(sorted: merged.songs)
                return (library, wanted ? AlbumReader.opening(ready, library) : nil, merged.kept)
            }.value
            guard operation == ticket else { return }
            folders = book.followed.map { FolderRow(id: $0.key, name: $0.name, tracks: parts[$0.key]?.tracks.count) }
            indexed = ready.map(\.date).max()
            root = next
            titles = useTitles ? index : nil
            tagsSaved = false
            catalogue = library
            kept = fromMac
            date = Date()
            arrange()
            scanning = false
            work = nil
            readAlbums()
            keptChanged()
        }
    }

    func star(_ t: Track) {
        guard let root, !leaving else { return }
        let before = favourites.sorted()
        if !favourites.insert(t.path).inserted { favourites.remove(t.path) }
        defaults.set(Array(favourites), forKey: "stars-"+root.key)
        listChanged?(Mix.favourites, before, favourites.sorted())
    }
    private func persist() {
        guard let root, !leaving else { return }
        defaults.set(try? JSONEncoder().encode(lists), forKey: "lists-"+root.key)
    }
    /// Makes a playlist, with songs already in it when it's made from a song.
    func addList(_ name: String, songs: [Track] = [], timed: Bool = false) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var list = Mix(name: title)
        list.timed = timed ? true : nil
        list.add(songs.map(\.path))
        lists.append(list)
        if !songs.isEmpty { lastList = list.id }
        persist()
    }
    /// The playlist added to most recently, offered first next time.
    private var lastList: UUID? {
        get { defaults.string(forKey: "lastList").flatMap { UUID(uuidString: $0) } }
        set { defaults.set(newValue?.uuidString, forKey: "lastList") }
    }
    var latest: Mix? { lastList.flatMap { id in lists.first { $0.id == id } } }
    /// Called once enough of a song has been heard.
    func played(_ track: Track) {
        guard let root else { return }
        plays.add(track.path)
        PlayLog.save(plays, root.key)
    }
    func move(_ visible: [String], from: IndexSet, to: Int, in id: UUID) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(i) { $0.move(visible, from: from, to: to) }
    }
    func drop(_ paths: [String], from id: UUID) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(i) { list in list.paths.removeAll { paths.contains($0) } }
    }
    func moveLists(_ from: IndexSet, to: Int) { lists.move(fromOffsets: from, toOffset: to); persist() }
    func removeList(_ index: IndexSet) { lists.remove(atOffsets: index); persist() }
    func toggle(_ songs: [Track], in id: UUID) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        lastList = id
        change(i) { $0.toggle(songs.map(\.path)) }
    }
    private func change(_ i: Int, _ edit: (inout Mix) -> Void) {
        let before = lists[i].paths
        edit(&lists[i])
        persist()
        if lists[i].paths != before { listChanged?(lists[i].id, before, lists[i].paths) }
    }
}
