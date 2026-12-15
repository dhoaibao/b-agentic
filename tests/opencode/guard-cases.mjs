// Cases for the OpenCode guard core (opencode/plugins/b-agentic/plugin-guard.mjs). Needs only node and,
// for the search-tree cases, ripgrep: no OpenCode, network, or credentials. The hook modules come
// from claude/hooks, the same files the installer copies beside the plugin.
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  ALEXANDRIA_TOOL,
  createGuard,
  patchPaths,
  register,
  WORKTREE_TOOL,
} from "../../opencode/plugins/b-agentic/plugin-guard.mjs";

const root = fileURLToPath(new URL("../..", import.meta.url));
const hooksDir = join(root, "claude", "hooks");
const work = realpathSync(mkdtempSync(join(tmpdir(), "opencode-guard-")));
const repo = join(work, "repo");
const cases = [];
const test = (name, fn) => cases.push([name, fn]);
delete process.env.B_AGENTIC_GATE_MODE;

mkdirSync(join(repo, "src"), { recursive: true });
mkdirSync(join(repo, ".b-agentic", "runs", "20261213-demo"), {
  recursive: true,
});
writeFileSync(join(repo, ".b-agentic", "active"), "20261213-demo\n");
writeFileSync(
  join(repo, ".b-agentic", "runs", "20261213-demo", "state.json"),
  JSON.stringify({ run_id: "20261213-demo", phase: "implement" }),
);
mkdirSync(join(repo, "docs", "specs"), { recursive: true });
writeFileSync(
  join(repo, "docs", "specs", "demo.md"),
  "# Demo\n\nStatus: approved\n",
);
writeFileSync(join(repo, "src", "index.ts"), "export {};\n");
writeFileSync(join(repo, ".env"), "KEY=x\n");
writeFileSync(join(repo, ".env.example"), "KEY=\n");
symlinkSync(join(repo, ".env"), join(repo, "plain-name"));
symlinkSync(join(repo, ".b-agentic"), join(repo, "artifacts"));

// Auto mode has its own cases (auto-mode-cases.mjs); here it only needs a rules file to stand on.
const rulesFile = join(work, "auto-mode-rules.json");
writeFileSync(
  rulesFile,
  JSON.stringify({
    user_only_shell: ["git push *"],
    user_only_tools: [],
    specialists: [],
  }),
);
const judgesFile = join(work, "auto-mode.json");

const parents = { child: "root", grandchild: "child" };
const session = async (sessionID) => ({
  parentID: parents[sessionID],
  directory: repo,
});
const sent = [];
const scheduled = [];
const build = (options = {}) =>
  createGuard({
    hooksDir,
    session,
    synthetic: async (sessionID, text) => sent.push([sessionID, text]),
    listFiles: () => ["src/index.ts"],
    codegraphLauncher: (cwd) => scheduled.push(cwd),
    rulesFile,
    judgesFile,
    env: {},
    ...options,
  });

let calls = 0;
const event = (tool, input, extra = {}) => ({
  tool,
  input,
  id: `call-${(calls += 1)}`,
  sessionID: "root",
  ...extra,
});
const refusal = async (guard, tool, input) => {
  try {
    await guard.before(event(tool, input));
    return "";
  } catch (error) {
    return error.message;
  }
};
const patch = (...body) =>
  ["*** Begin Patch", ...body, "*** End Patch"].join("\n");

const guard = await build();
guard.setCanAsk(true);

test("hook modules load from claude/hooks", () => {
  assert.equal(guard.loadError, "");
});

