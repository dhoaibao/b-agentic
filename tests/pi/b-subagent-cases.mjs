// Cases for the b-subagent core (pi/extensions/b-subagent/core.mjs). Needs only node: no Pi, network, or
// credentials. A small node script stands in for the child `pi` process.
import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import {
  capOutput,
  childArgs,
  childExtensions,
  createCollector,
  createLimiter,
  findProfile,
  loadConfig,
  OUTPUT_HEAD_BYTES,
  OUTPUT_TAIL_BYTES,
  parseProfile,
  readOverride,
  runSubagent,
  toolName,
} from "../../pi/extensions/b-subagent/core.mjs";

const work = mkdtempSync(join(tmpdir(), "b-subagent-"));
process.on("exit", () => rmSync(work, { recursive: true, force: true }));

const write = (path, text) => {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text);
  return path;
};

const profile = (name, extra = {}) => {
  const fields = {
    name,
    description: '"a profile"',
    tools: "read, grep, mcp:codegraph/codegraph_explore",
    excludeTools: "edit, write, b-subagent, ask_user_question",
    systemPromptMode: "replace",
    inheritProjectContext: "true",
    inheritGlobalContext: "true",
    allowNestedSubagents: "false",
    model: "antigravity/gemini-x",
    thinking: "high",
    ...extra,
  };
  const head = Object.entries(fields)
    .filter(([, value]) => value !== undefined)
    .map(([key, value]) => `${key}: ${value}`)
    .join("\n");
  return `---\n${head}\n---\n\nYou are ${name}.\n`;
};

const agentDir = join(work, "agent");
const project = join(work, "project");
const config = {
  maxConcurrent: 2,
  providers: { antigravity: "pi-antigravity/src/index.ts" },
};
const guard = join(agentDir, "extensions", "b-agentic", "index.ts");
const permission = join(
  agentDir,
  "npm",
  "node_modules",
  "@gotgenes",
  "pi-permission-system",
  "src",
  "index.ts",
);
const provider = join(
  agentDir,
  "npm",
  "node_modules",
  "pi-antigravity",
  "src",
  "index.ts",
);
for (const path of [guard, permission, provider]) write(path, "// stub\n");
write(join(agentDir, "agents", "b-planner.md"), profile("b-planner"));
write(join(project, ".pi", "agents", "b-planner.md"), "project profile");

// --- names and profiles ------------------------------------------------------
assert.equal(
  toolName("mcp:brave_search/brave_web_search"),
  "mcp__brave_search__brave_web_search",
);
assert.equal(toolName("mcp:context7/query-docs"), "mcp__context7__query_docs");
assert.equal(toolName("read"), "read");

const parsed = parseProfile(profile("b-planner"), "b-planner");
assert.deepEqual(parsed.tools, [
  "read",
  "grep",
  "mcp__codegraph__codegraph_explore",
]);
assert.equal(parsed.model, "antigravity/gemini-x");
assert.equal(parsed.thinking, "high");
assert.equal(parsed.prompt, "You are b-planner.");

for (const [extra, pattern] of [
  [{ tools: "" }, /lists no tools/],
  [{ tools: "read, *" }, /unsupported tool/],
  [{ tools: "read, b-subagent" }, /may not use b-subagent/],
  [{ tools: "read, subagent_launch" }, /may not use subagent_launch/],
  [{ tools: "read, ask_user_question" }, /may not use ask_user_question/],
  [{ tools: "read, edit" }, /may not use edit/],
  [{ tools: "read, write", excludeTools: undefined }, /read-only/],
  [{ allowNestedSubagents: "true" }, /allowNestedSubagents: false/],
  [{ allowNestedSubagents: undefined }, /allowNestedSubagents: false/],
  [{ systemPromptMode: "append" }, /systemPromptMode: replace/],
  [{ inheritGlobalContext: "false" }, /inheritGlobalContext: true/],
  [{ cwd: "/" }, /unsupported line/],
  [{ model: "opus" }, /provider\/model/],
  [{ thinking: "extreme" }, /thinking level/],
  [{ name: "other" }, /names another agent/],
]) {
  assert.throws(
    () => parseProfile(profile("b-planner", extra), "b-planner"),
    pattern,
    JSON.stringify(extra),
  );
}
assert.throws(() => parseProfile("no frontmatter", "x"), /no frontmatter/);
// A writer that is not one of the read-only agents may edit.
assert.ok(
  parseProfile(
    profile("b-worker", {
      tools: "read, edit, write",
      excludeTools: "b-subagent, ask_user_question",
    }),
    "b-worker",
  ).tools.includes("edit"),
);

