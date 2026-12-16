export interface TokenStats {
  input: number;
  output: number;
  reasoning: number;
  cache?: { read: number; write: number };
  total?: number;
}

export interface ModelRef {
  providerID: string;
  modelID: string;
  variant?: string | null;
}

export interface SessionInfo {
  id: string;
  slug?: string;
  projectID?: string;
  directory?: string;
  path?: string;
  parentID?: string;
  title: string;
  version?: string;
  agent?: string;
  model?: ModelRef;
  cost?: number;
  tokens?: TokenStats;
  summary?: { additions?: number; deletions?: number; files?: number };
  permission?: Array<{ permission: string; pattern: string; action: string }>;
  time: { created: number; updated: number };
}

export interface PartBase {
  id: string;
  sessionID: string;
  messageID: string;
  type: string;
}

export interface TextPart extends PartBase {
  type: "text";
  text: string;
  synthetic?: boolean;
  ignored?: boolean;
  time?: { start?: number; end?: number };
}

export interface ReasoningPart extends PartBase {
  type: "reasoning";
  text: string;
  time: { start: number; end?: number };
}

export interface ToolState {
  status: "pending" | "running" | "completed" | "error" | string;
  input?: Record<string, unknown>;
  output?: string;
  error?: string;
  title?: string;
  metadata?: Record<string, unknown>;
  time?: { start?: number; end?: number };
  raw?: string;
}

export interface ToolPart extends PartBase {
  type: "tool";
  tool: string;
  callID: string;
  state: ToolState;
}

export interface StepPart extends PartBase {
  type: "step-start" | "step-finish";
  reason?: string;
  cost?: number;
  tokens?: TokenStats;
}

export interface FilePart extends PartBase {
  type: "file";
  mime: string;
  filename?: string;
  url: string;
  source?: unknown;
}

export interface PromptFilePart {
  type: "file";
  mime: string;
  filename?: string;
  url: string;
}

export type PromptPart = { type: "text"; text: string } | PromptFilePart

export interface Attachment {
  id: string;
  filename: string;
  mime: string;
  dataUrl: string;
  size: number;
}

export interface UnknownPart extends PartBase {
  type: string;
  [key: string]: unknown;
}

export type Part = TextPart | ReasoningPart | ToolPart | StepPart | FilePart;

export interface MessageError {
  name?: string;
  message?: string;
  data?: unknown;
}

export interface MessageInfo {
  id: string;
  sessionID: string;
  role: "user" | "assistant" | "system" | string;
  time: { created: number; completed?: number };
  parentID?: string;
  agent?: string;
  mode?: string;
  modelID?: string;
  providerID?: string;
  model?: ModelRef;
  cost?: number;
  tokens?: TokenStats;
  finish?: string;
  path?: { cwd?: string; root?: string };
  error?: MessageError;
  summary?: { title?: string; diffs?: unknown[] };
}

export interface MessageEnvelope {
  info: MessageInfo;
  parts: Part[];
}

export interface SessionStatus {
  type: "idle" | "busy" | "retry";
  message?: string;
  attempt?: number;
  next?: number;
}

export interface Todo {
  id?: string;
  content: string;
  status: "pending" | "in_progress" | "completed" | "cancelled";
  priority: "high" | "medium" | "low";
}

export interface McpStatus {
  status:
    | "connected"
    | "disabled"
    | "failed"
    | "needs_auth"
    | "needs_client_registration"
    | string;
  error?: string;
}

export type McpMap = Record<string, McpStatus>;

export interface ModelInfo {
  id: string;
  providerID: string;
  name: string;
  family?: string;
  api?: { id?: string; url?: string; npm?: string };
  capabilities?: {
    temperature?: boolean;
    reasoning?: boolean;
    attachment?: boolean;
    toolcall?: boolean;
    input?: Record<string, boolean>;
    output?: Record<string, boolean>;
    interleaved?: boolean;
  };
  cost?: { input: number; output: number; cache?: { read: number; write: number } };
  limit?: { context: number; output: number };
  status?: string;
  release_date?: string;
  variants?: Record<string, unknown>;
}

export interface ProviderInfo {
  id: string;
  name: string;
  source?: string;
  env?: string[];
  options?: Record<string, unknown>;
  models: Record<string, ModelInfo>;
}

export interface ProviderList {
  all: ProviderInfo[];
  default: Record<string, string>;
  connected: string[];
}

export interface AgentInfo {
  name: string;
  description?: string;
  mode?: "primary" | "subagent" | "all" | string;
  native?: boolean;
  hidden?: boolean | null;
  model?: ModelRef;
  variant?: string | null;
  steps?: number;
  temperature?: number;
  topP?: number;
}

export interface CommandInfo {
  name: string;
  description?: string;
  template?: string;
  source?: string;
  subtask?: boolean;
  hints?: string[];
}

export interface PermissionRequest {
  id: string;
  sessionID: string;
  permission: string;
  patterns?: string[];
  metadata?: Record<string, unknown>;
  always?: string[];
  tool?: { messageID?: string; callID?: string };
}

export interface StreamEnvelope {
  id?: string;
  type: string;
  properties?: Record<string, unknown>;
}

export interface ProjectInfo {
  id: string;
  worktree: string;
  vcs?: string;
  name?: string;
  icon?: { color?: string; override?: string };
  time?: { created: number; updated: number };
}
