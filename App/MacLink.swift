import SwiftUI
import Network

/// A Mac this iPhone has been paired with. `place` is how to find it on the network.
struct SavedMac: Codable, Equatable {
    var place: String
    var pair: RemotePair
    var name: String { pair.name }
}

/// Mizzle on the Mac, controlled from here.
@MainActor
final class MacLink: ObservableObject {
    enum Phase: Equatable { case off, looking, connecting, ready, stranger, blocked, old }
    enum Pairing: Equatable { case off, looking, connecting(String), number(String), done(String), failed(String) }
    struct Found: Identifiable, Equatable {
        let id: String
        let name: String
        let end: NWEndpoint
    }

    @Published private(set) var mac: SavedMac?
    @Published private(set) var phase = Phase.off
    @Published private(set) var pairing = Pairing.off
    @Published private(set) var found: [Found] = []
    @Published private(set) var now = RemoteNow()
    @Published private(set) var cover: UIImage?
    /// Where the volume slider is while a finger is on it.
    @Published private(set) var sliding: Double?
    /// Something to tell the person. `wanted` is there when the music could be played on this iPhone instead.
    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let text: String
        var wanted: (@MainActor () -> Void)?
    }
    @Published var notice: Notice?
    /// The player shows the Mac instead of this iPhone.
    @Published var onMac = false {
        didSet {
            guard onMac != oldValue else { return }
            // Each list remembers where it was last played.
            UserDefaults.standard.set(onMac, forKey: wantsShelf ? "onMacShelf" : "onMac")
            follow()
        }
    }
    /// Albums are being copied to this iPhone, so the Mac is wanted whichever list is showing.
    var copying = false { didSet { if copying != oldValue { follow() } } }
    let clock = PlayClock()

    /// The library shown on this iPhone is the Mac's.
    @Published private(set) var wantsShelf = false
    /// How much of the Mac's list has arrived, from 0 to 1. nil when none is on its way.
    @Published private(set) var shelfProgress: Double?
    /// Covers saved so far, while all of them are being fetched.
    @Published private(set) var coversDone: (done: Int, of: Int)?
    /// Given the Mac's list when a new one arrives. `haveStamp` is the one already here.
    var shelfCame: (Data) -> Void = { _ in }
    var haveStamp: () -> String? = { nil }
    /// Called each time the Mac is there and ready.
    var arrived: () -> Void = {}

    private struct Waiting {
        var parts = Data()
        var next = 0
        var progress: ((Double) -> Void)?
        let done: CheckedContinuation<Data?, Error>
    }
    private var waiting: [Int: Waiting] = [:]
    private var asked = 0
    private var coverWork: Task<Void, Never>?
    private static weak var current: MacLink?

    private var awake = false
    private var browser: NWBrowser?
    private var line: RemoteLine?
    private var ticker: Timer?
    private var tried = Date.distantPast
    /// Where the Mac was last time. With the screen off, iOS is slow to find things by name.
    private var lastPlace: NWEndpoint?
    private var turn = 0
    private var told = Date.distantPast
    private var coverSong = 0
    private var lastVolume = Date.distantPast
    private var volumeTask: Task<Void, Never>?

    var state: RemoteState { now.state }
    var volume: Double { sliding ?? now.state.volume }
    var ready: Bool { phase == .ready && now.heard }

    init() {
        mac = Keyring.load()
        wantsShelf = mac != nil && UserDefaults.standard.bool(forKey: "showsMac")
        onMac = mac != nil && UserDefaults.standard.bool(forKey: wantsShelf ? "onMacShelf" : "onMac")
    }

    // MARK: Coming and going

    /// iOS cuts connections when Mizzle isn't on screen, so it hangs up first and calls back later.
    func wake(_ on: Bool) {
        guard on != awake else { return }
        note(on ? "Mizzle opened" : "Mizzle left the screen, so it hung up")
        awake = on
        if on { Self.current = self }
        if !on, pairing != .off { stopPairing() }
        follow()
    }
    private func follow() {
        guard pairing == .off else { return }
        if awake && (onMac || wantsShelf || copying || transferring) && mac != nil { if phase == .off { look() } } else { rest() }
    }
    private func rest() {
        hangUp()
        browser?.cancel()
        browser = nil
        found = []
        ticker?.invalidate()
        ticker = nil
        phase = .off
    }
    private func hangUp() {
        line?.close()
        line = nil
        volumeTask?.cancel()
        volumeTask = nil
        let left = waiting
        waiting = [:]
        for one in left.values { one.done.resume(throwing: RemoteIssue.closed) }
        shelfProgress = nil
        sliding = nil
        now = RemoteNow()
        coverSong = 0
        cover = nil
        clock.seconds = 0
    }
    private func look() {
        phase = .looking
        tried = .distantPast
        browse()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }
    private func browse() {
        browser?.cancel()
        let next = NWBrowser(for: .bonjourWithTXTRecord(type: Remote.service, domain: nil), using: NWParameters())
        next.browseResultsChangedHandler = { [weak self, weak next] results, _ in
            MainActor.assumeIsolated {
                guard let self, let next, self.browser === next else { return }
                self.found = results.compactMap { result in
                    guard case .service(let name, _, _, _) = result.endpoint,
                          case .bonjour(let text) = result.metadata, let id = text["id"] else { return nil }
                    return Found(id: id, name: Remote.text(name, or: "Mac"), end: result.endpoint)
                }.sorted { $0.name < $1.name }
                self.tick()
            }
        }
        next.stateUpdateHandler = { [weak self, weak next] state in
            MainActor.assumeIsolated {
                guard let self, let next, self.browser === next else { return }
                switch state {
                case .waiting(let error):
                    // iOS says no here until Local Network is switched on for Mizzle.
                    if case .dns(let code) = error, code == -65570 { self.refused() }
                case .ready: if self.phase == .blocked { self.phase = .looking }
                case .failed: self.browser = nil
                default: break
                }
            }
        }
        browser = next
        next.start(queue: .main)
    }
    private func refused() {
        if pairing == .looking { pairing = .failed(Self.permission) } else if pairing == .off { phase = .blocked }
    }
    static let permission = "Mizzle isn’t allowed to look for your Mac. In your iPhone’s Settings, open Apps, Mizzle Audio, and turn on Local Network."

    private func tick(_ time: Date = Date()) {
        if pairing != .off {
            if browser == nil { browse() }
            if case .connecting = pairing, time.timeIntervalSince(tried) > 10 {
                hangUp()
                pairing = .failed("The Mac didn’t answer. Check it’s awake, with Mizzle open, then try again.")
            }
            return
        }
        guard let mac, phase != .off else { return }
        if browser == nil && phase != .ready { browse() }
        if phase == .ready {
            let place = now.position(time)
            if abs(clock.seconds - place) > 0.05 { clock.seconds = place }
            if let line {
                if time.timeIntervalSince(told) > 4 { told = time; line.tell(.still) }
                if time.timeIntervalSince(line.lastHeard) > 20 { note("Heard nothing from the Mac for 20 seconds"); lost() }
            }
        } else if phase == .looking, time.timeIntervalSince(tried) > 2 {
            // By name, and where it was last time, in turn.
            let named = found.first { $0.id == mac.place }?.end
            turn += 1
            guard let end = turn % 2 == 0 ? lastPlace ?? named : named ?? lastPlace else { return }
            tried = time
            connect(end, mac.pair)
        } else if phase == .connecting, time.timeIntervalSince(tried) > 6 { note("The Mac didn’t answer"); lost() }
    }
    private func lost() {
        hangUp()
        // A fresh search. The old one can go quiet while the iPhone is locked.
        browser?.cancel()
        browser = nil
        tried = Date()
        phase = .looking
    }
    private func connect(_ end: NWEndpoint, _ pair: RemotePair) {
        phase = .connecting
        let next = RemoteLine(NWConnection(to: end, using: RemoteLine.settings))
        let opening = PhoneOpening(pair)
        line = next
        next.ready = { [weak next] in next?.say(opening.first) }
        next.hello = { [weak self, weak next] message in
            try MainActor.assumeIsolated {
                guard let self, let next, self.line === next else { return }
                let (proof, session) = try opening.answered(message)
                next.say(proof)
                next.session = session
                self.told = Date()
                self.phase = .ready
                self.lastPlace = next.far ?? self.lastPlace
                self.note("Connected")
                self.arrived()
                if self.wantsShelf { self.getShelf() }
            }
        }
        next.note = { [weak self, weak next] note in
            MainActor.assumeIsolated {
                guard let self, let next, self.line === next else { return }
                self.hear(note)
            }
        }
        next.ended = { [weak self, weak next] error in
            MainActor.assumeIsolated {
                guard let self, let next, self.line === next else { return }
                if self.phase == .ready { self.note("The connection ended: " + (error.map { "\($0)" } ?? "closed by the Mac")) }
                self.lost()
                if error as? RemoteIssue == .stranger { self.phase = .stranger }
                if error as? RemoteIssue == .version { self.phase = .old }
            }
        }
        next.start()
    }
    /// After the Mac has said it doesn't know this iPhone.
    func tryAgain() { if phase == .stranger || phase == .old { lost(); tried = .distantPast } }

    // MARK: What has happened, for finding out why

    struct Event: Identifiable { let id = UUID(); let date = Date(); let text: String }
    @Published private(set) var events: [Event] = []
    func note(_ text: String) {
        events.append(Event(text: text + (UIApplication.shared.applicationState == .background ? " · in the background" : "")))
        if events.count > 60 { events.removeFirst(events.count - 60) }
    }

    private func hear(_ note: RemoteNote) {
        switch note {
        case .state(let state):
            guard now.take(state, Date()) else { return }
            if state.song != coverSong { cover = nil; coverSong = state.song }
            let place = now.position(Date())
            clock.seconds = place
        case .cover(let song, let jpeg):
            guard song == coverSong || song > coverSong else { return }
            coverSong = song
            cover = UIImage(data: jpeg)
        case .piece(let piece):
            guard var one = waiting[piece.n] else { return }
            guard piece.count > 0, piece.index == one.next, piece.index < piece.count else {
                waiting[piece.n] = nil
                if piece.count == 0 { one.done.resume(returning: nil) } else { one.done.resume(throwing: RemoteIssue.garbled) }
                return
            }
            one.parts.append(piece.data)
            one.next += 1
            one.progress?(Double(one.next) / Double(piece.count))
            if one.next == piece.count { waiting[piece.n] = nil; one.done.resume(returning: one.parts) } else { waiting[piece.n] = one }
        case .sorry(let n, let text): waiting.removeValue(forKey: n)?.done.resume(throwing: Refusal(text: text))
        case .message(let text): notice = Notice(title: mac?.name ?? "Mac", text: text)
        default: break
        }
    }

    // MARK: The Mac's library

    struct Refusal: LocalizedError { let text: String; var errorDescription: String? { text } }

    /// nil means there's nothing to send: no cover, or no change to the list.
    private func ask(_ what: RemoteAsk.What, _ detail: String?, progress: ((Double) -> Void)? = nil,
                     more: (inout RemoteAsk) -> Void = { _ in }) async throws -> Data? {
        guard phase == .ready, let line else { throw RemoteIssue.closed }
        asked += 1
        let n = asked
        var wanted = RemoteAsk(n, what, detail)
        more(&wanted)
        return try await withCheckedThrowingContinuation { done in
            waiting[n] = Waiting(progress: progress, done: done)
            line.tell(.ask(wanted))
            // One that never comes mustn't hold up the rest.
            Task { @MainActor [weak self] in
                var seen = -1
                while let one = self?.waiting[n] {
                    if one.next == seen { self?.waiting.removeValue(forKey: n)?.done.resume(throwing: RemoteIssue.closed); return }
                    seen = one.next
                    try? await Task.sleep(nanoseconds: what == .list ? 60_000_000_000 : 20_000_000_000)
                }
            }
        }
    }
    static func cover(_ path: String, large: Bool = false) async throws -> Data {
        guard let current else { throw RemoteIssue.closed }
        return try await current.ask(.cover, path) { $0.large = large ? true : nil } ?? Data()
    }
    /// Part of a song's file.
    static func song(_ path: String, bytes: Int64, from: Int64, count: Int) async throws -> Data {
        guard let current else { throw RemoteIssue.closed }
        // Music needs the Mac, whatever else has been put away.
        if !current.awake { current.wake(true) }
        do {
            return try await current.ask(.song, path) { $0.from = from; $0.count = count; $0.bytes = bytes } ?? Data()
        } catch let refusal as Refusal {
            // The file isn't what the list says any more, so a new list is due.
            current.getShelf()
            throw MacSongIssue.refused(refusal.text)
        }
    }
    /// Shows the Mac's library here, and gets its list. Asks only for what has changed when there's one already.
    func getShelf() {
        guard mac != nil else { return }
        if !wantsShelf {
            wantsShelf = true
            onMac = (UserDefaults.standard.object(forKey: "onMacShelf") as? Bool) ?? onMac
            follow()
        }
        guard phase == .ready, shelfProgress == nil else { return }
        shelfProgress = 0
        let mine = line
        Task {
            do {
                let new = try await ask(.list, haveStamp(), progress: { [weak self] part in self?.shelfProgress = part })
                if let new, wantsShelf { shelfCame(new) }
                if line === mine { shelfProgress = nil }
            } catch {
                if line === mine { shelfProgress = nil }
                if let refusal = error as? Refusal { notice = Notice(title: mac?.name ?? "Mac", text: refusal.text) }
            }
        }
    }
    /// Back to this iPhone's list, with the player set to whichever it was before.
    func leaveShelf() {
        if wantsShelf {
            wantsShelf = false
            onMac = mac != nil && UserDefaults.standard.bool(forKey: "onMac")
            follow()
        }
        stopCovers()
    }
    /// Fetches every cover that isn't saved yet, so albums can be looked through without the Mac.
    func getCovers(_ albums: [Album], root: MusicRoot, stamp: Date, then: @escaping @MainActor () -> Void) {
        guard coverWork == nil, root.mac else { return }
        coversDone = (0, albums.count)
        coverWork = Task {
            var next = 0
            while next < albums.count, !Task.isCancelled {
                guard ready else { try? await Task.sleep(nanoseconds: 1_000_000_000); continue }
                let album = albums[next]
                _ = await Artwork.shared.load(album.songs, root: root, stamp: stamp, preferEmbedded: album.preferEmbedded)
                // The Mac went away in the middle of this one, so it's asked for again.
                if ready { next += 1 }
                if !Task.isCancelled, next % 5 == 0 || next == albums.count { coversDone = (next, albums.count) }
            }
            if !Task.isCancelled { coversDone = nil; coverWork = nil; then() }
        }
    }
    func stopCovers() {
        coverWork?.cancel()
        coverWork = nil
        coversDone = nil
    }

    // MARK: Choosing music

    /// Sends songs to the Mac instead of playing them here. Says false when the player is set to this iPhone.
    /// `here` plays them on this iPhone, in case the Mac can't be reached.
    func take(_ how: RemoteChoice.How, _ songs: [Track], from root: MusicRoot, at place: Double?, timed: Bool, here: @escaping @MainActor () -> Void) -> Bool {
        guard onMac, mac != nil else { return false }
        guard ready, let line else {
            notice = Notice(title: "Can’t reach \(mac?.name ?? "your Mac")", text: "Check that Mizzle Audio is open on it, and that both are on the same Wi-Fi.", wanted: root.mac ? nil : here)
            return true
        }
        let sending = songs.prefix(Remote.mostSongs).map { root.sending($0) }
        if timed && songs.count > Remote.mostSongs {
            notice = Notice(title: "Playlist too long for the remote", text: "Choose up to 500 tracks, or play on your iPhone.", wanted: here)
            return true
        }
        var choice = now.choose(how, sending, at: place)
        choice.timed = timed ? true : nil
        line.tell(.choice(choice))
        told = Date()
        return true
    }

    // MARK: Continue on another device
    @Published private(set) var transferring = false

    func transfer(fromMac: Bool, player: Player, library: Library) {
        guard !transferring, let paired = mac else { return }
        let original = player.track, originalRoot = library.root
        transferring = true
        follow()
        Task { @MainActor in
            defer { transferring = false; follow() }
            do {
                for _ in 0..<80 where !ready {
                    guard awake, mac == paired else { throw RemoteIssue.closed }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard ready, mac == paired, original == player.track, originalRoot === library.root else {
                    throw Refusal(text: "Check the connection and the current song, then try again.")
                }
                if fromMac {
                    guard let root = library.root, let data = try await ask(.currentPoint, nil) else {
                        throw Refusal(text: "Open a music folder or show the Mac library first.")
                    }
                    let point = try JSONDecoder().decode(TransferPoint.self, from: data)
                    let tracks = library.catalogue.tracks
                    let found = await Task.detached(priority: .userInitiated) { () -> Track? in
                        let leaf = (point.path as NSString).lastPathComponent
                        let possible = tracks.filter { $0.bytes == point.bytes && ($0.path as NSString).lastPathComponent == leaf }
                        let candidates = possible.map { song -> (path: String, bytes: Int64) in
                            let item = root.sending(song)
                            let path = item.folder == RemoteSong.onMac ? item.path : item.folder + "/" + item.path
                            return (path, item.bytes)
                        }
                        return point.match(candidates).map { possible[$0] }
                    }.value
                    guard let found else {
                        throw Refusal(text: "No unique matching track. Show the Mac’s library in Settings and try again.")
                    }
                    let length = try await player.prepareTransfer(found, root: root)
                    guard point.fits(length), library.root === root, player.track == original, awake, mac == paired else {
                        throw Refusal(text: "The track changed or its length doesn’t match.")
                    }
                    guard let data = try await ask(.claimPoint, point.token.uuidString, more: { $0.bytes = point.bytes }) else {
                        throw RemoteIssue.closed
                    }
                    let paused = try JSONDecoder().decode(TransferPoint.self, from: data)
                    guard paused.token == point.token, paused.path == point.path, paused.bytes == point.bytes,
                          paused.fits(length), library.root === root, player.track == original, mac == paired else {
                        throw Refusal(text: "The recording changed or finished. Check playback on your Mac.")
                    }
                    onMac = false
                    player.receiveTransfer(found, root: root, stamp: library.date, seconds: paused.seconds)
                } else {
                    guard let song = player.sendingSong, player.duration > 0 else {
                        throw Refusal(text: "Start a recording on this iPhone first.")
                    }
                    let wasPlaying = player.playing
                    if wasPlaying { player.pause() }
                    let position = player.clock.seconds, duration = player.duration
                    do {
                        let answer = try await ask(.continueHere, nil, more: {
                            $0.recording = song; $0.seconds = position; $0.duration = duration
                        })
                        guard answer == Data([1]) else { throw RemoteIssue.garbled }
                    } catch {
                        if wasPlaying, player.track == original, !player.loading, !player.playing,
                           player.clock.seconds == position, awake { player.resume() }
                        throw error
                    }
                    if player.track == original && !player.playing && !player.loading { onMac = true }
                }
            } catch {
                notice = Notice(title: "Couldn’t continue", text: (error as? Refusal)?.text ??
                    "Check both apps are updated and connected on the same Wi-Fi, and the recording can be opened.")
            }
        }
    }

    // MARK: The buttons

    private func order(_ what: RemoteOrder.What, _ value: Double? = nil) {
        guard ready, let line else { return }
        line.tell(.order(now.order(what, value, Date())))
        told = Date()
    }
    func toggle() { order(state.playing ? .pause : .play) }
    func next() { order(.next) }
    func previous() { order(.previous) }
    func seek(_ seconds: Double) { order(.seek, seconds); clock.seconds = seconds }
    func shuffle() { order(.shuffle, state.shuffle ? 0 : 1) }
    func repeats() { order(.repeats, state.repeats ? 0 : 1) }
    /// Follows the finger about ten times a second, and always ends where it stopped.
    func setVolume(_ value: Double) {
        guard ready else { return }
        sliding = value
        if Date().timeIntervalSince(lastVolume) > 0.1 { lastVolume = Date(); order(.volume, value) }
        volumeTask?.cancel()
        volumeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            guard let self, let last = self.sliding else { return }
            if last != self.state.volume { self.order(.volume, last) }
            self.sliding = nil
        }
    }

    // MARK: Pairing

    func startPairing() {
        rest()
        pairing = .looking
        browse()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }
    func stopPairing() {
        rest()
        pairing = .off
        follow()
    }
    func pair(with place: Found) {
        hangUp()
        tried = Date()
        pairing = .connecting(place.name)
        let next = RemoteLine(NWConnection(to: place.end, using: RemoteLine.settings))
        var asking = PhonePairing(name: UIDevice.current.name)
        line = next
        next.ready = { [weak next] in next?.say(asking.first) }
        next.hello = { [weak self, weak next] message in
            try MainActor.assumeIsolated {
                guard let self, let next, self.line === next else { return }
                if asking.code.isEmpty {
                    next.say(try asking.answered(message))
                    self.pairing = .number(asking.code)
                } else {
                    let saved = SavedMac(place: place.id, pair: try asking.accepted(message))
                    self.hangUp()
                    guard Keyring.save(saved) else { self.pairing = .failed("Your iPhone couldn’t save the pairing. Try again."); return }
                    self.mac = saved
                    self.pairing = .done(saved.name)
                }
            }
        }
        next.ended = { [weak self, weak next] error in
            MainActor.assumeIsolated {
                guard let self, let next, self.line === next else { return }
                self.hangUp()
                switch error as? RemoteIssue {
                case .closed: self.pairing = .failed("That Mac isn’t ready to pair. On the Mac, click Pair an iPhone first, then try again.")
                case .refused: self.pairing = .failed("The Mac said no. Nothing has been paired.")
                case .version: self.pairing = .failed("The two versions of Mizzle don’t match. Update Mizzle Audio on both.")
                default: self.pairing = .failed("The Mac stopped answering. Try again.")
                }
            }
        }
        next.start()
    }
    func forget() {
        Keyring.clear()
        mac = nil
        lastPlace = nil
        leaveShelf()
        onMac = false
        if pairing == .off { rest() }
    }
}
