// Replay fleet state by shelling out to tools/fleet-state.ps1.
// Node child_process (Bun-compatible). Never throws to the caller.

import { spawn } from "child_process"
import { join, resolve } from "path"

export type FleetStateResult =
  | { ok: true; state: unknown }
  | { ok: false; error: string }

function short(msg: string): string {
  return msg.replace(/\s+/g, " ").trim().slice(0, 200)
}

export async function readFleetState(dir?: string): Promise<FleetStateResult> {
  const repoRoot = resolve(import.meta.dir, "..", "..")
  const script = join(repoRoot, "tools", "fleet-state.ps1")
  const args = ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-Json", "-Legacy"]
  if (dir) args.push("-Dir", dir)

  return new Promise<FleetStateResult>((resolveResult) => {
    let stdout = ""
    let stderr = ""
    let settled = false
    let child: ReturnType<typeof spawn>
    try {
      child = spawn("powershell", args, { windowsHide: true } as any)
    } catch (e) {
      resolveResult({ ok: false, error: short((e as Error).message) })
      return
    }

    const timer = setTimeout(() => {
      if (settled) return
      settled = true
      try { child.kill() } catch {}
      resolveResult({ ok: false, error: "timeout after 10s" })
    }, 10000)

    child.stdout?.on("data", (d: Buffer) => { stdout += d.toString() })
    child.stderr?.on("data", (d: Buffer) => { stderr += d.toString() })
    child.on("error", (err: Error) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolveResult({ ok: false, error: short(err.message) })
    })
    child.on("close", (code: number | null) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      if (code !== 0) {
        const msg = stderr.trim() || stdout.trim() || `exit ${code}`
        resolveResult({ ok: false, error: short(msg) })
        return
      }
      try {
        const parsed = JSON.parse(stdout)
        resolveResult({ ok: true, state: parsed })
      } catch (e) {
        resolveResult({ ok: false, error: short(`parse error: ${(e as Error).message}`) })
      }
    })
  })
}
