#!/usr/bin/env bun
// b-agentic candidate snapshot: a read-only CLI that computes the kernel's
// frozen-review-candidate identity so the model does not hash it by hand.
// Usage: b-candidate-snapshot.mjs [--include-ignored <path>]... [--fingerprint]
// Exit: 0 complete, 3 incomplete (protected/submodule/unhashable content),
// 2 refused or failed. Output is JSON on stdout.
//
// Identity = HEAD, SHA-256 of the staged and unstaged binary diffs, and the
// sorted relevant untracked paths with type and content digest. Git-ignored
// files are excluded unless the caller names them in `include_ignored`; they
// are then hashed like untracked files. Paths that
// match the likely-secret patterns are listed by path only and never hashed or diffed; any
// such path, or any entry that cannot be hashed, makes the snapshot incomplete
// so the kernel's "block if its identity cannot safely be checked" applies.
// A tracked file that git is told to skip (assume-unchanged, or skip-worktree
// while the file exists on disk) is listed in `index_flags` and also makes the
// snapshot incomplete, since both diffs would omit its edits. The index is
// never modified.
//
// Git always runs as an argv (no shell). GIT_OPTIONAL_LOCKS=0 keeps it from
// refreshing the index, and the tool refuses when a repository clean/process
// filter would run a program, so it never writes inside the repository.
// Protected tracked paths and submodules are excluded by pathspec from every
// diff (names included) so git never compares their working-tree content; the
// tool never hashes, diffs, or returns protected content. Git's own ignore-file
// and attribute processing still reads what git would read for `git status`;
// that is not exposure, and it is documented as a residual boundary.
//
// SNAPSHOT_DIFF_FLAGS and PROTECTED_RULES (in b-protected.mjs) must stay aligned
// with the permission rules the generator renders. Edit them together.
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import {
  closeSync,
  createReadStream,
  fstatSync,
  lstatSync,
  openSync,
  readSync,
  readlinkSync,
  realpathSync,
} from "node:fs";
import { pathToFileURL } from "node:url";
import { PROTECTED_RULES, isProtected } from "./b-protected.mjs";
export { PROTECTED_RULES, isProtected };
export const SNAPSHOT_SCHEMA = "b-candidate-snapshot/4";
export const SNAPSHOT_DIFF_FLAGS = [
  "--no-ext-diff",
  "--no-textconv",
  "--no-color",
  "--no-renames",
  "--ignore-submodules=none",
  "--submodule=short",
  "--binary",
];
const TIMEOUT_MS = 120_000;
const KEPT_GIT_ENV = new Set([
  "GIT_CEILING_DIRECTORIES",
  "GIT_CONFIG_GLOBAL",
  "GIT_CONFIG_SYSTEM",
  "GIT_CONFIG_NOSYSTEM",
  "GIT_EXEC_PATH",
]);
// Every excluded path becomes one git argument; refuse rather than hit ARG_MAX.
const MAX_EXCLUDED_PATHS = 400;
// Explicitly included ignored files are hashed one by one; refuse a runaway tree.
const MAX_IGNORED_FILES = 2000;
const MAX_IGNORED_SPECS = 50;
function entry(raw) {
  const text = raw.toString("utf8");
  const valid = Buffer.from(text, "utf8").equals(raw);
  return {
    raw,
    label: text,
    hex: valid ? null : raw.toString("hex"),
    match: raw.toString("latin1"),
  };
}
function sortedEntries(raws) {
  const unique = new Map(raws.map((raw) => [raw.toString("hex"), raw]));
  return [...unique.values()].sort((a, b) => Buffer.compare(a, b)).map(entry);
}
function splitZ(output) {
  const items = [];
  let start = 0;
  for (let index = 0; index < output.length; index++) {
    if (output[index] === 0) {
      if (index > start) items.push(output.subarray(start, index));
      start = index + 1;
    }
  }
  if (start < output.length) items.push(output.subarray(start));
  return items;
}
function git(cwd, args, signal, options = {}) {
  return new Promise((resolve, reject) => {
    // Pin everything that could run a program or change the diff format:
    // fsmonitor hooks, submodule rendering, and external diff/textconv drivers
    // (also refused by flag). Repository clean/process filters are checked
    // separately because no `-c` override can neutralize them safely.
    const env = {};
    for (const [key, value] of Object.entries(process.env)) {
      // Drop every inherited GIT_* control (pathspec mode, external diff,
      // attribute source, lazy fetch, ...) except a few location/config ones;
      // pathspec variables in particular would disable the exclusions below.
      if (value === undefined) continue;
      if (key.startsWith("GIT_") && !KEPT_GIT_ENV.has(key)) continue;
      env[key] = value;
    }
    env.GIT_OPTIONAL_LOCKS = "0";
    env.GIT_TERMINAL_PROMPT = "0";
    env.GIT_NO_LAZY_FETCH = "1";
    env.LC_ALL = "C";
    const child = spawn(
      "git",
      [
        "-c",
        "core.fsmonitor=false",
        "-c",
        "core.quotePath=false",
        "-c",
        "diff.submodule=short",
        "-c",
        "diff.ignoreSubmodules=none",
        ...args,
      ],
      {
        cwd,
        shell: false,
        signal,
        timeout: TIMEOUT_MS,
        env,
        stdio: [options.input ? "pipe" : "ignore", "pipe", "pipe"],
      },
    );
    const chunks = [];
    let stderr = "";
    child.stdout?.on("data", (chunk) => {
      if (options.sink) options.sink.update(chunk);
      else chunks.push(chunk);
    });
    child.stderr?.on("data", (chunk) => {
      stderr += chunk.toString("utf8");
    });
    if (options.input && child.stdin) {
      child.stdin.on("error", () => undefined);
      child.stdin.end(options.input);
    }
    child.on("error", reject);
    child.on("close", (code) =>
      resolve({ code: code ?? -1, stdout: Buffer.concat(chunks), stderr }),
    );
  });
}
// Start independent reads together and rethrow the first failure in argument
// order, so a refusal never depends on which git process finished first.
async function settled(...promises) {
  const results = await Promise.allSettled(promises);
  const failed = results.find((result) => result.status === "rejected");
  if (failed) throw failed.reason;
  return results.map(
    (result) => /** @type {PromiseFulfilledResult<any>} */ (result).value,
  );
}
async function gitOk(cwd, args, signal, input) {
  const result = await git(cwd, args, signal, { input });
  if (result.code !== 0) {
    throw new Error(
      `git ${args[0]} failed: ${result.stderr.trim() || result.code}`,
    );
  }
  return result.stdout;
}
function excludeSpecs(excluded) {
  if (excluded.length > MAX_EXCLUDED_PATHS) {
    throw new Error(
      `snapshot refused: ${excluded.length} protected or submodule paths exceed the ${MAX_EXCLUDED_PATHS}-path limit; block the review and report the gap`,
    );
  }
  return excluded.map((item) => {
    if (item.hex !== null) {
      throw new Error(
        `snapshot refused: a protected or submodule path is not valid UTF-8 (hex ${item.hex}) and cannot be excluded from git diff without reading it`,
      );
    }
    return `:(exclude,literal)${item.label}`;
  });
}
function diffArgs(cached, mode, excluded) {
  return [
    "diff",
    ...mode,
    ...(cached ? ["--cached"] : []),
    "--",
    ".",
    ...excludeSpecs(excluded),
  ];
}
async function diffNames(cwd, cached, excluded, signal) {
  return splitZ(
    await gitOk(
      cwd,
      diffArgs(
        cached,
        [
          "--name-only",
          "-z",
          "--no-renames",
          "--ignore-submodules=none",
          "--submodule=short",
        ],
        excluded,
      ),
      signal,
    ),
  );
}
async function diffDigest(cwd, cached, excluded, signal) {
  const hash = createHash("sha256");
  const result = await git(
    cwd,
    diffArgs(cached, SNAPSHOT_DIFF_FLAGS, excluded),
    signal,
    {
      sink: hash,
    },
  );
  if (result.code !== 0) {
    throw new Error(`git diff failed: ${result.stderr.trim() || result.code}`);
  }
  return hash.digest("hex");
}
// One `git config` read covers both refusals: a promisor (partial-clone)
// repository can fetch missing objects from its remote in the middle of a diff,
// which is a network operation and a write, and repository clean/process filters
// are programs the diff would run, which can write anywhere or read protected
// files. Exit code 1 means no such key.
const REFUSED_CONFIG_KEYS =
  "^(extensions\\.partialclone|remote\\..*\\.promisor|filter\\..*\\.(clean|process))$";
