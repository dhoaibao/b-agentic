// The record command of the b-state CLI: check, step, review, QA, criterion and commit results.
// Imports the core, git, store and gates modules.
import { randomBytes } from "node:crypto";
import { isProtected } from "./b-candidate-snapshot.mjs";
import {
  AC_ID,
  AC_STATUSES,
  block,
  CONSENT_DRIFT,
  FINGERPRINT,
  invalid,
  isRedExit,
  MAX_CMD,
  MAX_ROUNDS,
  outgrown,
  QA_VERDICTS,
  quickTrigger,
  redRecord,
  refuse,
  REVIEW_VERDICTS,
  SHA,
  SIZE_DRIFT,
  text,
} from "./b-state-core.mjs";
import {
  artifactsOk,
  branchAllowed,
  CANDIDATE_MOVED,
  captureReviewTree,
  captureStep,
  checksOwed,
  checksPass,
  consentMatches,
  currentFingerprint,
  currentHead,
  HEAD_MOVED,
  missingSteps,
  namedPaths,
  onlyPending,
  parallelChecks,
  requireSpecUnchanged,
  sizeMatches,
  STATE_WRITTEN,
  stepDelta,
  workerSteps,
} from "./b-state-gates.mjs";
import {
  gitOr,
  isAncestor,
  reviewRefName,
  writeReviewRef,
} from "./b-state-git.mjs";
import { saveState } from "./b-state-store.mjs";

// Shell exit codes for a command that could not run: found but not executable, or not found.
const NOT_RUN_EXITS = [126, 127];

