#!/usr/bin/env bun
// b-agentic run state: the file-backed progress record for a `b-flow` run
// (ADR-009). Only the main session runs it. It keeps `.b-agentic/runs/<id>/state.json`
// valid and refuses steps whose evidence is missing or stale. It fails closed:
// an invalid state, a symlinked folder, a spec changed after approval, a
// fingerprint mismatch, or a missing consent is refused and the state is left
// unchanged.
//
// The state records progress only. `spec.md` (with its recorded sha256) is the
// approval and git is the truth about the tree. State holds no file contents,
// diffs, or command output: only phases, counters, verdict words, fingerprints,
// SHAs, approved check commands, and exit codes. It is untrusted input to every
// other reader and never authorizes push, PR, or any external mutation.
//
// The state is enough to continue a run without any memory of it (ADR-009):
// `history` records every write, and `check` prints `next`, the steps the
// current phase still owes.
//
// Usage and the command list live in USAGE below; `help`, `--help` and `-h` print it.
//
// This file is the entry: argument parsing, `run` and the dispatch. The rest lives
// in flat modules beside it, imported one way and never in a cycle: b-state-core
// (constants, errors), -git, -store (state files, locks), -gates (evidence checks),
// -next, then -record and -commands (the commands).
import { realpathSync, rmSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import {
  cmdAdvance,
  cmdApprove,
  cmdCheck,
  cmdInit,
  cmdUnblock,
  applyTimeStop,
} from "./b-state-commands.mjs";
import { invalid, Refused, SHOW_HISTORY } from "./b-state-core.mjs";
import { repoRoot } from "./b-state-git.mjs";
import { cmdRecord } from "./b-state-record.mjs";
import {
  acquireMutex,
  defaultOwner,
  loadState,
  requireLock,
  resolveRun,
  takeLock,
} from "./b-state-store.mjs";

export {
  STATE_SCHEMA,
  PHASES,
  REVIEW_VERDICTS,
  QA_VERDICTS,
  AC_STATUSES,
  MAX_ROUNDS,
  SIZES,
} from "./b-state-core.mjs";
export { worktreeTree } from "./b-state-git.mjs";
export { captureCommitPlan, captureStep } from "./b-state-gates.mjs";

const USAGE = [
  "Usage: b-state <command> [args] [--run ID] [--owner NAME]",
  "  init <slug> [--replace]             create a run in phase clarify and lock it; refused",
  "                                      while another run is unfinished unless the user",
  "                                      chose to leave that one (--replace)",
  "  show [--history]                    print the state (the latest history entries,",
  "                                      or all of them with --history)",
  "  approve --commit yes|no --branch-target current|new:<type>/<kebab>",
  "          [--size quick|full] [--program-from RUN]",
  "                                      hash spec.md, check the flags against the",
  "                                      spec's consent block and size, require a",
  "                                      clean tree unless commit is no, record",
  "                                      consent and AC-n, phase approved; a quick",
  "                                      run must be within the quick limits;",
  "                                      --program-from approves a later run of a",
  "                                      b-flow program from its finished previous run",
  "  advance <phase> [--reason R --needs N]",
  "                                      move to a phase when its guard passes;",
  "                                      `advance review` also needs --trigger T; on a",
  "                                      quick run T is CLASS[,CLASS][: note] and",
  "                                      security, data, policy or installer blocks it",
  "                                      (quick: user-request, config, subsystem, risk,",
  "                                      contract); `advance done` from qa ends a run",
  "                                      that has no commit consent",
  "                                      `advance review --stopped-check C --from F`:",
  "                                      C is the only plan check without a result and",
  "                                      was stopped; only NEEDS FIXES can follow",
  "  unblock <phase> --reason R         leave `blocked` for clarify|implement|fix|verify",
  "  unblock continue --reason R         return a time-stopped run to its phase, keeping",
  "                                      its evidence and counters; 90 counted minutes",
  "                                      after approval (not clarify or blocked time),",
  "                                      check, advance or record stops the run",
  "  record check --cmd C --exit N [--from FINGERPRINT] [--include-ignored P]...",
  "                                      --from is the candidate the check started on;",
  "                                      a check in parallel_checks needs --from",
  "  record review (--verdict V --gate reviewer --gate-reason R [--trigger T]",
  "                 | --low-risk REASON)",
  "                                      reviewer is the only gate, and a verdict needs",
  "                                      the reason it ran",
  "  record qa --verdict V",
  "  record ac AC-n pass|fail|gap|waived",
  "  record red AC-n --cmd C --exit N    the criterion's command failed (exit 1-123) before the",
  "                                      change (phase implement, on the tree of the last recorded",
  "                                      step); a criterion with red: required cannot pass without it",
  "  record commit SHA",
  "  record step S-n [--by worker|main]  a plan step is applied (phase implement); a step",
  "                                      waits for the steps it depends on, and is refused",
  "                                      when it changed a path outside the approved scope;",
  "                                      a step the plan lists in worker_steps needs --by",
  "  check [--takeover]                  verify the state against git, void stale evidence,",
  "                                      and print `next`: what the phase still owes",
  "  lock [--takeover] | unlock          take or release the run lock",
  "  help, --help, -h                    print this usage and exit 0 (reads and writes nothing)",
  "Exit: 0 done or help, 3 refused or not ok, 2 invalid input or state (a wrong command included).",
].join("\n");

const COMMANDS = [
  "init",
  "show",
  "approve",
  "advance",
  "unblock",
  "record",
  "check",
  "lock",
  "unlock",
];

const VALUE_FLAGS = new Set([
  "run",
  "owner",
  "commit",
  "branch-target",
  "reason",
  "needs",
  "cmd",
  "exit",
  "include-ignored",
  "from",
  "stopped-check",
  "by",
  "verdict",
  "gate",
  "gate-reason",
  "trigger",
  "low-risk",
  "size",
  "program-from",
]);

const BOOL_FLAGS = new Set(["takeover", "history", "replace"]);

export function parseArgs(argv) {
  const args = { _: [] };
  let problem = null;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--help" || arg === "-h") {
      // A value taken by an option stays a value; only a standalone flag asks for help.
      args.help = true;
      continue;
    }
    if (!arg.startsWith("--")) {
      args._.push(arg);
      continue;
    }
    const key = arg.slice(2);
    if (BOOL_FLAGS.has(key)) args[key] = true;
    else if (VALUE_FLAGS.has(key)) {
      const value = argv[++i];
      if (value === undefined) {
        problem ??= invalid(`--${key} needs a value`);
        break;
      }
      if (key === "include-ignored") (args[key] ??= []).push(value);
      else args[key] = value;
    } else problem ??= invalid(`unknown argument: --${key}`);
  }
  // A caller fixing a malformed command asks for help beside the mistake: help is answered, the mistake is not.
  if (problem && !(args.help || args._[0] === "help")) throw problem;
  return args;
}

