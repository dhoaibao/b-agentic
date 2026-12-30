// Cases for the Pi guard core (pi/extensions/b-agentic/guard.mjs). Needs only
// node: no Pi, network, or credentials. The hook modules come from claude/hooks,
// the same files the installer copies next to the Pi extension.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  atLeast,
  buildShellContext,
  createGuard,
  FILE_TOOLS,
  loadCodegraphSession,
  piPath,
  piResolve,
  prependHelperPath,
  register,
} from "../../pi/extensions/b-agentic/guard.mjs";

const root = fileURLToPath(new URL("../..", import.meta.url));
const hooksDir = join(root, "claude", "hooks");
const work = mkdtempSync(join(tmpdir(), "pi-guard-"));
// Resolve parent symlinks (e.g. macOS /var -> /private/var) to match piResolve.
const realWork = realpathSync(work);
const cases = [];
const test = (name, fn) => cases.push([name, fn]);

const guard = await createGuard({
  hooksDir,
  // Keep this suite node-only by stubbing ripgrep tree listing on the shared guard.
  listFiles: () => ["src/index.ts"],
});
guard.setChildGateError("");
const ctx = { cwd: work, hasUI: false };
const call = (toolName, input, context = ctx) =>
  guard.toolCall({ toolName, input }, context);
const blocked = (result) => result?.block === true;

test("hook modules load from claude/hooks", () => {
  assert.equal(guard.loadError, "");
});

// AC-1
test("secret paths are blocked for every file tool", async () => {
  for (const [tool, input] of /** @type {[string, object][]} */ ([
    ["read", { path: "/repo/.env" }],
    ["edit", { path: "config/.env.production", edits: [] }],
    ["write", { path: "keys/server.pem", content: "x" }],
    ["grep", { pattern: "x", path: "aws-credentials.json" }],
    ["grep", { pattern: "x", glob: "**/secrets.yaml" }],
    // Only one single exclusion is exempt: not a list that also names a
    // secret, an escaped `!`, or a find pattern.
    ["grep", { pattern: "x", glob: "!.env,*.pem" }],
    ["grep", { pattern: "x", glob: "!a *.pem" }],
    ["grep", { pattern: "x", glob: "\\!.env" }],
    ["find", { pattern: "!.env" }],
    ["find", { pattern: "**/.env" }],
    ["ls", { path: "app/.env.local" }],
  ])) {
    const result = await call(tool, input);
    assert.ok(
      blocked(result),
      `${tool} ${JSON.stringify(input)} must be blocked`,
    );
    assert.match(result.reason, /likely-secret path/);
  }
});

test("ordinary paths and .env.example are allowed", async () => {
  for (const [tool, input] of /** @type {[string, object][]} */ ([
    ["read", { path: "src/index.ts" }],
    ["read", { path: ".env.example" }],
    ["edit", { path: "README.md", edits: [] }],
    ["grep", { pattern: "x", glob: "*.ts" }],
    ["find", { pattern: "*.md" }],
    ["ls", {}],
  ])) {
    assert.equal(
      await call(tool, input),
      undefined,
      `${tool} ${JSON.stringify(input)}`,
    );
  }
});

test("tools outside the file tools are not path-checked", async () => {
  assert.equal(await call("bash", { command: "cat .env" }), undefined);
  assert.equal(await call("mcp__fake__lookup", { path: ".env" }), undefined);
});

test(".b-agentic writes are blocked and reads are allowed", async () => {
  for (const tool of ["edit", "write"]) {
    const result = await call(tool, { path: ".b-agentic/runs/x/spec.md" });
    assert.ok(blocked(result), `${tool} on .b-agentic must be blocked`);
    assert.match(
      result.reason,
      /written only by b-run write <kind> and b-state;/,
    );
  }
  assert.equal(
    await call("read", { path: ".b-agentic/runs/x/spec.md" }),
    undefined,
  );
});

test(".b-agentic is refused in any letter case, and only as a whole component", async () => {
  for (const path of [
    ".B-Agentic/runs/x/spec.md",
    "sub/.B-AGENTIC/state.json",
  ]) {
    for (const tool of ["edit", "write"]) {
      assert.ok(blocked(await call(tool, { path })), `${tool} on ${path}`);
    }
    assert.equal(await call("read", { path }), undefined, `read ${path}`);
  }
  for (const path of ["docs/B-Agentic-notes.md", "x.B-AGENTIC"]) {
    assert.equal(await call("write", { path }), undefined, path);
  }
});

test("symlinks and .. cannot hide .b-agentic", async () => {
  mkdirSync(join(work, ".b-agentic", "runs"), { recursive: true });
  symlinkSync(join(work, ".b-agentic"), join(work, "link"));
  assert.ok(
    blocked(await call("write", { path: "link/runs/x.md", content: "x" })),
  );
  assert.ok(
    blocked(
      await call("edit", { path: "sub/../.b-agentic/state.json", edits: [] }),
    ),
  );
});

test("the spellings Pi normalizes cannot hide a protected path", async () => {
  assert.equal(piPath("@.env"), ".env");
  assert.equal(piPath("a\u00A0b"), "a b");
  assert.equal(piPath("file:///tmp/x/.env"), "/tmp/x/.env");
  for (const [tool, input] of /** @type {[string, object][]} */ ([
    ["read", { path: "@.env" }],
    ["read", { path: "file://" + join(work, ".env") }],
    ["edit", { path: "@.b-agentic/runs/x/spec.md", edits: [] }],
    ["write", { path: "file://" + join(work, ".b-agentic", "x.md") }],
    ["write", { path: "~/../../" + join(work, ".b-agentic", "x.md") }],
    ["write", { path: "@sub/../.b-agentic/state.json", content: "x" }],
  ])) {
    assert.ok(
      blocked(await call(tool, input)),
      `${tool} ${JSON.stringify(input)} must be blocked`,
    );
  }
  assert.equal(await call("read", { path: "@src/index.ts" }), undefined);
});

test("a symlink to a likely-secret file is refused by its target name", async () => {
  writeFileSync(join(work, "plain.txt"), "ok\n");
  symlinkSync(join(work, "plain.txt"), join(work, "to-plain"));
  writeFileSync(join(work, ".env"), "TOKEN=1\n");
  symlinkSync(join(work, ".env"), join(work, "notes-link"));
  const result = await call("read", { path: "notes-link" });
  assert.ok(blocked(result));
  assert.match(result.reason, /likely-secret path/);
  assert.equal(await call("read", { path: "to-plain" }), undefined);
});