const PARTIAL_CLONE_KEY = /^(extensions\.partialclone|remote\..*\.promisor)$/;
function readRefusedConfig(cwd, signal) {
  return git(
    cwd,
    ["config", "--get-regexp", "-z", REFUSED_CONFIG_KEYS],
    signal,
  );
}
function configKeys(config) {
  if (config.code === 1) return [];
  if (config.code !== 0) {
    throw new Error(
      `git config failed: ${config.stderr.trim() || config.code}`,
    );
  }
  return splitZ(config.stdout).map(
    (record) => record.toString("utf8").split("\n", 1)[0],
  );
}
function assertNotPartialClone(config) {
  if (configKeys(config).some((key) => PARTIAL_CLONE_KEY.test(key))) {
    throw new Error(
      "snapshot refused: partial-clone (promisor) repository; git could fetch missing objects during diff",
    );
  }
}
// Refuse when a path uses a repository clean/process filter.
async function assertNoExecutableFilters(cwd, paths, signal, config) {
  const drivers = new Set();
  for (const key of configKeys(config)) {
    if (key.startsWith("filter.")) {
      drivers.add(key.slice("filter.".length, key.lastIndexOf(".")));
    }
  }
  if (drivers.size === 0 || paths.length === 0) return;
  const input = Buffer.concat(
    paths.flatMap((item) => [item.raw, Buffer.alloc(1)]),
  );
  const output = await gitOk(
    cwd,
    ["check-attr", "-z", "--stdin", "filter"],
    signal,
    input,
  );
  // Fixed `path NUL attribute NUL value NUL` triples; a value may be empty, so
  // empty fields must be kept or every later triple shifts.
  const fields = [];
  let start = 0;
  for (let index = 0; index < output.length; index++) {
    if (output[index] === 0) {
      fields.push(output.subarray(start, index));
      start = index + 1;
    }
  }
  if (start !== output.length || fields.length !== paths.length * 3) {
    throw new Error("snapshot refused: unexpected git check-attr output");
  }
  for (let index = 0; index < fields.length; index += 3) {
    const value = fields[index + 2].toString("utf8");
    if (drivers.has(value)) {
      throw new Error(
        `snapshot refused: repository filter '${value}' has a clean/process command that git diff would run; block the review`,
      );
    }
  }
}
// A file up to this size is read synchronously: with thousands of files, one stream per file costs far more than
// the reads. A larger one stays streamed, so it can still be aborted.
const SYNC_DIGEST_MAX = 1 << 20;
const syncChunk = Buffer.alloc(65536);
// Reads to end of file, not to a size taken earlier, so a file that grows gives the bytes a stream would.
function syncDigest(fd) {
  const hash = createHash("sha256");
  for (;;) {
    const length = readSync(fd, syncChunk, 0, syncChunk.length, null);
    if (length === 0) return hash.digest("hex");
    hash.update(syncChunk.subarray(0, length));
  }
}
function streamDigest(fd, signal) {
  return new Promise((resolve, reject) => {
    const hash = createHash("sha256");
    const stream = createReadStream(null, { fd, signal });
    stream.on("data", (chunk) => hash.update(chunk));
    stream.on("error", reject);
    stream.on("end", () => resolve(hash.digest("hex")));
  });
}
async function fileDigest(path, signal) {
  // The path is a Buffer (raw git bytes); Bun's createReadStream rejects a
  // Buffer path, so open it here and read the descriptor, which both runtimes
  // accept.
  const fd = openSync(path, "r");
  let streamed = false;
  try {
    // The size of the file that was opened, which may no longer be the one lstat saw.
    const opened = fstatSync(fd);
    if (opened.isFile() && opened.size <= SYNC_DIGEST_MAX) {
      signal?.throwIfAborted();
      return syncDigest(fd);
    }
    // The stream owns the descriptor from here and closes it.
    streamed = true;
    return await streamDigest(fd, signal);
  } finally {
    if (!streamed) closeSync(fd);
  }
}
async function describeUntracked(top, item, signal) {
  const base = { path: item.label, path_hex: item.hex };
  const full = Buffer.concat([Buffer.from(`${top}/`), item.raw]);
  try {
    const info = lstatSync(full);
    const mode = (info.mode & 0o777).toString(8).padStart(3, "0");
    if (info.isSymbolicLink()) {
      const target = Buffer.from(readlinkSync(full, { encoding: "buffer" }));
      return {
        ...base,
        type: "symlink",
        mode,
        size: target.length,
        sha256: createHash("sha256").update(target).digest("hex"),
      };
    }
    if (info.isFile()) {
      return {
        ...base,
        type: "file",
        mode,
        size: info.size,
        sha256: await fileDigest(full, signal),
      };
    }
    return {
      ...base,
      type: info.isDirectory() ? "directory" : "other",
      mode,
      size: null,
      sha256: null,
      reason: info.isDirectory()
        ? "nested-repository"
        : "unsupported-file-type",
    };
  } catch (error) {
    if (signal?.aborted) throw error;
    return {
      ...base,
      type: "other",
      mode: null,
      size: null,
      sha256: null,
      reason: "unreadable",
    };
  }
}
function canonicalJson(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (value && typeof value === "object") {
    const record = value;
    return `{${Object.keys(record)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(record[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}
// Expand each caller-named repository-relative path to the git-ignored files
// beneath it. A literal pathspec keeps globs inert, git itself rejects paths
// outside the repository, and a path that names no ignored file is refused so a
// typo cannot silently leave a relevant artifact uncovered.
async function listIgnored(top, specs, signal) {
  if (specs.length > MAX_IGNORED_SPECS) {
    throw new Error(
      `snapshot refused: ${specs.length} include_ignored paths exceed the ${MAX_IGNORED_SPECS}-path limit`,
    );
  }
  const raws = [];
  for (const spec of specs) {
    // A lone surrogate is sent to git as U+FFFD, which could name a different
    // file; require an exact UTF-8 round trip. Absolute paths are refused so the
    // repository-relative contract does not depend on git's normalization.
    if (
      spec === "" ||
      spec.includes("\0") ||
      spec.includes("\uFFFD") ||
      spec.startsWith("/") ||
      Buffer.from(spec, "utf8").toString("utf8") !== spec
    ) {
      throw new Error(
        "snapshot refused: include_ignored paths must be non-empty, repository-relative, valid UTF-8 strings",
      );
    }
    const listed = splitZ(
      await gitOk(
        top,
        [
          "ls-files",
          "--others",
          "--ignored",
          "--exclude-standard",
          "-z",
          "--full-name",
          "--",
          `:(literal)${spec}`,
        ],
        signal,
      ),
    );
    if (listed.length === 0) {
      throw new Error(
        `snapshot refused: include_ignored path '${spec}' matches no git-ignored file; name a repository-relative ignored file or directory`,
      );
    }
    raws.push(...listed);
    if (raws.length > MAX_IGNORED_FILES) {
      throw new Error(
        `snapshot refused: include_ignored covers more than ${MAX_IGNORED_FILES} files; name a narrower path`,
      );
    }
  }
  return raws;
}
// The repository root, and with `withHead` HEAD too when one call answers both.
// An unborn HEAD or any unexpected output falls back to the root-only call and
// leaves `head` undefined, so the caller asks for it separately.
async function resolveTop(cwd, signal, withHead = false) {
  // Always the whole repository, from its top, so a subdirectory cwd can
  // neither narrow the candidate nor hide a protected parent directory.
  // Node decodes a non-UTF-8 working directory lossily to U+FFFD, which can
  // name a different directory; refuse instead of snapshotting a lookalike.
  if (cwd.includes("\uFFFD")) {
    throw new Error(
      "snapshot refused: working directory path is not valid UTF-8 (contains U+FFFD)",
    );
  }
  let rootRaw;
  let head;
  const both = withHead
    ? await git(cwd, ["rev-parse", "--show-toplevel", "HEAD^{commit}"], signal)
    : null;
  if (both?.code === 0) {
    const out = both.stdout;
    const end = out[out.length - 1] === 0x0a ? out.length - 1 : out.length;
    const split = out.lastIndexOf(0x0a, end - 1);
    const tail =
      split === -1 ? "" : out.subarray(split + 1, end).toString("latin1");
    if (/^[0-9a-f]{40}([0-9a-f]{24})?$/.test(tail)) {
      rootRaw = out.subarray(0, split + 1);
      head = tail;
    }
  }
  rootRaw ??= await gitOk(cwd, ["rev-parse", "--show-toplevel"], signal);
  // Remove exactly git's line terminator (a directory name may end in
  // whitespace) and require the root to survive a UTF-8 round trip: a lossy
  // decode would point every later git call at a different directory.
  const rootBytes =
    rootRaw[rootRaw.length - 1] === 0x0a ? rootRaw.subarray(0, -1) : rootRaw;
  const top = rootBytes.toString("utf8");
  if (!Buffer.from(top, "utf8").equals(rootBytes)) {
    throw new Error(
      `snapshot refused: repository root is not valid UTF-8 (hex ${rootBytes.toString("hex")})`,
    );
  }
  return { top, head };
}
export async function computeSnapshot(cwd, signal, includeIgnored = []) {
  const { top, head: knownHead } = await resolveTop(cwd, signal, true);
  // Metadata-only discovery (index and untracked listing read no file content)
  // runs as one parallel round; everything protected or unsupported is decided
  // before any command that compares working-tree content.
  const [headRun, listOutput, stagedOutput, ignoredRaws, refusedConfig] =
    await settled(
      knownHead === undefined
        ? git(top, ["rev-parse", "--verify", "-q", "HEAD^{commit}"], signal)
        : { code: 0, stdout: Buffer.from(knownHead) },
      // One listing of the index (stage records), untracked-not-ignored paths
      // (tag `?`), and the index flags: both diffs below would omit a real edit
      // of a file git is told to skip, while the snapshot looked complete.
      // assume-unchanged (lowercase tag) fails anywhere; skip-worktree only when
      // the file exists on disk, so a sparse checkout still works. Read-only
      // listing; the index is never modified.
      gitOk(
        top,
        [
          "ls-files",
          "-s",
          "-v",
          "-o",
          "--exclude-standard",
          "-z",
          "--full-name",
        ],
        signal,
      ),
      gitOk(
        top,
        [
          "diff",
          "--cached",
          "--name-only",
          "-z",
          "--no-renames",
          "--ignore-submodules=none",
          "--submodule=short",
        ],
        signal,
      ),
      listIgnored(top, includeIgnored, signal),
      readRefusedConfig(top, signal),
    );
  assertNotPartialClone(refusedConfig);
  const head =
    headRun.code === 0 ? headRun.stdout.toString("utf8").trim() : null;
  const trackedRaws = [];
  const untrackedRaws = [];
  const gitlinks = new Map();
  const flagged = new Map();
  for (const record of splitZ(listOutput)) {
    const tag = String.fromCharCode(record[0]);
    if (tag === "?") {
      untrackedRaws.push(record.subarray(2));
      continue;
    }
    const tab = record.indexOf(0x09);
    const meta = record.subarray(2, tab).toString("utf8").split(" ");
    const raw = record.subarray(tab + 1);
    trackedRaws.push(raw);
    if (meta[0] === "160000") {
      gitlinks.set(raw.toString("hex"), { raw, oid: meta[1] });
      continue;
    }
    if (/[a-z]/.test(tag)) {
      flagged.set(raw.toString("hex"), { raw, flag: "assume-unchanged" });
    } else if (tag === "S") {
      const full = Buffer.concat([Buffer.from(`${top}/`), raw]);
      let present = true;
      try {
        lstatSync(full);
      } catch (error) {
        present = error?.code !== "ENOENT" && error?.code !== "ENOTDIR";
      }
      if (present)
        flagged.set(raw.toString("hex"), { raw, flag: "skip-worktree" });
    }
  }
  const stagedRaws = splitZ(stagedOutput);
  const indexFlags = [...flagged.values()]
    .sort((a, b) => Buffer.compare(a.raw, b.raw))
    .map(({ raw, flag }) => {
      const item = entry(raw);
      return { path: item.label, path_hex: item.hex, flag };
    });
  const tracked = sortedEntries([...trackedRaws, ...stagedRaws]);
  const untrackedNames = sortedEntries(untrackedRaws);
  const ignoredNames = sortedEntries(ignoredRaws);
  const protectedByPath = new Map();
  const markProtected = (items, where) => {
    for (const item of items) {
      if (!isProtected(item.match)) continue;
      const key = item.raw.toString("hex");
      const record = protectedByPath.get(key) ?? { item, where: [] };
      record.where.push(where);
      protectedByPath.set(key, record);
    }
  };
  markProtected(tracked, "tracked");
  markProtected(untrackedNames, "untracked");
  markProtected(ignoredNames, "ignored");
  const protectedPaths = [...protectedByPath.values()].map(
    ({ item, where }) => ({
      path: item.label,
      path_hex: item.hex,
      where,
      status: "unhashed/protected",
    }),
  );
  const submodules = [...gitlinks.values()]
    .sort((a, b) => Buffer.compare(a.raw, b.raw))
    .map(({ raw, oid }) => {
      const item = entry(raw);
      return {
        path: item.label,
        path_hex: item.hex,
        index_oid: oid,
        status: "unhashed/submodule",
      };
    });
  // Never hashed, diffed, or returned: protected tracked paths and submodules.
  const excluded = sortedEntries([
    ...tracked
      .filter((item) => protectedByPath.has(item.raw.toString("hex")))
      .map((item) => item.raw),
    ...[...gitlinks.values()].map((link) => link.raw),
  ]);
  const hashable = (items) =>
    items.filter((item) => !protectedByPath.has(item.raw.toString("hex")));
  const checked = [
    ...hashable(tracked).filter(
      (item) => !gitlinks.has(item.raw.toString("hex")),
    ),
    ...hashable(untrackedNames),
    ...hashable(ignoredNames),
  ];
  await assertNoExecutableFilters(top, checked, signal, refusedConfig);
  const describeAll = async (items) => {
    const described = [];
    for (const item of items) {
      described.push(await describeUntracked(top, item, signal));
    }
    return described;
  };
  const [stagedDigest, unstagedDigest, unstagedNames, untracked, ignored] =
    await settled(
      diffDigest(top, true, excluded, signal),
      diffDigest(top, false, excluded, signal),
      diffNames(top, false, excluded, signal),
      describeAll(hashable(untrackedNames)),
      describeAll(hashable(ignoredNames)),
    );
  // The staged names from discovery, minus what git's literal exclude pathspecs
  // would drop (the path itself or anything beneath it).
  const underExcluded = (raw) =>
    excluded.some(
      ({ raw: skip }) =>
        raw.length >= skip.length &&
        raw.subarray(0, skip.length).equals(skip) &&
        (raw.length === skip.length || raw[skip.length] === 0x2f),
    );
  const changed = sortedEntries([
    ...stagedRaws.filter((raw) => !underExcluded(raw)),
    ...unstagedNames,
  ]);
  const unhashed = [...untracked, ...ignored].filter(
    (item) => item.sha256 === null,
  );
  const nonUtf8 = /** @type {string[]} */ ([
    ...new Set(
      [...changed, ...tracked, ...untrackedNames, ...ignoredNames]
        .map((item) => item.hex)
        .filter((hex) => hex !== null),
    ),
  ]).sort();
  const body = {
    schema: SNAPSHOT_SCHEMA,
    scope: "repo",
    head,
    staged_diff_sha256: stagedDigest,
    unstaged_diff_sha256: unstagedDigest,
    changed_paths: changed.map((item) => item.label),
    untracked,
    ignored,
    protected: protectedPaths,
    submodules,
    nonutf8_paths_hex: nonUtf8,
    index_flags: indexFlags,
    // True when the caller named ignored paths; only those are covered.
    ignored_included: includeIgnored.length > 0,
    complete:
      protectedPaths.length === 0 &&
      submodules.length === 0 &&
      unhashed.length === 0 &&
      indexFlags.length === 0,
  };
  const fingerprint = createHash("sha256")
    .update(canonicalJson(body))
    .digest("hex");
  return { ...body, fingerprint };
}

async function main(argv) {
  const includeIgnored = [];
  let fingerprintOnly = false;
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index];
    if (arg === "--include-ignored") {
      const value = argv[++index];
      if (value === undefined)
        throw new Error("--include-ignored needs a path");
      includeIgnored.push(value);
    } else if (arg === "--fingerprint") fingerprintOnly = true;
    else throw new Error(`unknown argument: ${arg}`);
  }
  const snapshot = await computeSnapshot(
    process.cwd(),
    undefined,
    includeIgnored,
  );
  process.stdout.write(
    fingerprintOnly
      ? `${snapshot.fingerprint}\n`
      : `${JSON.stringify(snapshot, null, 2)}\n`,
  );
  return snapshot.complete ? 0 : 3;
}

// Resolve symlinked launchers so a link to this file still runs main().
function isEntryPoint() {
  if (!process.argv[1]) return false;
  try {
    return (
      import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
    );
  } catch {
    return false;
  }
}

if (isEntryPoint()) {
  main(process.argv.slice(2)).then(
    (code) => {
      process.exitCode = code;
    },
    (error) => {
      process.stderr.write(
        `${error instanceof Error ? error.message : String(error)}\n`,
      );
      process.exitCode = 2;
    },
  );
}
