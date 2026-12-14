// b-agentic guard for OpenCode. Plain ECMAScript with node: imports only, so the cases in
// tests/opencode/guard-cases.mjs run without OpenCode.
//
// The guard also holds the calls that must reach the user; whatever it leaves as an ask (or an allow
// from a project rule) goes to plugin-auto-mode.mjs.
//
// Every decision reuses the Claude Code hook modules (likely-secret paths, .b-agentic writes,
// shell-inspection classification, run and spec context, the Alexandria argument check), so the
// runtimes judge the same way. The guards fail closed: a missing hook module, input that cannot be
// read, or a permission hook that cannot be attached refuses the call. The verify reminder and the
// context injection are advisory and fail open, as they do on Claude Code.
//
// The rendered `permissions` and `policies` stay the floor: OpenCode drops a plugin that fails to
// load, and a project configuration can remove this one.
import { spawnSync } from "node:child_process";
import {
  accessSync,
  constants,
  lstatSync,
  readlinkSync,
  realpathSync,
  statSync,
} from "node:fs";
import { homedir } from "node:os";
import {
  delimiter,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve,
} from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createAutoMode } from "./plugin-auto-mode.mjs";

// Copied to the OpenCode configuration folder by the installer, from claude/hooks.
export const HOOK_FILES = {
  pathGuard: "b-path-guard.mjs",
  verifyGate: "b-verify-gate.mjs",
  specContext: "b-spec-context.mjs",
  runContext: "b-run-context.mjs",
  shellContext: "b-shell-context.mjs",
  alexandria: "b-alexandria-guard.mjs",
};
export const CODEGRAPH_HOOK_FILE = "b-codegraph-session.mjs";
// plugins/b-agentic/ sits beside b-agentic/ in the OpenCode configuration folder.
const INSTALLED_HOOKS = "../../b-agentic/hooks/";
// The rendered managed ask list, and the user's judges, beside the hooks.
const INSTALLED_RULES = "../../b-agentic/auto-mode-rules.json";
const INSTALLED_JUDGES = "../../b-agentic/auto-mode.json";
const INSTALLED_CONFIG = "../..";
const installed = (path) => fileURLToPath(new URL(path, import.meta.url));
// A project's own OpenCode configuration and git's: writing them can switch the guards off.
const CONFIG_WRITE =
  /(^|[\\/])(\.git|\.opencode)([\\/]|$)|(^|[\\/])opencode\.jsonc?$/i;

export const ALEXANDRIA_TOOL = "firecrawl_firecrawl_scrape";
// Checked as `edit`, which the main session and b-worker are allowed.
export const WORKTREE_TOOL = "opencode_worktree_remove";
const FILE_TOOLS = new Set(["read", "write", "edit", "patch", "grep", "glob"]);
const WRITERS = new Set(["write", "edit", "patch"]);
// Behind OpenCode's `machines` flag. `cd` moves the folder relative paths resolve against, which a
// plugin cannot read back; copy and move carry a file to or from another computer.
const UNCHECKABLE_TOOLS = new Set(["cd", "machine_copy", "machine_move"]);
// Also behind that flag: `gpu:/work/file`, `local:~/file` or `win:C:\file` names a computer. These are
// the starts OpenCode's parser accepts after the name; `file:///` is a URL.
const MACHINE_PATH = /^[^/\\:]{2,}:(?:\/(?!\/)|~|\\|[A-Za-z]:[\\/])/;
// The permission actions that open files, denied when the tool guard is not attached.
const FILE_ACTIONS = new Set(["read", "edit", "grep", "glob"]);
const PATH_KEYS = ["path", "filePath", "file_path"];
const ABORTED = ["session.execution.failed", "session.execution.interrupted"];

const toBase = (hooksDir) => {
  const href =
    typeof hooksDir === "string" && !hooksDir.startsWith("file:")
      ? pathToFileURL(hooksDir).href
      : String(hooksDir);
  return href.endsWith("/") ? href : `${href}/`;
};