test("Pi collapses .. before links apply, and a dangling link resolves to its target", async () => {
  mkdirSync(join(work, "deep", "sub"), { recursive: true });
  symlinkSync(join(work, "deep", "sub"), join(work, "d"));
  symlinkSync(join(work, ".env"), join(work, "envlink"));
  // Pi opens <cwd>/envlink (the .. is collapsed first); the OS order would not.
  assert.equal(piResolve("d/../envlink", work), join(realWork, ".env"));
  const hidden = await call("read", { path: "d/../envlink" });
  assert.ok(blocked(hidden));
  assert.match(hidden.reason, /likely-secret path/);
  // A write through a dangling link creates its target.
  symlinkSync(
    join(work, ".b-agentic", "runs", "created.md"),
    join(work, "dangling"),
  );
  assert.equal(
    piResolve("dangling", work),
    join(realWork, ".b-agentic", "runs", "created.md"),
  );
  assert.ok(blocked(await call("write", { path: "dangling", content: "x" })));
  symlinkSync(join(work, "no-such-dir", "key.pem"), join(work, "dangling-pem"));
  assert.ok(
    blocked(await call("write", { path: "dangling-pem", content: "x" })),
  );
  assert.equal(
    await call("write", { path: "new-file.ts", content: "x" }),
    undefined,
  );
});

test("a .. inside a link target applies after the links before it", async () => {
  mkdirSync(join(work, ".b-agentic", "runs"), { recursive: true });
  symlinkSync(join(work, ".b-agentic", "runs"), join(work, "toruns"));
  // Lexically a/../x.md is x.md; the OS expands toruns first, so it lands in .b-agentic.
  symlinkSync("toruns/../created.md", join(work, "nested"));
  assert.equal(
    piResolve("nested", work),
    join(realWork, ".b-agentic", "created.md"),
  );
  assert.ok(blocked(await call("write", { path: "nested", content: "x" })));
});

// Pi's read tool falls back to other spellings of an absent path.
test("a read fallback spelling that is a link to a secret is refused", async () => {
  writeFileSync(join(work, ".env"), "TOKEN=1\n");
  symlinkSync(join(work, ".env"), join(work, "it\u2019s.txt"));
  const result = await call("read", { path: "it's.txt" });
  assert.ok(blocked(result));
  assert.match(result.reason, /likely-secret path/);
  assert.equal(await call("read", { path: "it's-not-there.txt" }), undefined);
  // Only read falls back; edit and write open the path as written.
  assert.equal(
    await call("write", { path: "it's.txt", content: "x" }),
    undefined,
  );
});

// A directory grep is checked against the files it would search.
const grepWith = async (files, input = { pattern: "x", path: "." }) => {
  const searched = [];
  const g = await createGuard({
    hooksDir,
    listFiles: (request) => {
      searched.push(request);
      if (files instanceof Error) throw files;
      return files;
    },
  });
  return {
    result: await g.toolCall({ toolName: "grep", input }, ctx),
    searched,
  };
};

test("a directory grep that would search a likely-secret file is refused", async () => {
  const { result, searched } = await grepWith(["src/a.ts", ".env.local"]);
  assert.ok(blocked(result));
  assert.match(result.reason, /\.env\.local/);
  assert.equal(searched[0].dir, realWork);
  for (const name of [
    "weird-1- name.env",
    "foo.env.\nbar",
    "dir\n.env",
    "deep/credentials.json",
  ]) {
    const refused = await grepWith(["ok.ts", name]);
    assert.ok(blocked(refused.result), JSON.stringify(name));
    assert.ok(refused.result.reason.includes(JSON.stringify(name)));
  }
});

test("a directory grep over ordinary files, or narrowed by a glob, passes", async () => {
  assert.equal((await grepWith(["a.ts", ".env.example"])).result, undefined);
  const narrowed = await grepWith(["a.ts"], {
    pattern: "x",
    path: ".",
    glob: "*.ts",
  });
  assert.equal(narrowed.result, undefined);
  assert.equal(narrowed.searched[0].glob, "*.ts");
});

test("a grep glob that only excludes passes unless a secret is still listed", async () => {
  for (const glob of ["!.env", "!*.env", "!**/*.pem", "!{.env,.env.*}"]) {
    const input = { pattern: "x", path: ".", glob };
    const clean = await grepWith(["a.ts"], input);
    assert.equal(clean.result, undefined, glob);
    assert.equal(clean.searched[0].glob, glob);
    const left = await grepWith(["a.ts", ".env.local"], input);
    assert.ok(blocked(left.result), glob);
    assert.match(left.result.reason, /would search likely-secret file/);
    assert.match(left.result.reason, /\.env\.local/);
  }
});

test("a failure to list the search tree refuses the grep", async () => {
  const { result } = await grepWith(new Error("rg is missing"));
  assert.ok(blocked(result));
  assert.match(result.reason, /rg is missing/);
});

test("a grep on one file is checked by name only and lists nothing", async () => {
  writeFileSync(join(work, "one.txt"), "x\n");
  const one = await grepWith(["unused"], { pattern: "x", path: "one.txt" });
  assert.equal(one.result, undefined);
  assert.equal(one.searched.length, 0);
  assert.ok(
    blocked((await grepWith([], { pattern: "x", path: ".env" })).result),
  );
});

test("a malformed input does not crash the guard", async () => {
  assert.equal(await call("read", null), undefined);
  assert.equal(await call("read", { path: 7 }), undefined);
});

// AC-2
test("an unloadable hook module blocks every file tool and the alexandria tool", async () => {
  const broken = await createGuard({
    hooksDir,
    loader: async () => {
      throw new Error("module missing");
    },
  });
  assert.match(broken.loadError, /module missing/);
  for (const tool of [
    ...Object.keys(FILE_TOOLS),
    "mcp__firecrawl__firecrawl_scrape",
  ]) {
    const result = await broken.toolCall(
      { toolName: tool, input: { path: "a.txt" } },
      ctx,
    );
    assert.ok(blocked(result), `${tool} must be blocked`);
    assert.match(result.reason, /guard unavailable/);
  }
  assert.equal(
    await broken.toolCall({ toolName: "bash", input: {} }, ctx),
    undefined,
  );
  assert.equal(broken.userBash({ command: "ls" }).result.exitCode, 1);
  // Child gating can look complete, but a child loads the same broken guard.
  broken.setChildGateError("");
  const child = await broken.toolCall(
    { toolName: "subagent", input: { agent: "b-reviewer" } },
    ctx,
  );
  assert.ok(blocked(child), "a degraded guard must not admit a child");
  assert.match(child.reason, /hook modules failed to load/);
});

