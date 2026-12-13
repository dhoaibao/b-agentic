// The b-subagent core: plain Node, tested without Pi. index.ts only registers the tool.
//
// One call starts one `pi` process for one agent profile. The child loads nothing Pi discovers (`-ne`): only the
// b-agentic guard, the permission system, built-in MCP, and the provider extension its model needs are named with
// `-e`, and Pi does not start when one of those paths fails to load. Every refusal happens before the spawn.
import { spawn } from "node:child_process";
import { existsSync, readFileSync, statSync } from "node:fs";
import { basename, join } from "node:path";

export const TOOL_NAME = "b-subagent";
export const READ_ONLY_AGENTS = [
  "b-planner",
  "b-researcher",
  "b-debugger",
  "b-auditor",
  "b-reviewer",
];
export const OUTPUT_HEAD_BYTES = 40 * 1024;
export const OUTPUT_TAIL_BYTES = 10 * 1024;
const STDERR_TAIL_CHARS = 2000;
const THINKING = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];
const PROFILE_KEYS = [
  "name",
  "description",
  "tools",
  "excludeTools",
  "systemPromptMode",
  "inheritProjectContext",
  "inheritGlobalContext",
  "allowNestedSubagents",
  "model",
  "thinking",
];
const AGENT_NAME = /^[a-z0-9][a-z0-9-]*$/;
const MODEL = /^[^\s/]+\/\S+$/;

/** @returns {never} */
function refuse(message) {
  throw new Error(`${TOOL_NAME}: ${message}`);
}

function readJson(path) {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch (error) {
    return refuse(`cannot read ${path}: ${error.message}`);
  }
}

const isObject = (value) =>
  value !== null && typeof value === "object" && !Array.isArray(value);

export function loadConfig(path) {
  const config = readJson(path);
  const cap = config?.maxConcurrent;
  if (!Number.isInteger(cap) || cap < 1 || !isObject(config.providers)) {
    refuse(`${path} must set maxConcurrent and providers; reinstall b-agentic`);
  }
  return config;
}

// Pi names an MCP tool mcp__<server>__<tool> and replaces every other character with `_`.
export function toolName(entry) {
  const mcp = /^mcp:([^/]+)\/(.+)$/.exec(entry);
  if (!mcp) return entry;
  const clean = (part) => part.replace(/[^A-Za-z0-9_]/g, "_");
  return `mcp__${clean(mcp[1])}__${clean(mcp[2])}`;
}

const list = (value) =>
  (value ?? "")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean);

export function parseProfile(text, agent) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n([\s\S]*)$/.exec(text);
  if (!match) refuse(`the ${agent} profile has no frontmatter`);
  const fields = new Map();
  for (const line of match[1].split(/\r?\n/)) {
    if (!line.trim()) continue;
    const pair = /^([A-Za-z]+):\s*(.*?)\s*$/.exec(line);
    if (!pair || !PROFILE_KEYS.includes(pair[1]) || fields.has(pair[1])) {
      refuse(`the ${agent} profile has an unsupported line: ${line.trim()}`);
    }
    fields.set(pair[1], pair[2]);
  }
  if (fields.get("name") !== agent) {
    refuse(`the ${agent} profile names another agent`);
  }
  if (fields.get("allowNestedSubagents") !== "false") {
    refuse(`the ${agent} profile must set allowNestedSubagents: false`);
  }
  if (fields.get("systemPromptMode") !== "replace") {
    refuse(`the ${agent} profile must set systemPromptMode: replace`);
  }
  for (const key of ["inheritProjectContext", "inheritGlobalContext"]) {
    if ((fields.get(key) ?? "true") !== "true") {
      refuse(`the ${agent} profile may only set ${key}: true`);
    }
  }
  const listed = list(fields.get("tools"));
  if (listed.length === 0) refuse(`the ${agent} profile lists no tools`);
  const excluded = list(fields.get("excludeTools")).map(toolName);
  const tools = listed.map(toolName);
  for (const tool of tools) {
    if (!/^[A-Za-z0-9_-]+$/.test(tool)) {
      refuse(`the ${agent} profile has an unsupported tool: ${tool}`);
    }
    if (
      tool === TOOL_NAME ||
      tool.startsWith("subagent") ||
      tool === "ask_user_question" ||
      excluded.includes(tool)
    ) {
      refuse(`the ${agent} profile may not use ${tool}`);
    }
    if (READ_ONLY_AGENTS.includes(agent) && /^(edit|write)$/.test(tool)) {
      refuse(`${agent} is read-only and may not use ${tool}`);
    }
  }
  const model = fields.get("model");
  if (model !== undefined && !MODEL.test(model)) {
    refuse(`the ${agent} profile model must be provider/model`);
  }
  const thinking = fields.get("thinking");
  if (thinking !== undefined && !THINKING.includes(thinking)) {
    refuse(`the ${agent} profile has an unknown thinking level`);
  }
  const prompt = match[2].trim();
  if (!prompt) refuse(`the ${agent} profile has an empty prompt`);
  return { name: agent, tools, model, thinking, prompt };
}

