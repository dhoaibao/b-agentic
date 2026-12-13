// The b-agentic OpenCode plugin. A plain object needs no OpenCode package import; OpenCode loads this
// folder from its configuration's plugins/.
import { register } from "./plugin-guard.mjs";

export default {
  id: "b-agentic",
  setup: (ctx: unknown) => register(ctx),
};