test("a thrown hook error blocks the call", async () => {
  const throwing = await createGuard({
    hooksDir,
    loader: async () => ({
      pathGuard: {
        agenticWrites() {
          throw new Error("boom");
        },
        blockedPaths: () => [],
        canonicalPath: (path) => path,
      },
      alexandria: { GUARDED_TOOL: "x" },
    }),
  });
  const result = await throwing.toolCall(
    { toolName: "read", input: { path: "a" } },
    ctx,
  );
  assert.ok(blocked(result));
  assert.match(result.reason, /guard error \(boom\)/);
});

test("subagent launches are refused until child gating registers, and when it fails or loses an entry", async () => {
  const solo = { toolName: "subagent", input: { agent: "b-reviewer" } };
  const parallel = {
    toolName: "subagent",
    input: {
      workflow: "parallel",
      args: { tasks: [{ agent: "b-worker", task: "x", cwd: work }] },
    },
  };
  const launch = {
    toolName: "subagent_launch",
    input: { agent: "b-worker", cwd: work },
  };
  // Every other tool of the subagent family is gated by its name prefix.
  const others = ["subagent_resume", "subagent_workflow"].map((toolName) => ({
    toolName,
    input: {},
  }));
  const fresh = await createGuard({ hooksDir });
  assert.ok(blocked(await fresh.toolCall(solo, ctx)), "starts closed");
  assert.ok(
    blocked(await fresh.toolCall(parallel, ctx)),
    "parallel starts closed",
  );
  assert.ok(blocked(await fresh.toolCall(launch, ctx)), "launch starts closed");
  for (const call of others)
    assert.ok(
      blocked(await fresh.toolCall(call, ctx)),
      `${call.toolName} starts closed`,
    );
  assert.match((await fresh.toolCall(solo, ctx)).reason, /not registered yet/);
  fresh.setChildGateError("");
  assert.equal(await fresh.toolCall(solo, ctx), undefined);
  assert.equal(await fresh.toolCall(parallel, ctx), undefined);
  assert.equal(await fresh.toolCall(launch, ctx), undefined);
  for (const call of others)
    assert.equal(await fresh.toolCall(call, ctx), undefined);
  fresh.setChildGateError("registration failed");
  assert.ok(blocked(await fresh.toolCall(solo, ctx)));
  assert.ok(blocked(await fresh.toolCall(parallel, ctx)));
  assert.ok(blocked(await fresh.toolCall(launch, ctx)));
  for (const call of others)
    assert.ok(blocked(await fresh.toolCall(call, ctx)));
  assert.equal(
    await fresh.toolCall({ toolName: "bash", input: {} }, ctx),
    undefined,
  );

  const lost = await createGuard({
    hooksDir,
    childEntries: [join(work, "gone", "entry.js")],
  });
  lost.setChildGateError("");
  const result = await lost.toolCall(solo, ctx);
  assert.ok(blocked(result));
  assert.match(result.reason, /gone.entry\.js is missing/);
});

// AC-3
const userBash = (command) => guard.userBash({ command });

test("user_bash refuses secret paths and returns a refusal result", () => {
  for (const command of [
    "cat .env",
    "cat 'config/.env.production'",
    "grep x < keys/server.pem",
    "scp aws-credentials.json host:",
    "FOO=secrets.yaml cat $FOO",
  ]) {
    const out = userBash(command);
    assert.deepEqual(
      { ...out.result, output: undefined },
      { output: undefined, exitCode: 1, cancelled: false, truncated: false },
      command,
    );
    assert.match(out.result.output, /likely-secret path/);
  }
});

test("user_bash refuses .b-agentic unless the command is plain inspection", () => {
  for (const command of [
    "echo x > .b-agentic/active",
    "echo x > .B-Agentic/active",
    "echo x > .b-agentic*",
    "echo x > .b-agentic.*",
    "echo x > .b-agentic./active",
    "echo x > .b-agentic.",
    "rm -rf .B-AGENTIC/runs",
    "rm -rf .b-agentic/runs",
    "sed -i s/a/b/ .b-agentic/runs/x/state.json",
  ]) {
    const out = userBash(command);
    assert.equal(out.result.exitCode, 1, command);
    assert.match(out.result.output, /\.b-agentic/);
  }
  for (const command of [
    "ls .b-agentic",
    "ls .B-AGENTIC",
    "touch .B-Agentic.md",
    "touch .b-agentic.md",
    "cat .b-agentic/runs/x/spec.md",
    "git status --short",
    "npm test",
    "cat .env.example",
  ]) {
    assert.equal(userBash(command), undefined, command);
  }
});

test("user_bash never throws on odd input", () => {
  for (const command of [undefined, null, 7, {}]) {
    assert.equal(userBash(command), undefined);
  }
});

test("a user_bash guard error refuses instead of throwing", async () => {
  const failing = await createGuard({
    hooksDir,
    loader: async () => ({
      pathGuard: {
        blockedPaths() {
          throw new Error("boom");
        },
      },
    }),
  });
  const out = failing.userBash({ command: "ls" });
  assert.equal(out.result.exitCode, 1);
  assert.match(out.result.output, /guard error \(boom\)/);
});

// AC-4
const edited = (path, isError = false, g = guard) =>
  g.toolResult({ toolName: "write", input: { path }, isError });
const settle = (g = guard, outcome = "completed") =>
  g.beforeSettle({ outcome, entries: [{ keep: true }] });
const withMode = async (mode, fn) => {
  const previous = process.env.B_AGENTIC_GATE_MODE;
  if (mode === undefined) delete process.env.B_AGENTIC_GATE_MODE;
  else process.env.B_AGENTIC_GATE_MODE = mode;
  try {
    return await fn();
  } finally {
    if (previous === undefined) delete process.env.B_AGENTIC_GATE_MODE;
    else process.env.B_AGENTIC_GATE_MODE = previous;
  }
};

