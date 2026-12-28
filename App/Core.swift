import Foundation
import Dispatch

struct Track: Identifiable, Hashable, Codable, Sendable {
    let path: String
    let bytes: Int64
    let modified: Double
    var id: String { path }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var title: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var album: String { folder.isEmpty ? "Loose tracks" : (folder as NSString).lastPathComponent }
    var artist: String {
        let parent = (folder as NSString).deletingLastPathComponent
        return (parent as NSString).lastPathComponent
    }
    var format: String { (path as NSString).pathExtension.uppercased() }
    var revision: String { "\(bytes)|\(modified)|\(path)" }
    static let formats: Set<String> = ["mp3","m4a","flac","wav","aiff","aif","aac","alac","caf","m4b"]
    static func safe(_ name: String) -> Bool {
        !name.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}

struct Album: Identifiable, Sendable {
    let id: String
    let songs: [Track]
    let title: String
    let artist: String
    let preferEmbedded: Bool

    init(id: String, songs: [Track], title: String? = nil, artist: String? = nil,
         preferEmbedded: Bool = false) {
        self.id = id
        self.songs = songs
        self.title = title ?? songs.first?.album ?? ""
        self.artist = artist ?? songs.first?.artist ?? ""
        self.preferEmbedded = preferEmbedded
    }
}

struct AlbumTag: Codable, Sendable {
    let title: String
    let artist: String
    var number: Int? = nil
    var disc: Int? = nil
}

/// Finds track and disc numbers among a file's raw tags. Same rules as Mizzle Audio for Mac.
enum TagNumber {
    enum Kind { case track, disc }
    /// TRCK, TRK, trkn or TRACKNUMBER for the track. TPOS, TPA, disk or DISCNUMBER for the disc.
    static func kind(_ identifier: String) -> Kind? {
        let name = identifier.lowercased().replacingOccurrences(of: "%20", with: "")
            .replacingOccurrences(of: " ", with: "")
        if ["trck", "trk", "trkn", "tracknumber"].contains(where: { name.hasSuffix($0) }) { return .track }
        if ["tpos", "tpa", "disk", "discnumber"].contains(where: { name.hasSuffix($0) }) { return .disc }
        return nil
    }
    /// "7", "07" and "7/14" are all 7.
    static func value(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces).prefix { "0123456789".contains($0) }
        guard let n = Int(digits), n > 0 else { return nil }
        return n
    }
    /// M4A keeps bytes: two empty, then the number, then the total.
    static func value(_ data: Data) -> Int? {
        let b = [UInt8](data)
        guard b.count >= 4, b[0] == 0, b[1] == 0 else { return nil }
        let n = Int(b[2]) * 256 + Int(b[3])
        return n > 0 ? n : nil
    }
}

/// Disc, then track number, then file name. Songs with no number come last in their disc.
enum AlbumOrder {
    static func sorted(_ songs: [Track], tags: [String: AlbumTag]) -> [Track] {
        guard songs.count > 1 else { return songs }
        struct Row { let song: Track; let group: String; let disc: Int; let number: Int; let file: String }
        struct Slot: Hashable { let disc: Int; let number: Int }
        var known: [String: Int] = [:]
        let rows = songs.map { song -> Row in
            let folder = song.folder
            let named = known[folder] ?? disc(inFolder: (folder as NSString).lastPathComponent)
            known[folder] = named
            let tag = tags[song.path]
            return Row(song: song,
                       group: named > 0 ? (folder as NSString).deletingLastPathComponent : folder,
                       disc: named > 0 ? named : (tag?.disc ?? 1),
                       number: tag?.number ?? Int.max,
                       file: (song.path as NSString).lastPathComponent)
        }
        // One album spread over several folders runs 1, 2, 3. Different albums that share a title
        // would both have a track 1, so those stay together folder by folder.
        var apart = false
        if Set(rows.map(\.group)).count > 1 {
            var owner: [Slot: String] = [:]
            for row in rows {
                if row.number == Int.max { apart = true; break }
                let slot = Slot(disc: row.disc, number: row.number)
                if let other = owner[slot], other != row.group { apart = true; break }
                owner[slot] = row.group
            }
        }
        return rows.sorted { a, b in
            if apart && a.group != b.group {
                let order = a.group.localizedStandardCompare(b.group)
                return order == .orderedSame ? a.group < b.group : order == .orderedAscending
            }
            if a.disc != b.disc { return a.disc < b.disc }
            if a.number != b.number { return a.number < b.number }
            let order = a.file.localizedStandardCompare(b.file)
            return order == .orderedSame ? a.song.path < b.song.path : order == .orderedAscending
        }.map(\.song)
    }
    /// 2 for "CD 2", "Disc2" or "Greatest Hits (Disc 2)", and 0 when the name doesn't end by saying.
    static func disc(inFolder name: String) -> Int {
        let pattern = "(?i)(?<![a-z])(?:cd|disc|disk)[ _.#-]*([0-9]{1,2})[)\\] ]*$"
        guard let range = name.range(of: pattern, options: .regularExpression) else { return 0 }
        return Int(name[range].filter { $0.isASCII && $0.isNumber }) ?? 0
    }
}

