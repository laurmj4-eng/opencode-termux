// Provider-limit patterns are matched against a rolling terminal buffer that
// also contains normal command output. A bare numeric pattern such as "429"
// would match unrelated numbers ("142935", "127.0.0.1:42999") and trigger a
// false recovery. Numeric-only patterns therefore get word boundaries.
export function normalizeLimitPattern(pattern) {
  const text = String(pattern ?? "");
  if (/^\d+$/.test(text)) return `\\b${text}\\b`;
  return text;
}

export function compileLimitPatterns(patterns) {
  return (patterns ?? []).map((pattern) => new RegExp(normalizeLimitPattern(pattern), "i"));
}
