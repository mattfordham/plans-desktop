import Foundation
import os
import SwiftUI

private let usageLog = Logger(subsystem: "com.plans.desktop", category: "WeeklyUsage")

/// The claude.ai plan's weekly usage window, as reported by the bundled
/// `work-task/usage.js` probe (the same numbers as Claude Code's `/usage`).
struct WeeklyUsage: Equatable, Sendable {
    /// Percent of the weekly window used, 0–100 (can exceed 100).
    var usedPercent: Double
    /// When the weekly window resets, if the server said.
    var resetsAt: Date?

    enum Severity: Equatable { case normal, warning, critical }

    /// Whole percent of the week still available, clamped to 0…100.
    var remainingPercent: Int {
        Int((100 - usedPercent).rounded()).clamped(to: 0...100)
    }

    /// 0…1 share of the week still available, for the gauge.
    var remainingFraction: Double {
        ((100 - usedPercent) / 100).clamped(to: 0...1)
    }

    /// Mirrors the server's usage meter: warning from 75% used, critical from 90%.
    var severity: Severity {
        if usedPercent >= 90 { return .critical }
        if usedPercent >= 75 { return .warning }
        return .normal
    }

    var remainingLabel: String { "\(remainingPercent)% left" }

    /// "Resets Fri" when more than a day away, "Resets in 6h" within a day,
    /// "Resets in <1h" within the hour; `nil` without a (future) reset time.
    func resetLabel(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let seconds = resetsAt.timeIntervalSince(now)
        if seconds < 3600 { return "Resets in <1h" }
        if seconds < 24 * 3600 { return "Resets in \(Int((seconds / 3600).rounded()))h" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.setLocalizedDateFormatFromTemplate("EEE")
        return "Resets \(formatter.string(from: resetsAt))"
    }

    // MARK: Parsing the probe's output

    private struct Report: Decodable {
        let kind: String
        let available: Bool?
        let utilization: Double?
        let resetsAt: String?
    }

    /// Parses one NDJSON line. `nil` for errors, unavailable limits, or noise.
    static func parse(line: String) -> WeeklyUsage? {
        guard let data = line.data(using: .utf8),
              let report = try? JSONDecoder().decode(Report.self, from: data),
              report.kind == "usage", report.available == true,
              let used = report.utilization
        else { return nil }
        return WeeklyUsage(usedPercent: used, resetsAt: report.resetsAt.flatMap(parseDate))
    }

    /// Parses the probe's whole stdout, taking the last usage line.
    static func parse(output: String) -> WeeklyUsage? {
        output.split(whereSeparator: \.isNewline).reversed()
            .lazy.compactMap { parse(line: String($0)) }.first
    }

    private static func parseDate(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// Keeps `weekly` fresh by running the bundled `usage.js` probe in the
/// background: at launch, every few minutes, and after any run finishes. A
/// check sends no prompt, so it costs no usage. Failures keep the last value.
@MainActor
@Observable
final class UsageMonitor {
    private(set) var weekly: WeeklyUsage?
    private(set) var lastChecked: Date?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isChecking = false

    static let interval: TimeInterval = 5 * 60

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        guard !isChecking else { return }
        guard let scriptURL = Bundle.main.url(
            forResource: "usage", withExtension: "js", subdirectory: "work-task")
        else { return } // expected under `swift test` / dev runs
        isChecking = true
        _Concurrency.Task { [weak self] in
            let result = await _Concurrency.Task.detached { Self.runProbe(scriptURL: scriptURL) }.value
            guard let self else { return }
            self.isChecking = false
            if let result {
                self.weekly = result
                self.lastChecked = Date()
            }
        }
    }

    /// Runs `node usage.js` and parses its stdout. Blocking; call off-main.
    private nonisolated static func runProbe(scriptURL: URL) -> WeeklyUsage? {
        guard let env = TaskRun.resolveLoginEnvironment(), let nodePath = env.nodePath else {
            usageLog.error("usage check skipped: could not locate node")
            return nil
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodePath)
        proc.arguments = [scriptURL.path]
        proc.environment = TaskRun.buildChildEnvironment(
            base: ProcessInfo.processInfo.environment, loginPath: env.path, nodePath: nodePath)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            usageLog.error("usage check failed to launch: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // usage.js enforces its own timeout, so reading to EOF is bounded.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        let usage = WeeklyUsage.parse(output: output)
        if usage == nil {
            usageLog.notice("usage check returned no weekly usage: \(output, privacy: .public)")
        }
        return usage
    }
}

extension WeeklyUsage.Severity {
    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

/// Compact "78% left · Resets Fri" readout with a small remaining-share gauge,
/// shared by the browser toolbar and the menu bar panel.
struct WeeklyUsageView: View {
    @Environment(UsageMonitor.self) private var monitor

    var body: some View {
        if let usage = monitor.weekly {
            // The text takes its font from the caller (the menu panel's own
            // size, the toolbar's caption); the gauge stays small regardless.
            HStack(spacing: 7) {
                Gauge(value: usage.remainingFraction) { EmptyView() }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(usage.severity.color)
                    .scaleEffect(0.26)
                    .frame(width: 13, height: 13)
                Text(usage.remainingLabel)
                    .monospacedDigit()
                if let reset = usage.resetLabel() {
                    Text("· \(reset)")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            .help(helpText(usage))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Claude weekly usage: \(usage.remainingLabel)")
        }
    }

    private func helpText(_ usage: WeeklyUsage) -> String {
        var text = "Claude weekly usage: \(Int(usage.usedPercent.rounded()))% used"
        if let resetsAt = usage.resetsAt {
            text += ", resets \(resetsAt.formatted(date: .abbreviated, time: .shortened))"
        }
        if let checked = monitor.lastChecked {
            text += "\nChecked \(checked.formatted(date: .omitted, time: .shortened))"
        }
        return text
    }
}
