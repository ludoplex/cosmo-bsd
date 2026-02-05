# Daemon Architecture — UNIX-Native AI

> "This is the way UNIX is supposed to work. Each daemon does one thing.
> They talk through sockets and pipes. The LLM is just another service."

---

## Philosophy

Every AI concept maps to a UNIX daemon. No monolithic frameworks. No LangChain.
No orchestrator god-process. Just daemons, doing one thing well, communicating
through standard UNIX conventions: sockets, pipes, signals, files.

```
Traditional AI Framework          cosmo-bsd
─────────────────────────         ────────────────
LangChain/CrewAI runtime    →    init (PID 1)
LLM API client              →    llmd (llamafile daemon)
Tool/Function calling       →    mcpd (model context protocol daemon)
Agent skills/plugins        →    skilld (skill execution daemon)
Event hooks/triggers        →    hookd (event hook daemon)
Chain-of-thought/ReAct      →    reasond (recursive reasoning daemon)
Multi-agent orchestration   →    agentd (inter-agent communication daemon)
Memory/RAG                  →    memfd (memory/retrieval daemon) [future]
```

---

## The Daemons

### 1. `llmd` — LLM Inference Daemon

The brain. A thin wrapper around llamafile in server mode.

```
/usr/local/sbin/llmd
  └── llamafile --server --port 8081 --host 127.0.0.1
      -m /var/models/default.gguf
      --ctx-size 8192
      --n-gpu-layers 99
```

**Interface**: OpenAI-compatible HTTP API on unix socket or TCP
**Config**: `/etc/llmd.conf`
```
model=/var/models/qwen2.5-7b-instruct.gguf
socket=/var/run/llmd.sock
port=8081
bind=127.0.0.1
ctx_size=8192
gpu_layers=99
threads=4
```

**Signals**:
- `SIGHUP` — Reload config, hot-swap model
- `SIGUSR1` — Dump stats to `/var/log/llmd.stats`
- `SIGTERM` — Graceful shutdown

**Why a wrapper?** Model hot-swap, health checks, queue management,
request prioritization, token budgeting — all without touching llamafile.

---

### 2. `hookd` — Event Hook Daemon

Routes system events to the LLM. Any daemon can fire a hook.

```
/usr/local/sbin/hookd
  ├── listens on /var/run/hookd.sock (UNIX domain socket)
  ├── reads hook definitions from /etc/hookd.d/*.conf
  └── forwards to llmd, routes responses back
```

**Hook definition** (`/etc/hookd.d/syslog-errors.conf`):
```ini
[hook]
name=syslog-errors
trigger=socket        # or: fifo, signal, file-watch, cron
source=/var/run/syslog-hook.sock
prompt=Analyze these syslog errors. Classify severity. Suggest fix.
response=pipe         # or: file, socket, syslog, exec
response_target=/var/run/hookd-responses/syslog-errors.sock
max_tokens=500
priority=normal       # low, normal, high, critical
```

**Hook protocol** (over UNIX socket):
```json
{"hook": "syslog-errors", "data": "Feb 4 17:30:01 kernel: page fault..."}
```

**Response**:
```json
{"hook": "syslog-errors", "response": "Kernel page fault in...", "tokens": 127}
```

**Any daemon hooks the LLM with one line**:
```sh
echo '{"hook":"analyze","data":"'"$LOG_LINE"'"}' | nc -U /var/run/hookd.sock
```

---

### 3. `skilld` — Skill Execution Daemon

Manages and executes agent skills/tools. Each skill is a directory.

```
/usr/local/sbin/skilld
  ├── scans /usr/local/share/skills/
  ├── exposes skill catalog via /var/run/skilld.sock
  └── executes skills in sandboxed jails
```

**Skill format** (KISS-inspired, filesystem-based):
```
/usr/local/share/skills/
├── web-search/
│   ├── SKILL.conf      # metadata, params, description
│   ├── run.sh          # executable (APE binary or script)
│   └── schema.json     # input/output schema
├── file-read/
│   ├── SKILL.conf
│   └── run.sh
└── zoho-crm/
    ├── SKILL.conf
    ├── run.sh
    └── auth.conf       # skill-specific config
```

**SKILL.conf**:
```ini
[skill]
name=web-search
description=Search the web via Brave API
version=1.0
jail=yes              # run in FreeBSD jail
timeout=30
```

