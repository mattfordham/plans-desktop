import XCTest
@testable import Plans

final class WeeklyUsageTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    // MARK: parse

    func testParsesAnAvailableReportLine() throws {
        let line = #"{"kind":"usage","available":true,"utilization":21.7,"resetsAt":"2026-12-18T17:00:00.133248+00:00"}"#
        let usage = try XCTUnwrap(WeeklyUsage.parse(line: line))
        XCTAssertEqual(usage.usedPercent, 21.7, accuracy: 0.001)
        let expected = ISO8601DateFormatter().date(from: "2026-12-18T17:00:00Z")!
        XCTAssertEqual(try XCTUnwrap(usage.resetsAt).timeIntervalSince(expected), 0.133, accuracy: 0.001)
    }

    func testParsesAReportWithoutAResetTime() throws {
        let line = #"{"kind":"usage","available":true,"utilization":50,"resetsAt":null}"#
        let usage = try XCTUnwrap(WeeklyUsage.parse(line: line))
        XCTAssertNil(usage.resetsAt)
    }

    func testAnUnavailableReportParsesToNil() {
        let line = #"{"kind":"usage","available":false,"utilization":null,"resetsAt":null}"#
        XCTAssertNil(WeeklyUsage.parse(line: line))
    }

    func testAnErrorOrGarbageLineParsesToNil() {
        XCTAssertNil(WeeklyUsage.parse(line: #"{"kind":"error","message":"boom"}"#))
        XCTAssertNil(WeeklyUsage.parse(line: "not json"))
    }

    func testParsesTheLastUsageLineAmongNoise() throws {
        let output = "some warning\n" + #"{"kind":"usage","available":true,"utilization":40,"resetsAt":null}"# + "\n"
        XCTAssertEqual(try XCTUnwrap(WeeklyUsage.parse(output: output)).usedPercent, 40)
    }

    // MARK: remaining

    func testRemainingPercentIsTheRoundedComplement() {
        XCTAssertEqual(WeeklyUsage(usedPercent: 21.7, resetsAt: nil).remainingPercent, 78)
        XCTAssertEqual(WeeklyUsage(usedPercent: 0, resetsAt: nil).remainingPercent, 100)
    }

    func testRemainingPercentIsClampedToZeroWhenOverTheLimit() {
        XCTAssertEqual(WeeklyUsage(usedPercent: 104, resetsAt: nil).remainingPercent, 0)
    }

    func testRemainingFractionDrivesTheGauge() {
        XCTAssertEqual(WeeklyUsage(usedPercent: 25, resetsAt: nil).remainingFraction, 0.75, accuracy: 0.0001)
        XCTAssertEqual(WeeklyUsage(usedPercent: 150, resetsAt: nil).remainingFraction, 0)
    }

    // MARK: severity (mirrors the server meter: warning at 75% used, critical at 90%)

    func testSeverityFollowsTheServerMeterThresholds() {
        XCTAssertEqual(WeeklyUsage(usedPercent: 74.9, resetsAt: nil).severity, .normal)
        XCTAssertEqual(WeeklyUsage(usedPercent: 75, resetsAt: nil).severity, .warning)
        XCTAssertEqual(WeeklyUsage(usedPercent: 90, resetsAt: nil).severity, .critical)
    }

    // MARK: labels

    func testRemainingLabel() {
        XCTAssertEqual(WeeklyUsage(usedPercent: 21.7, resetsAt: nil).remainingLabel, "78% left")
    }

    func testResetLabelUsesTheWeekdayWhenMoreThanADayAway() {
        let now = ISO8601DateFormatter().date(from: "2026-12-15T05:00:00Z")!
        let reset = ISO8601DateFormatter().date(from: "2026-12-18T17:00:00Z")!
        let usage = WeeklyUsage(usedPercent: 20, resetsAt: reset)
        XCTAssertEqual(usage.resetLabel(now: now, calendar: utc), "Resets Fri")
    }

    func testResetLabelCountsHoursWithinADay() {
        let now = ISO8601DateFormatter().date(from: "2026-12-18T11:30:00Z")!
        let reset = ISO8601DateFormatter().date(from: "2026-12-18T17:00:00Z")!
        let usage = WeeklyUsage(usedPercent: 20, resetsAt: reset)
        XCTAssertEqual(usage.resetLabel(now: now, calendar: utc), "Resets in 6h")
    }

    func testResetLabelSaysSoonWithinAnHour() {
        let now = ISO8601DateFormatter().date(from: "2026-12-18T16:40:00Z")!
        let reset = ISO8601DateFormatter().date(from: "2026-12-18T17:00:00Z")!
        let usage = WeeklyUsage(usedPercent: 20, resetsAt: reset)
        XCTAssertEqual(usage.resetLabel(now: now, calendar: utc), "Resets in <1h")
    }

    func testResetLabelIsNilWithoutAResetTimeOrOncePassed() {
        let now = ISO8601DateFormatter().date(from: "2026-12-19T00:00:00Z")!
        XCTAssertNil(WeeklyUsage(usedPercent: 20, resetsAt: nil).resetLabel(now: now, calendar: utc))
        let past = ISO8601DateFormatter().date(from: "2026-12-18T17:00:00Z")!
        XCTAssertNil(WeeklyUsage(usedPercent: 20, resetsAt: past).resetLabel(now: now, calendar: utc))
    }
}
