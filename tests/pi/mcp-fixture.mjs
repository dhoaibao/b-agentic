// A minimal stdio MCP server for tests/pi/spike.sh: one `echo` tool that returns a fixed marker, Node built-ins
// only. `--delay-ms N` holds back the initialize reply, so the server is still connecting when an agent starts
// (docs/specs/pi-subagents-mcp-wait.md).
import { createInterface } from "node:readline";

const at = process.argv.indexOf("--delay-ms");
const delayMs = at < 0 ? 0 : Number(process.argv[at + 1]);

/** @param {unknown} id @param {Record<string, unknown>} body */
const send = (id, body) => {
  process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id, ...body })}\n`);
};

createInterface({ input: process.stdin }).on("line", (line) => {
  if (!line.trim()) return;
  const { id, method, params } = JSON.parse(line);
  // Notifications carry no id and get no reply.
  if (id === undefined) return;
  if (method === "initialize") {
    setTimeout(() => {
      send(id, {
        result: {
          protocolVersion: params.protocolVersion,
          capabilities: { tools: {} },
          serverInfo: { name: "spike", version: "1.0.0" },
        },
      });
    }, delayMs);
  } else if (method === "tools/list") {
    const tool = {
      name: "echo",
      description: "Return the spike marker.",
      inputSchema: { type: "object", properties: {} },
    };
    send(id, { result: { tools: [tool] } });
  } else if (method === "tools/call") {
    send(id, {
      result: { content: [{ type: "text", text: "spike-mcp-echo-ok" }] },
    });
  } else if (method === "ping") {
    send(id, { result: {} });
  } else {
    send(id, { error: { code: -32601, message: `no method ${method}` } });
  }
});
