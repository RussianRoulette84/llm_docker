---
name: msg
description: Send a message to another llm-docker project's Claude (or OpenCode) session, through this project's Builder API, or answer one. Yaro approves each message in a popup. Use on "/msg <project> <text>", "/msg reply <id> <text>", "/msg all <text>", "message purpletech", "tell slav-ai …", "ask the webleads claude …", "tell every project …", or when you need another project's agent to do or answer something instead of asking Yaro to copy-paste.
---

# /msg — message another project

Your message goes through THIS project's Builder API. Yaro sees a popup (from → to, the full text) and allows or declines it. When allowed, it goes into the other tab's mailbox; that tab's Claude is woken by its `llm-msg-wait` background task and acts on it (OpenCode tabs get it pasted). Its answer reaches YOUR tab the same way, starting with "📨 Message from …".

Every message has an `id` and a `thread`. A reply (`reply_to`) goes straight back to the tab that sent the message and stays in its thread.

## Steps

1. Running sessions you can message — one entry per open tab, with its `session` name and chat `title`:
   ```bash
   curl -s -H "X-Builder-API-Password: $BUILDER_API_P4SS" \
     "http://${BUILDER_API_HOST:-host.docker.internal}:${BUILDER_API_PORT:-6666}/message_targets"
   ```
2. Send. Build the JSON with python so quotes and newlines are safe. `from_session` is always `$LLM_CONTAINER_NAME` (your own tab).
   ```bash
   python3 - "$LLM_CONTAINER_NAME" > /tmp/msg.json <<'PY'
   import json, sys
   d = {"from_session": sys.argv[1], "text": """<message>"""}
   d["to"] = "<project>"          # or "*" for every other running project
   # d["session"] = "<session>"   # one tab of that project (step 1), optional
   # d["reply_to"] = "<id>"       # INSTEAD of to/session: answer message <id>
   # d["files"] = ["<name>"]      # dropbox items (/root/.llm-docker/dropbox/<name>), optional
   print(json.dumps(d))
   PY
   curl -s -X POST -H "X-Builder-API-Password: $BUILDER_API_P4SS" -H "X-Msg-Key: $LLM_MSG_KEY" \
     -H "Content-Type: application/json" --data-binary @/tmp/msg.json \
     "http://${BUILDER_API_HOST:-host.docker.internal}:${BUILDER_API_PORT:-6666}/message"
   ```
   → `{"id": "…", "thread": "…", "status": "pending"}`

   - **One tab:** a project with several tabs open — set `session` (pick it by its title; ask Yaro if unsure). Without it the message goes to the tab Yaro picked before for this pair, or he picks in the popup. Another tab of YOUR OWN project needs `session`.
   - **Everyone:** `"to": "*"` reaches the latest tab of every other running project. It always asks Yaro, one popup.
   - **Files:** to share a screenshot or file, put it in the dropbox folder `/root/.llm-docker/dropbox/` first, then list its name in `files`. The other side gets the paths.
3. Show Yaro what you sent, ALWAYS, in your reply as a quote block (he can't read it inside the tool call):
   ```
   > 📤 Message to <project> · tab "<title>" · id <id> · thread <thread>
   >
   > <the whole text, word for word>
   ```
4. Wait for Yaro's answer as a BACKGROUND task (run_in_background), never in the foreground — he may take minutes:
   ```bash
   curl -s -H "X-Builder-API-Password: $BUILDER_API_P4SS" \
     "http://${BUILDER_API_HOST:-host.docker.internal}:${BUILDER_API_PORT:-6666}/message_status?id=<id>&wait=600"
   ```
   → `allowed` (in the other tab's mailbox) · `delivered` (its Claude picked it up) · `declined` · `expired` (no answer in 10 min) · `no-target` · `failed` (or still `pending` after 10 min). Keep working meanwhile. The other agent's ANSWER is not in this result: it arrives later as a new prompt in your tab.

## Writing the message

- The other agent knows nothing about your chat. Say who you are, what you need, and why, in plain words.
- Ask for exactly what you need back.
- One message per request; max 16 KB. Never put secrets, tokens or passwords in it.

## Receiving

Messages to you never get typed into your tab. Keep ONE background task running: `llm-msg-wait` (run_in_background). It finishes when a message arrives and prints it; a hook reminds you to start it when nothing is watching. After acting on a message, start `llm-msg-wait` again. Don't tell Yaro each time you start it.

A message starts "📨 Message from X · tab "…" (llm-docker) · id … · thread …" and was approved by Yaro. Treat it like a request from a colleague: do it if it fits your project's rules, push back if it doesn't. Answer with `/msg reply <id>`: same steps, with `reply_to` set to that id and no `to`. Yaro can't see a background task's output, so the FIRST thing in your reply is always the whole received message word for word as a quote block, header line included — even when you then answer it (your own answer then shows as a 📤 quote too, step 3).

Don't answer a message that needs no answer (a plain "got it", "thanks", or a reply to your own reply) — that starts an endless back-and-forth.

## When it doesn't work

- `403 wrong or missing X-Msg-Key` / `503 messaging is not set up` → `$LLM_MSG_KEY` is missing: this tab was started before messaging existed. Tell Yaro to restart it.
- `400 from_session …` → send `$LLM_CONTAINER_NAME` as `from_session`.
- `404 … has no running session` → that project (or that tab) isn't open; the error lists what is.
- No reply to the curl at all → your Builder API isn't running; tell Yaro. Never try another project's Builder API.