const HELPERS = ["b-run", "b-state", "b-snapshot"];
// A wrapper the shell would skip leaves the bare name to a later PATH entry.
const runnable = (file) => {
  try {
    accessSync(file, constants.X_OK);
    return statSync(file).isFile();
  } catch {
    return false;
  }
};

export async function loadHooks(hooksDir) {
  const base = toBase(hooksDir);
  const hooks = {};
  for (const [name, file] of Object.entries(HOOK_FILES)) {
    hooks[name] = await import(new URL(file, base).href);
  }
  return hooks;
}

export async function loadCodegraphSession(hooksDir) {
  try {
    const mod = await import(
      new URL(CODEGRAPH_HOOK_FILE, toBase(hooksDir)).href
    );
    return typeof mod?.scheduleCodegraph === "function"
      ? mod.scheduleCodegraph
      : null;
  } catch {
    return null;
  }
}

const message = (error) =>
  error instanceof Error ? error.message : String(error);

// The files a patch touches, or null when the text is not one this parser can read in full. A line
// that looks like a header but is not spelled exactly as one refuses the whole patch: OpenCode may
// read it more leniently than this.
export function patchPaths(text) {
  if (typeof text !== "string") return null;
  const lines = text.split(/\r\n|\r|\n/);
  while (lines.length > 0 && lines.at(-1).trim() === "") lines.pop();
  if (lines[0] !== "*** Begin Patch" || lines.at(-1) !== "*** End Patch") {
    return null;
  }
  const paths = [];
  for (const line of lines.slice(1, -1)) {
    if (
      !/^\s*\*\*\*\s*(begin|end|add|delete|update|move|environment)\b/i.test(
        line,
      )
    ) {
      continue;
    }
    if (line === "*** End of File") continue;
    const header =
      /^\*\*\* (?:Add File|Delete File|Update File|Move to): (.+)$/;
    const path = header.exec(line)?.[1];
    if (path === undefined || path.trim() === "") return null;
    paths.push(path);
    if (path.trim() !== path) paths.push(path.trim());
  }
  return paths.length > 0 ? paths : null;
}

function expand(value) {
  if (value === "~") return homedir();
  if (value.startsWith("~/")) return join(homedir(), value.slice(2));
  return value.startsWith("file://") ? fileURLToPath(value) : value;
}

// Where a tool that collapses `..` before opening lands: path.resolve first, then the operating
// system walks the components and expands each link where it stands. A missing part stays as written.
function collapsedThenWalked(text, cwd) {
  const queue = resolve(cwd, text).split("/").filter(Boolean);
  let current = "/";
  let hops = 0;
  while (queue.length > 0) {
    const part = queue.shift();
    if (part === ".") continue;
    if (part === "..") {
      current = dirname(current);
      continue;
    }
    const next = join(current, part);
    let info;
    try {
      info = lstatSync(next);
    } catch {
      current = next;
      continue;
    }
    if (!info.isSymbolicLink()) {
      current = next;
      continue;
    }
    hops += 1;
    if (hops > 40) return next;
    const target = readlinkSync(next);
    if (isAbsolute(target)) current = "/";
    queue.unshift(...target.split("/").filter(Boolean));
  }
  return current;
}

// The files an OpenCode grep visits in `dir`: ripgrep's ignore rules and hidden files, and the
// include glob, which makes ripgrep visit an ignored file too. Listed with NUL separators so a name
// holding a newline stays whole. Throws when ripgrep cannot list the tree.
export function listSearchFiles({ dir, glob, command = "rg", hidden = true }) {
  const args = ["--no-config", "--files", "--null"];
  if (hidden) args.push("--hidden");
  if (typeof glob === "string" && glob !== "") {
    args.push("--glob", glob.replace(/^(!?)(?:\.\/)+/, "$1"));
  }
  args.push(".");
  const run = spawnSync(command, args, {
    cwd: dir,
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
  });
  // Exit 1 means no file matched.
  if (run.error || (run.status !== 0 && run.status !== 1)) {
    throw new Error(
      `ripgrep could not list the search tree (${run.error?.message ?? String(run.stderr).trim()})`,
    );
  }
  return run.stdout.split("\0").filter(Boolean);
}