// AC-1
test("a likely-secret path is refused in every spelling and by every file tool", async () => {
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["read", { path: ".env" }],
    ["read", { path: join(repo, ".env") }],
    ["read", { path: "~/project/.env" }],
    ["read", { path: `file://${join(repo, ".env")}` }],
    ["read", { path: "plain-name" }],
    ["read", { path: "src/../.env" }],
    ["read", { filePath: ".env" }],
    ["write", { path: "config/.env.production", content: "x" }],
    ["edit", { path: "keys/server.pem", oldString: "a", newString: "b" }],
    ["grep", { pattern: "x", path: "aws-credentials.json" }],
    ["grep", { pattern: "x", include: "**/secrets.yaml" }],
    ["glob", { pattern: "**/.env" }],
    ["glob", { pattern: "*", path: ".env" }],
    ["patch", { patchText: patch("*** Add File: .env", "+K=1") }],
    ["patch", { patchText: patch("*** Delete File: plain-name") }],
    [
      "patch",
      {
        patchText: patch(
          "*** Update File: src/index.ts",
          "*** Move to: id.pem",
        ),
      },
    ],
  ])) {
    assert.match(
      await refusal(guard, tool, input),
      /likely-secret/,
      `${tool} ${JSON.stringify(input)}`,
    );
  }
});

test("ordinary paths, .env.example, and tools the guard does not know pass", async () => {
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["read", { path: "src/index.ts" }],
    ["read", { path: ".env.example" }],
    ["read", { path: homedir() }],
    ["write", { path: "src/new.ts", content: "x" }],
    ["grep", { pattern: "secrets", path: "src" }],
    ["glob", { pattern: "**/*.ts" }],
    ["patch", { patchText: patch("*** Add File: a.ts", "+1") }],
    ["shell", { command: "cat .env" }],
    ["subagent", { agent: "b-worker" }],
  ])) {
    assert.equal(await refusal(guard, tool, input), "", `${tool}`);
  }
});

test("a grep over a tree with a likely-secret file is refused", async () => {
  const listing = await build({ listFiles: () => [".env", "src/index.ts"] });
  assert.match(
    await refusal(listing, "grep", { pattern: "x", path: "." }),
    /grep would search/,
  );
  const failing = await build({
    listFiles: () => {
      throw new Error("no ripgrep");
    },
  });
  assert.match(
    await refusal(failing, "grep", { pattern: "x" }),
    /guard error \(no ripgrep\)/,
  );
});

test("the search tree is listed as ripgrep searches it, an include glob reaching ignored files", async () => {
  if (spawnSync("rg", ["--version"]).status !== 0) {
    console.log("guard case skipped: ripgrep is not installed");
    return;
  }
  const tree = join(work, "tree");
  mkdirSync(tree, { recursive: true });
  execFileSync("git", ["init", "-q", tree]);
  writeFileSync(join(tree, ".gitignore"), "local.env\n");
  writeFileSync(join(tree, "local.env"), "K=1\n");
  writeFileSync(join(tree, "a.ts"), "K\n");
  const real = await build({
    listFiles: undefined,
    session: async () => ({ directory: tree }),
  });
  assert.equal(await refusal(real, "grep", { pattern: "K" }), "");
  assert.match(
    await refusal(real, "grep", { pattern: "K", include: "local.*" }),
    /would search likely-secret file "\.\/local\.env"/,
  );
  assert.equal(
    await refusal(real, "grep", { pattern: "K", include: "*.ts" }),
    "",
  );
});

test("a path that names a machine, and the tools that move the working folder or files, are refused", async () => {
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["grep", { pattern: "x", path: `local:${repo}` }],
    ["read", { path: "gpu:~/notes.txt" }],
    ["read", { path: "gpu:C:\\data\\x" }],
    ["write", { path: "gpu:c:/data/x", content: "x" }],
    ["patch", { patchText: patch("*** Add File: gpu:C:/x", "+1") }],
    ["write", { path: " local:/tmp/x", content: "x" }],
    ["glob", { pattern: "*", path: "box:\\data" }],
    ["patch", { patchText: patch("*** Add File: gpu:/tmp/x", "+1") }],
  ])) {
    assert.match(await refusal(guard, tool, input), /names a machine/, tool);
  }
  for (const tool of ["cd", "machine_copy", "machine_move"]) {
    assert.match(await refusal(guard, tool, {}), /cannot check/, tool);
  }
  for (const path of [
    `file://${join(repo, "src/index.ts")}`,
    "notes:draft.ts",
    "C:/x.ts",
  ]) {
    assert.equal(await refusal(guard, "read", { path }), "", path);
  }
  const resolved = {
    sessionID: "root",
    action: "read",
    resources: ["gpu:C:/data/x"],
    effect: "allow",
  };
  await guard.evaluate(resolved);
  assert.equal(resolved.effect, "deny");
});