test("the verify gate reminds once after an edit and then lets the run settle", async () => {
  await withMode(undefined, () => {
    guard.settled();
    edited("src/a.ts");
    const reminder = settle();
    assert.equal(reminder.continue, true);
    assert.equal(reminder.entries.length, 2);
    assert.deepEqual(reminder.entries[0], { keep: true });
    assert.match(reminder.entries[1].content, /verify gate/);
    edited("src/b.ts");
    assert.equal(settle(), undefined, "no second reminder in the same run");
    guard.settled();
    assert.equal(settle(), undefined, "nothing is dirty after the run settles");
  });
});

test("prose edits, failed edits, and inspection shell commands do not arm or clear it", async () => {
  await withMode(undefined, () => {
    guard.settled();
    edited("notes.md");
    edited("src/a.ts", true);
    assert.equal(settle(), undefined);
    edited("src/a.ts");
    guard.toolResult({
      toolName: "bash",
      input: { command: "rg foo src" },
      isError: false,
    });
    assert.ok(settle(), "inspection must not count as a check");
    guard.settled();
    edited("src/a.ts");
    guard.toolResult({
      toolName: "bash",
      input: { command: "npm test" },
      isError: false,
    });
    assert.equal(settle(), undefined, "a real command counts as a check");
    guard.settled();
  });
});

test("an aborted or failed run is not reminded", async () => {
  await withMode(undefined, () => {
    edited("src/a.ts");
    for (const outcome of ["aborted", "error"]) {
      assert.equal(settle(guard, outcome), undefined, outcome);
    }
    guard.settled();
  });
});

test("gate modes off and observe give no reminder", async () => {
  for (const mode of ["off", "observe"]) {
    await withMode(mode, () => {
      guard.settled();
      edited("src/a.ts");
      assert.equal(settle(), undefined, mode);
      guard.settled();
    });
  }
  await withMode("typo", () => {
    guard.settled();
    edited("src/a.ts");
    assert.ok(settle(), "an unknown mode is enforce");
    guard.settled();
  });
});

// AC-5: context injection equals the Claude hook output for the same project.
const project = join(work, "project");
mkdirSync(join(project, "docs", "specs"), { recursive: true });
writeFileSync(
  join(project, "docs", "specs", "feature.md"),
  "# Feature\n\nStatus: approved\n",
);
const runId = "20261113-demo";
mkdirSync(join(project, ".b-agentic", "runs", runId), { recursive: true });
writeFileSync(join(project, ".b-agentic", "active"), `${runId}\n`);
writeFileSync(
  join(project, ".b-agentic", "runs", runId, "state.json"),
  JSON.stringify({ run_id: runId, phase: "implement" }),
);
const specHook = await import(join(hooksDir, "b-spec-context.mjs"));
const runHook = await import(join(hooksDir, "b-run-context.mjs"));
const expectedSpec = specHook.buildContext(specHook.approvedSpecs(project));
const expectedRun = runHook.buildContext(runHook.activeRun(project));

test("startup, resume, and new sessions queue only the run context", () => {
  assert.ok(expectedRun && expectedSpec, "fixture builds both contexts");
  for (const reason of ["startup", "resume", "new"]) {
    guard.sessionStart(reason, project);
    const queued = guard.takeContext();
    assert.equal(queued.content, expectedRun, reason);
    assert.equal(queued.display, false);
  }
  for (const reason of ["reload", "fork"]) {
    guard.sessionStart(reason, project);
    assert.equal(guard.takeContext(), undefined, reason);
  }
});

test("compaction queues the spec context and the run context, then clears", () => {
  guard.compacted(project);
  assert.equal(guard.takeContext().content, `${expectedSpec}\n${expectedRun}`);
  assert.equal(guard.takeContext(), undefined);
});

test("a project without specs or a run queues nothing", () => {
  guard.compacted(work);
  guard.sessionStart("startup", work);
  assert.equal(guard.takeContext(), undefined);
});

// AC-6
const scrape = (input) => ({
  toolName: "mcp__firecrawl__firecrawl_scrape",
  input,
});

test("an alexandria argument asks through ctx.ui.confirm and is blocked headless", async () => {
  const asked = [];
  const ui = (answer) => ({
    cwd: work,
    hasUI: true,
    ui: {
      confirm: async (...args) => {
        asked.push(args);
        return answer;
      },
    },
  });
  const withArg = scrape({ url: "https://x.test", alexandria: { q: 1 } });
  assert.equal(await guard.toolCall(withArg, ui(true)), undefined);
  assert.equal(asked.length, 1);
  assert.ok(blocked(await guard.toolCall(withArg, ui(false))));
  assert.ok(blocked(await guard.toolCall(withArg, ctx)), "headless");
  assert.ok(
    blocked(await guard.toolCall(withArg, { cwd: work, hasUI: true, ui: {} })),
    "no confirm function",
  );
  const throwing = {
    cwd: work,
    hasUI: true,
    ui: {
      confirm() {
        throw new Error("prompt failed");
      },
    },
  };
  assert.ok(blocked(await guard.toolCall(withArg, throwing)));
});

test("firecrawl_scrape without an alexandria argument is not asked", async () => {
  assert.equal(
    await guard.toolCall(scrape({ url: "https://x.test" }), ctx),
    undefined,
  );
  assert.equal(
    await guard.toolCall(scrape({ url: "u", alexandria: null }), ctx),
    undefined,
  );
});

// AC-7
const REGISTRATIONS = [];
const fakeBundle = {
  registerRequiredChildExtensions(options) {
    const entry = { options, disposed: false };
    REGISTRATIONS.push(entry);
    return {
      dispose() {
        entry.disposed = true;
      },
    };
  },
};
const touch = (path) => {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, "export default 1;\n");
};
const subagentsEntry = (dir) =>
  join(
    dir,
    "npm",
    "node_modules",
    "pi-subagents",
    "bundle",
    "required-child-extensions.js",
  );
const permissionEntry = (dir) =>
  join(
    dir,
    "npm",
    "node_modules",
    "@gotgenes",
    "pi-permission-system",
    "src",
    "index.ts",
  );
