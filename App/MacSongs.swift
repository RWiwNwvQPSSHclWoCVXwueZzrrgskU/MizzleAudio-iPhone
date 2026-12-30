import Foundation
import CryptoKit

/// A song on the Mac, as MacSongs needs to know it.
struct MacSong: Sendable, Equatable {
    let path: String        // on the Mac
    let bytes: Int64
    let revision: String    // a changed file is a different song
    var name: String {
        let id = SHA256.hash(data: Data((path + "|" + revision).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return id + "." + (path as NSString).pathExtension.lowercased()
    }
}

enum MacSongIssue: LocalizedError, Equatable {
    case away, space, kind(String), odd, refused(String)
    var errorDescription: String? {
        switch self {
        case .away: return "Can’t reach your Mac. Check that Mizzle Audio is open on it, and that both are on the same Wi-Fi."
        case .space: return "There isn’t enough free space on this iPhone to play that from the Mac."
        case .kind(let name): return "An iPhone can’t play \(name) files. Set the player to your Mac to hear it there."
        case .odd: return "The song didn’t arrive whole. Try it again."
        case .refused(let text): return text
        }
    }
}

/// Which kept song is where in the Mizzle folder. Read from the screen as well, so it has a lock of its own.
private final class Places: @unchecked Sendable {
    private let lock = NSLock()
    private var at: [String: String]
    private let file: URL
    init(_ file: URL) {
        self.file = file
        at = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    var all: [String: String] { lock.lock(); defer { lock.unlock() }; return at }
    subscript(_ name: String) -> String? {
        get { lock.lock(); defer { lock.unlock() }; return at[name] }
        set {
            lock.lock(); defer { lock.unlock() }
            at[name] = newValue
            try? JSONEncoder().encode(at).write(to: file, options: .atomic)
        }
    }
}

/// Songs brought over from the Mac to play here. The last few gigabytes stay for a while, so going back to one is instant.
/// Songs the person keeps go in the Mizzle folder, in the same folders as on the Mac, where Files shows them.
actor MacSongs {
    static let shared = MacSongs(folder: Store.folder.appendingPathComponent("From the Mac", isDirectory: true), home: KeptFolder.url) { song, from, count in
        try await MacLink.song(song.path, bytes: song.bytes, from: from, count: count)
    }
    typealias Fetch = @Sendable (MacSong, Int64, Int) async throws -> Data
    /// Asked for this much at a time, a few at once, so the buttons get a turn in between.
    static let window = 1_048_576
    static let atOnce = 4

    private let folder: URL
    private let fetch: Fetch
    private let limit: Int64
    private let patience: Int
    private final class Job {
        var waiting = Set<UUID>()
        var task: Task<URL, Error>?
        var part = 0.0
        /// Only being fetched ahead of time, so there's no hurry and no reason to give up.
        var early = false
    }
    private var jobs: [String: Job] = [:]
    /// The songs used last are never cleared away.
    private var recent: [String] = []
    /// The one asked for last to be played now.
    private var playing: String?
    /// Nor are the ones the person has asked to keep. They don't count towards the limit either.
    private var kept: [String: String] = [:]        // the song's name here, and its place in the Mizzle folder
    private let home: URL
    private nonisolated let places: Places
    /// Says whether anything moved, and which songs were deleted in Files. Those aren't wanted any more, unless they're in `again`.
    @discardableResult
    func keep(_ wanted: [String: String], again: Set<String> = []) -> (moved: Bool, lost: Set<String>) {
        var moved = false, lost = Set<String>()
        for (name, place) in places.all {
            if !FileManager.default.fileExists(atPath: home.appendingPathComponent(place).path) {
                places[name] = nil
                moved = true
                if wanted[name] != nil && !again.contains(name) { lost.insert(name) }
            } else if wanted[name] == nil { takeOut(name, place); moved = true }
        }
        let gone = Set(kept.keys).subtracting(wanted.keys)
        kept = wanted.filter { !lost.contains($0.key) }
        // Played lately, or kept by an older Mizzle: it only has to change places.
        for (name, place) in kept where places[name] == nil {
            let file = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path), putAway(name, place, file) != nil { moved = true }
        }
        // The space comes back straight away. One that may be playing goes later, with the rest.
        for name in gone where name != playing {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            if jobs[name] == nil { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".part")) }
        }
        return (moved, lost)
    }
    /// Puts a whole song in the Mizzle folder. Never replaces a file that Mizzle didn't put there.
    private func putAway(_ name: String, _ place: String, _ from: URL) -> URL? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: home.path) {
            try? fm.createDirectory(at: home, withIntermediateDirectories: true)
            // It can always be fetched again, so it needn't fill up a backup.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = home
            try? url.setResourceValues(values)
        }
        let ending = (place as NSString).pathExtension, stem = (place as NSString).deletingPathExtension
        var spot = place, n = 2
        while fm.fileExists(atPath: home.appendingPathComponent(spot).path) {
            spot = "\(stem) \(n).\(ending)"
            n += 1
        }
        let to = home.appendingPathComponent(spot)
        do {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
        } catch { return nil }
        places[name] = spot
        return to
    }
    /// Takes a song out of the Mizzle folder, and any folders that leaves empty.
    private func takeOut(_ name: String, _ place: String) {
        let fm = FileManager.default, file = home.appendingPathComponent(place)
        // One that may be playing goes with the songs played lately instead.
        if name == playing { try? fm.moveItem(at: file, to: folder.appendingPathComponent(name)) }
        else { try? fm.removeItem(at: file) }
        places[name] = nil
        var up = (place as NSString).deletingLastPathComponent
        while true {
            let above = up.isEmpty ? home : home.appendingPathComponent(up)
            guard let left = try? fm.contentsOfDirectory(atPath: above.path), left.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? fm.removeItem(at: above)
            if up.isEmpty { return }
            up = (up as NSString).deletingLastPathComponent
        }
    }
    func keptSize() -> Int64 {
        kept.keys.reduce(0) { total, name in
            let file = places[name].map { home.appendingPathComponent($0) } ?? folder.appendingPathComponent(name)
            return total + (((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    init(folder: URL, home: URL? = nil, limit: Int64 = 3_000_000_000, patience: Int = 45, fetch: @escaping Fetch) {
        self.folder = folder
        self.home = home ?? folder.appendingPathExtension("kept")
        places = Places(folder.appendingPathExtension("json"))
        self.limit = limit
        self.patience = patience
        self.fetch = fetch
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    nonisolated func here(_ song: MacSong) -> URL? {
        let name = song.name
        let file = places[name].map { home.appendingPathComponent($0) } ?? folder.appendingPathComponent(name)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value, size == song.bytes else { return nil }
        return file
    }
    /// How much of a song has arrived, from 0 to 1.
    func progress(_ song: MacSong) -> Double? { jobs[song.name]?.part }

    /// The song's file on this iPhone. Fetches it first if it isn't here. Stops when nobody is waiting for it any more.
    func get(_ song: MacSong, early: Bool = false) async throws -> URL {
        let name = song.name
        recent.removeAll { $0 == name }
        recent.append(name)
        if recent.count > 4 { recent.removeFirst() }
        if !early { playing = name }
        if let file = here(song) {
            if places[name] == nil { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
            return file
        }
        guard Track.formats.contains((song.path as NSString).pathExtension.lowercased()) else {
            throw MacSongIssue.kind((song.path as NSString).pathExtension.uppercased())
        }
        let me = UUID()
        let job = jobs[name] ?? Job()
        if job.task == nil {
            jobs[name] = job
            job.task = Task { try await self.bring(song, job) }
        }
        job.waiting.insert(me)
        guard let task = job.task else { throw MacSongIssue.odd }
        job.early = early && (job.early || job.waiting.count == 1)
        defer { leave(name, job, me) }
        return try await withTaskCancellationHandler {
            let file = try await task.value
            try Task.checkCancellation()
            return file
        } onCancel: { Task { await self.leave(name, job, me) } }
    }
    private func leave(_ name: String, _ job: Job, _ who: UUID) {
        guard job.waiting.remove(who) != nil, job.waiting.isEmpty else { return }
        job.task?.cancel()
        if jobs[name] === job { jobs[name] = nil }
    }

    private func bring(_ song: MacSong, _ job: Job) async throws -> URL {
        let fm = FileManager.default
        let file = folder.appendingPathComponent(song.name), half = file.appendingPathExtension("part")
        guard song.bytes > 0 else { throw MacSongIssue.odd }
        makeRoom(for: song.bytes, keeping: half.lastPathComponent)
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, Int64(free) < song.bytes + 300_000_000 {
            throw MacSongIssue.space
        }
        if !fm.fileExists(atPath: half.path) { fm.createFile(atPath: half.path, contents: nil) }
        let out = try FileHandle(forWritingTo: half)
        defer { try? out.close() }
        // Carries on from where an earlier try stopped.
        var done = Int64(try out.seekToEnd())
        if done > song.bytes { try out.truncate(atOffset: 0); done = 0 }
        var tries = 0
        while done < song.bytes {
            try Task.checkCancellation()
            do {
                done = try await some(song, from: done, to: out, job)
                tries = 0
            } catch let issue as MacSongIssue where issue != .away { throw issue }
            catch {
                try Task.checkCancellation()
                // The Mac may be back in a moment. What has arrived is kept.
                done = Int64(try out.offset())
                tries += 1
                if tries > patience, !job.early { throw MacSongIssue.away }
                try await Task.sleep(nanoseconds: job.early && tries > 20 ? 3_000_000_000 : 700_000_000)
            }
        }
        try out.close()
        try Task.checkCancellation()
        if let place = kept[song.name] {
            // A damaged copy of our own makes way for this one.
            if let old = places[song.name] { takeOut(song.name, old) }
            if let put = putAway(song.name, place, half) { return put }
        }
        try? fm.removeItem(at: file)
        try fm.moveItem(at: half, to: file)
        return file
    }
    /// Several windows are on their way at once, and are written in order.
    private func some(_ song: MacSong, from start: Int64, to out: FileHandle, _ job: Job) async throws -> Int64 {
        let fetch = self.fetch
        var asked = start, done = start
        var coming: [(count: Int, data: Task<Data, Error>)] = []
        defer { for one in coming { one.data.cancel() } }
        while done < song.bytes {
            while coming.count < Self.atOnce, asked < song.bytes {
                let from = asked, count = Int(min(Int64(Self.window), song.bytes - asked))
                coming.append((count, Task { try await fetch(song, from, count) }))
                asked += Int64(count)
            }
            let next = coming.removeFirst()
            let data = try await withTaskCancellationHandler { try await next.data.value } onCancel: { next.data.cancel() }
            try Task.checkCancellation()
            guard data.count == next.count else { throw MacSongIssue.odd }
            try out.write(contentsOf: data)
            done += Int64(data.count)
            job.part = Double(done) / Double(song.bytes)
        }
        return done
    }

    // MARK: Space

    private func files() -> [(name: String, size: Int64, date: Date)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name in
            guard let about = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path) else { return nil }
            return (name, (about[.size] as? NSNumber)?.int64Value ?? 0, about[.modificationDate] as? Date ?? .distantPast)
        }
    }
    /// Clears away what was played longest ago.
    private func makeRoom(for bytes: Int64, keeping half: String) {
        var all = files().filter { kept[$0.name] == nil }
        let safe = Set(recent + jobs.keys.map { $0 + ".part" } + [half])
        var total = all.reduce(0) { $0 + $1.size } + bytes
        all.sort { $0.date < $1.date }
        for file in all where total > limit && !safe.contains(file.name) {
            if (try? FileManager.default.removeItem(at: folder.appendingPathComponent(file.name))) != nil { total -= file.size }
        }
    }
    /// What's here for now, not counting what's being kept.
    func size() -> Int64 { files().reduce(0) { $0 + (isKept($1.name) ? 0 : $1.size) } }
    private func isKept(_ name: String) -> Bool { kept[name] != nil || (name.hasSuffix(".part") && kept[String(name.dropLast(5))] != nil) }
    func clear(all: Bool = false) {
        if all {
            kept = [:]
            for (name, place) in places.all { takeOut(name, place) }
        }
        for (name, job) in jobs where kept[name] == nil { job.task?.cancel(); jobs[name] = nil }
        for file in files() where !isKept(file.name) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file.name)) }
    }
}