// `session(id)` resolves { parentID, directory, unknown }; `synthetic(id, text)` sends the reminder.
// `loader` and `listFiles` are injectable so the cases can break them.
/** @param {Record<string, any>} options */
export async function createGuard({
  hooksDir,
  session,
  synthetic,
  loader = loadHooks,
  listFiles = listSearchFiles,
  rgCommand = "rg",
  codegraphLauncher = undefined,
  generate = undefined,
  history = undefined,
  location = undefined,
  rulesFile = installed(INSTALLED_RULES),
  judgesFile = installed(INSTALLED_JUDGES),
  configDir = installed(INSTALLED_CONFIG),
  home = undefined,
  env = undefined,
}) {
  let hooks = null;
  let loadError = "";
  try {
    hooks = await loader(hooksDir);
  } catch (error) {
    loadError = message(error);
  }
  const scheduleCodegraph =
    typeof codegraphLauncher === "function"
      ? codegraphLauncher
      : await loadCodegraphSession(hooksDir);

  const auto = createAutoMode({
    pathGuard: hooks?.pathGuard,
    generate,
    history,
    listFiles: (options) => listFiles({ ...options, command: rgCommand }),
    rulesFile,
    judgesFile,
    configDir,
    location,
    home,
    env,
    helpersReady: () =>
      helpersOnPath &&
      HELPERS.every((name) =>
        runnable(join(configDir, "b-agentic", "bin", name)),
      ),
  });
  // False until the shell hook that puts the helper folder first on PATH is attached.
  let helpersOnPath = false;

  // False until the permission hook is attached: a call that must ask is refused without it.
  let canAsk = false;
  let unguarded = false;
  // Calls that must reach the user, by call id. A Code Mode call is checked under the id of the
  // `execute` around it, so the match is by session and action, never by call id.
  const mustAsk = new Map();
  // Verify gate state per root session: { dirty, reminded }.
  const gate = new Map();
  const compacted = new Set();
  const indexed = new Set();
  let shellLine = "";

  const advisory = async (fn) => {
    try {
      return await fn();
    } catch {
      return undefined;
    }
  };

  // Every spelling under which a tool could open `path`: as written, with ~ and file URLs expanded,
  // and with links and `..` resolved both ways, relative to the working folder when inside it.
  const spellings = (path, cwd) => {
    const text = expand(path);
    const found = new Set([path, text]);
    if (typeof cwd !== "string" || !isAbsolute(cwd)) return [...found];
    let base = cwd;
    try {
      base = realpathSync(cwd);
    } catch {
      // A missing folder keeps the lexical form.
    }
    for (const real of [
      collapsedThenWalked(text, cwd),
      hooks.pathGuard.canonicalPath(text, cwd),
    ]) {
      const inside = relative(base, real);
      found.add(
        inside !== "" && !inside.startsWith("..") && !isAbsolute(inside)
          ? inside
          : real,
      );
    }
    return [...found];
  };

  // Why these paths may not be touched, or "".
  const pathRefusal = (tool, paths, cwd) => {
    const remote = paths.find((path) => MACHINE_PATH.test(path.trim()));
    if (remote !== undefined) {
      return `b-agentic path guard: ${tool} refused on ${remote}: a path that names a machine cannot be checked. Use a plain path on this computer.`;
    }
    const variants = paths.flatMap((path) => spellings(path, cwd));
    if (WRITERS.has(tool)) {
      const owned = variants.flatMap((path) =>
        hooks.pathGuard.agenticWrites({ path }, "Write", cwd),
      );
      if (owned.length > 0) {
        return `b-agentic path guard: ${tool} refused on ${[...new Set(owned)].join(", ")}. Run artifacts under .b-agentic are written only by b-run write <kind> and b-state; read them with read.`;
      }
    }
    const secret = variants.flatMap((path) =>
      hooks.pathGuard.blockedPaths({ path }, "Read"),
    );
    return secret.length > 0 ? secretRefusal(tool, secret) : "";
  };

  const writesConfig = (paths, cwd) =>
    paths
      .flatMap((path) => spellings(path, cwd))
      .some((path) => {
        const real = hooks.pathGuard.canonicalPath(path, cwd);
        const global = relative(
          hooks.pathGuard.canonicalPath(configDir, cwd),
          real,
        );
        return (
          CONFIG_WRITE.test(path) ||
          CONFIG_WRITE.test(real) ||
          (!global.startsWith("..") && !isAbsolute(global))
        );
      });

  const writtenPaths = (tool, input) =>
    tool === "patch"
      ? (patchPaths(input?.patchText) ?? [])
      : PATH_KEYS.map((key) => input?.[key]).filter(
          (value) => typeof value === "string" && value !== "",
        );

  const secretRefusal = (tool, names) =>
    `b-agentic path guard: ${tool} refused on likely-secret path ${[...new Set(names)].join(", ")}. Likely-secret files (.env, *.pem, credentials.*, secrets.*) need explicit user permission to read or change; ask the user first.`;

  // A directory search prints matching lines with their file names, so a likely-secret file in the
  // searched tree would leak through `grep` even though `read` refuses it. A narrower `path` or an
  // `include` that leaves it out passes.
  const searchRefusal = (input, cwd) => {
    const asked =
      typeof input.path === "string" && input.path !== "" ? input.path : ".";
    const dir = collapsedThenWalked(expand(asked), cwd);
    let isDirectory = false;
    try {
      isDirectory = statSync(dir).isDirectory();
    } catch {
      // A missing path is OpenCode's error to report.
    }
    if (!isDirectory) return "";
    const secret = listFiles({ dir, glob: input.include, command: rgCommand })
      .filter(
        (file) =>
          hooks.pathGuard.blockedPaths({ path: file }, "Read").length > 0,
      )
      .slice(0, 3);
    return secret.length === 0
      ? ""
      : `b-agentic path guard: grep would search likely-secret file ${secret.map((file) => JSON.stringify(file)).join(", ")} under ${dir}. Narrow the path, or add an include glob that leaves it out; likely-secret files need explicit user permission.`;
  };

  const fileRefusal = (tool, input, cwd) => {
    if (input === null || typeof input !== "object") {
      return `b-agentic guard: the ${tool} input cannot be read; the call is refused.`;
    }
    if (tool === "patch") {
      const paths = patchPaths(input.patchText);
      return paths === null
        ? "b-agentic guard: the patch could not be parsed, so its files cannot be checked; the call is refused. Use plain *** Add File, *** Update File, *** Delete File, and *** Move to headers."
        : pathRefusal(tool, paths, cwd);
    }
    const paths = PATH_KEYS.map((key) => input[key]).filter(
      (value) => typeof value === "string" && value !== "",
    );
    const refusal = pathRefusal(tool, paths, cwd);
    if (refusal) return refusal;
    if (tool === "grep") {
      const globbed = hooks.pathGuard.blockedPaths(
        { glob: input.include },
        "Grep",
      );
      return globbed.length > 0
        ? secretRefusal(tool, globbed)
        : searchRefusal(input, cwd);
    }
    if (tool === "glob") {
      const globbed = hooks.pathGuard.blockedPaths(
        { pattern: input.pattern },
        "Glob",
      );
      if (globbed.length > 0) return secretRefusal(tool, globbed);
    }
    return "";
  };

  const rootOf = async (sessionID) => {
    let current = sessionID;
    for (let hops = 0; hops < 10; hops += 1) {
      const info = await session(current);
      if (!info.parentID) return current;
      current = info.parentID;
    }
    return current;
  };

  const gateOf = (sessionID) => {
    let state = gate.get(sessionID);
    if (!state) {
      state = { dirty: false, reminded: false };
      gate.set(sessionID, state);
    }
    return state;
  };

  const forget = (sessionID) => {
    auto.forget(sessionID);
    for (const [id, mark] of mustAsk) {
      if (mark.sessionID === sessionID) mustAsk.delete(id);
    }
  };

  // Run and spec context are for the session the user talks to: a subagent gets the shell line only.
  const contextTexts = async (sessionID, withSpec) => {
    const info = await session(sessionID);
    const texts = [];
    if (hooks !== null && !info.parentID && !info.unknown) {
      const cwd = info.directory;
      await advisory(() => {
        texts.push(
          hooks.runContext.buildContext(hooks.runContext.activeRun(cwd)),
        );
      });
      if (withSpec) {
        await advisory(() => {
          texts.push(
            hooks.specContext.buildContext(
              hooks.specContext.approvedSpecs(cwd),
            ),
          );
        });
      }
    }
    texts.push(shellLine);
    await advisory(() => {
      texts.push(
        canAsk && !unguarded
          ? auto.contextLine(info.directory)
          : "b-agentic auto mode: paused (its hooks are not attached); asks go to the user.",
      );
    });
    return { info, texts: texts.filter(Boolean) };
  };

  const index = async (info) => {
    if (!info.parentID && !info.unknown) {
      await advisory(() => scheduleCodegraph?.(info.directory));
    }
  };

  return {
    get loadError() {
      return loadError;
    },

    setCanAsk(value) {
      canAsk = value === true;
    },

    // The tool hook could not be attached, so no file call is checked before it runs.
    setUnguarded() {
      unguarded = true;
    },

    // Throwing is how a plugin blocks a call: OpenCode gives the message to the model.
    async before(event) {
      const { tool, input, id, sessionID } = event;
      const worktree = tool === WORKTREE_TOOL;
      const alexandria = tool === ALEXANDRIA_TOOL;
      if (UNCHECKABLE_TOOLS.has(tool)) {
        throw new Error(
          `b-agentic guard: ${tool} is refused: the guard cannot check the files it reaches.`,
        );
      }
      if (!worktree && !alexandria && !FILE_TOOLS.has(tool)) {
        auto.record(event);
        return;
      }
      let refusal = "";
      try {
        if (hooks === null) {
          refusal = `b-agentic guard unavailable (${loadError}); ${tool} is blocked until it is repaired. Reinstall b-agentic.`;
        } else if (worktree || alexandria) {
          const asks =
            worktree ||
            hooks.alexandria.needsAsk({
              tool_name: hooks.alexandria.GUARDED_TOOL,
              tool_input: input,
            });
          if (asks && !canAsk) {
            refusal = `b-agentic guard: ${tool} needs the user's approval, which this session cannot ask for; the call is refused.`;
          } else if (asks) {
            mustAsk.set(id, {
              sessionID,
              action: worktree ? "edit" : ALEXANDRIA_TOOL,
              reason: worktree
                ? "b-agentic guard: this removes a git worktree and any uncommitted work in it."
                : "b-agentic guard: an alexandria argument runs billed provider lookups.",
            });
          }
        } else {
          const { directory } = await session(sessionID);
          refusal = fileRefusal(tool, input, directory);
          if (
            !refusal &&
            WRITERS.has(tool) &&
            writesConfig(writtenPaths(tool, input), directory)
          ) {
            if (!canAsk) {
              refusal = `b-agentic guard: ${tool} on an OpenCode or git configuration needs the user's approval, which this session cannot ask for; the call is refused.`;
            } else {
              mustAsk.set(id, {
                sessionID,
                action: "edit",
                reason:
                  "b-agentic guard: this changes OpenCode or git configuration, which can switch safety checks off.",
              });
            }
          }
        }
      } catch (error) {
        refusal = `b-agentic guard error (${message(error)}); ${tool} is blocked.`;
      }
      if (refusal) throw new Error(refusal);
    },

    // Raises an allow to an ask for a marked call, and checks the resolved targets of a read or an
    // edit again, in case another plugin rewrote the input after `before`.
    async evaluate(event) {
      if (event.effect === "deny") return;
      try {
        const { sessionID, action } = event;
        if (
          unguarded &&
          (FILE_ACTIONS.has(action) || action === ALEXANDRIA_TOOL)
        ) {
          event.effect = "deny";
          event.message =
            "b-agentic guard: the tool guard is not attached, so this call is refused.";
          return;
        }
        if (action === "edit" || action === "read") {
          if (hooks === null) return;
          const { directory } = await session(sessionID);
          const targets = (event.resources ?? []).filter(
            (resource) => typeof resource === "string" && resource !== "*",
          );
          const refusal = pathRefusal(
            action === "edit" ? "edit" : "read",
            targets,
            directory,
          );
          if (refusal) {
            event.effect = "deny";
            event.message = refusal;
            return;
          }
        }
        for (const mark of mustAsk.values()) {
          if (mark.sessionID === sessionID && mark.action === action) {
            event.effect = "ask";
            event.message = mark.reason;
            return;
          }
        }
        const info = await session(sessionID);
        await auto.decide(event, {
          directory: info.directory,
          root: await rootOf(sessionID),
          // A failed lookup must not turn a child into the main session.
          main: !info.parentID && !info.unknown,
        });
      } catch (error) {
        event.effect = "deny";
        event.message = `b-agentic guard error (${message(error)}); refused.`;
      }
    },

    // A completed edit of a non-prose file arms the gate of the root session; a root shell command
    // that is not plain inspection counts as a check and disarms it.
    async after(event) {
      mustAsk.delete(event.id);
      auto.done(event.id);
      await advisory(async () => {
        if (hooks === null || event.status !== "completed") return;
        const { tool, input, sessionID } = event;
        if (tool !== "shell" && !WRITERS.has(tool)) return;
        const root = await rootOf(sessionID);
        if (tool === "shell") {
          if (
            root === sessionID &&
            !hooks.verifyGate.isInspection(input?.command)
          ) {
            gateOf(root).dirty = false;
          }
          return;
        }
        const paths =
          tool === "patch"
            ? (patchPaths(input?.patchText) ?? [])
            : PATH_KEYS.map((key) => input?.[key]).filter(Boolean);
        if (paths.some((path) => !hooks.verifyGate.PROSE_PATH.test(path))) {
          gateOf(root).dirty = true;
        }
      });
    },

    // One reminder per turn. The idle that ends the reminder's own turn clears the state, so an edit
    // made while answering it does not ask again.
    async idle(event) {
      await advisory(async () => {
        const { sessionID, background } = event;
        const info = await session(sessionID);
        if (info.parentID) return;
        if (Array.isArray(background) && background.length > 0) return;
        forget(sessionID);
        const state = gate.get(sessionID);
        if (hooks === null || !state) return;
        const mode = hooks.verifyGate.gateMode();
        const due = state.dirty && !state.reminded && mode === "enforce";
        state.dirty = false;
        state.reminded = due;
        if (due) await synthetic(sessionID, hooks.verifyGate.REMINDER);
      });
    },

    // An aborted or failed run is not reminded.
    interrupted(sessionID) {
      forget(sessionID);
      gate.delete(sessionID);
    },

    // OpenCode rebuilds the system prompt for every request, so the lines are pushed every time.
    async context(event) {
      await advisory(async () => {
        const { sessionID } = event;
        const { info, texts } = await contextTexts(
          sessionID,
          compacted.has(sessionID),
        );
        for (const text of texts) event.system.push({ type: "text", text });
        if (!indexed.has(sessionID)) {
          indexed.add(sessionID);
          await index(info);
        }
      });
    },

    async compaction(event) {
      await advisory(async () => {
        const { sessionID } = event;
        compacted.add(sessionID);
        const { info, texts } = await contextTexts(sessionID, true);
        for (const text of texts) event.system.push({ type: "text", text });
        await index(info);
      });
    },

    setHelpersOnPath(value) {
      helpersOnPath = value;
    },

    shellCreated(event) {
      // The installed helpers win over another runtime's folder that the server inherited on PATH.
      if (event?.env && typeof event.env === "object") {
        const bin = join(configDir, "b-agentic", "bin");
        const rest = String(event.env.PATH || process.env.PATH || "")
          .split(delimiter)
          .filter((entry) => entry !== "" && resolve(entry) !== resolve(bin));
        event.env.PATH = [bin, ...rest].join(delimiter);
      }
      if (hooks?.shellContext.isSafeDisplay(event?.shell)) {
        shellLine = `b-agentic shell context: OpenCode shell tool shell: ${event.shell}.`;
      }
    },
  };
}