const entryPath = join(root, "pi", "extensions", "b-agentic", "index.ts");
const fakePi = () => {
  const handlers = {};
  return {
    handlers,
    on(name, handler) {
      handlers[name] = handler;
    },
  };
};
const sessionCtx = {
  cwd: work,
  hasUI: false,
  sessionManager: { getSessionId: () => "session-1" },
};
/** @param {string} name @param {{ subagents?: boolean, permission?: boolean, bundle?: object }} options */
const loaded = async (name, { subagents, permission, bundle = fakeBundle }) => {
  const agentDir = join(work, `agent-${name}`);
  mkdirSync(agentDir, { recursive: true });
  if (subagents) touch(subagentsEntry(agentDir));
  if (permission) touch(permissionEntry(agentDir));
  const pi = fakePi();
  REGISTRATIONS.length = 0;
  await register(pi, {
    version: "1.6.0",
    entryPath,
    hooksDir,
    agentDir,
    importModule: async () => bundle,
  });
  return {
    agentDir,
    pi,
    start: () => pi.handlers.session_start({ reason: "startup" }, sessionCtx),
    subagent: () =>
      pi.handlers.tool_call(
        { toolName: "subagent", input: { agent: "b-reviewer" } },
        sessionCtx,
      ),
  };
};
const refusedFor = (result, pattern) => {
  assert.ok(blocked(result), "the subagent launch must be refused");
  assert.match(result.reason, /child sessions cannot be gated/);
  assert.match(result.reason, pattern);
};

test("a Pi version below the floor, or a missing event API, throws at load", async () => {
  for (const version of ["1.5.9", "0.99.0", "", "dev"]) {
    await assert.rejects(
      register(fakePi(), { version, entryPath, hooksDir }),
      /needs Pi 1\.6\.0 or newer/,
      version,
    );
  }
  await assert.rejects(
    register({}, { version: "1.6.0", entryPath, hooksDir }),
    /event API/,
  );
  assert.equal(atLeast("1.6.0"), true);
  assert.equal(atLeast("1.10.2"), true);
  assert.equal(atLeast("2.0.0"), true);
  assert.equal(atLeast("1.6.0-beta.1"), true);
  assert.equal(atLeast("1.5.99"), false);
});

test("the Pi helper folder goes first on PATH exactly once", async () => {
  const pi = "/home/u/.pi/agent/b-agentic/bin";
  const claude = "/home/u/.claude/b-agentic/bin";
  const path = (...entries) => entries.join(delimiter);
  for (const [before, after] of [
    [path("/usr/bin", "/bin"), path(pi, "/usr/bin", "/bin")],
    [path("/usr/bin", pi, "/bin", pi), path(pi, "/usr/bin", "/bin")],
    [path(claude, pi, "/usr/bin"), path(pi, claude, "/usr/bin")],
    [path(pi, "/usr/bin", ""), path(pi, "/usr/bin", "")],
  ]) {
    const env = { PATH: before };
    prependHelperPath(env, pi);
    assert.equal(env.PATH, after, before);
    prependHelperPath(env, pi);
    assert.equal(env.PATH, after, `repeated: ${before}`);
  }
  for (const env of [{}, { PATH: "" }]) {
    const before = { ...env };
    prependHelperPath(env, pi);
    assert.deepEqual(env, before);
  }
});

test("register puts the helper folder it is given first on PATH", async () => {
  const env = { PATH: "/usr/bin" };
  const binDir = join(work, "helper-bin");
  await register(fakePi(), {
    version: "1.6.0",
    entryPath,
    hooksDir,
    agentDir: join(work, "agent-path"),
    binDir,
    env,
  });
  assert.equal(env.PATH, [binDir, "/usr/bin"].join(delimiter));
});

test("register wires every event the guard uses", async () => {
  const run = await loaded("wired", { subagents: true, permission: true });
  assert.deepEqual(Object.keys(run.pi.handlers).sort(), [
    "agent_before_settle",
    "agent_settled",
    "before_agent_start",
    "context",
    "session_compact",
    "session_shutdown",
    "session_start",
    "tool_call",
    "tool_result",
    "user_bash",
  ]);
  assert.equal(run.pi.handlers.before_agent_start(), undefined);
  assert.equal(run.pi.handlers.context({ messages: [] }), undefined);
});

test("buildShellContext reports effective Pi shell and notes differing SHELL safely", () => {
  const defaultConfig = () => ({ shell: "/bin/bash", args: ["-c"] });
  assert.equal(
    buildShellContext({
      getShellConfig: defaultConfig,
      getShellPath: () => undefined,
      env: { SHELL: "/bin/zsh" },
    }),
    "b-agentic shell context: Pi Bash tool shell: /bin/bash (SHELL differs: /bin/zsh).",
  );
  assert.equal(
    buildShellContext({
      getShellConfig: defaultConfig,
      getShellPath: () => undefined,
      env: { SHELL: "/bin/bash" },
    }),
    "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
  );
  assert.equal(
    buildShellContext({
      getShellConfig: (custom) => ({
        shell: custom ?? "/bin/bash",
        args: ["-c"],
      }),
      getShellPath: () => "/opt/bin/bash",
      env: { SHELL: "/bin/zsh" },
    }),
    "b-agentic shell context: Pi Bash tool shell: /opt/bin/bash (SHELL differs: /bin/zsh).",
  );
  // Matches Pi's SettingsManager.getShellPath(): expands file:// and ~ without trimming whitespace.
  assert.equal(
    buildShellContext({
      getShellConfig: (custom) => ({ shell: custom ?? "/bin/bash" }),
      getShellPath: () => "file:///bin/sh",
      env: { SHELL: "/bin/zsh" },
    }),
    "b-agentic shell context: Pi Bash tool shell: /bin/sh (SHELL differs: /bin/zsh).",
  );
  assert.equal(
    buildShellContext({
      getShellConfig: (custom) => ({ shell: custom ?? "/bin/bash" }),
      getShellPath: () => "~/bin/zsh",
      homeDir: "/home/probe",
      env: { SHELL: "/bin/bash" },
    }),
    "b-agentic shell context: Pi Bash tool shell: /home/probe/bin/zsh (SHELL differs: /bin/bash).",
  );
  assert.equal(
    buildShellContext({
      getShellConfig: (custom) => {
        if (custom === "/bin/bash ")
          throw new Error("Custom shell path not found");
        return { shell: custom ?? "/bin/bash" };
      },
      getShellPath: () => "/bin/bash ",
      env: { SHELL: "/bin/zsh" },
    }),
    "",
  );
  // Reject controls and Unicode line/paragraph separators everywhere, including edges.
  for (const unsafe of [
    "/bin/zsh\nevil",
    " /bin/zsh\n",
    "/bin/zsh\u2028evil",
    "/bin/zsh\u2029",
  ]) {
    assert.equal(
      buildShellContext({
        getShellConfig: defaultConfig,
        getShellPath: () => undefined,
        env: { SHELL: unsafe },
      }),
      "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
    );
    assert.equal(
      buildShellContext({
        getShellConfig: defaultConfig,
        getShellPath: () => unsafe,
        env: { SHELL: "/bin/zsh" },
      }),
      "",
    );
    assert.equal(
      buildShellContext({
        getShellConfig: () => ({ shell: unsafe }),
        getShellPath: () => undefined,
        env: { SHELL: "/bin/zsh" },
      }),
      "",
    );
  }
  assert.equal(
    buildShellContext({
      getShellConfig: () => {
        throw new Error("missing custom shell");
      },
      getShellPath: () => "/missing/shell",
      env: { SHELL: "/bin/zsh" },
    }),
    "",
  );
  assert.equal(buildShellContext({}), "");
});

