import Foundation
import Dispatch

struct Track: Identifiable, Hashable, Codable, Sendable {
    let path: String
    let bytes: Int64
    let modified: Double
    var id: String { path }
    func marked(_ mark: String) -> Track {
        mark.isEmpty ? self : Track(path: Source.path(mark, path), bytes: bytes, modified: modified)
    }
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
    /// "" when the song has none. nil when nobody has looked, as in tags saved before 0.11.
    var genre: String? = nil
}

/// Finds the genre among a file's raw tags. Same rules as Mizzle Audio for Mac.
enum GenreName {
    /// TCON or TCO in MP3, \u{A9}gen or gnre in M4A, GENRE in FLAC.
    static func isGenre(_ identifier: String) -> Bool {
        let name = identifier.lowercased()
        return ["tcon", "tco", "gnre", "genre", "\u{A9}gen", "%a9gen"].contains { name.hasSuffix($0) }
    }
    /// "(17)" or "17" as "Rock". Anything else is left as it is.
    static func value(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int(clean.trimmingCharacters(in: CharacterSet(charactersIn: "() "))), names.indices.contains(n) { return names[n] }
        return clean
    }
    /// Older M4A files keep a number instead, counted from 1.
    static func value(_ data: Data) -> String? {
        let b = [UInt8](data)
        guard b.count == 2 else { return nil }
        let n = Int(b[0]) * 256 + Int(b[1]) - 1
        return names.indices.contains(n) ? names[n] : nil
    }
    static let names = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska",
        "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass",
        "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave",
        "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave",
        "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll",
        "Hard Rock"]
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
    /// 2 for "2-01 Song.m4a" or "2.01 - Song.m4a" when the song is track 1. For a Mac that doesn't send disc numbers.
    /// nil when the second number isn't the track's, because then it means something else.
    static func disc(inFile name: String, number: Int) -> Int? {
        guard number > 0, let range = name.range(of: "^[0-9]{1,2}[-.][0-9]{2,3}(?![0-9])", options: .regularExpression) else { return nil }
        let parts = name[range].split(whereSeparator: { $0 == "-" || $0 == "." }).compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] == number else { return nil }
        return parts[0]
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
    /// `genres` also reads songs whose tags were saved without looking for one.
    func pending(_ tracks: [Track], retry: Bool, refresh: Bool, genres: Bool = false) -> [Track] {
        if refresh { return tracks }
        // Hundreds of failures at once point to lost folder access, not to bad songs.
        let again = retry || failed.count > 500
        return tracks.filter { track in
            let tag = tags[track.revision]
            return (tag == nil || (genres && tag?.genre == nil)) && (again || !failed.contains(track.revision))
        }
    }
    /// A failed refresh keeps the tag that was there before.
    mutating func record(_ revision: String, _ tag: AlbumTag?) {
        if let tag { tags[revision] = tag; failed.remove(revision) }
        else if tags[revision]?.genre == nil { failed.insert(revision) }
    }
    /// The same tags, for the songs as they are named in the whole library.
    func marked(_ tracks: [Track], _ mark: String) -> [String: AlbumTag] {
        if mark.isEmpty { return tags }
        var next: [String: AlbumTag] = [:]
        for track in tracks { if let tag = tags[track.revision] { next[track.marked(mark).revision] = tag } }
        return next
    }
    /// Enough is known to open straight into albums while the last few are read.
    func ready(for tracks: [Track]) -> Bool {
        !tags.isEmpty && (tags.count + failed.filter { tags[$0] == nil }.count) * 10 >= tracks.count * 9
    }
}

// Keep membership and count together. The immutable folder catalogue stays
// available for playback, playlists and switching back without a rescan.
struct TitleIndex: Sendable {
    let albums: [Album]
    let byPath: [String: AlbumTag]
    let unreadable: Int
    let missingTitle: Int