// A project's own profile counts only when Pi trusts the project.
export function findProfile({ agent, cwd, agentDir, trusted }) {
  if (!AGENT_NAME.test(agent)) refuse(`unknown agent: ${agent}`);
  const folders = [
    ...(trusted ? [join(cwd, ".pi", "agents")] : []),
    join(agentDir, "agents"),
  ];
  for (const folder of folders) {
    const path = join(folder, `${agent}.md`);
    if (existsSync(path)) return readFileSync(path, "utf8");
  }
  return refuse(`unknown agent: ${agent}`);
}

// b-subagent.agentOverrides in the user's settings.json: model and thinking of a read-only agent.
export function readOverride({ agent, agentDir }) {
  const path = join(agentDir, "settings.json");
  if (!existsSync(path)) return {};
  const overrides = readJson(path)?.[TOOL_NAME]?.agentOverrides;
  if (overrides === undefined) return {};
  if (!isObject(overrides)) {
    refuse(`settings ${TOOL_NAME}.agentOverrides must be an object`);
  }
  const entry = overrides[agent];
  if (entry === undefined) return {};
  const where = `settings ${TOOL_NAME}.agentOverrides.${agent}`;
  if (!READ_ONLY_AGENTS.includes(agent)) {
    refuse(`${where}: only read-only agents take an override; remove it`);
  }
  if (
    !isObject(entry) ||
    Object.keys(entry).some((key) => key !== "model" && key !== "thinking") ||
    (entry.model !== undefined && !MODEL.test(String(entry.model))) ||
    (entry.thinking !== undefined && !THINKING.includes(entry.thinking))
  ) {
    refuse(`${where} may set only model (provider/model) and thinking`);
  }
  return entry;
}

// The extensions a child loads; a missing file refuses the call instead of starting a child without it.
// Built-in MCP is loaded only for a profile that names an MCP tool: Pi's --tools filters MCP tools only when it
// lists one, so any other child would be offered every configured server's tools.
export function childExtensions({ agentDir, model, tools, config }) {
  const modules = join(agentDir, "npm", "node_modules");
  const entries = [
    join(agentDir, "extensions", "b-agentic", "index.ts"),
    join(modules, "@gotgenes", "pi-permission-system", "src", "index.ts"),
  ];
  const provider = model ? model.slice(0, model.indexOf("/")) : "";
  const mapped = Object.hasOwn(config.providers, provider)
    ? config.providers[provider]
    : undefined;
  if (mapped) entries.push(join(modules, mapped));
  for (const path of entries) {
    if (!existsSync(path) || !statSync(path).isFile()) {
      refuse(`a child cannot start: ${path} is missing`);
    }
  }
  const mcp = tools.some((tool) => tool.startsWith("mcp__"));
  return [
    ...entries.slice(0, 2),
    ...(mcp ? ["builtin:mcp"] : []),
    ...entries.slice(2),
  ];
}

