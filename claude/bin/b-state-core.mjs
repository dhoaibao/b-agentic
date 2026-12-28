// Shared constants, error types and small helpers of the b-state CLI (ADR-009).
// No imports from the other b-state modules.
import { createHash } from "node:crypto";

export const STATE_SCHEMA = 1;

// The runtime whose wrapper ran init, recorded in state.json (see runtimeName). A run started
// before the field existed carries none, so it is optional and never filled in later.
// "opencode" stays so older runs remain readable after the runtime was removed (ADR-068), as REVIEW_GATES keeps "codex".
export const RUNTIMES = ["claude", "pi", "opencode"];

// The Claude Code helper folder. Printed commands name the helpers alone (ADR-045).
export const DEFAULT_HELPER_DIR = "~/.claude/b-agentic/bin";
const SAFE_HELPER_DIR = /^(?:~\/|\/)[A-Za-z0-9._~/-]*$/;

// A runtime that installs the wrappers elsewhere sets B_AGENTIC_HELPER_DIR. It only
// selects the runtime (see runtimeName), never printed text; a value that is not a ~/ or
// absolute path of safe characters is ignored.
export function helperDir(env = process.env) {
  const value = env.B_AGENTIC_HELPER_DIR;
  if (typeof value !== "string" || !SAFE_HELPER_DIR.test(value)) {
    return DEFAULT_HELPER_DIR;
  }
  return value.replace(/\/+$/, "") || DEFAULT_HELPER_DIR;
}

// Which runtime runs the helpers: none or the default folder is Claude Code, any other override is Pi.
// b_run_lib.py mirrors it as runtime_name().
export function runtimeName(env = process.env) {
  return helperDir(env) === DEFAULT_HELPER_DIR ? "claude" : "pi";
}

// Mirrored by on_pi() in b_run_lib.py.
export function onPi(env = process.env) {
  return runtimeName(env) === "pi";
}

// The session variable each runtime's lock owner comes from, named when it is missing.
const OWNER_VARS = {
  claude: "CLAUDE_CODE_SESSION_ID",
  pi: "PI_SESSION_ID",
};

export function ownerVar(env = process.env) {
  return OWNER_VARS[runtimeName(env)];
}

export const PHASES = [
  "clarify",
  "approved",
  "implement",
  "verify",
  "review",
  "fix",
  "qa",
  "commit",
  "done",
  "blocked",
];

// Allowed moves; `blocked` is reachable from every phase but `done`.
export const NEXT = {
  clarify: [],
  approved: ["implement"],
  implement: ["verify"],
  verify: ["review", "qa"],
  review: ["fix", "qa"],
  fix: ["verify"],
  qa: ["commit", "fix", "done"],
  commit: ["done"],
  done: [],
  blocked: [],
};

export const REVIEW_VERDICTS = [
  "READY FOR PR",
  "READY WITH FOLLOW-UPS",
  "NEEDS FIXES",
];

// The review gates a stored run may name. Only the read-only b-reviewer subagent
// is recorded now; codex stays so older runs remain readable (ADR-043).
export const REVIEW_GATES = ["codex", "reviewer"];

export const QA_VERDICTS = ["QA PASS", "QA FAIL", "QA BLOCKED"];

export const AC_STATUSES = ["pending", "pass", "fail", "gap", "waived"];

export const MAX_ROUNDS = 3;

// The run time budget (ADR-039): the first stop comes this many counted seconds after
// approval, and every later one this many after the user's decision.
export const BUDGET_WINDOW_S = 5400;

// Reserved: `unblock continue` leaves only a block with this reason, and `advance blocked`
// refuses it, so no other block can be passed off as a time stop.
export const BUDGET_REASON = "run time budget reached";

// The phases whose time counts. Clarify is the user's, and a blocked run is already
// stopped for them.
export const BUDGET_PHASES = [
  "approved",
  "implement",
  "verify",
  "review",
  "fix",
  "qa",
  "commit",
];

// Whole seconds between two timestamps, counted by the second boundaries between them:
// consecutive intervals add up exactly, however often the state is written.
export function secondsBetween(from, to) {
  const start = Math.floor(Date.parse(from) / 1000);
  const end = Math.floor(Date.parse(to) / 1000);
  return Number.isFinite(start) && Number.isFinite(end)
    ? Math.max(0, end - start)
    : 0;
}

export const countedSeconds = (budget) =>
  Object.values(budget.phase_s).reduce((sum, value) => sum + value, 0);

// Run folders past which init suggests `b_run.py prune` (it never deletes); b_run_lib.py HINT_RUNS holds the same value.
export const HINT_RUNS = 40;

export const RUN_ID = /^\d{8}-[a-z0-9][a-z0-9-]{0,40}$/;

export const SLUG = /^[a-z0-9][a-z0-9-]{0,40}$/;

export const SHA = /^[0-9a-f]{7,64}$/;

