// Checks for Mizzle Remote: pairing, the private connection, and what the buttons do.
import Foundation

var failed = 0
func check(_ ok: Bool, _ name: String) { print((ok ? "PASS  " : "FAIL  ") + name); if !ok { failed += 1 } }
func fails(_ issue: RemoteIssue? = nil, _ name: String, _ work: () throws -> Void) {
    do { try work(); check(false, name) } catch { check(issue == nil || error as? RemoteIssue == issue, name) }
}
func pairUp() throws -> (phone: RemotePair, mac: RemotePair, codes: [String]) {
    var phone = PhonePairing(name: "iPhone")
    let mac = try MacPairing(first: phone.first, name: "Study Mac")
    let half = try phone.answered(mac.reply)
    let done = try mac.shown(half)
    return (try phone.accepted(done.yes), done.pair, [phone.code, done.code])
}
func openUp(_ phone: RemotePair, _ macs: [RemotePair]) throws -> (phone: RemoteSession, mac: RemoteSession) {
    let opening = PhoneOpening(phone)
    let mac = try MacOpening(first: opening.first, pairs: macs)
    let (proof, session) = try opening.answered(mac.reply)
    return (session, try mac.proved(proof))
}

// Pairing
let a = try pairUp(), b = try pairUp()
check(a.codes[0] == a.codes[1] && a.codes[0].count == 7, "Both show the same number (\(a.codes[0]))")
check(a.phone.secret == a.mac.secret && a.phone.id == a.mac.id && a.phone.secret.count == 32, "Both keep the same secret")
check(a.phone.name == "Study Mac" && a.mac.name == "iPhone", "Each knows the other's name")
check(a.phone.secret != b.phone.secret && a.phone.id != b.phone.id, "Every pairing is different")
check((0..<300).allSatisfy { _ in (try? pairUp()).map { $0.codes[0] == $0.codes[1] && $0.codes[0].filter(\.isNumber).count == 6 } ?? false }, "300 pairings all match")

// Something in between, pairing with each side separately
var same = 0
for _ in 0..<200 {
    var phone = PhonePairing(name: "iPhone")
    let falseMac = try MacPairing(first: phone.first, name: "Study Mac")
    var falsePhone = PhonePairing(name: "iPhone")
    let mac = try MacPairing(first: falsePhone.first, name: "Study Mac")
    _ = try falseMac.shown(try phone.answered(falseMac.reply))
    let done = try mac.shown(try falsePhone.answered(mac.reply))
    if phone.code == done.code { same += 1 }
    if (try? phone.accepted(done.yes)) != nil { same += 1 }
}
check(same == 0, "Something in between gives two different numbers")
do {
    let phone = PhonePairing(name: "iPhone")
    let mac = try MacPairing(first: phone.first, name: "Mac")
    var other = PhonePairing(name: "iPhone")
    let half = try other.answered(mac.reply)
    fails(.garbled, "The iPhone can't change its half after promising it") { _ = try mac.shown(half) }
}
do {
    var phone = PhonePairing(name: "iPhone")
    let mac = try MacPairing(first: phone.first, name: "Mac")
    _ = try mac.shown(try phone.answered(mac.reply))
    fails(.refused, "Don't Allow reaches the iPhone") { _ = try phone.accepted(RemoteHello.no(.refused)) }
    fails(.garbled, "A made-up yes is refused") { _ = try phone.accepted(Data(repeating: 7, count: 19)) }
    fails(.closed, "A Mac that isn't pairing says so") { var p = PhonePairing(name: ""); _ = try p.answered(RemoteHello.no(.closed)) }
}
let zero = RemoteHello(kind: "half", key: Data(repeating: 0, count: 32), nonce: Remote.random()).data
fails(.garbled, "An empty key is refused") { var p = PhonePairing(name: "x"); _ = try p.answered(zero) }
check(Remote.text("Bob\u{7}'s\nMac", or: "Mac") == "Bob'sMac" && Remote.text("  ", or: "Mac") == "Mac" && Remote.text(String(repeating: "a", count: 999), or: "").count == 60, "Names are tidied")

