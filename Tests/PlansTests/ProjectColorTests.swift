import XCTest
import SwiftUI
@testable import Plans

/// Tests for `ProjectColor`, the deterministic per-project color assignment used
/// to distinguish projects in the sidebar and the "All projects" lists (#138).
///
/// A project's stable identity is its canonical registry `projectPath`, so the
/// color is derived from that path. The derivation MUST be deterministic across
/// calls and across process launches — Swift's built-in `hashValue`/`Hasher` is
/// randomly seeded per launch and is therefore BANNED here; the implementation
/// uses an explicit stable FNV-1a hash. These tests assert on the pure
/// `paletteIndex(forPath:)` (not SwiftUI `Color` equality, which is awkward),
/// plus the palette size and that distinct sample paths spread across the palette.
final class ProjectColorTests: XCTestCase {

    // MARK: - Determinism

    func testPaletteIndexIsDeterministicAcrossCalls() {
        let path = "/Users/example/Work/alpha"
        let first = ProjectColor.paletteIndex(forPath: path)
        let second = ProjectColor.paletteIndex(forPath: path)
        let third = ProjectColor.paletteIndex(forPath: path)
        XCTAssertEqual(first, second)
        XCTAssertEqual(second, third)
    }

    func testColorIsDeterministicAcrossCalls() {
        let path = "/Users/example/Work/beta"
        XCTAssertEqual(
            ProjectColor.color(forPath: path),
            ProjectColor.color(forPath: path)
        )
    }

    /// A single-character change in the path must (generally) change the
    /// derived index — guards against a degenerate hash that ignores most input.
    func testDifferentPathsCanProduceDifferentIndices() {
        let a = ProjectColor.paletteIndex(forPath: "/Users/example/Work/alpha")
        let b = ProjectColor.paletteIndex(forPath: "/Users/example/Work/alphb")
        XCTAssertNotEqual(a, b)
    }

    // MARK: - Stable (non-seeded) hashing

    /// FNV-1a is a fixed, well-known algorithm, so we can pin its output. This
    /// also proves the implementation is NOT using Swift's per-launch-seeded
    /// `Hasher` (which would give a different value each run and fail here).
    func testPaletteIndexMatchesPinnedFNV1a() {
        // Recompute FNV-1a (32-bit) over the UTF-8 bytes independently and mod
        // by the palette size, mirroring the implementation's contract.
        let path = "/Users/example/Work/pinned-sample"
        var hash: UInt32 = 0x811c_9dc5
        for byte in path.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let expected = Int(hash % UInt32(ProjectColor.paletteCount))
        XCTAssertEqual(ProjectColor.paletteIndex(forPath: path), expected)
    }

    func testIndexIsAlwaysWithinPaletteBounds() {
        let samples = [
            "",
            "/",
            "/Users/example/Work/alpha",
            "/Users/example/Work/beta",
            "/Users/example/Projects/some-very-long-project-name-here",
            "~/scratch",
            "/tmp/x",
        ]
        for path in samples {
            let index = ProjectColor.paletteIndex(forPath: path)
            XCTAssertGreaterThanOrEqual(index, 0)
            XCTAssertLessThan(index, ProjectColor.paletteCount)
        }
    }

    // MARK: - Palette size & spread

    func testPaletteHasAtLeastEightHues() {
        XCTAssertGreaterThanOrEqual(ProjectColor.paletteCount, 8)
    }

    func testPaletteCountMatchesPaletteArray() {
        XCTAssertEqual(ProjectColor.paletteCount, ProjectColor.palette.count)
    }

    /// Distinct sample paths should land on several different palette entries,
    /// not collapse onto one or two — the point of color-coding is to tell
    /// projects apart. We expect a healthy spread across the ~10-hue palette.
    func testDistinctPathsSpreadAcrossPalette() {
        let samples = (0..<40).map { "/Users/example/Work/project-\($0)" }
        let indices = Set(samples.map { ProjectColor.paletteIndex(forPath: $0) })
        XCTAssertGreaterThanOrEqual(
            indices.count, 5,
            "expected distinct paths to spread across at least 5 palette hues, got \(indices.count)"
        )
    }

    // MARK: - Legibility

    /// WCAG relative luminance of an sRGB hex.
    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
    }

    /// Every hue is used as pill TEXT on the app's dark surfaces, so each must
    /// clear WCAG AA (4.5:1) against a dark sidebar/list background.
    func testEveryPaletteHueIsLegibleOnDarkBackground() {
        let background = luminance(0x2d2d2d)
        for hex in ProjectColor.paletteHex {
            let ratio = (luminance(hex) + 0.05) / (background + 0.05)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                String(format: "0x%06x has contrast %.2f on a dark background", hex, ratio)
            )
        }
    }

    func testPaletteHuesAreUnique() {
        XCTAssertEqual(Set(ProjectColor.paletteHex).count, ProjectColor.paletteHex.count)
    }

    // MARK: - User overrides (sidebar colour picker)

    func testOverrideWinsOverHashedIndex() {
        let path = "/Users/example/Work/alpha"
        let hashed = ProjectColor.paletteIndex(forPath: path)
        let chosen = (hashed + 3) % ProjectColor.paletteCount
        XCTAssertEqual(ProjectColor.paletteIndex(forPath: path, overrides: [path: chosen]), chosen)
    }

    func testOverrideForAnotherProjectIsIgnored() {
        let path = "/Users/example/Work/alpha"
        XCTAssertEqual(
            ProjectColor.paletteIndex(forPath: path, overrides: ["/Users/example/Work/beta": 0]),
            ProjectColor.paletteIndex(forPath: path)
        )
    }

    /// A stale index (e.g. saved before the palette shrank) falls back to the
    /// hashed colour instead of crashing on an out-of-range subscript.
    func testOutOfRangeOverrideFallsBackToHash() {
        let path = "/Users/example/Work/alpha"
        let hashed = ProjectColor.paletteIndex(forPath: path)
        for stale in [-1, ProjectColor.paletteCount, 999] {
            XCTAssertEqual(ProjectColor.paletteIndex(forPath: path, overrides: [path: stale]), hashed)
        }
    }

    func testEveryPaletteHueHasAName() {
        XCTAssertEqual(ProjectColor.paletteNames.count, ProjectColor.paletteCount)
        XCTAssertEqual(Set(ProjectColor.paletteNames).count, ProjectColor.paletteCount)
    }
}
