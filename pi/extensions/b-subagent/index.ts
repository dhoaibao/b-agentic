// b-agentic's subagent tool for Pi (ADR-058): the entry Pi loads. Every decision lives in core.mjs (plain Node,
// tested without Pi); this file only supplies what needs the Pi packages: the tool, the agent folder, and the session.
import {
  getAgentDir,
  type ExtensionAPI,
} from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { createLimiter, loadConfig, runSubagent, TOOL_NAME } from "./core.mjs";

export default function (pi: ExtensionAPI) {
  // A child never delegates, even if this file were loaded into one.
  if (process.env.PI_SUBAGENT_CHILD === "1") return;
  const configPath = new URL("./config.json", import.meta.url);
  // The one state calls share: how many children run at once.
  let acquire: ReturnType<typeof createLimiter> | undefined;

  pi.registerTool({
    name: TOOL_NAME,
    label: "b-subagent",
    description:
      "Delegate one task to one named agent, which runs in its own Pi process with its own context and tools. " +
      "Returns the agent's final answer. To run agents at the same time, make several calls in one message.",
    parameters: Type.Object({
      agent: Type.String({ description: "Agent profile name" }),
      task: Type.String({ description: "The bounded task for the agent" }),
    }),
    async execute(
      _toolCallId: string,
      params: { agent: string; task: string },
      signal: AbortSignal | undefined,
      onUpdate: ((partial: unknown) => void) | undefined,
      ctx: any,
    ) {
      const config = loadConfig(configPath);
      acquire ??= createLimiter(config.maxConcurrent);
      const result = await runSubagent({
        agent: params.agent,
        task: params.task,
        cwd: ctx.cwd,
        trusted: ctx.isProjectTrusted?.() === true,
        sessionId: ctx.sessionManager.getSessionId(),
        parentModel: ctx.model
          ? `${ctx.model.provider}/${ctx.model.id}`
          : undefined,
        agentDir: getAgentDir(),
        config,
        acquire,
        signal,
        onProgress: (tool: string) =>
          onUpdate?.({
            content: [{ type: "text", text: `${params.agent}: ${tool}` }],
            details: {},
          }),
      });
      return {
        content: [{ type: "text", text: result.text }],
        details: result.details,
      };
    },
  });
}
