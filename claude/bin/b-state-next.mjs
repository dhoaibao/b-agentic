// The next-step text of the b-state CLI: what the current phase still owes (ADR-009).
// Imports the core, git and gates modules.
import {
  BUDGET_REASON,
  BUDGET_WINDOW_S,
  countedSeconds,
  outgrown,
  redRecord,
} from "./b-state-core.mjs";
import {
  currentFingerprint,
  missingChecks,
  missingSteps,
  parallelChecks,
  workerSteps,
} from "./b-state-gates.mjs";
import { gitOr } from "./b-state-git.mjs";

const shellQuote = (value) => `'${value.replaceAll("'", `'\\''`)}'`;

const openBlockers = (followups) =>
  (followups?.items ?? [])
    .filter((item) => item.kind === "blocker" && item.disposition === "open")
    .map((item) => item.id);

// What the user needs to decide on a time-stopped run (ADR-039): where the counted
// time went, the review rounds held, and the blockers still open (null when the
// artifacts could not be read, which is not the same as none).
export const timeReport = (state, art) => ({
  counted_s: countedSeconds(state.budget),
  phase_s: state.budget.phase_s,
  review_rounds: state.review.round,
  open_blockers: art ? openBlockers(art.artifacts.followups) : null,
});

// What the current phase still owes, derived from the state and the validated
// artifacts alone, so a session with no memory of the run can continue it. It
// only reads: every step it names is still checked by its own guard, and it
// grants no approval.
export async function nextSteps(root, state, art, fingerprint = "") {
  const stateCmd = (rest) => `b-state ${rest}`;
  const runCmd = (rest) => `b-run ${rest}`;
  if (
    state.phase === "blocked" &&
    state.blocked.reason === BUDGET_REASON &&
    state.budget
  ) {
    const report = timeReport(state, art);
    const phases = Object.entries(report.phase_s)
      .map(([phase, seconds]) => `${phase} ${seconds}s`)
      .join(", ");
    return [
      `ask the user: ${state.blocked.reason} (needs: ${state.blocked.needs})`,
      `report to the user: ${report.counted_s}s counted since approval, without clarify and blocked time (${phases}); review rounds: ${report.review_rounds}; open blockers: ${report.open_blockers ? report.open_blockers.join(", ") || "none" : "unknown, the run artifacts could not be read"}`,
      stateCmd(
        `unblock continue --reason R (back to ${state.blocked.from} with its evidence; the next stop is ${BUDGET_WINDOW_S / 60} counted minutes later), or unblock <clarify|implement|fix|verify> --reason R (a changed spec needs clarify and a new approval)`,
      ),
    ];
  }
  if (state.phase === "blocked") {
    return [
      `ask the user: ${state.blocked.reason} (needs: ${state.blocked.needs})`,
      stateCmd(
        outgrown(state)
          ? "unblock clarify --reason R, then write the spec without size quick and run the approval round of a full run"
          : "unblock <clarify|implement|fix|verify> --reason R (a changed spec needs clarify and a new approval)",
      ),
    ];
  }
  if (!art)
    return [`the run artifacts could not be read: ${runCmd("validate")}`];
  const { spec, plan, qa, followups } = art.artifacts;
  // Criteria that may pass only after their command failed before the change, and have no such run.
  const redOwed = (spec?.criteria ?? []).filter(
    (c) => c.red === "required" && !redRecord(state, c),
  );
  if (state.phase === "done") {
    // A finished program run owes the next one; the chain check judges it (ADR-048).
    const slug = spec?.program?.runs[0];
    return slug
      ? [
          `program ${spec.program.id}: next run ${slug}: ${stateCmd(`init ${slug}`)}`,
          `plan it as b-flow program mode says, write its spec and plan, then ${stateCmd(`approve --program-from ${state.run_id} --commit yes --branch-target current`)}`,
        ]
      : [];
  }
  if (state.phase === "clarify") {
    const steps = [];
    if (!spec)
      steps.push(`clarify with the user, then ${runCmd("write spec")}`);
    if (!plan) steps.push(runCmd("write plan"));
    const consent = spec?.consent;
    const quick = spec?.size === "quick";
    steps.push(
      `${
        quick
          ? "a quick run: the user's change request is its approval, so"
          : "run the approval round with the user (never skip it), then"
      } ${stateCmd(
        consent
          ? `approve --commit ${consent.commit} --branch-target ${consent.branch_target}${quick ? " --size quick" : ""}`
          : "approve --commit yes|no --branch-target T",
      )}`,
    );
    return steps;
  }
  if (state.phase === "approved") return [stateCmd("advance implement")];
  if (state.phase === "implement") {
    const owed = missingSteps(state, plan);
    const handed = workerSteps(art);
    return [
      ...(owed.length > 0 ? [runCmd("handoff implement")] : []),
      // Before the steps: once the change is applied, the failing run can no longer be recorded.
      ...redOwed.map((c) =>
        owed.length > 0
          ? `${c.id} must fail before the change: once the step that adds its test is recorded and before the change itself, run \`${c.command}\`, see it fail, then ${stateCmd(`record red ${c.id} --cmd ${shellQuote(c.command)} --exit <its exit code>`)}`
          : `${c.id} has no failing run recorded and every plan step is recorded: its QA row will be a gap unless the user waives it`,
      ),
      ...owed.map((id) =>
        handed.includes(id)
          ? `hand ${id} to one b-worker with ${runCmd(`handoff implement --step ${id}`)} and wait for its report (or apply it yourself), then ${stateCmd(`record step ${id} --by worker`)} (--by main when the main session applied it)`
          : `apply ${id} inside the approved scope, then ${stateCmd(`record step ${id}`)}`,
      ),
      stateCmd("advance verify"),
    ];
  }
  if (state.phase === "verify") {
    const missing = missingChecks(state, plan);
    if (missing.length > 0) {
      const listed = parallelChecks(art);
      const together = missing.filter((cmd) => listed.includes(cmd));
      const started =
        together.length > 0
          ? fingerprint || (await currentFingerprint(state))
          : "";
      return [
        ...(started
          ? [
              `these checks may run at the same time: ${together
                .map((cmd) => `\`${cmd}\``)
                .join(
                  ", ",
                )}; then for each ${stateCmd(`record check --cmd '<the command>' --exit <its exit code> --from ${started}`)}`,
            ]
          : []),
        ...missing
          .filter((cmd) => !listed.includes(cmd))
          .map(
            (cmd) =>
              `run \`${cmd}\`, then ${stateCmd(`record check --cmd ${shellQuote(cmd)} --exit <its exit code>`)}`,
          ),
      ];
    }
    if (state.review.low_risk_exception) return [stateCmd("advance qa")];
    if (
      state.review.trigger !== "" ||
      state.review.round > 0 ||
      state.attempts.review_needs_fixes > 0
    ) {
      return [
        stateCmd(
          `advance review --trigger ${state.review.trigger ? shellQuote(state.review.trigger) : "<kernel review trigger>"}`,
        ),
      ];
    }
    return [
      `classify risk per the kernel: with a trigger ${stateCmd("advance review --trigger T")}${
        state.size === "quick"
          ? " (quick run: T is CLASS[,CLASS][: note]; security, data, policy or installer blocks a quick run for a full-run approval)"
          : ""
      }; without one ${stateCmd("record review --low-risk REASON")} then ${stateCmd("advance qa")}`,
    ];
  }
  if (state.phase === "review") {
    if (state.review.verdict === "NEEDS FIXES")
      return [stateCmd("advance fix")];
    if (state.review.verdict) return [stateCmd("advance qa")];
    const round = state.review.round + 1;
    const followups = `${runCmd("write followups")} with this round's findings as R${round}-<n> (each blocker: kind blocker, disposition open, blocker_class, and escaped_from, unknown when not known; omit what ${runCmd("schema followups")} lacks)`;
    const verdict = (value) =>
      stateCmd(
        `record review --verdict "${value}" --gate reviewer --gate-reason R`,
      );
    // With the last check stopped (ADR-074) the NEEDS FIXES report is kept
    // already, or `check` would have left this phase.
    if (state.review.stopped_check) return [followups, verdict("NEEDS FIXES")];
    return [
      runCmd("handoff review --out <scratch file outside the repo>"),
      `run b-review, round ${round}`,
      `${runCmd("write review")} with the reviewer's report verbatim on stdin (a void report too)`,
      followups,
      verdict("<verdict>"),
    ];
  }
  if (state.phase === "fix") {
    const steps = [];
    const open = openBlockers(followups);
    const failed = Object.entries(state.ac)
      .filter(([, entry]) => ["fail", "gap"].includes(entry.status))
      .map(([id]) => id);
    if (state.qa.verdict === "QA FAIL") {
      steps.push(
        `correct the criteria QA failed, routed per b-qa: ${failed.join(", ") || "see qa.md"}`,
      );
    }
    if (open.length > 0) {
      steps.push(
        `fix the open blockers inside the approved scope, whole class each, and pass the checks related to them: ${open.join(", ")}`,
        `${runCmd("write followups")} with a disposition and reason for each (a fixed blocker's reason names its violated invariant), and a sweep line for every fixed blocker, with the ways checked in brief`,
      );
    }
    return [runCmd("handoff fix"), ...steps, stateCmd("advance verify")];
  }
  if (state.phase === "qa") {
    if (!qa || (art.revs.qa ?? 0) <= state.qa.artifact_rev) {
      return [
        runCmd("handoff qa"),
        "run b-qa against every AC-n",
        `${runCmd("write qa")} with one row per criterion`,
        `${stateCmd("record ac AC-n <result>")} for each row, then ${stateCmd("record qa --verdict V")}`,
      ];
    }
    // As `record ac` judges it: a failing run taken on the candidate itself backs no pass.
    const marked = (spec?.criteria ?? []).filter((c) => c.red === "required");
    const candidate =
      marked.length > 0 ? fingerprint || (await currentFingerprint(state)) : "";
    const unbacked = marked.filter((c) => {
      const red = redRecord(state, c);
      return !red || red.fingerprint === candidate;
    });
    const steps = qa.rows
      .filter((row) => state.ac[row.ac]?.status !== row.result)
      .map((row) =>
        row.result === "pass" && unbacked.some((c) => c.id === row.ac)
          ? `${row.ac} has no failing run recorded before the change: rewrite its row as gap with ${runCmd("write qa")}, or as waived when the user waives it`
          : stateCmd(`record ac ${row.ac} ${row.result}`),
      );
    if (state.qa.verdict !== qa.verdict) {
      steps.push(stateCmd(`record qa --verdict "${qa.verdict}"`));
    }
    if (steps.length > 0) return steps;
    if (qa.verdict === "QA FAIL") return [stateCmd("advance fix")];
    return state.consent.commit
      ? [stateCmd("advance commit")]
      : [
          stateCmd("advance done"),
          "report the QA-passed candidate; it is not committed, so offer /b-commit",
        ];
  }
  if (state.phase === "commit") {
    const head = await gitOr(root, ["rev-parse", "HEAD"]);
    if (state.commits.includes(head)) return [stateCmd("advance done")];
    return [
      runCmd("handoff commit"),
      `run b-commit for the whole candidate (branch target ${state.consent.branch_target}); the recorded consent is the commit request`,
      stateCmd("record commit <sha> for every commit"),
      stateCmd("advance done"),
    ];
  }
  return [];
}
