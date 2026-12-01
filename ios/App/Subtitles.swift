import AVKit
import UIKit

struct SubTrack: Codable, Hashable {
    var lang: String
    var name: String
    var file: String
    var auto: Bool

    var label: String { auto ? "\(name) (auto-generated)" : name }
}

struct Cue {
    let start: Double
    let end: Double
    let text: String
}

/// Reads YouTube's WebVTT files, including the auto-generated kind (which repeats each
/// line in the next cue and puts word timings inside the text).
enum VTT {
    static func parse(_ data: Data) -> [Cue] {
        guard let s = String(data: data, encoding: .utf8) else { return [] }
        var cues: [Cue] = []
        var lastLines: [String] = []
        let blocks = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let a = time(parts[0]), let b = time(parts[1].split(separator: " ").first.map(String.init) ?? "")
            else { continue }
            if b - a < 0.05 { continue }   // tiny hand-over cues in auto-generated tracks
            var text = lines[(ti + 1)...]
                .map(clean)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            // Auto-generated captions repeat the previous line on top: drop it.
            if text.count > 1 {
                let fresh = text.filter { !lastLines.contains($0) }
                if !fresh.isEmpty { text = fresh }
            }
            guard !text.isEmpty else { continue }
            lastLines = text
            cues.append(Cue(start: a, end: b, text: text.joined(separator: "\n")))
        }
        return cues
    }

    private static func time(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: ":").map(String.init)
        guard !parts.isEmpty, let last = Double(parts.last!.replacingOccurrences(of: ",", with: ".")) else { return nil }
        var total = last
        var mult = 60.0
        for p in parts.dropLast().reversed() {
            guard let n = Double(p) else { return nil }
            total += n * mult
            mult *= 60
        }
        return total
    }

    private static func clean(_ line: String) -> String {
        var s = line.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&#39;": "'", "&quot;": "\""] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The cue showing at `t` (cues are sorted by start time).
    static func cue(at t: Double, in cues: [Cue]) -> String? {
        var lo = 0, hi = cues.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        // A few cues can overlap; show the latest one that is still on screen.
        for j in stride(from: i, through: max(0, i - 3), by: -1) where cues[j].end > t {
            return cues[j].text
        }
        return nil
    }
}

/// White text on a soft dark box, like YouTube's captions.
final class SubtitleLabel: UILabel {
    private let inset = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)

    override init(frame: CGRect) {
        super.init(frame: frame)
        numberOfLines = 0
        textAlignment = .center
        textColor = .white
        backgroundColor = UIColor.black.withAlphaComponent(0.72)
        layer.cornerRadius = 6
        layer.masksToBounds = true
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }

    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines n: Int) -> CGRect {
        let r = super.textRect(forBounds: bounds.inset(by: inset), limitedToNumberOfLines: n)
        return r.inset(by: UIEdgeInsets(top: -inset.top, left: -inset.left, bottom: -inset.bottom, right: -inset.right))
    }

    func show(_ text: String?, height: CGFloat) {
        guard let text, !text.isEmpty else { isHidden = true; return }
        font = .systemFont(ofSize: max(14, min(28, height * 0.055)), weight: .medium)
        self.text = text
        isHidden = false
    }
}