/// Every tag read so far, kept between launches. A song is read again only when its size or date changes.
struct SavedTags: Codable, Sendable {
    var tags: [String: AlbumTag] = [:]
    /// Songs that couldn't be read. They wait for a rescan instead of being tried on every launch.
    var failed: Set<String> = []

    /// Forget songs that have gone or changed.
    func kept(for tracks: [Track]) -> SavedTags {
        var next = SavedTags()
        for track in tracks {
            let key = track.revision
            if let tag = tags[key] { next.tags[key] = tag }
            if failed.contains(key) { next.failed.insert(key) }
        }
        return next
    }
    func pending(_ tracks: [Track], retry: Bool, refresh: Bool) -> [Track] {
        if refresh { return tracks }
        // Hundreds of failures at once point to lost folder access, not to bad songs.
        let again = retry || failed.count > 500
        return tracks.filter { tags[$0.revision] == nil && (again || !failed.contains($0.revision)) }
    }
    /// A failed refresh keeps the tag that was there before.
    mutating func record(_ revision: String, _ tag: AlbumTag?) {
        if let tag { tags[revision] = tag; failed.remove(revision) }
        else if tags[revision] == nil { failed.insert(revision) }
    }
    /// Enough is known to open straight into albums while the last few are read.
    func ready(for tracks: [Track]) -> Bool {
        !tags.isEmpty && (tags.count + failed.count) * 10 >= tracks.count * 9
    }
}

// Keep membership and count together. The immutable folder catalogue stays
// available for playback, playlists and switching back without a rescan.
struct TitleIndex: Sendable {
    let albums: [Album]
    let byPath: [String: AlbumTag]
    let unreadable: Int
    let missingTitle: Int

    static func displayTitle(_ value: String) -> String {
        value.isEmpty ? "Unknown album" : value
    }