// Read only when the repository is needed: a deleted current folder is a refusal, not a raw ENOENT before help.
function currentFolder() {
  try {
    return process.cwd();
  } catch {
    throw new Refused(
      "not inside a git worktree (cwd: unavailable); run it from inside the repository",
    );
  }
}

export async function run(argv, cwd, deps = {}) {
  const args = parseArgs(argv);
  // Help and the command name are settled right after the arguments parse, before the repository, the run, the mutex or the lock.
  if (args.help || args._[0] === "help") return USAGE;
  const command = args._[0];
  if (!command || !COMMANDS.includes(command))
    throw invalid(
      `${command ? `unknown command: ${command}` : "missing command"}; commands: ${COMMANDS.join(", ")}; --help prints usage`,
    );
  const root = await repoRoot(cwd ?? currentFolder());
  if (command === "init") return cmdInit(root, args);
  const { dir } = await resolveRun(root, args);
  if (command === "show") {
    const state = loadState(dir);
    // A long run's history would crowd out the rest of the state.
    if (args.history || state.history.length <= SHOW_HISTORY) return state;
    return {
      ...state,
      history: state.history.slice(-SHOW_HISTORY),
      history_shown: `latest ${SHOW_HISTORY} of ${state.history.length}; show --history prints all`,
    };
  }
  const release = acquireMutex(dir);
  try {
    const state = loadState(dir);
    if (command === "lock") {
      takeLock(dir, defaultOwner(args), Boolean(args.takeover));
      return { locked: true };
    }
    if (command === "unlock") {
      requireLock(dir, args);
      rmSync(join(dir, "lock"), { force: true });
      return { locked: false };
    }
    if (command === "check") {
      const result = await cmdCheck(root, dir, state, args);
      // Resume takes the lock only when the run is still the caller's to continue.
      // A time-stopped check wrote the run too, so its session holds the lock.
      if (
        result.ok !== false ||
        result.time_stop ||
        state.phase === "blocked"
      ) {
        takeLock(dir, defaultOwner(args), Boolean(args.takeover));
      }
      return result;
    }
    requireLock(dir, args);
    if (command === "approve") return await cmdApprove(root, dir, state, args);
    if (command === "advance") {
      const result = await cmdAdvance(root, dir, state, args);
      return await applyTimeStop(root, dir, command, result);
    }
    if (command === "unblock") return await cmdUnblock(root, dir, state, args);
    if (command === "record") {
      const result = await cmdRecord(root, dir, state, args, deps);
      return await applyTimeStop(root, dir, command, result);
    }
    throw invalid(`unknown command: ${command}`);
  } finally {
    release();
  }
}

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
  run(process.argv.slice(2)).then(
    (result) => {
      process.stdout.write(
        typeof result === "string"
          ? `${result}\n`
          : `${JSON.stringify(result, null, 2)}\n`,
      );
      process.exitCode = result?.ok === false ? 3 : 0;
    },
    (error) => {
      process.stderr.write(
        `${error instanceof Error ? error.message : String(error)}\n`,
      );
      process.exitCode = error instanceof Refused ? 3 : 2;
    },
  );
}
