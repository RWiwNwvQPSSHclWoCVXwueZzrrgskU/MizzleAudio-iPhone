import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// Lifetime of the grant follows the scanner, artwork requests and playback.
final class MusicRoot: @unchecked Sendable {
    let url: URL
    let key: String
    init(_ url: URL, key: String) throws {
        self.url = url
        self.key = key
        guard url.startAccessingSecurityScopedResource() else { throw AccessIssue.noAccess }
    }
    deinit { url.stopAccessingSecurityScopedResource() }
    func file(_ track: Track) -> URL { url.appendingPathComponent(track.path, isDirectory: false) }
    func bookmark() throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

enum AccessIssue: LocalizedError {
    case noAccess, nothing, incomplete(Int), unavailable
    var errorDescription: String? {
        switch self {
        case .noAccess: return "Choose your music folder again to allow access in Files."
        case .nothing: return "No supported audio files were found. Choose the folder containing the albums."
        case .incomplete(let n): return "Couldn’t read \(n) items. The last complete index was kept. Check folder access and rescan."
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

struct Snapshot: Codable {
    let date: Date
    let tracks: [Track]
    static func destination(_ key: String) -> URL {
        Store.folder.appendingPathComponent("Index-" + key + ".plist")
    }
    static func restore(_ key: String) -> (Catalogue, Date)? {
        let before = Store.old.appendingPathComponent("Index-" + key + ".plist")
        if !FileManager.default.fileExists(atPath: destination(key).path) {
            try? FileManager.default.moveItem(at: before, to: destination(key))
        }
        guard let data = try? Data(contentsOf: destination(key), options: .mappedIfSafe),
              let snapshot = try? PropertyListDecoder().decode(Self.self, from: data),
              !snapshot.tracks.isEmpty, snapshot.tracks.allSatisfy({ Track.safe($0.path) && $0.bytes >= 0 }) else { return nil }
        return (Catalogue(sorted: snapshot.tracks), snapshot.date)
    }
}

enum Indexer {
    static func scan(_ root: MusicRoot, progress: (Int) -> Void) throws -> Snapshot {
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
        guard !tracks.isEmpty else { throw AccessIssue.nothing }
        tracks.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return Snapshot(date: Date(), tracks: tracks)
    }
}

// The first answer wins, whether it comes from the file or from the time limit.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<AlbumTag?, Never>?
    init(_ waiting: CheckedContinuation<AlbumTag?, Never>) { self.waiting = waiting }
    func give(_ tag: AlbumTag?) {
        lock.lock()
        let next = waiting
        waiting = nil
        lock.unlock()
        next?.resume(returning: tag)
    }
}

private enum AlbumReader {
    // AVFoundation can hang on a damaged file. One bad song must not hold up the rest.
    private static func bounded(_ track: Track, root: MusicRoot) async -> AlbumTag? {
        // Music comes first. Reading slows down while a song is playing.
        if Quiet.shared.needed { try? await Task.sleep(nanoseconds: 45_000_000) }
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { waiting in
            let answer = FirstAnswer(waiting)
            let limit = Task.detached {
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
                answer.give(nil)
            }
            Task.detached(priority: .utility) {
                let tag = await read(track, root: root)
                answer.give(tag)
                limit.cancel()
            }
        }
    }

    private static func read(_ track: Track, root: MusicRoot) async -> AlbumTag? {
        guard !Task.isCancelled else { return nil }
        let url = root.file(track)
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
            for item in (try? await asset.load(.metadata)) ?? [] {
                guard let kind = TagNumber.kind(item.identifier?.rawValue ?? "") else { continue }
                if kind == .track, number == nil { number = await value(item) }
                if kind == .disc, disc == nil { disc = await value(item) }
            }
            return AlbumTag(title: title, artist: artist, number: number, disc: disc)
        } catch { return nil }
    }

    private static func value(_ item: AVMetadataItem) async -> Int? {
        if let text = (try? await item.load(.stringValue)) ?? nil, let n = TagNumber.value(text) { return n }
        if let data = (try? await item.load(.dataValue)) ?? nil { return TagNumber.value(data) }
        return nil
    }

    // Only the scanner mutates the cache. Keep the number of open assets bounded.
    static func build(_ tracks: [Track], root: MusicRoot, retry: Bool, refresh: Bool, shown: Bool,
                      progress: @Sendable (Int) async -> Void) async throws -> (TitleIndex?, Bool) {
        var cache = saved(tracks, key: root.key)
        try Task.checkCancellation()
        let pending = cache.pending(tracks, retry: retry, refresh: refresh)
        if pending.isEmpty { return (shown ? nil : TitleIndex(tracks: tracks, cache: cache.tags), true) }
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
        return (TitleIndex(tracks: tracks, cache: cache.tags), written)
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

    /// Sorts the albums, artists and letters away from the screen, then shows them together.
    private func arrange() {
        let ticket = UUID()
        arranging = ticket
        let albums = titles?.albums ?? catalogue.albums
        let tags = titles?.byPath
        Task {
            let next = await Task.detached(priority: .userInitiated) { Shelf(albums: albums, tags: tags) }.value
            if arranging == ticket { shelf = next }
        }
    }

    func setGrouping(_ byTitle: Bool) {
        guard byTitle != useTitles else { return }
        useTitles = byTitle
        defaults.set(byTitle, forKey: "groupByAlbumTitle")
        cancelAlbums()
        titles = nil
        arrange()
        if !scanning { readAlbums() }
    }

    private func cancelAlbums() {
        albumTicket = UUID()
        albumWork?.cancel()
        albumWork = nil
        titleProgress = nil
        refreshing = false
    }

    /// Reads every song's tags again. The albums on screen and the saved tags stay until new ones replace them.
    func refreshTags() {
        guard useTitles, root != nil, !scanning else { return }
        cancelAlbums()
        readAlbums(refresh: true)
    }
    func stopRefresh() { cancelAlbums() }

    private func readAlbums(refresh: Bool = false) {
        guard useTitles, let scope = root, albumWork == nil else { return }
        let ticket = albumTicket
        let tracks = catalogue.tracks
        let retry = retryFailed
        let shown = titles != nil
        retryFailed = false
        refreshing = refresh
        let worker = Task.detached(priority: .utility) { [weak self] in
            try await AlbumReader.build(tracks, root: scope, retry: retry, refresh: refresh, shown: shown) { [weak self] value in
                await self?.showProgress(value, for: ticket)
            }
        }
        albumWork = Task {
            defer {
                if ticket == albumTicket { titleProgress = nil; albumWork = nil; refreshing = false }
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
    @Published private(set) var lists: [Mix] = []
    @Published var problem: String?
    private var work: Task<Void,Never>?
    private var operation = UUID()
    private var began = false
    private var needsBookmarkRefresh = false
    private let defaults = UserDefaults.standard
    var source: Source? {
        guard let data = defaults.data(forKey: "folder") else { return nil }
        return try? JSONDecoder().decode(Source.self, from: data)
    }
    /// Every folder that is remembered. Versions before 0.1.8 kept only the current one.
    private var folders: [Source] {
        let list = defaults.data(forKey: "folders").flatMap { try? JSONDecoder().decode([Source].self, from: $0) } ?? []
        guard let source, !list.contains(where: { $0.key == source.key }) else { return list }
        return [source] + list
    }

    /// Forgets everything Mizzle has saved and goes back to the welcome screen. The music itself is never touched.
    func startAgain() {
        stopScan()
        cancelAlbums()
        arranging = UUID()
        root = nil
        titles = nil
        catalogue = Catalogue()
        shelf = Shelf()
        date = nil
        favourites = []
        lists = []
        problem = nil
        tagsSaved = false
        needsBookmarkRefresh = false
        useTitles = true
        if let name = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: name) }
        Store.tidy(keeping: [])
        Task { await Artwork.shared.clear() }
    }

    func start() {
        guard !began else { return }
        began = true
        guard let old = source else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: old.bookmark, options: [],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            let scope = try MusicRoot(url, key: old.key)
            needsBookmarkRefresh = stale
            load(scope, cached: true)
        } catch { problem = AccessIssue.noAccess.localizedDescription }
    }
    private func save(_ scope: MusicRoot) throws {
        let source = Source(key: scope.key, bookmark: try scope.bookmark(), name: scope.url.lastPathComponent)
        defaults.set(try JSONEncoder().encode(source), forKey: "folder")
        let known = Source.adding(source, to: folders)
        defaults.set(try JSONEncoder().encode(known), forKey: "folders")
        Store.tidy(keeping: known.map(\.key))
    }
    func choose(_ url: URL) {
        do {
            let path = url.standardizedFileURL.path
            let known = folders.first { old in
                var stale = false
                let place = try? URL(resolvingBookmarkData: old.bookmark, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &stale)
                return place?.standardizedFileURL.path == path
            }
            let key = known?.key ?? UUID().uuidString
            load(try MusicRoot(url, key: key), cached: false)
        } catch { problem = error.localizedDescription }
    }
    func rescan() { if let root { load(root, cached: false) } }
    func cancel() {
        stopScan()
        readAlbums()
    }
    private func stopScan() {
        operation = UUID()
        work?.cancel()
        work = nil
        scanning = false
    }
    private func load(_ scope: MusicRoot, cached: Bool) {
        stopScan()
        cancelAlbums()
        let ticket = operation
        scanning = true
        count = 0
        let wanted = useTitles
        // Open straight into albums when their tags are already saved.
        @Sendable func opening(_ library: Catalogue) -> TitleIndex? {
            guard wanted else { return nil }
            let tags = AlbumReader.saved(library.tracks, key: scope.key)
            return tags.ready(for: library.tracks) ? TitleIndex(tracks: library.tracks, cache: tags.tags) : nil
        }
        let worker = Task.detached(priority: .utility) { [weak self] () throws -> (Catalogue, Date, Bool, TitleIndex?) in
            if cached, let (library, stamp) = Snapshot.restore(scope.key) {
                return (library, stamp, true, opening(library))
            }
            let found = try Indexer.scan(scope) { [weak self] n in
                Task { @MainActor in
                    guard let self, self.operation == ticket, self.scanning else { return }
                    self.count = n
                }
            }
            try Task.checkCancellation()
            let library = Catalogue(sorted: found.tracks)
            try Task.checkCancellation()
            let saved: Bool
            do {
                let data = try PropertyListEncoder().encode(found)
                try Task.checkCancellation()
                try data.write(to: Snapshot.destination(scope.key), options: .atomic)
                saved = true
            } catch { saved = false }
            return (library, found.date, saved, opening(library))
        }
        work = Task {
            defer { if operation == ticket { scanning = false; work = nil; readAlbums() } }
            do {
                let (library, stamp, saved, ready) = try await withTaskCancellationHandler(operation: {
                    try await worker.value
                }, onCancel: { worker.cancel() })
                guard operation == ticket else { return }
                var bookmarkWarning = false
                if !cached || needsBookmarkRefresh {
                    do {
                        try save(scope)
                        needsBookmarkRefresh = false
                    } catch {
                        // The current grant is usable even when the provider refuses a bookmark.
                        needsBookmarkRefresh = true
                        defaults.removeObject(forKey: "folder")
                        bookmarkWarning = true
                    }
                }
                root = scope
                titles = useTitles ? ready : nil
                tagsSaved = false
                retryFailed = !cached
                catalogue = library
                date = stamp
                arrange()
                favourites = Set(defaults.stringArray(forKey: "stars-"+scope.key) ?? [])
                lists = defaults.data(forKey: "lists-"+scope.key).flatMap { try? JSONDecoder().decode([Mix].self, from: $0) } ?? []
                if bookmarkWarning {
                    problem = "Music is ready. This folder couldn’t be remembered. Choose it again when you next open Mizzle."
                } else if !saved { problem = "Music is ready, but the index couldn’t be saved. Check free space." }
            } catch {
                if operation == ticket && !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
    func star(_ t: Track) {
        guard let root else { return }
        if !favourites.insert(t.path).inserted { favourites.remove(t.path) }
        defaults.set(Array(favourites), forKey: "stars-"+root.key)
    }
    private func persist() {
        guard let root else { return }
        defaults.set(try? JSONEncoder().encode(lists), forKey: "lists-"+root.key)
    }
    func addList(_ name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { lists.append(Mix(name: title)); persist() }
    }
    func removeList(_ index: IndexSet) { lists.remove(atOffsets: index); persist() }
    func toggle(_ song: Track, in id: UUID) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        if lists[i].paths.contains(song.path) { lists[i].paths.removeAll { $0 == song.path } }
        else { lists[i].paths.append(song.path) }
        persist()
    }
}