// Connecting
var line = try openUp(a.phone, [b.mac, a.mac])
let hello = RemoteNote.order(RemoteOrder(1, .play)).data
let sealed = try line.phone.close(hello)
check(try line.mac.open(sealed) == hello, "The Mac reads what the iPhone sent")
check(try line.phone.open(try line.mac.close(hello)) == hello, "The iPhone reads what the Mac sent")
check(sealed.range(of: Data("play".utf8)) == nil, "The words can't be read on the way")
fails(.garbled, "A message sent twice is refused") { _ = try line.mac.open(sealed) }
line = try openUp(a.phone, [a.mac])
var bent = try line.phone.close(hello); bent[3] ^= 1
fails(.garbled, "A changed message is refused") { _ = try line.mac.open(bent) }
line = try openUp(a.phone, [a.mac])
_ = try line.phone.close(hello)
fails(.garbled, "A missing message is noticed") { _ = try line.mac.open(try line.phone.close(hello)) }
line = try openUp(a.phone, [a.mac])
fails(.garbled, "A message can't be sent back to where it came from") { _ = try line.phone.open(try line.phone.close(hello)) }
fails(.stranger, "A removed iPhone is refused") { _ = try openUp(a.phone, [b.mac]) }
fails(.stranger, "Knowing the name of a pairing isn't enough for a false iPhone") {
    let wrong = RemotePair(id: a.mac.id, name: "iPhone", secret: Remote.random())
    let opening = PhoneOpening(wrong)
    let mac = try MacOpening(first: opening.first, pairs: [a.mac])
    _ = try opening.answered(mac.reply)
}
do {
    let opening = PhoneOpening(a.phone)
    let mac = try MacOpening(first: opening.first, pairs: [a.mac])
    fails(.stranger, "The Mac won't open without the iPhone's proof") { _ = try mac.proved(RemoteHello(kind: "proof", proof: Remote.random()).data) }
    let old = try opening.answered(mac.reply).proof
    let again = try MacOpening(first: opening.first, pairs: [a.mac])
    fails(.stranger, "An old connection can't be played back") { _ = try again.proved(old) }
}
let kept = try JSONDecoder().decode([RemotePair].self, from: JSONEncoder().encode([a.mac]))
check(kept == [a.mac], "A pairing survives being saved")

