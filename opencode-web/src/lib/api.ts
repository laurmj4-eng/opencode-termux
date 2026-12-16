import type {
  AgentInfo,
  CommandInfo,
  McpMap,
  MessageEnvelope,
  ProjectInfo,
  PromptPart,
  ProviderInfo,
  ProviderList,
  SessionInfo,
  SessionStatus,
  Todo,
} from "./types";

const REQUEST_TIMEOUT_MS = 30000;

export function resolveBaseUrl(): string {
  const fromEnv = import.meta.env.VITE_OPENCODE_URL;
  if (typeof fromEnv === "string" && fromEnv.length > 0) {
    return fromEnv;
  }
  const globalBase = (globalThis as { __OPENCODE_BASE__?: string }).__OPENCODE_BASE__;
  if (typeof globalBase === "string" && globalBase.length > 0) {
    return globalBase;
  }
  return "";
}

export class ApiError extends Error {
  readonly status: number;
  readonly body: string;

  constructor(status: number, statusText: string, body: string) {
    super(`HTTP ${status} ${statusText}`);
    this.name = "ApiError";
    this.status = status;
    this.body = body;
  }
}

export interface ApiClient {
  listSessions(limit?: number): Promise<SessionInfo[]>;
  listStatuses(): Promise<Record<string, SessionStatus>>;
  getMessages(sessionID: string, limit?: number): Promise<MessageEnvelope[]>;
  createSession(input?: { agent?: string; model?: { id: string; providerID: string; variant?: string }; title?: string }): Promise<SessionInfo>;
  promptAsync(sessionID: string, input: { parts: PromptPart[]; model?: { providerID: string; modelID: string }; agent?: string; variant?: string }): Promise<void>;
  runCommand(sessionID: string, input: { command: string; arguments?: string; agent?: string; model?: { providerID: string; modelID: string }; variant?: string }): Promise<void>;
  abort(sessionID: string): Promise<void>;
  listTodos(sessionID: string): Promise<Todo[]>;
  listMcp(): Promise<McpMap>;
  connectMcp(name: string): Promise<void>;
  disconnectMcp(name: string): Promise<void>;
  listAgents(): Promise<AgentInfo[]>;
  listCommands(): Promise<CommandInfo[]>;
  listProviders(): Promise<ProviderInfo[]>;
  replyPermission(sessionID: string, permissionID: string, response: "once" | "always" | "reject"): Promise<void>;
  setDirectory(dir: string | null): void;
  getDirectory(): string | null;
  listProjects(): Promise<ProjectInfo[]>;
  health(): Promise<boolean>;
}

interface RequestOptions {
  method?: string;
  body?: unknown;
  query?: Record<string, string | number | undefined>;
}

function buildUrl(baseUrl: string, path: string, query?: Record<string, string | number | undefined>): string {
  const normalizedBase = baseUrl.replace(/\/+$/, "");
  const params = new URLSearchParams();
  if (query) {
    for (const key of Object.keys(query)) {
      const value = query[key];
      if (value !== undefined) {
        params.append(key, String(value));
      }
    }
  }
  const queryString = params.toString();
  const suffix = queryString.length > 0 ? `?${queryString}` : "";
  return `${normalizedBase}${path}${suffix}`;
}

export function modelKey(providerID: string, modelID: string): string {
  return `${providerID}/${modelID}`;
}

export function parseModelKey(key: string): { providerID: string; modelID: string } {
  const slash = key.indexOf("/");
  const providerID = slash === -1 ? "" : key.slice(0, slash);
  const modelID = slash === -1 ? "" : key.slice(slash + 1);
  if (providerID.length === 0 || modelID.length === 0) {
    throw new Error("invalid model key");
  }
  return { providerID, modelID };
}

class ApiClientImpl implements ApiClient {
  private baseUrl: string;
  private directory: string | null = null;

  constructor(baseUrl?: string) {
    this.baseUrl = baseUrl ?? resolveBaseUrl();
  }

