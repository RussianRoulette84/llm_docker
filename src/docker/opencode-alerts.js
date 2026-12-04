// opencode-alerts.js — tells the LLM Docker Companion app (on the Mac) when
// OpenCode finishes a turn or waits for a permission answer. The app shows it
// only when you're not looking at this tab. Same channel as Claude's hooks:
// /usr/local/bin/llm-alert. It also marks the session busy / idle for the
// app's session list and "never sleep" (/usr/local/bin/llm-state), and hands
// over the chat id and context % — OpenCode's own token counts for the last
// answer against the model's context size, the numbers it saves in its
// database. Never breaks OpenCode on failure.
import { spawnSync } from "node:child_process"

const ALERT = "/usr/local/bin/llm-alert"
const STATE = "/usr/local/bin/llm-state"
let busy = false
let lastMerge = ""
// "provider/model" → context size in tokens, filled once from OpenCode's config.
let contextSizes = null

function alert(kind, message = "") {
  try {
    spawnSync(ALERT, [kind, message], { stdio: ["ignore", "ignore", "inherit"], timeout: 5000 })
  } catch {
    // alerts are best-effort; OpenCode must keep running
  }
}

function state(next) {
  if (next === busy) return
  busy = next
  try {
    spawnSync(STATE, [next ? "busy" : "idle"], { stdio: ["ignore", "ignore", "inherit"], timeout: 5000 })
  } catch {
    // state is best-effort; OpenCode must keep running
  }
}

function merge(fields) {
  const json = JSON.stringify(fields)
  if (json === lastMerge) return
  lastMerge = json
  try {
    spawnSync(STATE, ["merge"], { input: json, stdio: ["pipe", "ignore", "inherit"], timeout: 5000 })
  } catch {
    // state is best-effort; OpenCode must keep running
  }
}

async function loadContextSizes(client) {
  const sizes = {}
  try {
    const res = await client.config.providers()
    for (const provider of res?.data?.providers ?? []) {
      for (const [id, model] of Object.entries(provider.models ?? {})) {
        const size = model?.limit?.context
        if (size) sizes[`${provider.id}/${id}`] = size
      }
    }
  } catch (e) {
    process.stderr.write(`Error: opencode-alerts: cannot read model context sizes: ${e}\n`)
  }
  return sizes
}

// An assistant message carries its token counts: everything sent in (fresh
// + cached) plus what came out is what the context holds now.
async function contextFromMessage(client, info) {
  if (info?.role !== "assistant" || !info.tokens) return
  contextSizes ??= await loadContextSizes(client)
  const t = info.tokens
  const used = (t.input ?? 0) + (t.output ?? 0) + (t.reasoning ?? 0) + (t.cache?.read ?? 0) + (t.cache?.write ?? 0)
  const size = contextSizes[`${info.providerID}/${info.modelID}`]
  if (!used || !size) return
  merge({ chat_id: info.sessionID, model: info.modelID, ctx_pct: Math.round((used / size) * 100) })
}

export const AlertsPlugin = async ({ client }) => ({
  event: async ({ event }) => {
    const type = event?.type ?? ""
    // session.status (busy / idle / retry) and session.idle can both arrive
    // for one turn end; state() ignores repeats.
    if (type === "message.updated") {
      await contextFromMessage(client, event?.properties?.info)
    } else if (type === "session.status") {
      const status = event?.properties?.status?.type
      if (status === "busy" || status === "retry") state(true)
      else if (status === "idle") state(false)
    } else if (type === "session.idle") {
      state(false)
      alert("finished")
    } else if (type === "permission.updated" || type === "permission.asked") {
      const p = event?.properties ?? {}
      state(false)
      alert("needs_you", p.title ?? p.message ?? "")
    }
  },
})