// `capture` is how a step's tree is captured; the probes replace it to change
// the repository at exactly that point.
export async function cmdRecord(
  root,
  dir,
  state,
  args,
  { capture = captureStep } = {},
) {
  const kind = args._[1];
  requireSpecUnchanged(dir, state);
  const art = await artifactsOk(root, state);
  if (!sizeMatches(state, art)) throw refuse(SIZE_DRIFT);
  // qa.md must have been written during this QA phase and must say what is recorded.
  const freshQa = () => {
    if (!art.artifacts.qa || (art.revs.qa ?? 0) <= state.qa.artifact_rev) {
      throw refuse(`write qa.md with b-run write qa in this QA phase first`);
    }
    return art.artifacts.qa;
  };
  if (kind === "check") {
    if (state.phase !== "verify")
      throw refuse("checks are recorded in phase verify");
    const cmd = text(args.cmd, "--cmd", MAX_CMD);
    if (!art.artifacts.plan.checks.includes(cmd)) {
      throw refuse("that command is not one of the approved plan checks");
    }
    const exit = Number(args.exit);
    if (!Number.isInteger(exit) || exit < 0 || exit > 255)
      throw invalid("--exit must be 0-255");
    // A check that ran beside others says which candidate it started on: its
    // result counts only while that is still the candidate.
    const from = args.from;
    if (from !== undefined && !FINGERPRINT.test(from))
      throw invalid("--from must be a candidate fingerprint");
    if (from === undefined && parallelChecks(art).includes(cmd)) {
      throw refuse(
        "a check that may run together is recorded with --from <the fingerprint it started on>",
      );
    }
    if (args["include-ignored"]?.length) {
      const included = args["include-ignored"].map((p) => {
        const rel = String(p).replaceAll("\\", "/");
        if (
          !rel ||
          rel.startsWith("/") ||
          rel.split("/").includes("..") ||
          isProtected(rel)
        ) {
          throw refuse(`--include-ignored path not allowed: ${rel}`);
        }
        return rel;
      });
      // A different set is a different candidate, so `--from` could not match.
      if (
        from !== undefined &&
        JSON.stringify(included) !==
          JSON.stringify(state.candidate.include_ignored)
      ) {
        throw invalid(
          "--from cannot be combined with a changed --include-ignored set",
        );
      }
      state.candidate.include_ignored = included;
    }
    const fingerprint = await currentFingerprint(state);
    if (state.candidate.fingerprint !== fingerprint)
      state.candidate.checks = [];
    state.candidate.fingerprint = fingerprint;
    if (from !== undefined && from !== fingerprint) {
      // The result belongs to no candidate: nothing is recorded, and the lost
      // round counts like a failed check so the retries stay bounded.
      state.attempts.verify += 1;
      if (state.attempts.verify >= MAX_ROUNDS) {
        block(state, `${MAX_ROUNDS} failed verify attempts`, "user decision");
      }
      saveState(dir, state, "record check", {
        cmd,
        fingerprint,
        reason: CANDIDATE_MOVED,
      });
      return {
        phase: state.phase,
        attempts: state.attempts.verify,
        recorded: false,
        reason: CANDIDATE_MOVED,
      };
    }
    // Latest result per command: a successful retry supersedes a failure, while
    // `attempts.verify` keeps counting failures.
    state.candidate.checks = state.candidate.checks.filter(
      (check) => check.cmd !== cmd,
    );
    state.candidate.checks.push({ cmd, exit });
    if (NOT_RUN_EXITS.includes(exit)) {
      // The shell could not run the command (a quoting slip, a missing binary), so
      // it says nothing about the candidate: bounded apart from failed checks.
      state.attempts.verify_not_run += 1;
      if (state.attempts.verify_not_run >= MAX_ROUNDS) {
        block(
          state,
          `${MAX_ROUNDS} checks could not run (exit 126/127)`,
          "user decision",
        );
      }
    } else if (exit !== 0) {
      state.attempts.verify += 1;
      if (state.attempts.verify >= MAX_ROUNDS) {
        block(state, `${MAX_ROUNDS} failed verify attempts`, "user decision");
      }
    }
    saveState(dir, state, "record check", { cmd, exit, fingerprint });
    return {
      phase: state.phase,
      attempts: state.attempts.verify,
      not_run: state.attempts.verify_not_run,
    };
  }
  if (kind === "review") {
    const fingerprint = await currentFingerprint(state);
    if (args["low-risk"] !== undefined) {
      // No review ran, so there is no gate to name.
      if (args.gate !== undefined || args["gate-reason"] !== undefined)
        throw invalid(
          "--gate and --gate-reason go with --verdict, not --low-risk",
        );
      if (state.phase !== "verify")
        throw refuse("a low-risk exception is recorded in phase verify");
      // Once a review was triggered or held, a correction goes back to review.
      if (
        state.review.trigger !== "" ||
        state.review.round > 0 ||
        state.attempts.review_needs_fixes > 0
      ) {
        throw refuse(
          "a review was already triggered or held for this run; record a fresh review verdict",
        );
      }
      if (
        !checksPass(state, art.artifacts.plan) ||
        state.candidate.fingerprint !== fingerprint
      ) {
        throw refuse(
          `record passing checks for the current candidate first (${checksOwed(state, art.artifacts.plan)})`,
        );
      }
      state.review.required = false;
      state.review.low_risk_exception = text(args["low-risk"], "--low-risk");
      state.review.gate = "";
      state.review.gate_reason = "";
      state.review.verdict = "";
      state.review.fingerprint = fingerprint;
    } else {
      if (state.phase !== "review")
        throw refuse("a review verdict is recorded in phase review");
      const verdict = args.verdict;
      if (!REVIEW_VERDICTS.includes(verdict))
        throw invalid("unknown review verdict");
      // Which gate gave the verdict, and why it ran. Older runs may hold the
      // removed codex gate, which stays readable but is never recorded again.
      const gate = args.gate;
      if (gate !== "reviewer")
        throw invalid(
          "--gate must be reviewer (the Codex gate was removed, ADR-043)",
        );
      if (args["gate-reason"] === undefined)
        throw invalid(
          "--gate reviewer needs --gate-reason (why the reviewer gate ran)",
        );
      const gateReason = text(args["gate-reason"], "--gate-reason");
      const added = args.trigger ? text(args.trigger, "--trigger") : "";
      if (added && state.size === "quick") quickTrigger(added);
      // A verdict binds to the current candidate, which must have fresh passing
      // checks. A NEEDS FIXES alone needs no result of a stopped check (ADR-074):
      // it moves nothing toward QA or a commit.
      const stopped = state.review.stopped_check;
      if (stopped && verdict !== "NEEDS FIXES") {
        throw refuse(
          `\`${stopped}\` was stopped before its result, so only NEEDS FIXES can be recorded; b-state check returns the run to verify`,
        );
      }
      const checked = stopped
        ? onlyPending(state, art.artifacts.plan, stopped)
        : checksPass(state, art.artifacts.plan);
      if (!checked || state.candidate.fingerprint !== fingerprint) {
        throw refuse(
          `record passing checks for the current candidate first (${checksOwed(state, art.artifacts.plan)})`,
        );
      }
      // The findings are written before the verdict that depends on them, so a
      // session lost after this step can still read what the round found.
      const round = state.review.round + 1;
      const found = (art.artifacts.followups?.items ?? []).filter((item) =>
        item.id.startsWith(`R${round}-`),
      );
      if (
        verdict === "NEEDS FIXES" &&
        !found.some((item) => item.kind === "blocker")
      ) {
        throw refuse(
          `write this round's blockers with b-run write followups first (ids R${round}-<n>, kind blocker)`,
        );
      }
      if (verdict === "READY WITH FOLLOW-UPS" && found.length === 0) {
        throw refuse(
          `write this round's follow-ups with b-run write followups first (ids R${round}-<n>)`,
        );
      }
      // The reviewer's own report is kept too (ADR-044): without it nothing shows
      // whether the main session dropped, demoted, or promoted a finding.
      const reported = (art.artifacts.reviews ?? []).some(
        (report) =>
          report.round === round && report.fingerprint === fingerprint,
      );
      if (!reported) {
        throw refuse(
          `keep this round's reviewer report with b-run write review first (verbatim, on stdin)`,
        );
      }
      // The tree and its ref come before any state change: when either fails the
      // verdict is refused and the state is not written.
      const tree = await captureReviewTree(root, state, fingerprint);
      const refKey = state.review.ref_key || randomBytes(8).toString("hex");
      await writeReviewRef(
        root,
        reviewRefName(root, state.run_id, refKey, round),
        tree,
      );
      state.review.ref_key = refKey;
      state.review.trees[round] = tree;
      state.review.required = true;
      state.review.trigger = added || state.review.trigger;
      state.review.low_risk_exception = "";
      state.review.gate = gate;
      state.review.gate_reason = gateReason;
      state.review.round += 1;
      state.review.verdict = verdict;
      state.review.fingerprint = fingerprint;
      if (verdict === "NEEDS FIXES") {
        state.attempts.review_needs_fixes += 1;
        if (state.attempts.review_needs_fixes >= MAX_ROUNDS) {
          block(
            state,
            `${MAX_ROUNDS} consecutive NEEDS FIXES rounds`,
            "user decision",
          );
        }
      } else {
        state.attempts.review_needs_fixes = 0;
      }
      // The verdict is kept; a high-risk class it added still needs the full run.
      if (state.phase !== "blocked" && outgrown(state))
        block(state, "a quick run met a review trigger", "full-run approval");
    }
    saveState(
      dir,
      state,
      "record review",
      state.review.verdict
        ? {
            verdict: state.review.verdict,
            round: state.review.round,
            trigger: state.review.trigger,
            gate: state.review.gate,
            // Not `reason`: a blocking verdict records its block reason there.
            ...(state.review.gate_reason
              ? { gate_reason: state.review.gate_reason }
              : {}),
            fingerprint,
            tree: state.review.trees[state.review.round],
          }
        : { reason: state.review.low_risk_exception, fingerprint },
    );
    return {
      phase: state.phase,
      review: state.review.verdict || "low-risk exception",
      ...(state.review.gate ? { gate: state.review.gate } : {}),
    };
  }
  if (kind === "qa") {
    if (state.phase !== "qa")
      throw refuse("a QA verdict is recorded in phase qa");
    const verdict = args.verdict;
    if (!QA_VERDICTS.includes(verdict)) throw invalid("unknown QA verdict");
    if (freshQa().verdict !== verdict) {
      throw refuse("the verdict differs from qa.md");
    }
    state.qa.round += 1;
    state.qa.verdict = verdict;
    state.qa.fingerprint = await currentFingerprint(state);
    if (verdict === "QA FAIL") {
      state.attempts.qa_fail += 1;
      if (state.attempts.qa_fail >= MAX_ROUNDS) {
        block(
          state,
          `${MAX_ROUNDS} consecutive QA FAIL rounds`,
          "user decision",
        );
      }
    } else if (verdict === "QA PASS") {
      state.attempts.qa_fail = 0;
    } else {
      block(state, "QA BLOCKED", "user decision");
    }
    saveState(dir, state, "record qa", {
      verdict,
      round: state.qa.round,
      fingerprint: state.qa.fingerprint,
    });
    return { phase: state.phase, qa: verdict };
  }
  if (kind === "ac") {
    const [, , id, status] = args._;
    if (!AC_ID.test(id ?? "") || !state.ac[id]) throw invalid("unknown AC id");
    if (!AC_STATUSES.includes(status) || status === "pending")
      throw invalid("status must be pass|fail|gap|waived");
    if (state.phase !== "qa") {
      throw refuse("criteria are recorded in phase qa");
    }
    const row = freshQa().rows.find((r) => r.ac === id);
    if (!row || row.result !== status) {
      throw refuse(`qa.md records ${row?.result ?? "no row"} for ${id}`);
    }
    const fingerprint = await currentFingerprint(state);
    const criterion = art.artifacts.spec.criteria.find((c) => c.id === id);
    if (status === "pass" && criterion?.red === "required") {
      // A run on the candidate itself says nothing about the tree without the change.
      const red = redRecord(state, criterion);
      if (!red || red.fingerprint === fingerprint) {
        throw refuse(
          `${id} has no failing run of its command recorded before the change (b-state record red): rewrite its row as gap, or as waived when the user waives it`,
        );
      }
    }
    state.ac[id] = { status, fingerprint };
    saveState(dir, state, "record ac", {
      ac: id,
      status,
      fingerprint: state.ac[id].fingerprint,
    });
    return { ac: id, status };
  }
  if (kind === "red") {
    const id = args._[2];
    if (!AC_ID.test(id ?? "") || !state.ac[id]) throw invalid("unknown AC id");
    if (state.phase !== "implement")
      throw refuse(
        "a failing run is recorded in phase implement, before the change",
      );
    const criterion = art.artifacts.spec.criteria.find((c) => c.id === id);
    if (criterion?.red !== "required")
      throw refuse(`${id} does not ask for a failing run (red: required)`);
    const cmd = text(args.cmd, "--cmd", MAX_CMD);
    if (cmd !== criterion.command)
      throw refuse(
        `that is not the approved command of ${id}: ${criterion.command}`,
      );
    const exit = Number(args.exit);
    if (!Number.isInteger(exit) || exit < 0 || exit > 255)
      throw invalid("--exit must be 0-255");
    if (exit === 0)
      throw refuse(
        `the command passed (exit 0), so it does not show that ${id} needs the change: make its test assert the new behavior`,
      );
    if (!isRedExit(exit))
      throw refuse(
        `exit ${exit} is a timeout, a command that could not run, or a signal, not a failing test`,
      );
    if (missingSteps(state, art.artifacts.plan).length === 0)
      throw refuse(
        "every plan step is recorded, so the change is already applied",
      );
    const base = state.step_base;
    if (!base)
      throw refuse(
        "this run has no step base, so a failing run cannot be placed before the change",
      );
    const fingerprint = await currentFingerprint(state);
    if (fingerprint !== base.fingerprint)
      throw refuse(
        "the tree changed since the last recorded step: record the step that adds the test, then its failing run, before editing anything else",
      );
    const applied = state.history.findLast(
      (entry) =>
        entry.op === "record step" &&
        entry.detail.fingerprint === fingerprint &&
        state.steps[entry.detail.step],
    );
    const step = applied?.detail.step ?? "";
    state.red[id] = { cmd, exit, fingerprint, step };
    // This write is not the next step's doing: a base that was current stays current.
    if (base.rev === state.rev)
      state.step_base = { ...base, rev: state.rev + 1 };
    saveState(dir, state, "record red", {
      ac: id,
      cmd,
      exit,
      fingerprint,
      step,
    });
    return { ac: id, red: { exit, step } };
  }
  if (kind === "commit") {
    const sha = args._[2];
    if (state.phase !== "commit")
      throw refuse("commits are recorded in phase commit");
    if (!consentMatches(state, art)) throw refuse(CONSENT_DRIFT);
    if (!SHA.test(sha ?? "")) throw invalid("bad commit SHA");
    if ((await gitOr(root, ["cat-file", "-t", sha])) !== "commit") {
      throw refuse(`${sha} is not a commit in this repository`);
    }
    const full = await gitOr(root, ["rev-parse", sha]);
    const plan = state.commit_plan;
    if (!plan) throw refuse("no commit plan recorded");
    if (full === plan.base || !(await isAncestor(root, plan.base, full))) {
      throw refuse("that commit does not build on the run's base");
    }
    if (!(await isAncestor(root, full, "HEAD"))) {
      throw refuse("that commit is not on the checked-out branch");
    }
    const branch = await gitOr(root, ["rev-parse", "--abbrev-ref", "HEAD"]);
    if (!branchAllowed(state, branch)) {
      throw refuse(`commits belong on the approved branch, not ${branch}`);
    }
    if (!state.commits.includes(full)) state.commits.push(full);
    saveState(dir, state, "record commit", { sha: full });
    return { commits: state.commits };
  }
  if (kind === "step") {
    const id = args._[2];
    if (state.phase !== "implement")
      throw refuse("plan steps are recorded in phase implement");
    const step = art.artifacts.plan.steps.find((s) => s.id === id);
    if (!step) throw invalid("unknown plan step");
    // Who applied a step matters only for the steps the approved plan hands to
    // a worker. Every refusal here comes before any write, so a wrong `--by`
    // never counts as a refused step.
    const worker = workerSteps(art).includes(id);
    const by = args.by;
    if (by !== undefined && !["worker", "main"].includes(by))
      throw invalid("--by must be worker or main");
    if (worker && by === undefined)
      throw invalid(
        `${id} is a worker step: record it with --by worker, or --by main when the main session applied it`,
      );
    if (!worker && by !== undefined)
      throw refuse(
        `${id} is not listed in the plan's worker_steps: record it without --by`,
      );
    if (worker && state.steps[id])
      throw refuse(
        `${id} is already recorded; a worker step is recorded once, by the main session after its report`,
      );
    if (by === "worker" && !state.step_base)
      throw refuse(
        `${id} has no step base for the step gate to check: apply it in the main session and record --by main`,
      );
    const applier = worker ? { by } : {};
    const owed = step.depends_on.filter((dep) => !state.steps[dep]);
    if (owed.length > 0) {
      throw refuse(
        `record the steps ${id} depends on first: ${owed.join(", ")}`,
      );
    }
    const base = state.step_base;
    if (!base) {
      // No base (a run from before the step gate, or one that entered
      // implement with an incomplete snapshot): recorded unchecked, as before.
      const fingerprint = await currentFingerprint(state);
      state.steps[id] = { status: "done", fingerprint };
      saveState(dir, state, "record step", {
        step: id,
        fingerprint,
        ...applier,
      });
      return { step: id, owed: missingSteps(state, art.artifacts.plan) };
    }
    // The step ran between two writes of this helper: anything else that wrote
    // the run state or moved HEAD in between is not a plan step, and the run
    // stops for the user.
    const notAStep = (reason) => {
      block(state, reason, "user decision");
      saveState(dir, state, "record step", { step: id, ...applier });
      return {
        ok: false,
        recorded: false,
        step: id,
        phase: state.phase,
        blocked: state.blocked,
      };
    };
    if (state.rev !== base.rev) return notAStep(STATE_WRITTEN);
    // HEAD is compared as the capture saw it, not as it was before: a commit
    // made while the tree was being captured must not be adopted as the base.
    const captured = await capture(root, state);
    const { snapshot, head } = captured;
    if (head !== base.head) return notAStep(HEAD_MOVED);
    let { tree } = captured;
    let problem = "";
    let delta = null;
    if (!snapshot.complete) {
      // Only a likely-secret path is the step's doing; anything else that
      // leaves the snapshot incomplete is refused as it always was.
      if (snapshot.protected.length === 0) {
        throw refuse(
          "candidate snapshot is incomplete; resolve the uncovered paths first",
        );
      }
      problem = `${snapshot.protected.length} protected path(s) changed`;
    } else {
      delta = await stepDelta(root, state, base.tree, tree, id);
      if (delta.protected.length > 0) {
        problem = `${delta.protected.length} protected path(s) changed`;
        tree = "";
      } else if (delta.outside_scope.length > 0) {
        problem = `outside the approved scope: ${namedPaths(delta.outside_scope)}`;
      }
    }
    if (problem) {
      // Nothing is recorded and the base stays, so restoring the named paths
      // and recording again compares the same step. The refusals are counted:
      // the third in a row is a decision for the user.
      state.attempts.step += 1;
      state.step_base = { ...base, rev: state.rev + 1 };
      if (state.attempts.step >= MAX_ROUNDS) {
        block(
          state,
          `${MAX_ROUNDS} refused plan steps; last: ${problem}`,
          "user decision",
        );
      }
      saveState(dir, state, "record step", {
        step: id,
        reason: problem,
        tree,
        ...applier,
      });
      return {
        ok: false,
        recorded: false,
        step: id,
        reason: problem,
        tree: tree || undefined,
        // What to restore the named paths from before recording again.
        base: base.tree,
        attempts: state.attempts.step,
        phase: state.phase,
      };
    }
    // Once more just before the write: the step gate above took time.
    if ((await currentHead(root)) !== base.head) return notAStep(HEAD_MOVED);
    // The tree as it was when the step was applied: the step's own evidence.
    const fingerprint = snapshot.fingerprint;
    state.steps[id] = { status: "done", fingerprint };
    state.attempts.step = 0;
    state.step_base = { tree, fingerprint, head, rev: state.rev + 1 };
    saveState(dir, state, "record step", {
      step: id,
      fingerprint,
      tree,
      paths: delta.changed,
      outside: delta.outside_step,
      ...applier,
    });
    return { step: id, owed: missingSteps(state, art.artifacts.plan) };
  }
  throw invalid("record needs check|review|qa|ac|red|commit|step");
}
