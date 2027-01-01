import Foundation

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
    print("PASS  \(message)")
}
func track(_ name: String) -> Track { Track(path:name,bytes:128,modified:1) }
check(Track.safe("Artist/^Album/01 #1.mp3"),"Keep punctuation in music paths")
check(!["../one","/song","a/./x","a/../x","x//y",""].contains(where: Track.safe),"Reject invalid relative paths")
let songs = [track("First/Live/10.flac"),track("First/Live/2.flac"),track("Other/Live/1.m4a"),track("lone.mp3")]
let library = Catalogue(sorted:songs.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
check(library.albums.count == 3,"Same album names in separate folders stay separate")
check(library.matching("first LIVE").map(\.title) == ["2","10"],"Match all terms and preserve natural order")
check(songs[1].artist == "First" && songs[1].album == "Live" && songs[1].format == "FLAC","Read folder labels")
check(songs[3].album == "Loose tracks","Root-level track")
check(RepeatMode.off.index(after:2,count:3,natural:true) == nil,"End of queue")
check(RepeatMode.one.index(after:1,count:3,natural:true) == 1,"Repeat one")
check(RepeatMode.one.index(after:1,count:3,natural:false) == 2,"Next overrides repeat one")
check(RepeatMode.all.index(after:2,count:3,natural:true) == 0,"Wrap queue")
check(RepeatMode.all.index(after:0,count:0,natural:true) == nil,"Empty queue")
let bands = Sound.frequencies
check(bands.count == 24 && bands.first == 32 && bands.last == 16000 && bands == bands.sorted() && Set(bands).count == 24,"24 unique frequency centres")
var tone = Sound()
tone.gains[4] = 8
tone.trim = -2
check(tone.preamp == -10,"Automatic preamp")
tone.gains.removeLast()
check(!tone.valid,"Reject incomplete EQ data")
// Match the Mac album grid, including mixed folders, compilations and blank tags.
let sample = [track("First/Live/01.mp3"), track("First/Live/02.mp3"),
              track("Second/Live/03.flac"), track("Third/Set/04.m4a"),
              track("Fourth/Set/05.mp3"), track("Fifth/Retry/06.mp3")]
let folderIndex = Catalogue(sorted: sample)
let cache = [
    sample[0].revision: AlbumTag(title: "Night", artist: "Alpha"),
    sample[1].revision: AlbumTag(title: "Morning", artist: "Alpha"),
    sample[2].revision: AlbumTag(title: "Night", artist: "Beta"),
    sample[3].revision: AlbumTag(title: "", artist: ""),
    sample[4].revision: AlbumTag(title: "", artist: "")
]
let titleData = try PropertyListEncoder().encode(cache)
let reloaded = try PropertyListDecoder().decode([String: AlbumTag].self, from: titleData)
let tagged = TitleIndex(tracks: sample, cache: reloaded)
check(tagged.albums.count == 4 && folderIndex.albums.count == 5, "Title and folder views are independent")
let night = tagged.albums.first { $0.title == "Night" }
check(night?.songs == [sample[0], sample[2]] && night?.artist == "Various artists", "Merge titles across artists and paths")
check(night?.preferEmbedded == true, "Prefer embedded artwork for a folder with multiple titles")
check(tagged.albums.contains { $0.title == "Morning" && $0.songs == [sample[1]] }, "Split two album tags in one folder")
check(tagged.missingTitle == 2 && tagged.albums.contains { $0.title == "Unknown album" && $0.songs.count == 2 }, "One unknown group for untagged music")
check(tagged.unreadable == 1 && tagged.albums.contains { $0.title == "Retry" }, "Failed reads remain visible for retry")
let allTagged = tagged.albums.flatMap { $0.songs }
check(allTagged.count == sample.count && Set(allTagged) == Set(sample), "Every track appears exactly once")
check(folderIndex.matching("beta night 03", titles: tagged) == [sample[2]], "Search artist, album and file together")
let changed = Track(path: sample[0].path, bytes: 128, modified: 2)
check(TitleIndex(tracks: [changed], cache: reloaded).unreadable == 1, "Reject stale cached tags")

// Track order
func ordered(_ rows: [(String, Int?, Int?)]) -> [String] {
    let songs = rows.map { track($0.0) }
    var tags: [String: AlbumTag] = [:]
    for row in rows { tags[row.0] = AlbumTag(title: "A", artist: "", number: row.1, disc: row.2) }
    return AlbumOrder.sorted(songs, tags: tags).map(\.path)
}
check(ordered([("X/a.mp3",3,nil),("X/b.mp3",1,nil),("X/c.mp3",10,nil),("X/d.mp3",2,nil)]) == ["X/b.mp3","X/d.mp3","X/a.mp3","X/c.mp3"], "Order by track number")
check(ordered([("X/a.mp3",nil,nil),("X/z.mp3",1,nil)]) == ["X/z.mp3","X/a.mp3"], "Songs with no number come last")
check(ordered([("X/10 a.mp3",nil,nil),("X/2 b.mp3",nil,nil)]) == ["X/2 b.mp3","X/10 a.mp3"], "Fall back to file name order")
check(ordered([("X/CD 2/a.mp3",1,nil),("X/CD 1/b.mp3",2,nil),("X/CD 1/c.mp3",1,nil)]) == ["X/CD 1/c.mp3","X/CD 1/b.mp3","X/CD 2/a.mp3"], "Disc folders in order")
check(OnNow.same("! (Retrotech Adjustment)","Formerly",name:"! (Retrotech Adjustment)",file:"01 - ! (Retrotech Adjustment)",in:"Formerly") && !OnNow.same("! (Retrotech Adjustment)","Formerly",name:"I Like Your Old remix",file:"02 - I Like Your Old remix",in:"Formerly"), "The Mac's song is marked, and only that one")
check(OnNow.same("Fix My Brain","Chair",name:nil,file:"2-01 Fix My Brain",in:"Chair") && OnNow.same("Stars","xx",name:nil,file:"1.11 - Stars",in:"XX") && OnNow.same("1979","",name:nil,file:"1979",in:nil), "By file name when there are no tags")
check(!OnNow.same("Intro","One",name:"Intro",file:"Intro",in:"Two") && !OnNow.same("","",name:"",file:"",in:nil), "The same title on another album isn't marked")
check(AlbumOrder.disc(inFile:"2-01 Fix My Brain (SiriusXM Session).m4a",number:1) == 2 && AlbumOrder.disc(inFile:"1.11 - Stars.m4a",number:11) == 1 && AlbumOrder.disc(inFile:"10-02 X.flac",number:2) == 10, "Disc from a file's name")
check(["01 Song.m4a","01 - Song.m4a","3-04 Song.m4a","2-1999 Song.mp3","24-7 Song.mp3","0-01 Song.mp3","Song 2-01.mp3"].allSatisfy { AlbumOrder.disc(inFile:$0,number:1) == nil } && AlbumOrder.disc(inFile:"2-01 X.m4a",number:0) == nil, "Other names don't say")
check(ordered([("X/a.mp3",1,2),("X/b.mp3",2,1),("X/c.mp3",1,1)]) == ["X/c.mp3","X/b.mp3","X/a.mp3"], "Disc tags in one folder")
check(ordered([("P/a.mp3",3,nil),("Q/b.mp3",1,nil),("R/c.mp3",2,nil)]) == ["Q/b.mp3","R/c.mp3","P/a.mp3"], "One album gathered from several folders")
check(ordered([("P/Hits/b.mp3",1,nil),("Q/Hits/a.mp3",1,nil),("P/Hits/a.mp3",2,nil),("Q/Hits/c.mp3",2,nil)]) == ["P/Hits/b.mp3","P/Hits/a.mp3","Q/Hits/a.mp3","Q/Hits/c.mp3"], "Different albums with one title stay apart")
check(TagNumber.value("07/14") == 7 && TagNumber.value("0") == nil && TagNumber.value("A1") == nil, "Read track numbers written as text")
check(TagNumber.value(Data([0,0,1,4,0,20,0,0])) == 260 && TagNumber.value(Data([0,0,0,0])) == nil && TagNumber.value(Data([1])) == nil, "Read track numbers written as bytes")
check(TagNumber.kind("id3/TRCK") == .track && TagNumber.kind("itsk/trkn") == .track && TagNumber.kind("vorb/TRACKNUMBER") == .track && TagNumber.kind("id3/TPOS") == .disc && TagNumber.kind("itsk/disk") == .disc && TagNumber.kind("id3/TIT2") == nil, "Recognise track and disc tags")
let old = try PropertyListEncoder().encode(["x": ["title": "T", "artist": "A"]])
check(try PropertyListDecoder().decode([String: AlbumTag].self, from: old)["x"]?.number == nil, "Older saved tags still open")

let fractional = (0..<500).map { Track(path: "a/\($0)", bytes: 9, modified: 1_798_000_000 + Double($0) / 7) }
func decoded0() -> [Track] {
    guard let d = try? PropertyListEncoder().encode(fractional) else { return [] }
    return (try? PropertyListDecoder().decode([Track].self, from: d)) ?? [track("bad")]
}
// Saved tags
var store = SavedTags()
check(store.pending(sample, retry: false, refresh: false) == sample && !store.ready(for: sample), "Read everything the first time")
for song in sample.dropLast() { store.record(song.revision, AlbumTag(title: "T", artist: "A", number: 4, genre: "")) }
store.record(sample[5].revision, nil)
store = try PropertyListDecoder().decode(SavedTags.self, from: PropertyListEncoder().encode(store)).kept(for: sample)
check(store.pending(sample, retry: false, refresh: false).isEmpty && store.ready(for: sample), "Read nothing on the next launch")
check(store.pending(sample, retry: true, refresh: false) == [sample[5]], "Rescan retries only failed songs")
check(store.pending(sample, retry: false, refresh: true) == sample, "Refresh reads every song")
let edited = [changed] + sample.dropFirst()
check(store.kept(for: edited).pending(edited, retry: false, refresh: false) == [changed], "Read only a changed song")
store.record(sample[0].revision, nil)
check(store.tags[sample[0].revision]?.number == 4 && store.failed.count == 1, "A failed refresh keeps the old tag")
let reopened = decoded0()
check(reopened.allSatisfy { a in fractional.contains { $0.revision == a.revision } }, "Saved dates match exactly after reopening")

let defaults = Sound()
check(defaults.preset == .flat && !defaults.enabled && defaults.autoHeadroom && defaults.trim == 0 &&
      defaults.gains == Array(repeating: 0.0, count: 24), "Reset returns to factory defaults")
check(EQPreset.allCases.count == 17, "Mac presets plus Party and Techno")
var custom = Sound()
custom.autoHeadroom = false
custom.trim = -2
for option in EQPreset.allCases {
    let applied = custom.applying(option)
    let restored = try JSONDecoder().decode(Sound.self, from: JSONEncoder().encode(applied))
    check(applied.valid && applied.enabled && applied.autoHeadroom && applied.trim == -2 &&
          applied.gains.allSatisfy { ($0 * 2).rounded() == $0 * 2 } &&
          applied == restored && restored.preset == option, "Apply and restore " + option.rawValue)
}
custom = defaults.applying(.party)
custom.gains[0] = -10
check(custom.preset == nil, "A hand-edited curve is Custom")
check(custom.applying(.flat).enabled && custom.applying(.flat).gains == defaults.gains, "Flat keeps EQ enabled")
// Artists, letters and newest
check(ArtistName.main("Ja Rule feat. Ashanti") == "Ja Rule" && ArtistName.main("A (ft. B)") == "A" && ArtistName.main("Little Feat") == "Little Feat" && ArtistName.main("Daft Punk") == "Daft Punk" && ArtistName.main("Feat. X") == "Feat. X", "Leave guests out of artist names")
check(Letter.of("Émilie") == "E" && Letter.of("(What's") == "#" && Letter.of("4 Hero") == "#" && Letter.of("") == "#" && Letter.of("zero") == "Z", "First letters")
check(Letter.stops([("_a","1"),("9","2"),("Abba","3"),("Air","4"),("Blur","5"),("日本","6")]).map { $0.label + $0.target } == ["#1","A3","B5"], "A to Z stops")
let mixed = [Track(path:"P/One/1.mp3",bytes:1,modified:5), Track(path:"P/One/2.mp3",bytes:1,modified:9), Track(path:"Q/Two/1.mp3",bytes:1,modified:7)]
let mixedTags = [mixed[0].revision: AlbumTag(title:"One",artist:"Haim"), mixed[1].revision: AlbumTag(title:"One",artist:"HAIM feat. X"), mixed[2].revision: AlbumTag(title:"Two",artist:"")]
let mixedIndex = TitleIndex(tracks: mixed, cache: mixedTags)
let shelf = Shelf(albums: mixedIndex.albums, tags: mixedIndex.byPath)
check(shelf.artists.count == 2 && shelf.artists[0].id == "haim" && shelf.artists[0].songs.count == 2 && shelf.artists[1].name == "Unknown artist", "Group artists whatever the capitals")
check(shelf.newest.map(\.title) == ["One","Two"] && shelf.titled, "Newest first")

func findAlbums(_ words: String) -> [String] {
    let songs = Catalogue(sorted: mixed).matching(words, titles: mixedIndex)
    return shelf.albums(for: words, songs: songs).map(\.title)
}
check(findAlbums("haim") == ["One"] && findAlbums("two") == ["Two"] && findAlbums("nothing").isEmpty, "Search finds albums by artist and title")
check(findAlbums("1") == ["One","Two"] && findAlbums("P/One/2") == ["One"], "Search finds the album a song is on")

// Several folders
func folder(_ k: String, _ n: String = "Music", _ mark: String? = nil) -> Source { Source(key: k, bookmark: Data([1]), name: n, mark: mark) }
struct OldSource: Codable { var key: String; var bookmark: Data; var name: String }
let oldFolders = try JSONEncoder().encode([OldSource(key: "own", bookmark: Data(), name: "Mizzle Audio"), OldSource(key: "K", bookmark: Data([1]), name: "Music 3580")])
let kept2 = try JSONDecoder().decode([Source].self, from: oldFolders)
var book = FolderBook(current: kept2[1], remembered: kept2)
check(book.key == "K" && book.followed.map(\.key) == ["K"] && book.followed[0].mark == "" && book.known.map(\.key) == ["own"], "The old folder keeps its place, and its playlists")
check(book.follow(kept2[0], avoiding: []) && book.followed.map { $0.mark ?? "?" } == ["", "Mizzle Audio"] && book.known.isEmpty, "A remembered folder brings its playlists over")
check(!book.follow(folder("own", "Mizzle Audio"), avoiding: []) && book.followed.count == 2, "Playlists are only brought over once")
_ = book.follow(folder("U", "Mizzle Audio"), avoiding: [])
_ = book.follow(folder("V", "A/B"), avoiding: ["A-B"])
check(book.followed.map { $0.mark ?? "?" } == ["", "Mizzle Audio", "Mizzle Audio 2", "A-B 2"], "Folders with the same name are told apart")
book.unfollow("K")
_ = book.follow(folder("W", "New"), avoiding: [])
check(book.followed.last?.mark == "New" && book.known.map(\.key) == ["K"] && book.key == "K", "The first folder's place is kept for it")
check(!book.follow(folder("K", "Music 3580"), avoiding: []) && book.followed.last?.mark == "", "It comes back to the same place")
for i in 0..<30 { _ = book.follow(folder("x\(i)", "x"), avoiding: []); if i == 0 { book.unfollow("K") }; book.unfollow("x\(i)") }
check(book.known.count == FolderBook.most && book.known.contains { $0.key == "K" } && Set(book.keys).count == book.keys.count - 1, "Old folders are forgotten in the end, but not the first")
var fresh = FolderBook(current: nil, remembered: kept2)
check(!fresh.follow(folder("K", "Music 3580"), avoiding: []) && fresh.key == "K" && fresh.followed[0].mark == "" && fresh.known.map(\.key) == ["own"], "Starting from the welcome screen, the first folder chosen comes first")
check(try JSONDecoder().decode(FolderBook.self, from: JSONEncoder().encode(book)) == book, "The list of folders is saved")
func owner(_ p: String) -> String { FolderBook.owner(of: p, marks: ["", "USB", "USB 2"]).map { "\($0.index):\($0.path)" } ?? "none" }
check(owner("USB/A/1.mp3") == "1:A/1.mp3" && owner("USB 2/A/1.mp3") == "2:A/1.mp3" && owner("A/USB/1.mp3") == "0:A/USB/1.mp3", "Find the folder a song is in")
check(FolderBook.owner(of: "A/1.mp3", marks: ["USB"]) == nil, "A song from a folder that's gone has no owner")
check(FolderBook.overlap("/a/b", with: "/a/b") == .same && FolderBook.overlap("/a/b/c", with: "/a/b") == .inside
      && FolderBook.overlap("/a", with: "/a/b") == .around && FolderBook.overlap("/a/bc", with: "/a/b") == .none, "Notice folders inside each other")
var carried = SavedTags()
let plain = track("Haim/One/1.mp3")
carried.record(plain.revision, AlbumTag(title: "One", artist: "Haim"))
check(carried.marked([plain], "USB")[plain.marked("USB").revision]?.artist == "Haim" && carried.marked([plain], "").count == 1 && plain.marked("") == plain, "Saved tags follow the songs, with nothing read again")
let both2 = Catalogue(sorted: [plain, plain.marked("USB")])
check(both2.byPath.count == 2 && both2.albums.count == 2, "The same album in two folders is kept apart")

// Picking albums
let pickA = Album(id: "a", songs: [track("Pearl Jam/Ten/1.mp3"), track("Pearl Jam/Ten/2.mp3")], title: "A"), pickB = Album(id: "b", songs: [track("Pearl Jam/Ten/2.mp3"), track("Queen/Jazz/1.mp3")], title: "B")
var ticked = Picks(); ticked.toggle(pickB); ticked.add([pickA, pickB])
check(ticked.albums.map(\.id) == ["b", "a"] && ticked.songs.map(\.path) == ["Pearl Jam/Ten/2.mp3", "Queen/Jazz/1.mp3", "Pearl Jam/Ten/1.mp3"], "Picked in the order tapped, each song once")
check(ticked.bytes == (pickA.songs + pickB.songs).reduce(0) { $0 + $1.bytes }, "Adds up their size")
ticked.toggle(pickB); check(!ticked.has(pickB) && ticked.has(pickA) && ticked.albums.count == 1 && ticked.bytes == pickA.songs.reduce(0) { $0 + $1.bytes }, "Tapped again: let go")
ticked.drop([pickA, pickB]); check(ticked.albums.isEmpty && ticked.bytes == 0 && ticked.songs.isEmpty, "None left")

// Copying
let three = ["Cher/Believe/1.mp3", "Cher/Believe/2.mp3", "Cher/Believe/3.mp3"].map { track($0) }
var copying = Copying(); copying.begin(three, here: Set(three.map(\.path))); check(!copying.isGoing && copying.finished == nil, "Everything here already: nothing to show")
copying.ask(three); copying.begin(three, here: ["Cher/Believe/1.mp3"]); check(copying.isGoing && copying.total == 3 && copying.done == 1, "Counts what was asked for")
copying.came("Cher/Believe/2.mp3"); check(copying.done == 2 && copying.finished == nil, "Counts them as they come")
copying.end(); check(!copying.isGoing && copying.finished == .init(songs: 2, missed: 1), "Says it's finished, and that one is missing")
copying.seen(); copying.begin(three, here: ["Cher/Believe/1.mp3", "Cher/Believe/2.mp3"]); copying.end(); check(!copying.isGoing && copying.finished == nil, "One that can't be had isn't mentioned every time")
copying.retry(); copying.begin(three, here: ["Cher/Believe/1.mp3", "Cher/Believe/2.mp3"]); check(copying.total == 1, "Until it's tried again")
copying.drop(["Cher/Believe/3.mp3"]); check(!copying.isGoing, "Stopped"); copying.end(); check(copying.finished == nil, "Stopping isn't finishing")

// Genres
check(GenreName.value("(17)") == "Rock" && GenreName.value("18") == "Techno" && GenreName.value(" Trip-Hop ") == "Trip-Hop" && GenreName.value("80") == "80" && GenreName.value(Data([0, 18])) == "Rock" && GenreName.value(Data([0, 0])) == nil, "Genres kept as numbers get their names")
check(GenreName.isGenre("id3/TCON") && GenreName.isGenre("itsk/%A9gen") && GenreName.isGenre("itsk/gnre") && GenreName.isGenre("vorb/GENRE") && !GenreName.isGenre("id3/TIT2"), "Finds the genre in MP3, M4A and FLAC")
let kinds = ["A/1.mp3", "A/2.mp3", "A/3.mp3", "B/1.mp3", "B/2.mp3", "B/3.mp3", "C/1.mp3"].map { track($0) }
let kindTags = Dictionary(uniqueKeysWithValues: zip(kinds, [("One", "Techno"), ("One", "techno"), ("One", "Techno"), ("Mix", "Techno"), ("Mix", "Jazz"), ("Mix", "Jazz"), ("Bare", "")]).map { ($0.revision, AlbumTag(title: $1.0, artist: "X", genre: $1.1)) })
let kindIndex = TitleIndex(tracks: kinds, cache: kindTags), kindShelf = Shelf(albums: kindIndex.albums, tags: kindIndex.byPath)
check(kindShelf.genres.map(\.name) == ["Jazz", "Techno"] && kindShelf.noGenre == 1 && kindShelf.unasked == 0, "Genres A to Z, whatever the capitals")
check(kindShelf.genres[1].songs.count == 4 && kindShelf.genres[1].albums.map(\.songs.count).sorted() == [1, 3] && kindShelf.genres[0].albums[0].songs.count == 3, "Whole albums, or just the songs that fit")
check(kindShelf.genres(for: "TECH").map(\.name) == ["Techno"] && kindShelf.genres(for: "").isEmpty && kindShelf.genres(for: "polka").isEmpty, "Searching finds a genre")
var older = SavedTags()
for song in kinds { older.record(song.revision, AlbumTag(title: "T", artist: "A")) }
check(older.pending(kinds, retry: false, refresh: false).isEmpty && older.pending(kinds, retry: false, refresh: false, genres: true) == kinds, "Songs read before genres are only read again when asked")
older.record(kinds[0].revision, AlbumTag(title: "T", artist: "A", genre: "")); older.record(kinds[1].revision, nil)
check(older.pending(kinds, retry: false, refresh: false, genres: true).count == 5 && older.tags[kinds[1].revision]?.title == "T", "Each is only looked at once, and nothing is lost")
check(Shelf(albums: kindIndex.albums, tags: kindIndex.byPath.mapValues { AlbumTag(title: $0.title, artist: $0.artist) }).unasked == 7, "Knows how many haven't been looked at")

// Midnight
let late = Sound.midnight
check(late.valid && late.enabled && late.gains[0] == 4.5 && late.gains[23] == 4, "Midnight has deep bass and high treble")
check(late.gains[9...12].allSatisfy { $0 == 0.0 }, "And leaves voices alone")
check(Double(late.preamp) <= -late.peak - 2 && late.preamp >= -14, "Its preamp makes room for the boosts, then comes down further")

// Places in long recordings
var spots = Spots()
spots.note("set", seconds: 2590, duration: 7200)
spots.note("song", seconds: 100, duration: 240)
check(spots.start("set") == 2590 && spots.start("song") == nil, "Long sets keep their place, songs don't")
spots.note("set", seconds: 0, duration: 7200)
check(spots.start("set") == nil, "Starting again forgets the place")
spots.note("set", seconds: 7170, duration: 7200)
check(spots.start("set") == nil, "So does reaching the end")
for i in 0..<320 { spots.note("s\(i)", seconds: 100, duration: 7200, now: Date(timeIntervalSince1970: Double(i))) }
check(spots.at.count == Spots.most && spots.start("s0") == nil && spots.start("s319") == 100, "Only the oldest places are forgotten")
check(try JSONDecoder().decode(Spots.self, from: JSONEncoder().encode(spots)) == spots, "Places are saved")

// Played lists
var plays = Plays()
for p in ["a", "b", "c", "b", "a", "b"] { plays.add(p) }
check(plays.recent == ["b", "a", "c"] && plays.most == ["b", "a", "c"], "Recently and most played")
plays.add("c")
check(plays.recent == ["c", "b", "a"] && plays.most == ["b", "c", "a"], "A tie goes to the one heard last")
for i in 0..<50_000 { plays.add("x\(i)") }
check(plays.recent.count == 100 && plays.counts.count == 50_003 && plays.last?.count == 50_003 && plays.most.first == "b" && plays.most.count == 100, "Every song played is remembered, however many")
var mixture = Plays()
for i in 0..<3000 { mixture.add("m\(i * 7919 % 1000)") }
for i in 0..<400 { mixture.add("m\(i * i % 1000)") }
let ranks = Dictionary(uniqueKeysWithValues: mixture.recent.enumerated().map { ($1, $0) })
let slow = mixture.counts.sorted { a, b in
    if a.value != b.value { return a.value > b.value }
    let x = ranks[a.key] ?? Int.max, y = ranks[b.key] ?? Int.max
    return x == y ? a.key < b.key : x < y
}.prefix(100).map(\.key)
check(mixture.most == slow, "The quick way to find Most played gives the same answer as sorting everything")
check(plays.forgotten([Album(id: "early", songs: [track("x7")]), Album(id: "new", songs: [track("Never/1.mp3")])]).map(\.id) == ["new"], "An album played long ago is never called unplayed")

// Playlist order
var mix = Mix(name: "M")
mix.paths = ["a", "gone", "b", "c", "d"]
mix.move(["a", "b", "c", "d"], from: IndexSet([3]), to: 0)
check(mix.paths == ["d", "gone", "a", "b", "c"], "Drag a song to the top. One that's missing keeps its place")
mix.move(["d", "a", "b", "c"], from: IndexSet([0, 1]), to: 4)
check(mix.paths == ["b", "gone", "c", "d", "a"], "Drag two to the end")
mix.move(["b", "c", "d", "a"], from: IndexSet([1]), to: 2)
check(mix.paths == ["b", "gone", "c", "d", "a"], "Dropping it where it was changes nothing")

// Adding to a playlist
var picks = Mix(name: "P")
picks.toggle(["a"])
picks.toggle(["a", "b", "c"])
check(picks.paths == ["a", "b", "c"] && picks.holds(["a", "c"]) && !picks.holds(["a", "z"]) && !picks.holds([]), "Adding an album skips the songs already there")
picks.toggle(["b", "a"])
check(picks.paths == ["c"], "Tapping again takes them out")
picks.add(["c", "d", "d"])
check(picks.paths == ["c", "d"], "A song is never added twice")

// Changing a playlist while it plays
let l = (0..<8).map { track("L/\($0).mp3") }
func ids(_ songs: [Track]) -> [String] { songs.map(\.path) }
var live = Lineup(Array(l[0..<4]), start: l[1], shuffle: false)
live.list = Mix.favourites
live.follow(from: ids(Array(l[0..<4])), to: Array(l[0..<6]))
check(live.queue == Array(l[0..<6]) && live.current == l[1] && live.original == live.queue, "Songs added to the playlist are played after the rest")
live.playNext([l[7]])
live.follow(from: ids(Array(l[0..<6])), to: [l[0], l[1], l[2], l[4], l[5]])
check(live.queue == [l[0], l[1], l[7], l[2], l[4], l[5]], "Taken out, so not played. Play next stays")
live.follow(from: ids([l[0], l[1], l[2], l[4], l[5]]), to: [l[1], l[5], l[0], l[2], l[4]])
check(live.current == l[1] && live.queue == [l[1], l[7], l[5], l[0], l[2], l[4]], "A new order is followed")
live.follow(from: ids([l[1], l[5], l[0], l[2], l[4]]), to: [l[5], l[0], l[2], l[4], l[3]])
check(live.current == l[1] && live.queue.last == l[3], "Taking out the song that's on doesn't stop it")
live.remove(at: 2)
let shorter = live.queue
live.follow(from: ids([l[5], l[0], l[2], l[4], l[3]]), to: [l[5], l[0], l[2], l[4], l[3], l[6]])
check(live.queue == shorter + [l[6]], "Something removed from Up Next doesn't come back")
for _ in 0..<50 {
    var mixed = Lineup(Array(l[0..<4]), start: nil, shuffle: true)
    mixed.index = 2
    let heard = Array(mixed.queue[0...2])
    mixed.follow(from: ids(Array(l[0..<4])), to: Array(l[0..<7]))
    precondition(Array(mixed.queue[0...2]) == heard && Set(mixed.queue) == Set(l[0..<7]) && mixed.queue.count == 7 && mixed.original == Array(l[0..<7]))
}
check(true, "Shuffled: added songs land somewhere still to come, each once")
var last = Lineup([l[0]], start: nil, shuffle: false)
last.list = Mix.favourites
last.follow(from: ids([l[0]]), to: [l[0], l[1]])
check(last.queue == [l[0], l[1]], "Added during the last song")
let again = Lineup(last.saved, place: Lineup.Place(key: "K", path: l[0].path, index: 0, seconds: 0, duration: 1), songs: Dictionary(uniqueKeysWithValues: l.map { ($0.path, $0) }))
check(again?.list == Mix.favourites, "Still linked after the app is closed")
struct OldSaved: Codable { var queue: [String]; var original: [String]? }
check(try PropertyListDecoder().decode(Lineup.Saved.self, from: PropertyListEncoder().encode(OldSaved(queue: ["a"], original: nil))).list == nil, "A queue saved by an older version still opens")

// Continue listening
var halfway = Spots()
halfway.note("one", seconds: 100, duration: 7200, now: Date(timeIntervalSince1970: 1))
halfway.note("two", seconds: 200, duration: 3600, now: Date(timeIntervalSince1970: 2))
check(halfway.unfinished == ["two", "one"] && halfway.at["two"]?.duration == 3600, "Unfinished sets, latest first, with their length")
halfway.forget("two")
check(halfway.unfinished == ["one"], "Forget a place")
struct OldSpot: Codable { var seconds: Double; var date: Date }
struct OldSpots: Codable { var at: [String: OldSpot] }
let oldPlaces = try JSONDecoder().decode(Spots.self, from: JSONEncoder().encode(OldSpots(at: ["set": OldSpot(seconds: 50, date: Date())])))
check(oldPlaces.start("set") == 50 && oldPlaces.at["set"]?.duration == nil, "Places saved before still open")

// Forgotten music
struct OldPlays: Codable { var counts: [String: Int]; var recent: [String] }
var heardBefore = try JSONDecoder().decode(Plays.self, from: JSONEncoder().encode(OldPlays(counts: ["Aa/X/1.mp3": 3], recent: ["Aa/X/1.mp3"])))
check(heardBefore.counts["Aa/X/1.mp3"] == 3, "Play counts from before are kept")
let boxes = ["X", "Y", "Z"].map { n in Album(id: n, songs: [track("Aa/\(n)/1.mp3"), track("Aa/\(n)/2.mp3")]) }
check(heardBefore.forgotten(boxes).map(\.id) == ["Y", "Z"], "Albums never played come first")
heardBefore.add("Aa/Z/2.mp3", now: Date(timeIntervalSince1970: 100))
heardBefore.add("Aa/Y/1.mp3", now: Date(timeIntervalSince1970: 200))
check(heardBefore.forgotten(boxes).map(\.id) == ["X"], "Then those left the longest. One with no date counts as oldest")
heardBefore.add("Aa/X/1.mp3", now: Date(timeIntervalSince1970: 300))
check(heardBefore.forgotten(boxes).map(\.id) == ["Z"] && heardBefore.forgotten([]).isEmpty, "And it moves on once you've heard it")

// Moving songs in Up Next
var up = Lineup(Array(l[0..<6]), start: l[1], shuffle: false)
up.move(IndexSet([3]), to: 0)
check(up.queue == [l[0], l[1], l[5], l[2], l[3], l[4]] && up.current == l[1] && up.original == up.queue, "Drag a song up to play next")
up.move(IndexSet([0]), to: 4)
check(up.queue == Array(l[0..<6]), "And back to the end")
up.move(IndexSet([0, 1]), to: 3)
check(up.queue == [l[0], l[1], l[4], l[2], l[3], l[5]], "Two at once")
up.move(IndexSet([9]), to: 0)
up.move(IndexSet([0]), to: 9)
check(up.queue == [l[0], l[1], l[4], l[2], l[3], l[5]], "Places that don't exist change nothing")
var upMixed = Lineup(Array(l[0..<5]), start: nil, shuffle: true)
upMixed.move(IndexSet([3]), to: 0)
check(upMixed.original == Array(l[0..<5]) && Set(upMixed.queue) == Set(l[0..<5]), "While shuffled, the usual order is still kept")

// Track information
let code = FileFacts.code
check(code("flac") == 0x666C6163 && FileFacts.codec(code("flac")) == "FLAC (lossless)" && FileFacts.codec(code(".mp3")) == "MP3" && FileFacts.codec(code("aac ")) == "AAC", "Name the codec")
check(FileFacts.codec(code("ac-3")) == "AC-3" && FileFacts.codec(1) == "Unknown", "Even an unusual one")
check(FileFacts.depth(code("flac"), flags: 3, bits: 0) == 24 && FileFacts.depth(code("alac"), flags: 1, bits: 0) == 16 && FileFacts.depth(code("lpcm"), flags: 12, bits: 24) == 24
      && FileFacts.depth(code(".mp3"), flags: 0, bits: 0) == nil, "Bit depth, where there is one")
check(FileFacts.rate(FileFacts.average(bytes: 9_600_000, seconds: 240)) == "320 kbps" && FileFacts.average(bytes: 5, seconds: 0) == 0 && FileFacts.length(3725) == "1:02:05" && FileFacts.length(65) == "1:05", "Bitrate and length")

check([20.0, 3540, 3600, 6120, 360_000].map { FileFacts.total($0) } == ["under a minute", "59 min", "1 hr", "1 hr 42 min", "100 hr"], "Playing time of a playlist")

// Files with problems
let odd = [track("Odd/1.mp3"), track("Odd/2.mp3"), track("Odd/3.mp3")]
let oddIndex = TitleIndex(tracks: odd, cache: [odd[0].revision: AlbumTag(title: "", artist: "A"), odd[1].revision: AlbumTag(title: "Fine", artist: "A")])
check(oddIndex.untitled(in: odd) == [odd[0]] && oddIndex.unread(in: odd) == [odd[2]] && oddIndex.missingTitle == 1 && oddIndex.unreadable == 1, "The files shown match the counts")

// From the player to the library
let hits = [track("Various/Hits/1.mp3"), track("Various/Hits/2.mp3")], nevermind = [track("Nirvana/Nevermind/1.mp3")]
var credit: [String: AlbumTag] = [:]
credit[hits[0].path] = AlbumTag(title: "Hits", artist: "Oasis")
credit[hits[1].path] = AlbumTag(title: "Hits", artist: "Nirvana feat. Somebody")
credit[nevermind[0].path] = AlbumTag(title: "Nevermind", artist: "Nirvana")
let shelves = Shelf(albums: [Album(id: "h", songs: hits, title: "Hits"), Album(id: "n", songs: nevermind, title: "Nevermind")], tags: credit)
check(shelves.album(of: hits[1])?.title == "Hits" && shelves.album(of: hits[1])?.songs.count == 2, "The album name opens the whole album")
check(shelves.artist(of: hits[1])?.name == "Nirvana" && shelves.artist(of: hits[1])?.albums.count == 2, "The artist name finds everything by them, from a compilation too")
check(shelves.album(of: track("Gone/1.mp3")) == nil && shelves.artist(of: track("Gone/1.mp3")) == nil, "A song that's left the library opens nothing")
check(Stop.album(shelves.albums[0]) == Stop.album(shelves.albums[0]) && Stop.album(shelves.albums[0]) != Stop.album(shelves.albums[1]), "Pages are told apart")

// Crossfade
let one = track("A/X/1.mp3"), two = track("A/X/2.mp3"), other = track("A/Y/1.mp3")
check(!Blend.suits(one, two, shuffled: false, noGap: true) && Blend.suits(one, other, shuffled: false, noGap: true)
      && Blend.suits(one, two, shuffled: true, noGap: true) && Blend.suits(one, two, shuffled: false, noGap: false), "An album in order isn't blended")
check(!Blend.fits(240, 0) && Blend.fits(240, 12) && !Blend.fits(30, 12), "Off, on, and too short")

// A sound for each output
check(OutputSound.key(type: "BluetoothA2DPOutput", uid: "AA:BB:CC-tacl") == OutputSound.key(type: "BluetoothHFP", uid: "AA:BB:CC-tsco"), "Headphones are the same ones during a call")
check(OutputSound.key(type: "Speaker", uid: "Speaker") == "phone" && OutputSound.key(type: "BluetoothA2DPOutput", uid: "11:22-tacl") != OutputSound.key(type: "BluetoothA2DPOutput", uid: "AA:BB-tacl"), "Each output is told apart")
let kept3 = ["phone": OutputSound(sound: Sound(), night: .midnight, midnight: true)]
check(try JSONDecoder().decode([String: OutputSound].self, from: JSONEncoder().encode(kept3)) == kept3, "Sounds for each output are saved")

// Typing in the equaliser
let span = -12.0...12.0
check(["3", "+2,5", "\u{2212}4.5 dB", " 6dB ", "-0", "99", "3.27"].map { Sound.typed($0, in: span) ?? .nan } == [3, 2.5, -4.5, 6, 0, 12, 3.3], "Numbers typed in different ways")
check(Sound.typed("", in: span) == nil && Sound.typed("abc", in: span) == nil && Sound.typed("nan", in: span) == nil && Sound.typed("4", in: -12...0) == 0, "Anything else is ignored, and the preamp stays at or below 0")
check(Sound.half(3.27, in: span) == 3.5 && Sound.half(-0.1, in: span) == 0 && Sound.half(12.5, in: span) == 12 && Sound.text(-0.0) == "0.0" && Sound.text(3) == "+3.0", "Half steps")

// iPhone Duo
check(!Room(width: 402).isWide && !Room(width: 440).isWide && Room(width: 669).isWide && Room(width: 800, trailing: 71).isWide, "Side by side only when there's room")
let open = Room(width: 800, leading: 0, trailing: 71)
check(open.half(onLeft: false) == 364.5 && open.width - open.half(onLeft: false) == 435.5, "The two sides meet at the fold")
check(open.half(onLeft: true) == 435.5, "And still do when they swap")
check(Room().half(onLeft: true) == 0, "Never a negative width")
check(Spread.player.shown(hasSong: false) == .split && Spread.player.shown(hasSong: true) == .player && Spread.albums.shown(hasSong: false) == .albums, "The player only fills the screen with a song in it")

// Sample music
let fm = FileManager.default
let lab = fm.temporaryDirectory.appendingPathComponent("mizzle-checks-" + UUID().uuidString)
let pack = lab.appendingPathComponent("pack"), house = lab.appendingPathComponent("house")
try fm.createDirectory(at: pack.appendingPathComponent("A/One"), withIntermediateDirectories: true)
try fm.createDirectory(at: pack.appendingPathComponent("B/Two"), withIntermediateDirectories: true)
try fm.createDirectory(at: house, withIntermediateDirectories: true)
for name in ["A/One/1.m4a", "A/One/2.m4a", "B/Two/1.flac", "B/Two/notes.txt"] { try Data(name.utf8).write(to: pack.appendingPathComponent(name)) }
func there(_ name: String) -> Bool { fm.fileExists(atPath: house.appendingPathComponent(name).path) }
try Samples.add(from: pack, to: house)
check(there("Sample Music/A/One/2.m4a") && there("Sample Music/B/Two/1.flac") && !there("Sample Music/B/Two/notes.txt"), "Samples go in their own folder")
check(Samples.any(from: pack, in: house) && Samples.left(from: pack, in: house).count == 3, "Samples are recognised")
try Data("mine".utf8).write(to: house.appendingPathComponent("Sample Music/A/One/mine.mp3"))
try Data("changed".utf8).write(to: house.appendingPathComponent("Sample Music/A/One/2.m4a"))
try fm.createDirectory(at: house.appendingPathComponent("My Album"), withIntermediateDirectories: true)
try Data("mine".utf8).write(to: house.appendingPathComponent("My Album/1.m4a"))
try Samples.remove(from: pack, in: house)
check(!there("Sample Music/A/One/1.m4a") && !there("Sample Music/B"), "Samples can be deleted")
check(there("Sample Music/A/One/mine.mp3") && there("Sample Music/A/One/2.m4a") && there("My Album/1.m4a"), "Nobody's own music is deleted")
try fm.removeItem(at: house.appendingPathComponent("Sample Music"))
try Samples.add(from: pack, to: house)
try Samples.remove(from: pack, in: house)
check(!there("Sample Music") && there("My Album/1.m4a"), "An empty sample folder goes too")
try Samples.remove(from: pack, in: house)
check(there("My Album") && !Samples.any(from: pack, in: house), "Deleting twice is harmless")
try? fm.removeItem(at: lab)

// Queue
let q = (1...5).map { track("Q/\($0).mp3") }
var line = Lineup(q, start: q[1], shuffle: false)
line.playNext([q[4]])
check(line.queue.map(\.title) == ["1","2","5","3","4","5"] && line.current == q[1], "Play next goes straight after this song")
line.append([q[0]])
line.remove(at: 0); line.remove(at: 1); line.remove(at: 99)
check(line.queue.count == 7, "Songs already played stay")
line.remove(at: 2)
check(line.queue.map(\.title) == ["1","2","3","4","5","1"] && line.original == line.queue, "Remove a coming song")
let before = line.queue
line.toggleShuffle()
check(line.current == q[1] && line.index == 0 && line.queue.count == 6 && line.shuffled, "Shuffle keeps the song and every copy")
line.playNext([q[3]])
check(line.queue[1] == q[3], "Play next while shuffled")
line.remove(at: 1)
line.toggleShuffle()
check(line.queue.count == before.count && line.current == q[1] && !line.shuffled, "Shuffle off keeps your place")
let lookup = Dictionary(uniqueKeysWithValues: q.map { ($0.path, $0) })
line = Lineup(q, start: q[3], shuffle: false)
let kept = try PropertyListDecoder().decode(Lineup.Saved.self, from: PropertyListEncoder().encode(line.saved))
var spot = Lineup.Place(key: "k", path: q[3].path, index: 3, seconds: 9, duration: 10)
check(Lineup(kept, place: spot, songs: lookup)?.current == q[3], "Pick up at the same song")
var fewer = lookup; fewer[q[0].path] = nil
let back = Lineup(kept, place: spot, songs: fewer)
check(back?.current == q[3] && back?.queue.count == 4 && back?.index == 2, "Pick up when an earlier song has gone")
fewer[q[3].path] = nil
check(Lineup(kept, place: spot, songs: fewer) == nil, "Start fresh when the song itself has gone")
spot.index = 0
check(Lineup(kept, place: spot, songs: lookup)?.index == 3, "Find the song when the saved position is out of step")
var dropping = Lineup(q, start: q[2], shuffle: false)
dropping.drop { $0 == q[0] || $0 == q[3] }
check(dropping.current == q[2] && dropping.index == 1 && dropping.queue == [q[1], q[2], q[4]] && dropping.original == dropping.queue, "Removing a folder leaves the song playing")
dropping.drop { $0 == q[2] }
check(dropping.queue.count == 3, "The song playing isn't pulled out from under itself")
line = Lineup(q, start: nil, shuffle: true)
spot = Lineup.Place(key: "k", path: line.queue[2].path, index: 2, seconds: 0, duration: 0)
let backShuffled = Lineup(line.saved, place: spot, songs: lookup)
check(backShuffled?.queue == line.queue && backShuffled?.original == q && backShuffled?.shuffled == true, "Pick up a shuffled queue")

// Headroom
for option in EQPreset.allCases {
    let s = Sound().applying(option), slider = max(0, option.gains.max() ?? 0)
    print("      \(option.rawValue): highest slider \(slider), real peak \(s.peak)")
    check(s.peak >= slider - 0.5 && s.peak <= slider * 2.5 + 0.5, "Room for \(option.rawValue)")
}
var cut = Sound(); cut.gains[3] = -12; cut.gains[0] = -6; cut.gains[23] = -6
check(cut.peak == 0 && Sound().peak == 0, "Cuts need no headroom")
var shelfTest = Sound(); shelfTest.gains[0] = 6
check(abs(shelfTest.peak - 6) <= 0.5, "Bass shelf measured correctly")
shelfTest = Sound(); shelfTest.gains[23] = 6
check(abs(shelfTest.peak - 6) <= 0.5, "Treble shelf measured correctly")

// Fades
final class Log: @unchecked Sendable {
    private let lock = NSLock(); private var all: [Fader.Levels] = []
    func add(_ l: Fader.Levels) { lock.lock(); all.append(l); lock.unlock() }
    func take() -> [Fader.Levels] { lock.lock(); defer { all = []; lock.unlock() }; return all }
}
let levels = Log()
let fader = Fader { levels.add($0) }
func jump(_ list: [Float]) -> Float { zip(list, list.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }
fader.tone([Float](repeating: 0, count: 24), preamp: 0, atOnce: true)
fader.rise(over: 0.06)
Thread.sleep(forTimeInterval: 0.3)
var steps = levels.take()
check(steps.last?.level == 1 && jump(steps.map(\.level)) < 0.1, "Fade in without a jump")
var loud = [Float](repeating: 0, count: 24); loud[0] = 12; loud[5] = -12
fader.tone(loud, preamp: -12, atOnce: false)
Thread.sleep(forTimeInterval: 0.9)
steps = levels.take()
check(steps.last?.gains == loud && steps.last?.preamp == -12 && jump(steps.map { $0.gains[0] }) < 0.25 && jump(steps.map(\.preamp)) < 0.25, "Equaliser slides to a new preset")
let hushed = DispatchSemaphore(value: 0)
fader.hush { hushed.signal() }
check(hushed.wait(timeout: .now() + 1) == .success, "Fade out finishes")
steps = levels.take()
check(steps.last?.level == 0 && jump(steps.map(\.level)) < 0.1, "Fade out without a jump")
fader.hush { hushed.signal() }
check(hushed.wait(timeout: .now() + 1) == .success, "Fading out twice still answers")
fader.rise(over: 0.01)
Thread.sleep(forTimeInterval: 0.1)
fader.hush { hushed.signal() }
fader.rise(over: 0.01)
check(hushed.wait(timeout: .now() + 1) == .success, "Interrupted fade still answers")
Thread.sleep(forTimeInterval: 0.2)
_ = levels.take()
Thread.sleep(forTimeInterval: 0.1)
check(levels.take().isEmpty, "Rests when nothing is changing")

// Cover colours
func dots(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] { (0..<400).flatMap { _ in [r, g, b, 255] } }
for (name, rgb) in [("navy",(10,10,90)),("red",(200,0,0)),("green",(60,120,40)),("brown",(80,50,20)),("purple",(60,0,90))] as [(String,(UInt8,UInt8,UInt8))] {
    let c = CoverTint.pick(dots(rgb.0, rgb.1, rgb.2))
    check(CoverTint.luminance(c) >= 0.2 && [c.r,c.g,c.b].allSatisfy { (0...1).contains($0) }, "Readable colour from a \(name) cover")
}
check(CoverTint.pick(dots(0,0,0)).r > 0.8 && CoverTint.pick([]).r > 0.8, "Soft white for a black cover")
let mostlyGreen = dots(60,140,50) + Array(dots(200,30,30).prefix(160))
let leaf = CoverTint.pick(mostlyGreen)
check(leaf.g > leaf.r && leaf.g > leaf.b, "The main colour wins")

let many = (0..<60000).map { track("Artist/Album \($0 / 15)/\($0).m4a") }
let encoded = try PropertyListEncoder().encode(many)
let decoded = try PropertyListDecoder().decode([Track].self,from:encoded)
let big = Catalogue(sorted:decoded)
check(big.byPath.count == 60000 && big.size == 7680000 && big.albums.count == 4000,"Round-trip 60,000 synthetic catalogue rows")
let clockStart = Date()
let bigShelf = Shelf(albums: big.albums, tags: nil)
print("      60,000 songs arranged in \(String(format: "%.1f", Date().timeIntervalSince(clockStart))) s")
check(bigShelf.albums.count == 4000, "Arrange a big library")
check(big.matching("59999.m4a").count == 1, "Find final track")
print("All core checks passed.")