// AC-2
test("run artifacts under .b-agentic cannot be written, and can be read", async () => {
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["write", { path: ".b-agentic/active", content: "x" }],
    ["write", { path: ".B-Agentic/x", content: "x" }],
    [
      "edit",
      { path: join(repo, ".b-agentic/x"), oldString: "a", newString: "b" },
    ],
    ["write", { path: "artifacts/active", content: "x" }],
    ["patch", { patchText: patch("*** Add File: .b-agentic/x", "+1") }],
    [
      "patch",
      {
        patchText: patch(
          "*** Update File: src/index.ts",
          "*** Move to: .b-agentic/runs/x/spec.md",
        ),
      },
    ],
  ])) {
    assert.match(
      await refusal(guard, tool, input),
      /written only by b-run write/,
      `${tool} ${JSON.stringify(input)}`,
    );
  }
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["read", { path: ".b-agentic/active" }],
    ["grep", { pattern: "x", path: ".b-agentic" }],
    ["glob", { pattern: ".b-agentic/**" }],
  ])) {
    assert.equal(await refusal(guard, tool, input), "", tool);
  }
});

// AC-3
test("a patch that cannot be read in full is refused", async () => {
  for (const patchText of [
    undefined,
    "hello",
    "*** Begin Patch\n*** End Patch",
    patch("*** Add File: a", "+1", " *** Add File: .env"),
    patch("*** Add File: a", "***Delete File: .env"),
    patch("*** Add File: a", "*** Environment: x"),
    patch("*** Add File:   "),
    `<<EOF\n${patch("*** Add File: a", "+1")}\nEOF`,
  ]) {
    assert.match(
      await refusal(guard, "patch", { patchText }),
      /could not be parsed/,
      JSON.stringify(patchText),
    );
  }
  assert.match(await refusal(guard, "patch", "raw text"), /cannot be read/);
  assert.deepEqual(
    patchPaths(
      `${patch("*** Update File: a", "@@", "-x", "+*** y", "*** End of File")}\r\n`,
    ),
    ["a"],
  );
});

test("a guard without its hook modules refuses what it guards and nothing else", async () => {
  const broken = await build({
    loader: async () => {
      throw new Error("module missing");
    },
  });
  broken.setCanAsk(true);
  for (const tool of [
    "read",
    "write",
    "edit",
    "patch",
    "grep",
    "glob",
    WORKTREE_TOOL,
    ALEXANDRIA_TOOL,
  ]) {
    assert.match(await refusal(broken, tool, {}), /guard unavailable/, tool);
  }
  assert.equal(await refusal(broken, "shell", { command: "ls" }), "");
});

test("an error while checking refuses the call", async () => {
  const failing = await build({
    session: async () => {
      throw new Error("lookup failed");
    },
  });
  assert.match(
    await refusal(failing, "read", { path: "a.ts" }),
    /guard error \(lookup failed\)/,
  );
});