    /// The songs behind the two counts in Settings.
    func unread(in tracks: [Track]) -> [Track] { tracks.filter { byPath[$0.path] == nil } }
    func untitled(in tracks: [Track]) -> [Track] { tracks.filter { byPath[$0.path]?.title.isEmpty == true } }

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
/// A page opened from the Library.
enum Stop: Hashable, Sendable {
    case album(Album), artist(Artist), genre(Genre)
    var id: String {
        switch self {
        case .album(let album): return "album|" + album.id
        case .artist(let artist): return "artist|" + artist.id
        case .genre(let genre): return "genre|" + genre.id
        }
    }
    static func == (a: Stop, b: Stop) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Albums ticked on the album screens, in the order they were tapped.
struct Picks: Sendable {
    private(set) var albums: [Album] = []
    private var ids = Set<String>()
    private(set) var bytes: Int64 = 0
    func has(_ album: Album) -> Bool { ids.contains(album.id) }
    mutating func toggle(_ album: Album) { if has(album) { drop([album]) } else { add([album]) } }
    mutating func add(_ more: [Album]) {
        for album in more where ids.insert(album.id).inserted {
            albums.append(album)
            bytes += album.songs.reduce(0) { $0 + $1.bytes }
        }
    }
    mutating func drop(_ some: [Album]) {
        let gone = Set(some.map(\.id)).intersection(ids)
        if gone.isEmpty { return }
        ids.subtract(gone)
        albums.removeAll { gone.contains($0.id) }
        bytes = albums.reduce(0) { $0 + $1.songs.reduce(0) { $0 + $1.bytes } }
    }
    /// Each song once, even when two of the albums share it.
    var songs: [Track] {
        var seen = Set<String>()
        return albums.flatMap(\.songs).filter { seen.insert($0.path).inserted }
    }
}

/// How the songs being copied from the Mac are getting on.
struct Copying: Equatable, Sendable {
    private(set) var asked: [String: Int64] = [:]       // path and size
    private(set) var arrived = Set<String>()
    /// These couldn't be had last time. They're tried again quietly.
    private(set) var missed = Set<String>()
    struct Finished: Equatable, Sendable { var songs: Int; var missed: Int }
    private(set) var finished: Finished?
    var isGoing: Bool { !asked.isEmpty }
    var total: Int { asked.count }
    var done: Int { arrived.count }
    var bytes: Int64 { asked.values.reduce(0, +) }
    var bytesDone: Int64 { arrived.reduce(0) { $0 + (asked[$1] ?? 0) } }
    /// The person asked for these, so whatever went wrong before is forgotten.
    mutating func ask(_ songs: [Track]) {
        finished = nil
        for song in songs { missed.remove(song.path); if asked[song.path] == nil { asked[song.path] = song.bytes } }
    }
    /// What's here and what isn't, before starting.
    mutating func begin(_ wanted: [Track], here: Set<String>) {
        for song in wanted where !here.contains(song.path) && !missed.contains(song.path) { asked[song.path] = song.bytes }
        arrived = here.intersection(asked.keys)
        // Asked for, and here all along.
        let known = Set(wanted.map(\.path))
        asked = asked.filter { known.contains($0.key) }
        arrived.formIntersection(asked.keys)
    }
    mutating func came(_ path: String) { if asked[path] != nil { arrived.insert(path) } }
    mutating func drop(_ paths: [String]) { for path in paths { asked[path] = nil; arrived.remove(path); missed.remove(path) } }
    mutating func end() {
        guard isGoing else { return }
        missed.formUnion(Set(asked.keys).subtracting(arrived))
        finished = Finished(songs: done, missed: total - done)
        asked = [:]
        arrived = []
    }
    mutating func seen() { finished = nil }
    mutating func retry() { missed = []; finished = nil }
}

struct Genre: Identifiable, Sendable {
    let id: String
    let name: String
    let albums: [Album]
    /// Just the songs with this genre. Some of its albums may have others too.
    let songs: [Track]
}

struct Shelf: Sendable {
    var titled = false
    var genres: [Genre] = []
    /// Songs with no genre, and songs nobody has looked at yet.
    var noGenre = 0
    var unasked = 0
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
        if let tags { sortGenres(albums, tags) }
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