// --- discovery and trust -----------------------------------------------------
const find = (trusted, agent = "b-planner") =>
  findProfile({ agent, cwd: project, agentDir, trusted });
assert.equal(find(true), "project profile");
assert.match(find(false), /You are b-planner/);
assert.throws(() => find(false, "nope"), /unknown agent: nope/);
assert.throws(() => find(false, "../settings"), /unknown agent/);

// --- overrides ---------------------------------------------------------------
const settings = join(agentDir, "settings.json");
const override = (agent, value) => {
  write(settings, JSON.stringify({ "b-subagent": { agentOverrides: value } }));
  return readOverride({ agent, agentDir });
};
assert.deepEqual(readOverride({ agent: "b-planner", agentDir }), {});
assert.deepEqual(
  override("b-planner", { "b-planner": { model: "openai/x" } }),
  {
    model: "openai/x",
  },
);
assert.throws(
  () => override("b-worker", { "b-worker": { model: "openai/x" } }),
  /only read-only agents/,
);
for (const entry of [
  { tools: "bash" },
  { model: "x" },
  { thinking: "no" },
  1,
]) {
  assert.throws(
    () => override("b-planner", { "b-planner": entry }),
    /may set only model/,
    JSON.stringify(entry),
  );
}
rmSync(settings);

// --- extensions, config, and arguments ---------------------------------------
const tools = parsed.tools;
const extensions = childExtensions({
  agentDir,
  model: "antigravity/gemini-x",
  tools,
  config,
});
assert.deepEqual(extensions, [guard, permission, "builtin:mcp", provider]);
// A provider without a map entry, or a prototype name, loads nothing more.
for (const model of ["openai/x", "constructor/x", undefined]) {
  assert.deepEqual(childExtensions({ agentDir, model, tools, config }), [
    guard,
    permission,
    "builtin:mcp",
  ]);
}
// Without an mcp__ entry Pi's --tools would keep every MCP tool, so MCP is not loaded at all.
assert.deepEqual(
  childExtensions({ agentDir, model: "openai/x", tools: ["read"], config }),
  [guard, permission],
);
for (const path of [guard, permission, provider]) {
  const text = readFileSync(path, "utf8");
  rmSync(path);
  assert.throws(
    () => childExtensions({ agentDir, model: "antigravity/x", tools, config }),
    /is missing/,
    path,
  );
  write(path, text);
}
const configPath = write(join(work, "config.json"), JSON.stringify(config));
assert.deepEqual(loadConfig(configPath), config);
for (const bad of ["{}", '{"maxConcurrent": 0, "providers": {}}', "x"]) {
  write(configPath, bad);
  assert.throws(() => loadConfig(configPath), /b-subagent:/, bad);
}

const args = childArgs({
  profile: parsed,
  model: "openai/x",
  thinking: "low",
  extensions,
  trusted: false,
});
assert.deepEqual(args.slice(0, 5), [
  "--mode",
  "json",
  "-p",
  "--no-session",
  "-ne",
]);
assert.equal(args.filter((arg) => arg === "-e").length, 4);
assert.equal(
  args[args.indexOf("--tools") + 1],
  "read,grep,mcp__codegraph__codegraph_explore",
);
assert.equal(args[args.indexOf("--system-prompt") + 1], "You are b-planner.");
assert.ok(args.includes("--no-approve") && !args.includes("--approve"));
assert.ok(
  childArgs({
    profile: parsed,
    extensions,
    trusted: true,
  }).includes("--approve"),
);