export function childArgs({
  profile,
  model = undefined,
  thinking = undefined,
  extensions,
  trusted,
}) {
  return [
    "--mode",
    "json",
    "-p",
    "--no-session",
    "-ne",
    ...extensions.flatMap((path) => ["-e", path]),
    "--tools",
    profile.tools.join(","),
    ...(model ? ["--model", model] : []),
    ...(thinking ? ["--thinking", thinking] : []),
    "--system-prompt",
    profile.prompt,
    trusted ? "--approve" : "--no-approve",
  ];
}

// The same Pi that is running, so parent and child never differ in version.
export function piInvocation(args) {
  const script = process.argv[1];
  const virtual = /^(\/\$bunfs\/root\/|[A-Za-z]:[\\/]~BUN[\\/]root[\\/])/.test(
    script ?? "",
  );
  if (script && !virtual && existsSync(script)) {
    return { command: process.execPath, args: [script, ...args] };
  }
  if (!/^(node|bun)(\.exe)?$/i.test(basename(process.execPath))) {
    return { command: process.execPath, args };
  }
  return { command: "pi", args };
}

// Keeps the start and the end, because a skill's verdict is its last line.
export function capOutput(text) {
  const bytes = Buffer.from(text, "utf8");
  if (bytes.length <= OUTPUT_HEAD_BYTES + OUTPUT_TAIL_BYTES) return text;
  const head = bytes.subarray(0, OUTPUT_HEAD_BYTES).toString("utf8");
  const tail = bytes.subarray(-OUTPUT_TAIL_BYTES).toString("utf8");
  const omitted = bytes.length - OUTPUT_HEAD_BYTES - OUTPUT_TAIL_BYTES;
  return `${head}\n\n[b-subagent: ${omitted} bytes omitted]\n\n${tail}`;
}

export function createLimiter(max) {
  let active = 0;
  const waiting = [];
  const release = () => {
    const next = waiting.shift();
    if (next) next();
    else active -= 1;
  };
  return function acquire(signal) {
    if (signal?.aborted) {
      return Promise.reject(new Error(`${TOOL_NAME}: aborted`));
    }
    if (active < max) {
      active += 1;
      return Promise.resolve(release);
    }
    return new Promise((resolve, reject) => {
      const start = () => {
        signal?.removeEventListener("abort", cancel);
        resolve(release);
      };
      const cancel = () => {
        waiting.splice(waiting.indexOf(start), 1);
        reject(new Error(`${TOOL_NAME}: aborted`));
      };
      waiting.push(start);
      signal?.addEventListener("abort", cancel, { once: true });
    });
  };
}

// Reads Pi's `--mode json` events: the last assistant message is the child's answer.
export function createCollector(onProgress = (_line) => {}) {
  const state = {
    text: "",
    stopReason: "",
    errorMessage: "",
    model: "",
    turns: 0,
    cost: 0,
  };
  let buffer = "";
  const line = (raw) => {
    let event;
    try {
      event = JSON.parse(raw);
    } catch {
      return;
    }
    if (event?.type === "tool_execution_start") onProgress(event.toolName);
    if (event?.type !== "message_end") return;
    const message = event.message;
    if (message?.role !== "assistant") return;
    state.turns += 1;
    state.cost += message.usage?.cost?.total ?? 0;
    state.model = `${message.provider}/${message.model}`;
    state.stopReason = message.stopReason ?? "";
    state.errorMessage = message.errorMessage ?? "";
    state.text = (message.content ?? [])
      .filter((part) => part.type === "text")
      .map((part) => part.text)
      .join("\n");
  };
  return {
    state,
    push(chunk) {
      const lines = chunk.split("\n");
      lines[0] = buffer + lines[0];
      buffer = lines.pop() ?? "";
      lines.forEach(line);
    },
    end() {
      if (buffer) line(buffer);
      buffer = "";
    },
  };
}

