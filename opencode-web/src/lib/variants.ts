export type VariantMap = Record<string, unknown> | null | undefined;

export interface VariantOption {
  value: string | null;
  label: string;
}

export const VARIANT_ORDER = [
  "none",
  "minimal",
  "low",
  "medium",
  "high",
  "xhigh",
  "max",
] as const;

const ORDER_RANK: Record<string, number> = {};
VARIANT_ORDER.forEach((key, index) => {
  ORDER_RANK[key] = index;
});

export function variantKeys(variants: VariantMap): string[] {
  if (!variants || typeof variants !== "object") return [];
  const keys = Object.keys(variants);
  const seen = new Set<string>();
  const unique: string[] = [];
  for (const key of keys) {
    const lower = key.toLowerCase();
    if (seen.has(lower)) continue;
    seen.add(lower);
    unique.push(key);
  }
  const rank = (key: string): number => {
    const hit = ORDER_RANK[key.toLowerCase()];
    return hit === undefined ? VARIANT_ORDER.length : hit;
  };
  return unique.sort((a, b) => {
    const ra = rank(a);
    const rb = rank(b);
    if (ra !== rb) return ra - rb;
    const la = a.toLowerCase();
    const lb = b.toLowerCase();
    if (la !== lb) return la < lb ? -1 : 1;
    return 0;
  });
}

export function variantLabel(key: string): string {
  if (!key) return "Default";
  const lower = key.toLowerCase();
  switch (lower) {
    case "none":
      return "None";
    case "minimal":
      return "Minimal";
    case "low":
      return "Low";
    case "medium":
      return "Medium";
    case "high":
      return "High";
    case "xhigh":
      return "xHigh";
    case "max":
      return "Max";
    default:
      return key.charAt(0).toUpperCase() + key.slice(1);
  }
}

export function resolveVariant(
  current: string | null | undefined,
  variants: VariantMap,
): string | null {
  if (!current) return null;
  const keys = variantKeys(variants);
  const lower = current.toLowerCase();
  for (const key of keys) {
    if (key.toLowerCase() === lower) return key;
  }
  return null;
}

export function variantOptions(variants: VariantMap): VariantOption[] {
  const options: VariantOption[] = [{ value: null, label: "Default" }];
  for (const key of variantKeys(variants)) {
    options.push({ value: key, label: variantLabel(key) });
  }
  return options;
}