    init(tracks: [Track], cache: [String: AlbumTag]) {
        var tags: [String: AlbumTag] = [:]
        var groups: [String: [Track]] = [:]
        var firstTitle: [String: String] = [:]
        var split = Set<String>()
        var missing = 0
        for track in tracks {
            let tag = cache[track.revision]
            if let tag {
                tags[track.path] = tag
                if tag.title.isEmpty { missing += 1 }
            }
            // Mac groups by the album string alone. An unreadable file remains
            // visible with a folder fallback and will be retried on the next pass.
            let title = tag?.title ?? track.album
            let folder = track.folder
            if let previous = firstTitle[folder] {
                if previous != title { split.insert(folder) }
            } else { firstTitle[folder] = title }
            groups[title, default: []].append(track)
        }
        self.byPath = tags
        self.unreadable = tracks.count - tags.count
        self.missingTitle = missing
        self.albums = groups.map { name, found -> Album in
            let songs = AlbumOrder.sorted(found, tags: tags)
            let artists = Set(songs.compactMap { tags[$0.path]?.artist }.map(ArtistName.main).filter { !$0.isEmpty })
            let artist = artists.count > 1 ? "Various artists" : artists.first
            return Album(id: "tag|" + name, songs: songs, title: Self.displayTitle(name),
                         artist: artist, preferEmbedded: songs.first.map { split.contains($0.folder) } ?? false)
        }.sorted { a, b in
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}

struct Catalogue: Sendable {
    let tracks: [Track]
    let albums: [Album]
    let byPath: [String:Track]
    let size: Int64
    init(sorted tracks: [Track] = []) {
        self.tracks = tracks
        self.size = tracks.reduce(Int64(0)) { $0 + $1.bytes }
        self.byPath = Dictionary(tracks.map { ($0.path,$0) }, uniquingKeysWith: { first,_ in first })
        let groups = Dictionary(grouping: tracks, by: \.folder)
        self.albums = groups.map { Album(id: "folder|" + $0.key, songs: $0.value) }.sorted { a,b in
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    private static func matchesTag(_ tag: AlbumTag, _ term: String) -> Bool {
        TitleIndex.displayTitle(tag.title).localizedStandardContains(term) ||
            tag.artist.localizedStandardContains(term)
    }
    func matching(_ input: String, titles: TitleIndex? = nil) -> [Track] {
        let terms = input.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if terms.isEmpty { return tracks }
        var result: [Track] = []
        for track in tracks {
            if Task.isCancelled { return [] }
            let tag = titles?.byPath[track.path]
            let matches = terms.allSatisfy { term in
                if track.path.localizedStandardContains(term) { return true }
                guard let tag else { return false }
                return Self.matchesTag(tag, term)
            }
            if matches { result.append(track) }
        }
        return result
    }
}

enum ArtistName {
    /// "Ja Rule feat. Ashanti" is Ja Rule, so guests don't each get an entry of their own.
    static func main(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = "(?i)\\s*[(\\[]?\\b(?:feat\\.?|ft\\.|featuring)\\s.*$"
        guard let range = clean.range(of: pattern, options: .regularExpression),
              range.lowerBound > clean.startIndex else { return clean }
        return String(clean[..<range.lowerBound])
    }
}

/// One stop on the A to Z strip, and the item it jumps to.
struct Letter: Identifiable, Hashable, Sendable {
    let label: String
    let target: String
    var id: String { label }
    static func of(_ name: String) -> String {
        guard let first = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first else { return "#" }
        let upper = String(first).uppercased()
        return upper.count == 1 && upper >= "A" && upper <= "Z" ? upper : "#"
    }
    /// Names arrive sorted. The first of each letter is where its stop leads. Numbers and symbols come first.
    static func stops(_ names: [(name: String, id: String)]) -> [Letter] {
        var seen = Set<String>()
        var found: [Letter] = []
        for item in names {
            let label = of(item.name)
            if seen.insert(label).inserted { found.append(Letter(label: label, target: item.id)) }
        }
        return found.sorted { a, b in a.label == "#" ? b.label != "#" : (b.label != "#" && a.label < b.label) }
    }
}

struct Artist: Identifiable, Sendable {
    let id: String
    let name: String
    let albums: [Album]
    var songs: [Track] { albums.flatMap(\.songs) }
}

/// Everything the Library tab shows, worked out once away from the screen.
struct Shelf: Sendable {
    var titled = false
    var albums: [Album] = []
    var letters: [Letter] = []
    var artists: [Artist] = []
    var artistLetters: [Letter] = []
    var newest: [Album] = []

    init() {}
    init(albums: [Album], tags: [String: AlbumTag]?) {
        titled = tags != nil
        self.albums = albums
        letters = Letter.stops(albums.map { ($0.title, $0.id) })
        var dated: [(Album, Double)] = []
        var names: [String: [String: Int]] = [:]
        var owned: [String: [Album]] = [:]
        for album in albums {
            dated.append((album, album.songs.map(\.modified).max() ?? 0))
            var split: [String: [Track]] = [:]
            for song in album.songs {
                let raw = tags?[song.path]?.artist ?? song.artist
                let name = ArtistName.main(raw)
                let shown = name.isEmpty ? "Unknown artist" : name
                let key = shown.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                split[key, default: []].append(song)
                names[key, default: [:]][shown, default: 0] += 1
            }
            for (key, songs) in split {
                owned[key, default: []].append(Album(id: "artist|" + key + "|" + album.id, songs: songs, title: album.title,
                    artist: "\(songs.count) \(songs.count == 1 ? "track" : "tracks")", preferEmbedded: album.preferEmbedded))
            }
        }
        newest = dated.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1 }.map { $0.0 }
        artists = owned.map { key, albums -> Artist in
            // The spelling used most often wins.
            let name = (names[key] ?? [:]).max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key ?? key
            return Artist(id: key, name: name, albums: albums)
        }.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        artistLetters = Letter.stops(artists.map { ($0.name, $0.id) })
    }

    /// Albums for a search: those named in it first, then those holding a song that was found.
    func albums(for input: String, songs: [Track]) -> [Album] {
        let terms = input.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if terms.isEmpty { return albums }
        let found = Set(songs.map(\.path))
        var named: [Album] = []
        var holding: [Album] = []
        for album in albums {
            if Task.isCancelled { return [] }
            if terms.allSatisfy({ album.title.localizedStandardContains($0) || album.artist.localizedStandardContains($0) }) { named.append(album) }
            else if album.songs.contains(where: { found.contains($0.path) }) { holding.append(album) }
        }
        return named + holding
    }
}

/// What is playing and what comes after it.
struct Lineup: Sendable {
    private(set) var queue: [Track] = []
    /// The order to go back to when shuffle is turned off.
    private(set) var original: [Track] = []
    var index = 0
    private(set) var shuffled = false

    init() {}
    init(_ songs: [Track], start: Track?, shuffle: Bool) {
        original = songs
        shuffled = shuffle
        queue = shuffle ? songs.shuffled() : songs
        index = start.flatMap { item in queue.firstIndex { $0.id == item.id } } ?? 0
    }
    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    mutating func toggleShuffle() {
        guard let track = current else { return }
        if shuffled {
            queue = original
            index = queue.firstIndex { $0.id == track.id } ?? 0
        } else {
            var rest = original
            if let i = rest.firstIndex(where: { $0.id == track.id }) { rest.remove(at: i) }
            queue = [track] + rest.shuffled()
            index = 0
        }
        shuffled.toggle()
    }
    mutating func playNext(_ songs: [Track]) {
        guard let track = current else { return }
        queue.insert(contentsOf: songs, at: index + 1)
        let place = shuffled ? original.firstIndex { $0.id == track.id } ?? original.count - 1 : index
        original.insert(contentsOf: songs, at: min(place + 1, original.count))
    }
    mutating func append(_ songs: [Track]) {
        queue += songs
        original += songs
    }
    /// Only songs still to come can be taken out.
    mutating func remove(at position: Int) {
        guard position > index, queue.indices.contains(position) else { return }
        let gone = queue.remove(at: position)
        if !shuffled { original.remove(at: position) }
        else if let i = original.lastIndex(where: { $0.id == gone.id }) { original.remove(at: i) }
    }

    struct Saved: Codable, Sendable {
        var queue: [String]
        var original: [String]?
    }
    struct Place: Codable, Sendable {
        var key: String
        var path: String
        var index: Int
        var seconds: Double
        var duration: Double
    }
    var saved: Saved { Saved(queue: queue.map(\.path), original: shuffled ? original.map(\.path) : nil) }

    /// Rebuilds the queue from what was saved, leaving out songs that have gone. nil when the song itself has.
    init?(_ saved: Saved, place: Place, songs: [String: Track]) {
        let spot: Int
        if saved.queue.indices.contains(place.index), saved.queue[place.index] == place.path { spot = place.index }
        else if let i = saved.queue.firstIndex(of: place.path) { spot = i }
        else { return nil }
        guard songs[place.path] != nil else { return nil }
        index = saved.queue[..<spot].reduce(0) { $0 + (songs[$1] == nil ? 0 : 1) }
        queue = saved.queue.compactMap { songs[$0] }
        shuffled = saved.original != nil
        original = saved.original?.compactMap { songs[$0] } ?? queue
    }
}

/// Picks a skin colour from an album cover.
enum CoverTint {
    struct RGB: Equatable, Sendable { var r, g, b: Double }
    static func luminance(_ c: RGB) -> Double {
        func line(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * line(c.r) + 0.7152 * line(c.g) + 0.0722 * line(c.b)
    }
    /// `pixels` is RGBA. The strongest hue wins. It is then made light enough for black symbols on top of it.
    static func pick(_ pixels: [UInt8]) -> RGB {
        var weight = Array(repeating: 0.0, count: 12)
        var sum = Array(repeating: RGB(r: 0, g: 0, b: 0), count: 12)
        for i in stride(from: 0, to: pixels.count - 3, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i+1]) / 255, b = Double(pixels[i+2]) / 255
            let top = max(r, g, b), spread = top - min(r, g, b)
            guard top > 0.15, spread > 0.08 else { continue }
            var hue = top == r ? (g - b) / spread : (top == g ? 2 + (b - r) / spread : 4 + (r - g) / spread)
            if hue < 0 { hue += 6 }
            let slot = min(11, Int(hue * 2)), w = spread * spread
            weight[slot] += w
            sum[slot].r += r * w; sum[slot].g += g * w; sum[slot].b += b * w
        }
        // Black and white covers get a soft white.
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 0 else { return RGB(r: 0.88, g: 0.88, b: 0.9) }
        var c = RGB(r: sum[best].r / weight[best], g: sum[best].g / weight[best], b: sum[best].b / weight[best])
        let scale = 1 / max(c.r, c.g, c.b)
        c = RGB(r: c.r * scale, g: c.g * scale, b: c.b * scale)
        var steps = 0
        while luminance(c) < 0.32 && steps < 40 {
            c = RGB(r: c.r + (1 - c.r) * 0.06, g: c.g + (1 - c.g) * 0.06, b: c.b + (1 - c.b) * 0.06)
            steps += 1
        }
        return c
    }
}

/// The folders chosen before, newest first, so going back to one brings its playlists with it.
struct Source: Codable, Equatable, Sendable {
    var key: String
    var bookmark: Data
    var name: String
    static let most = 8
    static func adding(_ source: Source, to list: [Source]) -> [Source] {
        Array(([source] + list.filter { $0.key != source.key }).prefix(most))
    }
}

/// Lets background work step aside while music is playing.
final class Quiet: @unchecked Sendable {
    static let shared = Quiet()
    private let lock = NSLock()
    private var value = false
    var needed: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Moves the volume and equaliser in small steps, away from the main thread, so nothing jumps.
final class Fader: @unchecked Sendable {
    struct Levels: Sendable {
        var level: Float = 0
        var dim: Float = 1
        var preamp: Float = 0
        var gains = [Float](repeating: 0, count: 24)
    }
    private static let queue = DispatchQueue(label: "mizzle.fader", qos: .userInteractive)
    private static let tick = 0.005
    private let put: (Levels) -> Void
    // Everything below is only touched on the queue.
    private var now = Levels()
    private var goal = Levels()
    private var pace: Float = 1
    private var timer: DispatchSourceTimer?
    private var waiting: [() -> Void] = []

    init(_ put: @escaping (Levels) -> Void) { self.put = put }
    deinit { timer?.cancel() }

    func rise(over seconds: Double) {
        Self.queue.async { [self] in
            goal.level = 1
            pace = Float(Self.tick / max(Self.tick, seconds))
            settle()
            run()
        }
    }
    /// Fades to silence. `done` is always called, even when a new song takes over first.
    func hush(_ done: (() -> Void)? = nil) {
        Self.queue.async { [self] in
            goal.level = 0
            pace = Float(Self.tick / 0.12)
            if let done { waiting.append(done) }
            if now.level == 0 { settle() } else { run() }
        }
    }
    func dim(_ value: Float) {
        Self.queue.async { [self] in goal.dim = value; run() }
    }
    func tone(_ gains: [Float], preamp: Float, atOnce: Bool) {
        Self.queue.async { [self] in
            goal.gains = gains
            goal.preamp = preamp
            if atOnce {
                now.gains = gains
                now.preamp = preamp
                put(now)
            } else { run() }
        }
    }
    private func settle() {
        let ready = waiting
        waiting = []
        ready.forEach { $0() }
    }
    private func run() {
        guard timer == nil else { return }
        let next = DispatchSource.makeTimerSource(flags: .strict, queue: Self.queue)
        next.schedule(deadline: .now(), repeating: Self.tick, leeway: .milliseconds(1))
        next.setEventHandler { [weak self] in self?.step() }
        timer = next
        next.resume()
    }
    private static func toward(_ value: Float, _ goal: Float, by most: Float) -> Float {
        abs(goal - value) <= most ? goal : value + (goal > value ? most : -most)
    }
    /// At most a fifth of a dB a step. A new preset settles in about half a second.
    private static func glide(_ value: Float, _ goal: Float) -> Float {
        abs(goal - value) < 0.03 ? goal : value + max(-0.2, min(0.2, (goal - value) * 0.14))
    }
    private func step() {
        now.level = Self.toward(now.level, goal.level, by: pace)
        now.dim = Self.toward(now.dim, goal.dim, by: 0.05)
        now.preamp = Self.glide(now.preamp, goal.preamp)
        for i in now.gains.indices { now.gains[i] = Self.glide(now.gains[i], goal.gains[i]) }
        put(now)
        if now.level == 0 && goal.level == 0 { settle() }
        if now.level == goal.level && now.dim == goal.dim && now.preamp == goal.preamp && now.gains == goal.gains {
            timer?.cancel()
            timer = nil
        }
    }
}

struct Mix: Identifiable, Codable, Sendable {
    var id = UUID()
    var name: String
    var paths: [String] = []
}

enum RepeatMode: String, CaseIterable { case off, all, one
    var next: Self { self == .off ? .all : (self == .all ? .one : .off) }
    func index(after index: Int, count: Int, natural: Bool) -> Int? {
        guard count > 0, index >= 0, index < count else { return nil }
        if natural && self == .one { return index }
        if index+1 < count { return index+1 }
        return self == .all ? 0 : nil
    }
}

struct Sound: Codable, Equatable {
    var enabled = false
    var autoHeadroom = true
    var trim = 0.0
    var gains = Array(repeating: 0.0, count: 24)
    // Same band centres as Mizzle Audio for Mac.
    static let frequencies: [Float] = (0..<24).map { i in
        let raw = 32 * pow(500.0, Double(i) / 23)
        let step = raw >= 1000 ? 100.0 : (raw >= 100 ? 5.0 : 1.0)
        return Float((raw / step).rounded() * step)
    }
    var preamp: Float { Float(trim - (autoHeadroom ? peak : 0)) }
    /// The loudest point of the whole curve in dB. Bands sit close enough to add together, so this can be
    /// several dB more than the highest slider. Without room for it, loud music crackles.
    var peak: Double {
        guard gains.count == 24, gains.contains(where: { $0 > 0 }) else { return 0 }
        let rate = 48000.0
        // b0 b1 b2 a0 a1 a2 for each band in use, from the standard audio filter formulas.
        let filters = gains.indices.filter { gains[$0] != 0 }.map { i -> [Double] in
            let a = pow(10, gains[i] / 40), w = 2 * Double.pi * Double(Self.frequencies[i]) / rate
            let c = cos(w), s = sin(w)
            if i == 0 || i == 23 {
                let k = s / 2 * 2.0.squareRoot() * 2 * a.squareRoot(), t = i == 0 ? 1.0 : -1.0
                return [a * ((a+1) - t*(a-1)*c + k), t * 2 * a * ((a-1) - t*(a+1)*c), a * ((a+1) - t*(a-1)*c - k),
                        (a+1) + t*(a-1)*c + k, t * -2 * ((a-1) + t*(a+1)*c), (a+1) + t*(a-1)*c - k]
            }
            let q = s * sinh(log(2.0) / 2 * 0.5 * w / s)
            return [1 + q*a, -2*c, 1 - q*a, 1 + q/a, -2*c, 1 - q/a]
        }
        var top = 0.0
        for step in 0...92 {
            let w = 2 * Double.pi * 20 * pow(1000, Double(step) / 92) / rate
            top = max(top, Self.level(filters, at: w))
        }
        for f in Self.frequencies { top = max(top, Self.level(filters, at: 2 * Double.pi * Double(f) / rate)) }
        return ((top - 0.01) * 2).rounded(.up) / 2
    }
    private static func level(_ filters: [[Double]], at w: Double) -> Double {
        let c1 = cos(w), s1 = sin(w), c2 = cos(2*w), s2 = sin(2*w)
        return filters.reduce(0) { sum, f in
            func power(_ x: Double, _ y: Double, _ z: Double) -> Double {
                let re = x + y*c1 + z*c2, im = y*s1 + z*s2
                return re*re + im*im
            }
            return sum + 10 * log10(power(f[0], f[1], f[2]) / power(f[3], f[4], f[5]))
        }
    }
    static func label(_ i: Int) -> String {
        let hz = frequencies[i]
        return hz < 1000 ? "\(Int(hz))" : String(format: "%.1fk", Double(hz)/1000)
    }
    var valid: Bool {
        gains.count == 24 && gains.allSatisfy { (-12.0...12.0).contains($0) } && (-12.0...0.0).contains(trim)
    }
}


// The original fifteen presets are from Mizzle Audio for Mac 1.7.4.
enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "Flat"
    case party = "Party"
    case techno = "Techno"
    case bass = "Bass boost"
    case treble = "Treble boost"
    case vocal = "Vocal"
    case rock = "Rock"
    case pop = "Pop"
    case jazz = "Jazz"
    case classical = "Classical"
    case dance = "Dance"
    case loudness = "Loudness"
    case headphones = "Headphones"
    case smallSpeakers = "Small speakers"
    case lateNight = "Late night"
    case podcast = "Podcast"
    case punk = "Punk"

    var id: String { rawValue }

    // Match the Mac's octave interpolation and its 0.5 dB slider increments.
    // Cache the curves once so moving a slider never recomputes the bank.
    private static let curves: [EQPreset: [Double]] = {
        let centres: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        let old = centres.map { log2($0) }
        var bank: [EQPreset: [Double]] = [:]
        for preset in EQPreset.allCases {
            let g = preset.tenBand
            precondition(g.count == old.count)
            bank[preset] = Sound.frequencies.map { frequency -> Double in
                let x = log2(Double(frequency))
                if x <= old[0] { return g[0] }
                guard let hi = old.firstIndex(where: { $0 >= x }) else { return g[g.count - 1] }
                let lo = hi - 1
                let t = (x - old[lo]) / (old[hi] - old[lo])
                return ((g[lo] + (g[hi] - g[lo]) * t) * 2).rounded() / 2
            }
        }
        return bank
    }()

    var gains: [Double] { Self.curves[self] ?? Sound().gains }

    private var tenBand: [Double] {
        switch self {
        case .party:     return [1, 2.5, 1, -0.5, -1, 0, 0.5, 0.5, 1.5, 1]
        case .techno:    return [2, 3, 0.5, -1.5, -1, 0, 1, 0, 1, 0.5]
        case .flat:      return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bass:      return [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
        case .treble:    return [0, 0, 0, 0, 0, 1, 3, 5, 6, 7]
        case .vocal:     return [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1]
        case .rock:      return [5, 4, 2, -1, -2, -1, 2, 4, 5, 6]
        case .pop:       return [-1, 1, 3, 4, 2, 0, -1, -1, 1, 2]
        case .jazz:      return [3, 2, 1, 2, -2, -2, 0, 1, 2, 3]
        case .classical: return [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]
        case .dance:     return [6, 5, 2, 0, 0, -3, -4, -4, 0, 0]
        case .loudness:  return [6, 4, 0, 0, -2, 0, -1, -5, 5, 1]
        case .headphones:    return [4, 3, 1, 0, -1, 0, 1, 0, 1, 2]
        case .smallSpeakers: return [-6, -3, 3, 3, 1, 0, 1, 2, 3, 2]
        case .lateNight:     return [-4, -3, -1, 1, 2, 3, 3, 1, -1, -2]
        case .podcast:       return [-8, -5, -2, 0, 1, 3, 4, 3, 0, -2]
        case .punk:          return [3, 4, 3, 0, -1, 1, 3, 4, 3, 1]
        }
    }
}

extension Sound {
    // Keep the 0.1.0 save format. A name describes the curve, independent of bypass and trim.
    var preset: EQPreset? { EQPreset.allCases.first { $0.gains == gains } }

    func applying(_ preset: EQPreset) -> Sound {
        var next = self
        next.gains = preset.gains
        next.autoHeadroom = true
        next.enabled = true
        return next
    }
}