test("Pi shell context fires on supported starts and compaction, stays one-shot, and isolates failures", async () => {
  let shellSetting = undefined;
  let forceEmpty = false;
  let forceThrow = false;
  const g = await createGuard({
    hooksDir,
    listFiles: () => ["src/index.ts"],
    shellContext: () => {
      if (forceThrow) throw new Error("shell disappeared");
      if (forceEmpty) return "";
      return buildShellContext({
        getShellConfig: (custom) => ({ shell: custom ?? "/bin/bash" }),
        getShellPath: () => shellSetting,
        env: { SHELL: "/bin/zsh" },
      });
    },
  });
  const baseMsg = { role: "user", content: "hi", timestamp: 1 };
  for (const reason of ["startup", "resume", "new"]) {
    g.sessionStart(reason, work);
    const out = g.injectShellContext({ messages: [baseMsg] });
    assert.equal(out.messages.length, 2, reason);
    assert.equal(out.messages[1].customType, "b-agentic-shell-context");
    assert.equal(
      out.messages[1].content,
      "b-agentic shell context: Pi Bash tool shell: /bin/bash (SHELL differs: /bin/zsh).",
    );
    assert.equal(
      g.injectShellContext({ messages: [baseMsg] }),
      undefined,
      `${reason} one-shot`,
    );
  }
  for (const reason of ["reload", "fork"]) {
    g.sessionStart(reason, work);
    assert.equal(
      g.injectShellContext({ messages: [baseMsg] }),
      undefined,
      reason,
    );
  }
  // Same-run compaction retry: compacted without before_agent_start still delivers via context.
  shellSetting = "/opt/bin/bash";
  g.compacted(project);
  const runQueued = g.takeContext();
  assert.ok(
    runQueued.content.includes("b-agentic run context"),
    "run context untouched",
  );
  assert.ok(
    !runQueued.content.includes("shell context"),
    "shell context stays separate",
  );
  const afterCompact = g.injectShellContext({ messages: [baseMsg] });
  assert.equal(
    afterCompact.messages[1].content,
    "b-agentic shell context: Pi Bash tool shell: /opt/bin/bash (SHELL differs: /bin/zsh).",
  );
  assert.equal(g.injectShellContext({ messages: [baseMsg] }), undefined);

  // Stale pending shell notice is cleared when an eligible refresh resolves empty or throws, while run/spec context stays intact.
  shellSetting = undefined;
  g.sessionStart("resume", project);
  forceEmpty = true;
  g.compacted(project);
  assert.ok(g.takeContext().content.includes("b-agentic run context"));
  assert.equal(g.injectShellContext({ messages: [baseMsg] }), undefined);

  forceEmpty = false;
  g.sessionStart("resume", project);
  forceThrow = true;
  g.sessionStart("startup", project);
  assert.ok(g.takeContext().content.includes("b-agentic run context"));
  assert.equal(g.injectShellContext({ messages: [baseMsg] }), undefined);
  forceThrow = false;

  // Failure isolation: broken Claude hook loader does not stop shell context; throwing shellContext does not break run/spec context.
  const brokenHooks = await createGuard({
    hooksDir,
    loader: async () => {
      throw new Error("missing hook");
    },
    shellContext: () =>
      "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
  });
  brokenHooks.sessionStart("startup", project);
  assert.equal(brokenHooks.takeContext(), undefined);
  assert.equal(
    brokenHooks.injectShellContext({ messages: [] }).messages[0].content,
    "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
  );

  const throwingShell = await createGuard({
    hooksDir,
    shellContext: () => {
      throw new Error("shell boom");
    },
  });
  throwingShell.sessionStart("startup", project);
  assert.ok(
    throwingShell.takeContext().content.includes("b-agentic run context"),
  );
  assert.equal(throwingShell.injectShellContext({ messages: [] }), undefined);
});

test("register wires pi.getSettings().shellPath and getShellConfig into context", async () => {
  const agentDir = join(work, "agent-shell");
  mkdirSync(agentDir, { recursive: true });
  const pi = {
    handlers: {},
    on(name, handler) {
      this.handlers[name] = handler;
    },
    getSettings: () => ({ shellPath: "/custom/zsh" }),
  };
  await register(pi, {
    version: "1.6.0",
    entryPath,
    hooksDir,
    agentDir,
    env: { SHELL: "/bin/bash" },
    getShellConfig: (custom) => ({ shell: custom ?? "/bin/bash" }),
  });
  await pi.handlers.session_start({ reason: "startup" }, sessionCtx);
  const res = pi.handlers.context({ messages: [] });
  assert.equal(
    res.messages[0].content,
    "b-agentic shell context: Pi Bash tool shell: /custom/zsh (SHELL differs: /bin/bash).",
  );
});

test("with both entries the guard and the permission system are required for every child", async () => {
  const run = await loaded("complete", { subagents: true, permission: true });
  refusedFor(await run.subagent(), /not registered yet/);
  await run.start();
  assert.deepEqual(
    REGISTRATIONS.map((entry) => entry.options),
    [
      {
        sessionId: "session-1",
        extensions: [
          { id: "b-agentic-guard", path: entryPath },
          { id: "pi-permission-system", path: permissionEntry(run.agentDir) },
        ],
        requireForAllRunners: true,
      },
    ],
  );
  assert.equal(await run.subagent(), undefined, "a gated launch is allowed");
  await run.pi.handlers.session_shutdown();
  assert.equal(REGISTRATIONS[0].disposed, true);
});

