import UIKit
import AVFoundation
import ImageIO
import CryptoKit

struct Tags: Sendable {
    var title: String?
    var artist: String?
    var album: String?
}

actor Artwork {
    static let shared = Artwork()
    private let memory = NSCache<NSString, UIImage>()
    private var absent = Set<String>()
    private let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Covers", isDirectory: true)
    private var writes = 0
    private var inflight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init() {
        memory.totalCostLimit = 48 * 1024 * 1024
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }
    func clear() {
        memory.removeAllObjects()
        absent = []
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: file) }
    }
    // Only trim Mizzle's own thumbnail directory. The music source is never a target.
    private func trimCovers() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys)) else { return }
        var files: [(URL, Int, Date)] = []
        var total = 0
        for url in urls where url.pathExtension == "jpg" {
            if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
                let size = values.fileSize ?? 0
                total += size
                files.append((url,size,values.contentModificationDate ?? .distantPast))
            }
        }
        if total <= 256 * 1024 * 1024 { return }
        for (file,size,_) in files.sorted(by: { $0.2 < $1.2 }) {
            if total <= 208 * 1024 * 1024 { break }
            do { try fm.removeItem(at:file); total -= size } catch { continue }
        }
    }
    private func acquire() async {
        if inflight < 3 { inflight += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { inflight -= 1 } else { waiters.removeFirst().resume() }
    }
    private func thumbnail(_ data: Data, edge: Int) -> UIImage? { Self.thumbnail(data, edge: edge) }
    private static func thumbnail(_ data: Data, edge: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:edge
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
    private func readCover(_ file: URL) -> Data? {
        var problem: NSError?
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &problem) { url in
            data = try? Data(contentsOf: url, options: .mappedIfSafe)
        }
        return data
    }
    private func find(_ tracks: [Track], root: MusicRoot, edge: Int, preferEmbedded: Bool) async -> UIImage? {
        if preferEmbedded, let image = await embedded(tracks, root: root, edge: edge) { return image }
        guard let track = tracks.first else { return nil }
        let dir = root.file(track).deletingLastPathComponent()
        let names = ["cover.jpg","folder.jpg","front.jpg","cover.png","folder.png","cover.jpeg","front.png","cover.heic"]
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for wanted in names {
                guard let name = contents.first(where: { $0.lowercased() == wanted }) else { continue }
                let url = dir.appendingPathComponent(name)
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) < 32_000_000 else { continue }
                if let data = readCover(url), let image = thumbnail(data, edge: edge) { return image }
            }
        }
        if preferEmbedded { return nil }
        return await embedded(tracks, root: root, edge: edge)
    }

    private func embedded(_ tracks: [Track], root: MusicRoot, edge: Int) async -> UIImage? {
        for song in tracks.prefix(3) {
            if Task.isCancelled { return nil }
            if let image = await inside(root.file(song), edge: edge) { return image }
        }
        return nil
    }
    /// The cover kept inside a song's own file. A damaged file can hang, so it only gets so long.
    private func inside(_ file: URL, edge: Int) async -> UIImage? {
        await FirstAnswer.within(20) { await Self.picture(file, edge: edge) }
    }
    private static func picture(_ file: URL, edge: Int) async -> UIImage? {
        guard let meta = try? await AVURLAsset(url: file).load(.commonMetadata) else { return nil }
        for item in meta where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), let image = thumbnail(data, edge: edge) { return image }
        }
        return nil
    }
    private func token(_ first: Track, root: MusicRoot, stamp: Date, edge: Int, preferEmbedded: Bool) -> String {
        let part = root.part(of: first)
        return "\(part?.folder.key ?? root.key)|\((part?.date ?? stamp).timeIntervalSince1970)|\(first.revision)|\(edge)" + (preferEmbedded ? "|tag" : "")
    }
    private func saved(_ token: String) -> URL {
        cache.appendingPathComponent(SHA256.hash(data: Data(token.utf8)).map { String(format:"%02x",$0) }.joined() + ".jpg")
    }
    /// Saves an album's cover for later, unless that's been done.
    func prepare(_ tracks: [Track], root: MusicRoot, stamp: Date, preferEmbedded: Bool) async {
        guard let first = tracks.first else { return }
        let token = self.token(first, root: root, stamp: stamp, edge: 360, preferEmbedded: preferEmbedded)
        if absent.contains(token) || FileManager.default.fileExists(atPath: saved(token).path) { return }
        _ = await load(tracks, root: root, stamp: stamp, preferEmbedded: preferEmbedded)
    }
    func load(_ tracks: [Track], root: MusicRoot, stamp: Date, large: Bool = false, preferEmbedded: Bool = false) async -> UIImage? {
        guard let first = tracks.first else { return nil }
        let edge = large ? 900 : 360
        let token = self.token(first, root: root, stamp: stamp, edge: edge, preferEmbedded: preferEmbedded)
        if let image = memory.object(forKey: token as NSString) { return image }
        if absent.contains(token) || Task.isCancelled { return nil }
        await acquire()
        defer { release() }
        guard !Task.isCancelled else { return nil }
        if let hit = memory.object(forKey: token as NSString) { return hit }
        let file = saved(token)
        let image: UIImage?
        if let data = try? Data(contentsOf: file), let cached = thumbnail(data, edge: edge) {
            image = cached
        } else {
            if root.mac, large, let place = root.readable(first), let own = await inside(place, edge: edge) {
                // The song is already on this iPhone, and its cover came with it.
                image = own
            } else if root.mac {
                // Not having reached the Mac isn't the same as there being no cover, so that isn't remembered.
                if let answer = try? await MacLink.cover(root.file(first).path, large: large) { image = thumbnail(answer, edge: edge) }
                else if let place = root.readable(first), let own = await inside(place, edge: edge) { image = own }
                else { return nil }
            } else { image = await find(tracks, root: root, edge: edge, preferEmbedded: preferEmbedded) }
            if let jpeg = image?.jpegData(compressionQuality: 0.82) {
                try? jpeg.write(to: file, options: .atomic)
                writes += 1
                if writes == 1 || writes % 128 == 0 { trimCovers() }
            }
        }
        if let image {
            memory.setObject(image, forKey: token as NSString, cost: edge*edge*4)
        } else if !Task.isCancelled { absent.insert(token) }
        return image
    }
    func tags(_ track: Track, root: MusicRoot) async -> Tags {
        if root.mac { return root.names[track.path] ?? Tags() }
        let asset = AVURLAsset(url: root.file(track))
        var tags = Tags()
        guard let items = try? await asset.load(.commonMetadata) else { return tags }
        for item in items {
            if item.commonKey == .commonKeyTitle { tags.title = try? await item.load(.stringValue) }
            if item.commonKey == .commonKeyArtist { tags.artist = try? await item.load(.stringValue) }
            if item.commonKey == .commonKeyAlbumName { tags.album = try? await item.load(.stringValue) }
        }
        return tags
    }
}