// Runs the child to its end. The task goes through stdin, so it is never read as a flag or an @file.
export function runChild({
  command,
  args,
  env,
  cwd,
  task,
  signal,
  onProgress,
  killDelayMs = 5000,
}) {
  return new Promise((resolve) => {
    const collector = createCollector(onProgress);
    let stderr = "";
    let aborted = false;
    let settled = false;
    let killTimer;
    let closeTimer;
    const child = spawn(command, args, {
      cwd,
      env,
      shell: false,
      stdio: ["pipe", "pipe", "pipe"],
    });
    const stop = () => {
      aborted = true;
      child.kill("SIGTERM");
      killTimer = setTimeout(() => child.kill("SIGKILL"), killDelayMs);
    };
    const atExit = () => child.kill("SIGTERM");
    const finish = (code, error) => {
      if (settled) return;
      settled = true;
      clearTimeout(killTimer);
      clearTimeout(closeTimer);
      signal?.removeEventListener("abort", stop);
      process.removeListener("exit", atExit);
      child.stdout.destroy();
      child.stderr.destroy();
      collector.end();
      resolve({ ...collector.state, code, error, aborted, stderr });
    };
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => collector.push(chunk));
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk) => {
      stderr = (stderr + chunk).slice(-STDERR_TAIL_CHARS);
    });
    child.stdin.on("error", () => {});
    child.stdin.end(task);
    child.on("error", (error) => finish(null, error.message));
    child.on("close", (code) => finish(code, ""));
    // A process the child left behind can hold the pipes open; do not wait for it for ever.
    child.on("exit", (code) => {
      closeTimer = setTimeout(() => finish(code, ""), killDelayMs);
    });
    process.once("exit", atExit);
    if (signal?.aborted) stop();
    else signal?.addEventListener("abort", stop, { once: true });
  });
}

export function childOutcome(agent, result) {
  const fail = (why) =>
    refuse(
      `${agent} ${why}${result.stderr ? `\n${result.stderr.trim()}` : ""}`,
    );
  if (result.aborted) refuse(`${agent} was aborted`);
  if (result.error) fail(`could not start: ${result.error}`);
  if (result.code !== 0) fail(`exited with code ${result.code}`);
  if (result.stopReason === "error" || result.stopReason === "aborted") {
    fail(`failed: ${result.errorMessage || result.stopReason}`);
  }
  if (!result.text.trim()) fail("returned no final text");
  return capOutput(result.text);
}

export async function runSubagent({
  agent,
  task,
  cwd,
  trusted,
  sessionId,
  parentModel = undefined,
  agentDir,
  config,
  acquire,
  signal = undefined,
  onProgress = undefined,
  invocation = piInvocation,
  env = process.env,
}) {
  if (!task?.trim()) refuse("the task is empty");
  const profile = parseProfile(
    findProfile({ agent, cwd, agentDir, trusted }),
    agent,
  );
  const override = readOverride({ agent, agentDir });
  const model = override.model ?? profile.model ?? parentModel;
  const thinking = override.thinking ?? profile.thinking;
  const extensions = childExtensions({
    agentDir,
    model,
    tools: profile.tools,
    config,
  });
  const { command, args } = invocation(
    childArgs({ profile, model, thinking, extensions, trusted }),
  );
  const release = await acquire(signal);
  try {
    const result = await runChild({
      command,
      args,
      cwd,
      task,
      signal,
      onProgress,
      // The permission system sends a child's asks to the session this names.
      env: {
        ...env,
        PI_SUBAGENT_CHILD: "1",
        PI_SUBAGENT_PARENT_SESSION: sessionId,
      },
    });
    return {
      text: childOutcome(agent, result),
      details: {
        agent,
        model: result.model,
        turns: result.turns,
        cost: result.cost,
      },
    };
  } finally {
    release();
  }
}