// Attaches the guard to an OpenCode plugin context. A setup that throws would leave the session with
// no guard at all, so every registration is tried on its own.
/**
 * @param {any} ctx
 * @param {{ hooksDir?: string, rgCommand?: string, rulesFile?: string, judgesFile?: string }} [options]
 */
export async function register(
  ctx,
  {
    hooksDir = new URL(INSTALLED_HOOKS, import.meta.url).href,
    rgCommand,
    rulesFile,
    judgesFile,
  } = {},
) {
  const parents = new Map();
  const session = async (sessionID) => {
    try {
      const info = await ctx.session.get({ sessionID });
      parents.set(sessionID, info?.parentID);
      return {
        parentID: info?.parentID,
        directory: info?.location?.directory ?? ctx.location?.directory,
      };
    } catch {
      return {
        parentID: parents.get(sessionID),
        directory: ctx.location?.directory,
        unknown: !parents.has(sessionID),
      };
    }
  };
  const guard = await createGuard({
    hooksDir,
    session,
    rgCommand,
    rulesFile,
    judgesFile,
    generate: ctx.experimental?.generate,
    history: (sessionID) => ctx.session.context({ sessionID }),
    location: ctx.location?.directory,
    synthetic: (sessionID, text) =>
      ctx.session.synthetic({
        sessionID,
        text,
        description: "b-agentic verify gate",
        delivery: "steer",
      }),
  });

  const attach = async (fn) => {
    try {
      await fn();
      return true;
    } catch {
      return false;
    }
  };
  const guarded = await attach(() =>
    ctx.tool.hook("execute.before", (event) => guard.before(event)),
  );
  if (!guarded) guard.setUnguarded();
  guard.setCanAsk(
    await attach(() =>
      ctx.permission.hook("evaluate", (event) => guard.evaluate(event)),
    ),
  );
  await attach(() =>
    ctx.tool.hook("execute.after", (event) => guard.after(event)),
  );
  await attach(() =>
    ctx.session.hook("context", (event) => guard.context(event)),
  );
  await attach(() =>
    ctx.session.hook("compaction", (event) => guard.compaction(event)),
  );
  await attach(() =>
    ctx.session.hook("experimental.idle", (event) => guard.idle(event)),
  );
  guard.setHelpersOnPath(
    await attach(() =>
      ctx.shell.hook("create.before", (event) => guard.shellCreated(event)),
    ),
  );
  await attach(async () => {
    const events = await ctx.event.subscribe({ types: ABORTED });
    void (async () => {
      try {
        for await (const event of events) {
          // Checked again here: an unfiltered stream would forget every edit.
          if (ABORTED.includes(event?.type)) {
            guard.interrupted(event.data?.sessionID);
          }
        }
      } catch {
        // The reminder is advisory: a lost event stream only risks a stale one.
      }
    })();
  });
  return guard;
}
