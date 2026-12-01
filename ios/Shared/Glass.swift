import SwiftUI

// MARK: - Glass look (iOS 26 Liquid Glass, with a frosted fallback on older systems)

extension View {
    /// A light glass background in `shape`. Kept subtle on purpose.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Self.makeGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background(shape.fill(.ultraThinMaterial))
                .background(shape.fill((tint ?? .clear).opacity(0.35)))
                .overlay(
                    shape.stroke(
                        LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.08)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
        }
    }

    @available(iOS 26.0, *)
    private static func makeGlass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }

    /// The main call-to-action button style.
    @ViewBuilder
    func prominentGlassButton() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func glassButton() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// Soft lift for thumbnails, so cards feel a little 3D without being loud.
    func lifted(_ radius: CGFloat = 12) -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.0)],
                                       startPoint: .top, endPoint: .center),
                        lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }
}

/// Capsule button with icon + label, like YouTube's action row, in glass.
struct GlassPill: View {
    var title: String
    var systemImage: String
    var tint: Color? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glass(Capsule(), tint: tint, interactive: true)
    }
}

/// Filter chip ("All", playlist names).
struct GlassChip: View {
    var title: String
    var selected: Bool
    var action: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(selected ? p.chipOnText : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(selected ? Capsule().fill(p.chipOn) : nil)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glass(Capsule(), interactive: true)
    }
}

/// Small glass badge used on thumbnails (duration, "12 videos").
struct GlassBadge: View {
    var text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption.weight(.semibold).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .glass(RoundedRectangle(cornerRadius: 6, style: .continuous), tint: .black.opacity(0.55))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Formatting

enum Fmt {
    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        guard s > 0 else { return "" }
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func views(_ n: Int) -> String {
        guard n > 0 else { return "" }
        return compact(n) + (n == 1 ? " view" : " views")
    }

    static func compact(_ n: Int) -> String {
        let d = Double(n)
        switch d {
        case 1_000_000_000...: return trim(d / 1_000_000_000) + "B"
        case 1_000_000...: return trim(d / 1_000_000) + "M"
        case 1_000...: return trim(d / 1_000) + "K"
        default: return String(n)
        }
    }

    private static func trim(_ v: Double) -> String {
        v < 10 ? String(format: "%.1f", v).replacingOccurrences(of: ".0", with: "") : String(Int(v))
    }

    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

// MARK: - Themes

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct Palette {
    /// Page background (nil = the system's).
    var bg: Color?
    var card: Color
    var fill: Color
    var stack1: Color
    var stack2: Color
    var accent: Color
    var chipOn: Color
    var chipOnText: Color
    /// Sheet background (nil = the system's glass).
    var sheet: Color? = nil

    var page: Color { bg ?? Color(.systemBackground) }

    static let system = Palette(
        bg: nil, card: Color(.secondarySystemBackground), fill: Color(.secondarySystemFill),
        stack1: Color(.systemGray3), stack2: Color(.systemGray2), accent: .red,
        chipOn: .primary, chipOnText: Color(.systemBackground))
}

enum AppTheme: String, CaseIterable, Identifiable {
    case dark, white, pink
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "Dark"
        case .white: return "White"
        case .pink: return "Light Pink"
        }
    }

    var scheme: ColorScheme { self == .dark ? .dark : .light }

    var palette: Palette {
        switch self {
        case .dark:
            return Palette(bg: Color(hex: 0x0F0F0F), card: Color(hex: 0x222222), fill: Color(hex: 0x272727),
                           stack1: Color(hex: 0x606060), stack2: Color(hex: 0x3D3D3D), accent: Color(hex: 0xFF0033),
                           chipOn: Color(hex: 0xF1F1F1), chipOnText: Color(hex: 0x0F0F0F))
        case .white:
            return Palette(bg: .white, card: Color(hex: 0xF2F2F2), fill: Color(hex: 0xE5E5E5),
                           stack1: Color(hex: 0xB4B4B4), stack2: Color(hex: 0xD6D6D6), accent: Color(hex: 0xFF0033),
                           chipOn: Color(hex: 0x0F0F0F), chipOnText: .white)
        case .pink:
            return Palette(bg: Color(hex: 0xFFF0F5), card: Color(hex: 0xFFE3EE), fill: Color(hex: 0xFFD6E6),
                           stack1: Color(hex: 0xF4A6C6), stack2: Color(hex: 0xF9C9DC), accent: Color(hex: 0xE0457B),
                           chipOn: Color(hex: 0xE0457B), chipOnText: .white, sheet: Color(hex: 0xFFF0F5))
        }
    }

    /// Colours for the little preview dot in Settings.
    var swatch: (Color, Color) {
        switch self {
        case .dark: return (Color(hex: 0x0F0F0F), Color(hex: 0xFF0033))
        case .white: return (.white, Color(hex: 0xFF0033))
        case .pink: return (Color(hex: 0xFFE3EE), Color(hex: 0xE0457B))
        }
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.system
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension View {
    /// Gives a sheet the theme's background when the theme has one.
    @ViewBuilder
    func themedSheet(_ p: Palette) -> some View {
        if let s = p.sheet { self.presentationBackground(s) } else { self }
    }
}