// AC-4
test("worktree removal and an alexandria lookup are raised to an ask until the call ends", async () => {
  const asking = await build();
  asking.setCanAsk(true);
  const check = async (action, extra = {}) => {
    const request = {
      sessionID: "root",
      action,
      resources: ["*"],
      effect: "allow",
      ...extra,
    };
    await asking.evaluate(request);
    return request.effect;
  };
  const removal = event(WORKTREE_TOOL, { directory: "/tmp/wt", force: true });
  await asking.before(removal);
  assert.equal(await check("edit"), "ask");
  assert.equal(await check("edit", { effect: "deny" }), "deny");
  assert.equal(await check("edit", { sessionID: "other" }), "allow");
  assert.equal(await check("shell"), "allow");
  await asking.after({ ...removal, status: "completed" });
  assert.equal(await check("edit"), "allow");

  const lookup = event(ALEXANDRIA_TOOL, { url: "u", alexandria: {} });
  await asking.before(lookup);
  assert.equal(await check(ALEXANDRIA_TOOL), "ask");
  await asking.after({ ...lookup, status: "error" });
  await asking.before(event(ALEXANDRIA_TOOL, { url: "u" }));
  await asking.before(event(ALEXANDRIA_TOOL, { url: "u", alexandria: null }));
  assert.equal(await check(ALEXANDRIA_TOOL), "allow");
});

test("without a permission hook, a call that must ask is refused", async () => {
  const mute = await build();
  assert.match(
    await refusal(mute, WORKTREE_TOOL, { directory: "/tmp/wt" }),
    /cannot ask/,
  );
  assert.match(
    await refusal(mute, ALEXANDRIA_TOOL, { alexandria: {} }),
    /cannot ask/,
  );
  assert.equal(await refusal(mute, ALEXANDRIA_TOOL, { url: "u" }), "");
});

test("the permission hook checks the resolved targets again", async () => {
  for (const [action, target] of [
    ["read", ".env"],
    ["edit", "plain-name"],
    ["edit", ".b-agentic/x"],
  ]) {
    const request = {
      sessionID: "root",
      action,
      resources: ["src/index.ts", target],
      effect: "allow",
    };
    await guard.evaluate(request);
    assert.equal(request.effect, "deny", `${action} ${target}`);
  }
  const fine = {
    sessionID: "root",
    action: "read",
    resources: [".b-agentic/active"],
    effect: "allow",
  };
  await guard.evaluate(fine);
  assert.equal(fine.effect, "allow");
});

test("a write to OpenCode or git configuration is raised to an ask, or refused without one", async () => {
  symlinkSync(join(repo, ".git"), join(repo, "gitdir"));
  for (const [tool, input] of /** @type {[string, any][]} */ ([
    ["write", { path: "opencode.json", content: "{}" }],
    ["edit", { path: ".opencode/agents/x.md" }],
    ["write", { path: ".git/config", content: "x" }],
    ["write", { path: "gitdir/config", content: "x" }],
    ["write", { path: join(work, "global", "opencode.jsonc"), content: "x" }],
    ["write", { path: join(work, "global", "notes.txt"), content: "x" }],
    ["patch", { patchText: patch("*** Add File: sub/opencode.json", "+{}") }],
  ])) {
    const asking = await build({ configDir: join(work, "global") });
    asking.setCanAsk(true);
    const call = event(tool, input);
    await asking.before(call);
    const request = {
      sessionID: "root",
      action: "edit",
      resources: ["x"],
      effect: "allow",
    };
    await asking.evaluate(request);
    assert.equal(request.effect, "ask", JSON.stringify(input));
    const silent = await build({ configDir: join(work, "global") });
    assert.match(await refusal(silent, tool, input), /cannot ask/);
  }
  const plain = await build({ configDir: join(work, "global") });
  plain.setCanAsk(true);
  await plain.before(event("write", { path: "src/opencode.ts", content: "" }));
  const request = {
    sessionID: "root",
    action: "edit",
    resources: ["src/opencode.ts"],
    effect: "allow",
  };
  await plain.evaluate(request);
  assert.equal(request.effect, "allow");
});