export const BRANCH_TARGET = /^(current|new:[a-z]+\/[a-z0-9][a-z0-9-]*)$/;

export const AC_ID = /^AC-\d+$/;

export const FINGERPRINT = /^[0-9a-f]{64}$/;

export const OWNER = /^[A-Za-z0-9._:-]{1,80}$/;

export const CONSENT_DRIFT = "recorded consent differs from the approved spec";

export const SIZE_DRIFT = "recorded run size differs from the approved spec";

export const MAX_CMD = 300;

export const MAX_TEXT = 300;

export const MAX_STATE_BYTES = 1 << 20;

// One entry per write, oldest dropped first; `history_dropped` counts those.
export const MAX_HISTORY = 200;

export const SHOW_HISTORY = 20;

export const HISTORY_OPS = [
  "init",
  "approve",
  "advance",
  "unblock",
  "check",
  "record check",
  "record review",
  "record qa",
  "record ac",
  "record commit",
  "record red",
  "record step",
];

// Exit codes a failing test run can have: 0 is a pass, and 124 and above are a timeout, a command
// that could not run, or a signal.
export const isRedExit = (exit) =>
  Number.isInteger(exit) && exit >= 1 && exit <= 123;

// The kept failing run of a criterion, or null: it counts only while its command is the criterion's.
export const redRecord = (state, criterion) => {
  const record = state.red[criterion.id];
  return record && record.cmd === criterion.command ? record : null;
};

// The only facts an entry may carry: the same kinds the rest of the state holds.
export const HISTORY_DETAIL = [
  "cmd",
  "exit",
  "verdict",
  "round",
  "trigger",
  "reason",
  "needs",
  "fingerprint",
  "ac",
  "status",
  "sha",
  "spec",
  "step",
  "tree",
  "paths",
  "outside",
  "by",
  "worktree",
  "gate",
  "gate_reason",
];

export const STEP_ID = /^S-[1-9]\d*$/;

export const TREE_ID = /^[0-9a-f]{40}([0-9a-f]{24})?$/;

// Changes already in the tree at run start, tracked by content digest.
export const MAX_DIRTY = 200;

export const MAX_DIRTY_BYTES = 64 << 20;

export const DIRTY_DIGEST = /^((x:)?[0-9a-f]{64}|link:[0-9a-f]{64}|absent)$/;

// A quick run is small enough that the request itself is the approval: it
// never commits. Anything larger is a full run.
export const SIZES = ["quick", "full"];

export const QUICK_LIMITS = { steps: 3, criteria: 3, scope_paths: 5 };

export const QUICK_EVIDENCE = ["automated", "inspection"];

// Matching control characters is the point: input checks refuse values that hold them.
// oxlint-disable-next-line no-control-regex
export const CONTROL = /[\u0000-\u001f\u007f]/;

export class Refused extends Error {}

export class Invalid extends Error {}

export const refuse = (message) => new Refused(message);

export const invalid = (message) => new Invalid(message);

export const sha256 = (value) =>
  createHash("sha256").update(value).digest("hex");

export const now = () => new Date().toISOString();

// A review trigger on a quick run is `CLASS[,CLASS][: note]` (ADR-072). The session picks the
// classes; the helper only enforces what follows from them.
export const FULL_RUN_CLASSES = ["security", "data", "policy", "installer"];
export const TRIGGER_CLASSES = [
  ...FULL_RUN_CLASSES,
  "user-request",
  "config",
  "subsystem",
  "risk",
  "contract",
];

const triggerClasses = (trigger) => {
  const classes = trigger
    .split(":")[0]
    .split(",")
    .map((name) => name.trim());
  return classes.every((name) => TRIGGER_CLASSES.includes(name))
    ? classes
    : null;
};

// Text with no known classes (an older run, an edited state) counts as high risk.
export const needsFullRun = (trigger) =>
  triggerClasses(trigger)?.some((name) => FULL_RUN_CLASSES.includes(name)) ??
  true;

export const outgrown = (state) =>
  state.size === "quick" &&
  state.review.trigger !== "" &&
  needsFullRun(state.review.trigger);

export function quickTrigger(trigger) {
  if (!triggerClasses(trigger))
    throw invalid(
      `a quick run's --trigger is CLASS[,CLASS][: note], with classes ${TRIGGER_CLASSES.join(", ")}`,
    );
  return trigger;
}

export function block(state, reason, needs) {
  if (state.phase !== "blocked") state.blocked.from = state.phase;
  state.phase = "blocked";
  state.blocked.reason = reason.slice(0, MAX_TEXT);
  state.blocked.needs = needs.slice(0, MAX_TEXT);
}

export const text = (value, name, max = MAX_TEXT) => {
  if (
    typeof value !== "string" ||
    !value.trim() ||
    value.length > max ||
    CONTROL.test(value)
  ) {
    throw invalid(`${name} must be one line of 1-${max} printable characters`);
  }
  return value.trim();
};
