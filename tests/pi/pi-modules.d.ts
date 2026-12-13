// Type-check-only declarations for the Pi packages that Pi supplies at run time and
// this repository does not install. Each names only what the sources import, typed any.
declare module "@earendil-works/pi-coding-agent" {
  export const VERSION: string;
  export type ExtensionAPI = any;
  export function getAgentDir(): string;
}
declare module "@earendil-works/pi-ai/compat" {
  export type Api = any;
  export type AssistantMessage = any;
  export type AssistantMessageEventStream = any;
  export type Model<T> = any;
  export type SimpleStreamOptions = any;
  export type TranscriptContext = any;
  export function createAssistantMessageEventStream(): any;
}
declare module "typebox" {
  export const Type: any;
}