// AC-5
const done = (tool, input, extra) => ({
  ...event(tool, input, extra),
  status: "completed",
});
const idle = async (on, sessionID = "root", background = []) => {
  sent.length = 0;
  await on.idle({ sessionID, background });
  return sent.length;
};

test("an edit without a later check is reminded once", async () => {
  const gate = await build();
  await gate.after(done("write", { path: "src/index.ts" }));
  assert.equal(await idle(gate, "root", [{ kind: "subagent" }]), 0);
  assert.equal(await idle(gate), 1);
  assert.equal(sent[0][0], "root");
  assert.match(sent[0][1], /verify gate/);
  // The reminder's own turn edits again: not asked twice.
  await gate.after(done("edit", { path: "src/index.ts" }));
  assert.equal(await idle(gate), 0);
  assert.equal(await idle(gate), 0);
  // A later turn that edits is reminded again.
  await gate.after(done("patch", { patchText: patch("*** Add File: b.ts") }));
  assert.equal(await idle(gate), 1);
});

test("prose edits, failed edits, and a later check do not remind", async () => {
  const gate = await build();
  await gate.after(done("write", { path: "README.md" }));
  await gate.after({ ...done("write", { path: "a.ts" }), status: "error" });
  assert.equal(await idle(gate), 0);
  await gate.after(done("write", { path: "a.ts" }));
  await gate.after(done("shell", { command: "npm test" }));
  assert.equal(await idle(gate), 0);
  await gate.after(done("write", { path: "a.ts" }));
  await gate.after(done("shell", { command: "git status" }));
  assert.equal(await idle(gate), 1);
});

test("a subagent's edit arms the root, its shell does not disarm, and it is never reminded", async () => {
  const gate = await build();
  await gate.after(
    done("write", { path: "a.ts" }, { sessionID: "grandchild" }),
  );
  await gate.after(
    done("shell", { command: "npm test" }, { sessionID: "child" }),
  );
  assert.equal(await idle(gate, "child"), 0);
  assert.equal(await idle(gate), 1);
});

test("observe, off, and an interrupted run do not remind", async () => {
  for (const mode of ["observe", "off"]) {
    process.env.B_AGENTIC_GATE_MODE = mode;
    const gate = await build();
    await gate.after(done("write", { path: "a.ts" }));
    assert.equal(await idle(gate), 0, mode);
    delete process.env.B_AGENTIC_GATE_MODE;
  }
  const gate = await build();
  await gate.after(done("write", { path: "a.ts" }));
  gate.interrupted("root");
  assert.equal(await idle(gate), 0);
});

// AC-6
test("context goes to the session the user talks to; a subagent gets the shell line only", async () => {
  const context = await build();
  const lines = async (sessionID, hook = "context") => {
    const request = { sessionID, system: [] };
    await context[hook](request);
    return request.system.map((part) => part.text).join("\n");
  };
  scheduled.length = 0;
  assert.match(await lines("root"), /run 20261213-demo is in phase implement/);
  assert.doesNotMatch(await lines("root"), /shell context|spec context/);
  context.shellCreated({ shell: "/usr/bin/bash" });
  context.shellCreated({ shell: "bad\nshell" });
  assert.match(
    await lines("root"),
    /OpenCode shell tool shell: \/usr\/bin\/bash\./,
  );
  assert.match(
    await lines("child"),
    /^b-agentic shell context: OpenCode shell tool shell: \/usr\/bin\/bash\.\nb-agentic auto mode: paused [^\n]*$/,
  );
  context.setCanAsk(true);
  assert.match(await lines("child"), /\nb-agentic auto mode: active\./);
  assert.deepEqual(scheduled, [repo]);
  const compaction = await lines("root", "compaction");
  assert.match(compaction, /docs\/specs\/demo\.md/);
  assert.match(compaction, /run 20261213-demo/);
  assert.match(await lines("root"), /docs\/specs\/demo\.md/);
  assert.equal(scheduled.length, 2);
  assert.doesNotMatch(await lines("child", "compaction"), /run |spec/);
});