    private mutating func sortGenres(_ albums: [Album], _ tags: [String: AlbumTag]) {
        var spelt: [String: [String: Int]] = [:]
        var held: [String: (albums: [Album], songs: [Track])] = [:]
        for album in albums {
            var split: [String: [Track]] = [:]
            for song in album.songs {
                guard let name = tags[song.path]?.genre else { unasked += 1; continue }
                if name.isEmpty { noGenre += 1; continue }
                let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                split[key, default: []].append(song)
                spelt[key, default: [:]][name, default: 0] += 1
            }
            for (key, songs) in split {
                // A whole album when most of it fits. Only the songs that do when they're a few among many.
                let shown = songs.count * 2 >= album.songs.count ? album
                    : Album(id: "genre|" + key + "|" + album.id, songs: songs, title: album.title, artist: album.artist, preferEmbedded: album.preferEmbedded)
                held[key, default: ([], [])].albums.append(shown)
                held[key, default: ([], [])].songs += songs
            }
        }
        genres = held.map { key, found -> Genre in
            let name = (spelt[key] ?? [:]).max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key ?? key
            return Genre(id: key, name: name, albums: found.albums, songs: found.songs)
        }.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    /// Genres for a search, the biggest first.
    func genres(for input: String) -> [Genre] {
        let terms = input.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if terms.isEmpty { return [] }
        return genres.filter { genre in terms.allSatisfy { genre.name.localizedStandardContains($0) } }
            .sorted { $0.albums.count == $1.albums.count ? $0.id < $1.id : $0.albums.count > $1.albums.count }
    }

    /// The album a song is on, as the Library shows it.
    func album(of song: Track) -> Album? { albums.first { $0.songs.contains { $0.id == song.id } } }
    /// The song's own artist, even when it's on a compilation.
    func artist(of song: Track) -> Artist? { artists.first { $0.albums.contains { $0.songs.contains { $0.id == song.id } } } }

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
    /// The playlist this came from. Changes to it carry through to what's still to play.
    var list: UUID?
    var timed = false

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
    /// The playlist has changed since it was started. Songs added to it join the end, or anywhere still to come when
    /// shuffled. Songs taken out of it aren't played, and a new order is followed. Songs added by Play next stay.
    mutating func follow(from old: [String], to new: [Track]) {
        guard let now = current else { return }
        let before = Set(old), after = Set(new.map(\.id))
        func gone(_ song: Track) -> Bool { before.contains(song.id) && !after.contains(song.id) }
        let common = new.filter { before.contains($0.id) }.map(\.id)
        if !shuffled, common != old.filter({ after.contains($0) }), let spot = new.firstIndex(where: { $0.id == now.id }) {
            let extras = queue[(index + 1)...].filter { !before.contains($0.id) && !after.contains($0.id) }
            queue = new[...spot] + extras + new[(spot + 1)...]
            original = queue
            index = spot
            return
        }
        var coming = queue[(index + 1)...].filter { !gone($0) }
        let waiting = Set(coming.map(\.id))
        let added = new.filter { !before.contains($0.id) && !waiting.contains($0.id) && $0.id != now.id }
        original.removeAll { gone($0) && $0.id != now.id }
        original += added
        if shuffled { for song in added { coming.insert(song, at: Int.random(in: coming.startIndex...coming.endIndex)) } }
        else { coming += added }
        queue = queue[...index] + coming
        if !shuffled { original = queue }
    }
    /// Takes out every song that `gone` picks. The song playing now must not be one of them.
    mutating func drop(_ gone: (Track) -> Bool) {
        guard let now = current, !gone(now) else { return }
        index = queue[..<index].reduce(0) { $0 + (gone($1) ? 0 : 1) }
        queue.removeAll(where: gone)
        original.removeAll(where: gone)
    }
    /// Moves songs still to come. The places count from the next song.
    mutating func move(_ from: IndexSet, to: Int) {
        guard current != nil else { return }
        var coming = Array(queue[(index + 1)...])
        let picked = from.filter { coming.indices.contains($0) }
        guard !picked.isEmpty, (0...coming.count).contains(to) else { return }
        let moving = picked.map { coming[$0] }
        let spot = to - picked.filter { $0 < to }.count
        for i in picked.reversed() { coming.remove(at: i) }
        coming.insert(contentsOf: moving, at: spot)
        queue = Array(queue[...index]) + coming
        if !shuffled { original = queue }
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
        var list: UUID?
        var timed: Bool? = nil
    }
    struct Place: Codable, Sendable {
        var key: String
        var path: String
        var index: Int
        var seconds: Double
        var duration: Double
    }
    var saved: Saved { Saved(queue: queue.map(\.path), original: shuffled ? original.map(\.path) : nil, list: list, timed: timed ? true : nil) }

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
        list = saved.list
        timed = saved.timed == true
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

/// One music folder. `mark` goes in front of its songs' paths, so that two folders can't be confused.
/// The first folder has an empty mark, which keeps playlists made before 0.3 working. nil means it was never given one.
struct Source: Codable, Equatable, Sendable {
    var key: String
    var bookmark: Data
    var name: String
    var mark: String? = nil

    static func path(_ mark: String, _ path: String) -> String { mark.isEmpty ? path : mark + "/" + path }
}

/// The folders being followed, and the ones that were before, so going back to one brings its playlists with it.
struct FolderBook: Codable, Equatable, Sendable {
    /// Favourites, playlists and the queue are kept under this name.
    var key = ""
    var followed: [Source] = []
    var known: [Source] = []
    static let most = 12

    init() {}
    /// Moves from versions before 0.3, which followed one folder at a time.
    init(current: Source?, remembered: [Source]) {
        if var current {
            current.mark = ""
            key = current.key
            followed = [current]
        }
        known = remembered.filter { $0.key != current?.key }
    }

    var keys: [String] { ([key] + (followed + known).map(\.key)).filter { !$0.isEmpty } }

    /// Starts following a folder and gives it a mark. Returns true when its old playlists still need bringing over.
    mutating func follow(_ source: Source, avoiding taken: Set<String>) -> Bool {
        var next = source
        let before = (followed + known).first { $0.key == source.key }
        let others = (followed + known).filter { $0.key != source.key }
        let isNew = before?.mark == nil
        if let mark = before?.mark { next.mark = mark }
        else if key.isEmpty || !others.contains(where: { $0.mark == "" }) { next.mark = "" }
        else {
            let clean = source.name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
            let base = clean.isEmpty || clean == "." || clean == ".." ? "Music" : clean
            let used = Set(others.compactMap(\.mark)).union(taken)
            var mark = base, n = 2
            while used.contains(mark) { mark = "\(base) \(n)"; n += 1 }
            next.mark = mark
        }
        if key.isEmpty { key = source.key }
        if let i = followed.firstIndex(where: { $0.key == next.key }) { followed[i] = next } else { followed.append(next) }
        known.removeAll { $0.key == next.key }
        return isNew && key != next.key
    }
    mutating func unfollow(_ key: String) {
        guard let i = followed.firstIndex(where: { $0.key == key }) else { return }
        known.insert(followed.remove(at: i), at: 0)
        // The first folder is never forgotten, because its songs have no mark to tell them apart.
        while known.count > FolderBook.most, let old = known.lastIndex(where: { $0.mark != "" }) { known.remove(at: old) }
    }
    /// Which folder a song is in, and its path there.
    static func owner(of path: String, marks: [String]) -> (index: Int, path: String)? {
        for (i, mark) in marks.enumerated() where !mark.isEmpty && path.hasPrefix(mark + "/") {
            return (i, String(path.dropFirst(mark.count + 1)))
        }
        return marks.firstIndex(of: "").map { ($0, path) }
    }
    enum Overlap { case none, same, inside, around }
    static func overlap(_ new: String, with old: String) -> Overlap {
        if new == old { return .same }
        if new.hasPrefix(old + "/") { return .inside }
        return old.hasPrefix(new + "/") ? .around : .none
    }
}

/// The space the app has. On an open iPhone Duo there's room for the library and the player together.
struct Room: Equatable, Sendable {
    var width: Double = 0        // between the safe edges
    var leading: Double = 0
    var trailing: Double = 0
    var all: Double { width + leading + trailing }
    var isWide: Bool { all >= 600 }
    /// Half the display, so the two sides meet at the fold, less whatever the system keeps along that edge.
    func half(onLeft: Bool) -> Double { max(0, all / 2 - (onLeft ? leading : trailing)) }
}
/// What an open iPhone Duo shows.
enum Spread: String, Sendable {
    case albums, split, player
    /// The player can't fill the screen when there's nothing in it.
    func shown(hasSong: Bool) -> Spread { self == .player && !hasSong ? .split : self }
}

/// The few tunes that come with the app. They're copied into Mizzle's own folder, as ordinary files that can be deleted.
enum Samples {
    static let folder = "Sample Music"

    private static func files(in source: URL) -> [String] {
        let fm = FileManager.default
        return (fm.subpaths(atPath: source.path) ?? []).filter {
            var isFolder: ObjCBool = false
            return fm.fileExists(atPath: source.appendingPathComponent($0).path, isDirectory: &isFolder) && !isFolder.boolValue
                && Track.formats.contains(($0 as NSString).pathExtension.lowercased())
        }
    }
    static func add(from source: URL, to place: URL) throws {
        let fm = FileManager.default
        for name in files(in: source) {
            let target = place.appendingPathComponent(folder).appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) { continue }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source.appendingPathComponent(name), to: target)
        }
    }
    /// A quick look, for deciding whether to offer the button.
    static func any(from source: URL, in place: URL) -> Bool {
        files(in: source).contains { FileManager.default.fileExists(atPath: place.appendingPathComponent(folder).appendingPathComponent($0).path) }
    }
    /// The sample files that are still there, and still ours: the same name and the same contents.
    static func left(from source: URL, in place: URL) -> [URL] {
        files(in: source).compactMap { name in
            let target = place.appendingPathComponent(folder).appendingPathComponent(name)
            return FileManager.default.contentsEqual(atPath: source.appendingPathComponent(name).path, andPath: target.path) ? target : nil
        }
    }
    /// Deletes only those files, then any folders that leaves empty. Music somebody added beside them stays.
    static func remove(from source: URL, in place: URL) throws {
        let fm = FileManager.default
        let home = place.appendingPathComponent(folder)
        for file in left(from: source, in: place) {
            try fm.removeItem(at: file)
            var above = file.deletingLastPathComponent()
            while above.path.hasPrefix(home.path), (try? fm.contentsOfDirectory(atPath: above.path))?.allSatisfy({ $0 == ".DS_Store" }) == true {
                try fm.removeItem(at: above)
                above.deleteLastPathComponent()
            }
        }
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
    func hush(over seconds: Double = 0.12, _ done: (() -> Void)? = nil) {
        Self.queue.async { [self] in
            goal.level = 0
            pace = Float(Self.tick / max(Self.tick, seconds))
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

/// Whether the song the Mac says it is playing is this one. The Mac sends its title and album, not where it is.
enum OnNow {
    static func same(_ title: String, _ album: String, name: String?, file: String, in tagged: String?) -> Bool {
        guard !title.isEmpty else { return false }
        if let tagged, !tagged.isEmpty, !album.isEmpty, tagged.caseInsensitiveCompare(album) != .orderedSame { return false }
        if let name, !name.isEmpty { return name == title }
        // Without the title from its tags, go by the file's name after its track number, such as "02 - " or "2-01 ".
        let bare = file.replacingOccurrences(of: "^[0-9]{1,3}([-.][0-9]{1,3})?[ ._-]+", with: "", options: .regularExpression)
        return file.caseInsensitiveCompare(title) == .orderedSame || bare.caseInsensitiveCompare(title) == .orderedSame
    }
}

struct Mix: Identifiable, Codable, Sendable {
    var timed: Bool? = nil
    var id = UUID()
    var name: String
    var paths: [String] = []
    /// Favourites aren't a playlist you made, but what's playing can follow them the same way.
    static let favourites = UUID(uuidString: "00000000-0000-0000-0000-00000000F0F0")!

    func holds(_ songs: [String]) -> Bool { !songs.isEmpty && Set(paths).isSuperset(of: songs) }
    /// Adds the songs that aren't there yet, or takes them all out when every one of them is.
    mutating func toggle(_ songs: [String]) {
        if holds(songs) { let gone = Set(songs); paths.removeAll { gone.contains($0) } }
        else { add(songs) }
    }
    mutating func add(_ songs: [String]) {
        var here = Set(paths)
        for song in songs where here.insert(song).inserted { paths.append(song) }
    }
    /// Moves songs within the ones on screen. Songs that can't be shown just now keep their places.
    mutating func move(_ visible: [String], from: IndexSet, to: Int) {
        let moving = from.filter { visible.indices.contains($0) }.map { visible[$0] }
        let before = visible.indices.filter { $0 < to && !from.contains($0) }.map { visible[$0] }
        let after = visible.indices.filter { $0 >= to && !from.contains($0) }.map { visible[$0] }
        var next = (before + moving + after).makeIterator()
        let shown = Set(visible)
        paths = paths.map { shown.contains($0) ? (next.next() ?? $0) : $0 }
    }
}

/// How far you got in each long recording. Ordinary songs always start at the beginning.
struct Spots: Codable, Equatable, Sendable {
    struct Spot: Codable, Equatable, Sendable {
        var seconds: Double
        var date: Date
        /// Places saved before 0.6.3 don't have this.
        var duration: Double?
    }
    static let long = 1200.0
    static let most = 300
    private(set) var at: [String: Spot] = [:]

    mutating func note(_ path: String, seconds: Double, duration: Double, now: Date = Date()) {
        guard duration >= Self.long, seconds.isFinite else { return }
        // Barely started, or as good as finished.
        guard seconds > 30, seconds < duration - 60 else { at[path] = nil; return }
        at[path] = Spot(seconds: seconds, date: now, duration: duration)
        if at.count > Self.most, let oldest = at.min(by: { $0.value.date < $1.value.date }) { at[oldest.key] = nil }
    }
    func start(_ path: String) -> Double? { at[path]?.seconds }
    mutating func forget(_ path: String) { at[path] = nil }
    /// Unfinished recordings, the one heard last first.
    var unfinished: [String] {
        at.sorted { $0.value.date == $1.value.date ? $0.key < $1.key : $0.value.date > $1.value.date }.map(\.key)
    }
}

/// What's been played, for the lists that fill themselves in.
struct Plays: Codable, Equatable, Sendable {
    private(set) var counts: [String: Int] = [:]
    private(set) var recent: [String] = []
    /// When each song was last heard. Kept since 0.6.3.
    private(set) var last: [String: Date]?
    static let shown = 100

    mutating func add(_ path: String, now: Date = Date()) {
        counts[path, default: 0] += 1
        if last == nil { last = [:] }
        last?[path] = now
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > Self.shown { recent.removeLast(recent.count - Self.shown) }
    }
    /// Albums to dig out: those with nothing in them ever played, or else the ones left alone the longest.
    func forgotten(_ albums: [Album]) -> [Album] {
        let never = albums.filter { album in !album.songs.contains { counts[$0.path] != nil } }
        if !never.isEmpty { return never }
        let dated = albums.map { album in (album, album.songs.compactMap { last?[$0.path] }.max() ?? .distantPast) }
        return dated.sorted { $0.1 < $1.1 }.prefix(max(1, albums.count / 10)).map { $0.0 }
    }
    var most: [String] {
        let place = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
        typealias Entry = (path: String, count: Int, place: Int)
        func before(_ a: Entry, _ b: Entry) -> Bool {
            if a.count != b.count { return a.count > b.count }
            return a.place == b.place ? a.path < b.path : a.place < b.place
        }
        // One look at each song, keeping only the best so far. Sorting all of a big collection would be slow.
        var best: [Entry] = []
        for (path, count) in counts {
            if best.count == Self.shown, let worst = best.last, count < worst.count { continue }
            let entry: Entry = (path, count, place[path] ?? Int.max)
            if best.count == Self.shown, let worst = best.last, !before(entry, worst) { continue }
            best.insert(entry, at: best.firstIndex { before(entry, $0) } ?? best.count)
            if best.count > Self.shown { best.removeLast() }
        }
        return best.map(\.path)
    }
}

/// What a sound file is made of, in words.
enum FileFacts {
    static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    static func codec(_ id: UInt32, isFloat: Bool = false) -> String {
        switch id {
        case code("flac"): return "FLAC (lossless)"
        case code("alac"): return "Apple Lossless (ALAC)"
        case code("lpcm"): return isFloat ? "PCM, floating point (lossless)" : "PCM (lossless)"
        case code(".mp3"): return "MP3"
        case code(".mp2"): return "MP2"
        case code("aac "): return "AAC"
        case code("aach"), code("aacp"): return "HE-AAC"
        case code("opus"): return "Opus"
        default:
            let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: id >> UInt32($0)) }
            let name = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            return bytes.allSatisfy { (32..<127).contains($0) } && !name.isEmpty ? name.uppercased() : "Unknown"
        }
    }
    /// FLAC and Apple Lossless keep their depth in the flags. MP3 and AAC don't have one.
    static func depth(_ id: UInt32, flags: UInt32, bits: UInt32) -> Int? {
        if id == code("flac") || id == code("alac") { return [1: 16, 2: 20, 3: 24, 4: 32][flags] }
        return id == code("lpcm") && bits > 0 ? Int(bits) : nil
    }
    static func average(bytes: Int64, seconds: Double) -> Double { seconds > 0 ? Double(bytes) * 8 / seconds : 0 }
    static func rate(_ bitsPerSecond: Double) -> String { "\(Int((bitsPerSecond / 1000).rounded()).formatted()) kbps" }
    /// A playlist's playing time, such as 1 hr 42 min.
    static func total(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\((minutes / 60).formatted()) hr" : "\((minutes / 60).formatted()) hr \(minutes % 60) min"
    }
    static func length(_ seconds: Double) -> String {
        let n = Int(max(0, seconds).rounded())
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }
}

enum Blend {
    static let choices: [Double] = [0, 2, 4, 6, 8, 12]
    /// An album playing in its own order runs straight on. Anything else can fade from one song to the next.
    static func suits(_ now: Track, _ next: Track, shuffled: Bool, noGap: Bool) -> Bool {
        !(noGap && !shuffled && now.folder == next.folder)
    }
    /// Too short to fade in and out of comfortably.
    static func fits(_ duration: Double, _ fade: Double) -> Bool { fade > 0 && duration >= fade * 3 }
}

/// The sound chosen for one pair of headphones, car or speaker.
struct OutputSound: Codable, Equatable, Sendable {
    var sound: Sound
    var night: Sound
    var midnight: Bool
    var valid: Bool { sound.valid && night.valid }

    static func key(type: String, uid: String) -> String {
        if type == "Speaker" || type == "Receiver" { return "phone" }
        // Bluetooth adds an ending that differs between music and calls.
        if uid.contains(":"), let dash = uid.firstIndex(of: "-") { return String(uid[..<dash]) }
        return type + "|" + uid
    }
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

struct Sound: Codable, Equatable, Sendable {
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
    /// To the nearest half, for the sliders and buttons.
    static func half(_ value: Double, in range: ClosedRange<Double>) -> Double {
        let near = (min(max(value, range.lowerBound), range.upperBound) * 2).rounded() / 2
        return near == 0 ? 0 : near
    }
    /// A number typed in, such as 3, -4.5, +2,5 or "6 dB". Kept to one decimal place and to what's allowed.
    static func typed(_ text: String, in range: ClosedRange<Double>) -> Double? {
        let plain = text.lowercased().replacingOccurrences(of: "db", with: "").replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "\u{2212}", with: "-").replacingOccurrences(of: "\u{2013}", with: "-")
            .filter { !$0.isWhitespace }
        guard let value = Double(plain), value.isFinite else { return nil }
        let near = (min(max(value, range.lowerBound), range.upperBound) * 10).rounded() / 10
        return near == 0 ? 0 : near
    }
    static func text(_ value: Double) -> String { value == 0 ? "0.0" : String(format: "%+.1f", value) }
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
    /// For listening late: deep bass and bright treble that still come through quietly, with the level turned down.
    static let midnight: Sound = {
        var night = Sound()
        night.enabled = true
        night.trim = -2
        night.gains = frequencies.map { f in
            // Deep bass below 60 Hz, gone by 220 Hz. Treble from 3 kHz, all of it by 10 kHz.
            let x = log2(Double(f))
            let bass = min(1, max(0, (log2(220.0) - x) / log2(220.0 / 60)))
            let treble = min(1, max(0, (x - log2(3000.0)) / log2(10000.0 / 3000)))
            return ((bass * 4.5 + treble * 4) * 2).rounded() / 2
        }
        return night
    }()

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
