import SwiftUI
import UIKit

/// Looks for a newer build on the project's GitHub releases.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle, checking, upToDate, failed
        case available(version: String, url: URL)
        case downloading(version: String, percent: Int)
    }

    @Published private(set) var state: State = .idle
    /// The downloaded .ipa, shown in the share sheet so you can send it straight to your signing app.
    @Published var file: Sharer.File?
    private var lastCheck: Date?

    private static let api = URL(string: "https://api.github.com/repos/Reccers-usesGit-hub/yt-offline-android./releases?per_page=30")!

    var hasUpdate: Bool {
        switch state {
        case .available, .downloading: return true
        default: return false
        }
    }

    /// Build number of the installed app (the release tag is `ios-<build>`).
    private var installed: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    /// Quietly checks at most once an hour (used when the app opens).
    func checkIfDue() {
        if let t = lastCheck, Date().timeIntervalSince(t) < 3600 { return }
        Task { await check() }
    }

    func check() async {
        if state == .checking { return }
        if case .downloading = state { return }
        state = .checking
        lastCheck = Date()
        do {
            var req = URLRequest(url: Self.api)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 15
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw DlError("bad reply") }

            // Newest iOS build: tags look like ios-12.
            var best: (n: Int, assets: [[String: Any]])?
            for r in list {
                guard let tag = r["tag_name"] as? String, tag.hasPrefix("ios-"), let n = Int(tag.dropFirst(4)),
                      (r["draft"] as? Bool) != true else { continue }
                if n > (best?.n ?? 0) { best = (n, r["assets"] as? [[String: Any]] ?? []) }
            }
            guard let best, best.n > installed else { state = .upToDate; return }

            // Same flavour as this install: with or without the Share extension.
            let hasShare = Bundle.main.builtInPlugInsURL.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }?.isEmpty == false
            let ipas = best.assets.compactMap { a -> (String, URL)? in
                guard let name = a["name"] as? String, name.hasSuffix(".ipa"),
                      let s = a["browser_download_url"] as? String, let u = URL(string: s) else { return nil }
                return (name, u)
            }
            guard let pick = ipas.first(where: { $0.0.contains("noshare") != hasShare }) ?? ipas.first else { state = .upToDate; return }
            state = .available(version: "1.0.\(best.n)", url: pick.1)
        } catch {
            state = .failed
        }
    }

    /// Downloads the new .ipa inside the app, then opens the share sheet with it.
    /// (iOS doesn't let an app install itself; your signing app has to sign it.)
    func install() {
        guard case let .available(version, url) = state else { return }
        state = .downloading(version: version, percent: 0)
        Task {
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("update", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(url.lastPathComponent)

                let (bytes, response) = try await URLSession.shared.bytes(from: url)
                let total = response.expectedContentLength
                FileManager.default.createFile(atPath: dest.path, contents: nil)
                let h = try FileHandle(forWritingTo: dest)
                var buf = Data()
                var done: Int64 = 0
                for try await b in bytes {
                    buf.append(b)
                    done += 1
                    if buf.count >= 256 * 1024 {
                        try h.write(contentsOf: buf); buf.removeAll(keepingCapacity: true)
                        if total > 0 { state = .downloading(version: version, percent: Int(done * 100 / total)) }
                    }
                }
                try h.write(contentsOf: buf)
                try h.close()
                state = .available(version: version, url: url)
                // "Open in…" lists the apps that can open an .ipa (your signing app), with the file already chosen.
                if !OpenIn.present(dest) { file = Sharer.File(url: dest) }
            } catch {
                state = .failed
            }
        }
    }
}


/// Shows iOS's "Open in…" menu for a file, so you can send it straight to the signing app.
@MainActor
enum OpenIn {
    private static var controller: UIDocumentInteractionController?

    static func present(_ url: URL) -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return false }
        while let next = top.presentedViewController { top = next }
        let c = UIDocumentInteractionController(url: url)
        c.uti = "com.apple.itunes.ipa"
        controller = c
        let b = top.view.bounds
        return c.presentOpenInMenu(from: CGRect(x: b.midX, y: b.midY, width: 1, height: 1), in: top.view, animated: true)
    }
}
