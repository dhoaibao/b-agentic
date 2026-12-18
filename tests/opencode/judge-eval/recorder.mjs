// Records what the judges answer for one corpus case, as one Recording v1 line (see
// docs/specs/opencode-judge-eval.md). It wraps the `generate` the plugin is given, so the plugin's own
// timeouts, aborts and fall-through still decide the case; it only watches. No network code lives here.
import { createHash } from "node:crypto";
import { runCase, stable } from "./run.mjs";

const PLACEHOLDER = "__PROJECT__";
const sha256 = (text) => createHash("sha256").update(text).digest("hex");
const modelName = (model, fallback) =>
  typeof model === "string"
    ? model
    : model?.providerID && model?.id
      ? `${model.providerID}/${model.id}`
      : fallback;
// A short name for the kind of failure; a message can quote the request or the provider's reply.
const errorTag = (error) =>
  typeof error?.name === "string" && /^[A-Za-z][\w.-]{0,39}$/.test(error.name)
    ? error.name
    : "Error";

/** A shared call counter. A call past `max` is refused before it leaves the machine. */
export function createBudget(max = Infinity) {
  return { max, used: 0, capped: false };
}

/**
 * Runs one case through the plugin's own decision code against `generate` and returns the line to
 * write, or `{ capped: true }` when the budget stopped a call: such a case is incomplete and writes nothing.
 * `judges` names the two models, used for a judge the case never reached.
 */
export async function recordCase({ item, env, generate, judges, budget }) {
  const parts = {};
  const norm = (text) => text.replaceAll(env.fixture, PLACEHOLDER);
  const wrap = (name, method, hashKey, textOf, valueOf, valueKey) =>
    async function wrapped(request, options) {
      if (budget.used >= budget.max) {
        budget.capped = true;
        throw new Error("call cap reached");
      }
      budget.used += 1;
      const started = performance.now();
      const base = {
        model: modelName(request?.model, judges[name]),
        [hashKey]: sha256(norm(textOf(request))),
      };
      let settled = false;
      const settle = (part) => {
        if (settled) return;
        settled = true;
        parts[name] = {
          ...base,
          ...part,
          ms: Math.round(performance.now() - started),
        };
      };
      // The plugin aborts a call that ran out of time and goes on without waiting for it to end.
      options?.signal?.addEventListener(
        "abort",
        () => settle({ outcome: "timeout" }),
        { once: true },
      );
      try {
        const value = await generate[method](request, options);
        settle({ outcome: "answer", [valueKey]: valueOf(value) });
        return value;
      } catch (error) {
        settle(
          options?.signal?.aborted
            ? { outcome: "timeout" }
            : { outcome: "error", error_tag: errorTag(error) },
        );
        throw error;
      }
    };
  const wrapped = {
    decisions: wrap(
      "jev",
      "decisions",
      "input_sha256",
      (request) => request.input[0].text,
      (value) => value,
      "result",
    ),
    text: wrap(
      "judge",
      "text",
      "prompt_sha256",
      (request) => request.prompt,
      (value) => value?.text,
      "text",
    ),
  };
  await runCase(item, env, wrapped);
  if (budget.capped) return { capped: true };
  return {
    capped: false,
    line: {
      v: 1,
      id: item.id,
      case_sha256: sha256(stable(item)),
      jev: parts.jev ?? { model: judges.jev, outcome: "skipped" },
      judge: parts.judge ?? { model: judges.judge, outcome: "skipped" },
      recorded_at: new Date().toISOString(),
    },
  };
}
