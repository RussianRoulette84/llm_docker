// opencode-alerts.js — tells the LLM Docker Companion app (on the Mac) when
// OpenCode finishes a turn or waits for a permission answer. The app shows it
// only when you're not looking at this tab. Same channel as Claude's hooks:
// /usr/local/bin/llm-alert. It also marks the session busy / idle for the
// app's session list and "never sleep" (/usr/local/bin/llm-state), and hands
// over the chat id and context % — OpenCode's own token counts for the last
// answer against the model's context size, the numbers it saves in its
// database. For the side panel's MCP pane it sends the MCP servers and their
// status every 5 minutes, and logs every MCP tool call (server, tool, time)
// to <container>.mcp-calls.jsonl next to the state file. Never breaks
// OpenCode on failure.
import { spawnSync } from "node:child_process"
import { appendFileSync } from "node:fs"

const ALERT = "/usr/local/bin/llm-alert"
const STATE = "/usr/local/bin/llm-state"
let busy = false
let lastMerge = ""
// "provider/model" → context size in tokens, filled once from OpenCode's config.
let contextSizes = null
const MCP_EVERY_MS = 5 * 60 * 1000
const CALLS_LOG = `/root/.llm-docker/state/${process.env.LLM_CONTAINER_NAME ?? "unknown"}.mcp-calls.jsonl`
// MCP tool ids are "<server>_<tool>" (server name with odd characters as "_").
let mcpServers = []
const callStart = new Map()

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

const MCP_STATUS = { connected: "ok", failed: "failed", disabled: "off", needs_auth: "auth", needs_client_registration: "auth" }

async function refreshMcp(client) {
  try {
    const res = await client.mcp.status()
    const list = Object.entries(res?.data ?? {}).map(([name, s]) => ({
      name,
      kind: "local",
      status: MCP_STATUS[s?.status] ?? "failed",
      note: String(s?.error ?? "").slice(0, 120),
    }))
    mcpServers = list.map((m) => m.name.replace(/[^a-zA-Z0-9_-]/g, "_"))
    merge({ mcp: list, mcp_checked: Math.floor(Date.now() / 1000) })
  } catch (e) {
    process.stderr.write(`Error: opencode-alerts: cannot read MCP status: ${e}\n`)
  }
}

function mcpOf(tool) {
  return mcpServers.find((server) => tool.startsWith(`${server}_`))
}

function logCall(tool, callID) {
  const server = mcpOf(tool)
  const started = callStart.get(callID)
  callStart.delete(callID)
  if (!server || !started) return
  const line = { ts: Math.floor(started / 1000), server, tool: tool.slice(server.length + 1), ms: Date.now() - started }
  try {
    appendFileSync(CALLS_LOG, JSON.stringify(line) + "\n")
  } catch (e) {
    process.stderr.write(`Error: opencode-alerts: cannot log MCP call: ${e}\n`)
  }
}

export const AlertsPlugin = async ({ client }) => {
  refreshMcp(client)
  setInterval(() => refreshMcp(client), MCP_EVERY_MS).unref?.()
  return {
    "tool.execute.before": async (input) => {
      if (mcpOf(input?.tool ?? "")) callStart.set(input.callID, Date.now())
    },
    "tool.execute.after": async (input) => {
      logCall(input?.tool ?? "", input?.callID)
    },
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
  }
}
