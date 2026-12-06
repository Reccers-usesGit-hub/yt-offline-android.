import SwiftUI
import UIKit

/// Looks for a newer build on the project's GitHub releases.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle, checking, upToDate, failed
        case available(version: String, url: URL)
    }

    @Published private(set) var state: State = .idle
    private var lastCheck: Date?

    private static let api = URL(string: "https://api.github.com/repos/Reccers-usesGit-hub/yt-offline-android./releases?per_page=30")!

    var hasUpdate: Bool { if case .available = state { return true } else { return false } }

    /// Build number of the installed app (the release tag is `ios-<build>`).
    private var installed: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    /// Quietly checks at most once an hour (used when the app opens).
    func checkIfDue() {
        if let t = lastCheck, Date().timeIntervalSince(t) < 3600 { return }
        Task { await check() }
    }

    func check() async {
        if state == .checking { return }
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

    func install() {
        if case let .available(_, url) = state { UIApplication.shared.open(url) }
    }
}
