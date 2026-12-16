import { useEffect, useState, useSyncExternalStore } from "react"
import type { ChatSnapshot, ChatStore } from "../lib/store"

export function useChatStore(store: ChatStore): ChatSnapshot {
  return useSyncExternalStore(store.subscribe, store.getSnapshot, store.getSnapshot)
}

export function useFps(enabled: boolean): number {
  const [fps, setFps] = useState(0)

  useEffect(() => {
    if (!enabled) return
    let frames = 0
    let last = performance.now()
    let raf = 0
    const loop = (now: number) => {
      frames += 1
      const elapsed = now - last
      if (elapsed >= 500) {
        setFps(Math.round((frames * 1000) / elapsed))
        frames = 0
        last = now
      }
      raf = requestAnimationFrame(loop)
    }
    raf = requestAnimationFrame(loop)
    return () => cancelAnimationFrame(raf)
  }, [enabled])

  return fps
}
