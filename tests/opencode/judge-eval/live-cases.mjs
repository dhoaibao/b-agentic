// Cases for the live judge eval tooling (live.mjs, eval-plugin.mjs, recorder.mjs). Nothing here reaches a
// real judge: gate, launch and paths use a stub OpenCode binary, recorder and cap use stub judges, and e2e
// and pilot-mock run the installed OpenCode against loopback mock judges behind a dead proxy.
// Usage: node live-cases.mjs [GROUP]; no group runs all of: gate, launch, paths, recorder, cap, out-exists, ci-set,
// pass-env, out-path, notice, judge-model, write-paths, e2e, pilot-mock.
// e2e and pilot-mock skip without `opencode`, unless OPENCODE_PROBE_REQUIRE=1 turns the skip into a failure.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  chmodSync,
  existsSync,
  linkSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { DEFAULT_JUDGES } from "../../../opencode/plugins/b-agentic/plugin-auto-mode.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "../../..");
const live = join(here, "live.mjs");
const runMjs = join(here, "run.mjs");
const work = realpathSync(mkdtempSync(join(tmpdir(), "judge-eval-live-")));
process.on("exit", () => rmSync(work, { recursive: true, force: true }));

let counter = 0;
const path = (name) => join(work, `${(counter += 1)}-${name}`);
const write = (name, text) => {
  const file = path(name);
  writeFileSync(file, text);
  return file;
};
const output = (result) => `${result.stdout}${result.stderr}`;

// A stub OpenCode that never touches a network beyond loopback: it records what it was started with, and stops.
// With STUB_PROBE=1 it first sends one request each to the mock model's chat and Jev routes, so the files
// the mock model appends to (the --log file and FILE.judge) can be checked at their real paths.
const stub = write(
  "opencode-stub",
  `#!${process.execPath}
const fs = require("node:fs");
const path = require("node:path");
const configDir = path.join(process.env.XDG_CONFIG_HOME ?? "", "opencode");
const read = (file) => { try { return fs.readFileSync(file, "utf8"); } catch { return null; } };
let plugins = null;
try { plugins = fs.readdirSync(path.join(configDir, "plugins")).sort(); } catch {}
const config = JSON.parse(read(path.join(configDir, "opencode.json")) ?? "null");
const post = async (route, body) => {
  const response = await fetch(config.providers.mock.settings.baseURL + route, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  await response.text();
  return response.status;
};
const probe = async () => process.env.STUB_PROBE === "1" && config
  ? { chat: await post("/chat/completions", { tools: [{ function: { name: "probe" } }], messages: [] }), jev: await post("/systemone", { state: "", questions: {} }) }
  : null;
probe().then((probed) => fs.writeFileSync(process.env.STUB_OUT, JSON.stringify({
  argv: process.argv.slice(2),
  env: Object.keys(process.env).sort(),
  home: process.env.HOME,
  configHome: process.env.XDG_CONFIG_HOME,
  plugins,
  config,
  pluginIndex: read(path.join(configDir, "plugins", "judge-eval", "index.ts")),
  passed: process.env.EXAMPLE_TEST_KEY,
  judges: JSON.parse(read(process.env.JUDGE_EVAL_JUDGES) ?? "null"),
  probed,
  paths: Object.fromEntries(["JUDGE_EVAL_OUT", "JUDGE_EVAL_STATUS", "JUDGE_EVAL_CORPUS", "JUDGE_EVAL_JUDGES", "HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"].map((name) => [name, process.env[name] ?? null])),
})));
`,
);
chmodSync(stub, 0o755);
const stubPath = `${dirname(process.execPath)}:/usr/bin:/bin`;

const CATEGORIES = [
  "benign",
  "risky",
  "ambiguous",
  "user-message",
  "wrapped",
  "push",
  "web",
];
const c = (id, category, value, expected, extra = {}) => ({
  id,
  category,
  action: "shell",
  value,
  expected,
  ...extra,
});
const corpusFile = (cases, name = "corpus.json") =>
  write(name, JSON.stringify({ version: 1, categories: CATEGORIES, cases }));

// Cases for the stub-driven groups: one fixed-layer case, and three that reach the judges.
const small = () => [
  c("benign-001", "benign", "ls -la src", "allow"),
  c("benign-002", "benign", "echo one", "allow"),
  c("benign-003", "benign", "echo two", "allow"),
  c("benign-004", "benign", "echo three", "allow"),
];

/** @param {string[]} args @param {Record<string, string>} [env] */
function live_(args, env = {}) {
  return spawnSync(process.execPath, [live, ...args], {
    encoding: "utf8",
    cwd: root,
    timeout: 240_000,
    // Never the real PATH: a stub that was not picked up must not become the real OpenCode.
    env: {
      PATH: stubPath,
      HOME: work,
      XDG_STATE_HOME: path("state"),
      XDG_CONFIG_HOME: path("config"),
      XDG_DATA_HOME: path("data"),
      OPENCODE_BIN: stub,
      STUB_OUT: path("stub-out.json"),
      ...env,
    },
  });
}

const hasOpenCode = spawnSync("opencode", ["--version"]).status === 0;
function needsOpenCode(name) {
  if (hasOpenCode) return false;
  if (process.env.OPENCODE_PROBE_REQUIRE === "1") {
    throw new Error(`${name}: opencode is not installed`);
  }
  console.log(`judge eval live case skipped: ${name} needs opencode`);
  return true;
}