**Protocol**: skilld receives tool calls from mcpd, executes the skill
binary/script in a jail, returns output.

---

### 4. `mcpd` — Model Context Protocol Daemon

Translates between the LLM's tool-call requests and skilld. This is what
would otherwise be MCP (Model Context Protocol) — but as a proper daemon.

```
/usr/local/sbin/mcpd
  ├── connects to llmd (for tool-call responses)
  ├── connects to skilld (for tool execution)
  ├── maintains tool registry
  └── handles tool call → execute → result → LLM loop
```

**The tool-call loop**:
```
llmd response: {"tool_call": "web-search", "args": {"query": "..."}}
  → mcpd receives tool call
  → mcpd asks skilld to execute web-search
  → skilld runs web-search/run.sh in jail
  → result returns to mcpd
  → mcpd feeds result back to llmd as tool response
  → llmd continues generation
```

**Config** (`/etc/mcpd.conf`):
```ini
[mcpd]
llm_socket=/var/run/llmd.sock
skill_socket=/var/run/skilld.sock
max_tool_depth=5      # max chained tool calls
timeout=60
log=/var/log/mcpd.log
```

---

### 5. `reasond` — Recursive Reasoning Daemon

Ensures the LLM follows structured reasoning patterns.
Implements: PLAN → IMPLEMENT → VERIFY → REFLECT → REPEAT (max N).

```
/usr/local/sbin/reasond
  ├── intercepts requests to llmd
  ├── injects reasoning prompts
  ├── tracks reasoning depth
  ├── enforces max iterations
  └── validates output quality
```

**How it works**:
1. Agent sends task to reasond
2. reasond wraps it in PLAN prompt, sends to llmd
3. llmd returns plan → reasond evaluates completeness
4. reasond sends IMPLEMENT prompt with plan
5. llmd returns implementation → reasond sends to VERIFY
6. If verification fails → REFLECT → REPEAT (max 5)
7. Final output returned to requesting agent

**Config** (`/etc/reasond.conf`):
```ini
[reasond]
max_iterations=5
pattern=plan-implement-verify-reflect
llm_socket=/var/run/llmd.sock
verify_mode=self      # self, peer, or external
log=/var/log/reasond.log
```

**Protocol** (over UNIX socket):
```json
{
  "task": "Analyze network traffic for anomalies",
  "context": "Last 100 syslog entries attached",
  "depth": "thorough",
  "max_iterations": 3
}
```

---

### 6. `agentd` — Inter-Agent Communication Daemon

Routes messages between agent processes. Each agent is a jail with its own
set of daemons. agentd is the postal service.

```
/usr/local/sbin/agentd
  ├── maintains agent registry
  ├── message queue per agent (filesystem-backed)
  ├── routes messages between agent jails
  └── handles spawn/kill of agent jails
```

**Agent = FreeBSD Jail**:
```
Agent "ops" → jail: cosmo-agent-ops
  ├── /var/agents/ops/inbox/    (message queue, FIFO)
  ├── /var/agents/ops/outbox/   (outbound messages)
  ├── /var/agents/ops/memory/   (persistent memory)
  ├── /var/agents/ops/skills/   (agent-specific skills)
  └── /var/agents/ops/etc/      (agent config)
```

**Message format** (filesystem-based, UNIX-native):
```
/var/agents/ops/inbox/1707091234-from-main-task.json
{
  "from": "main",
  "to": "ops",
  "type": "task",
  "body": "Check Zoho CRM for new leads",
  "reply_to": "/var/agents/main/inbox/"
}
```

**Why filesystem, not network?**
- Works air-gapped (no TCP stack needed for local agents)
- inotify/kqueue for instant delivery
- Natural persistence (survives crashes)
- Easy to inspect, debug, audit (`ls /var/agents/ops/inbox/`)
- UNIX philosophy: everything is a file

---

## Daemon Communication Map