// --- output ------------------------------------------------------------------
assert.equal(capOutput("short"), "short");
const long = capOutput(`${"a".repeat(100_000)}\nVERDICT`);
assert.ok(long.length < OUTPUT_HEAD_BYTES + OUTPUT_TAIL_BYTES + 200);
assert.match(long, /bytes omitted/);
assert.ok(long.endsWith("VERDICT"));

const seen = [];
const collector = createCollector((tool) => seen.push(tool));
const answer = JSON.stringify({
  type: "message_end",
  message: {
    role: "assistant",
    provider: "p",
    model: "m",
    stopReason: "stop",
    content: [{ type: "text", text: "done" }],
  },
});
collector.push('{"type":"tool_execution_start","toolName":"read"}\nnot json\n');
collector.push(answer.slice(0, 10));
collector.push(answer.slice(10));
collector.end();
assert.deepEqual(seen, ["read"]);
assert.equal(collector.state.text, "done");
assert.equal(collector.state.model, "p/m");

// --- the limiter -------------------------------------------------------------
const acquire = createLimiter(1);
const first = await acquire();
let secondStarted = false;
const second = acquire().then((release) => {
  secondStarted = true;
  return release;
});
const aborter = new AbortController();
const third = acquire(aborter.signal);
aborter.abort();
await assert.rejects(third, /aborted/);
assert.equal(secondStarted, false);
first();
(await second)();
(await acquire())();

// --- whole calls with a stand-in child ---------------------------------------
const stub = write(
  join(work, "child.mjs"),
  `
import { writeFileSync } from "node:fs";
let task = "";
for await (const chunk of process.stdin) task += chunk;
const [mode, record] = [task.split(" ")[0], process.env.STUB_RECORD];
writeFileSync(record, JSON.stringify({
  task, args: process.argv.slice(2), child: process.env.PI_SUBAGENT_CHILD,
  parent: process.env.PI_SUBAGENT_PARENT_SESSION,
}));
const say = (stopReason, text, errorMessage) => console.log(JSON.stringify({ type: "message_end",
  message: { role: "assistant", provider: "p", model: "m", stopReason, errorMessage, content: [{ type: "text", text }] } }));
if (mode === "ok") say("stop", "answer for " + task);
if (mode === "model-error") say("error", "", "boom");
if (mode === "crash") { console.error("bad extension"); process.exit(1); }
if (mode === "hang") { process.on("SIGTERM", () => {}); setInterval(() => {}, 1000); }
`,
);
const record = join(work, "record.json");
const call = (task, extra = {}) =>
  runSubagent({
    agent: "b-planner",
    task,
    cwd: project,
    trusted: false,
    sessionId: "parent-1",
    agentDir,
    config,
    acquire: createLimiter(2),
    invocation: (args) => ({
      command: process.execPath,
      args: [stub, ...args],
    }),
    env: { ...process.env, STUB_RECORD: record },
    ...extra,
  });

const ok = await call("ok --weird @file");
assert.equal(ok.text, "answer for ok --weird @file");
assert.equal(ok.details.model, "p/m");
const ran = JSON.parse(readFileSync(record, "utf8"));
assert.equal(ran.task, "ok --weird @file");
assert.ok(!ran.args.includes("ok --weird @file"));
assert.equal(ran.child, "1");
assert.equal(ran.parent, "parent-1");

await assert.rejects(call("crash"), /exited with code 1\nbad extension/);
await assert.rejects(call("model-error"), /failed: boom/);
await assert.rejects(call("silent"), /returned no final text/);
await assert.rejects(call("  "), /task is empty/);
await assert.rejects(call("ok", { agent: "nope" }), /unknown agent/);

// A refusal happens before the child starts.
rmSync(record);
rmSync(permission);
await assert.rejects(call("ok"), /is missing/);
assert.equal(existsSync(record), false);
write(permission, "// stub\n");

// Abort stops a child that ignores SIGTERM.
const stopper = new AbortController();
const hung = call("hang", { signal: stopper.signal });
while (!existsSync(record)) {
  await new Promise((resolve) => setTimeout(resolve, 20));
}
stopper.abort();
await assert.rejects(hung, /was aborted/);

console.log("b-subagent cases passed");
