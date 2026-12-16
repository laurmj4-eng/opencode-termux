export function resolveUpstreamBase(subPath: string, opencodeBase: string, jevBase: string): string {
  const open = opencodeBase.replace(/\/+$/, "")
  const jev = jevBase.replace(/\/+$/, "")
  if (subPath === "systemone" || subPath.startsWith("systemone/")) {
    return jev
  }
  return open
}