  private async request<T>(path: string, init: RequestOptions = {}): Promise<T> {
    const query: Record<string, string | number | undefined> = { ...init.query };
    if (this.directory && query.directory === undefined) {
      query.directory = this.directory;
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
    const url = buildUrl(this.baseUrl, path, query);
    try {
      const response = await fetch(url, {
        method: init.method ?? "GET",
        headers: {
          Accept: "application/json",
          ...(init.body === undefined ? {} : { "Content-Type": "application/json" }),
        },
        body: init.body === undefined ? undefined : JSON.stringify(init.body),
        redirect: "follow",
        cache: "no-store",
        signal: controller.signal,
      });
      if (response.status === 204) {
        return undefined as T;
      }
      if (!response.ok) {
        const raw = await response.text();
        throw new ApiError(response.status, response.statusText, raw);
      }
      const contentType = response.headers.get("content-type") ?? "";
      const rawBody = await response.text();
      if (contentType.includes("application/json") && rawBody.length > 0) {
        return JSON.parse(rawBody) as T;
      }
      return undefined as T;
    } finally {
      clearTimeout(timer);
    }
  }

  async listSessions(limit?: number): Promise<SessionInfo[]> {
    return this.request<SessionInfo[]>("/session", { query: limit === undefined ? undefined : { limit } });
  }

  async listStatuses(): Promise<Record<string, SessionStatus>> {
    return this.request<Record<string, SessionStatus>>("/session/status");
  }

  async getMessages(sessionID: string, limit?: number): Promise<MessageEnvelope[]> {
    return this.request<MessageEnvelope[]>(`/session/${encodeURIComponent(sessionID)}/message`, { query: limit === undefined ? undefined : { limit } });
  }

  async createSession(input?: { agent?: string; model?: { id: string; providerID: string; variant?: string }; title?: string }): Promise<SessionInfo> {
    return this.request<SessionInfo>("/session", { method: "POST", body: input });
  }

  async promptAsync(sessionID: string, input: { parts: PromptPart[]; model?: { providerID: string; modelID: string }; agent?: string; variant?: string }): Promise<void> {
    return this.request<void>(`/session/${encodeURIComponent(sessionID)}/prompt_async`, { method: "POST", body: input });
  }

  async runCommand(sessionID: string, input: { command: string; arguments?: string; agent?: string; model?: { providerID: string; modelID: string }; variant?: string }): Promise<void> {
    return this.request<void>(`/session/${encodeURIComponent(sessionID)}/command`, { method: "POST", body: input });
  }

  async abort(sessionID: string): Promise<void> {
    return this.request<void>(`/session/${encodeURIComponent(sessionID)}/abort`, { method: "POST" });
  }

  async listTodos(sessionID: string): Promise<Todo[]> {
    return this.request<Todo[]>(`/session/${encodeURIComponent(sessionID)}/todo`);
  }

  async listMcp(): Promise<McpMap> {
    return this.request<McpMap>("/mcp");
  }

  async connectMcp(name: string): Promise<void> {
    return this.request<void>(`/mcp/${encodeURIComponent(name)}/connect`, { method: "POST" });
  }

  async disconnectMcp(name: string): Promise<void> {
    return this.request<void>(`/mcp/${encodeURIComponent(name)}/disconnect`, { method: "POST" });
  }

  async listAgents(): Promise<AgentInfo[]> {
    return this.request<AgentInfo[]>("/agent");
  }

  async listCommands(): Promise<CommandInfo[]> {
    return this.request<CommandInfo[]>("/command");
  }

  async listProviders(): Promise<ProviderInfo[]> {
    const payload = await this.request<ProviderList | ProviderInfo[]>("/provider");
    if (Array.isArray(payload)) {
      return payload;
    }
    return Array.isArray(payload?.all) ? payload.all : [];
  }

  async replyPermission(sessionID: string, permissionID: string, response: "once" | "always" | "reject"): Promise<void> {
    return this.request<void>(`/session/${encodeURIComponent(sessionID)}/permissions/${encodeURIComponent(permissionID)}`, { method: "POST", body: { response } });
  }

  async listProjects(): Promise<ProjectInfo[]> {
    return this.request<ProjectInfo[]>("/project");
  }

  setDirectory(dir: string | null): void {
    this.directory = dir;
  }

  getDirectory(): string | null {
    return this.directory;
  }

  async health(): Promise<boolean> {
    try {
      await this.listSessions(1);
      return true;
    } catch {
      return false;
    }
  }
}

export function createApiClient(baseUrl?: string): ApiClient {
  return new ApiClientImpl(baseUrl);
}