```
                    ┌─────────┐
                    │  hookd  │ ← system events (syslog, cron, file watch)
                    └────┬────┘
                         │ /var/run/hookd.sock
                         ▼
┌─────────┐    ┌─────────────────┐    ┌─────────┐
│ reasond │◄──►│      llmd       │◄──►│  mcpd   │
└─────────┘    │  (llamafile)    │    └────┬────┘
               │  :8081          │         │
               └────────┬────────┘         │
                        │                  ▼
                        │           ┌─────────┐
                        │           │ skilld  │
                        │           └────┬────┘
                        │                │ jail exec
                        ▼                ▼
                   ┌──────────┐    ┌──────────┐
                   │  agentd  │    │  skills/  │
                   └────┬─────┘    └──────────┘
                        │
           ┌────────────┼────────────┐
           ▼            ▼            ▼
      ┌─────────┐ ┌─────────┐ ┌─────────┐
      │ jail:   │ │ jail:   │ │ jail:   │
      │ main    │ │ ops     │ │ cosmo   │
      └─────────┘ └─────────┘ └─────────┘
```

**All communication via UNIX domain sockets or filesystem.**
No HTTP between daemons (except llmd's API, which is localhost-only).

---

## Process Supervision

All daemons managed by runit or s6 (both portable, small C programs):

```
/etc/sv/
├── llmd/
│   ├── run           # #!/bin/sh\nexec llmd -c /etc/llmd.conf
│   └── log/run       # #!/bin/sh\nexec svlogd /var/log/llmd/
├── hookd/
│   ├── run
│   └── log/run
├── skilld/
│   ├── run
│   └── log/run
├── mcpd/
│   ├── run
│   └── log/run
├── reasond/
│   ├── run
│   └── log/run
└── agentd/
    ├── run
    └── log/run
```

**Dependency ordering**: llmd starts first → mcpd + hookd depend on llmd →
skilld independent → reasond depends on llmd → agentd depends on all.

---

## Two Product Tiers

### Tier 1: `cosmo-bsd` (~150MB, 512MB RAM)

```
FreeBSD kernel + APE userland + SSH + redbean
Daemons: none (static system, manual operation)
Use case: Minimal secure server, air-gapped workstation
```

### Tier 2: `cosmo-bsd-ai` (~4-8GB, 4GB+ RAM)

```
Everything in Tier 1 +
  llmd    (llamafile + model)
  hookd   (event routing)
  skilld  (tool execution)
  mcpd    (tool call protocol)
  reasond (structured reasoning)
  agentd  (multi-agent jails)
Use case: AI-native server, SCIF deployment, autonomous operations
```

---

## Configuration Hierarchy

```
/etc/
├── llmd.conf               # LLM config
├── hookd.d/                # Hook definitions
│   ├── syslog-errors.conf
│   ├── network-monitor.conf
│   └── cron-analysis.conf
├── mcpd.conf               # Tool call config
├── skilld.conf              # Skill daemon config
├── reasond.conf             # Reasoning config
├── agentd.conf              # Agent registry
├── agents/                  # Per-agent configs
│   ├── main.conf
│   ├── ops.conf
│   └── cosmo.conf
└── sv/                      # Service supervision
```

---

## UNIX Conventions Honored

| Principle | Implementation |
|-----------|---------------|
| Everything is a file | Agent messages = files, config = files, sockets = files |
| Do one thing well | Each daemon has exactly one job |
| Pipes and filters | Hook responses can chain: `hookd | reasond | agentd` |
| Text streams | JSON over UNIX sockets (structured text) |
| Small, sharp tools | Each daemon is a single APE binary |
| Composition | Daemons compose via standard IPC |
| Silence is golden | Daemons log to svlogd, quiet on stdout unless asked |
| Fail loudly | Non-zero exit + syslog on error |
| Config in /etc | All config files, no database, no registry |
| Logs in /var/log | Per-daemon log directories via svlogd |
| Sockets in /var/run | All IPC sockets in standard location |
| Data in /var | Agent mailboxes, memory, state in /var/agents/ |

---

## Why This Matters

**Traditional AI stack:**
```
Python 3.11 + pip + venv + LangChain + ChromaDB + Redis + Docker + 
Kubernetes + nginx + PostgreSQL + 47 npm packages + ...
→ 2GB+ container, 1000+ dependencies, breaks on updates
```

**cosmo-bsd-ai:**
```
FreeBSD kernel + 7 APE daemons + llamafile + model
→ 4-8GB image, ~30 binaries total, runs from RAM, zero dependencies
```

Each daemon is auditable. Each is replaceable. Each follows 50 years of
proven UNIX conventions. The LLM isn't special — it's just another daemon.

---

*"UNIX was not designed to stop you from doing stupid things, because that
would also stop you from doing clever things." — Doug Gwyn*