test("a missing package entry or a failing registration refuses subagent launches", async () => {
  const none = await loaded("no-subagents", { permission: true });
  await none.start();
  refusedFor(await none.subagent(), /pi-subagents/);

  const alone = await loaded("no-permission", { subagents: true });
  await alone.start();
  refusedFor(await alone.subagent(), /pi-permission-system/);
  assert.deepEqual(REGISTRATIONS, [], "the guard is never registered alone");

  const noExport = await loaded("no-export", {
    subagents: true,
    permission: true,
    bundle: {},
  });
  await noExport.start();
  refusedFor(await noExport.subagent(), /registerRequiredChildExtensions/);

  const throwing = await loaded("throwing", {
    subagents: true,
    permission: true,
    bundle: {
      registerRequiredChildExtensions() {
        throw new Error("registration exploded");
      },
    },
  });
  await throwing.start();
  refusedFor(await throwing.subagent(), /registration exploded/);
});

test("a package entry that disappears after registration refuses launches again", async () => {
  const run = await loaded("lost", { subagents: true, permission: true });
  await run.start();
  assert.equal(await run.subagent(), undefined);
  rmSync(permissionEntry(run.agentDir));
  refusedFor(await run.subagent(), /pi-permission-system/);
});

test("Pi codegraph session dispatch covers supported starts and compaction, ignores others, and isolates failures", async () => {
  const seen = [];
  const g = await createGuard({
    hooksDir,
    listFiles: () => ["src/index.ts"],
    shellContext: () =>
      "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
    codegraphLauncher: (cwd) => {
      seen.push(cwd);
    },
  });
  for (const reason of ["startup", "resume", "new"]) {
    g.sessionStart(reason, `${work}/${reason}`);
  }
  for (const reason of ["reload", "fork", "other"]) {
    g.sessionStart(reason, `${work}/${reason}`);
  }
  g.compacted(`${work}/compact`);
  assert.deepEqual(seen, [
    `${work}/startup`,
    `${work}/resume`,
    `${work}/new`,
    `${work}/compact`,
  ]);

  // Missing optional hook file fails open without breaking required guard hooks.
  assert.equal(await loadCodegraphSession(join(work, "no-such-hooks")), null);
  const onlyRequired = await createGuard({
    hooksDir,
    listFiles: () => ["src/index.ts"],
    codegraphLauncher: undefined,
  });
  // Even if hooksDir lacked b-codegraph-session.mjs (simulated via direct loadCodegraphSession), required hooks stay intact.
  assert.equal(onlyRequired.loadError, "");

  // Throwing codegraphLauncher does not break runContext or shellContext.
  const throwingCg = await createGuard({
    hooksDir,
    shellContext: () =>
      "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
    codegraphLauncher: () => {
      throw new Error("cg boom");
    },
  });
  throwingCg.sessionStart("startup", project);
  assert.ok(throwingCg.takeContext().content.includes("b-agentic run context"));
  assert.equal(
    throwingCg.injectShellContext({ messages: [] }).messages[0].content,
    "b-agentic shell context: Pi Bash tool shell: /bin/bash.",
  );
  throwingCg.compacted(project);
  assert.ok(throwingCg.takeContext().content.includes("b-agentic run context"));

  // Broken required hook loader does not prevent codegraphLauncher from running.
  const brokenSeen = [];
  const brokenHooks = await createGuard({
    hooksDir,
    loader: async () => {
      throw new Error("missing hook");
    },
    codegraphLauncher: (cwd) => brokenSeen.push(cwd),
  });
  brokenHooks.sessionStart("startup", work);
  brokenHooks.compacted(work);
  assert.deepEqual(brokenSeen, [work, work]);
});

