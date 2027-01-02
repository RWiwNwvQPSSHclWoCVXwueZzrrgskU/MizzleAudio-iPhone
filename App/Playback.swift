import SwiftUI
import AVFoundation
import MediaPlayer

final class PlayClock: ObservableObject {
    @Published var seconds: Double = 0
}

private enum AudioIssue: LocalizedError {
    case unavailable, format, busy
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Couldn’t open the track. Check folder access in Files and rescan."
        case .busy: return "The sound is in use, perhaps by a call. Press play again when it has finished."
        case .format: return "Choose a readable mono or stereo recording with a supported sample rate."
        }
    }
}

private func coordinatedFile(_ track: Track, _ root: MusicRoot) throws -> AVAudioFile {
    var error: NSError?
    var opened: Result<AVAudioFile, Error>?
    NSFileCoordinator().coordinate(readingItemAt: root.file(track), options: .withoutChanges, error: &error) { url in
        opened = Result { try AVAudioFile(forReading: url) }
    }
    if let error { throw error }
    guard let opened else { throw AudioIssue.unavailable }
    return try checked(try opened.get())
}
private func checked(_ file: AVAudioFile) throws -> AVAudioFile {
    let format = file.processingFormat
    guard file.length > 0, (1...2).contains(format.channelCount), format.sampleRate.isFinite,
          format.sampleRate >= 8000, format.sampleRate <= 384000 else { throw AudioIssue.format }
    return file
}

/// Asks iOS for a little more time.
@MainActor
final class Awhile {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in MainActor.assumeIsolated { self?.end() } }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Opens a song. One from the Mac is brought over first.
private func openSong(_ track: Track, _ root: MusicRoot) async throws -> AVAudioFile {
    if root.mac {
        let url = try await MacSongs.shared.get(root.onMac(track))
        return try await Task.detached(priority: .userInitiated) { try checked(AVAudioFile(forReading: url)) }.value
    }
    return try await Task.detached(priority: .userInitiated) { try coordinatedFile(track, root) }.value
}

/// How long songs are, for adding up playlists. Each is looked up once, then remembered.
actor Lengths {
    static let shared = Lengths()
    private static var file: URL { Store.folder.appendingPathComponent("Lengths.plist") }
    private var known: [String: Double]?

    /// The total, and how many songs couldn't be measured.
    func total(_ songs: [Track], _ root: MusicRoot) async -> (seconds: Double, missing: Int) {
        if root.mac {
            let there = songs.compactMap { root.lengths[$0.path] }
            return (there.reduce(0, +), songs.count - there.count)
        }
        var found = known ?? (try? Data(contentsOf: Self.file)).flatMap { try? PropertyListDecoder().decode([String: Double].self, from: $0) } ?? [:]
        let new = songs.filter { found[$0.revision] == nil }
        if !new.isEmpty {
            await withTaskGroup(of: (String, Double?).self) { group in
                var todo = new.makeIterator()
                for _ in 0..<3 { if let song = todo.next() { group.addTask { (song.revision, await Self.measure(song, root)) } } }
                for await (key, seconds) in group {
                    if let seconds { found[key] = seconds }
                    if !Task.isCancelled, let song = todo.next() { group.addTask { (song.revision, await Self.measure(song, root)) } }
                }
            }
        }
        // Another playlist may have been added up in the meantime.
        known = (known ?? [:]).merging(found) { _, new in new }
        if !new.isEmpty {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            if let bytes = try? encoder.encode(known) { try? bytes.write(to: Self.file, options: .atomic) }
        }
        return (songs.reduce(0) { $0 + (found[$1.revision] ?? 0) }, songs.filter { found[$0.revision] == nil }.count)
    }
    private static func measure(_ song: Track, _ root: MusicRoot) async -> Double? {
        guard let seconds = try? await AVURLAsset(url: root.file(song)).load(.duration).seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }
    func clear() {
        known = nil
        try? FileManager.default.removeItem(at: Self.file)
    }
}

/// Everything Track information shows.
struct TrackFacts: Sendable {
    let codec: String
    let bitrate: String
    let depth: String
    let rate: String
    let channels: String
    let length: String

    static func read(_ track: Track, _ root: MusicRoot) async throws -> TrackFacts {
        try await Task.detached(priority: .userInitiated) {
            guard let place = root.readable(track) else { throw AudioIssue.unavailable }
            let file = root.mac ? try checked(AVAudioFile(forReading: place)) : try coordinatedFile(track, root)
            let about = file.fileFormat.streamDescription.pointee
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            let isFloat = about.mFormatFlags & kAudioFormatFlagIsFloat != 0
            let sound = try? await AVURLAsset(url: place).loadTracks(withMediaType: .audio).first?.load(.estimatedDataRate)
            let given = Double(sound ?? 0)
            // Working it out from the size counts the cover as well, so it's only used when the file doesn't say.
            let bits = given > 0 ? given : FileFacts.average(bytes: track.bytes, seconds: seconds)
            let depth = FileFacts.depth(about.mFormatID, flags: about.mFormatFlags, bits: about.mBitsPerChannel)
            return TrackFacts(codec: FileFacts.codec(about.mFormatID, isFloat: isFloat),
                              bitrate: FileFacts.rate(bits) + (given > 0 ? "" : " average"),
                              depth: depth.map { "\($0)-bit" } ?? "Not used by this format",
                              rate: String(format: "%g kHz", file.fileFormat.sampleRate / 1000),
                              channels: file.fileFormat.channelCount == 1 ? "Mono" : "Stereo",
                              length: FileFacts.length(seconds))
        }.value
    }
}