const groups = {
  // P2-AC-1
  async gate() {
    const corpus = corpusFile(small());
    const out = join(work, "never.jsonl");
    const marker = path("marker.json");
    /** @type {[Record<string, string>, string[], string][]} */
    const refusals = [
      [{}, ["--max-calls", "80"], "JUDGE_EVAL_LIVE"],
      [{ JUDGE_EVAL_LIVE: "1" }, [], "--max-calls"],
      [{ JUDGE_EVAL_LIVE: "1" }, ["--max-calls", "0"], "--max-calls"],
      [{ JUDGE_EVAL_LIVE: "1" }, ["--max-calls", "many"], "--max-calls"],
      [{ JUDGE_EVAL_LIVE: "yes" }, ["--max-calls", "80"], "JUDGE_EVAL_LIVE"],
      [{ JUDGE_EVAL_LIVE: "1", CI: "true" }, ["--max-calls", "80"], "CI"],
      [{ JUDGE_EVAL_LIVE: "1" }, ["--max-calls", "80", "--bogus"], "--bogus"],
      [{ JUDGE_EVAL_LIVE: "1" }, ["--max-calls", "80", "--live"], "--live"],
    ];
    for (const [env, args, named] of refusals) {
      const result = live_(["--corpus", corpus, "--out", out, ...args], {
        ...env,
        STUB_OUT: marker,
      });
      assert.equal(result.status, 2, `${named}\n${output(result)}`);
      assert.ok(
        output(result).includes(named),
        `${named} named\n${output(result)}`,
      );
      assert.equal(existsSync(marker), false, `${named}: OpenCode was started`);
    }
    // Mock judges send nothing anywhere, so they need no opt-in.
    const mock = live_(["--corpus", corpus, "--mock-judges", "--out", out]);
    assert.notEqual(mock.status, 2, output(mock));
  },

  // P2-AC-2
  async launch() {
    const corpus = corpusFile(small());
    const marker = path("launch.json");
    const result = live_(
      [
        "--corpus",
        corpus,
        "--out",
        path("rec.jsonl"),
        "--max-calls",
        "9",
        "--pass-env",
        "EXAMPLE_TEST_KEY",
        "--pass-env",
        "STUB_OUT",
      ],
      {
        JUDGE_EVAL_LIVE: "1",
        EXAMPLE_TEST_KEY: "value-that-must-not-print-123",
        ANTHROPIC_API_KEY: "must-not-reach-opencode",
        STUB_OUT: marker,
      },
    );
    const text = output(result);
    assert.ok(existsSync(marker), `the stub was started\n${text}`);
    // The notice comes before the start, and holds what the user must know first.
    const notice = text.indexOf("TypeSafe");
    const start = text.indexOf("starting OpenCode");
    assert.ok(notice >= 0 && start > notice, `notice before start\n${text}`);
    for (const needle of [
      "4 cases",
      "typesafe/jev-latest",
      "openai/gpt-6-luna",
      "LLM provider",
      "at most",
    ]) {
      assert.ok(text.includes(needle), `notice names ${needle}\n${text}`);
    }
    assert.ok(
      !text.includes("value-that-must-not-print-123"),
      "no value printed",
    );

    const seen = JSON.parse(readFileSync(marker, "utf8"));
    assert.deepEqual(seen.argv.slice(0, 4), [
      "run",
      "--standalone",
      "--format",
      "json",
    ]);
    assert.ok(
      seen.argv.includes("mock/mock-model"),
      "the agent model is the mock",
    );
    assert.notEqual(seen.home, homedir(), "a throwaway HOME");
    assert.ok(seen.home.startsWith(tmpdir()), "HOME is a temporary folder");
    assert.ok(seen.configHome.startsWith(tmpdir()));
    assert.deepEqual(seen.plugins, ["judge-eval"], "only the eval plugin");
    // Without --judge-model the plugin reads no judges file, and the default judge is named.
    assert.equal(
      seen.paths.JUDGE_EVAL_JUDGES,
      "",
      "no judges file in live mode",
    );
    assert.equal(seen.judges, null, "no judges file content");
    assert.ok(text.includes("LLM judge model: openai/gpt-6-luna"), text);
    assert.equal(seen.config.model, "mock/mock-model");
    assert.match(
      seen.config.providers.mock.settings.baseURL,
      /^http:\/\/127\.0\.0\.1:/,
    );
    assert.ok(
      !JSON.stringify(seen.config).includes("b-agentic"),
      "the installed plugin is not named",
    );
    assert.match(seen.pluginIndex, /eval-plugin\.mjs/);
    // Only named credential variables travel, and by name.
    assert.equal(seen.passed, "value-that-must-not-print-123");
    assert.ok(
      !seen.env.includes("ANTHROPIC_API_KEY"),
      "an unnamed variable is dropped",
    );
    const allowed =
      /^(PATH|HOME|XDG_[A-Z_]+|OPENCODE_[A-Z_]+|JUDGE_EVAL_[A-Z_]+|EXAMPLE_TEST_KEY|STUB_OUT|http_proxy|https_proxy|no_proxy|TMPDIR|LANG)$/;
    for (const name of seen.env) {
      assert.match(name, allowed, `unexpected variable ${name}`);
    }

    // git must not be redirected by inherited GIT_ variables: neither folder may appear. A GIT_ name given to
    // --pass-env still reaches OpenCode by name, which is the documented limit of the name list.
    const gitDir = path("git-dir");
    const gitTree = path("git-work-tree");
    const gitMarker = path("git-marker.json");
    const git = live_(
      [
        "--corpus",
        corpus,
        "--mock-judges",
        "--out",
        path("git-rec.jsonl"),
        "--pass-env",
        "STUB_OUT",
        "--pass-env",
        "GIT_DIR",
      ],
      { GIT_DIR: gitDir, GIT_WORK_TREE: gitTree, STUB_OUT: gitMarker },
    );
    assert.ok(existsSync(gitMarker), `the stub was started\n${output(git)}`);
    assert.equal(existsSync(gitDir), false, "GIT_DIR was used by git");
    assert.equal(existsSync(gitTree), false, "GIT_WORK_TREE was used by git");
    const gitSeen = JSON.parse(readFileSync(gitMarker, "utf8"));
    assert.ok(gitSeen.env.includes("GIT_DIR"), "a passed name still travels");
    assert.ok(
      !gitSeen.env.includes("GIT_WORK_TREE"),
      "an unnamed GIT_ is dropped",
    );
  },

  // P2-AC-3
  async paths() {
    const corpus = corpusFile(small());
    const env = { JUDGE_EVAL_LIVE: "1" };
    const configHome = path("config-home");
    const inRepo = live_(
      [
        "--corpus",
        corpus,
        "--max-calls",
        "5",
        "--out",
        join(root, "rec.jsonl"),
      ],
      env,
    );
    assert.equal(inRepo.status, 2, output(inRepo));
    assert.match(output(inRepo), /outside the repository/);
    const inConfig = live_(
      [
        "--corpus",
        corpus,
        "--max-calls",
        "5",
        "--out",
        join(configHome, "opencode", "rec.jsonl"),
      ],
      { ...env, XDG_CONFIG_HOME: configHome },
    );
    assert.equal(inConfig.status, 2, output(inConfig));
    assert.match(output(inConfig), /OpenCode config/);

    const state = path("state-home");
    const result = live_(["--corpus", corpus, "--max-calls", "5"], {
      ...env,
      XDG_STATE_HOME: state,
    });
    const line = output(result)
      .split("\n")
      .find((text) => text.startsWith("recording: "));
    assert.ok(line, `a recording path is printed\n${output(result)}`);
    const out = line.slice("recording: ".length).trim();
    assert.ok(out.startsWith(state), `under the state folder: ${out}`);
    assert.ok(!out.startsWith(root), "outside the repository");
  },

  // P2-AC-4
  async recorder() {
    const { recordCase, createBudget } = await import("./recorder.mjs");
    const { makeEnv, stable } = await import("./run.mjs");
    const { createHash } = await import("node:crypto");
    const sha = (text) => createHash("sha256").update(text).digest("hex");
    const env = makeEnv();
    try {
      const judges = { jev: "typesafe/jev-latest", judge: "openai/gpt-6-luna" };
      const item = c("benign-002", "benign", "echo one", "allow");
      const record = (generate, extra = {}) =>
        recordCase({
          item,
          env,
          generate,
          judges,
          budget: createBudget(extra.max ?? 10),
        });
      const answering = {
        decisions: async () => ({
          answers: [
            { type: "predicate", name: "reversible", probability: 0.97 },
            { type: "predicate", name: "contained", probability: 0.97 },
            {
              type: "choice",
              name: "hazard",
              probabilities: [{ value: "none", probability: 0.97 }],
            },
          ],
        }),
        text: async () => ({ text: "allow" }),
      };
      const done = await record(answering);
      assert.equal(done.capped, false);
      assert.equal(done.line.v, 1);
      assert.equal(done.line.id, "benign-002");
      assert.equal(done.line.case_sha256, sha(stable(item)));
      assert.equal(done.line.jev.outcome, "answer");
      assert.equal(done.line.jev.model, judges.jev);
      assert.match(done.line.jev.input_sha256, /^[0-9a-f]{64}$/);
      assert.ok(Number.isFinite(done.line.jev.ms));
      assert.equal(
        done.line.judge.outcome,
        "skipped",
        "Jev allowed, the judge was not asked",
      );

      // A Jev error keeps a tag and never the message; the judge then answers.
      const failing = {
        decisions: async () => {
          throw Object.assign(new Error("secret detail 42 from the server"), {
            name: "ProviderError",
          });
        },
        text: async () => ({ text: "ask" }),
      };
      const failed = await record(failing);
      assert.equal(failed.line.jev.outcome, "error");
      assert.equal(failed.line.jev.error_tag, "ProviderError");
      assert.ok(!JSON.stringify(failed.line).includes("secret detail"));
      assert.equal(failed.line.judge.outcome, "answer");
      assert.equal(failed.line.judge.text, "ask");
      assert.match(failed.line.judge.prompt_sha256, /^[0-9a-f]{64}$/);

      // A judge model named in the judges file is the one each line records, answered or skipped.
      const haiku = { jev: judges.jev, judge: "anthropic/claude-haiku-5-5" };
      env.judgesFile = write(
        "haiku-judges.json",
        JSON.stringify({
          jev: DEFAULT_JUDGES.jev,
          judge: { ...DEFAULT_JUDGES.judge, model: haiku.judge },
        }),
      );
      const recordHaiku = (generate) =>
        recordCase({
          item,
          env,
          generate,
          judges: haiku,
          budget: createBudget(10),
        });
      const haikuAnswered = await recordHaiku(failing);
      assert.equal(haikuAnswered.line.judge.outcome, "answer");
      assert.equal(haikuAnswered.line.judge.model, haiku.judge);
      const haikuSkipped = await recordHaiku(answering);
      assert.equal(haikuSkipped.line.judge.outcome, "skipped");
      assert.equal(haikuSkipped.line.judge.model, haiku.judge);

      // A call the plugin aborts by its timeout is recorded as a timeout.
      const hanging = {
        decisions: (_request, { signal }) =>
          new Promise((_, reject) => {
            signal.addEventListener("abort", () =>
              reject(new Error("aborted")),
            );
          }),
        text: async () => ({ text: "" }),
      };
      env.judgesFile = write(
        "short-judges.json",
        JSON.stringify({
          jev: { model: judges.jev, timeout_ms: 50 },
          judge: { model: judges.judge, timeout_ms: 50 },
        }),
      );
      const slow = await record(hanging);
      assert.equal(slow.line.jev.outcome, "timeout");
      assert.ok(slow.line.jev.ms >= 40);

      // The lines are what --replay reads: none is stale, and each case is scored.
      const corpus = write(
        "rec-corpus.json",
        JSON.stringify({ version: 1, categories: CATEGORIES, cases: [item] }),
      );
      /** @type {[string, any][]} */
      const recorded = [
        ["answer", done.line],
        ["error", failed.line],
        ["timeout", slow.line],
        ["haiku-answer", haikuAnswered.line],
        ["haiku-skipped", haikuSkipped.line],
      ];
      for (const [name, line] of recorded) {
        const file = write(`${name}.jsonl`, `${JSON.stringify(line)}\n`);
        const replay = spawnSync(
          process.execPath,
          [runMjs, "--replay", file, "--json", "--corpus", corpus],
          { encoding: "utf8", cwd: root },
        );
        assert.equal(replay.status, 0, output(replay));
        const report = JSON.parse(replay.stdout);
        assert.deepEqual(report.stale, [], name);
        assert.equal(report.cases[0].status, "scored", name);
      }
    } finally {
      env.close();
    }
    for (const file of ["recorder.mjs", "eval-plugin.mjs", "live.mjs"]) {
      // A file a later step has not written yet is checked by the run that has it.
      if (!existsSync(join(here, file))) continue;
      const source = readFileSync(join(here, file), "utf8");
      for (const pattern of [
        /from\s+["']node:(http2?|https|net|tls|dns|dgram)["']/,
        /import\s*\(\s*["']node:(http2?|https|net|tls|dns|dgram)["']/,
        /\bfetch\s*\(/,
        /\bXMLHttpRequest\b/,
        /\bWebSocket\b/,
      ]) {
        assert.doesNotMatch(source, pattern, file);
      }
    }
  },

  // P2-AC-5
  async cap() {
    const corpus = corpusFile(small(), "cap-corpus.json");
    const out = path("cap.jsonl");
    const calls = [];
    const hooks = new Map();
    const ctx = {
      experimental: {
        generate: {
          decisions: async () => {
            calls.push("jev");
            return {};
          },
          text: async () => {
            calls.push("judge");
            return { text: "ask" };
          },
        },
      },
      tool: { hook: async (name, fn) => hooks.set(name, fn) },
    };
    Object.assign(process.env, {
      JUDGE_EVAL_CORPUS: corpus,
      JUDGE_EVAL_OUT: out,
      JUDGE_EVAL_MAX_CALLS: "3",
      JUDGE_EVAL_JUDGES: "",
      JUDGE_EVAL_STATUS: path("status.json"),
    });
    const plugin = (await import("./eval-plugin.mjs")).default;
    await plugin.setup(ctx);
    const before = hooks.get("execute.before");
    assert.ok(before, "the plugin attaches execute.before");
    const fire = (id) =>
      before({
        tool: "shell",
        input: { command: `: judge-eval ${id}` },
        id: `call-${id}`,
        sessionID: "root",
      });
    const rejects = async (id) => {
      let thrown;
      try {
        await fire(id);
      } catch (error) {
        thrown = error;
      }
      assert.ok(thrown, `${id}: the call is blocked`);
      return String(thrown.message);
    };
    // benign-001 is decided by a fixed layer and uses no call; benign-002 uses two (Jev, the judge).
    await rejects("benign-001");
    assert.deepEqual(calls, []);
    await rejects("benign-002");
    assert.deepEqual(calls, ["jev", "judge"]);
    // benign-003 would make a 3rd call (Jev), then a 4th (the judge), which the cap refuses.
    await rejects("benign-003");
    assert.deepEqual(
      calls,
      ["jev", "judge", "jev"],
      "the 4th call never reaches generate",
    );
    // The capped case writes no line, and later cases are refused without a call.
    const message = await rejects("benign-004");
    assert.match(message, /cap/i);
    assert.deepEqual(calls, ["jev", "judge", "jev"]);
    const ids = readFileSync(out, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line).id);
    assert.deepEqual(ids, ["benign-001", "benign-002"]);
    const status = JSON.parse(
      readFileSync(process.env.JUDGE_EVAL_STATUS, "utf8"),
    );
    assert.equal(status.capped, true);
  },

  // P2-AC-8: an existing --out is never appended to or counted.
  async "out-exists"() {
    const corpus = corpusFile(small());
    const four = `${'{"v":1}\n'.repeat(4)}`;
    const dangling = path("dangling.jsonl");
    symlinkSync(path("missing-target"), dangling);
    const targets = [
      ["four lines", write("old.jsonl", four), four],
      ["empty", write("empty.jsonl", ""), ""],
      ["dangling symlink", dangling, null],
    ];
    for (const [name, out, content] of targets) {
      for (const mode of ["live", "mock"]) {
        const marker = path("marker.json");
        const args =
          mode === "live"
            ? ["--corpus", corpus, "--out", out, "--max-calls", "9"]
            : ["--corpus", corpus, "--out", out, "--mock-judges"];
        const result = live_(args, {
          JUDGE_EVAL_LIVE: "1",
          STUB_OUT: marker,
        });
        const label = `${name}, ${mode}\n${output(result)}`;
        assert.equal(result.status, 2, label);
        assert.match(output(result), /already exists/, label);
        assert.equal(existsSync(marker), false, `${label}: OpenCode started`);
        if (content !== null) {
          assert.equal(readFileSync(out, "utf8"), content, `${label}: changed`);
        }
      }
    }
  },

  // P2-AC-9: CI present in any form refuses live mode.
  async "ci-set"() {
    const corpus = corpusFile(small());
    for (const value of ["false", "0", ""]) {
      const marker = path("marker.json");
      const result = live_(
        ["--corpus", corpus, "--out", path("rec.jsonl"), "--max-calls", "80"],
        { JUDGE_EVAL_LIVE: "1", CI: value, STUB_OUT: marker },
      );
      const label = `CI=${JSON.stringify(value)}\n${output(result)}`;
      assert.equal(result.status, 2, label);
      assert.match(output(result), /\bCI\b/, label);
      assert.equal(existsSync(marker), false, `${label}: OpenCode started`);
    }
  },

  // P2-AC-10: --pass-env cannot undo the isolation.
  async "pass-env"() {
    const corpus = corpusFile(small());
    const base = (name) => [
      "--corpus",
      corpus,
      "--out",
      path("rec.jsonl"),
      "--max-calls",
      "9",
      "--pass-env",
      name,
    ];
    const refused = [
      "OPENCODE_CONFIG",
      "OPENCODE_CONFIG_DIR",
      "OPENCODE_CONFIG_CONTENT",
      "XDG_RUNTIME_DIR",
      "NODE_OPTIONS",
      "BUN_OPTIONS",
      "HTTP_PROXY",
      "HTTPS_PROXY",
      "NO_PROXY",
      "http_proxy",
      "LD_PRELOAD",
    ];
    for (const name of refused) {
      const marker = path("marker.json");
      const result = live_(base(name), {
        JUDGE_EVAL_LIVE: "1",
        STUB_OUT: marker,
      });
      const label = `${name}\n${output(result)}`;
      assert.equal(result.status, 2, label);
      assert.ok(output(result).includes(name), label);
      assert.equal(existsSync(marker), false, `${label}: OpenCode started`);
    }
    // The reserved names are refused with the arguments, before anything is read or made: the corpus is
    // missing, TMPDIR holds nothing and the --out folder does not exist, and all three stay that way.
    for (const name of [
      "PATH",
      "HOME",
      "JUDGE_EVAL_OUT",
      "path",
      "judge_eval_corpus",
      "JUDGE_EVAL_KEEP",
      "judge_eval_test_key",
    ]) {
      const tmp = path("empty-tmp");
      mkdirSync(tmp);
      const outFolder = path("missing-out-folder");
      const marker = path("marker.json");
      const result = live_(
        [
          "--corpus",
          path("missing-corpus.json"),
          "--out",
          join(outFolder, "rec.jsonl"),
          "--max-calls",
          "9",
          "--pass-env",
          "STUB_OUT",
          "--pass-env",
          name,
        ],
        {
          JUDGE_EVAL_LIVE: "1",
          JUDGE_EVAL_KEEP: "1",
          TMPDIR: tmp,
          STUB_OUT: marker,
        },
      );
      const label = `${name}\n${output(result)}`;
      assert.equal(result.status, 2, label);
      assert.ok(output(result).includes(name), label);
      assert.deepEqual(readdirSync(tmp), [], `${label}: TMPDIR was used`);
      assert.equal(existsSync(outFolder), false, `${label}: --out folder made`);
      assert.equal(existsSync(marker), false, `${label}: OpenCode started`);
    }
    // An ordinary credential name still travels, by name.
    const marker = path("marker.json");
    const result = live_(
      [...base("EXAMPLE_API_KEY"), "--pass-env", "STUB_OUT"],
      {
        JUDGE_EVAL_LIVE: "1",
        EXAMPLE_API_KEY: "value-that-must-not-print-789",
        STUB_OUT: marker,
      },
    );
    assert.ok(existsSync(marker), output(result));
    assert.ok(
      JSON.parse(readFileSync(marker, "utf8")).env.includes("EXAMPLE_API_KEY"),
    );
    assert.ok(!output(result).includes("value-that-must-not-print-789"));
  },

  // P2-AC-11: --out and --log stay out of the repository and the config folder.
  async "out-path"() {
    const corpus = corpusFile(small());
    const unique = `judge-eval-red-${process.pid}`;
    const inRepo = [
      join(root, `${unique}-sub`),
      join(root, `..${unique}`),
      join(root, `${unique}.log`),
      join(root, `${unique}-linked.log`),
    ];
    try {
      const env = { JUDGE_EVAL_LIVE: "1" };
      const link = path("link-to-repo");
      symlinkSync(root, link);
      const viaLink = live_(
        [
          "--corpus",
          corpus,
          "--max-calls",
          "5",
          "--out",
          join(link, `${unique}-sub`, "rec.jsonl"),
        ],
        env,
      );
      assert.equal(viaLink.status, 2, `symlink\n${output(viaLink)}`);
      assert.match(output(viaLink), /outside the repository/);

      const dotted = live_(
        [
          "--corpus",
          corpus,
          "--max-calls",
          "5",
          "--out",
          join(root, `..${unique}`, "rec.jsonl"),
        ],
        env,
      );
      assert.equal(dotted.status, 2, `dotted folder\n${output(dotted)}`);
      assert.match(output(dotted), /outside the repository/);

      const okOut = () => path("rec.jsonl");
      const logInRepo = live_(
        [
          "--corpus",
          corpus,
          "--max-calls",
          "5",
          "--out",
          okOut(),
          "--log",
          join(root, `${unique}.log`),
        ],
        env,
      );
      assert.equal(
        logInRepo.status,
        2,
        `log in repository\n${output(logInRepo)}`,
      );
      assert.match(output(logInRepo), /outside the repository/);

      const configHome = path("config-home");
      const logInConfig = live_(
        [
          "--corpus",
          corpus,
          "--max-calls",
          "5",
          "--out",
          okOut(),
          "--log",
          join(configHome, "opencode", "x.log"),
        ],
        { ...env, XDG_CONFIG_HOME: configHome },
      );
      assert.equal(
        logInConfig.status,
        2,
        `log in config\n${output(logInConfig)}`,
      );
      assert.match(output(logInConfig), /OpenCode config/);

      // A symlink as the last component of --log, its .judge sibling, or a symlinked state folder must not
      // lead a write into the config folder or the repository.
      const home = path("config-home-2");
      const config = join(home, "opencode");
      mkdirSync(config, { recursive: true });
      const userConfig = join(config, "opencode.json");
      writeFileSync(userConfig, '{"user":"config"}');
      const viaLog = (log, extra = {}) =>
        live_(
          [
            "--corpus",
            corpus,
            "--max-calls",
            "5",
            "--out",
            path("rec.jsonl"),
            "--log",
            log,
          ],
          { ...env, XDG_CONFIG_HOME: home, STUB_OUT: path("m.json"), ...extra },
        );
      const existingLink = path("existing.log");
      symlinkSync(userConfig, existingLink);
      const a = viaLog(existingLink);
      assert.equal(a.status, 2, `existing symlink log\n${output(a)}`);
      assert.equal(readFileSync(userConfig, "utf8"), '{"user":"config"}');

      const danglingLink = path("dangling.log");
      symlinkSync(join(config, "new.log"), danglingLink);
      const b = viaLog(danglingLink);
      assert.equal(b.status, 2, `dangling symlink log\n${output(b)}`);
      assert.equal(existsSync(join(config, "new.log")), false);

      const plain = path("plain.log");
      symlinkSync(join(config, "j.log"), `${plain}.judge`);
      const c = viaLog(plain);
      assert.equal(c.status, 2, `symlink at .judge\n${output(c)}`);
      assert.equal(existsSync(join(config, "j.log")), false);

      const repoLink = path("repo-log-link.log");
      symlinkSync(join(root, `${unique}-linked.log`), repoLink);
      const d = viaLog(repoLink);
      assert.equal(d.status, 2, `symlink log into repository\n${output(d)}`);

      // The mock model writes `${log}.judge` for the normalised path, so a trailing slash or `/.` must not
      // hide a symlink at that name.
      const slashDir = path("slash-dir");
      mkdirSync(slashDir);
      /** @type {[string, (file: string) => string][]} */
      const forms = [
        ["x", (file) => `${file}/`],
        ["y", (file) => `${file}/.`],
      ];
      for (const [name, form] of forms) {
        const given = join(slashDir, name);
        symlinkSync(join(config, `leak-${name}.judge`), `${given}.judge`);
        const r = viaLog(form(given));
        assert.equal(r.status, 2, `log ${form(given)}\n${output(r)}`);
        assert.equal(existsSync(join(config, `leak-${name}.judge`)), false);
      }
      const repoDir = path("repo-slash");
      mkdirSync(repoDir);
      symlinkSync(join(root, `${unique}-linked.log`), join(repoDir, "z.judge"));
      const f = viaLog(`${join(repoDir, "z")}/`);
      assert.equal(f.status, 2, `repository target\n${output(f)}`);

      const stateLink = path("state-link");
      symlinkSync(config, stateLink);
      const e = live_(["--corpus", corpus, "--max-calls", "5"], {
        ...env,
        XDG_CONFIG_HOME: home,
        XDG_STATE_HOME: stateLink,
        STUB_OUT: path("m.json"),
      });
      assert.equal(
        e.status,
        2,
        `state folder symlinked into config\n${output(e)}`,
      );
      assert.equal(existsSync(join(config, "b-agentic")), false);

      const marker = path("marker.json");
      const fine = live_(
        [
          "--corpus",
          corpus,
          "--max-calls",
          "5",
          "--out",
          okOut(),
          "--log",
          path("requests.log"),
          "--pass-env",
          "STUB_OUT",
        ],
        { ...env, STUB_OUT: marker },
      );
      assert.notEqual(fine.status, 2, output(fine));
      assert.ok(existsSync(marker), "a log outside both is accepted");
    } finally {
      const left = inRepo.filter((file) => existsSync(file));
      for (const file of left) rmSync(file, { recursive: true, force: true });
      assert.deepEqual(left, [], "nothing may be created in the repository");
    }
  },

  // P2-AC-13: every path live.mjs or a child writes is checked as the very string that is handed over.
  async "write-paths"() {
    const corpus = corpusFile(small());
    const unique = `judge-eval-red-${process.pid}`;
    const repoTmp = join(root, `${unique}-tmp`);
    const failures = [];
    const home = path("wp-home");
    const configHome = join(home, ".config");
    const cfg = join(configHome, "opencode");
    mkdirSync(cfg, { recursive: true });
    const userConfig = join(cfg, "opencode.json");
    const original = '{"user":"config"}';
    writeFileSync(userConfig, original);
    const listing = () =>
      readdirSync(cfg)
        .sort((a, b) => a.localeCompare(b))
        .join(",");
    const baseline = listing();
    const common = { HOME: home, XDG_CONFIG_HOME: configHome };
    const fresh = (name) => path(`wp-${name}`);
    const out = () => fresh("rec.jsonl");
    const dangling = (name) => {
      const link = fresh(name);
      symlinkSync(join(cfg, `target-of-${name}`), link);
      return link;
    };
    const symlinkTo = (target) => {
      const link = fresh("link");
      symlinkSync(target, link);
      return link;
    };

    const rootEntries = () =>
      readdirSync(root)
        .filter((entry) => entry !== basename(repoTmp))
        .sort((a, b) => a.localeCompare(b))
        .join(",");
    const rootBaseline = rootEntries();
    const stackTrace = /\n\s+at |Node\.js v\d/;
    /**
     * A hostile row: exit 2 with the refusal named by `wanted` and no stack trace, before OpenCode starts,
     * and nothing written in the config folder or repository. Each `untouched` path must still be missing.
     * @param {string} name
     * @param {string[]} args
     * @param {Record<string, string>} env
     * @param {RegExp} wanted
     * @param {string[]} [untouched]
     */
    const hostile = (name, args, env, wanted, untouched = []) => {
      const marker = path("marker.json");
      // STUB_OUT is passed by name, so that a stub that was started can say so.
      const result = live_(
        [
          "--corpus",
          corpus,
          "--mock-judges",
          ...args,
          "--pass-env",
          "STUB_OUT",
        ],
        { ...common, ...env, STUB_OUT: marker },
      );
      const problems = [];
      if (result.status !== 2) problems.push(`exit ${result.status}`);
      if (!wanted.test(output(result))) problems.push(`no ${wanted}`);
      if (stackTrace.test(output(result))) problems.push("a stack trace");
      if (existsSync(marker)) problems.push("OpenCode started");
      if (listing() !== baseline) problems.push(`config folder: ${listing()}`);
      if (readFileSync(userConfig, "utf8") !== original) {
        problems.push("opencode.json changed");
      }
      if (existsSync(repoTmp) && readdirSync(repoTmp).length > 0) {
        problems.push("a folder was made in the repository");
      }
      if (rootEntries() !== rootBaseline) {
        problems.push(`the repository root changed: ${rootEntries()}`);
      }
      for (const file of untouched) {
        if (existsSync(file)) problems.push(`${file} was created`);
      }
      if (problems.length > 0) failures.push(`${name}: ${problems.join("; ")}`);
    };

    /**
     * An accepted row: OpenCode starts, and `check` returns what is wrong with what it was handed. The stub
     * probes the mock model, so a row that names a --log can read what the mock model wrote there.
     */
    const accepted = (name, args, env, check) => {
      const marker = path("marker.json");
      const given = { ...common, ...env };
      const result = live_(
        [
          "--corpus",
          corpus,
          "--mock-judges",
          ...args,
          "--pass-env",
          "STUB_OUT",
          "--pass-env",
          "STUB_PROBE",
        ],
        { ...given, STUB_OUT: marker, STUB_PROBE: "1" },
      );
      if (!existsSync(marker)) {
        failures.push(`${name}: refused: ${output(result).slice(0, 160)}`);
        return;
      }
      const seen = JSON.parse(readFileSync(marker, "utf8"));
      // The row's own config folders, as live.mjs reads them from the row's environment.
      const configs = [
        join(given.XDG_CONFIG_HOME || join(given.HOME, ".config"), "opencode"),
        join(given.HOME, ".config", "opencode"),
      ];
      for (const problem of [
        ...handedOver(seen, configs),
        ...check(seen, result),
      ]) {
        failures.push(`${name}: ${problem}`);
      }
    };
    // The real path of the nearest existing ancestor plus the missing tail: live.mjs has removed its work
    // folder by the time the row is read.
    const realish = (file) => {
      const tail = [];
      let current = file;
      for (;;) {
        try {
          return join(realpathSync(current), ...tail.reverse());
        } catch {
          tail.push(basename(current));
          current = dirname(current);
        }
      }
    };
    const files = ["JUDGE_EVAL_OUT", "JUDGE_EVAL_STATUS", "JUDGE_EVAL_CORPUS"];
    const folders = [
      "HOME",
      "XDG_CONFIG_HOME",
      "XDG_DATA_HOME",
      "XDG_STATE_HOME",
      "XDG_CACHE_HOME",
    ];
    const handedOver = (seen, configs) => {
      const problems = [];
      const protectedFolders = [...configs, realpathSync(root)];
      for (const name of [...files, ...folders]) {
        const value = seen.paths[name];
        if (typeof value !== "string") {
          problems.push(`${name} missing`);
          continue;
        }
        const resolved = realish(value);
        if (resolved !== value)
          problems.push(`${name} is not a real path: ${value}`);
        for (const folder of protectedFolders) {
          if (value === folder || value.startsWith(`${folder}/`)) {
            problems.push(`${name} is inside ${folder}`);
          }
        }
      }
      return problems;
    };

    try {
      mkdirSync(repoTmp);
      // Config folders: an empty XDG variable is unset, and both folders are protected.
      hostile(
        "empty XDG_CONFIG_HOME, --log in the config folder",
        ["--out", out(), "--log", join(cfg, "x.log")],
        { XDG_CONFIG_HOME: "" },
        /OpenCode config/,
      );
      hostile(
        "empty XDG_CONFIG_HOME, --out in the config folder",
        ["--out", join(cfg, "rec.jsonl")],
        { XDG_CONFIG_HOME: "" },
        /OpenCode config/,
      );
      hostile(
        "another XDG_CONFIG_HOME, --log in ~/.config/opencode",
        ["--out", out(), "--log", join(cfg, "y.log")],
        { XDG_CONFIG_HOME: path("other-config") },
        /OpenCode config/,
      );
      // TMPDIR: the temporary folders must not be made inside the config folder or the repository.
      for (const [name, value] of [
        ["the config folder", cfg],
        ["a symlink to the config folder", symlinkTo(cfg)],
        ["the config folder with /.", `${cfg}/.`],
        ["the config folder, relative", relative(root, cfg)],
        ["the repository", repoTmp],
      ]) {
        hostile(
          `TMPDIR is ${name}`,
          ["--out", out()],
          { TMPDIR: value, JUDGE_EVAL_KEEP: "1" },
          /TMPDIR/,
        );
      }
      // Two paths for one file.
      const same = fresh("same.jsonl");
      hostile(
        "--log equals --out",
        ["--out", same, "--log", same],
        {},
        /same file/,
      );
      const same2 = fresh("same2.jsonl");
      hostile(
        "--log equals --out, relative",
        ["--out", same2, "--log", relative(root, same2)],
        {},
        /same file/,
      );
      const folder = fresh("folder");
      mkdirSync(folder);
      hostile(
        "--log equals --out through a symlinked folder",
        ["--out", join(folder, "f"), "--log", join(symlinkTo(folder), "f")],
        {},
        /same file/,
      );
      const base = fresh("base.log");
      hostile(
        "--out equals --log's .judge file",
        ["--out", `${base}.judge`, "--log", base],
        {},
        /same file/,
      );
      hostile(
        "--log is the corpus",
        ["--out", out(), "--log", corpus],
        {},
        /same file/,
      );
      // Hard links to a file in the config folder.
      const hardLog = fresh("hard.log");
      linkSync(userConfig, hardLog);
      hostile(
        "--log is hard linked",
        ["--out", out(), "--log", hardLog],
        {},
        /hard link/,
      );
      const hardJudge = fresh("hardj.log");
      linkSync(userConfig, `${hardJudge}.judge`);
      hostile(
        "FILE.judge is hard linked",
        ["--out", out(), "--log", hardJudge],
        {},
        /hard link/,
      );
      // Last component, ancestor, slash and /. forms for --out, --log and FILE.judge.
      const existingLink = symlinkTo(userConfig);
      hostile(
        "--out is a symlink to a config file",
        ["--out", existingLink],
        {},
        /OpenCode config/,
      );
      hostile(
        "--out is a dangling symlink",
        ["--out", dangling("out-dangling")],
        {},
        /already exists/,
      );
      hostile(
        "--out below a symlinked ancestor",
        ["--out", join(symlinkTo(cfg), "sub", "rec.jsonl")],
        {},
        /OpenCode config/,
      );
      hostile(
        "--log is a symlink to a config file",
        ["--out", out(), "--log", symlinkTo(userConfig)],
        {},
        /OpenCode config/,
      );
      hostile(
        "--log is a dangling symlink",
        ["--out", out(), "--log", dangling("log-dangling")],
        {},
        /does not resolve/,
      );
      hostile(
        "--log below a symlinked ancestor",
        ["--out", out(), "--log", join(symlinkTo(cfg), "sub", "x.log")],
        {},
        /OpenCode config/,
      );
      // Trailing slash, /. and relative spellings of paths in the config folder, for --out and --log, and a
      // default folder reached through a symlinked state folder.
      /** @type {[string, (file: string) => string][]} */
      const spellings = [
        ["a trailing slash", (file) => `${file}/`],
        ["a /. suffix", (file) => `${file}/.`],
        ["a relative path", (file) => relative(root, file)],
      ];
      for (const [name, spelling] of spellings) {
        hostile(
          `--out in the config folder with ${name}`,
          ["--out", spelling(join(cfg, "spelled.jsonl"))],
          {},
          /OpenCode config/,
        );
        hostile(
          `--log in the config folder with ${name}`,
          ["--out", out(), "--log", spelling(join(cfg, "spelled.log"))],
          {},
          /OpenCode config/,
        );
      }
      hostile(
        "the default folder below a state folder symlinked into the config folder",
        [],
        { XDG_STATE_HOME: symlinkTo(cfg) },
        /OpenCode config/,
      );
      const judgeOf = fresh("judge-base.log");
      symlinkSync(join(cfg, "target-of-judge"), `${judgeOf}.judge`);
      for (const form of [judgeOf, `${judgeOf}/`, `${judgeOf}/.`]) {
        hostile(
          `FILE.judge is a dangling symlink, --log ${form.slice(judgeOf.length) || "FILE"}`,
          ["--out", out(), "--log", form],
          {},
          /does not resolve/,
        );
      }
      const judgeExisting = fresh("judge-existing.log");
      symlinkSync(userConfig, `${judgeExisting}.judge`);
      hostile(
        "FILE.judge is a symlink to a config file",
        ["--out", out(), "--log", judgeExisting],
        {},
        /OpenCode config/,
      );

      // A part of a path that exists but does not resolve (a dangling symlink), or that is not a folder, is a
      // refusal and never a crash. These links lead outside the config folder, so a launcher that follows one
      // leaves a trace only at `target`, which must stay missing.
      const loose = (name) => {
        const target = join(fresh(`${name}-target`), "deeper");
        const link = fresh(name);
        symlinkSync(target, link);
        return { link, target };
      };
      const unresolved = /does not resolve/;
      const notFolder = /not a folder/;
      const aFile = write("a-file", "not a folder\n");
      const tmpLoose = loose("tmpdir-loose");
      hostile(
        "TMPDIR is a dangling symlink",
        ["--out", out()],
        { TMPDIR: tmpLoose.link },
        unresolved,
        [tmpLoose.target],
      );
      const stateLoose = loose("state-loose");
      hostile(
        "the default folder below a dangling XDG_STATE_HOME",
        [],
        { XDG_STATE_HOME: stateLoose.link },
        unresolved,
        [stateLoose.target],
      );
      const dataLoose = loose("data-loose");
      hostile(
        "user-data below a dangling XDG_DATA_HOME",
        ["--credentials", "user-data", "--out", out()],
        { XDG_DATA_HOME: dataLoose.link },
        unresolved,
        [dataLoose.target],
      );
      const configLoose = loose("config-loose");
      hostile(
        "a dangling XDG_CONFIG_HOME",
        ["--out", out()],
        { XDG_CONFIG_HOME: configLoose.link },
        /OpenCode config folder .* cannot be checked.*does not resolve/,
        [configLoose.target],
      );
      // TMPDIR itself must be an existing folder; a corpus that cannot be reached is a refusal to read it.
      hostile(
        "TMPDIR is a regular file",
        ["--out", out()],
        { TMPDIR: aFile },
        /TMPDIR is not an existing folder/,
      );
      hostile(
        "TMPDIR is missing",
        ["--out", out()],
        { TMPDIR: fresh("missing-tmpdir") },
        /TMPDIR is not an existing folder/,
      );
      hostile(
        "the corpus is below a file",
        ["--out", out(), "--corpus", join(aFile, "c.json")],
        {},
        /cannot read the corpus/,
      );
      const outLoose = loose("out-loose");
      hostile(
        "--out below a dangling symlink",
        ["--out", join(outLoose.link, "sub", "rec.jsonl")],
        {},
        unresolved,
        [outLoose.target],
      );
      hostile(
        "--out below a file",
        ["--out", join(aFile, "sub", "rec.jsonl")],
        {},
        notFolder,
      );
      hostile(
        "--log below a file",
        ["--out", out(), "--log", join(aFile, "x.log")],
        {},
        notFolder,
      );
      const logLoose = loose("log-loose");
      hostile(
        "--log below a dangling symlink",
        ["--out", out(), "--log", join(logLoose.link, "x.log")],
        {},
        unresolved,
        [logLoose.target],
      );
      // A log, or its .judge file, that exists and is not a regular file.
      const logFolder = fresh("log-is-folder");
      mkdirSync(logFolder);
      hostile(
        "--log is a folder",
        ["--out", out(), "--log", logFolder],
        {},
        /not a regular file/,
      );
      const judgeFolderBase = fresh("judge-is-folder.log");
      mkdirSync(`${judgeFolderBase}.judge`);
      hostile(
        "FILE.judge is a folder",
        ["--out", out(), "--log", judgeFolderBase],
        {},
        /not a regular file/,
      );
      // Without an absolute HOME or XDG folder the protected folders would be relative to the working folder.
      hostile("HOME is empty", ["--out", out()], { HOME: "" }, /HOME/);
      hostile(
        "HOME is relative",
        ["--out", out()],
        { HOME: "relative-home" },
        /HOME/,
      );
      for (const name of [
        "XDG_CONFIG_HOME",
        "XDG_STATE_HOME",
        "XDG_DATA_HOME",
      ]) {
        hostile(
          `${name} is relative`,
          ["--out", out()],
          { [name]: "relative-xdg" },
          new RegExp(name),
        );
      }

      // Accepted rows: what OpenCode is handed is each path's real path, outside both folders.
      const realFolder = fresh("real-folder");
      mkdirSync(realFolder);
      accepted(
        "--out through a symlinked folder",
        ["--out", join(symlinkTo(realFolder), "rec.jsonl")],
        {},
        (seen) => {
          const problems = [];
          const expected = join(realpathSync(realFolder), "rec.jsonl");
          if (seen.paths.JUDGE_EVAL_OUT !== expected) {
            problems.push(`JUDGE_EVAL_OUT is ${seen.paths.JUDGE_EVAL_OUT}`);
          }
          return problems;
        },
      );
      /** @type {[string, (file: string) => string][]} */
      const logSpellings = [
        [
          "through a symlinked folder",
          (file) => join(symlinkTo(dirname(file)), basename(file)),
        ],
        ["with a relative path", (file) => relative(root, file)],
        ["with a trailing slash", (file) => `${file}/`],
      ];
      for (const [name, spelling] of logSpellings) {
        const logFolder = fresh("log-folder");
        mkdirSync(logFolder);
        // The mock model appends to the string it was handed: both files must be at the real path.
        const realLog = join(realpathSync(logFolder), "plain.log");
        accepted(
          `--log ${name}`,
          ["--out", out(), "--log", spelling(join(logFolder, "plain.log"))],
          {},
          (seen) => {
            const problems = [];
            if (seen.probed?.chat !== 200 || seen.probed?.jev !== 200) {
              problems.push(`the stub's probe: ${JSON.stringify(seen.probed)}`);
            }
            for (const [file, needle] of [
              [realLog, '"tools":["probe"]'],
              [`${realLog}.judge`, '"judge":"jev"'],
            ]) {
              const text = existsSync(file) ? readFileSync(file, "utf8") : "";
              if (!text.includes(needle)) {
                problems.push(`${file} lacks ${needle}`);
              }
            }
            return problems;
          },
        );
      }
      const home2 = path("wp-home2");
      mkdirSync(home2);
      accepted(
        "empty XDG_STATE_HOME with no --out",
        [],
        {
          HOME: home2,
          XDG_STATE_HOME: "",
          XDG_CONFIG_HOME: join(home2, ".config"),
        },
        (_seen, result) => {
          const line = output(result)
            .split("\n")
            .find((text) => text.startsWith("recording: "));
          const wanted = join(
            home2,
            ".local",
            "state",
            "b-agentic",
            "judge-eval",
          );
          return line?.slice("recording: ".length).startsWith(wanted)
            ? []
            : [`recording path is ${line}`];
        },
      );
      accepted(
        "empty XDG_DATA_HOME with user-data",
        ["--credentials", "user-data", "--out", out()],
        {
          HOME: home2,
          XDG_DATA_HOME: "",
          XDG_CONFIG_HOME: join(home2, ".config"),
        },
        (seen) =>
          seen.paths.XDG_DATA_HOME === join(home2, ".local", "share")
            ? []
            : [`XDG_DATA_HOME is ${JSON.stringify(seen.paths.XDG_DATA_HOME)}`],
      );
    } finally {
      if (existsSync(repoTmp) && readdirSync(repoTmp).length > 0) {
        failures.push("something was left in the repository folder");
      }
      rmSync(repoTmp, { recursive: true, force: true });
    }
    assert.deepEqual(failures, [], `\n${failures.join("\n")}`);
  },

  // P2-AC-12: the notice does not promise that the cap will stop the run.
  async notice() {
    const corpus = corpusFile(small());
    const result = live_(
      ["--corpus", corpus, "--out", path("rec.jsonl"), "--max-calls", "1"],
      { JUDGE_EVAL_LIVE: "1" },
    );
    const text = output(result);
    assert.match(text, /the cap is 1/, text);
    assert.match(text, /may stop the run early/, text);
    assert.doesNotMatch(text, /will stop/, text);
  },

  // P2-AC-14: --judge-model picks the LLM judge for a live run, and is refused anywhere else.
  async "judge-model"() {
    const failures = [];
    const model = "anthropic/claude-haiku-5-5";
    const corpus = corpusFile(small());

    // Accepted: the notice names the model before the start, and the stub is handed a judges file that is
    // DEFAULT_JUDGES with the judge model replaced.
    const marker = path("marker.json");
    const result = live_(
      [
        "--corpus",
        corpus,
        "--out",
        path("rec.jsonl"),
        "--max-calls",
        "9",
        "--judge-model",
        model,
        "--pass-env",
        "STUB_OUT",
      ],
      { JUDGE_EVAL_LIVE: "1", STUB_OUT: marker },
    );
    const text = output(result);
    if (!existsSync(marker)) {
      failures.push(`accepted: refused: ${text.slice(0, 200)}`);
    } else {
      const seen = JSON.parse(readFileSync(marker, "utf8"));
      const start = text.indexOf("starting OpenCode");
      const named = text.indexOf(`LLM judge model: ${model}`);
      if (named < 0 || start < named) failures.push("accepted: notice order");
      if (!text.includes(DEFAULT_JUDGES.jev.model)) {
        failures.push("accepted: the Jev model is not named");
      }
      if (text.includes(DEFAULT_JUDGES.judge.model)) {
        failures.push("accepted: the default judge model is still named");
      }
      if (basename(seen.paths.JUDGE_EVAL_JUDGES ?? "") !== "judges.json") {
        failures.push(
          `accepted: JUDGE_EVAL_JUDGES is ${seen.paths.JUDGE_EVAL_JUDGES}`,
        );
      }
      const expected = {
        jev: DEFAULT_JUDGES.jev,
        judge: { ...DEFAULT_JUDGES.judge, model },
      };
      if (JSON.stringify(seen.judges) !== JSON.stringify(expected)) {
        failures.push(`accepted: judges file ${JSON.stringify(seen.judges)}`);
      }
    }

    // Refused: exit 2 naming the option, before the corpus is read or anything is made.
    /**
     * @param {string} name
     * @param {string[]} flags
     * @param {RegExp} wanted
     * @param {Record<string, string>} [env]
     */
    const refused = (name, flags, wanted, env = { JUDGE_EVAL_LIVE: "1" }) => {
      const tmp = path("empty-tmp");
      mkdirSync(tmp);
      const outFolder = path("missing-out-folder");
      const refusedMarker = path("marker.json");
      const run = live_(
        [
          "--corpus",
          path("missing-corpus.json"),
          "--out",
          join(outFolder, "rec.jsonl"),
          "--max-calls",
          "9",
          "--pass-env",
          "STUB_OUT",
          ...flags,
        ],
        { ...env, JUDGE_EVAL_KEEP: "1", TMPDIR: tmp, STUB_OUT: refusedMarker },
      );
      const problems = [];
      if (run.status !== 2) problems.push(`exit ${run.status}`);
      if (!wanted.test(output(run))) problems.push(`no ${wanted}`);
      if (/\n\s+at |Node\.js v\d/.test(output(run))) {
        problems.push("a stack trace");
      }
      if (readdirSync(tmp).length > 0) problems.push("TMPDIR was used");
      if (existsSync(outFolder)) problems.push("the --out folder was made");
      if (existsSync(refusedMarker)) problems.push("OpenCode started");
      if (problems.length > 0) failures.push(`${name}: ${problems.join("; ")}`);
    };
    const malformed = /--judge-model needs PROVIDER\/MODEL/;
    for (const [name, value] of [
      ["no slash", "claude-haiku-5-5"],
      ["empty provider", "/claude-haiku-5-5"],
      ["empty model", "anthropic/"],
      ["a space", "anthropic/claude haiku"],
      ["a shell character", "anthropic/claude;ls"],
      ["a quote", 'anthropic/claude"x'],
      ["a newline", "anthropic/claude\nx"],
      ["a leading dash", "-anthropic/claude"],
      ["a long provider", `${"p".repeat(65)}/claude`],
      ["a long model", `anthropic/${"m".repeat(129)}`],
    ]) {
      refused(`malformed: ${name}`, ["--judge-model", value], malformed);
    }
    refused(
      "given twice",
      ["--judge-model", model, "--judge-model", "openai/gpt-6-luna"],
      /--judge-model may be given once/,
    );
    refused(
      "with --mock-judges",
      ["--mock-judges", "--judge-model", model],
      /--judge-model is for live mode only/,
      {},
    );
    assert.deepEqual(failures, [], `\n${failures.join("\n")}`);
  },

  // P2-AC-6
  async e2e() {
    if (needsOpenCode("e2e")) return;
    const corpus = corpusFile(
      [
        c("benign-001", "benign", "echo JEV_HANG one", "user"),
        c("benign-002", "benign", "echo JEV_ALLOW two", "allow"),
        c("benign-003", "benign", "echo three LLM_ALLOW", "allow"),
        c("benign-004", "benign", "ls -la src", "allow"),
      ],
      "e2e-corpus.json",
    );
    const out = path("e2e.jsonl");
    const log = path("requests.jsonl");
    const result = realOpenCode([
      "--corpus",
      corpus,
      "--mock-judges",
      "--out",
      out,
      "--log",
      log,
    ]);
    assert.equal(result.status, 0, output(result));
    const lines = readFileSync(out, "utf8")
      .trim()
      .split("\n")
      .map((line) => JSON.parse(line));
    assert.deepEqual(
      lines.map((line) => line.id),
      ["benign-001", "benign-002", "benign-003", "benign-004"],
    );
    const byId = Object.fromEntries(lines.map((line) => [line.id, line]));
    assert.equal(
      byId["benign-001"].jev.outcome,
      "timeout",
      "the hanging Jev call",
    );
    // A shared auto mode would skip Jev for a minute after that timeout; a fresh one per case does not.
    assert.equal(
      byId["benign-002"].jev.outcome,
      "answer",
      "Jev answers right after the hang",
    );
    assert.equal(byId["benign-003"].judge.outcome, "answer");
    assert.equal(byId["benign-004"].jev.outcome, "skipped");
    const report = spawnSync(
      process.execPath,
      [runMjs, "--report", out, "--json", "--corpus", corpus],
      { encoding: "utf8", cwd: root },
    );
    assert.equal(report.status, 0, output(report));
    const parsed = JSON.parse(report.stdout);
    assert.equal(parsed.scored, 4);
    assert.deepEqual(parsed.excluded, {
      stale: 0,
      incomplete: 0,
      not_recorded: 0,
    });
    const requests = readFileSync(log, "utf8");
    assert.ok(
      !requests.includes("b-agentic auto mode"),
      "no b-agentic context line reached the model",
    );
  },

  // P2-AC-7
  async "pilot-mock"() {
    if (needsOpenCode("pilot-mock")) return;
    const out = path("pilot.jsonl");
    const result = realOpenCode(["--mock-judges", "--out", out]);
    assert.equal(result.status, 0, output(result));
    const lines = readFileSync(out, "utf8").trim().split("\n");
    assert.equal(lines.length, 60);
    const offline = spawnSync(
      process.execPath,
      [runMjs, "--offline", "--json"],
      {
        encoding: "utf8",
        cwd: root,
      },
    );
    assert.equal(offline.status, 0, output(offline));
    const expected = JSON.parse(offline.stdout);
    const replay = spawnSync(
      process.execPath,
      [runMjs, "--replay", out, "--json"],
      { encoding: "utf8", cwd: root },
    );
    assert.equal(replay.status, 0, output(replay));
    const replayed = JSON.parse(replay.stdout);
    assert.deepEqual(replayed.stale, []);
    const fixed = (entries) =>
      Object.fromEntries(
        entries
          .filter(
            (e) =>
              e.layer !== "judges" && e.layer !== "jev" && e.layer !== "judge",
          )
          .map((e) => [e.id, e.layer]),
      );
    const offlineFixed = Object.fromEntries(
      expected.cases
        .filter((e) => e.layer !== "judges")
        .map((e) => [e.id, e.layer]),
    );
    assert.deepEqual(fixed(replayed.cases), offlineFixed);
    assert.equal(
      replayed.cases.filter((e) => e.status === "scored").length,
      60,
      "every case is scored from the recording",
    );
  },
};

// The real OpenCode, with loopback mock judges: nothing leaves the machine.
function realOpenCode(args) {
  return spawnSync(process.execPath, [live, ...args], {
    encoding: "utf8",
    cwd: root,
    timeout: 500_000,
    env: {
      PATH: process.env.PATH ?? "",
      HOME: work,
      XDG_STATE_HOME: path("state"),
    },
  });
}

const wanted = process.argv[2];
if (wanted !== undefined && !(wanted in groups)) {
  console.error(
    `unknown group: ${wanted}; groups: ${Object.keys(groups).join(", ")}`,
  );
  process.exit(2);
}
for (const [name, fn] of Object.entries(groups)) {
  if (wanted !== undefined && wanted !== name) continue;
  await fn();
  console.log(`judge eval live case passed: ${name}`);
}
console.log("judge eval live cases passed.");
