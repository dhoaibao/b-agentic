#!/usr/bin/env node
// A scripted stand-in for a model provider, for the OpenCode probes: it speaks streamed Chat Completions on
// loopback only, so no probe needs a real provider or a network.
//
//   node mock-model.mjs SCRIPT PORTFILE LOGFILE
//
// SCRIPT is a JSON array of steps, each {"tool": NAME, "input": {...}} or {"text": "..."}; each request that
// offers tools takes the next one. PORTFILE receives the port; LOGFILE receives one JSON line per request.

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
    const tools = (parsed.tools ?? []).map((tool) => tool.function?.name);
    // Title generation and the like offer no tools and must not use up a step.
    const step =
      tools.length === 0
        ? { text: "title" }
        : (steps.shift() ?? { text: "done" });
    appendFileSync(
      logPath,
      `${JSON.stringify({ n: requests, tools, messages: parsed.messages, step })}\n`,
    );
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
