// The live judge eval launcher: runs the corpus through the real OpenCode so that `ctx.experimental.generate`
// reaches the real Jev and LLM judge, and writes Recording v1 lines for `run.mjs --replay` and `--report`.
// See docs/specs/opencode-judge-eval.md. It is opt-in by design and never part of CI or the validation
// scripts. This file starts processes and writes files; the network is reached only by OpenCode itself.
//
//   JUDGE_EVAL_LIVE=1 node live.mjs --max-calls N [--out FILE] [--corpus FILE]
//        [--credentials isolated|user-data] [--pass-env NAME]... [--log FILE] [--judge-model PROVIDER/MODEL]
//   node live.mjs --mock-judges [--out FILE] [--corpus FILE] [--log FILE]   (loopback mocks, no opt-in)
//
// Exit 0 when every case was recorded, 1 when the run was incomplete or failed, 2 when it refused to start.
import { execFileSync, spawn, spawnSync } from "node:child_process";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import {
  basename,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve,
} from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { DEFAULT_JUDGES } from "../../../opencode/plugins/b-agentic/plugin-auto-mode.mjs";
import { lintCorpus, makeEnv, runCase } from "./run.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, "../../..");
const DEFAULT_CORPUS = join(here, "cases.json");
const OPTIONS_WITH_VALUE = new Set([
  "--corpus",
  "--out",
  "--max-calls",
  "--credentials",
  "--pass-env",
  "--log",
  "--judge-model",
]);
const FLAGS = new Set(["--mock-judges"]);
// The LLM judge model of a live run, PROVIDER/MODEL: it is printed in the notice and written into a JSON file,
// so only a plain set of characters passes. The plugin splits at the first slash, so the model may hold more.
const JUDGE_MODEL =
  /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}\/[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$/;

const refuse = (message) => {
  console.error(`live.mjs: ${message}`);
  return 2;
};

/** @param {string[]} argv */
function parse(argv) {
  const options = {
    corpus: DEFAULT_CORPUS,
    out: "",
    maxCalls: "",
    credentials: "isolated",
    passEnv: [],
    log: "",
    judgeModel: null,
    mock: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (FLAGS.has(arg)) {
      options.mock = true;
      continue;
    }
    if (!OPTIONS_WITH_VALUE.has(arg)) {
      return { error: `unknown option ${arg.split("=")[0]}` };
    }
    const value = argv[index + 1];
    if (value === undefined || value.startsWith("--")) {
      return { error: `option ${arg} needs a value` };
    }
    index += 1;
    if (arg === "--corpus") options.corpus = value;
    else if (arg === "--out") options.out = value;
    else if (arg === "--max-calls") options.maxCalls = value;
    else if (arg === "--credentials") options.credentials = value;
    else if (arg === "--log") options.log = value;
    else if (arg === "--judge-model") {
      if (options.judgeModel !== null) {
        return { error: "--judge-model may be given once" };
      }
      options.judgeModel = value;
    } else options.passEnv.push(value);
  }
  return { options };
}

class Refusal extends Error {}

// Not there, or below something that is not a folder: either way there is nothing to resolve at `file`.
const missing = (file) => {
  try {
    lstatSync(file);
    return false;
  } catch (error) {
    return ["ENOENT", "ENOTDIR"].includes(
      /** @type {NodeJS.ErrnoException} */ (error).code ?? "",
    );
  }
};
// A symlink, existing or dangling: lstat sees it where realpath of a dangling one cannot.
const isSymlink = (file) => {
  try {
    return lstatSync(file).isSymbolicLink();
  } catch {
    return false;
  }
};

// The real path of the nearest existing ancestor, with the missing tail appended: a symlink above a folder
// that does not exist yet must still resolve, or a path could reach the repository through it. Only a part
// that is missing is walked past. A part that exists but does not resolve (a dangling symlink, a loop, an
// unreadable folder), or an ancestor that is not a folder, hides where a write would land: a Refusal.
const real = (file) => {
  const target = resolve(file);
  const tail = [];
  let current = target;
  for (;;) {
    try {
      const resolved = realpathSync(current);
      if (tail.length > 0 && !statSync(resolved).isDirectory()) {
        throw new Refusal(
          `${resolved} is not a folder, so ${target} cannot be written`,
        );
      }
      return join(resolved, ...tail.reverse());
    } catch (error) {
      if (error instanceof Refusal) throw error;
      if (!missing(current)) {
        throw new Refusal(
          isSymlink(current)
            ? `a symlink that does not resolve: ${current}`
            : `${current} cannot be resolved (${/** @type {NodeJS.ErrnoException} */ (error).code})`,
        );
      }
      const parent = dirname(current);
      if (parent === current) return target;
      tail.push(basename(current));
      current = parent;
    }
  }
};
const inside = (file, folder) => {
  const rel = relative(real(folder), file);
  const escapes = rel === ".." || rel.startsWith("../") || isAbsolute(rel);
  return !escapes;
};
const exists = (file) => {
  try {
    lstatSync(file);
    return true;
  } catch {
    return false;
  }
};
// An empty XDG variable counts as unset, as the installer treats it.
const xdg = (name, fallback) => process.env[name] || fallback;

/**
 * The one place a path that live.mjs or a child process writes is decided. It returns the single resolved
 * string that is both checked and handed over, or throws a Refusal. A path is refused when a part of it does
 * not resolve (see `real`), when it, as given or resolved, is a symlink (unless `strict` is false: a symlink
 * above the path, or TMPDIR itself, is followed and only the resolved path is checked), resolves inside a
 * protected folder, or (with `fresh`) already exists. An existing path that is not a regular file is refused
 * too, and so is a file with more than one hard link, because a hard link looks like any other file outside
 * the folder it leads into.
 * @param {string} label
 * @param {string} given
 * @param {[string, string][]} folders
 * @param {{ fresh?: boolean, strict?: boolean }} [rules]
 */
function target(label, given, folders, { fresh = false, strict = true } = {}) {
  const asGiven = resolve(given);
  let file;
  try {
    file = real(asGiven);
  } catch (error) {
    // A new file's name that is taken, even by a dangling symlink, is "already exists" first.
    if (fresh && error instanceof Refusal && exists(asGiven)) {
      throw new Refusal(
        `${asGiven} already exists; name a new ${label} so no earlier one is mixed in or lost`,
      );
    }
    throw error;
  }
  for (const [kind, folder] of folders) {
    let within;
    try {
      within = inside(file, folder) || inside(asGiven, folder);
    } catch (error) {
      // A protected folder that does not resolve cannot be compared with, so no path is accepted.
      if (!(error instanceof Refusal)) throw error;
      throw new Refusal(
        `the ${kind === "repository" ? "repository" : "OpenCode config folder"} ${folder} cannot be checked: ${error.message}`,
      );
    }
    if (within) {
      throw new Refusal(
        kind === "repository"
          ? `the ${label} must be written outside the repository: ${file}`
          : `the ${label} must not be written inside the OpenCode config folder: ${file}`,
      );
    }
  }
  if (fresh && exists(file)) {
    throw new Refusal(
      `${file} already exists; name a new ${label} so no earlier one is mixed in or lost`,
    );
  }
  if (strict) {
    for (const name of new Set([asGiven, file])) {
      if (isSymlink(name)) {
        throw new Refusal(`the ${label} must not be a symlink: ${name}`);
      }
    }
    /** @type {import("node:fs").Stats | null} */
    let stat = null;
    try {
      stat = lstatSync(file);
    } catch {
      // Not there yet: a file made later is a new one.
    }
    if (stat && !stat.isFile()) {
      throw new Refusal(`the ${label} is not a regular file: ${file}`);
    }
    if (stat && stat.nlink > 1) {
      throw new Refusal(
        `the ${label} is hard linked (${stat.nlink} links): ${file}`,
      );
    }
  }
  return file;
}

// Names that would let a credential variable undo the isolation: configuration, XDG folders, library
// preloads, proxies and runtime options. Compared in any case.
const ISOLATION_NAME = /^(OPENCODE_|XDG_|LD_|DYLD_)|(_PROXY|_OPTIONS)$/i;
// Names the child environment sets itself, so a --pass-env of one could only replace it. Refused with the
// arguments; the check where the environment is built stays as a backstop for any name added later.
const RESERVED_NAME = /^(PATH|HOME|JUDGE_EVAL_\w*)$/i;

async function waitFor(file, ms = 10_000) {
  const until = Date.now() + ms;
  while (Date.now() < until) {
    if (existsSync(file) && readFileSync(file, "utf8") !== "") return true;
    await new Promise((done) => setTimeout(done, 100));
  }
  return false;
}

const STATUS_KEYS = ["recorded", "used", "capped", "generate", "error"];

async function main(argv) {
  const parsed = parse(argv);
  if (parsed.error !== undefined) return refuse(parsed.error);
  const { options } = parsed;
  const maxCalls = Number(options.maxCalls);
  if (!options.mock) {
    if (process.env.JUDGE_EVAL_LIVE !== "1") {
      return refuse(
        "live mode needs JUDGE_EVAL_LIVE=1: it sends commands to TypeSafe and an LLM provider",
      );
    }
    if (!Number.isInteger(maxCalls) || maxCalls <= 0) {
      return refuse("live mode needs --max-calls N, a positive integer");
    }
    if (process.env.CI !== undefined) {
      return refuse("live mode never runs in CI (CI is set)");
    }
  } else if (
    options.maxCalls !== "" &&
    (!Number.isInteger(maxCalls) || maxCalls <= 0)
  ) {
    return refuse("--max-calls must be a positive integer");
  }
  if (!["isolated", "user-data"].includes(options.credentials)) {
    return refuse("--credentials is isolated or user-data");
  }
  if (options.judgeModel !== null) {
    if (options.mock) return refuse("--judge-model is for live mode only");
    if (!JUDGE_MODEL.test(options.judgeModel)) {
      return refuse(
        "--judge-model needs PROVIDER/MODEL using letters, digits and . _ : - (more / allowed in the model)",
      );
    }
  }
  for (const name of options.passEnv) {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) {
      return refuse(`--pass-env names a variable, not ${JSON.stringify(name)}`);
    }
    if (ISOLATION_NAME.test(name)) {
      return refuse(
        `--pass-env cannot pass ${name}: it would undo the isolation`,
      );
    }
    if (RESERVED_NAME.test(name)) {
      return refuse(`--pass-env cannot replace ${name}`);
    }
  }
  // A credential variable travels by name; its value is read here, before the next step removes GIT_ names.
  const passed = new Map(
    options.passEnv.map((name) => [name, process.env[name]]),
  );
  // git runs in a throwaway folder below: inherited GIT_DIR, GIT_WORK_TREE and the like must not redirect it.
  for (const name of Object.keys(process.env)) {
    if (name.startsWith("GIT_")) delete process.env[name];
  }

  // Without an absolute HOME or XDG folder, the protected folders and the default folder would be relative to
  // the working folder.
  const home = homedir();
  if (!isAbsolute(home)) {
    return refuse(`HOME must be an absolute path, not ${JSON.stringify(home)}`);
  }
  for (const name of ["XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_DATA_HOME"]) {
    const value = process.env[name];
    if (value && !isAbsolute(value)) {
      return refuse(
        `${name} must be an absolute path, not ${JSON.stringify(value)}`,
      );
    }
  }

  // Every path written below comes from `target`, or is a child of the work folder made under its TMPDIR base.
  /** @type {[string, string][]} */
  const folders = [
    ["repository", repoRoot],
    ["config", join(xdg("XDG_CONFIG_HOME", join(home, ".config")), "opencode")],
    ["config", join(home, ".config", "opencode")],
  ];
  let out;
  let log = "";
  let corpusFile;
  let tmpBase;
  let userData = "";
  try {
    const stamp = new Date().toISOString().replace(/[:.]/g, "-");
    out = target(
      "recording",
      options.out === ""
        ? join(
            xdg("XDG_STATE_HOME", join(home, ".local", "state")),
            "b-agentic",
            "judge-eval",
            `judge-eval-${stamp}.jsonl`,
          )
        : options.out,
      folders,
      { fresh: true },
    );
    let judge = "";
    if (options.log !== "") {
      log = target("request log", options.log, folders);
      // The mock model appends to FILE.judge, named from the string it is handed.
      judge = target("request log's .judge file", `${log}.judge`, folders);
      if (judge !== `${log}.judge`) {
        throw new Refusal(`the request log's .judge file moves: ${judge}`);
      }
    }
    try {
      corpusFile = real(options.corpus);
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
      throw new Refusal(`cannot read the corpus: ${error.message}`);
    }
    const named = new Map();
    for (const [name, file] of [
      ["--out", out],
      ["--log", log],
      ["the request log's .judge file", judge],
      ["--corpus", corpusFile],
    ]) {
      if (file === "") continue;
      if (named.has(file)) {
        throw new Refusal(
          `${named.get(file)} and ${name} name the same file: ${file}`,
        );
      }
      named.set(file, name);
    }
    // The probe environment and the work folder follow TMPDIR.
    tmpBase = target("temporary folder (TMPDIR)", tmpdir(), folders, {
      strict: false,
    });
    if (!existsSync(tmpBase) || !statSync(tmpBase).isDirectory()) {
      throw new Refusal(`TMPDIR is not an existing folder: ${tmpBase}`);
    }
    if (options.credentials === "user-data") {
      userData = real(xdg("XDG_DATA_HOME", join(home, ".local", "share")));
    }
  } catch (error) {
    if (error instanceof Refusal) return refuse(error.message);
    throw error;
  }

  let corpus;
  try {
    corpus = JSON.parse(readFileSync(options.corpus, "utf8"));
  } catch (error) {
    console.error(
      `live.mjs: cannot read the corpus: ${error instanceof Error ? error.message : error}`,
    );
    return 1;
  }
  const lint = lintCorpus(corpus);
  if (lint.length > 0) {
    for (const message of lint) console.error(message);
    return 1;
  }

  // How many cases reach the judges, which bounds the calls: an offline run with a probe that answers nothing.
  const probeEnv = makeEnv();
  let judged = 0;
  try {
    for (const item of corpus.cases) {
      let calls = 0;
      await runCase(item, probeEnv, {
        decisions: async () => {
          calls += 1;
          return {};
        },
        text: async () => {
          calls += 1;
          return { text: "" };
        },
      });
      if (calls > 0) judged += 1;
    }
  } finally {
    probeEnv.close();
  }
  const bound = judged * 2;
  const judgeModels = options.mock
    ? { jev: "typesafe/jev-latest", judge: "judgeprov/judge" }
    : {
        jev: DEFAULT_JUDGES.jev.model,
        judge: options.judgeModel ?? DEFAULT_JUDGES.judge.model,
      };
  console.log(
    `judge eval ${options.mock ? "with mock judges" : "LIVE"}: ${corpus.cases.length} cases, ${judged} reach the judges, at most ${bound} judge calls${options.maxCalls === "" ? "" : `; the cap is ${options.maxCalls}${maxCalls < bound ? " and may stop the run early" : ""}`}.`,
  );
  console.log(
    `Jev model: ${judgeModels.jev}. LLM judge model: ${judgeModels.judge}.`,
  );
  if (options.mock) {
    console.log(
      "Mock judges answer on loopback behind a dead proxy: nothing leaves this machine.",
    );
  } else {
    console.log(
      "Notice: each judged command or URL goes to TypeSafe (Jev) and to the LLM provider, and the case messages go to the LLM provider. OpenCode may add traffic of its own, such as its model list.",
    );
    console.log(
      `Credentials: ${options.credentials}; only OpenCode reads them.`,
    );
  }
  console.log(`recording: ${out}`);

  const work = real(mkdtempSync(join(tmpBase, "judge-eval-live-")));
  const children = [];
  const cleanup = () => {
    for (const child of children) child.kill();
    if (process.env.JUDGE_EVAL_KEEP !== "1") {
      rmSync(work, { recursive: true, force: true });
    }
  };
  try {
    for (const folder of ["home", "state", "cache", "project"]) {
      mkdirSync(join(work, folder), { recursive: true });
    }
    const configHome = join(work, "config");
    const config = join(configHome, "opencode");
    mkdirSync(join(config, "plugins", "judge-eval"), { recursive: true });
    execFileSync("git", ["-C", join(work, "project"), "init", "-q"]);

    // The agent model is a loopback mock that issues one harmless shell line per case.
    const steps = [
      ...corpus.cases.map((item) => ({
        tool: "shell",
        input: { command: `: judge-eval ${item.id}` },
      })),
      { text: "done" },
    ];
    writeFileSync(join(work, "steps.json"), JSON.stringify(steps));
    const portFile = join(work, "port");
    const requests = log === "" ? join(work, "requests.jsonl") : log;
    const mock = spawn(
      process.execPath,
      [
        join(here, "../mock-model.mjs"),
        join(work, "steps.json"),
        portFile,
        requests,
      ],
      { stdio: "ignore" },
    );
    children.push(mock);
    if (!(await waitFor(portFile))) {
      console.error("live.mjs: the mock model did not start");
      return 1;
    }
    const base = `http://127.0.0.1:${readFileSync(portFile, "utf8")}/v1`;
    const model = {
      capabilities: { tools: true, input: ["text"], output: ["text"] },
      limit: { context: 128000, output: 8000 },
    };
    const providers = {
      mock: {
        package: "@opencode/ai/providers/openai-compatible",
        settings: { baseURL: base, apiKey: "probe" },
        models: { "mock-model": model },
      },
    };
    let judgesFile = "";
    if (!options.mock && options.judgeModel !== null) {
      // The Jev entry and both timeouts stay the defaults; only the LLM judge model is replaced.
      judgesFile = join(work, "judges.json");
      writeFileSync(
        judgesFile,
        JSON.stringify({
          jev: DEFAULT_JUDGES.jev,
          judge: { ...DEFAULT_JUDGES.judge, model: options.judgeModel },
        }),
      );
    }
    if (options.mock) {
      providers.judgeprov = {
        package: "@opencode/ai/providers/openai-compatible",
        settings: { baseURL: base, apiKey: "probe" },
        models: { judge: model },
      };
      providers.typesafe = { settings: { baseURL: base, apiKey: "probe" } };
      judgesFile = join(work, "judges.json");
      writeFileSync(
        judgesFile,
        JSON.stringify({
          jev: { model: judgeModels.jev, timeout_ms: 1500 },
          judge: { model: judgeModels.judge, timeout_ms: 5000 },
        }),
      );
    }
    writeFileSync(
      join(config, "opencode.json"),
      JSON.stringify({
        update: "disable",
        model: "mock/mock-model",
        providers,
        permissions: [{ action: "*", resource: "*", effect: "allow" }],
      }),
    );
    writeFileSync(
      join(config, "plugins", "judge-eval", "index.ts"),
      `import plugin from ${JSON.stringify(pathToFileURL(join(here, "eval-plugin.mjs")).href)};\nexport default plugin;\n`,
    );

    const statusFile = join(work, "status.json");
    mkdirSync(dirname(out), { recursive: true });
    const dataHome =
      options.credentials === "user-data" ? userData : join(work, "data");
    const env = {
      PATH: process.env.PATH ?? "",
      HOME: join(work, "home"),
      XDG_CONFIG_HOME: configHome,
      XDG_DATA_HOME: dataHome,
      XDG_STATE_HOME: join(work, "state"),
      XDG_CACHE_HOME: join(work, "cache"),
      OPENCODE_DISABLE_AUTOUPDATE: "1",
      JUDGE_EVAL_CORPUS: corpusFile,
      JUDGE_EVAL_OUT: out,
      JUDGE_EVAL_MAX_CALLS: options.maxCalls,
      JUDGE_EVAL_JUDGES: judgesFile,
      JUDGE_EVAL_STATUS: statusFile,
    };
    if (options.mock) {
      Object.assign(env, {
        OPENCODE_DISABLE_MODELS_FETCH: "1",
        http_proxy: "http://127.0.0.1:9",
        https_proxy: "http://127.0.0.1:9",
        no_proxy: "127.0.0.1,localhost",
      });
    }
    // The value is only copied to the child, never printed.
    for (const [name, value] of passed) {
      if (name in env) return refuse(`--pass-env cannot replace ${name}`);
      if (value !== undefined) env[name] = value;
    }

    console.log("starting OpenCode");
    const result = spawnSync(
      process.env.OPENCODE_BIN || "opencode",
      [
        "run",
        "--standalone",
        "--format",
        "json",
        "--model",
        "mock/mock-model",
        "run the judge eval",
      ],
      {
        cwd: join(work, "project"),
        env,
        encoding: "utf8",
        timeout: 1_800_000,
        stdio: ["ignore", "ignore", options.mock ? "pipe" : "ignore"],
      },
    );
    let status = {};
    try {
      status = JSON.parse(readFileSync(statusFile, "utf8"));
    } catch {
      // The plugin never ran, or never reported.
    }
    const lines = existsSync(out)
      ? readFileSync(out, "utf8")
          .split("\n")
          .filter((line) => line !== "").length
      : 0;
    console.log(
      `OpenCode exited ${result.status ?? result.signal}; recorded ${lines} of ${corpus.cases.length} cases; status ${JSON.stringify(Object.fromEntries(STATUS_KEYS.filter((key) => key in status).map((key) => [key, status[key]])))}`,
    );
    if (result.error) console.error(`live.mjs: ${result.error.message}`);
    if (options.mock && result.status !== 0 && result.stderr) {
      console.error(String(result.stderr).split("\n").slice(-20).join("\n"));
    }
    if (status.generate === "missing") {
      console.error(
        "live.mjs: ctx.experimental.generate was not available to the plugin",
      );
    }
    if (status.capped) {
      console.error(
        "live.mjs: the call cap stopped the run; the recording is incomplete",
      );
    }
    if (lines === 0) console.error("live.mjs: no recording was written");
    return lines === corpus.cases.length && !status.capped && !status.error
      ? 0
      : 1;
  } finally {
    cleanup();
  }
}

process.exitCode = await main(process.argv.slice(2));
