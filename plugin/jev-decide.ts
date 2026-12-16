/**
 * jev_decide - native tool that asks Jev (TypeSafe System One) for a
 * calibrated decision from inside an opencode session.
 *
 * Jev is NOT a chat model: it takes a `state` (facts) plus typed questions
 * and returns typed answers (noul / choice / score) with probabilities.
 *
 * Default route: the local dashboard proxy (rotates account keys on 429).
 *   JEV_URL   override endpoint   (default http://127.0.0.1:8099/v1/systemone)
 *   JEV_MODEL override model      (default jev-1.13-free)
 *   JEV_AUTH  override auth value (default "Bearer proxy")
 *
 * Default-persona copy: loaded explicitly by persona/opencode.default.jsonc so the
 * native jev_decide tool is available to web-lead and every worker. The original
 * hacker-persona copy lives at .opencode/plugin/jev-decide.ts.
 */
import { tool } from "@opencode-ai/plugin";

const DEFAULT_URL = "http://127.0.0.1:8099/v1/systemone";
const DEFAULT_MODEL = "jev-1.13-free";
const DEFAULT_AUTH = "Bearer proxy";
const TIMEOUT_MS = 20_000;

// Canonical triage questions used when the caller omits `questions`. Keeping this
// in the tool means every task can satisfy the skill+jev gate with one call:
//   jev_decide({ state: "<raw evidence>" })
const DEFAULT_QUESTIONS = {
  is_real: {
    type: "noul",
    instructions:
      "Does the raw evidence prove a real, reproducible finding (not a guess, placeholder, or blocked probe)?",
  },
  next_step: {
    type: "choice",
    instructions: "What is the highest-value next action?",
    criteria: {
      exploit: "The evidence is sufficient to attempt exploitation now",
      "enumerate-more": "The surface needs more enumeration before exploitation",
      "report-as-is": "The evidence is complete enough to report without further action",
    },
  },
  priority: {
    type: "score",
    instructions: "Rank the next candidate vector by expected impact.",
    criteria: [
      "Low impact or informational",
      "Moderate impact, limited access",
      "High impact, privileged access or sensitive data",
      "Critical impact, full compromise or domain takeover",
    ],
  },
} as const;

type Answer = {
  type?: string;
  noul?: number;
  choice?: string;
  score?: number;
  confidence?: number;
  probabilities?: Record<string, number>;
};

function fmt(id: string, a: Answer): string {
  if (a.type === "noul") return `${id}: noul ${Number(a.noul).toFixed(3)}`;
  if (a.type === "choice") {
    const probs = Object.entries(a.probabilities ?? {})
      .map(([k, v]) => `${k} ${Number(v).toFixed(2)}`)
      .join(", ");
    return `${id}: choice ${a.choice} (${probs}) conf ${Number(a.confidence).toFixed(2)}`;
  }
  if (a.type === "score") {
    const probs = Object.entries(a.probabilities ?? {})
      .map(([k, v]) => `${k} ${Number(v).toFixed(2)}`)
      .join(", ");
    return `${id}: score ${Number(a.score).toFixed(2)} (${probs}) conf ${Number(a.confidence).toFixed(2)}`;
  }
  return `${id}: ${JSON.stringify(a)}`;
}

export default async function () {
  return {
    tool: {
      jev_decide: tool({
        description:
          "Ask Jev (TypeSafe System One) for a calibrated decision. Give a state (facts) and a map of " +
          "typed questions - noul (yes/no probability), choice (pick from options you define), score " +
          "(rate on ordered levels) - and get typed answers with probabilities and confidence. Batch all " +
          "questions into one call. Use for classification, routing, risk scoring, yes/no screening, triage. " +
          "Not for writing, code, or open-ended reasoning.",
        args: {
          state: tool.schema
            .string()
            .describe("Facts to judge, as text. Redact secrets before sending."),
          questions: tool.schema
            .string()
            .optional()
            .describe(
              'Optional JSON object string: {"<id>": {"type":"noul"|"choice"|"score","instructions":"...","criteria":{...}|[...]}. ' +
                "choice needs a {option: description} map; score needs an ordered array of >=2 levels. " +
                "Omit to use the canonical triage questions (is_real, next_step, priority).",
            ),
          model: tool.schema
            .string()
            .optional()
            .describe(`Model id. Default ${DEFAULT_MODEL}.`),
          raw: tool.schema
            .boolean()
            .optional()
            .describe("Append the full JSON answers."),
        },
        async execute(args: { state: string; questions?: string; model?: string; raw?: boolean }) {
          let questions: Record<string, unknown>;
          try {
            questions = args.questions
              ? (JSON.parse(args.questions) as Record<string, unknown>)
              : (DEFAULT_QUESTIONS as unknown as Record<string, unknown>);
          } catch (e) {
            return `Jev failed: questions is not valid JSON: ${(e as Error).message}`;
          }

          const endpoint = process.env.JEV_URL || DEFAULT_URL;
          const auth = process.env.JEV_AUTH || DEFAULT_AUTH;
          const model = args.model || process.env.JEV_MODEL || DEFAULT_MODEL;

          let res: Response;
          try {
            res = await fetch(endpoint, {
              method: "POST",
              headers: { "content-type": "application/json", authorization: auth },
              body: JSON.stringify({ model, state: args.state, questions }),
              signal: AbortSignal.timeout(TIMEOUT_MS),
            });
          } catch (e) {
            return `Jev failed: ${(e as Error).message}`;
          }

          if (!res.ok) {
            let body = "";
            try {
              body = (await res.text()).slice(0, 300);
            } catch {
              /* ignore */
            }
            const hint = res.status === 429 ? " (Zen rate limit / pool exhausted)" : "";
            return `Jev failed: HTTP ${res.status} from ${endpoint}${body ? ` body=${body}` : ""}${hint}`;
          }

          const data = (await res.json()) as {
            model?: string;
            answers?: Record<string, Answer>;
            usage?: { input_tokens?: number; output_tokens?: number };
          };

          const lines = [`Jev ${data.model ?? model}`];
          for (const [id, a] of Object.entries(data.answers ?? {})) lines.push(fmt(id, a));
          if (args.raw) lines.push("", JSON.stringify(data.answers ?? {}, null, 2));
          if (data.usage) {
            lines.push(
              `usage input=${data.usage.input_tokens ?? "?"} output=${data.usage.output_tokens ?? "?"}`,
            );
          }
          return lines.join("\n");
        },
      }),
    },
  };
}
