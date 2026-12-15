/**
 * Prints the claude.ai plan's WEEKLY usage as one NDJSON line, then exits.
 *
 *   node usage.js
 *   -> {"kind":"usage","available":true,"utilization":21.7,"resetsAt":"2026-12-18T17:00:00+00:00"}
 *   -> {"kind":"usage","available":false,"utilization":null,"resetsAt":null}
 *   -> {"kind":"error","message":"..."}
 *
 * The data is the SDK's `/usage` control request (the same numbers Claude
 * Code's `/usage` dialog shows), authenticated by Claude Code's own login — the
 * app never touches credentials. No prompt is sent, so a check uses no quota.
 * The SDK marks the call experimental; if it changes shape, the app just shows
 * nothing.
 */
import path from "node:path";
import { fileURLToPath } from "node:url";
import { query, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";

export interface WeeklyUsageReport {
  kind: "usage";
  available: boolean;
  /** Percent of the weekly window used, 0-100. */
  utilization: number | null;
  /** ISO 8601 time the weekly window resets. */
  resetsAt: string | null;
}

interface UsageWindow {
  utilization?: number | null;
  utilization_precise?: number | null;
  resets_at?: string | null;
}

/** Reduces the SDK's `/usage` response to the weekly report. Pure. */
export function weeklyUsageReport(response: {
  rate_limits_available?: boolean;
  rate_limits?: { seven_day?: UsageWindow | null } | null;
}): WeeklyUsageReport {
  const week = response.rate_limits_available ? response.rate_limits?.seven_day : null;
  const utilization = week?.utilization_precise ?? week?.utilization ?? null;
  if (!week || typeof utilization !== "number") {
    return { kind: "usage", available: false, utilization: null, resetsAt: null };
  }
  return { kind: "usage", available: true, utilization, resetsAt: week.resets_at ?? null };
}

/** Upper bound on one check; the CLI normally answers in a few seconds. */
const TIMEOUT_MS = 45_000;

async function main(): Promise<void> {
  // Streaming input that never yields: the CLI starts and answers control
  // requests, but no turn ever runs.
  let release!: () => void;
  const held = new Promise<void>((resolve) => (release = resolve));
  async function* noPrompt(): AsyncGenerator<SDKUserMessage> {
    await held;
  }

  const q = query({
    prompt: noPrompt(),
    options: {
      cwd: process.env.HOME ?? process.cwd(),
      persistSession: false,
      // Don't load user/project settings (and with them MCP servers or hooks)
      // just to read a usage number.
      settingSources: [],
    },
  });
  const timer = setTimeout(() => {
    process.stdout.write(JSON.stringify({ kind: "error", message: "usage check timed out" }) + "\n");
    process.exit(1);
  }, TIMEOUT_MS);
  try {
    const response = await q.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET();
    process.stdout.write(JSON.stringify(weeklyUsageReport(response)) + "\n");
  } finally {
    clearTimeout(timer);
    release();
    q.close();
  }
}

const isEntry =
  !!process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isEntry) {
  main()
    .then(() => process.exit(0))
    .catch((err) => {
      const message = err instanceof Error ? err.message : String(err ?? "unknown error");
      process.stdout.write(JSON.stringify({ kind: "error", message }) + "\n");
      process.exit(1);
    });
}
