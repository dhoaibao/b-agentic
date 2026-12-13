// b-agentic's subagent tool for Pi (ADR-058): the entry Pi loads. Every decision lives in core.mjs (plain Node,
// tested without Pi); this file only supplies what needs the Pi packages: the tool, the agent folder, the session,
// how a later message reaches it, and the installed snapshot helper.
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import {
  getAgentDir,
  type ExtensionAPI,
} from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import {
  closeChildren,
  createChildren,
  createLimiter,
  loadConfig,
  pruneChildren,
  runSubagent,
  TOOL_NAME,
} from "./core.mjs";

export default function (pi: ExtensionAPI) {
  // A child never delegates, even if this file were loaded into one.
  if (process.env.PI_SUBAGENT_CHILD === "1") return;
  const configPath = new URL("./config.json", import.meta.url);
  // What calls share: how many children run at once, and this session's background and resumable children.
  let acquire: ReturnType<typeof createLimiter> | undefined;
  let children = createChildren(getAgentDir());

  // The tree's identity, or undefined when the snapshot cannot cover it.
  const fingerprint = async (cwd: string) => {
    const helper = join(
      getAgentDir(),
      "b-agentic",
      "bin",
      "b-candidate-snapshot.mjs",
    );
    const { computeSnapshot } = await import(pathToFileURL(helper).href);
    const report = await computeSnapshot(cwd);
    return report.complete ? report.fingerprint : undefined;
  };

  pi.on("session_start", () => {
    try {
      pruneChildren(children);
    } catch {
      // Stale folders are only tidiness; a session must still start.
    }
  });
  pi.on("session_shutdown", async (_event: unknown, ctx: any) => {
    const ending = children;
    children = createChildren(getAgentDir());
    await closeChildren(ending, ctx.sessionManager.getSessionId());
  });

  pi.registerTool({
    name: TOOL_NAME,
    label: "b-subagent",
    description:
      "Delegate one task to one named agent, which runs in its own Pi process with its own context and tools. " +
      "Returns the agent's final answer. To run agents at the same time, make several calls in one message. " +
      "For independent read-only work you can go on without, background: true returns an id at once and the answer " +
      "arrives later as a message. resume: id continues such a child, only to follow up on the same work.",
    parameters: Type.Object({
      agent: Type.String({ description: "Agent profile name" }),
      task: Type.String({ description: "The bounded task for the agent" }),
      background: Type.Optional(
        Type.Boolean({
          description:
            "Return at once; read-only agents, interactive or RPC only",
        }),
      ),
      resume: Type.Optional(
        Type.String({ description: "Id of a finished child to continue" }),
      ),
    }),
    async execute(
      _toolCallId: string,
      params: {
        agent: string;
        task: string;
        background?: boolean;
        resume?: string;
      },
      signal: AbortSignal | undefined,
      onUpdate: ((partial: unknown) => void) | undefined,
      ctx: any,
    ) {
      const config = loadConfig(configPath);
      acquire ??= createLimiter(config.maxConcurrent);
      const result = await runSubagent({
        agent: params.agent,
        task: params.task,
        background: params.background,
        resume: params.resume || undefined,
        mode: ctx.mode,
        children,
        send: (message: unknown, options: unknown) =>
          pi.sendMessage(message, options),
        fingerprint,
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