test("register wires codegraph session launcher end-to-end with stub worktree, barrier, and retry", async () => {
  const cgWork = join(work, "cg-e2e");
  const stubBin = join(cgWork, "stub-bin");
  const repo = join(cgWork, "repo");
  const nested = join(repo, "sub");
  const symNested = join(cgWork, "sym-nested");
  const agentDir = join(cgWork, "agent");
  mkdirSync(stubBin, { recursive: true });
  mkdirSync(nested, { recursive: true });
  mkdirSync(agentDir, { recursive: true });
  execFileSync("git", ["init", "-q"], { cwd: repo });
  symlinkSync(nested, symNested);
  mkdirSync(join(cgWork, "home"), { recursive: true });
  const makeIndex = (root) => {
    mkdirSync(join(root, ".codegraph"), { recursive: true });
    execFileSync("python3", [
      "-c",
      "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute('create table nodes(id integer)'); c.commit(); c.close()",
      join(root, ".codegraph", "codegraph.db"),
    ]);
    writeFileSync(join(root, ".codegraph", ".gitignore"), "*\n");
  };
  makeIndex(repo);

  const logFile = join(cgWork, "calls.log");
  const gitLogFile = join(cgWork, "git-calls.log");
  const started = join(cgWork, "started");
  const barrier = join(cgWork, "barrier");
  const realGit = execFileSync("which", ["git"], { encoding: "utf8" }).trim();
  const stubGit = join(stubBin, "git");
  writeFileSync(
    stubGit,
    [
      "#!/usr/bin/env python3",
      "import os, pathlib, subprocess, sys",
      "r = subprocess.run([os.environ['REAL_GIT'], *sys.argv[1:]], check=False, env={**os.environ, 'GIT_CONFIG_SYSTEM': '/dev/null'})",
      "with pathlib.Path(os.environ['CG_GIT_LOG']).open('a') as f:",
      "    f.write('git\\n')",
      "sys.exit(r.returncode)",
    ].join("\n"),
  );
  chmodSync(stubGit, 0o755);
  const stubCg = join(stubBin, "codegraph");
  writeFileSync(
    stubCg,
    [
      "#!/usr/bin/env python3",
      "import json, os, pathlib, sys, time",
      "entry = {",
      "    'argv': sys.argv[1:],",
      "    'cwd': os.getcwd(),",
      "    'dir': os.environ.get('CODEGRAPH_DIR'),",
      "    'tel': os.environ.get('CODEGRAPH_TELEMETRY'),",
      "    'dnt': os.environ.get('DO_NOT_TRACK'),",
      "    'fw': os.environ.get('CODEGRAPH_FORCE_WATCH'),",
      "    'nw': os.environ.get('CODEGRAPH_NO_WATCH'),",
      "}",
      "with pathlib.Path(os.environ['CG_LOG']).open('a') as f:",
      "    f.write(json.dumps(entry) + '\\n')",
      "s = os.environ.get('CG_STARTED')",
      "if s: pathlib.Path(s).touch()",
      "b = os.environ.get('CG_BARRIER')",
      "if b:",
      "    d = time.monotonic() + 10",
      "    while not pathlib.Path(b).exists() and time.monotonic() < d:",
      "        time.sleep(0.02)",
    ].join("\n"),
  );
  chmodSync(stubCg, 0o755);

  const pi = {
    handlers: {},
    on(name, handler) {
      this.handlers[name] = handler;
    },
    getSettings: () => ({}),
  };
  await register(pi, {
    version: "1.6.0",
    entryPath,
    hooksDir,
    agentDir,
    env: {
      ...process.env,
      PATH: `${stubBin}${delimiter}${process.env.PATH}`,
      HOME: join(cgWork, "home"),
      XDG_CONFIG_HOME: join(cgWork, "home", ".config"),
      CODEGRAPH_DIR: "/tmp/escape-cg",
      CODEGRAPH_TELEMETRY: "1",
      DO_NOT_TRACK: "0",
      CODEGRAPH_NO_WATCH: "1",
      CG_LOG: logFile,
      CG_GIT_LOG: gitLogFile,
      REAL_GIT: realGit,
      CG_STARTED: started,
      CG_BARRIER: barrier,
    },
    getShellConfig: () => ({ shell: "/bin/bash" }),
  });

  const t0 = Date.now();
  await pi.handlers.session_start(
    { reason: "startup" },
    { cwd: nested, sessionManager: { getSessionId: () => "cg-1" } },
  );
  assert.ok(Date.now() - t0 < 2000, "session_start must not wait for worker");

  const waitFor = async (pred, label) => {
    const deadline = Date.now() + 5000;
    while (!pred() && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 20));
    }
    assert.ok(pred(), label);
  };
  await waitFor(() => existsSync(started), "stub started while Pi returned");

  // Overlapping resume and compact must drop while barrier holds the lock.
  await pi.handlers.session_start(
    { reason: "resume" },
    { cwd: symNested, sessionManager: { getSessionId: () => "cg-1" } },
  );
  await pi.handlers.session_compact({}, { cwd: repo });

  // 1 winning worker (6 git calls) + 2 overlaps (3 git calls each) = 12.
  await waitFor(
    () =>
      existsSync(gitLogFile) &&
      readFileSync(gitLogFile, "utf8").trim().split("\n").length >= 12,
    "overlapping workers did not finish git discovery before barrier release",
  );
  await new Promise((r) => setTimeout(r, 100));

  writeFileSync(barrier, "go");
  const canonicalRepo = realpathSync(repo);
  await waitFor(
    () =>
      existsSync(logFile) &&
      readFileSync(logFile, "utf8").trim().split("\n").length === 1,
    "expected initial sync call",
  );
  // Wait briefly to confirm dropped overlaps did not queue, and verify lock released via the next trigger.
  await new Promise((r) => setTimeout(r, 150));
  assert.deepEqual(
    readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line)),
    [
      {
        argv: ["sync", "-q", canonicalRepo],
        cwd: canonicalRepo,
        dir: ".codegraph",
        tel: "0",
        dnt: "1",
        fw: "1",
        nw: null,
      },
    ],
  );

  // Wait until the Python worker closes the flock before firing compact -> index.
  const lockPath = join(canonicalRepo, ".git", "b-agentic-codegraph.lock");
  await waitFor(() => {
    try {
      const out = execFileSync(
        "python3",
        [
          "-c",
          "import fcntl, os, sys; fd=os.open(sys.argv[1], os.O_RDONLY); fcntl.flock(fd, fcntl.LOCK_EX|fcntl.LOCK_NB); os.close(fd); print('ok')",
          lockPath,
        ],
        { encoding: "utf8" },
      );
      return out.trim() === "ok";
    } catch {
      return false;
    }
  }, "lock must release after barrier");

  await pi.handlers.session_compact({}, { cwd: symNested });
  await waitFor(
    () => readFileSync(logFile, "utf8").trim().split("\n").length === 2,
    "expected compact sync call",
  );
  assert.deepEqual(
    readFileSync(logFile, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line)),
    [
      {
        argv: ["sync", "-q", canonicalRepo],
        cwd: canonicalRepo,
        dir: ".codegraph",
        tel: "0",
        dnt: "1",
        fw: "1",
        nw: null,
      },
      {
        argv: ["sync", "-q", canonicalRepo],
        cwd: canonicalRepo,
        dir: ".codegraph",
        tel: "0",
        dnt: "1",
        fw: "1",
        nw: null,
      },
    ],
  );

  // A nested checkout whose local index is only a marker never invokes CodeGraph, so the parent index is not selected.
  const markerChild = join(canonicalRepo, "marker-child");
  mkdirSync(join(markerChild, ".codegraph"), { recursive: true });
  execFileSync("git", ["init", "-q"], { cwd: markerChild });
  writeFileSync(join(markerChild, ".codegraph", ".gitignore"), "*\n");
  await pi.handlers.session_start(
    { reason: "startup" },
    { cwd: markerChild, sessionManager: { getSessionId: () => "cg-1" } },
  );
  await new Promise((r) => setTimeout(r, 400));
  assert.equal(readFileSync(logFile, "utf8").trim().split("\n").length, 2);

  // Unsupported reason does not trigger.
  await pi.handlers.session_start(
    { reason: "fork" },
    { cwd: repo, sessionManager: { getSessionId: () => "cg-1" } },
  );
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(readFileSync(logFile, "utf8").trim().split("\n").length, 2);

  // No codegraph message is injected into model context.
  const msg = pi.handlers.context({ messages: [] });
  assert.equal(msg.messages.length, 1);
  assert.equal(msg.messages[0].customType, "b-agentic-shell-context");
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
console.log("Pi guard cases passed.");
