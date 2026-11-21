/**
 * Session mode (`--session`, #129): the stdin control protocol, the async input
 * queue that feeds a streaming-input `query()`, per-turn posture enforcement and
 * the session discuss prompts. Everything here is pure; no SDK call is made.
 *
 * Run via Node's built-in TypeScript type-stripping (Node >= 22.6):
 *   node --test run-task.session.test.ts
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  parseArgs,
  buildPrompt,
  parseControlLine,
  createInputQueue,
  userMessage,
  initialPosture,
  toolAllowedForPosture,
  isInterruptedResult,
  endsSessionAfterTurn,
  sessionTurn,
  resolveAllowedTools,
  maxBudgetFor,
  BASE_ALLOWED_TOOLS,
} from "./run-task.ts";

const discussArgs = (...extra: string[]) =>
  parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "discuss", "--description", "why?", ...extra]);

// --- argv ------------------------------------------------------------------

test("--session is a valueless flag", () => {
  const args = parseArgs(["--project-root", "/p", "--session", "--task-id", "7", "--mode", "execute"]);
  assert.ok(args);
  assert.equal(args.session, true);
  assert.equal(args.taskId, "7");
});

test("without --session the parsed args carry no session key", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "execute"]);
  assert.ok(args);
  assert.equal("session" in args, false);
});

test("--session combines with --resume in every resumable mode", () => {
  for (const extra of [
    ["--mode", "execute"],
    ["--mode", "elaborate"],
    ["--mode", "review", "--review-location", "main"],
    ["--mode", "complete"],
    ["--mode", "discuss", "--description", "q"],
  ]) {
    const args = parseArgs(["--project-root", "/p", "--task-id", "7", ...extra, "--session", "--resume", "s1"]);
    assert.ok(args, extra.join(" "));
    assert.equal(args.session, true);
    assert.equal(args.resume, "s1");
  }
});

// --- control lines ---------------------------------------------------------

test("parses a user line with its posture", () => {
  assert.deepEqual(parseControlLine('{"kind":"user","text":"hi","posture":"apply"}'), {
    kind: "user",
    text: "hi",
    posture: "apply",
  });
});

test("a user line without a valid posture defaults to read-only discuss", () => {
  assert.deepEqual(parseControlLine('{"kind":"user","text":"hi"}'), { kind: "user", text: "hi", posture: "discuss" });
  assert.deepEqual(parseControlLine('{"kind":"user","text":"hi","posture":"yolo"}'), {
    kind: "user",
    text: "hi",
    posture: "discuss",
  });
});

test("a user line with empty or missing text is rejected", () => {
  assert.equal(parseControlLine('{"kind":"user","text":"   ","posture":"discuss"}'), null);
  assert.equal(parseControlLine('{"kind":"user","posture":"discuss"}'), null);
});

test("parses interrupt and close", () => {
  assert.deepEqual(parseControlLine('{"kind":"interrupt"}'), { kind: "interrupt" });
  assert.deepEqual(parseControlLine('  {"kind":"close"}  '), { kind: "close" });
});

test("parses an answer, keeping only string answers", () => {
  assert.deepEqual(
    parseControlLine('{"kind":"answer","toolUseId":"tu_1","answers":{"Q?":"Yes","n":3}}'),
    { kind: "answer", toolUseId: "tu_1", answers: { "Q?": "Yes" } },
  );
  assert.deepEqual(parseControlLine('{"kind":"answer","toolUseId":"tu_1","answers":"x"}'), {
    kind: "answer",
    toolUseId: "tu_1",
    answers: {},
  });
});

test("an answer without a toolUseId is rejected", () => {
  assert.equal(parseControlLine('{"kind":"answer","answers":{}}'), null);
});

test("malformed, empty and unknown lines are rejected", () => {
  assert.equal(parseControlLine(""), null);
  assert.equal(parseControlLine("not json"), null);
  assert.equal(parseControlLine("[1,2]"), null);
  assert.equal(parseControlLine('{"kind":"explode"}'), null);
  assert.equal(parseControlLine("null"), null);
});

// --- input queue -----------------------------------------------------------

test("the queue yields pushed items in order, including ones pushed while waiting", async () => {
  const q = createInputQueue<string>(["first"]);
  const it = q[Symbol.asyncIterator]();
  assert.deepEqual(await it.next(), { value: "first", done: false });
  const pending = it.next();
  q.push("second");
  assert.deepEqual(await pending, { value: "second", done: false });
  q.push("third");
  assert.deepEqual(await it.next(), { value: "third", done: false });
});

test("end() finishes the iteration, including a pending next()", async () => {
  const q = createInputQueue<string>();
  const it = q[Symbol.asyncIterator]();
  const pending = it.next();
  q.end();
  assert.equal((await pending).done, true);
  assert.equal((await it.next()).done, true);
  assert.equal(q.ended, true);
});

test("items queued before end() still drain; pushes after end() are dropped", async () => {
  const q = createInputQueue<string>(["a"]);
  q.end();
  assert.equal(q.push("b"), false);
  const seen: string[] = [];
  for await (const v of q) seen.push(v);
  assert.deepEqual(seen, ["a"]);
});

test("userMessage builds a keyboard-origin SDK user message", () => {
  assert.deepEqual(userMessage("hello"), {
    type: "user",
    message: { role: "user", content: "hello" },
    parent_tool_use_id: null,
    origin: { kind: "human" },
  });
});

// --- posture ---------------------------------------------------------------

test("the first turn's posture comes from the mode", () => {
  assert.equal(initialPosture(discussArgs()!), "discuss");
  assert.equal(initialPosture(discussArgs("--apply")!), "apply");
  assert.equal(initialPosture(parseArgs(["--project-root", "/p", "--task-id", "7"])!), "action");
  assert.equal(
    initialPosture(parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "complete"])!),
    "action",
  );
});

test("discuss posture is read-only", () => {
  for (const tool of ["Write", "Edit", "NotebookEdit", "Bash"]) {
    assert.equal(toolAllowedForPosture(tool, "discuss"), false, tool);
  }
  for (const tool of ["Read", "Glob", "Grep", "Skill", "AskUserQuestion"]) {
    assert.equal(toolAllowedForPosture(tool, "discuss"), true, tool);
  }
});

test("discuss posture also blocks subagents, which could write on its behalf", () => {
  assert.equal(toolAllowedForPosture("Agent", "discuss"), false);
  assert.equal(toolAllowedForPosture("Task", "discuss"), false);
});

test("apply and action postures allow write tools", () => {
  for (const posture of ["apply", "action"] as const) {
    for (const tool of ["Write", "Edit", "NotebookEdit", "Bash", "Agent", "Read"]) {
      assert.equal(toolAllowedForPosture(tool, posture), true, `${posture} ${tool}`);
    }
  }
});

// --- turn outcome ----------------------------------------------------------

test("an aborted terminal reason marks the turn interrupted", () => {
  assert.equal(isInterruptedResult({ subtype: "error_during_execution", terminal_reason: "aborted_tools" }, false), true);
  assert.equal(isInterruptedResult({ subtype: "error_during_execution", terminal_reason: "aborted_streaming" }, false), true);
});

test("a requested interrupt that ended in an error result counts as interrupted", () => {
  assert.equal(isInterruptedResult({ subtype: "error_during_execution" }, true), true);
});

test("a turn that completed despite a late interrupt request is not interrupted", () => {
  assert.equal(isInterruptedResult({ subtype: "success", terminal_reason: "completed" }, true), false);
});

test("an ordinary success or cap error is not interrupted", () => {
  assert.equal(isInterruptedResult({ subtype: "success", terminal_reason: "completed" }, false), false);
  assert.equal(isInterruptedResult({ subtype: "error_max_budget_usd", terminal_reason: "budget_exhausted" }, false), false);
});

test("only a finished, non-interrupted action turn closes the session", () => {
  assert.equal(endsSessionAfterTurn("action", false), true);
  assert.equal(endsSessionAfterTurn("action", true), false);
  assert.equal(endsSessionAfterTurn("discuss", false), false);
  assert.equal(endsSessionAfterTurn("apply", false), false);
});

// --- session prompts -------------------------------------------------------

const NO_QUESTIONS = "Do NOT ask the user any questions";

test("a session discuss first turn may ask via AskUserQuestion", () => {
  for (const args of [discussArgs("--session")!, discussArgs("--session", "--apply")!]) {
    const prompt = buildPrompt(args);
    assert.ok(prompt.includes("/plan-discuss 7"), prompt);
    assert.ok(prompt.includes("why?"));
    assert.ok(!prompt.includes(NO_QUESTIONS), prompt);
    assert.ok(!/do NOT ask the user any/i.test(prompt), prompt);
    assert.ok(prompt.includes("AskUserQuestion"), prompt);
  }
});

test("a session read-only discuss still says read-only; apply says it may apply", () => {
  assert.ok(buildPrompt(discussArgs("--session")!).includes("READ-ONLY"));
  assert.ok(buildPrompt(discussArgs("--session", "--apply")!).includes("MAY"));
});

test("a session whole-project discuss uses the bare /plan-discuss", () => {
  const args = parseArgs(["--project-root", "/p", "--mode", "discuss", "--description", "q", "--session"]);
  assert.ok(args);
  const prompt = buildPrompt(args);
  assert.ok(prompt.includes("/plan-discuss\n"), prompt);
  assert.ok(prompt.includes("AskUserQuestion"));
});

test("a resumed session discuss uses the session follow-up prompt", () => {
  const prompt = buildPrompt(discussArgs("--session", "--resume", "s1")!);
  assert.ok(prompt.startsWith("Follow-up"), prompt);
  assert.ok(!/do NOT ask the user any/i.test(prompt), prompt);
  assert.ok(prompt.includes("AskUserQuestion"));
});

test("non-session discuss prompts are unchanged (still forbid questions)", () => {
  assert.ok(buildPrompt(discussArgs()!).includes(NO_QUESTIONS));
  assert.ok(buildPrompt(discussArgs("--apply")!).includes(NO_QUESTIONS));
  assert.ok(!buildPrompt(discussArgs()!).includes("AskUserQuestion"));
});

test("session action prompts are the same as fire-and-forget ones", () => {
  const base = ["--project-root", "/p", "--task-id", "7", "--mode", "execute"];
  assert.equal(buildPrompt(parseArgs([...base, "--session"])!), buildPrompt(parseArgs(base)!));
});

test("a discuss-posture user line is wrapped in the session follow-up prompt", () => {
  const turn = sessionTurn(parseArgs(["--project-root", "/p", "--task-id", "7", "--session"])!, "what now?", "discuss");
  assert.equal(turn.posture, "discuss");
  assert.ok(turn.prompt.includes("what now?"));
  assert.ok(turn.prompt.includes("READ-ONLY"));
  assert.ok(turn.prompt.includes("AskUserQuestion"));
  assert.ok(!/do NOT ask the user any/i.test(turn.prompt));
});

test("an apply-posture user line is wrapped in the session apply follow-up prompt", () => {
  const turn = sessionTurn(discussArgs("--session")!, "please change step 2", "apply");
  assert.equal(turn.posture, "apply");
  assert.ok(turn.prompt.includes("please change step 2"));
  assert.ok(turn.prompt.includes("MAY apply"));
  assert.ok(turn.prompt.includes("AskUserQuestion"));
});

test("an action-posture user line is sent verbatim", () => {
  const turn = sessionTurn(discussArgs("--session")!, "/plan-execute 7 worktree", "action");
  assert.deepEqual(turn, { prompt: "/plan-execute 7 worktree", posture: "action" });
});

test("apply posture without a task id degrades to read-only discuss", () => {
  const args = parseArgs(["--project-root", "/p", "--mode", "discuss", "--description", "q", "--session"])!;
  const turn = sessionTurn(args, "edit everything", "apply");
  assert.equal(turn.posture, "discuss");
  assert.ok(turn.prompt.includes("READ-ONLY"));
});

// --- allowlist and budget --------------------------------------------------

test("a session discuss launches with the base allowlist minus AskUserQuestion", () => {
  const tools = resolveAllowedTools(discussArgs("--session")!, ["AskUserQuestion", "mcp__x__y"]);
  for (const t of BASE_ALLOWED_TOOLS) assert.ok(tools.includes(t), t);
  assert.ok(tools.includes("mcp__x__y"));
  assert.ok(!tools.includes("AskUserQuestion"));
});

test("session action modes strip AskUserQuestion so canUseTool can park it", () => {
  const args = parseArgs(["--project-root", "/p", "--task-id", "7", "--session"])!;
  assert.ok(!resolveAllowedTools(args, ["AskUserQuestion"]).includes("AskUserQuestion"));
});

test("non-session allowlists are unchanged", () => {
  assert.deepEqual(resolveAllowedTools(discussArgs()!, ["mcp__x__y"]), ["Skill", "Read", "Glob", "Grep"]);
  const execute = parseArgs(["--project-root", "/p", "--task-id", "7"])!;
  assert.ok(resolveAllowedTools(execute, ["AskUserQuestion"]).includes("AskUserQuestion"));
  const review = parseArgs(["--project-root", "/p", "--task-id", "7", "--mode", "review", "--review-location", "main"])!;
  assert.ok(!resolveAllowedTools(review, ["AskUserQuestion"]).includes("AskUserQuestion"));
});

test("the session budget is the launching mode's cap", () => {
  assert.equal(maxBudgetFor(discussArgs("--session")!), 5);
  assert.equal(maxBudgetFor(discussArgs()!), 5);
  assert.equal(maxBudgetFor(parseArgs(["--project-root", "/p", "--task-id", "7", "--session"])!), 40);
});