/// Midnight's levelling. Quiet parts come up and loud parts come down, then sudden peaks are caught before they can crackle.
private struct Leveller {
    let comp = Self.unit(kAudioUnitSubType_DynamicsProcessor)
    let limiter = Self.unit(kAudioUnitSubType_PeakLimiter)

    private static func unit(_ kind: OSType) -> AVAudioUnitEffect {
        AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kind,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    }
    /// nil when iOS can't use these with this kind of file. Midnight then plays with its bass and treble alone.
    init?(_ format: AVAudioFormat) {
        do {
            for unit in [comp.auAudioUnit, limiter.auAudioUnit] {
                try unit.inputBusses[0].setFormat(format)
                try unit.outputBusses[0].setFormat(format)
            }
        } catch { return nil }
        // The Mac's threshold, room and timing for Midnight, with more level given back because the preamp is lower here.
        set(comp, kDynamicsProcessorParam_Threshold, -26)
        set(comp, kDynamicsProcessorParam_HeadRoom, 5.4)
        set(comp, kDynamicsProcessorParam_AttackTime, 0.01)
        set(comp, kDynamicsProcessorParam_ReleaseTime, 0.25)
        set(comp, kDynamicsProcessorParam_OverallGain, 9)
        set(limiter, kLimiterParam_AttackTime, 0.002)
        set(limiter, kLimiterParam_DecayTime, 0.05)
        set(limiter, kLimiterParam_PreGain, 0)
    }
    private func set(_ unit: AVAudioUnitEffect, _ id: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
    }
}

// A single graph for the current track. Keep both EQ units under the per-unit band limit.
private final class Graph {
    let engine = AVAudioEngine()
    let source = AVAudioPlayerNode()
    let low = AVAudioUnitEQ(numberOfBands: 12)
    let high = AVAudioUnitEQ(numberOfBands: 12)
    // Kept while they are scheduled. The next file joins the same player, so there is no gap.
    private var files: [AVAudioFile] = []
    private var startFrame: Int64
    // Where the current song begins on the player's own timeline.
    private var origin: Int64
    private var scheduled: Int64 = 0
    private let format: AVAudioFormat
    private let fader: Fader
    /// Only there in Midnight, so ordinary listening goes through nothing extra.
    private let leveller: Leveller?
    private let midnight: Bool
    var rate: Double { format.sampleRate }
    init(_ file: AVAudioFile, seconds: Double, sound: Sound, midnight: Bool) throws {
        let format = file.processingFormat
        self.midnight = midnight
        leveller = midnight ? Leveller(format) : nil
        self.format = format
        files = [file]
        let first = min(file.length-1, Int64(max(0,seconds) * format.sampleRate))
        startFrame = first
        origin = -first
        let bands = low.bands + high.bands
        fader = Fader { [engine, low] now in
            // Curved, so that two songs crossing over stay as loud together as one.
            engine.mainMixerNode.outputVolume = sin(now.level * .pi / 2) * now.dim
            low.globalGain = now.preamp
            for (i, band) in bands.enumerated() {
                band.gain = now.gains[i]
                // A band at 0 dB changes nothing, so it can be switched in and out silently.
                band.bypass = now.gains[i] == 0
            }
        }
        engine.attach(source)
        engine.attach(low)
        engine.attach(high)
        if let leveller {
            engine.attach(leveller.comp)
            engine.attach(leveller.limiter)
            engine.connect(source, to: leveller.comp, format: format)
            engine.connect(leveller.comp, to: low, format: format)
            engine.connect(high, to: leveller.limiter, format: format)
            engine.connect(leveller.limiter, to: engine.mainMixerNode, format: format)
        } else {
            engine.connect(source, to: low, format: format)
            engine.connect(high, to: engine.mainMixerNode, format: format)
        }
        engine.connect(low, to: high, format: format)
        for (i,band) in bands.enumerated() {
            band.filterType = i == 0 ? .lowShelf : (i == 23 ? .highShelf : .parametric)
            band.frequency = min(Sound.frequencies[i],Float(rate)*0.45)
            band.bandwidth = 0.5
        }
        apply(sound, atOnce: true)
        engine.prepare()
        try engine.start()
    }
    /// Slides to the new settings instead of jumping, which is what crackles.
    func apply(_ sound: Sound, atOnce: Bool = false) {
        let gains = (0..<24).map { i -> Float in
            sound.enabled && Sound.frequencies[i] <= Float(rate)*0.45 ? Float(sound.gains[i]) : 0
        }
        fader.tone(gains, preamp: sound.enabled ? sound.preamp : 0, atOnce: atOnce)
    }
    func begin(over fade: Double? = nil, ended: @escaping @MainActor () -> Void) {
        schedule(files[0], from: startFrame, ended: ended)
        source.play()
        // From the top a song keeps its first beat. Partway through it needs a softer start.
        fader.rise(over: fade ?? (startFrame == 0 ? 0.01 : 0.12))
    }
    /// Whether this player can go straight on to another file without restarting the sound hardware.
    func suits(_ file: AVAudioFile, midnight: Bool) -> Bool {
        midnight == self.midnight && file.processingFormat == format && engine.isRunning
    }
    func reload(_ file: AVAudioFile, seconds: Double, sound: Sound) {
        source.stop()
        files = [file]
        startFrame = min(file.length-1, Int64(max(0,seconds) * rate))
        origin = -startFrame
        scheduled = 0
        fader.dim(1)
        apply(sound, atOnce: true)
    }
    func hush() { fader.hush() }
    func quiet() async {
        await withCheckedContinuation { waiting in fader.hush { waiting.resume() } }
    }
    /// Fades out, then stops.
    func close(over seconds: Double = 0.12, then done: (@MainActor () -> Void)? = nil) {
        fader.hush(over: seconds) {
            DispatchQueue.main.async {
                self.stop()
                done?()
            }
        }
    }
    private func schedule(_ file: AVAudioFile, from first: Int64, ended: @escaping @MainActor () -> Void) {
        var from = first
        // scheduleSegment accepts a 32-bit frame count. A long DJ set may need multiple calls.
        while from < file.length {
            let count = AVAudioFrameCount(min(Int64(UInt32.max),file.length-from))
            let last = from + Int64(count) == file.length
            source.scheduleSegment(file, startingFrame: from, frameCount: count, at: nil,
                                   completionCallbackType: .dataPlayedBack) { _ in
                if last { DispatchQueue.main.async { ended() } }
            }
            from += Int64(count)
        }
        scheduled += file.length - first
    }
    /// Lines the next song up straight after this one. Only files of the same kind can share a player.
    func follow(with next: AVAudioFile, ended: @escaping @MainActor () -> Void) -> Bool {
        guard files.count == 1, next.processingFormat == format else { return false }
        files.append(next)
        schedule(next, from: 0, ended: ended)
        return true
    }
    /// The first song has been heard to its end, and the one lined up is already playing.
    func moveOn() {
        guard files.count == 2 else { return }
        origin = scheduled - files[1].length
        files.removeFirst()
    }
    func volume(_ value: Float) { fader.dim(value) }
    func time() -> Double? {
        guard let nodeTime = source.lastRenderTime, let t = source.playerTime(forNodeTime: nodeTime) else { return nil }
        return max(0, Double(t.sampleTime) / t.sampleRate - Double(origin) / rate)
    }
    private func stop() { source.stop(); engine.stop() }
}

