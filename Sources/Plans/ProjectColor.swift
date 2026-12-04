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
///   2. **Visually distinct from the status palette.** The status glance palette
///      (`TaskStatus.glanceColor`) owns gray/teal/amber/blue/pink/green; these
///      project hues are chosen to read as a separate family so a project pill is
///      never confused with a status pill. They are drawn from the Gruvbox
///      "bright" accents plus a few extras, deliberately spread around the wheel.
///
/// `color(forPath:)` / `paletteIndex(forPath:)` are PURE static functions so the
/// mapping is unit-testable without constructing any view (and without comparing
/// SwiftUI `Color` equality — tests assert on the integer index instead).
enum ProjectColor {
    /// The curated project palette (index → hex → name / rationale). Chosen to be
    /// mutually distinguishable AND distinct from the status palette
    /// (`TaskStatus.glanceColor`). Ten hues spread around the wheel so even a
    /// machine with many registered projects gets good separation.
    ///
    ///   0 → 0xb16286 → purple/magenta (Gruvbox bright purple; away from status pink)
    ///   1 → 0xd65d0e → burnt orange    (warm, distinct from status amber 0xfabd2f)
    ///   2 → 0x689d6a → sea green       (muted green; cooler than status 0x8ec07c)
    ///   3 → 0x7c6f64 → warm taupe       (neutral-but-warm; distinct from status gray)
    ///   4 → 0x076678 → deep cyan        (dark teal; distinct from status 0x83a598/0x458588)
    ///   5 → 0xaf3a03 → rust red         (deep warm red; distinct from alarm 0xcc6666)
    ///   6 → 0x8f3f71 → plum             (deep magenta, between purple and red)
    ///   7 → 0x427b58 → forest green     (darker green accent; distinct from sea green)
    ///   8 → 0xb57614 → ochre/gold       (brownish gold; distinct from bright amber)
    ///   9 → 0x3c6ab3 → indigo/blue      (saturated blue; distinct from status blue 0x458588)
    static let palette: [Color] = [
        Color(hex: 0xb16286),
        Color(hex: 0xd65d0e),
        Color(hex: 0x689d6a),
        Color(hex: 0x7c6f64),
        Color(hex: 0x076678),
        Color(hex: 0xaf3a03),
        Color(hex: 0x8f3f71),
        Color(hex: 0x427b58),
        Color(hex: 0xb57614),
        Color(hex: 0x3c6ab3),
    ]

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

    /// The stable project color for a project `path`. Deterministic across
    /// launches; a thin wrapper over `paletteIndex(forPath:)` + `palette`.
    static func color(forPath path: String) -> Color {
        palette[paletteIndex(forPath: path)]
    }
}

/// A reusable, measurement-free colored pill identifying a project (#138),
/// mirroring the status-pill idiom in `PlanDetailView` (capsule with a
/// `color.opacity(0.15)` fill and colored text). Takes the project `name` (the
/// display label, e.g. the titleized folder) and the stable `path` (the color
/// seed — `ProjectTasks.projectPath`), so the color stays fixed to a project
/// regardless of how its name renders.
///
/// Deliberately does NOT measure its own size (no `GeometryReader` size
/// feedback) — see the #096 layout-loop history. It truncates the name with a
/// tail ellipsis and a single line so it stays compact in dense lists.
struct ProjectPill: View {
    let name: String
    let path: String

    private var color: Color { ProjectColor.color(forPath: path) }

    var body: some View {
        Text(name)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}
