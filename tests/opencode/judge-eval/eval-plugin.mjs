// The OpenCode plugin the live judge eval loads, and nothing else (see live.mjs). A scripted mock model
// issues one harmless shell line per corpus case, `: judge-eval ID`; this plugin catches it in
// `execute.before`, runs that case through the plugin's own decision code with `ctx.experimental.generate`
// wrapped by the recorder, appends one Recording v1 line, and throws so the call never runs. One case per
// call keeps every hook as short as one case. It is configured by JUDGE_EVAL_* variables that live.mjs sets.
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import { DEFAULT_JUDGES } from "../../../opencode/plugins/b-agentic/plugin-auto-mode.mjs";
import { createBudget, recordCase } from "./recorder.mjs";
import { lintCorpus, makeEnv } from "./run.mjs";

const LINE = /^: judge-eval (\S+)$/;

export default {
  id: "judge-eval",
  async setup(ctx) {
    const {
      JUDGE_EVAL_CORPUS: corpusPath,
      JUDGE_EVAL_OUT: out,
      JUDGE_EVAL_MAX_CALLS: maxCalls = "",
      JUDGE_EVAL_JUDGES: judgesPath = "",
      JUDGE_EVAL_STATUS: statusPath,
    } = process.env;
    const status = { recorded: 0, used: 0, capped: false, generate: "present" };
    const report = (patch = {}) => {
      Object.assign(status, patch);
      if (statusPath) writeFileSync(statusPath, JSON.stringify(status));
    };
    if (!corpusPath || !out) {
      report({ error: "JUDGE_EVAL_CORPUS and JUDGE_EVAL_OUT are required" });
      throw new Error(
        "judge eval: JUDGE_EVAL_CORPUS and JUDGE_EVAL_OUT are required",
      );
    }
    const corpus = JSON.parse(readFileSync(corpusPath, "utf8"));
    const errors = lintCorpus(corpus);
    if (errors.length > 0) {
      report({ error: "the corpus does not pass the lint" });
      throw new Error(
        `judge eval: the corpus does not pass the lint: ${errors[0]}`,
      );
    }
    const byId = new Map(corpus.cases.map((item) => [item.id, item]));
    const configured = judgesPath
      ? JSON.parse(readFileSync(judgesPath, "utf8"))
      : {};
    const judges = {
      jev: configured.jev?.model ?? DEFAULT_JUDGES.jev.model,
      judge: configured.judge?.model ?? DEFAULT_JUDGES.judge.model,
    };
    const env = makeEnv();
    if (judgesPath) env.judgesFile = judgesPath;
    process.on("exit", () => env.close());
    const budget = createBudget(maxCalls === "" ? Infinity : Number(maxCalls));
    let stopped = false;

    await ctx.tool.hook("execute.before", async (event) => {
      const command = event?.input?.command;
      const match =
        event?.tool === "shell" && typeof command === "string"
          ? LINE.exec(command.trim())
          : null;
      if (!match) return;
      if (stopped) {
        throw new Error(
          "judge eval: the call cap was reached; this case is not run",
        );
      }
      const item = byId.get(match[1]);
      if (!item) throw new Error(`judge eval: unknown case ${match[1]}`);
      const generate = ctx.experimental?.generate;
      if (
        typeof generate?.decisions !== "function" ||
        typeof generate?.text !== "function"
      ) {
        stopped = true;
        report({ generate: "missing" });
        throw new Error(
          "judge eval: ctx.experimental.generate is not available",
        );
      }
      const result = await recordCase({ item, env, generate, judges, budget });
      if (result.capped) {
        stopped = true;
        report({ capped: true, used: budget.used });
        throw new Error(
          "judge eval: the call cap was reached; this case is not run",
        );
      }
      appendFileSync(out, `${JSON.stringify(result.line)}\n`);
      report({ recorded: status.recorded + 1, used: budget.used });
      throw new Error(`judge eval: recorded ${item.id}`);
    });
  },
};
