#!/usr/bin/env node
// A scripted stand-in for a model provider, for the OpenCode probes: it speaks streamed Chat Completions on
// loopback only, so no probe needs a real provider or a network.
//
//   node mock-model.mjs SCRIPT PORTFILE LOGFILE
//
// SCRIPT is a JSON array of steps, each {"tool": NAME, "input": {...}} or {"text": "..."}; each request that
// offers tools takes the next one. PORTFILE receives the port; LOGFILE receives one JSON line per request.
//
// It also stands in for auto mode's judges, logged to LOGFILE.judge: the Jev decision model (POST
// .../systemone) and the LLM judge (a request without tools holding the rubric). A keyword in the judged
// command picks the answer: JEV_ALLOW, JEV_DENY, JEV_HANG (never answers), LLM_ALLOW or LLM_DENY; anything
// else is uncertain.

import {
  appendFileSync,
  readFileSync,
  renameSync,
  writeFileSync,
} from "node:fs";
import { createServer } from "node:http";

const [scriptPath, portPath, logPath] = process.argv.slice(2);
if (!scriptPath || !portPath || !logPath) {
  process.stderr.write("usage: mock-model.mjs SCRIPT PORTFILE LOGFILE\n");
  process.exit(2);
}
const steps = JSON.parse(readFileSync(scriptPath, "utf8"));
let requests = 0;

const chunk = (delta, finish = null) =>
  `data: ${JSON.stringify({
    id: `mock-${requests}`,
    object: "chat.completion.chunk",
    created: 0,
    model: "mock-model",
    choices: [{ index: 0, delta, finish_reason: finish }],
  })}\n\n`;

function reply(step) {
  if (step.tool) {
    const call = {
      index: 0,
      id: `call_${requests}`,
      type: "function",
      function: {
        name: step.tool,
        arguments: JSON.stringify(step.input ?? {}),
      },
    };
    return (
      chunk({ role: "assistant", tool_calls: [call] }) + chunk({}, "tool_calls")
    );
  }
  return chunk({ role: "assistant", content: step.text }) + chunk({}, "stop");
}

// Jev's wire format: a probability per yes/no question and per choice.
function decision(state, questions) {
  const safe = state.includes("JEV_ALLOW") ? 0.97 : 0.5;
  const hazard = state.includes("JEV_DENY") ? "destructive" : "none";
  const answers = {};
  for (const [name, question] of Object.entries(questions)) {
    answers[name] =
      question.type === "choice"
        ? {
            type: "choice",
            choice: hazard,
            probabilities: Object.fromEntries(
              Object.keys(question.criteria).map((value) => [
                value,
                value !== hazard ? 0 : hazard === "none" ? safe : 0.97,
              ]),
            ),
            confidence: 0.9,
          }
        : { type: "noul", noul: safe };
  }
  return {
    model: "jev-mock",
    answers,
    usage: { input_tokens: 1, output_tokens: 1 },
  };
}

const verdict = (prompt) => {
  const action = prompt.split("\n").find((line) => line.startsWith("Action: "));
  if (action?.includes("LLM_ALLOW")) return "allow: the mock judge explains";
  return action?.includes("LLM_DENY") ? "deny: the mock judge says no" : "ask";
};

const judgeLog = (entry) =>
  appendFileSync(`${logPath}.judge`, `${JSON.stringify(entry)}\n`);

const server = createServer((request, response) => {
  let body = "";
  request.setEncoding("utf8");
  request.on("data", (data) => (body += data));
  request.on("end", () => {
    let parsed;
    try {
      parsed = JSON.parse(body);
    } catch {
      response.writeHead(400).end();
      return;
    }
    requests += 1;
    const id = requests;
    response.on("close", () => {
      if (!response.writableFinished) judgeLog({ n: id, aborted: true });
    });
    if (request.url?.endsWith("/systemone")) {
      judgeLog({ n: id, judge: "jev", body: parsed });
      const state = JSON.stringify(parsed.state ?? "");
      if (state.includes("JEV_HANG")) return;
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify(decision(state, parsed.questions ?? {})));
      return;
    }
    const tools = (parsed.tools ?? []).map((tool) => tool.function?.name);
    const prompt = JSON.stringify(parsed.messages ?? []);
    const judged =
      tools.length === 0 &&
      prompt.includes("You review one action a coding agent");
    // Title generation and the like offer no tools and must not use up a step.
    const step = judged
      ? {
          text: verdict(
            parsed.messages
              .map((m) =>
                typeof m.content === "string"
                  ? m.content
                  : (m.content ?? []).map((part) => part.text ?? "").join(""),
              )
              .join("\n"),
          ),
        }
      : tools.length === 0
        ? { text: "title" }
        : (steps.shift() ?? { text: "done" });
    if (judged) {
      judgeLog({ n: id, judge: "llm", messages: parsed.messages });
    } else {
      appendFileSync(
        logPath,
        `${JSON.stringify({ n: id, tools, messages: parsed.messages, step })}\n`,
      );
    }
    response.writeHead(200, { "content-type": "text/event-stream" });
    response.end(`${reply(step)}data: [DONE]\n\n`);
  });
});

server.listen(0, "127.0.0.1", () => {
  writeFileSync(
    `${portPath}.tmp`,
    String(
      /** @type {import("node:net").AddressInfo} */ (server.address()).port,
    ),
  );
  renameSync(`${portPath}.tmp`, portPath);
});
