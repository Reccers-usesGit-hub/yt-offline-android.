import Foundation
import SwiftUI

struct PlaylistRef: Codable, Hashable {
    var id: String
    var title: String
    var index: Int
}

struct Video: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var channel: String
    var subs: String
    var duration: Double
    var views: Int
    var publishedText: String
    var description: String
    var likes: String
    var height: Int
    var size: Int64
    var savedAt: Date
    var playlists: [PlaylistRef]
    var videoFile: String
    var audioFile: String?
    /// "like", "dislike" or nil.
    var rating: String?
    /// Saved subtitle files (nil for downloads made before subtitles existed).
    var subtitles: [SubTrack]? = nil
}

/// Reads old saved data even when newer versions of the app add or drop fields, so
/// installing an update never loses the list of downloads.
extension Video {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? id
        channel = (try? c.decodeIfPresent(String.self, forKey: .channel)) ?? ""
        subs = (try? c.decodeIfPresent(String.self, forKey: .subs)) ?? ""
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0
        views = (try? c.decodeIfPresent(Int.self, forKey: .views)) ?? 0
        publishedText = (try? c.decodeIfPresent(String.self, forKey: .publishedText)) ?? ""
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        likes = (try? c.decodeIfPresent(String.self, forKey: .likes)) ?? ""
        height = (try? c.decodeIfPresent(Int.self, forKey: .height)) ?? 0
        size = (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? 0
        savedAt = (try? c.decodeIfPresent(Date.self, forKey: .savedAt)) ?? Date()
        playlists = (try? c.decodeIfPresent([PlaylistRef].self, forKey: .playlists)) ?? []
        videoFile = (try? c.decodeIfPresent(String.self, forKey: .videoFile)) ?? "video.mp4"
        audioFile = try? c.decodeIfPresent(String.self, forKey: .audioFile)
        rating = try? c.decodeIfPresent(String.self, forKey: .rating)
        subtitles = try? c.decodeIfPresent([SubTrack].self, forKey: .subtitles)
    }
}

private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from d: Decoder) throws { value = try? T(from: d) }
}

/// Everything is kept in the app's private Application Support folder. It doesn't
/// show up in the Files app or Photos, isn't backed up to iCloud, and is removed
/// if you delete the app.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var videos: [Video] = []
    @Published private(set) var positions: [String: Double] = [:]

    let root: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("offline", isDirectory: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("videos"), withIntermediateDirectories: true)
        var r = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? r.setResourceValues(values)
        load()
    }

    nonisolated static func dir(_ id: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("offline/videos/\(id)", isDirectory: true)
    }

    func get(_ id: String) -> Video? { videos.first { $0.id == id } }
    func has(_ id: String) -> Bool { get(id) != nil }

    func put(_ v: Video) {
        videos.removeAll { $0.id == v.id }
        videos.append(v)
        saveVideos()
    }

    func update(_ id: String, _ change: (inout Video) -> Void) {
        guard let i = videos.firstIndex(where: { $0.id == id }) else { return }
        change(&videos[i])
        saveVideos()
    }

    func remove(_ ids: [String]) {
        for id in ids { try? FileManager.default.removeItem(at: Self.dir(id)) }
        videos.removeAll { ids.contains($0.id) }
        for id in ids { positions[id] = nil }
        saveVideos()
        savePositions()
    }

    func addToPlaylist(_ id: String, _ ref: PlaylistRef) {
        update(id) { v in
            v.playlists.removeAll { $0.id == ref.id }
            v.playlists.append(ref)
        }
    }

    func removeFromPlaylist(_ id: String, _ listID: String) {
        update(id) { $0.playlists.removeAll { $0.id == listID } }
    }

    func position(_ id: String) -> Double { positions[id] ?? 0 }

    func setPosition(_ id: String, _ seconds: Double, duration: Double) {
        let finished = duration > 0 && seconds >= duration - 8
        positions[id] = (seconds <= 3 || finished) ? nil : seconds
        savePositions()
    }

    /// 0...1 watched fraction for the red bar under thumbnails.
    func watched(_ v: Video) -> Double {
        guard let p = positions[v.id], v.duration > 0 else { return 0 }
        return min(1, p / v.duration)
    }

    var usedBytes: Int64 { videos.reduce(0) { $0 + $1.size } }

    var freeBytes: Int64 {
        let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: files

    private var videosFile: URL { root.appendingPathComponent("downloads.json") }
    private var videosBackup: URL { root.appendingPathComponent("downloads.backup.json") }
    private var positionsFile: URL { root.appendingPathComponent("positions.json") }

    private func load() {
        let dec = JSONDecoder()
        // Read each video on its own, so one odd entry can't hide the rest. If the main file
        // can't be read at all, use the copy kept from the last launch.
        for url in [videosFile, videosBackup] {
            if let d = try? Data(contentsOf: url), let list = try? dec.decode([Lossy<Video>].self, from: d) {
                videos = list.compactMap(\.value)
                break
            }
        }
        if !videos.isEmpty, let d = try? JSONEncoder().encode(videos) { try? d.write(to: videosBackup, options: .atomic) }
        if let d = try? Data(contentsOf: positionsFile), let p = try? dec.decode([String: Double].self, from: d) { positions = p }
    }

    private func saveVideos() {
        if let d = try? JSONEncoder().encode(videos) { try? d.write(to: videosFile, options: .atomic) }
    }

    private func savePositions() {
        if let d = try? JSONEncoder().encode(positions) { try? d.write(to: positionsFile, options: .atomic) }
    }
}