test("the shell tool gets the OpenCode helpers first on PATH", async () => {
  const configDir = join(work, "helpers-config");
  const guard = await build({ configDir });
  const bin = join(configDir, "b-agentic", "bin");
  const path = (...entries) => entries.join(delimiter);
  const event = {
    shell: "/usr/bin/bash",
    env: { PATH: path("/a", bin, "/b") },
  };
  guard.shellCreated(event);
  assert.equal(event.env.PATH, path(bin, "/a", "/b"));

  const bare = { shell: "/usr/bin/bash", env: {} };
  guard.shellCreated(bare);
  assert.equal(bare.env.PATH.split(delimiter)[0], bin);
  assert.ok(bare.env.PATH.split(delimiter).length > 1);
});

test("context errors inject nothing and do not throw", async () => {
  const failing = await build({
    session: async () => {
      throw new Error("lookup failed");
    },
  });
  const request = { sessionID: "root", system: [] };
  await failing.context(request);
  await failing.compaction(request);
  await failing.idle({ sessionID: "root", background: [] });
  await failing.after(done("write", { path: "a.ts" }));
  assert.deepEqual(request.system, []);
});

// The plugin's wiring, against a stand-in for OpenCode's plugin context.
test("only a known main session runs the helpers' writing forms without the user", async () => {
  const configDir = join(work, "helper-config");
  const bin = join(configDir, "b-agentic", "bin");
  mkdirSync(bin, { recursive: true });
  for (const name of ["b-run", "b-state", "b-snapshot"]) {
    writeFileSync(join(bin, name), "#!/bin/sh\n", { mode: 0o755 });
  }
  const helpers = await build({
    configDir,
    judgesFile: join(work, "no-judges.json"),
    home: join(work, "no-home"),
    // "lost" is a child whose lookup failed, so it shows no parent.
    session: async (id) =>
      id === "lost"
        ? { parentID: undefined, directory: repo, unknown: true }
        : session(id),
  });
  const effect = async (sessionID) => {
    const call = event("shell", { command: "b-state check" }, { sessionID });
    await helpers.before(call);
    const ask = {
      action: "shell",
      agent: "build",
      effect: "ask",
      sessionID,
      resources: ["b-state check"],
      source: { type: "tool", id: call.id },
    };
    await helpers.evaluate(ask);
    return ask.effect;
  };
  // Without the shell hook a bare name may be anything.
  assert.equal(await effect("root"), "ask");
  helpers.setHelpersOnPath(true);
  assert.equal(await effect("root"), "allow");
  assert.equal(await effect("child"), "ask");
  assert.equal(await effect("lost"), "ask");
  chmodSync(join(bin, "b-run"), 0o644);
  assert.equal(await effect("root"), "ask");
});

// AC-3
test("the end of a turn clears the judges' denial tally; a subagent still working does not", async () => {
  const denying = await build({
    configDir: join(work, "denial-config"),
    home: join(work, "no-home"),
    generate: {
      decisions: async () => ({ answers: [] }),
      text: async () => ({ text: "deny: no" }),
    },
  });
  denying.setCanAsk(true);
  const effect = async (sessionID = "root") => {
    const call = event("shell", { command: "npm test" }, { sessionID });
    await denying.before(call);
    const ask = {
      action: "shell",
      agent: "build",
      effect: "ask",
      sessionID,
      resources: ["npm test"],
      source: { type: "tool", id: call.id },
    };
    await denying.evaluate(ask);
    return ask.effect;
  };
  const escalate = async () => {
    // A subagent's denial counts toward the root session.
    assert.deepEqual(
      [await effect("root"), await effect("child"), await effect("root")],
      ["deny", "deny", "deny"],
    );
    assert.equal(await effect("root"), "ask");
  };

  await escalate();
  await denying.idle({ sessionID: "root", background: [{ kind: "subagent" }] });
  await denying.idle({ sessionID: "child", background: [] });
  assert.equal(await effect("root"), "ask");
  await denying.idle({ sessionID: "root", background: [] });
  assert.equal(await effect("root"), "deny");

  // An aborted run clears it too.
  await denying.idle({ sessionID: "root", background: [] });
  await escalate();
  denying.interrupted("root");
  assert.equal(await effect("root"), "deny");
});