// Messages arriving in pieces
var frames = RemoteFrames()
let three = RemoteFrames.wrap(Data("one".utf8)) + RemoteFrames.wrap(Data()) + RemoteFrames.wrap(Data(repeating: 9, count: 4000))
var got: [Data] = []
for byte in three { frames.add(Data([byte])); while let next = try frames.next() { got.append(next) } }
check(got.map(\.count) == [3, 0, 4000], "Messages in single bytes are put back together")
frames.add(three)
got = []; while let next = try frames.next() { got.append(next) }
check(got.count == 3, "Several messages at once are separated")
fails(.tooLong, "A stranger can't send something huge") { var f = RemoteFrames(); f.add(Remote.size(5000)); _ = try f.next() }
var generator = SystemRandomNumberGenerator()
var survived = true
for _ in 0..<20000 {
    let junk = Data((0..<Int.random(in: 0...80, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
    if (try? RemoteHello.read(junk)) != nil || (try? MacPairing(first: junk, name: "")) != nil || (try? MacOpening(first: junk, pairs: [a.mac])) != nil { survived = false }
    _ = try? RemoteNote.read(junk)
}
check(survived, "20,000 pieces of junk are all turned away")

// What is said
let song = RemoteState(ack: 4, song: 2, title: "Ólafur ^ 少年", artist: "A", album: "B", format: "FLAC", playing: true, position: 10, duration: 200, rate: 1, volume: 0.5, shuffle: true, repeats: false)
for note in [RemoteNote.state(song), .cover(song: 70000, jpeg: Data(repeating: 3, count: 200_000)), .order(RemoteOrder(9, .seek, 12.5)), .still] {
    check(try RemoteNote.read(note.data) == note, "Reads back \(String(describing: note).prefix(9))")
}
check(try RemoteNote.read(Data("zSomething new".utf8)) == nil, "Something newer is passed over")
check(try JSONDecoder().decode(RemoteOrder.self, from: Data(#"{"n":3,"what":"dance"}"#.utf8)).kind == nil, "An order it doesn't know does nothing")
check(RemoteOrder(1, .seek, .infinity).number == nil && RemoteOrder(1, .seek, 4).number == 4, "Only real numbers are used")
check(song.position(after: 5) == 15 && song.position(after: 999) == 200 && song.position(after: -3) == 10, "The clock runs on, and stops at the end")
var later = song; later.position = 15.2
check(!later.isNews(since: song, sent: 5) && later.isNews(since: song, sent: 1), "Time passing isn't news, but moving the bar is")
later = song; later.playing = false
check(later.isNews(since: song, sent: 0), "Pausing is news")

// Finding songs
let shelf = ["/V/M/A/One/CD 1/01.flac", "/V/M/B/Two/CD 1/01.flac", "/V/M/C/Loose.mp3", "/V/M/Top.mp3", "/V/M/Beyonce\u{301}/B\u{2019}Day/1.m4a", "/V/N/B/Two/CD 1/01.flac", "/V/Q/Odd/CD 9/01.flac"]
let finder = RemoteFinder(shelf)
func find(_ path: String, _ folder: String = "M", _ bytes: Int64 = 0) -> String? { finder.find(RemoteSong(path: path, folder: folder, bytes: bytes)) { Int64($0 + 100) }.map { shelf[$0] } }
check(find("A/One/CD 1/01.flac") == shelf[0] && find("B/Two/CD 1/01.flac") == shelf[1], "Tells two discs with the same name apart")
check(find("B/Two/CD 1/01.flac", "N") == shelf[5], "Tells two copies apart by their music folder")
check(find("Z/Three/CD 1/01.flac") == nil, "Doesn't settle for something similar")
check(find("Z/Three/CD 9/01.flac", "M", 106) == shelf[6] && find("Z/Three/CD 9/01.flac", "M", 7) == nil, "A moved folder is found by size, or not at all")
check(find("CD 1/01.flac", "Two", 105) == shelf[5], "Two the same: the size decides")
check(find("Top.mp3", "M", 103) == shelf[3] && find("Top.mp3") == nil, "A loose song needs its size too")
check(find("Beyonc\u{e9}/B\u{2019}Day/1.m4a") == shelf[4], "Accents written another way still match")
check(find("") == nil && find("x") == nil && find("///") == nil, "Empty names find nothing")
let choice = RemoteChoice(3, .next, [RemoteSong(path: "a/b.mp3", folder: "M", bytes: 5)], at: 12)
check(try RemoteNote.read(RemoteNote.choice(choice).data) == .choice(choice) && RemoteNote.read(RemoteNote.message("Hi ^").data) == .message("Hi ^"), "Choices and messages read back")
check(RemoteNote.choice(RemoteChoice(1, .now, Array(repeating: RemoteSong(path: String(repeating: "x", count: 1000), folder: "M", bytes: 1), count: 500))).data.count < Remote.limit, "The biggest choice fits")

// The list
let songs = [RemoteShelf.Song(path: "/V/M/A/1.flac", artist: "X", album: "One", number: 1, seconds: 9, modified: 5, bytes: 7), .init(path: "/V/M/A/2.flac", title: "Two", artist: "X", album: "One"), .init(path: "/V/M/3.mp3", artist: "", album: "")]
let shelfList = RemoteShelf(songs, stamp: "s")
check(shelfList.base == "/V/M" && shelfList.isSound && (0..<3).map(shelfList.inside) == ["A/1.flac", "A/2.flac", "3.mp3"] && shelfList.artists == ["X", ""], "A list keeps every place, and each name once")
check(try JSONDecoder().decode(RemoteShelf.self, from: JSONEncoder().encode(shelfList)) == shelfList, "And reads back")
let apart = RemoteShelf([.init(path: "/A/1.mp3"), .init(path: "/B/2.mp3")], stamp: ""), one = RemoteShelf([.init(path: "/A/B/1.mp3")], stamp: ""), top = RemoteShelf([.init(path: "/1.mp3")], stamp: "")
check(apart.base == "/" && apart.inside(1) == "B/2.mp3" && one.base == "/A/B" && one.inside(0) == "1.mp3" && top.base == "/" && top.inside(0) == "1.mp3" && RemoteShelf([], stamp: "").isSound, "Two drives, one folder, and no folder")
check(RemoteShelf([.init(path: "/a/b.mp3", title: "T")], stamp: "").title == ["T"], "Titles come too")
let withKinds = RemoteShelf([.init(path: "/a/b.mp3", genre: "Folk"), .init(path: "/a/c.mp3")], stamp: "")
check(withKinds.genres == ["Folk", ""] && withKinds.genre == [0, 1] && withKinds.isSound, "Genres come too")
var before = withKinds; before.genres = nil; before.genre = nil; check(try JSONDecoder().decode(RemoteShelf.self, from: JSONEncoder().encode(before)).isSound, "And an older Mac's list still works")
let twoDiscs = [RemoteShelf.Song(path: "/a/1.mp3", number: 1, disc: 1), .init(path: "/a/2.mp3", number: 1, disc: 2)]
check(try RemoteShelf(twoDiscs, stamp: "").disc == [1, 2] && JSONDecoder().decode(RemoteShelf.self, from: JSONEncoder().encode(RemoteShelf(twoDiscs, stamp: ""))).disc == [1, 2], "Disc numbers come too")
var noDiscs = RemoteShelf(twoDiscs, stamp: ""); noDiscs.disc = nil; check(try JSONDecoder().decode(RemoteShelf.self, from: JSONEncoder().encode(noDiscs)).isSound, "And a Mac that doesn't send them still works")
noDiscs.disc = [1]; check(!noDiscs.isSound, "Too few are noticed")
var turned = twoDiscs; turned[1].disc = 1; check(RemoteShelf.stamp(turned) != RemoteShelf.stamp(twoDiscs), "The stamp changes with a disc")
var torn = shelfList; torn.album[1] = 99; check(!torn.isSound, "A damaged list is noticed")
var moved = songs; moved[1].album = "Two"; check(RemoteShelf.stamp(songs) != RemoteShelf.stamp(moved) && RemoteShelf.stamp(songs) == RemoteShelf.stamp(songs), "The stamp changes with a tag")
let long = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0) }), cut = RemotePiece.cut(long, for: 8)
check(cut.count == 3 && cut.reduce(Data()) { $0 + $1.data } == long && RemotePiece.cut(Data(), for: 1).first?.count == 0, "Pieces go back together")
for note in [RemoteNote.piece(cut[2]), .ask(RemoteAsk(4, .cover, "/a")), .sorry(3, "No")] { check(try RemoteNote.read(note.data) == note, "Reads back \(String(describing: note).prefix(6))") }
check(RemoteFinder(["/V/a/b.mp3"]).find(RemoteSong(path: "/V/a/b.mp3", folder: RemoteSong.onMac, bytes: 0)) { _ in nil } == 0, "The Mac's own place is exact")

// The buttons
let t0 = Date(timeIntervalSince1970: 1_000_000)
var now = RemoteNow()
check(!now.heard, "Nothing known to begin with")
var state = song; state.ack = 0
now.take(state, t0)
check(now.position(t0 + 3) == 13, "The bar moves along by itself")
let pause = now.order(.pause, nil, t0 + 3)
check(pause.n == 1 && !now.state.playing && now.position(t0 + 9) == 13, "Pause answers at once")
check(!now.take(state, t0 + 3.1) && !now.state.playing, "What the Mac said before that doesn't undo it")
state.ack = 1; state.playing = false; state.position = 13.05
check(now.take(state, t0 + 3.2) && now.position(t0 + 20) == 13.05, "Then the Mac's own answer is used")
let seek = now.order(.seek, 100, t0 + 30), loud = now.order(.volume, 0.8, t0 + 31)
check(seek.n == 2 && loud.n == 3 && now.position(t0 + 40) == 100 && now.state.volume == 0.8, "Moving the bar and the volume together")
let picked = now.choose(.now, [], at: nil)
check(picked.n == 4 && now.state.title == song.title, "Choosing music waits for the Mac")
state.ack = 3
check(!now.take(state, t0 + 32), "Waits for the last thing asked")

let songForHandoff = RemoteSong(path: "DJ/Live/Set.m4a", folder: "Music", bytes: 123456)
var continueRequest = RemoteAsk(42, .continueHere, nil)
continueRequest.recording = songForHandoff
continueRequest.seconds = 9123.5625
continueRequest.duration = 28000
var bounded = RemoteChoice(1, .now, [songForHandoff])
bounded.timed = true
for note in [RemoteNote.ask(continueRequest), .ask(RemoteAsk(43, .currentPoint, nil)),
             .ask(RemoteAsk(44, .claimPoint, "track-token")), .choice(bounded)] {
    check(try RemoteNote.read(note.data) == note, "Round-trip a transfer or timed request")
}
let legacy = try JSONDecoder().decode(RemoteAsk.self, from: Data(#"{"n":123,"what":"list"}"#.utf8))
check(legacy.kind == .list && legacy.recording == nil, "Existing remote request still works")

print(failed == 0 ? "All remote checks passed." : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
