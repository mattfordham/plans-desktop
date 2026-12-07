import SwiftUI

/// Deterministic per-project color assignment and the reusable colored pill used
/// to distinguish projects in the sidebar and the "All projects" lists (#138).
///
/// A project's stable identity is its canonical registry `projectPath`
/// (`TaskParser.ProjectTasks.projectPath`), so the color is derived from that
/// path. Two hard requirements:
///
///   1. **Deterministic across process launches.** Swift's built-in
///      `hashValue`/`Hasher` is seeded randomly per launch, so the same project
///      would flip colors every time the app restarts. We therefore use an
///      explicit, fixed **FNV-1a (32-bit)** hash of the path's UTF-8 bytes — a
///      well-known, seedless algorithm — and reduce it modulo the palette size.
///
///   2. **Legible as text on dark surfaces.** The hue is used for the pill's
///      TEXT as well as its tint, so every entry is a bright accent that clears
///      WCAG AA (4.5:1) on the app's dark sidebar/list backgrounds (asserted in
///      `ProjectColorTests`). Hues are spread around the wheel so neighbours
///      stay tellable apart.
///
/// `color(forPath:)` / `paletteIndex(forPath:)` are PURE static functions so the
/// mapping is unit-testable without constructing any view (and without comparing
/// SwiftUI `Color` equality — tests assert on the integer index instead).
enum ProjectColor {
    /// The curated project palette as sRGB hex values (index → hue). Ten bright
    /// accents spread around the wheel so even a machine with many registered
    /// projects gets good separation.
    private static let entries: [(name: String, hex: UInt32)] = [
        ("Lavender", 0xc79bf0),
        ("Orange", 0xfe8019),
        ("Mint", 0x6fd3b0),
        ("Sand", 0xd5c4a1),
        ("Cyan", 0x5fc8e8),
        ("Coral", 0xff7b6b),
        ("Magenta", 0xe07bd0),
        ("Lime", 0xb8cc3a),
        ("Gold", 0xe5b567),
        ("Blue", 0x5a9bf0),
    ]

    static let paletteHex: [UInt32] = entries.map(\.hex)

    /// Display names for the sidebar colour picker, index-aligned with `palette`.
    static let paletteNames: [String] = entries.map(\.name)

    static let palette: [Color] = paletteHex.map { Color(hex: $0) }

    /// The number of hues in the palette. Used as the modulus when reducing the
    /// hash to an index, and exposed so tests can assert the palette size (≥ 8)
    /// and recompute the expected index without reaching into `palette` directly.
    static var paletteCount: Int { palette.count }

    /// The stable palette index for a project `path`, via a seedless FNV-1a
    /// 32-bit hash of the path's UTF-8 bytes reduced modulo `paletteCount`.
    ///
    /// Pure and deterministic across process launches (no `Hasher`). Exposed for
    /// unit tests, which assert on this integer rather than on `Color` equality.
    static func paletteIndex(forPath path: String) -> Int {
        // FNV-1a (32-bit): offset basis 0x811c9dc5, prime 0x01000193.
        var hash: UInt32 = 0x811c_9dc5
        for byte in path.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return Int(hash % UInt32(paletteCount))
    }

    /// The palette index for `path` honouring the user's per-project choices
    /// (`PlansStore.projectColorOverrides`, path → palette index). A missing or
    /// out-of-range override falls back to the hashed index.
    static func paletteIndex(forPath path: String, overrides: [String: Int]) -> Int {
        if let chosen = overrides[path], palette.indices.contains(chosen) {
            return chosen
        }
        return paletteIndex(forPath: path)
    }

    /// The project color for `path`: the user's chosen hue when one is set,
    /// otherwise the stable hashed hue.
    static func color(forPath path: String, overrides: [String: Int] = [:]) -> Color {
        palette[paletteIndex(forPath: path, overrides: overrides)]
    }
}

/// A reusable, measurement-free colored pill identifying a project (#138): a
/// softly rounded rectangle tinted with the project hue, with the name in that
/// hue. Takes the project `name` (the display label, e.g. the titleized folder)
/// and the stable `path` (the color seed — `ProjectTasks.projectPath`), so the
/// color stays fixed to a project regardless of how its name renders.
///
/// The palette is tuned for dark surfaces; in light mode the text is darkened
/// toward black so it stays readable on the pale tint.
///
/// Deliberately does NOT measure its own size (no `GeometryReader` size
/// feedback) — see the #096 layout-loop history. It truncates the name with a
/// tail ellipsis and a single line so it stays compact in dense lists.
struct ProjectPill: View {
    let name: String
    let path: String

    @Environment(\.colorScheme) private var colorScheme
    /// `.increased` while the enclosing list row is selected (emphasized blue
    /// highlight). A translucent tint turns muddy there, so the pill goes solid.
    @Environment(\.backgroundProminence) private var backgroundProminence

    @Environment(PlansStore.self) private var store

    private var color: Color {
        ProjectColor.color(forPath: path, overrides: store.projectColorOverrides)
    }
    private var isOnSelection: Bool { backgroundProminence == .increased }

    private var textColor: Color {
        if isOnSelection { return .black.opacity(0.85) }
        return colorScheme == .dark ? color : color.mix(with: .black, by: 0.55)
    }

    private var fillColor: Color {
        if isOnSelection { return color }
        return color.opacity(colorScheme == .dark ? 0.18 : 0.28)
    }

    var body: some View {
        Text(name)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                fillColor,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
    }
}