@MainActor
final class Player: NSObject, ObservableObject {
    @Published private(set) var track: Track?
    @Published private(set) var lineup = Lineup()
    var queue: [Track] { lineup.queue }
    var index: Int { lineup.index }
    var shuffled: Bool { lineup.shuffled }
    @Published private(set) var playing = false {
        didSet {
            Quiet.shared.needed = playing || loading
            if oldValue && !playing { PlayLog.rewindLog.flush() }
        }
    }
    @Published private(set) var loading = false {
        didSet { Quiet.shared.needed = playing || loading }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var cover: UIImage?
    @Published private(set) var tags = Tags()
    @Published private(set) var format = ""
    @Published var error: String?
    @Published var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeat") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeat"); recheck() }
    }
    /// Joins songs with no gap where the two files allow it.
    @Published var noGap = (UserDefaults.standard.object(forKey: "noGap") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(noGap, forKey: "noGap"); recheck() }
    }
    /// Seconds for one song to fade into the next. 0 is off.
    @Published var crossfade = UserDefaults.standard.double(forKey: "crossfade") {
        didSet { UserDefaults.standard.set(crossfade, forKey: "crossfade"); recheck() }
    }
    /// Where a long recording carried on from, until it's moved or another song starts.
    @Published private(set) var continued: Double?
    /// Told about each song once enough of it has been heard.
    var played: ((Track) -> Void)?
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAfterSong = false
    /// Midnight has its own bass, treble and preamp. Turning it off brings the usual ones back.
    @Published var midnight = UserDefaults.standard.bool(forKey: "midnight") {
        didSet {
            guard midnight != oldValue else { return }
            UserDefaults.standard.set(midnight, forKey: "midnight")
            keepSound()
            // Fades out, changes over, and carries on from the same moment.
            if playing || loading { start(at: graph?.time().map { min($0, duration) } ?? clock.seconds) }
        }
    }
    @Published private var night = Sound.midnight {
        didSet {
            graph?.apply(heard)
            UserDefaults.standard.set(try? JSONEncoder().encode(night), forKey: "nightTone")
            keepSound()
        }
    }
    private var heard: Sound { midnight ? night : sound }
    /// What the equaliser page shows and changes.
    var tone: Sound {
        get { heard }
        set { if midnight { night = newValue } else { sound = newValue } }
    }
    @Published private var sound = Sound() {
        didSet {
            graph?.apply(heard)
            UserDefaults.standard.set(try? JSONEncoder().encode(sound), forKey: "tone")
            keepSound()
        }
    }
    /// Headphones, car and speaker each keep their own equaliser and Midnight.
    @Published var perOutput = (UserDefaults.standard.object(forKey: "perOutput") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(perOutput, forKey: "perOutput"); keepSound() }
    }
    @Published private(set) var outputName = ""
    private var outputKey = ""
    private var outputs: [String: OutputSound] = [:]
    private var switching = false
    let clock = PlayClock()
    var playbackLibraryKey: String? { root?.key }
    private var root: MusicRoot? {
        didSet {
            guard let root, root.key != oldValue?.key else { return }
            spots = Self.savedSpots(root.key)
        }
    }
    private var spots = Spots()
    private var listened = 0.0
    private var counted = false
    private var stamp = Date()
    private var graph: Graph?
    // Faded out between songs, ready to be used again.
    private var resting: Graph?
    // Still fading out while the next song plays.
    private var leaving: Graph?
    private struct Ready {
        let track: Track
        let file: AVAudioFile
    }
    private var ready: Ready?
    private var preparing: Task<Void,Never>?
    private var blendFailed = false
    private var generation = 0
    private var metadata: Task<Void,Never>?
    private var opening: Task<Void,Never>?
    private var timer: Timer?
    private struct Staged {
        let track: Track
        let duration: Double
        let format: String
    }
    private var staged: Staged?
    private var staging: Task<Void,Never>?
    private var stageFailed = false
    private var placeSaved = Date.distantPast
    // Queue files are written one after another, in order.
    private static let writer = DispatchQueue(label: "mizzle.queue", qos: .utility)
    private var interrupted = false
    private var resumeOnReturn = false
    private let session = AVAudioSession.sharedInstance()
    var title: String { tags.title ?? track?.title ?? "" }
    var artist: String { tags.artist ?? track?.artist ?? "" }
    var album: String { tags.album ?? track?.album ?? "" }

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "tone"),
           let saved = try? JSONDecoder().decode(Sound.self, from: data), saved.valid { sound = saved }
        if let data = UserDefaults.standard.data(forKey: "nightTone"),
           let saved = try? JSONDecoder().decode(Sound.self, from: data), saved.valid { night = saved }
        if let data = UserDefaults.standard.data(forKey: "outputs"),
           let saved = try? JSONDecoder().decode([String: OutputSound].self, from: data) { outputs = saved }
        configureCommands()
        noteOutput()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(routeChange(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(resetAudio(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    /// Set while there is a Mac that music may go to instead. Says whether it took the songs.
    var elsewhere: ((RemoteChoice.How, [Track], MusicRoot, Double?, Bool, @escaping @MainActor () -> Void) -> Bool)?

    var sendingSong: RemoteSong? {
        guard let track, let root, !loading else { return nil }
        return root.sending(track)
    }

    func prepareTransfer(_ track: Track, root: MusicRoot) async throws -> Double {
        let file = try await openSong(track, root)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    func receiveTransfer(_ song: Track, root: MusicRoot, stamp: Date?, seconds: Double) {
        if playing || loading { pause() }
        self.root = root
        self.stamp = stamp ?? Date()
        lineup = Lineup([song], start: nil, shuffle: false)
        lineup.timed = true
        saveQueue()
        show(0)
        start(at: seconds)
    }

    var timedList: (UUID) -> Bool = { _ in false }
    private var effectiveRepeat: RepeatMode { lineup.timed ? .off : repeatMode }
    private func resumePoint(_ track: Track) -> Double? { lineup.timed ? nil : spots.start(track.path) }

    func play(_ songs: [Track], start: Track? = nil, root: MusicRoot?, stamp: Date?, shuffle: Bool = false, list: UUID? = nil, timed: Bool = false) {
        guard let root, !songs.isEmpty else { return }
        let bounded = timed || list.map(timedList) == true
        if let elsewhere {
            // The Mac gets them from the chosen song on, in the order they'd play here.
            let order = Lineup(songs, start: start, shuffle: shuffle)
            let rest = Array(order.queue.dropFirst(order.index))
            let place = rest.first.flatMap { song in Self.savedSpots(root.key).at[song.path]?.seconds }
            if elsewhere(.now, rest, root, rest.count == 1 ? place : nil, bounded, { [weak self] in
                self?.play(songs, start: start, root: root, stamp: stamp, shuffle: shuffle, list: list, timed: bounded)
            }) { return }
        }
        self.root = root
        self.stamp = stamp ?? Date()
        lineup = Lineup(songs, start: start, shuffle: shuffle)
        lineup.list = list
        lineup.timed = bounded
        saveQueue()
        select(lineup.index)
    }
    func shuffleQueue() {
        guard track != nil else { return }
        lineup.toggleShuffle()
        queueChanged()
    }
    func playNext(_ songs: [Track], root: MusicRoot?, stamp: Date?) {
        if let root, let elsewhere, !songs.isEmpty, elsewhere(.next, songs, root, nil, false, { [weak self] in self?.playNext(songs, root: root, stamp: stamp) }) { return }
        guard track != nil else { play(songs, root: root, stamp: stamp); return }
        lineup.playNext(songs)
        queueChanged()
    }
    func addToEnd(_ songs: [Track], root: MusicRoot?, stamp: Date?) {
        if let root, let elsewhere, !songs.isEmpty, elsewhere(.end, songs, root, nil, false, { [weak self] in self?.addToEnd(songs, root: root, stamp: stamp) }) { return }
        guard track != nil else { play(songs, root: root, stamp: stamp); return }
        lineup.append(songs)
        queueChanged()
    }
    /// The playlist that's playing was changed, so what's still to come changes with it.
    func listChanged(_ id: UUID, from old: [String], to new: [Track]) {
        guard track != nil, lineup.list == id else { return }
        lineup.follow(from: old, to: new)
        queueChanged()
    }
    /// Changes what plays next. The playlist it came from isn't touched.
    func move(_ from: IndexSet, to: Int) {
        lineup.move(from, to: to)
        queueChanged()
    }
    func remove(at position: Int) {
        lineup.remove(at: position)
        queueChanged()
    }
    private func queueChanged() {
        saveQueue()
        savePlace()
        recheck()
    }

    func select(_ position: Int) {
        guard root != nil, queue.indices.contains(position) else { return }
        show(position)
        continued = resumePoint(queue[position])
        start(at: continued ?? 0)
    }
    func fromStart() { seek(0) }
    /// Puts a song on screen without playing it.
    private func show(_ position: Int) {
        guard let root, queue.indices.contains(position) else { return }
        let current = queue[position]
        PlayLog.rewindLog.flush()
        noteSpot()
        continued = nil
        listened = 0
        counted = false
        error = nil
        lineup.index = position
        // Songs from one folder nearly always share a cover, so leave it up instead of flashing.
        if track?.folder != current.folder { cover = nil }
        track = current
        tags = Tags()
        duration = root.lengths[current.path] ?? 0
        clock.seconds = 0
        format = current.format
        metadata?.cancel()
        metadata = Task { [weak self, stamp] in
            let tags = await Artwork.shared.tags(current, root: root)
            guard let self, !Task.isCancelled else { return }
            self.tags = tags
            self.publish()
            var image = await Artwork.shared.load([current], root: root, stamp: stamp, large: true)
            // The Mac may be slow to answer, or the song may still be on its way with its cover inside.
            for _ in 0..<5 where image == nil && root.mac {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                image = await Artwork.shared.load([current], root: root, stamp: stamp, large: true)
            }
            guard !Task.isCancelled else { return }
            // On the Mac's albums, the last song's cover is better than none.
            if image != nil || !root.mac { self.cover = image }
            self.publish()
        }
    }

    // MARK: Picking up where you left off

    private static func queueFile(_ key: String) -> URL {
        Store.folder.appendingPathComponent("Queue-" + key + ".plist")
    }
    private func saveQueue() {
        guard let root else { return }
        let lineup = self.lineup, file = Self.queueFile(root.key)
        Self.writer.async {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            if let bytes = try? encoder.encode(lineup.saved) { try? bytes.write(to: file, options: .atomic) }
        }
    }
    /// Places in long recordings, for Continue listening.
    static func savedSpots(_ key: String) -> Spots {
        UserDefaults.standard.data(forKey: "spots-" + key).flatMap { try? JSONDecoder().decode(Spots.self, from: $0) } ?? Spots()
    }
    func forgetSpot(_ path: String, key: String) {
        var saved = Self.savedSpots(key)
        saved.forget(path)
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "spots-" + key)
        if root?.key == key { spots = saved }
    }
    private func noteSpot() {
        guard let root, let track, duration >= Spots.long else { return }
        let before = spots
        spots.note(track.path, seconds: clock.seconds, duration: duration)
        if spots != before { UserDefaults.standard.set(try? JSONEncoder().encode(spots), forKey: "spots-" + root.key) }
    }
    func savePlace() {
        guard let root, let track else { return }
        noteSpot()
        placeSaved = Date()
        let place = Lineup.Place(key: root.key, path: track.path, index: index, seconds: clock.seconds, duration: duration)
        UserDefaults.standard.set(try? JSONEncoder().encode(place), forKey: "place-" + root.key)
    }
    /// Shows the last song, ready to go on from the same spot. It never starts by itself.
    func restore(_ songs: [String: Track], root: MusicRoot?, stamp: Date?) {
        guard let root, track == nil, let data = UserDefaults.standard.data(forKey: "place-" + root.key) ?? UserDefaults.standard.data(forKey: "place"),
              let place = try? JSONDecoder().decode(Lineup.Place.self, from: data), place.key == root.key else { return }
        let file = Self.queueFile(root.key)
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> Lineup? in
                guard let bytes = try? Data(contentsOf: file),
                      let saved = try? PropertyListDecoder().decode(Lineup.Saved.self, from: bytes) else { return nil }
                return Lineup(saved, place: place, songs: songs)
            }.value
            // Whatever was tapped in the meantime wins.
            guard let found, track == nil else { return }
            self.root = root
            self.stamp = stamp ?? Date()
            lineup = found
            show(found.index)
            if place.duration.isFinite, place.seconds.isFinite, place.duration > 0 {
                duration = place.duration
                clock.seconds = min(max(0, place.seconds), place.duration)
            }
        }
    }

    // MARK: No gap between songs

    /// The song that should follow without a gap, if any.
    private var upcoming: Track? {
        guard noGap, !sleepAfterSong,
              let next = effectiveRepeat.index(after: index, count: queue.count, natural: true) else { return nil }
        // A long set that carries on partway through, or a song that fades in, can't be joined on here.
        guard blending == nil, resumePoint(queue[next]) == nil else { return nil }
        return queue[next]
    }

    // MARK: Crossfade

    /// The song that should fade in over the end of this one, if any.
    private var blending: Track? {
        guard Blend.fits(duration, crossfade), !blendFailed, !sleepAfterSong, effectiveRepeat != .one, let track,
              let next = effectiveRepeat.index(after: index, count: queue.count, natural: true), next != index,
              Blend.suits(track, queue[next], shuffled: shuffled, noGap: noGap) else { return nil }
        return queue[next]
    }
    /// Opens the next song early, so it can start at the right moment.
    private func prepare() {
        guard ready == nil, preparing == nil, let next = blending, let root else { return }
        let ticket = generation
        preparing = Task { [weak self] in
            let file = try? await openSong(next, root)
            guard let self, !Task.isCancelled, self.generation == ticket, self.playing else { return }
            self.preparing = nil
            if let file, Blend.fits(Double(file.length) / file.processingFormat.sampleRate, self.crossfade) {
                self.ready = Ready(track: next, file: file)
            } else { self.blendFailed = true }
        }
    }
    private func forgetBlend() {
        preparing?.cancel()
        preparing = nil
        ready = nil
        blendFailed = false
    }
    /// Both songs play for a few seconds, one fading out as the other fades in.
    private func blend(_ next: Ready) {
        guard let old = graph, blending?.id == next.track.id,
              let position = effectiveRepeat.index(after: index, count: queue.count, natural: true) else { forgetBlend(); return }
        let from = resumePoint(next.track)
        // Less than the full fade when the bar was dragged close to the end.
        let fade = min(crossfade, max(1, duration - clock.seconds))
        guard let new = try? Graph(next.file, seconds: from ?? 0, sound: heard, midnight: midnight) else {
            ready = nil
            blendFailed = true
            return
        }
        generation &+= 1
        let ticket = generation
        staging?.cancel()
        staging = nil
        stageFailed = false
        forgetBlend()
        leaving?.close()
        leaving = old
        graph = new
        show(position)
        continued = from
        clock.seconds = from ?? 0
        duration = Double(next.file.length) / new.rate
        format = Self.describe(next.track, next.file)
        new.begin(over: fade) { [weak self] in self?.finished(ticket) }
        old.close(over: fade) { [weak self] in if self?.leaving === old { self?.leaving = nil } }
        savePlace()
        publish()
    }
    /// The song lined up may no longer be the right one after a change to the queue.
    private func recheck() {
        stageFailed = false
        forgetBlend()
        if let staged {
            // It can't be taken back out of the player, so carry on from this spot without it.
            if staged.track.id != upcoming?.id, playing { start(at: graph?.time() ?? clock.seconds) }
        } else {
            staging?.cancel()
            staging = nil
        }
    }
    private func stage() {
        guard staged == nil, staging == nil, !stageFailed, let next = upcoming, let root else { return }
        let ticket = generation
        staging = Task { [weak self] in
            let file = try? await openSong(next, root)
            guard let self, !Task.isCancelled, self.generation == ticket, self.playing else { return }
            self.staging = nil
            // Too late to join cleanly, or a file of another kind: the usual change of song takes over.
            guard let file, let graph = self.graph, let now = graph.time(), self.duration - now > 1,
                  graph.follow(with: file, ended: { [weak self] in self?.finished(ticket) }) else {
                self.stageFailed = true
                return
            }
            self.staged = Staged(track: next, duration: Double(file.length) / file.processingFormat.sampleRate,
                                 format: Self.describe(next, file))
        }
    }
    private static func describe(_ track: Track, _ file: AVAudioFile) -> String {
        "\(track.format)   •   \(String(format: "%g", file.processingFormat.sampleRate / 1000)) kHz"
    }
    private func finished(_ ticket: Int) {
        guard generation == ticket, playing else { return }
        if let staged, let next = effectiveRepeat.index(after: index, count: queue.count, natural: true) {
            self.staged = nil
            stageFailed = false
            graph?.moveOn()
            show(next)
            duration = staged.duration
            format = staged.format
            savePlace()
            publish()
            return
        }
        if sleepAfterSong {
            // Stop here, with the next song ready for tomorrow.
            sleepAfterSong = false
            let next = effectiveRepeat.index(after: index, count: queue.count, natural: true)
            pause()
            show(next ?? index)
            savePlace()
            return
        }
        advance(natural: true)
    }

    // MARK: Sleep timer

    func sleep(minutes: Int) {
        sleepAfterSong = false
        sleepAt = Date().addingTimeInterval(Double(minutes) * 60)
        graph?.volume(1)
        recheck()
    }
    func sleepAtEnd() {
        sleepAt = nil
        sleepAfterSong = true
        graph?.volume(1)
        recheck()
    }
    func stopSleep() {
        guard sleepAt != nil || sleepAfterSong else { return }
        sleepAt = nil
        sleepAfterSong = false
        graph?.volume(1)
        recheck()
    }

    /// `resting` keeps the player running silently for the song about to start.
    private func invalidate(resting keep: Bool = false, then done: (@MainActor () -> Void)? = nil) {
        generation &+= 1
        opening?.cancel()
        opening = nil
        staging?.cancel()
        staging = nil
        staged = nil
        stageFailed = false
        forgetBlend()
        leaving?.close()
        leaving = nil
        timer?.invalidate()
        timer = nil
        if let graph { resting?.close(); resting = graph }
        graph = nil
        playing = false
        loading = false
        if keep { resting?.hush() }
        else if let old = resting { resting = nil; old.close(then: done) }
        else { done?() }
    }
    func clear() {
        pause()
        metadata?.cancel()
        ahead?.work.cancel()
        ahead = nil
        lineup = Lineup()
        root = nil
        track = nil
        cover = nil
        tags = Tags()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    /// The folders have changed. Songs lined up from now on may be in a new one.
    func adopt(_ next: MusicRoot?) {
        if let next, root?.key == next.key { root = next }
    }
    /// Some songs are leaving the library. Stops only if one of them is playing.
    func forget(_ gone: (Track) -> Bool) {
        guard let track else { return }
        if gone(track) { clear() } else { lineup.drop(gone); queueChanged() }
    }
    /// Back to how a new installation sounds.
    func startAgain() {
        clear()
        stopSleep()
        outputs = [:]
        perOutput = true
        midnight = false
        night = .midnight
        sound = Sound()
        repeatMode = .off
        noGap = true
        crossfade = 0
        spots = Spots()
    }
    private func start(at seconds: Double) {
        guard let track, let root else { return }
        // iOS doesn't always say when an interruption has ended. Asking to play is reason enough to try again.
        interrupted = false
        resumeOnReturn = false
        // A timer that ran out while paused is done with.
        if let sleepAt, sleepAt <= Date() { self.sleepAt = nil }
        invalidate(resting: true)
        error = nil
        let ticket = generation
        loading = true
        clock.seconds = seconds
        // iOS would put Mizzle to sleep if a song took a while to come with the screen off.
        let hold = root.mac ? Awhile("Song from the Mac") : nil
        opening = Task { [weak self] in
            defer { hold?.end() }
            do {
                let file = try await openSong(track, root)
                guard let self, !Task.isCancelled, self.generation == ticket else { return }
                if let old = self.resting {
                    await old.quiet()
                    guard !Task.isCancelled, self.generation == ticket else { return }
                }
                let reuse = self.resting?.suits(file, midnight: self.midnight) == true
                if !reuse { self.resting?.close(); self.resting = nil }
                if !reuse { do {
                    try self.session.setCategory(.playback, mode: .default)
                    // More sound prepared ahead, so a busy moment on the phone isn't heard.
                    try? self.session.setPreferredIOBufferDuration(0.04)
                    try self.session.setActive(true)
                } catch { throw AudioIssue.busy } }
                let rate = file.processingFormat.sampleRate
                self.duration = Double(file.length) / rate
                self.format = Self.describe(track, file)
                let graph: Graph
                if reuse, let old = self.resting {
                    old.reload(file, seconds: min(seconds,self.duration), sound: self.heard)
                    graph = old
                    self.resting = nil
                } else { graph = try Graph(file, seconds: min(seconds,self.duration), sound: self.heard, midnight: self.midnight) }
                self.graph = graph
                graph.begin { [weak self] in self?.finished(ticket) }
                self.loading = false
                self.playing = true
                self.savePlace()
                self.publish()
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.updateClock() }
                }
            } catch {
                guard let self, self.generation == ticket, !Task.isCancelled else { return }
                self.invalidate(then: { [weak self] in self?.letGo() })
                self.error = "\(track.title)\n\(error.localizedDescription)"
                self.publish()
            }
        }
    }
    private var ahead: (id: String, work: Task<Void,Never>)?
    /// Brings the next song over from the Mac while this one plays, so there's no wait between them.
    private func fetchAhead() {
        guard let root, root.mac, let next = effectiveRepeat.index(after: index, count: queue.count, natural: true), next != index else { return }
        // Two songs, so a short loss of the Mac isn't heard. Only one when they're long.
        var songs = [queue[next]]
        if let then = effectiveRepeat.index(after: next, count: queue.count, natural: true), then != index, then != next,
           songs[0].bytes + queue[then].bytes < 400_000_000 { songs.append(queue[then]) }
        let id = songs.map(\.id).joined(separator: "|")
        guard ahead?.id != id else { return }
        let old = ahead?.work
        ahead = (id, Task {
            for song in songs {
                if Task.isCancelled { return }
                _ = try? await MacSongs.shared.get(root.onMac(song), early: true)
            }
        })
        // After the new one has asked, so a song that both want isn't stopped and started again.
        Task { await Task.yield(); old?.cancel() }
    }
    private func updateClock() {
        guard let graph, playing else { return }
        fetchAhead()
        if !graph.engine.isRunning {
            pause()
            return
        }
        let rewindOn = UserDefaults.standard.bool(forKey: RewindRecorder.enabledKey)
        if let seconds = graph.time(), seconds.isFinite {
            if rewindOn, let track, let root {
                PlayLog.rewindLog.sample(track.path, position: seconds, key: root.key)
            } else { PlayLog.rewindLog.flush() }
            let step = seconds - clock.seconds
            if step > 0, step < 2 { listened += step }
            clock.seconds = min(seconds,duration)
        }
        if !counted, duration > 0, listened >= min(30,duration/2), let track {
            counted = true
            if rewindOn, let root { PlayLog.rewindLog.count(track.path, key: root.key) }
            played?(track)
        }
        let left = duration - clock.seconds
        if left < 20 + crossfade {
            prepare()
            if left < 20 { stage() }
        }
        if let ready, left <= crossfade { blend(ready); return }
        if Date().timeIntervalSince(placeSaved) > 10 { savePlace() }
        if let sleepAt {
            let left = sleepAt.timeIntervalSinceNow
            if left <= 0 { self.sleepAt = nil; pause() }
            else if left < 12 { graph.volume(Float(left / 12)); leaving?.volume(Float(left / 12)) }
        }
    }
    func toggle() { if playing || loading { pause() } else { resume() } }
    func resume() {
        guard !playing, !loading, track != nil else { return }
        start(at: clock.seconds >= duration ? 0 : clock.seconds)
    }
    func pause() {
        resumeOnReturn = false
        if let t = graph?.time(), t.isFinite { clock.seconds = min(duration,t) }
        invalidate(then: { [weak self] in self?.letGo() })
        savePlace()
        publish()
    }
    /// Hands the sound back to other apps, once the fade is over and only if nothing has started since.
    private func letGo() {
        guard !playing, !loading, !interrupted else { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
    func seek(_ seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        let target = min(max(0,seconds),max(0,duration-0.05))
        continued = nil
        if playing || loading { start(at: target) } else { clock.seconds = target; savePlace(); publish() }
    }
    func previous() {
        if clock.seconds > 4 || index == 0 { seek(0) }
        else { select(index-1) }
    }
    func advance(natural: Bool = false) {
        if let next = effectiveRepeat.index(after:index,count:queue.count,natural:natural) {
            select(next)
        } else if natural {
            pause()
            clock.seconds = 0
            publish()
        }
    }
    private func publish() {
        guard track != nil else { return }
        var info: [String:Any] = [MPMediaItemPropertyTitle:title, MPMediaItemPropertyArtist:artist,
            MPMediaItemPropertyAlbumTitle:album, MPMediaItemPropertyPlaybackDuration:duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime:clock.seconds,
            MPNowPlayingInfoPropertyPlaybackRate:playing ? 1.0 : 0.0]
        if let cover { info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize:cover.size) { _ in cover } }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func configureCommands() {
        let c = MPRemoteCommandCenter.shared()
        func bind(_ cmd: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            cmd.isEnabled = true
            cmd.addTarget { [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        bind(c.playCommand) { $0.resume() }
        bind(c.pauseCommand) { $0.pause() }
        bind(c.togglePlayPauseCommand) { $0.toggle() }
        bind(c.nextTrackCommand) { $0.advance() }
        bind(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let seek = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = seek.positionTime
            Task { @MainActor in self?.seek(position) }
            return .success
        }
    }
    @objc private nonisolated func interruption(_ note: Notification) {
        guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
        let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        Task { @MainActor [self] in
            if type == AVAudioSession.InterruptionType.began.rawValue {
                let wasPlaying = playing || loading
                interrupted = true
                pause()
                resumeOnReturn = wasPlaying
            } else {
                interrupted = false
                if resumeOnReturn && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { resume() }
                resumeOnReturn = false
            }
        }
    }
    @objc private nonisolated func routeChange(_ note: Notification) {
        let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        Task { @MainActor in
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self.pause() }
            self.noteOutput()
        }
    }

    // MARK: A sound for each output

    private func noteOutput() {
        guard let port = session.currentRoute.outputs.first else { return }
        let key = OutputSound.key(type: port.portType.rawValue, uid: port.uid)
        guard key != outputKey else { return }
        outputKey = key
        outputName = key == "phone" ? "iPhone speaker" : port.portName
        guard perOutput else { return }
        // Something new starts with the sound you have now.
        guard let saved = outputs[key], saved.valid else { keepSound(); return }
        switching = true
        sound = saved.sound
        night = saved.night
        midnight = saved.midnight
        switching = false
    }
    private func keepSound() {
        guard perOutput, !switching, !outputKey.isEmpty else { return }
        let now = OutputSound(sound: sound, night: night, midnight: midnight)
        guard outputs[outputKey] != now else { return }
        outputs[outputKey] = now
        UserDefaults.standard.set(try? JSONEncoder().encode(outputs), forKey: "outputs")
    }
    @objc private nonisolated func resetAudio(_ note: Notification) {
        Task { @MainActor in self.interrupted = false; self.pause() }
    }
}
