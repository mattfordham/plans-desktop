/**
 * Shape of the one-line weekly-usage report printed by `usage.js`.
 *
 * Run via Node's built-in TypeScript type-stripping (Node >= 22.6):
 *   node --test usage.test.ts
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { weeklyUsageReport } from "./usage.ts";

test("reports the seven-day window's utilization and reset time", () => {
  const report = weeklyUsageReport({
    rate_limits_available: true,
    rate_limits: {
      seven_day: { utilization: 22, resets_at: "2026-12-18T17:00:00.133248+00:00" },
    },
  });
  assert.deepEqual(report, {
    kind: "usage",
    available: true,
    utilization: 22,
    resetsAt: "2026-12-18T17:00:00.133248+00:00",
  });
});

test("prefers the precise utilization when the server sends it", () => {
  const report = weeklyUsageReport({
    rate_limits_available: true,
    rate_limits: {
      seven_day: { utilization: 22, utilization_precise: 21.7, resets_at: null },
    },
  });
  assert.equal(report.utilization, 21.7);
  assert.equal(report.resetsAt, null);
});

test("is unavailable when plan limits don't apply (API key / 3P sessions)", () => {
  assert.deepEqual(
    weeklyUsageReport({ rate_limits_available: false, rate_limits: null }),
    { kind: "usage", available: false, utilization: null, resetsAt: null },
  );
});

test("is unavailable when the seven-day window is missing", () => {
  assert.deepEqual(
    weeklyUsageReport({ rate_limits_available: true, rate_limits: { five_hour: null } }),
    { kind: "usage", available: false, utilization: null, resetsAt: null },
  );
});