test("the plugin attaches every hook and keeps going when one is missing", async () => {
  const hooks = {};
  const registrar = (domain) => ({
    hook: async (name, fn) => {
      hooks[`${domain}.${name}`] = fn;
    },
  });
  const stream = [{ type: "session.idle", data: { sessionID: "root" } }];
  const ctx = {
    location: { directory: repo },
    tool: registrar("tool"),
    permission: registrar("permission"),
    session: {
      ...registrar("session"),
      get: async ({ sessionID }) => ({
        parentID: parents[sessionID],
        location: { directory: repo },
      }),
      synthetic: async (request) =>
        sent.push([request.sessionID, request.text]),
    },
    shell: registrar("shell"),
    event: {
      subscribe: () =>
        (async function* () {
          while (stream.length > 0) yield stream.shift();
          await new Promise((resolve) => (ctx.push = resolve));
          yield ctx.pushed;
        })(),
    },
  };
  const files = { hooksDir, rulesFile, judgesFile };
  await register(ctx, files);
  assert.deepEqual(Object.keys(hooks).sort(), [
    "permission.evaluate",
    "session.compaction",
    "session.context",
    "session.experimental.idle",
    "shell.create.before",
    "tool.execute.after",
    "tool.execute.before",
  ]);
  await assert.rejects(
    hooks["tool.execute.before"](event("read", { path: ".env" })),
    /likely-secret/,
  );

  // Only an aborted or failed run clears the gate, whatever else the event stream delivers.
  const reminded = async (between) => {
    sent.length = 0;
    await hooks["tool.execute.after"](done("write", { path: "a.ts" }));
    await between();
    await hooks["session.experimental.idle"]({
      sessionID: "root",
      background: [],
    });
    const count = sent.length;
    await hooks["session.experimental.idle"]({
      sessionID: "root",
      background: [],
    });
    return count;
  };
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(await reminded(async () => {}), 1);
  assert.equal(
    await reminded(async () => {
      ctx.pushed = {
        type: "session.execution.interrupted",
        data: { sessionID: "root" },
      };
      ctx.push();
      await new Promise((resolve) => setImmediate(resolve));
    }),
    0,
  );

  // Without the tool hook nothing is checked before it runs, so file actions are denied.
  const detached = { ...ctx, tool: undefined };
  await register(detached, files);
  for (const [action, effect] of [
    ["read", "deny"],
    ["edit", "deny"],
    ["grep", "deny"],
    ["shell", "allow"],
    [ALEXANDRIA_TOOL, "deny"],
  ]) {
    const request = {
      sessionID: "root",
      action,
      resources: ["a"],
      effect: "allow",
    };
    await hooks["permission.evaluate"](request);
    assert.equal(request.effect, effect, action);
  }

  const bare = { ...ctx, permission: undefined, shell: undefined };
  delete hooks["tool.execute.before"];
  await register(bare, files);
  await assert.rejects(
    hooks["tool.execute.before"](event(WORKTREE_TOOL, {})),
    /cannot ask/,
  );
});

let failed = 0;
for (const [name, fn] of cases) {
  try {
    await fn();
    console.log(`guard case passed: ${name}`);
  } catch (error) {
    failed += 1;
    console.error(`guard case FAILED: ${name}\n${error.stack ?? error}`);
  }
}
rmSync(work, { recursive: true, force: true });
if (failed > 0) {
  console.error(`${failed} guard case(s) failed`);
  process.exit(1);
}
console.log("OpenCode guard cases passed.");
