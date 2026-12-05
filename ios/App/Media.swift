import AVFoundation
import AVKit
import SwiftUI
import UIKit

enum Media {
    /// How long the video really is: what YouTube said, else the shorter of the two files.
    /// (A file can claim to be longer than it is, which used to double the length.)
    static func realLength(_ v: Video, files: [Double]) -> Double {
        let known = files.filter { $0.isFinite && $0 > 0 }
        if v.duration > 0 { return known.isEmpty ? v.duration : min(v.duration, known.max()!) }
        return known.min() ?? 0
    }

    /// Picture and sound are saved as two files; this joins them for playback,
    /// cut to the video's real length.
    static func asset(for v: Video) async throws -> AVAsset {
        let dir = Store.dir(v.id)
        let videoAsset = AVURLAsset(url: dir.appendingPathComponent(v.videoFile))
        guard let audioFile = v.audioFile else { return videoAsset }
        let audioAsset = AVURLAsset(url: dir.appendingPathComponent(audioFile))

        let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first
        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first
        let vRange = try await videoTrack?.load(.timeRange)
        let aRange = try await audioTrack?.load(.timeRange)
        let vLen = vRange?.duration.seconds ?? 0
        let aLen = aRange?.duration.seconds ?? 0
        let real = realLength(v, files: [vLen, aLen])
        let cap = real > 0 ? CMTime(seconds: real, preferredTimescale: 600) : CMTime.positiveInfinity

        let comp = AVMutableComposition()
        if let vt = videoTrack, var range = vRange,
           let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            if CMTimeCompare(range.duration, cap) > 0 { range.duration = cap }
            try ct.insertTimeRange(range, of: vt, at: .zero)
            ct.preferredTransform = try await vt.load(.preferredTransform)
        }
        if let at = audioTrack, var range = aRange,
           let ct = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            if CMTimeCompare(range.duration, cap) > 0 { range.duration = cap }
            try ct.insertTimeRange(range, of: at, at: .zero)
        }
        if real > 0, comp.duration.seconds > real + 0.25 {
            comp.removeTimeRange(CMTimeRange(start: cap, end: comp.duration))
        }
        return comp
    }

    /// Makes one normal MP4 (picture + sound) in a temporary folder, for sending to someone.
    static func exportForSharing(_ v: Video) async throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cleaned = v.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined()
        let name = String(cleaned.trimmingCharacters(in: .whitespaces).prefix(60))
        let out = dir.appendingPathComponent((name.isEmpty ? v.id : name) + ".mp4")

        if v.audioFile == nil {
            try fm.copyItem(at: Store.dir(v.id).appendingPathComponent(v.videoFile), to: out)
            return out
        }
        let asset = try await asset(for: v)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw DlError("Couldn't prepare this video")
        }
        if #available(iOS 18.0, *) {
            try await export.export(to: out, as: .mp4)
        } else {
            export.outputURL = out
            export.outputFileType = .mp4
            await export.export()
            if export.status != .completed { throw export.error ?? DlError("Couldn't prepare this video") }
        }
        return out
    }
}

/// Shares a downloaded video as a file (AirDrop, Messages, WhatsApp, Save to Files…).
@MainActor
final class Sharer: ObservableObject {
    struct File: Identifiable {
        let id = UUID()
        let url: URL
    }

    static let shared = Sharer()
    @Published var preparing = false
    @Published var file: File?

    func share(_ v: Video) {
        guard !preparing else { return }
        preparing = true
        Task {
            do {
                file = File(url: try await Media.exportForSharing(v))
            } catch {
                Downloader.shared.show("Couldn't prepare this video for sharing")
            }
            preparing = false
        }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Local images

enum ImageCache {
    static let cache = NSCache<NSURL, UIImage>()

    static func image(_ url: URL) -> UIImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let i = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(i, forKey: url as NSURL)
        return i
    }
}

struct LocalImage: View {
    let url: URL
    var body: some View {
        if let img = ImageCache.image(url) {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            Rectangle().fill(Color(.secondarySystemFill))
        }
    }
}
