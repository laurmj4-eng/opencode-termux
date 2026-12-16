import { StrictMode } from "react"
import { createRoot } from "react-dom/client"
import { App } from "./App"
import { createApiClient } from "./lib/api"
import { createEventStream } from "./lib/sse"
import { createChatStore } from "./lib/store"
import "./styles/tokens.css"
import "./styles/app.css"

const api = createApiClient()
const stream = createEventStream()
const store = createChatStore({ api, stream })

void store.init()

window.addEventListener("pagehide", () => store.destroy())

const root = document.getElementById("root")
if (!root) throw new Error("root element missing")

createRoot(root).render(
  <StrictMode>
    <App store={store} />
  </StrictMode>,
)
