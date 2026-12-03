/**
 * Argument parsing and prompt shape for the interactive `complete` mode.
 *
 * Run via Node's built-in TypeScript type-stripping (Node >= 22.6):
 *   node --test run-task.modes.test.ts
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { parseArgs, buildPrompt, buildSystemPrompt, isInteractiveMode, RESUMED_LEAD, readExecutionWorktree } from "./run-task.ts";

test("complete mode parses with a task id and no description", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "083", "--mode", "complete"]);
  assert.ok(args);
  assert.equal(args.mode, "complete");
  assert.equal(args.taskId, "083");
  assert.equal(args.description, undefined);
});

test("complete mode without a task id is rejected", () => {
  assert.equal(parseArgs(["--project-root", "/p", "--mode", "complete"]), null);
});

test("complete mode accepts --resume (#128)", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "1", "--mode", "complete", "--resume", "s"]);
  assert.ok(args);
  assert.equal(args.resume, "s");
});

// #128: every mode accepts --resume so a held (interrupted) session can be
// continued by any action.
const RESUME_ARGV: Record<string, string[]> = {
  execute: ["--task-id", "7"],
  elaborate: ["--task-id", "7"],
  reElaborate: ["--task-id", "7", "--description", "tighten step 2"],
  reElaborateReview: ["--task-id", "7"],
  review: ["--task-id", "7", "--review-location", "main"],
  complete: ["--task-id", "7"],
  delete: ["--task-id", "7"],
  backlog: ["--task-id", "7"],
  restore: ["--task-id", "7"],
  discuss: ["--task-id", "7", "--description", "why?"],
  capture: ["--description", "new thing"],
  captureElaborate: ["--description", "new thing"],
  executeYolo: ["--description", "new thing"],
};

for (const [mode, extra] of Object.entries(RESUME_ARGV)) {
  test(`${mode} mode accepts --resume`, () => {
    const args = parseArgs(["--project-root", "/p", ...extra, "--mode", mode, "--resume", "sess-1"]);
    assert.ok(args, mode);
    assert.equal(args.resume, "sess-1");
  });
}

test("--resume with no value is still rejected", () => {
  assert.equal(parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute", "--resume"]), null);
});

for (const mode of ["execute", "elaborate", "reElaborate", "reElaborateReview"]) {
  test(`resumed ${mode} prompt carries the continuation lead before the usual prompt`, () => {
    const base = ["--project-root", "/p", ...RESUME_ARGV[mode], "--mode", mode];
    const fresh = parseArgs(base);
    const resumed = parseArgs([...base, "--resume", "sess-1"]);
    assert.ok(fresh && resumed);
    assert.equal(buildPrompt(resumed), `${RESUMED_LEAD}\n\n${buildPrompt(fresh)}`);
    assert.ok(!buildPrompt(fresh).includes(RESUMED_LEAD), "no lead without --resume");
  });
}

test("resumed review and complete stay bare slash commands", () => {
  const review = parseArgs(["--project-root", "/p", "--task-id", "7", "--review-location", "main", "--mode", "review", "--resume", "s"]);
  const complete = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "complete", "--resume", "s"]);
  assert.ok(review && complete);
  assert.equal(buildPrompt(review), "/plan-review 7");
  assert.equal(buildPrompt(complete), "/plan-complete 7");
});

test("resumed review/complete carry continuation framing in the system prompt only", () => {
  for (const extra of [["--review-location", "main", "--mode", "review"], ["--mode", "complete"]]) {
    const fresh = parseArgs(["--project-root", "/p", "--task-id", "7", ...extra]);
    const resumed = parseArgs(["--project-root", "/p", "--task-id", "7", ...extra, "--resume", "s"]);
    assert.ok(fresh && resumed);
    const freshSys = buildSystemPrompt(fresh);
    const resumedSys = buildSystemPrompt(resumed);
    assert.ok(freshSys && resumedSys);
    assert.ok(!freshSys.includes("continuing the conversation"));
    assert.ok(resumedSys.startsWith(freshSys));
    assert.ok(resumedSys.includes("continuing the conversation"));
  }
});

test("non-interactive modes have no system prompt", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute", "--resume", "s"]);
  assert.ok(args);
  assert.equal(buildSystemPrompt(args), undefined);
});

test("complete prompt is a bare slash command (a trailer would become skill arguments)", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "083", "--mode", "complete"]);
  assert.ok(args);
  assert.equal(buildPrompt(args), "/plan-complete 083");
});

// #133: a `--no-elaborate` execute run tells the agent to choose "Execute
// anyway" at plan-execute's not-elaborated gate instead of auto-elaborating
// inline. The DEFAULT execute (no flag) keeps today's "Elaborate now" wording,
// byte-for-byte, so the default prompt is unchanged.
test("execute --no-elaborate prompt chooses 'Execute anyway' and drops 'Elaborate now'", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute", "--no-elaborate"]);
  assert.ok(args);
  const prompt = buildPrompt(args);
  assert.ok(prompt.includes("Execute anyway"), "must instruct choosing 'Execute anyway'");
  assert.ok(!prompt.includes("Elaborate now"), "must NOT instruct 'Elaborate now'");
});

test("default execute prompt keeps the 'Elaborate now' wording (byte-identical default)", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute"]);
  assert.ok(args);
  const prompt = buildPrompt(args);
  assert.ok(prompt.includes("Elaborate now"), "default execute must keep 'Elaborate now'");
});

// #136: the not-elaborated gate has no interactive UI during an execute run, so
// parking on it silently stalls the run. BOTH execute branches must carry the
// autonomous-resolution directive telling the agent NOT to call AskUserQuestion
// and NOT to present the gate interactively. These snapshot assertions guard
// against a silent revert to advisory-only wording.
test("default execute prompt resolves the not-elaborated gate autonomously (#136)", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute"]);
  assert.ok(args);
  const prompt = buildPrompt(args);
  assert.ok(
    prompt.includes("do NOT call"),
    "default execute must forbid calling AskUserQuestion at the not-elaborated gate (#136); advisory-only wording regressed",
  );
  assert.ok(
    prompt.includes("do NOT present the gate interactively"),
    "default execute must forbid presenting the not-elaborated gate interactively (#136); advisory-only wording regressed",
  );
  assert.ok(
    prompt.includes("Elaborate now"),
    "default execute must still instruct 'Elaborate now' (#136)",
  );
});

test("--no-elaborate execute prompt resolves the not-elaborated gate autonomously (#136)", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute", "--no-elaborate"]);
  assert.ok(args);
  const prompt = buildPrompt(args);
  assert.ok(
    prompt.includes("do NOT call"),
    "--no-elaborate execute must forbid calling AskUserQuestion at the not-elaborated gate (#136); advisory-only wording regressed",
  );
  assert.ok(
    prompt.includes("do NOT present the gate interactively"),
    "--no-elaborate execute must forbid presenting the not-elaborated gate interactively (#136); advisory-only wording regressed",
  );
  assert.ok(
    prompt.includes("Execute anyway"),
    "--no-elaborate execute must still instruct 'Execute anyway' (#136)",
  );
  assert.ok(
    !prompt.includes("Elaborate now"),
    "--no-elaborate execute must NOT instruct 'Elaborate now' (#136)",
  );
});

test("only review and complete are interactive", () => {
  assert.equal(isInteractiveMode("review"), true);
  assert.equal(isInteractiveMode("complete"), true);
  for (const mode of ["execute", "elaborate", "delete", "backlog", "restore", "discuss", "capture"] as const) {
    assert.equal(isInteractiveMode(mode), false, mode);
  }
});

// plans-cc `execution` config: under `"worktree": "default"` plan-review uses a
// worktree unless told `no-worktree`, so a `main` review must say so. Only then:
// older plans-cc (and "off"/"required") must keep getting the bare command.
function projectWithConfig(config: unknown): string {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "run-task-exec-"));
  fs.mkdirSync(path.join(root, ".plans"));
  fs.writeFileSync(path.join(root, ".plans", "config.json"), JSON.stringify(config));
  return root;
}

function reviewArgs(root: string, location: string) {
  const args = parseArgs(["--project-root", root, "--task-id", "7", "--review-location", location, "--mode", "review"]);
  assert.ok(args);
  return args;
}

test("readExecutionWorktree mirrors plans-cc: absent or malformed is off", () => {
  assert.equal(readExecutionWorktree("/nonexistent/project"), "off");
  assert.equal(readExecutionWorktree(projectWithConfig({})), "off");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "always" } })), "off");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: "default" })), "off");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: " Default " } })), "default");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "required" } })), "required");
});

test("a main review under execution.worktree=default opts out with no-worktree", () => {
  const root = projectWithConfig({ execution: { worktree: "default" } });
  assert.equal(buildPrompt(reviewArgs(root, "main")), "/plan-review 7 no-worktree");
  assert.equal(buildPrompt(reviewArgs(root, "worktree")), "/plan-review 7 worktree");
  assert.equal(buildPrompt(reviewArgs(root, "kept")), "/plan-review 7");
});

// plans-cc `execution.review: "pinned"` (alongside default/required) and
// `execution.worktree: "pinned"` review in ONE pinned worktree: plan-review
// rejects both the `worktree` and `no-worktree` keywords there, so every
// location sends the bare command and plans-cc claims the pinned worktree.
test("readExecutionWorktree reads both pinned forms as pinned, needing a safe path", () => {
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "default", review: " Pinned ", path: ".worktrees/x" } })), "pinned");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "required", review: "pinned", path: ".worktrees/x" } })), "pinned");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "pinned", path: ".worktrees/x" } })), "pinned");
  // review pinned needs default/required and a relative path inside the repo
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "required", review: "pinned" } })), "required");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "default", review: "pinned", path: "../x" } })), "default");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { review: "pinned", path: ".worktrees/x" } })), "off");
  assert.equal(readExecutionWorktree(projectWithConfig({ execution: { worktree: "pinned", path: "/abs" } })), "off");
});

test("every review location is a bare command under a pinned review", () => {
  const root = projectWithConfig({ execution: { worktree: "default", review: "pinned", path: ".worktrees/x" } });
  for (const location of ["main", "kept", "worktree"]) {
    assert.equal(buildPrompt(reviewArgs(root, location)), "/plan-review 7", location);
  }
});

test("a main review stays a bare command when execution is off or required", () => {
  for (const config of [{}, { execution: { worktree: "required" } }]) {
    assert.equal(buildPrompt(reviewArgs(projectWithConfig(config), "main")), "/plan-review 7");
  }
});
