import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

const prefixes = [
  "/session",
  "/api",
  "/mcp",
  "/event",
  "/provider",
  "/agent",
  "/command",
  "/skill",
  "/permission",
  "/question",
  "/config",
  "/global",
  "/lsp",
  "/vcs",
  "/path",
  "/project",
  "/file",
  "/find",
  "/tui",
  "/log",
  "/formatter",
  "/sync",
  "/experimental",
  "/instance",
];

const UPSTREAM =
  (globalThis as { process?: { env?: Record<string, string | undefined> } }).process?.env?.UPSTREAM ||
  "http://127.0.0.1:4096";
const proxy: Record<string, { target: string; changeOrigin: boolean }> = {};
for (const p of prefixes) {
  proxy[p] = { target: UPSTREAM, changeOrigin: false };
}

export default defineConfig({
  plugins: [react()],
  optimizeDeps: {
    // lucide-react 0.545.0 ships zero-byte source maps; the dep optimizer
    // chokes on them, so let the browser load the ESM modules directly.
    exclude: ["lucide-react"],
  },
  server: {
    port: 5173,
    strictPort: true,
    host: "127.0.0.1",
    proxy,
  },
  build: {
    outDir: "dist",
    target: "es2022",
    sourcemap: false,
  },
});
