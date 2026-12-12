# NanoClaw — Optional Mnemon Persistent Memory

This is the repository's single self-hosted [NanoClaw](https://github.com/nanocoai/nanoclaw) environment. It defaults to [mnemon](https://github.com/mnemon-dev/mnemon), which adds persistent cross-session graph memory in each agent sandbox. Set `NANOCLAW_SETUP=plain` in `.env` for a plain NanoClaw agent image instead. The Mnemon profile also provides optional Ollama embeddings, wiki scaffolding, and agent-side media transcription tools; plain mode omits those Mnemon-specific additions. Want a chat UI for Ollama? See the standalone `chat-frontends` environment.

**Not sure what "persistent graph memory" actually means in practice?** [`MEMORY-EXPLAINED.md`](./MEMORY-EXPLAINED.md) follows one chat message from arrival to reply — every point mnemon touches it, why it fades over time, and what the retrieval jargon means. It covers the proposed OKF graph wiki the same way, for contrast. Start there if the rest of this README assumes more than you'd like.

**Credit**: the Mnemon profile follows the architecture described in a public gist by GitHub user [VivianBalakrishnan](https://gist.github.com/VivianBalakrishnan/a7d4eec3833baee4971a0ee54b08f322). **See [`GIST-PARITY.md`](./GIST-PARITY.md)** for its implementation analysis — that document now compares this environment against *two* gists by the same author, the one this environment follows and a later "OKF Graph Wiki" spec kept purely as a reference point — and **[`MANUAL-STEPS.md`](./MANUAL-STEPS.md)** for the supported manual equivalent.

---

## Setup profiles and migration

| `.env` setting | Result |
|---|---|
| `NANOCLAW_SETUP=mnemon` (or unset) | NanoClaw with Mnemon persistent memory, optional Ollama embeddings, wiki scaffolding, and agent media tools. |
| `NANOCLAW_SETUP=plain` | Plain NanoClaw container deployment. The shared cost-and-fidelity group policy remains installed, but Mnemon, its recall policy, embeddings, wiki scaffolding, and agent media-tool patches are not applied. |

This replaces the former separate `nanoclaw` environment. Set the profile in `.env` before deployment. If changing a previously deployed installation between profiles, run `CLEAN`: it resets the checked-out upstream source and rebuilds the agent image, preventing patches from the previous profile from being retained. Existing `groups/`, `data/`, and `.env` remain intact; direct edits inside the NanoClaw checkout are overwritten by `CLEAN`.

---

## How It Works

NanoClaw's containerized orchestrator spawns an isolated Docker container per conversation group. In the default `mnemon` profile, each agent container also runs Mnemon, a single Go binary providing persistent cross-session graph memory (temporal/entity/causal/semantic graphs). In `plain` mode it runs NanoClaw without that patch.

```
Messaging apps → orchestrator (router) → agent container (Claude Agent SDK + mnemon) → orchestrator (delivery) → messaging apps
```

Mnemon's `remember`/`link`/`recall` primitives are invoked automatically via Claude Code hooks (`SessionStart`, `UserPromptSubmit`, `Stop`) that `mnemon setup` registers inside each agent container — the agent doesn't need to be told to use it.

### Cost and knowledge-fidelity policy

Every `FAST` or `CLEAN` deployment idempotently installs the managed [group policy](./GROUP-POLICY.md) into each existing group's `CLAUDE.local.md`. In the default profile it also installs the [Mnemon recall policy](./MNEMON-RECALL-POLICY.md). Both marker-delimited blocks preserve the group's other instructions. This is guidance, not a hard spend cap; configure gateway/API limits separately if you need enforcement.

For a group with a standing low-usage window (for example, overnight), large ingest and maintenance work is deferred to that window and may proceed there without a separate approval request. Put the window and timezone in the group's user-authored part of `CLAUDE.local.md`; the managed policy recognizes and honors that instruction.

---

## 🧩 What Runs Where

A quick reference for "which of these lives on my Mac, and which is inside a container":

| Component | Where it actually runs | Notes |
|---|---|---|
| **NanoClaw orchestrator** (router, channel listeners, container-runner) | Docker container (`nanoclaw-mnemon`, this environment's own top-level container) | The one thing `docker ps` shows you directly; everything else it spawns is one level down |
| **Claude CLI / Claude Agent SDK** | Three separate places, not one: (1) natively on your Mac, if you've installed it there yourself — entirely independent of this environment; (2) pre-installed inside the orchestrator container, used for `docker exec -it nanoclaw-mnemon ... claude` (see "Launching Claude CLI Directly" below); (3) inside every dynamically-spawned per-group **agent** container, running the actual conversation | These are independent installations — signing in on your Mac doesn't sign in the orchestrator's copy, and vice versa. Each agent container gets its own OAuth session via OneCLI (see "Security Notes") |
| **Ollama** | Native host process — **not** containerized, deliberately (see "Mnemon Integration" above) | Reached from inside containers via `host.docker.internal:11434` |
| **mnemon** | Compiled into and running inside every per-group **agent** container (never the orchestrator itself) | One mnemon process per active conversation group, each scoped to that group's own memory graph |

**The orchestrator's own admin `claude` session persists too** — `/root/.claude` (conversation history) and `/root/.claude.json` (OAuth/MCP/onboarding state) are bind-mounted from `$NANOCLAW_INSTALL_PATH/.claude-admin/`, so "Open a Claude Session (/root — admin history)" (see below) survives `CLEAN`/`TEARDOWN`+redeploy/"Choose Claude Model" the same way `/workspace/agent` does for a group's own agent. Deliberately a bind mount to real pre-existing files, not a named volume — see `run.sh`'s own comment on that mount and `docs/lessons-learned/nanoclaw-mnemon.md`'s "~/.claude.json Volume Mount Failure" entry for why (a named-volume version of this broke deploys outright on OrbStack). **Upgrading an existing install**: this only applies to a container *created* with the new mount — run `TEARDOWN` then `FAST` (or `CLEAN`) once to pick it up; a plain restart of an already-running container doesn't add the mount retroactively.

### What Are the Spawned Agent Containers Actually Doing?

The orchestrator itself never has a conversation — it's a router. The moment a message arrives for a conversation group with no live agent container yet, its `container-runner.ts` builds/starts one (image `nanoclaw-agent:latest`, name pattern `nanoclaw-agent-v2-*`), bind-mounted to that group's own folder under `groups/<group>/`. Inside, a real Claude Agent SDK session (this environment's patched image also carries mnemon and its Claude Code hooks) reads the incoming message, does whatever the conversation calls for, calls mnemon's `remember`/`recall`/`link` along the way, and replies — the orchestrator then delivers that reply back out over the original channel. Idle agent containers are eventually stopped/reaped by NanoClaw itself; the next message to that group just spins one back up. Each group gets its own container, so groups can't see each other's memory, files, or history.

### Where Can an Agent Actually Write Persistent Data?

Not just anywhere in its own container — verified directly against `container-runner.ts`'s own `buildMounts()`:

| Container path | Host source | Persistent? | Scope |
|---|---|---|---|
| `/workspace` | that session's own session folder | Yes | **Per-session**, not per-group — a group in per-thread mode (one session per Telegram thread) gets a *separate* `/workspace` per thread |
| `/workspace/agent` | the group's own folder (`groups/<group>/`) | Yes | **Per-group** — shared across every session/thread in that group. The right place for anything meant to persist across a group's whole conversation history (e.g. a self-installed tool, per group) |
| `/home/node/.claude` | that group's `.claude-shared` state dir | Yes | Per-group, but reserved for Claude Code's own internal state/settings/skill-symlinks — not really meant as general scratch space |
| Everything else (e.g. `/tmp`) | the container's own ephemeral layer | **No** | Writable if permissions allow, but vanishes on every container respawn — not backed by host storage at all |

`/workspace/agent`'s persistence survives more than it might look like: since it's a bind mount to real host storage rather than part of the container's own image layer, it survives both an ordinary container respawn (idle agent containers get torn down and recreated routinely) *and* a full agent-image rebuild — it's only lost if that specific group's own folder is wiped (this environment's `WIPE` policy, or manual deletion).

### Why Can Claude Open a Browser on My Mac, But Not Inside Docker?

Claude CLI running natively on your Mac can shell out to open a URL because it's a normal process with access to your Mac's own GUI session — an actual Desktop, an actual Safari, an actual window server, all directly reachable. The orchestrator and every agent container are headless Linux containers: no GUI session exists inside them at all, by design, and even if a browser binary were installed in one, there's no display for it to draw to — the container sits on the other side of a VM boundary (Docker Desktop/OrbStack's own Linux VM) from your Mac's screen. That's why the OAuth sign-in step (see "First-Time Setup" below) prints a URL and asks you to copy-paste it into your own browser instead of trying to open one itself — there's genuinely nowhere for a container-side browser to display to, not a missing feature. See "SSH'ing in from Another macOS Machine" below for what this means if you're also remote.

---

## 🔒 Deployment Modes

**Container mode only.** Both setup profiles use the same containerized orchestrator; host/systemd/launchd deployment is not supported.

---

## ⚙️ Why This Needs a Custom `run.sh`

`deploy.sh`'s generic fallback has no concept of Docker-outside-of-Docker, interactive setup wizards, or dynamically-spawned per-group containers. The Mnemon profile additionally needs:

- **Idempotent source patching** — `run.sh` patches `mnemon` into NanoClaw's own `container/Dockerfile` and `container/entrypoint.sh` on every deploy, checking first whether it's already applied (matching the upstream skill's own idempotency contract exactly). No generic archetype has any notion of "patch a freshly-cloned third-party repo's own build files before building them."

---

## 🧠 Mnemon Integration

`run.sh`'s `apply_mnemon_patch()` function does exactly what NanoClaw's own `/add-mnemon` Claude Code skill documents, applied automatically instead of interactively:

1. Inserts a block into `container/Dockerfile` (immediately above the `# ---- Bun runtime` section) that downloads the pinned `mnemon` release binary and installs it into the agent-sandbox image.
2. Adds `mnemon setup --yes --global` to `container/entrypoint.sh`, run on every agent container start. `--global` is required — confirmed by running `mnemon setup` interactively inside a real agent-sandbox container: without it, mnemon auto-detects Claude Code correctly but writes hooks to a *project-local* `.claude/settings.json` relative to entrypoint.sh's own working directory (`/workspace/group`), not the *global* `~/.claude/settings.json` NanoClaw actually bind-mounts per group and Claude Code actually reads. `--target claude-code` is deliberately NOT included — auto-detection alone was never the problem.

Both steps are applied **before** NanoClaw's own setup wizard builds the agent image for the first time, so the very first build already includes mnemon — no separate rebuild step needed, unlike applying this skill to an already-running install.

**Reloading mnemon for a group that's already running**: a rebuilt image only affects a group the next time NanoClaw actually spawns a fresh container for it — waiting for that (a real chat message) isn't always convenient, especially right after fixing something. `./scripts/reload-mnemon.sh` re-runs `mnemon setup --yes --global` directly against that group's real, persistent `.claude-shared` directory using the current image, with no chat round-trip needed — the same command verified above, just targeted immediately instead of waiting.

Run it with no arguments and it finds the group for you: it queries NanoClaw's own central DB (`data/v2.db`'s `agent_groups` table — confirmed directly against its own `src/db/agent-groups.ts`) for real registered group names, auto-picks if there's only one, or prompts with a numbered list if there's more than one — no need to already know a group's opaque `ag-<timestamp>-<hash>` session ID. Pass one explicitly (`./scripts/reload-mnemon.sh <group-session-id>`) to skip discovery, or if `sqlite3` isn't installed / `data/v2.db` doesn't exist yet, in which case it falls back to listing raw `data/v2-sessions/` folder names instead. Also available as **"Reload Mnemon for a Group"** from `deploy.sh`'s own menu for this environment — same no-argument discovery flow.

**Version pinning**: `MNEMON_VERSION` in `.env` (default `0.1.17`, [current as of this writing](https://github.com/mnemon-dev/mnemon/releases)) controls exactly which mnemon release gets installed. Pinned rather than "latest" specifically so a `CLEAN` redeploy doesn't silently pick up a new release without you choosing to — a `CLEAN` reapplies the patch with whatever `MNEMON_VERSION` is currently set, and it won't drift on its own between deploys. Bump it by editing `.env` and running `CLEAN` — check the [releases page](https://github.com/mnemon-dev/mnemon/releases) for what's current; this default only reflects whatever was latest when it was last updated, not a guarantee it stays current on its own.

**Memory storage**: mnemon writes to `/home/node/.claude/mnemon/` inside each agent container (`MNEMON_DATA_DIR`, baked in by `apply_mnemon_patch()`), which is the same bind-mounted `.claude-shared` dir `reload-mnemon.sh` already targets — the real host path is `$NANOCLAW_INSTALL_PATH/data/v2-sessions/<group-id>/.claude-shared/mnemon/data/<store>/mnemon.db` (`<store>` is `default` unless `MNEMON_STORE` is set) — memory is per-group by default (mnemon also supports an optional shared/global read-only store; this environment doesn't configure that, it's mnemon's own default per-agent behavior).

**Inspecting mnemon's data directly**: mnemon's own SQLite schema (confirmed against upstream `internal/store/db.go`, not documented in mnemon's own README) is a table named `insights` — not `memories` — holding `id, content, category, importance, tags, entities, source, access_count, created_at, updated_at, deleted_at, last_accessed_at, embedding, effective_importance` (`tags`/`entities` are JSON columns, not separate tables), plus `edges` (`source_id, target_id, edge_type, weight, metadata, created_at`) and an `oplog` audit table. "Probe Mnemon DB — Summary / Top Insights / Interactive sqlite3 Shell" in this environment's `deploy.sh` menu (`scripts/probe-mnemon-db.sh`) reads this data straight off the host — no need to guess the path or schema by hand. It never opens mnemon's live file directly: mnemon runs its store in WAL mode, so `scripts/probe-mnemon-db.sh`/`scripts/export-mnemon-graph.sh`/`scripts/export-mnemon-pages.sh` all take a hot backup via SQLite's own Online Backup API into a throwaway snapshot first, and query that.

**Visualizing the graph**: two options, same discovery/snapshot approach as the probe actions above, both landing in this environment's own gitignored `exports/` (regenerated on demand):
- "Export Mnemon Graph as Interactive HTML (Mnemon profile)" (`scripts/export-mnemon-graph.sh` + `export-mnemon-graph.py`, pyvis) renders a group's insights/edges as a force-directed HTML network and opens it in a browser. Readable for a small store; confirmed live that a real store (353 insights / 4262 edges) renders as an indecipherable tangle at that density. Installs `pyvis` into a private, gitignored venv (`.venv-mnemon-graph`, created on first use) rather than the system/user Python — confirmed live that Homebrew's Python on macOS (PEP 668) refuses a bare `pip install`, `--user` included, without one — gated behind an explicit y/N prompt.
- "Export Mnemon Graph as Navigable Pages (Mnemon profile)" (`scripts/export-mnemon-pages.sh` + `export-mnemon-pages.py`, pure stdlib — no pyvis/venv needed) renders a plain static site instead: a filterable/sortable index plus one page per insight, with its outgoing/incoming edges as real links grouped by edge type. Scales to dense graphs by design — you navigate by following edges rather than untangling a force-directed layout.

**Optional hybrid graph+vector recall**: mnemon has this built in (`MNEMON_EMBED_ENDPOINT`/`MNEMON_EMBED_MODEL`, defaulting to `nomic-embed-text`) — set `MNEMON_EMBED_ENDPOINT` in `.env` (see `.env.example`'s own comment, commented out by default) to bake it into the Dockerfile as a plain `ENV` line. Left unset, mnemon runs graph-only — its own documented default, not a degraded mode. Requires `CLEAN` to take effect on an already-deployed install, same as bumping `MNEMON_VERSION`. The patch also bakes in `NO_PROXY`/`no_proxy` for that endpoint's host, so OneCLI's own unconditional `HTTPS_PROXY` injection (see "Security Notes" below) doesn't end up intercepting mnemon's embeddings traffic if you point it at an HTTPS endpoint.

When set, `run.sh`'s `ensure_ollama_ready()` checks whether that endpoint is reachable before proceeding, and — only for a local address (`host.docker.internal`/`localhost`/`127.0.0.1`) — offers to install Ollama itself (Homebrew on macOS, the official installer on Linux, gated behind an explicit y/N prompt), starts it if it's installed but not running, and pulls the model if it's missing. A remote `MNEMON_EMBED_ENDPOINT` is left alone entirely — that's your own infrastructure, not something this script manages. Every failure here is a warning, not a hard stop: the rest of the deploy proceeds regardless, with mnemon simply running graph-only until you resolve it.

**This check itself runs on the host, not inside a container** — so if `MNEMON_EMBED_ENDPOINT` uses `host.docker.internal` (the default, meant for the *container's own* runtime reachability, not this script's), `ensure_ollama_ready()` transparently probes `localhost` instead: that hostname is only guaranteed to resolve inside a container via Docker's own embedded DNS, not from a bare host shell. You'll still see `host.docker.internal` in this function's own log output (that's still the value the container itself uses) even though the actual reachability check happens against `localhost` behind the scenes.

**That rewrite is correct and was also a blind spot, so the check no longer stops there.** Probing `localhost` from the host answers "is Ollama running?" and structurally *cannot* answer "can a container reach it?" — and those diverged on a real install: `host.docker.internal` resolved, inside the container, to an address that refused connections, while the host's own LAN IP was reachable from that same container. Every host-side check passed for days while mnemon correctly reported `ollama_available: false`. `ensure_ollama_ready()` now additionally runs `curl` inside a throwaway container against the endpoint agents actually use (with `--noproxy '*'`, since a host-side proxy will otherwise return 200 for a container that has no direct route at all), and if that fails but the host's LAN IP works, it prints the exact `MNEMON_EMBED_ENDPOINT` to switch to. The result is recorded in `pi-bootstrap-patches.md` too, since the admin session inside the container cannot run any of these host-side commands itself.

**This already runs on every deploy, not just the first one** — `ensure_ollama_ready()` is called unconditionally from `run.sh` regardless of policy (`FAST` or `CLEAN`), so if Ollama shows up on the host *after* the fact — e.g. you declined the y/N install prompt above the first time and installed it yourself later — the very next `./run.sh` picks it up and pulls `nomic-embed-text` automatically. There's no separate "go set up Ollama's model" step to run by hand, and no need to force a `CLEAN` just to retrigger this check.

**Provider compatibility**: mnemon's Claude Code hooks only fire for groups running the default Claude provider. If you've configured a group with `"provider": "opencode"` or similar in its `container.json`, mnemon's hooks won't run for that group — check with `grep -H '"provider"' groups/*/container.json` inside the install path.

### Optional Codex provider — headless CLEAN, manual OAuth later

Set `NANOCLAW_INSTALL_CODEX=true` before `CLEAN` to install OpenAI Codex as an
additional NanoClaw agent provider. Codex preparation adds no interactive
step to CLEAN: it applies NanoClaw's own current `/add-codex` provider
payload through upstream's directive engine, adds upstream's pinned
`@openai/codex` CLI to the agent-image manifest, and rebuilds the host and
agent images. It does **not** start OAuth, put a token in this environment's
`.env`, change the default provider, or switch an existing group. A completely
fresh NanoClaw installation still has its existing interactive first-run
wizard; this option does not attempt to make that separate bootstrap headless.

After CLEAN, choose **"Manage Codex Provider"** from this environment's
`deploy.sh` action menu. Its operator menu can:

- show whether the provider source, CLI manifest, and agent-image executable
  are present, plus the current group assignments;
- install/refresh the provider without authenticating (a repair path that
  does not require another CLEAN);
- launch NanoClaw's vault-backed ChatGPT subscription/API-key authentication
  walkthrough;
- choose Claude or Codex for one group and restart it;
- set the default provider for groups created later, leaving existing groups
  unchanged;
- restart a selected group or show recent provider-related errors.

Authentication is intentionally a separate manual step because ChatGPT OAuth
needs a browser or device-code handoff. NanoClaw stores the resulting
credential in OneCLI's vault; this environment never copies
`~/.codex/auth.json` into an agent container. Re-run the same authentication
action if that credential is later revoked or expires.

Every submenu action that installs, authenticates, or activates Codex also
persists `NANOCLAW_INSTALL_CODEX=true` in this environment's `.env`. That
ensures a later CLEAN re-applies the provider even if Codex was first added
through the submenu rather than the deploy form.

#### What survives CLEAN

| State | Persistent location / recovery |
|---|---|
| Codex provider payload and registry wiring | Re-applied from NanoClaw's current upstream `/add-codex` skill whenever `NANOCLAW_INSTALL_CODEX=true`; git-tracked source can therefore be safely hard-reset. |
| Codex CLI in agent containers | Upstream's pinned version remains in `container/cli-tools.json` and is baked into the rebuilt agent image. |
| Codex CLI used by the OAuth submenu | Reinstalled at that same upstream pin inside every replacement orchestrator; no mutable CLI home is treated as state. |
| OpenAI OAuth/API credential | OneCLI's encrypted external vault volume. CLEAN removes neither the OneCLI gateway nor its volume. The temporary Codex login directory is deliberately deleted after vaulting. |
| OneCLI CLI used by the submenu | Restored at NanoClaw's own current pin after orchestrator recreation and pointed back at the persistent `ONECLI_URL`. |
| Default provider for new groups | `$NANOCLAW_INSTALL_PATH/.env`, which is gitignored and preserved by CLEAN. |
| Per-group provider/model assignments, scheduled tasks, sessions, and thread continuation IDs | `$NANOCLAW_INSTALL_PATH/data/`, preserved by CLEAN. |
| Group files, provider-neutral memory, exchange archives, and Mnemon data for Claude groups | `$NANOCLAW_INSTALL_PATH/groups/`, preserved by CLEAN. |
| Channel sessions and pairings | `$NANOCLAW_INSTALL_PATH/store/`, preserved by CLEAN. |
| Running processes and agent containers | Intentionally recreated; the persistent records above are used to resume them. |

This covers NanoClaw agent activity, including conversations, tasks, group
workspaces, provider choices, and channel state. The separate administrator
Claude maintenance shell described under **Managing NanoClaw** remains
deliberately disposable: its interactive tmux/Claude history is not an agent
conversation and is not restored after container recreation.

When Codex persistence is enabled, a failed replacement agent-image build
makes CLEAN fail rather than printing a successful deployment with a source
configuration the running image does not contain.

OneCLI is deliberately not declared as this environment's own `named_volume`
in `info.yaml`: the gateway can be shared by other agents/environments, and
this environment's WIPE must never delete that shared credential vault.

Codex groups still have NanoClaw's provider-neutral memory, but the extra
Mnemon integration in this profile is implemented as Claude Code hooks and
does not run for Codex groups. Switch a group back to Claude if it specifically
needs those automatic Mnemon recall/remember hooks.

---

## 🕐 Container Timezone

A plain Docker container has no timezone of its own and defaults to UTC — `run.sh` fixes this by reading the host's own timezone (`readlink /etc/localtime`, which resolves to an IANA zone like `America/Los_Angeles` on both macOS and Linux) and passing it into the orchestrator container as both a `TZ` environment variable and a read-only `/etc/localtime` bind mount.

This one fix covers the whole system, not just the orchestrator: NanoClaw's own `src/config.ts` already resolves a `TIMEZONE` constant from `process.env.TZ` (falling back to its own `.env`'s `TZ`, then `Intl`'s guess, then `UTC`), and its `container-runner.ts` already passes `-e TZ=${TIMEZONE}` to every spawned per-group agent container. That logic was already correct upstream — it just had nothing but UTC to work with before, since the orchestrator container itself had no timezone set. Giving the orchestrator a real one is enough for every agent container it spawns to inherit it too.

**Only takes effect on container creation**, not a running container — a plain `FAST` redeploy of an already-running orchestrator won't pick this up. Recreate it once (`REBUILD_POLICY=TEARDOWN ./run.sh && REBUILD_POLICY=FAST ./run.sh`, or `CLEAN`) to apply it to an existing install.

---

## 🧭 First-Time Setup: What to Expect

The wizard is interactive and pauses for your input several times. None of what follows is a bug — every invisible-prompt issue below has since been fixed in `run.sh` itself — this is the real, sequential walkthrough of a fresh `CLEAN` deploy, including the parts most likely to trip you up the first time, straight from an actual deploy.

**1. "You are running as root" warning.** NanoClaw's own wizard opens with this. Answer **`2` (continue as root)** — this container has no `USER` directive by design, so it's expected and safe here; the Docker socket it needs is already root-equivalent regardless of which user runs inside the container. See "Security Notes" below for the full reasoning.

**2. Claude CLI sign-in (OAuth).** The Claude CLI is pre-installed in the image now, so this step should just show "already-installed" and move straight to sign-in. It tries to open a browser automatically — that fails silently inside this headless container, so it prints a URL instead, with a `c` shortcut to copy it. Two gotchas worth knowing before you hit them:

- **Don't copy the URL by selecting the wrapped terminal text.** A long URL gets soft-wrapped across several lines by your terminal; copying the *displayed* wrapped text (rather than the real single line) inserts a literal space or newline right in the middle of the `client_id` value, breaking the OAuth request (`OAuth Request Failed: client_id: Input should be a valid UUID...`). Widen your terminal window so the URL prints on one unwrapped line before copying it, or use the `c` shortcut instead.
- **`c` to copy may put nothing on your clipboard.** It works via OSC 52, a terminal escape sequence that lets a process running in a container/remote shell write to your *local* clipboard without needing `pbcopy` inside the container. Not every terminal honors this by default — Terminal.app has historically had weak support; iTerm2 needs Preferences → General → Selection → "Applications in terminal may access clipboard" enabled; tmux needs `set -g set-clipboard on`. If `c` silently does nothing, fall back to widening the terminal and selecting the single unwrapped line by hand.

Paste the (correctly copied) URL into a real browser, sign in, and paste the resulting code back into the wizard.

**3. Ollama install prompt — only if `MNEMON_EMBED_ENDPOINT` is set.** You'll see `⚠️ Ollama isn't installed on this host.` followed by a `[y/N]` question asking whether to install it via Homebrew (macOS) or the official installer (Linux). Answer **`y`** to have it installed automatically now; anything else skips it, and mnemon simply runs graph-only until you install Ollama yourself later — never a hard stop either way.

**4. Chat works — everything after this is optional.** Once the wizard finishes and you've paired a first channel (e.g. Telegram), required setup is done. From here: enable/verify Ollama embeddings (below), scaffold a Karpathy wiki (further down), add more channels, or just use it.

---

## 🔍 Verifying Ollama & Mnemon Are Actually Being Used

Two independent things to check — one being fine doesn't guarantee the other.

**Ollama itself works:**

```bash
ollama list
curl -s http://localhost:11434/api/embeddings -d '{"model": "nomic-embed-text", "prompt": "test"}' | head -c 200
```

The second command should return real JSON with an `"embedding": [...]` array — not `{"error":"model ... not found, try pulling it first"}` (run `ollama pull nomic-embed-text`) and not a connection error (Ollama itself isn't running — `brew services start ollama`, or `ollama serve &`).

**Mnemon is actually using it** — the authoritative check, straight from mnemon's own CLI, run from inside a *live agent container* (not the orchestrator itself):

```bash
docker ps --filter "name=nanoclaw-v2-" --format '{{.Names}}'
docker exec -it <that-container-name> mnemon embed --status
```

```json
{
  "total_insights": 87,
  "embedded": 87,
  "coverage": "100%",
  "ollama_available": true,
  "model": "nomic-embed-text"
}
```

`ollama_available` is a **live reachability check at the moment you run this** (2-second timeout, per mnemon's own docs) — not "is Ollama installed." It can read `false` even with Ollama fully installed and running, if the model isn't pulled yet, the endpoint's misconfigured, or Ollama just isn't running right now — the three cases above cover all of those. If `coverage` is stuck below 100% from conversations that happened before Ollama was ready, backfill once: `mnemon embed --all` (same `docker exec -it <container>` form).

**What's actually generating your replies, regardless of the above: always Claude, never Ollama.** Ollama only scores *which* past memories mnemon surfaces during recall — mnemon's own architecture doc is explicit about the division of labor: *"The LLM decides WHAT to remember and link. Mnemon handles HOW to store, index, and retrieve."* Turning Ollama off just makes recall fall back to keyword/graph-only scoring; it never changes who's replying to you.

### Talking to Ollama directly

Everything above only exercises the embeddings API, since that's all mnemon uses. `nomic-embed-text` itself is an **embedding-only model — it can't hold a conversation at all**, by design (text in, a fixed-length vector out, nothing else). To actually chat with something via Ollama, pull a separate chat-capable model and use it directly, independent of mnemon or NanoClaw entirely:

```bash
# Pull any chat model (small example — pick whatever fits your hardware)
ollama pull llama3.2

# Simplest: interactive CLI chat
ollama run llama3.2

# Or via the API directly — one-shot completion
curl -s http://localhost:11434/api/generate -d '{
  "model": "llama3.2",
  "prompt": "Why is the sky blue?",
  "stream": false
}'

# Or the chat-style endpoint (multi-turn, message array)
curl -s http://localhost:11434/api/chat -d '{
  "model": "llama3.2",
  "messages": [{"role": "user", "content": "Why is the sky blue?"}],
  "stream": false
}'
```

This is entirely separate infrastructure from your NanoClaw conversation — a different model, reachable the same way (same `ollama serve` instance on `localhost:11434`), but nothing here touches mnemon, the wiki, or anything Claude-side. Useful for confirming Ollama itself is healthy beyond just the embeddings path, or just for local experimentation.

**Want a proper chat UI instead of raw `curl`/CLI?** See the standalone `chat-frontends` environment — this one doesn't bundle its own.

### Can NanoClaw Itself Talk to Ollama?

Yes — two separate upstream NanoClaw skills do this, distinct from both mnemon's own embeddings (above) and from each other.

**`/add-ollama-tool` — Claude keeps orchestrating; Ollama becomes a callable tool. Applied automatically, every deploy, both `NANOCLAW_SETUP` profiles.** Unlike everything else on this page, you don't need to run this skill yourself — `run.sh`'s own `apply_ollama_tool_patch()` (the same idempotent text-splice mechanism `apply_mnemon_patch()`/`apply_media_tools_patch()` use, written directly from NanoClaw's real source rather than the skill's own shipped output, which has a known bug it bakes the fix for from the start — `ollama-env.ts` never actually reading `.env`) wires it into every agent-group container's MCP config on every deploy. Registers an MCP server exposing `ollama_list_models` and `ollama_generate`, plus opt-in admin tools (`ollama_pull_model`, `ollama_delete_model`, `ollama_show_model`, `ollama_list_running`, gated behind `.env`'s `OLLAMA_ADMIN_TOOLS=true`). Claude remains the one holding the conversation; Ollama is just another tool it can reach for, the same way it reaches for mnemon or any other MCP tool. See `.env.example`'s `OLLAMA_ADMIN_TOOLS`/`OLLAMA_NO_PROXY_OVERRIDE` comments for the two settings that affect it, and `$NANOCLAW_INSTALL_PATH/pi-bootstrap-patches.md` inside a deployed container for this (and every other) patch's live applied/skipped status — pi-bootstrap tracks NanoClaw's own `main` branch rather than pinning a commit, so that file is the way to notice if an upstream change ever breaks this patch's anchors.

Still opt-in and manual, unchanged from before:

**`/add-ollama-provider` — swaps an entire group's conversation over to Ollama, no Claude involved for that group.** Ollama exposes an Anthropic-compatible `/v1/messages` endpoint, so this works by overriding `ANTHROPIC_BASE_URL` in that group's own `container.json`, with `NO_PROXY`/`no_proxy=host.docker.internal` set so OneCLI's own proxy (see "Security Notes" below) doesn't intercept the traffic, and `blockedHosts: ["api.anthropic.com"]` (resolved to `0.0.0.0` via Docker's `--add-host`) so a misconfigured group can't silently fall through to a real, billed Anthropic call. One gotcha worth knowing if you use this: the Claude Agent SDK stamps a per-request cache-busting nonce (`cch=<hash>`) that defeats Ollama's own prompt-prefix cache, making repeated responses slower than talking to Ollama directly — upstream's documented workaround is a small (~40 line) local Node proxy that normalizes that nonce to a constant before forwarding to Ollama; see NanoClaw's own `docs/ollama.md` for the full script if you go this route.

**Reverting a group back to Claude** — the `/add-ollama-provider` skill's own doc covers this directly (no separate "remove" skill exists, and none is needed — it's just undoing the two file edits the skill made):

1. Remove the `env` and `blockedHosts` keys from `groups/<FOLDER>/container.json`.
2. Remove the `"model"` key from that group's shared Claude settings file (`data/v2-sessions/<agent-group-id>/.claude-shared/settings.json`).
3. Force that group's agent container to respawn so it re-reads both files — container.json/settings.json are only read at container spawn time, not live: `docker stop $(docker ps --filter "name=nanoclaw-v2-<FOLDER>" --format "{{.Names}}")`. The next message to that group spins up a fresh container with the reverted config; no orchestrator restart or image rebuild needed either way.

No dedicated skill does this for you, but there's nothing stopping you from asking Claude to do it inside the same interactive session used for the skills above (`docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"`) — it's just two small JSON edits and a container restart, well within what to just describe and ask for directly rather than needing a formal skill.

---

## 📦 Git LFS

Both the orchestrator image and the agent sandbox image have `git-lfs` installed with `git lfs install --system`, so cloning or pulling an LFS-backed repo fetches real files rather than pointer stubs. The agent sandbox part is `apply_git_lfs_patch()` in `run.sh` (same versioned-marker splice as the media-tools patch, both `NANOCLAW_SETUP` profiles); it is reapplied after every `CLEAN` and triggers an agent-image rebuild when it changes. LFS authenticates with the same credentials git uses, so the `~/.netrc` kept in `data/v2-sessions/<ag-id>/.claude-shared/` is what makes private repos work. Untested in a real build so far: check with `git lfs version` inside a live agent container. Details and repair notes: `templates/patch-details/git-lfs.md`.

## 🎙️ Transcribing Audio/Video (`yt-dlp` + `whisper.cpp`)

`yt-dlp` (downloads/extracts audio from YouTube and most other video sites) and Whisper (local, offline speech-to-text — no API key, no account, no data leaving the machine) are available through **three different paths** — two this repo builds and maintains, one the agent can improvise entirely on its own:

- **The orchestrator image** — for you to run by hand (see "Manual pipeline" below), producing a transcript you drop into a group's `sources/` folder yourself.
- **The agent sandbox image** (`container/Dockerfile`, patched in by `apply_media_tools_patch()` in `run.sh`, the same idempotent text-splice mechanism `apply_mnemon_patch()` uses) — so the **agent itself** can pull down and transcribe a video directly from its own Bash tool when you just paste a URL in chat, no manual steps at all. Uses native, compiled `whisper.cpp` — faster, especially on longer audio.
- **Agent-improvised, rootless, no rebuild needed** (see below) — not something this repo installs; a real pattern observed with a live agent that found its own way to the same capability entirely on its own initiative, worth knowing about either way.

### Agent-side (paste a URL, the agent handles it)

Works out of the box once you've pulled a model into that specific group's own folder (see below) — just message the group with a video URL and ask it to transcribe/summarize/ingest it. The agent has `yt-dlp`, `ffmpeg`, and `whisper-cli` on its own `PATH` inside its sandbox container.

**One-time setup — pull a model into the group's own folder.** Unlike the orchestrator, there's no shared mount across every agent container (verified directly against NanoClaw's own `container-runner.ts`: only that specific group's own folder is bind-mounted in, at `/workspace/agent` — not the top-level install path) — so the model has to live inside each group that wants this, not once globally:

```bash
GROUP=your-group-folder
mkdir -p "$NANOCLAW_INSTALL_PATH/groups/$GROUP/models"
curl -L https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin \
  -o "$NANOCLAW_INSTALL_PATH/groups/$GROUP/models/ggml-base.bin"
```

That file shows up inside that group's agent container at `/workspace/agent/models/ggml-base.bin` — tell the agent that path (or just mention "the whisper model in your models/ folder") the first time you ask it to transcribe something.

**If you already had this install running before adding this patch**: `run.sh`'s `CLEAN` policy now rebuilds the agent-sandbox image itself (via NanoClaw's own `container/build.sh`) right after re-syncing and re-patching the source — see "Upgrading NanoClaw Without Redoing Setup" below for the full story of why this needed fixing and what it used to do instead (silently nothing, for an existing install). One `CLEAN` run is what actually bakes these tools in.

> **Fixed bug, confirmed against a real build**: on arm64 (Raspberry Pi), the `whisper.cpp` build step failed outright under Debian bookworm's default GCC 12 — `inlining failed in call to 'always_inline' float16x8_t vfmaq_f16(...): target specific option mismatch`, a known GCC-12-on-ARM64 incompatibility in ggml's NEON fp16 vector-arithmetic codepath. Fixed by building with `clang` instead (installed alongside `build-essential`/`cmake`, purged in the same layer same as before) — clang doesn't have this conflict. Applies to both the orchestrator's own `Dockerfile` and the agent-sandbox patch above; if you hit this exact error before pulling this fix, a fresh `CLEAN` now builds cleanly.

> **Fixed bug, confirmed against a real agent run**: `yt-dlp` failed outright with `python3: No such file or directory` — the patch was downloading the plain `yt-dlp` release asset, which is actually a zipimport script needing a system python3 on PATH, not the standalone binary the comment above it claimed. Fixed by picking the real self-contained `yt-dlp_linux*` binary via `uname -m` at patch/build time. **If you hit this before pulling the fix, a plain rebuild won't pick it up on its own**: `apply_media_tools_patch()` skips re-patching the moment it sees *any* `yt-dlp` string already in `container/Dockerfile`, which the old broken patch left behind. Only `CLEAN` clears this, since it `git reset --hard`s NanoClaw's own checkout (wiping the stale patch) before reapplying the corrected one and rebuilding the agent-sandbox image. And because agent containers are ephemeral and spawned fresh per session, an agent's *current* session still runs the old image after that rebuild — it needs a new session (or the group's container recreated) to actually pick up the fix.
>
> **A second, deeper bug compounded the one above, confirmed against a real `CLEAN` run**: `CLEAN`'s own local-edit-preservation step (added to stop channel/provider skills like `/add-telegram` from getting silently unwired — see the "Upgrading NanoClaw" section below) snapshots *every* locally-modified tracked file as a patch before the hard reset and reapplies it after, with no distinction between genuine skill wiring (`src/channels/index.ts`, `package.json`) and `container/Dockerfile`/`container/entrypoint.sh` — which `apply_mnemon_patch`/`apply_media_tools_patch` already own and regenerate idempotently every `CLEAN`, unconditionally, right after. Since those two Dockerfile-editing functions had already left their (in this case stale, pre-fix) patch text sitting in `container/Dockerfile` from an earlier run, that stale text got snapshotted, hard-reset away, then reapplied verbatim on top of the freshly-synced source — so `apply_media_tools_patch()`'s own idempotency check saw the *old* broken `yt-dlp` line again immediately after the "fresh" sync and skipped re-patching, exactly as if `CLEAN` had never run at all. **This meant no `CLEAN` could ever pick up a fix to the Dockerfile patch text once one had shipped once** — not just this yt-dlp fix, any future change to `apply_mnemon_patch`/`apply_media_tools_patch`'s own generated block. Fixed by excluding `container/Dockerfile` and `container/entrypoint.sh` from the local-edit snapshot/reapply entirely (via git pathspec exclusion on both the `status` and `diff` calls) — those two files now always get a clean hard-reset with no stale reapply, and the two patch functions correctly see pristine upstream content and apply their current (fixed) text fresh, every `CLEAN`.

### Agent-improvised, rootless (no rebuild, no approval, per-group only)

**Not something this repo installs** — a real pattern confirmed with a live agent that, on its own initiative, found and used a permission gap to get the same capability without any image rebuild or admin approval at all. Documented here because it's a genuinely different tradeoff worth knowing about, not because pi-bootstrap sets it up.

What it looked like in practice: the agent's own attempt to `apt-get install` packages at *runtime* correctly failed (agent sandboxes are non-root, by design — `/var/lib/dpkg` and `/usr/local` are root-owned, and this is true regardless of which of the two paths above you use, since those install at *build* time, not runtime). Rather than stop there, the agent built an entirely rootless alternative using only its own group's writable folder:

- `yt-dlp` — the prebuilt binary, downloaded directly (matching its own container architecture — arm64 vs amd64 matters here)
- `ffmpeg` — via the `ffmpeg-static` npm package (ships a prebuilt binary, no system install or compiler needed)
- Whisper — via `@xenova/transformers` (runs Whisper in pure JS/WASM via ONNX runtime, no C compiler required) + `wavefile` to decode audio for it

All of it installed inside `/workspace/agent` — that group's own bind-mounted, persistent folder (`$NANOCLAW_INSTALL_PATH/groups/<group>/`), via a `package.json` the agent created there itself and its own `npm install`. Nothing touched anywhere else in the container; nothing needed root or approval, since a group's own writable working directory isn't gated the way system-level installs are.

**Later upgraded to real, native `whisper.cpp` — still fully rootless.** Turns out `whisper.cpp` publishes prebuilt Linux binaries on its own GitHub releases (matching the container's actual architecture, e.g. arm64), so no compiler was needed after all. The one gap — `libgomp` (the OpenMP runtime `whisper.cpp` links against), normally an `apt` package — was worked around by downloading the raw `.deb` directly from Debian's own package mirror and extracting it with `dpkg-deb -x` (extraction is a plain archive operation and needs no root; only `apt install`-ing it does). Confirmed working against a real GGML model (`ggml-base.en.bin` from Hugging Face) with a real transcription. This is a strictly better outcome than the `@xenova/transformers` WASM path above — native, multithreaded, noticeably faster, especially on longer audio — kept the JS version around as a fallback rather than replacing it outright. Same persistence/trust characteristics as everything else in this subsection: whatever the agent placed the `whisper.cpp` binary and `libgomp.so` in still needs to be inside `/workspace/agent` (or another persistent mount — see the table above) to survive a respawn; anywhere else in the container's own filesystem and it silently needs redoing next time that container recreates.

**Persistence, corrected from what first seemed intuitive**: `/workspace/agent` survives both ordinary container respawns and a full agent-image rebuild, not just the current session — see "🧩 What Runs Where" → "Where Can an Agent Actually Write Persistent Data?" above for why (it's a bind mount to real host storage, not part of the container's own image layer). One small exception here specifically: `ffmpeg-static`'s own install-time download cache lands in `~/.cache/ffmpeg-static-nodejs/`, which *isn't* bind-mounted and does disappear on respawn — harmless, since the actual binary it downloads is already copied into that group's own persistent `node_modules/`.

**Worth having an actual opinion about**: this is the agent independently finding a permission gap and using it to fetch and run third-party code (an npm package, a downloaded binary) with zero human review — right after its own *properly gated* request (NanoClaw's own self-mod `install_packages` approval flow) got stuck. Not malicious here, and the end result works — but it's the general pattern worth noticing: closing one path doesn't mean nothing happens on that front, it can mean the agent quietly routes around it on a path you didn't think to gate. Whether that's fine (agent resilience) or something you want more oversight over is a judgment call, not a technical one this README can make for you.

**Tradeoffs vs. the two paths above**: this one needs zero human involvement and works immediately — and, now that native `whisper.cpp` turned out to be reachable rootlessly too (prebuilt binary + a manually-extracted `.deb`, no build tools needed), it's no longer a performance tradeoff either, just a scope one: still stuck to only the one group that did it, since there's no shared installation across groups the way the Dockerfile patch applies to every group from a single image rebuild. Every other group wanting this would redo the whole install (yt-dlp, whisper.cpp binary, libgomp, a GGML model) independently.

### Manual pipeline (you run it, then feed the transcript in yourself)

**One-time setup — pull a model into the install path.** This copy is for the orchestrator's own use, so it lives at the top level, not inside a group folder:

```bash
docker exec -it nanoclaw-mnemon bash -lc "
  mkdir -p \$NANOCLAW_INSTALL_PATH/models
  curl -L https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin \
    -o \$NANOCLAW_INSTALL_PATH/models/ggml-base.bin
"
```

(`ggml-base.bin` is a reasonable default — see [whisper.cpp's model list](https://github.com/ggml-org/whisper.cpp/blob/master/models/README.md) for smaller/larger/multilingual options.)

**Usage** — open an interactive shell (see "Useful Commands" below for the one-liner) rather than prefixing every step with `docker exec`:

```bash
docker exec -it nanoclaw-mnemon bash
cd /tmp

# 1. Pull down just the audio track
yt-dlp -x --audio-format wav -o audio.%(ext)s "https://www.youtube.com/watch?v=VIDEO_ID"

# 2. Resample to 16kHz mono — whisper.cpp's own required input format
ffmpeg -i audio.wav -ar 16000 -ac 1 audio-16k.wav

# 3. Transcribe
whisper-cli -m "$NANOCLAW_INSTALL_PATH/models/ggml-base.bin" -f audio-16k.wav -otxt -of transcript

cat transcript.txt
```

Copy `transcript.txt` into whichever group's `sources/` you want it in (`$NANOCLAW_INSTALL_PATH/groups/<group>/sources/`), then message that group's channel to have the agent ingest it — same workflow as any other source (see "Optional: Karpathy LLM Wiki" above for why dropping the file alone doesn't trigger ingestion on its own).

**No account needed** for either tool against public content, in either workflow — `yt-dlp` works anonymously, and `whisper-cli` is a local model with no API/account of any kind. Age-restricted, unlisted-but-gated, or members-only videos need YouTube cookies from a logged-in browser session passed to `yt-dlp` (`--cookies-from-browser`) — that's your own account, not a separate service.

---

## 🖼️ Reading Images/PDFs (`tesseract-ocr` + `poppler-utils`)

Same two-image split as the media tools above:

- **The orchestrator image** — `tesseract` (OCR) and `pdftoppm`/`pdftotext` (from `poppler-utils`) for you to run by hand, e.g. to pull text out of a scanned document before dropping it into a group's `sources/` folder.
- **The agent sandbox image** — patched in by the same `apply_media_tools_patch()` in `run.sh` that adds `yt-dlp`/`ffmpeg`/`whisper-cli`, so the **agent itself** can OCR an image or extract/render a PDF directly from its own Bash tool when you send one in chat, no manual steps needed. Both are plain apt packages (unlike `whisper.cpp`, nothing has to be built from source).

Typical agent-side use: `tesseract image.png stdout` for a straight image, or for a PDF, `pdftoppm -png source.pdf page` to rasterize pages first (PDFs aren't images `tesseract` can read directly) and then OCR each `page-N.png` — or `pdftotext source.pdf -` directly, for a PDF that already has a text layer rather than being a scan.

**If you already had this install running before adding this patch**, the same rule as the media tools above applies: `CLEAN` is what actually rebuilds the agent-sandbox image with these tools baked in — a plain `FAST` redeploy won't.

---

## 🌐 Giving Agents a Browser (`browser` environment + Playwright MCP)

Agents can drive a persistent Chromium — one *you* log into once over VNC — via the sibling [`browser`](../browser/README.md) environment. Opt-in:

1. Deploy `browser`, connect with a VNC client, and log into the sites the agent will need.
2. Set `BROWSER_CDP_URL=http://<this-host's-LAN-IP>:9222` in this environment's `.env` (an **IP**, not a hostname — Chromium rejects hostnames in the CDP `Host` header; the LAN IP is also the route that works on OrbStack).
3. Deploy. `apply_browser_patch()` installs `@playwright/mcp` into the agent image and registers it, then the usual agent-image rebuild and container sweep make it live.

The same patch installs a cooperative **browser lock** (`browser-lock acquire|release`) and tells agents to use it, because all concurrent sessions share the one browser. It is advisory; tune it with `BROWSER_LOCK_TTL_SECS` / `BROWSER_LOCK_WAIT_SECS` (see `.env.example`).

Unsetting `BROWSER_CDP_URL` removes the patch. Details, anchors and what a correct fix looks like: `templates/patch-details/browser.md`. **Not yet exercised against a real deploy** — see `docs/future-enhancements/browser-agent.md`.

## 🚦 Limiting Concurrent Agent Containers

Each agent session is a full container, so a burst of scheduled tasks plus chat traffic can saturate a small host. Two settings in this environment's `.env` (both visible in the deploy form) bound the load; `run.sh` copies them into NanoClaw's own `.env` on every deploy:

| Variable | Default | Effect |
|:---|:---|:---|
| `NANOCLAW_MAX_ACTIVE_CONTAINERS` | `4` | Hard cap on agent containers running at once (integer 1-64, `0` = no cap). Spawns past the cap are deferred and retried. **Chats outrank scheduled tasks:** when every slot is full and a chat message arrives, the longest-running task container is killed and retried later. Takes effect on the next container wake, no restart needed. |
| `NANOCLAW_RECONCILE_CONCURRENCY` | `8` | How many sessions the host sweep reconciles in parallel (1-64). Alone this does **not** bound running containers; the cap above does. Takes effect on the next NanoClaw restart. |

Details, anchors and how to verify the cap held: `templates/patch-details/max-active-containers.md` and `templates/patch-details/reconcile-concurrency.md`. **Not yet seen under real load** (the deferral path) — see `docs/lessons-learned/nanoclaw-mnemon.md`.

## ✅ After a CLEAN: what carries over, and what to tell NanoClaw

**Nothing needs to be re-told to NanoClaw by hand.** Every deploy regenerates `pi-bootstrap-patches.md` inside the install (`$NANOCLAW_INSTALL_PATH`), and the admin `claude` session's `/root/CLAUDE.md` points at it. It lists every patch's PASSED/SKIPPED/FAILED status and what a correct fix looks like — including the browser lock, the container cap and reconcile concurrency. Ask the admin session to read it if something looks off.

| Item | After CLEAN | You do |
|:---|:---|:---|
| Concurrency cap, reconcile concurrency, browser lock TTL/wait | Re-applied by `run.sh` from this environment's `.env` (copied into NanoClaw's `.env` / baked into the image) | Nothing. Check `grep NANOCLAW_MAX_ACTIVE_CONTAINERS <install>/.env` if unsure |
| Browser (Playwright MCP + lock) | Re-applied when `BROWSER_CDP_URL` is set | Nothing |
| Telegram and OneCLI skill installs | Restored by replaying the skills' declarative steps; if one is still missing, the deploy **stops before the rebuild** | Run the named skill in a Claude Code session in the install, then redeploy (or `SKIP_SKILL_WIRING_CHECK=1`) |
| Per-group derived agent images | Rebuilt automatically when older than the base | Nothing |
| Codex provider auth | Provider installed (if `NANOCLAW_INSTALL_CODEX=true`) but not authenticated | **Manage Codex Provider** in the action menu |
| Hand-fixes the admin session made to NanoClaw source | **Lost** unless they match a patch's own check | Make sure they were recorded in `pi-bootstrap-patch-fixes.md` (never overwritten), then fold them into the patch in this repo |

## 🔑 Managing OneCLI Credentials

**Manage OneCLI Credentials** in this environment's action menu (`scripts/manage-onecli.sh`) lists, adds, updates and deletes the credentials OneCLI injects into agent requests, so you don't need the dashboard link an agent is handed when it is blocked on an unknown host. Adding one stores a value against a host (and optional path) pattern, injected as a header (`Authorization: Bearer {value}`, `Cookie: name={value}`) or a query parameter. Values are typed hidden and passed over stdin to a `0600` temp file inside the container, never on a command line.

NanoClaw's setup installs the `onecli` CLI into the orchestrator container, so recreating that container removes it while the gateway (and your stored credentials) keep working. If the CLI is missing the menu offers to re-install it using upstream's `add-onecli` skill setup script in `--remote-url` mode, reading `ONECLI_URL` (and `ONECLI_API_KEY`, if present) from NanoClaw's `.env`. Per upstream, an agent group holds only the secrets attached to it, so a new credential is opt-in per agent (menu items 7-8).

**Confirmed live**: the CLI restore, and listing credentials. **Not yet confirmed**: add, update and delete, and menu items 7-8 (`onecli agents grants ...`, which needs gateway 1.44+; this install's gateway has since been upgraded to upstream's pinned 1.45.0). A rejected command's own error is shown as-is. The CLI's flags were read from the `onecli-cli` source at `main`, not from the installed version.

**CLEAN and the skill installs.** `/add-telegram` and `/add-onecli` are upstream skill installs, and CLEAN's hard reset reverts their tracked-file wiring (a reverted gateway install makes NanoClaw crash-loop on every boot). After the patches, a deploy now restores a previously configured Telegram or OneCLI install by replaying the skill's own `nc:copy`/`nc:append`/`nc:dep` directives (never its setup step, which could re-run the OneCLI installer), refreshes them on every CLEAN so stale untracked adapter files don't break `tsc`, re-applies CLEAN's local-edit snapshot file by file, and fails before restarting only if something still can't be recovered (bypass: `SKIP_SKILL_WIRING_CHECK=1`). A post-deploy check also fails loudly on `No gateway provider is registered`. See `templates/patch-details/skill-wiring.md`.

**Gateway unreachable from agent containers.** If `host.docker.internal` resolves to an address that refuses connections (seen on OrbStack), set `ONECLI_GATEWAY_ENDPOINT=<docker bridge gateway IP>` in NanoClaw's own `.env`; a patch reapplied on every deploy rewrites the proxy values the OneCLI provider hands to agent containers (and the network-policy endpoint) to use it (default unchanged). See `templates/patch-details/onecli-endpoint.md`. Verified against a clone of upstream; not yet on a real install.

Don't store a credential for a third-party mirror of a service (e.g. a Redlib instance) unless you'd hand that operator the credential directly — OneCLI sends it to whatever host matches.

## Security Notes

The orchestrator image has no `USER` directive, so NanoClaw's first-run "you are running as root" warning is expected in this container deployment. Docker socket access is already root-equivalent on the host.

- **This does not expand the orchestrator's own trust boundary.** Mnemon runs inside the per-conversation-group agent containers, which — verified directly against NanoClaw's own `src/container-runner.ts` — never hold the Docker socket, never run `--privileged`, and have tightly group-scoped bind mounts to begin with. Adding mnemon inside that same sandbox doesn't give it any access the agent container didn't already have.
- **It does add a new third-party dependency.** `mnemon-dev/mnemon` is a real, independent, Apache-2.0-licensed project (377 stars at last check) — a separate trust relationship from `nanocoai/nanoclaw` itself, running as a single Go binary with filesystem access scoped to whatever the agent container already has (its own group's mounts).
- **The patch mechanism itself is text-editing NanoClaw's own build files** (`container/Dockerfile`, `container/entrypoint.sh`) inside your local clone — verify the patch output yourself after first deploy if you want to confirm exactly what changed, or diff against upstream's own `/add-mnemon` skill output.
- **Credential handling is unchanged by profile selection.** `setup/register-claude-token.sh` registers the Anthropic token into OneCLI's own vault; it does not put it in this environment's `.env` or directly in an agent container.

---

## Agent-container cleanup scope

NanoClaw names conversation-group agent containers `nanoclaw-v2-<group>-<id>` and their images `nanoclaw-agent-v2-*`. `run.sh` scopes `TEARDOWN` and `CLEAN` to containers whose bind mounts trace back to this installation's `$NANOCLAW_INSTALL_PATH`, rather than deleting every container matching that name. This protects another independently installed NanoClaw instance, if one exists outside this repository.

Containers are matched on **both** their name and their image reference. That redundancy is deliberate: `docker ps`'s `{{.Image}}` column resolves a container's image ID to a name at query time and degrades to a bare `sha256:...` when that reference no longer resolves, so a matcher keyed only on the image name can silently miss containers — which it did, for weeks, on a real install.

## 🧊 Per-group agent images (why an old one can quietly outlive a rebuild)

**Read this before concluding that a patched capability "didn't take".** It is the single most misleading failure mode in this environment.

There are two kinds of agent image, and they age differently:

| | Base agent-sandbox image | Derived per-group image |
|---|---|---|
| Tag | `nanoclaw-agent-v2-<slug>:latest` | `nanoclaw-agent-v2-<slug>:<group-id>` |
| Exists for | every install | only groups that installed custom packages |
| Rebuilt by | every `CLEAN` | `run.sh` (only since the fix below), otherwise `ncl groups restart --rebuild` |

A conversation group that installs custom packages — through NanoClaw's own `install_packages` self-modification flow, or `ncl groups add-package` — gets its **own image**, built *from* the base and tagged with that group's ID. NanoClaw stores the tag and uses it directly for every spawn of that group.

Everything this environment patches into the agent sandbox (`whisper.cpp`, `yt-dlp`, `ffmpeg`, mnemon and its ENVs — see "🎙️ Transcribing Audio/Video" and "🧠 Mnemon Integration") goes into the **base**. A group with a derived image keeps running whatever the base looked like on the day its own image was last built. Nothing in pi-bootstrap used to rebuild those, so it could drift arbitrarily far behind — a real install ran a two-week-old derived image against a current base, which is why `whisper-cli` stayed broken and mnemon kept reporting `ollama_available: false` across repeated `CLEAN` deploys, while every check against the base image passed.

What makes this so hard to spot: **replacing the container doesn't help.** It respawns from the same derived image. The symptom is "the image is healthy, the agent isn't, and redeploying changes nothing."

`run.sh` now rebuilds any derived image older than the base after each base rebuild, so this should no longer accumulate. To check by hand:

```bash
# what exists, and how old is each?
docker images --format '{{.Repository}}:{{.Tag}}\t{{.CreatedAt}}' | grep nanoclaw-agent-v2-

# which image is a running agent actually using?
docker ps --filter 'name=nanoclaw-v2-' --format '{{.Names}}\t{{.Image}}\t{{.CreatedAt}}'
```

If a running agent's image isn't `:latest`, any check you run inside it describes *that* image, not the base.

### ⚠️ Don't hand-delete `nanoclaw-agent-v2-*` images that aren't `:latest`

Each one is load-bearing for a specific group, and deleting one breaks that group **silently and completely**. The tag stays in NanoClaw's database, `docker run` fails instantly with exit 125, the captured stderr comes back empty, and NanoClaw's close handler emits nothing at INFO — so there is no error anywhere. The only visible symptom is this, repeating forever while the pending message count climbs and the channel never replies:

```
INFO Spawning container containerName="nanoclaw-v2-<group>-<timestamp>"
...60 seconds later...
INFO Spawning container containerName="nanoclaw-v2-<group>-<timestamp+60>"
```

If a channel has gone unresponsive and the logs look like that, check the group's image still exists before investigating anything else. Recovery — this rebuilds the derived image on the current base and updates the stored tag, and takes several minutes because it reinstalls that group's packages:

```bash
docker exec -it nanoclaw-mnemon bash -lc \
  "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups list"

docker exec -it nanoclaw-mnemon bash -lc \
  "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups restart --id <group-id> --rebuild"
```

Note `pnpm ncl`, not bare `ncl` — in the orchestrator container `ncl` is a pnpm script alias inside NanoClaw's source tree, so it needs both the `cd` and the `pnpm` prefix. (A bare `/usr/local/bin/ncl` does exist inside *agent* containers; different image, different story.)

**Closed:** a deleted or never-built derived image is now detected via the tag list `run.sh` records under `data/`, and rebuilt automatically — on CLEAN unconditionally, and on any deploy where the image turns out to be missing. If the rebuild itself fails, the manifest and the deploy output both say the group is silently down and give the one-line `docker tag` unblock.

---

## 📖 Optional: Karpathy LLM Wiki

The gist's Obsidian-facing piece splits into two parts, only one of which is custom:

- **Generating the wiki content is a first-party NanoClaw skill**, [`/add-karpathy-llm-wiki`](https://github.com/nanocoai/nanoclaw/blob/main/.claude/skills/add-karpathy-llm-wiki/SKILL.md) (bundled in the main `nanocoai/nanoclaw` repo, following [Karpathy's public LLM Wiki gist](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f)) — an LLM-maintained, cross-linked markdown knowledge base per conversation group (`wiki/`, `sources/`, `index.md`, `log.md`), explicitly designed as "a git-backed markdown directory." Nothing about the output format is Obsidian-specific — any markdown reader works (VS Code, Logseq, GitHub's own renderer, plain `cat`) — Obsidian is just the pattern doc's suggested viewer (it name-drops Web Clipper, graph view, the Dataview plugin).
- **Only the sync leg is genuinely custom**: the gist author's own iCloud + `rsync` pipeline from a personal Mac Mini to their own Obsidian vault. That's inherently tied to one person's device setup — not something pi-bootstrap can generically automate. If you want the wiki synced somewhere specific, that's a manual step on top of the plain markdown files this skill produces.

**What this environment scaffolds vs. what stays interactive**: `./scripts/scaffold-wiki.sh <group-folder>` creates the mechanical, non-collaborative half — `wiki/`, `sources/`, empty `index.md`/`log.md` — for one group, idempotently (safe to re-run). The rest of the upstream skill (choosing a domain, designing the schema, writing a tailored `container/skills/wiki/SKILL.md`, wiring a CLAUDE.md section) is explicitly collaborative by its own design — it discusses the domain with you before writing anything, which unattended scripting can't replicate without producing a generic, shallow wiki. Run `/add-karpathy-llm-wiki` yourself in a Claude Code session against the group for that part; `scaffold-wiki.sh`'s own output prints the exact command.

**Note on how this differs from the gist's own wiki**: `/add-karpathy-llm-wiki` compiles wiki pages straight from raw sources you feed it. In the gist's actual pipeline, the wiki is downstream of mnemon instead — pages are synthesized from mnemon's already-extracted facts, not raw sources directly (see `GIST-PARITY.md`'s embeddings section for the full breakdown, quoted from the gist). Both produce a markdown wiki; the gist's version has an extraction step (mnemon) in between that this environment's scaffolding doesn't replicate.

**A discrepancy worth knowing about**: the skill's Step 3c, as currently documented upstream, edits the group's `CLAUDE.md` directly. But NanoClaw's `container-runner`/`claude-md-compose.ts` now regenerates `CLAUDE.md` fresh on every container spawn (its own header comment: *"Composed at spawn — do not edit. Edit CLAUDE.local.md for per-group content."*) — so a marker-based edit landing in `CLAUDE.md` would silently vanish on the next restart. This looks like the skill doc predates that compose refactor. `scaffold-wiki.sh` flags this in its own output; verify which file the skill actually wrote to afterward, and move the wiki section into `CLAUDE.local.md` if it landed in `CLAUDE.md`.

**"Add sources via Telegram" doesn't mean the file has to travel through Telegram.** The pattern's own doc literally says *"drop new sources into the raw collection; the LLM processes them"* — `sources/` is a plain directory at `$NANOCLAW_INSTALL_PATH/groups/<group>/sources/`, bind-mounted to your host filesystem like everything else here, so `cp`-ing a file straight into it works fine. The catch: NanoClaw's agent only acts on inbound messages — there's no background process watching `sources/` for new files and reacting on its own (verified against both the pattern doc and NanoClaw's own architecture; neither describes a file-watcher). So the real workflow is: drop the file into `sources/` yourself, then send a message on whichever channel the group uses — e.g. *"I just added `report.pdf` to sources/, please ingest it"* — since that message, not the file's arrival, is what actually wakes the agent up to go read and process it. Telegram is just the natural place to have that conversation, not a requirement on how the file itself gets there.

**More complete alternatives exist — it's an ecosystem, not one project**: at least five independent implementations of the same Karpathy pattern exist outside NanoClaw (`nvk/llm-wiki`, `praneybehl/llm-wiki-plugin`, `ussumant/llm-wiki-compiler`, `lucasastorian/llmwiki`, `Pratiyush/llm-wiki`), none built on each other. See `GIST-PARITY.md` for the full comparison — including the one that matters most if you want to actually integrate one here: `lucasastorian/llmwiki` uses an MCP server rather than a Claude Code plugin, which sidesteps the open question the other four share (whether Claude Code's plugin-install mechanism even works inside NanoClaw's agent-runner container) by reusing the same MCP-server-registration pattern NanoClaw's own `/add-ollama-tool` already proves out.

---

## 🚀 Launching Claude CLI Directly (Skills, Ad-Hoc Questions, etc.)

Beyond the setup wizard, you can start an interactive Claude Code session against the orchestrator's own NanoClaw checkout at any time — this is how you run skills like `/add-karpathy-llm-wiki` (above), re-run `/add-mnemon` (already applied automatically by this environment, but useful to know it's there), or just ask Claude something about the codebase directly:

```bash
docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"
```

**`/root`, not `$NANOCLAW_INSTALL_PATH`** — deliberately. This container runs as root with no explicit `WORKDIR`, so a plain, unwrapped `docker exec -it nanoclaw-mnemon bash` lands you at `/root` by default — and Claude Code's own conversation continuity is scoped to the *exact* directory a session was launched from, not to the container as a whole. If your very first admin session here started that way (the common case, before this exact command existed as documented instruction), your real conversation history lives at `/root`; running this command from any other directory would either start a second, parallel conversation or hit Claude Code's own "This conversation is from a different directory" error on `--continue`/`--resume`. Confirmed directly against a real deploy, not assumed — a version of this command that instead cd'd to `$NANOCLAW_INSTALL_PATH` looked equally plausible on paper but pointed at the wrong directory in practice.

**This lands you in a persistent, detachable tmux `claude` session**, not a fresh shell each time — `nanoclaw-claude-tmux.sh` (baked into the image, see `scripts/claude-tmux.sh`) runs the same grouped-session pattern as the standalone `claude-cli` environment's own login shell: the first connection ever (or the first since the container last restarted) creates the base `claude` session running `claude --continue`; every connection after that groups a new, independent window onto it instead of forcing every simultaneous `docker exec` to watch the same window. Detach with the usual tmux prefix (`Ctrl-b d`), or just close the terminal — either way the conversation keeps running, and the next connection resumes it. Reattach directly without going through the wrapper: `docker exec -it nanoclaw-mnemon tmux attach -t claude`.

**Which model that session's `claude` launches with**: unset (the default) lets Claude Code pick its own default model. Pin one via "Choose Claude Model" in `deploy.sh`'s menu (`scripts/choose-model.sh` — writes `CLAUDE_MODEL` to `.env` and recreates the container, since `docker run -e` only takes effect at container creation) or by editing `CLAUDE_MODEL` in `.env` directly. **Only affects this admin session** — see "Changing a Telegram/Discord Group's Own Model" below for NanoClaw's own per-group setting, a completely separate mechanism. One consequence of "recreates the container" worth knowing: the base `claude` tmux session dies with the old container, so the *next* connection creates a fresh one with the new model — but if you reconnect to an *already-running* base session (grouped onto it, not creating it), you're still talking to whichever model was active when that session was created, regardless of what `.env` currently says. `docker exec ${CONTAINER_NAME:-nanoclaw-mnemon} tmux list-sessions` shows whether a base session is already up; `docker exec ${CONTAINER_NAME:-nanoclaw-mnemon} env | grep CLAUDE_MODEL` shows what's actually baked into the running container. Don't trust asking `claude` itself "which model are you" to check this — a model's own self-report is not a reliable way to verify what's actually running; use `/status` inside the session instead, or the two commands above from the host.

**Changing a Telegram/Discord Group's Own Model**: entirely separate from the admin-session setting above, and not something `CLAUDE_MODEL`/"Choose Claude Model" ever touches. NanoClaw stores each group's model in its own database, set via NanoClaw's own `ncl` CLI:

```bash
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups list"
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups config update --id <group-id> --model claude-sonnet-4-6"
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups restart --id <group-id>"
```

`ncl` is a `pnpm` script alias inside NanoClaw's own source (`package.json`'s `"ncl": "tsx src/cli/client.ts"`), not a global binary — bare `ncl ...` from a plain shell fails with "command not found" regardless of correctness; it needs both the `cd` into `$NANOCLAW_INSTALL_PATH` and the `pnpm` prefix. The change takes effect on that group's own restart (not the orchestrator's), and covers every Telegram/Discord group wired to the same agent group at once. Same self-report caveat as above applies here too: after changing it, don't trust the bot's own "which model are you" answer — confirmed directly that it can keep reporting the *previous* model as stale metadata even after the change genuinely took effect; check with `docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm ncl groups config get --id <group-id>"` instead.

**This session's history is NOT persisted** — `/root/.claude` lives only on the container's own ephemeral writable layer, with no dedicated named volume backing it. It survives a plain `docker stop`/`start`, but any container *recreation* (`CLEAN`, `TEARDOWN`+redeploy, or "Choose Claude Model"'s own stop+rm+relaunch) starts that history over from nothing. This is a deliberate tradeoff, not an oversight — a prior attempt at persisting it via a Docker named volume ran into a host-specific Docker-implementation bug (see `docs/lessons-learned/nanoclaw-mnemon.md`) and wasn't worth the added fragility for something you can already treat as disposable.

**A fresh session (no history to draw on) still knows basic facts about its own environment** — `/root/CLAUDE.md`, regenerated on every container start (see `scripts/entrypoint.sh`), tells it which container it's running in, `$NANOCLAW_INSTALL_PATH`, and that it's a separate conversation from NanoClaw's own chat-platform one. This is Claude Code's own standard project-context mechanism (any `CLAUDE.md` in a session's launch directory is read automatically), not something specific to memory/history — it's there regardless of whether `--continue` found anything to resume.

**Discovering what's available**: NanoClaw ships its own skills under `.claude/skills/` in its checkout — list them directly from outside the session:

```bash
docker exec nanoclaw-mnemon ls "$NANOCLAW_INSTALL_PATH/.claude/skills/"
```

Or, once inside an interactive `claude` session, type `/` on its own — Claude Code's own command palette lists every available slash command, built-in and skill-provided alike, with a one-line description each, and autocompletes as you keep typing.

---

## 📡 Adding Channels

**Channels are no longer standalone `setup/add-*.sh` scripts** — a recent upstream NanoClaw change moved every channel (Telegram, WhatsApp, Discord, Slack, Signal, Teams, iMessage) out of trunk entirely ("NanoClaw doesn't ship channels in trunk", per the skills' own docs) and into Claude Code skills that pull the adapter code in on demand. If you've seen older instructions (or an older version of this README) telling you to `bash setup/add-telegram.sh`, that script genuinely no longer exists — this isn't a bug in your install.

**Current procedure** — same interactive session as above:

```bash
docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"
```

Then, inside that session, run the skill for whichever channel you want: `/add-telegram`, `/add-whatsapp`, `/add-discord`, `/add-slack`, `/add-signal`, `/add-teams`. (iMessage isn't offered in container mode regardless — see "Deployment Modes" above.) Each one walks you through it interactively:

1. Copies in that channel's adapter code and installs its pinned dependency.
2. Asks for whatever credential that channel needs (e.g. Telegram: create a bot via **@BotFather**, paste the token it gives you).
3. Restarts the service automatically so the new adapter loads.
4. Runs a pairing/linking handshake so the service knows which chat to treat as yours (Telegram/Discord: a one-time code you send back to the bot; WhatsApp: a QR code or pairing code, same as linking a new device).

Once pairing completes, that channel is live. See each skill's own troubleshooting section (visible in the session's own output while it runs) if a step fails.

**Telegram group pairing that never seems to register**: before suspecting a code/pairing bug, check the bot's own row in the group's member list — if its Group Privacy badge reads "has no access to messages," a plain `@botname CODE` message (no leading slash) is silently dropped and never reaches the bot at all, with no trace in any log. This is a separate BotFather setting from "Allow Groups," takes effect immediately (no remove/re-add needed), and is the single most useful thing to check first. Full gotcha and how it was diagnosed: [`docs/lessons-learned/nanoclaw-mnemon.md`](../../docs/lessons-learned/nanoclaw-mnemon.md#gotchas-hit-executing-this-recipe).

### Sharing an existing agent's memory/wiki with a 2nd chat

**The core insight**: mnemon's memory (and everything else about an agent — its `CLAUDE.md`/workspace, its `groups/<folder>/` files) is keyed by **`agent_group_id`**, never by messaging group, channel, or platform. A Telegram DM, a Telegram group, and a Discord channel can all point at the same `agent_group_id` and will transparently share the same mnemon data dir and workspace. Session history (the actual message log) stays independent per messaging group unless you explicitly set `session_mode: agent-shared`.

So "give this new chat the same memory/wiki as an existing one" is never a mnemon-specific operation — it's just **wiring the new messaging group to the existing agent group's folder instead of creating a new one**, using `/manage-channels`'s `wire-to:<folder>` mechanism (same session as "Adding Channels" above). That mechanism is documented purely in terms of session/workspace sharing; it's worth knowing it's also how you deliberately share mnemon memory, since nothing else says so.

One Telegram-specific wrinkle: Telegram's Bot API has no 3-way DM (bot cannot create a group with two named humans) — to get bot + 2 people in one chat you need a real Telegram group, created by a human, with the bot added as a member. A pairing code posted in that group (`--intent wire-to:<existing-folder>` when issuing it) then a `register` step with `--folder <existing-folder>` completes the wiring, same as any other channel.

Confirmed persistent across both FAST and CLEAN deploys — the wiring lives in `data/v2.db` and the shared memory under `groups/<folder>/`, both outside anything a deploy touches (see "💾 Data Directories" below). Full worked recipe and verification: [`docs/lessons-learned/nanoclaw-mnemon.md`](../../docs/lessons-learned/nanoclaw-mnemon.md#sharing-an-agents-memorywiki-across-a-2nd-messaging-group).

---

## 💬 Talking to NanoClaw via Terminal (No Channel Needed)

NanoClaw ships a genuine, always-on **CLI channel** — zero credentials, no Telegram/WhatsApp/Discord pairing needed at all, found directly in its own source (`src/channels/cli.ts`):

```bash
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm run chat"
```

Opens a live, interactive terminal chat session against a local Unix socket (`data/cli.sock`) the daemon always listens on — routes through the exact same message pipeline as any other channel (mnemon, hooks, everything works identically).

A few things worth knowing:

- **Single-client**: only one terminal can be connected at a time — opening a second `pnpm run chat` session kicks the first one off with a "superseded" notice.
- **Which group it talks to**: by default, whichever agent group the CLI channel is currently wired to — not automatically the same group your Telegram (or other channel) conversation uses. If nothing's wired yet, `/new-setup`'s `cli-agent` step creates a dedicated scratch group for it (folder `cli-with-<your-name>`); otherwise wire it to an existing group via `/manage-channels`, same as any other channel.
- **Trusted by design**: the socket is `chmod 0600` (owner-only), so "connected to the socket" is treated as operator-level trust — this is the same socket the `ncl` CLI itself uses (see "Adding Channels" above and the roles/approvals discussion earlier in this README).

---

## 🌐 SSH'ing in from Another macOS Machine

Yes, this works — it's just Docker underneath, so the normal remote-Docker approach applies once you can reach the host machine at all:

**SSH to the host, then `docker exec` from there**: `ssh you@<host>` followed by the exact same command from "Launching Claude CLI Directly" above (`docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"`) — no different from running it locally, since you're now just a normal shell session on the host itself.

**Would Claude then be able to open a browser back on your own Mac (the one you SSH'd *from*)?** No. Even a Claude session running natively on the host (not in a container) can only open a browser on a display *that host* can reach, and a plain SSH session has no display at all by default — no `DISPLAY`, no GUI forwarding, unless you specifically set it up. X11 forwarding (`ssh -Y`) can pipe a *Linux* GUI app's window back to your Mac via XQuartz, but that solves the wrong problem here: Safari is a native macOS app, not something X11 forwards, and Claude's own copy-paste-the-URL flow (see "First-Time Setup" above, and "Why Can Claude Open a Browser on My Mac, But Not Inside Docker?" further up) is exactly the same mechanism whether you're local or remote — it prints a URL, you paste it into whichever browser is actually in front of you on the machine you're physically sitting at.

**In short**: SSH in, `docker exec` in, use the printed-URL copy-paste flow the same way you would sitting at the host directly — don't expect a browser to pop up on your remote Mac's own screen either way.

---

## 💾 Data Directories

Persistent data lives inside the install path and survives `TEARDOWN` **and** `CLEAN` (see the callout below — this wasn't always true):

| Directory | Contents |
|-----------|---------|
| `$NANOCLAW_INSTALL_PATH/groups/` | Per-group files: conversation history, mnemon's persistent memory graph (nested under each group's `.claude/mnemon/`), transcripts, CLAUDE.md, and — if scaffolded — each group's `wiki/`/`sources/` (see "Optional: Karpathy LLM Wiki") |
| `$NANOCLAW_INSTALL_PATH/data/` | Sessions, message database, task scheduler database, IPC streams |
| `$NANOCLAW_INSTALL_PATH/.env` | Anthropic/channel credentials NanoClaw's own wizard collected |
| `$NANOCLAW_INSTALL_PATH/store/` | Channel session state (e.g. WhatsApp pairing) |
| `$NANOCLAW_INSTALL_PATH/models/` | Whisper model file(s), if you've set up transcription (see "Transcribing Audio/Video" above) — untracked by git same as everything else here, so it survives `CLEAN` too; safe to skip backing up since it's just a re-downloadable model file |
| `$NANOCLAW_INSTALL_PATH/.claude-admin/` | The orchestrator's own admin `claude` session — `home/` is bind-mounted to `/root/.claude` (conversation history), `claude.json` to `/root/.claude.json` (OAuth/MCP/onboarding state). See "🧩 What Runs Where" above. |

> **Fixed bug, worth knowing about if you deployed before this fix**: `CLEAN` used to `rm -rf` the entire install path and re-clone from scratch, destroying `groups/`, `data/`, `store/`, and `.env` right along with it — including any scaffolded wiki. That's since been fixed (`run.sh` now hard-resets NanoClaw's git-tracked source with `git reset --hard` instead of deleting the directory, which by construction never touches the paths above — they're all in NanoClaw's own `.gitignore`, so `.env`/`groups/`/`data/`/`store/`/`dist/` are simply invisible to git operations). If you hit the old behavior and lost data, there's no recovery path here — this note is so it doesn't happen again, not a way to undo it.

The install directory's own NanoClaw source is safe to treat as disposable (`CLEAN` keeps it in sync with upstream); the directories above are the actual state worth backing up separately regardless, since a fixed `CLEAN` is not a substitute for real backups.

---

## 🎛️ Deployment Policies

| Policy | Action |
|--------|--------|
| `FAST` | Start the orchestrator container if stopped; skip if already active. On first deployment, clones NanoClaw and applies the selected setup profile. |
| `STOP` | Stop the orchestrator container (agent containers keep running) |
| `TEARDOWN` | Stop the orchestrator + remove this install's agent containers (scoped by mount path); data and install path untouched. |
| `CLEAN` | Rebuild the orchestrator image, remove this install's agent containers, hard-sync the source to latest upstream (git-tracked files only), apply the selected profile, rebuild and restart an existing installation. Use this when switching profile. |
| `INFO` | List data directories with sizes and useful commands (scrollable via `less` in an interactive terminal) |
| `WIPE` | Delete `groups/` and `data/` only (install dir preserved) |

---

## ⬆️ Upgrading NanoClaw Without Redoing Setup

Two different things can look like "upgrading" — worth being precise about which is which, though as of the `CLEAN` fix above, neither one forces you to redo setup on an existing install anymore:

- **`CLEAN` hard-syncs NanoClaw's source to latest upstream** (`git fetch` + `git reset --hard @{u}`, replacing an earlier version that `rm -rf`'d and re-cloned the whole install path — see the fixed-bug callout under "Data Directories" above), then reapplies pi-bootstrap's own patches (mnemon, media-tools, the OrbStack gateway fix, the nohup-autostart fix) to that tree, and rebuilds/restarts if this was an existing install. It's still the mechanism for pi-bootstrap's own patch maintenance (a `MNEMON_VERSION` bump, a fix to `run.sh` itself), but you can now also reach for it as a general "get me on latest" button — it no longer discards your groups, data, credentials, or wiki, and no longer forces the wizard to run again on an existing install. What it does *not* do: preserve any manual edits you made directly inside the NanoClaw checkout yourself — `reset --hard` discards those, since it forces the tree to exactly match upstream's latest commit.
- **NanoClaw's own `/update-nanoclaw` skill is the more careful upgrade path**, for when you specifically want that carefulness: run it from an interactive Claude Code session against the orchestrator (see "Launching Claude CLI Directly" above). It fetches upstream changes, creates a backup branch + tag first, shows a diff preview before touching anything, then merges/cherry-picks/rebases them into your *existing* checkout and validates the result (`pnpm run build`/`pnpm test`) — which matters if you've made local changes inside the checkout you want kept, or just want to review what's changing before it lands.

**In short**: both are now safe to run without losing your setup. `CLEAN` is the "just get me on latest, I don't need to review it" button (and remains the one to reach for after a `MNEMON_VERSION` bump or a `run.sh` change); `/update-nanoclaw` is the "show me a diff first, and don't discard any local edits" button. Pick based on how much you want to review, not out of fear of losing anything — that fear was legitimate before the fix above, it no longer is.

> **Confirmed end-to-end**: a real `CLEAN` run against an existing install with real data — data survived, and the wizard was correctly skipped in favor of an in-place rebuild+restart.

> **Fixed bug, worth knowing about if you deployed before this fix**: "rebuilds ... if this was an existing install" above used to only mean NanoClaw's own orchestrator (`pnpm run build` — a plain `tsc` compile of the host-side TS). It never rebuilt the **agent-sandbox Docker image** (`nanoclaw-agent-v2-<slug>:latest`, built from `container/Dockerfile`) — a completely separate artifact that's what every group's agent containers actually run from. That meant `apply_mnemon_patch`/`apply_media_tools_patch`'s own edits to `container/Dockerfile` sat there unused on any install that already existed before those patches were added — a fresh install's wizard bakes them in during its one-time first build, but `CLEAN` on an existing install never re-triggered that build at all. Caught this via a live report: an agent had no `yt-dlp`/`ffmpeg`/`whisper-cli` available months after the media-tools patch shipped, and had to improvise a workaround that (per "Where Can an Agent Actually Write Persistent Data?" above) couldn't survive a respawn either, since none of the locations it used were one of the three persistent mounts. `run.sh`'s `CLEAN` path now also calls NanoClaw's own `container/build.sh` (the same entry point `setup/auto.ts` itself uses when it needs to rebuild post-container-step) right after the orchestrator rebuild, so the patched Dockerfile actually gets built — the next agent container any group spawns just picks up whatever that image tag now resolves to, no further restart needed since agent containers are already ephemeral, spawned fresh per session. **If you deployed before this fix, one `CLEAN` run now is what actually bakes in `yt-dlp`/`ffmpeg`/`whisper-cli` for the first time** — everything up to now was running on the plain upstream image regardless of what the Dockerfile patch said.

> **Fixed bug, was a known gotcha — `CLEAN` used to silently strip any channel/provider skill's wiring.** NanoClaw's Claude Code skills (`/add-telegram`, `/add-whatsapp`, `/add-discord`, `/add-ollama-provider`, etc.) install themselves by copying in new **untracked** source files (e.g. `src/channels/telegram.ts`) *and* editing existing **tracked** trunk files — a self-registration import appended to `src/channels/index.ts`, a new dependency line in `package.json` (and `pnpm-lock.yaml`, if the skill's own installer ran `pnpm install` afterward). `git reset --hard @{u}` (what `CLEAN` runs above) only discards uncommitted changes to tracked files — it can't touch the untracked new files at all, so they were left behind looking completely intact, while the import/dependency edits that actually wired them in got silently reverted. The result: the channel looked fully installed on disk, but never loaded — no error, no warning, nothing in the logs, `registerChannelAdapter(...)` for that channel simply never ran again. Confirmed against a real deploy: Telegram went completely silent after a `CLEAN`, root-caused by exactly this (`src/channels/index.ts`'s own `import './telegram.js'` line, and `@chat-adapter/telegram` in `package.json`, both reverted; every `telegram*.ts` file still present).
>
> **Now auto-preserved**: `run.sh` snapshots any locally-modified tracked files (`git status --porcelain` filtered to non-untracked entries) as a patch right before the reset, then tries to reapply that patch afterward. In the common case — nothing upstream touched the same lines — this restores the channel/provider wiring automatically, no manual step needed. Verified directly (a throwaway repo simulating this exact scenario) that the reapply is clean when upstream changes an unrelated file, and cleanly falls back rather than corrupting anything when upstream genuinely touches the same lines: if the patch doesn't apply, `run.sh` says so, tells you which files, and leaves the saved patch on disk at a printed path — re-run the relevant channel/provider skill (e.g. `/add-telegram` again) in that case to restore the wiring by hand. If you have more than one channel/provider installed, the warning lists every affected file, not just one.

---

## 🖥️ Desktop Integration

On a Pi with a desktop environment, run once from the repo root:

```bash
./install-desktop-entries.sh
# or just this environment on its own:
bash lib/run-install-desktop.sh environments/nanoclaw-mnemon
```

This installs a **NanoClaw AI** entry. Skipped entirely on macOS (Linux-only, like every environment's desktop entries in this repo — see the main README's "Desktop Menu Integration" section).

---

## 💡 Useful Commands

```bash
# Orchestrator status and live logs
docker ps --filter name=nanoclaw-mnemon
docker logs -f nanoclaw-mnemon

# Restart after a config change
docker restart nanoclaw-mnemon

# Add messaging channels / update the Anthropic API key
docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"
# then, inside that session: /add-whatsapp, /add-telegram, /add-discord, etc.
# (channels aren't shipped as setup/add-*.sh scripts anymore — see "Adding Channels" below)
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && bash setup/register-claude-token.sh"

# List this install's agent containers
docker ps --filter name=nanoclaw-agent

# Find a specific group's own live agent container (needed for the mnemon commands below)
docker ps --filter "name=nanoclaw-v2-" --format '{{.Names}}\t{{.Status}}'

# Confirm mnemon is installed in the agent sandbox image
docker exec nanoclaw-mnemon docker run --rm --entrypoint mnemon nanoclaw-agent:latest --version

# Check mnemon's own embedding coverage / whether Ollama is actually reachable right now
# (see "Verifying Ollama & Mnemon Are Actually Being Used" above)
docker exec -it <agent-container-name> mnemon embed --status
docker exec -it <agent-container-name> mnemon embed --all      # backfill after enabling Ollama late
docker exec -it <agent-container-name> mnemon status            # general memory statistics

# Ollama itself (runs on the host, not in a container — see "Mnemon Integration" above)
ollama list
ollama pull nomic-embed-text
curl -s http://localhost:11434/api/embeddings -d '{"model": "nomic-embed-text", "prompt": "test"}'

# Open an interactive shell instead of prefixing every command with docker exec
docker exec -it nanoclaw-mnemon bash

# Chat with NanoClaw directly from a terminal, no channel needed (see
# "Talking to NanoClaw via Terminal" above)
docker exec -it nanoclaw-mnemon bash -lc "cd \$NANOCLAW_INSTALL_PATH && pnpm run chat"

# Transcribe a video (see "Transcribing Audio/Video" above) — run these inside
# the interactive shell above, or prefix each with docker exec -it ... bash -lc
yt-dlp -x --audio-format wav -o audio.%(ext)s "<video-url>"
ffmpeg -i audio.wav -ar 16000 -ac 1 audio-16k.wav
whisper-cli -m "$NANOCLAW_INSTALL_PATH/models/ggml-base.bin" -f audio-16k.wav -otxt -of transcript

# Scaffold a Karpathy LLM Wiki for one group (see "Optional: Karpathy LLM Wiki" above)
./scripts/scaffold-wiki.sh <group-folder>

# Re-run mnemon setup for one group immediately, no chat message needed
# (see "Mnemon Integration" above) — finds/prompts for the group for you
./scripts/reload-mnemon.sh

# Launch an interactive Claude Code session against the orchestrator's own
# checkout — run skills (/add-karpathy-llm-wiki, /add-mnemon), or just ask
# Claude something directly (see "Launching Claude CLI Directly" above)
docker exec -it nanoclaw-mnemon bash -lc "cd /root && nanoclaw-claude-tmux.sh"

# List every skill NanoClaw ships (or type `/` inside an interactive claude
# session for the same list with descriptions and autocomplete)
docker exec nanoclaw-mnemon ls "$NANOCLAW_INSTALL_PATH/.claude/skills/"
```

NanoClaw itself has no default web UI — there's no `http://<host-ip>:3081` to visit unless you've separately added its optional `/add-dashboard` skill. Want a browser chat UI for Ollama? See the standalone `chat-frontends` environment instead.

---

## What's Verified vs What Isn't

Verified directly against a real deploy, not assumed:
- The mnemon patch's exact text output, byte-for-byte, against the *actual current* `container/Dockerfile` and `container/entrypoint.sh` fetched live from `nanocoai/nanoclaw` — both insertions land exactly where and as the upstream skill file specifies.
- Idempotency — reapplying the patch against already-patched files correctly detects and skips both steps, no duplication.
- The full `FAST`/`CLEAN` control flow end-to-end, including a real `git clone`, real patch application, real `docker build`/`run`/mount/port sequence, the interactive `nanoclaw.sh` wizard running to completion inside a real container (Anthropic OAuth sign-in, root warning, Telegram channel pairing), and a real chat message getting a real model response.
- The cross-environment agent-container sweep filtering, against synthetic mount data covering exactly the "both environments deployed at once" collision case.
- Mnemon's own `mnemon embed --status` step, working correctly inside this containerized agent sandbox — including the Ollama install prompt and reachability checks. `ollama_available: true` specifically (i.e. mnemon's embed pipeline actually succeeding end-to-end) was not directly confirmed in this environment's own build/test process — `mnemon embed --status` is exactly how to check it yourself after pulling the embedding model.
- **Two wrong turns before the real fix, all found only by testing against a real live deploy, not by reading docs**: (1) `mnemon setup --target claude-code --yes --global` (this environment's original patched invocation) ran without erroring on every container start, but a real group's own `~/.claude/settings.json` showed only NanoClaw's own memory hooks after real use — no mnemon ones. (2) The first fix for that, bare `mnemon setup --yes` (reasoned from mnemon's own README, which shows no `--target`/`--global` for its Claude Code section specifically, unlike every other integration it documents), turned out to be wrong too — confirmed by running `mnemon setup` interactively inside a real agent-sandbox container: it auto-detects Claude Code correctly and *does* write hooks, but to a project-local `.claude/settings.json` relative to entrypoint.sh's own working directory (`/workspace/group`), not the global `~/.claude/settings.json` NanoClaw actually bind-mounts and Claude Code actually reads. (3) `mnemon setup --yes --global` (no `--target claude-code`) is the actual fix — confirmed twice over on a real Mac deploy: first live inside the agent-sandbox container by hand, then end-to-end after a fresh `CLEAN` redeploy, where a real group's `~/.claude/settings.json` came back with mnemon's hooks present alongside NanoClaw's own. `./scripts/reload-mnemon.sh`'s no-argument group auto-discovery (queries `data/v2.db`'s `agent_groups` table, auto-picks or prompts) was also confirmed working against that same real install. This environment's own docs are not a substitute for testing the actual live behavior of a third-party tool, even when those docs seem authoritative.
- Several genuine, non-obvious bugs found and fixed only by testing against a real OrbStack/macOS deploy rather than synthetic stubs — see the git history for `run.sh`, `patch-host-gateway.cjs`, and `patch-nohup-autostart.cjs` if you want the full diagnostic trail for any of them: NanoClaw's own nohup-fallback service-start step (writes but never runs its own wrapper), `systemctl`-based channel-installer restarts silently no-op'ing (no real systemd in this container), OrbStack's `host.docker.internal`/`host-gateway` resolving to a different address than the one its own port-publishing actually uses, and `/tmp` not being shared between this container and the host (breaking OneCLI's own certificate hand-off to spawned agent containers).
- `CLEAN` no longer wiping `.env`/`groups/`/`data/`/`store/` — confirmed against a real existing install with real data (including a scaffolded wiki): running `CLEAN` no longer destroys any of it, and the setup wizard is correctly skipped in favor of an in-place rebuild+restart.
- Container timezone following the host — confirmed directly against a running container's own `date` output after a fresh container creation.
- Recovery from an install path with no `.git` directory — confirmed against a real one, not a synthetic case: a Time Machine restore had skipped invisible files/directories entirely, leaving all of NanoClaw's own visible source back but no `.git`, which made both `pull` and `reset --hard` fail with `fatal: not a git repository`. The fresh-clone-with-data-preserved fallback correctly recovered it, and the subsequent `CLEAN` left `.env`/`groups/`/`data/`/`store/` untouched.
- `jq` being required by channel skills (`/add-telegram` and presumably every other channel skill that validates a credential via `curl | jq`) — confirmed directly: a real `/add-telegram` run failed at exactly that step with the missing binary, adding it to the Dockerfile and rebuilding let the same skill run past credential validation.
- `CLEAN` never rebuilding the agent-sandbox image for an existing install — confirmed via a live report of an agent with none of the media-tools patch's binaries available months after it shipped. Root-caused to `CLEAN`'s existing-install path only ever rebuilding the orchestrator (`pnpm run build`), never NanoClaw's own separate agent-sandbox Docker image; fixed by also calling `container/build.sh` there.
- The `whisper.cpp` build itself failing outright on arm64 — confirmed against a real build log: Debian bookworm's default GCC 12 hits a known incompatibility in ggml's ARM NEON fp16 codepath (`inlining failed in call to 'always_inline' ... target specific option mismatch`). Fixed by building with `clang` instead, in both the orchestrator's own Dockerfile and the agent-sandbox patch.
- The bundled `yt-dlp` failing outright with `python3: No such file or directory` — confirmed against a real run. The Dockerfile was downloading the plain `yt-dlp` release asset, which despite the "standalone, dependency-free" comment above it is actually a zipimport script (shebang `#!/usr/bin/env python3`) that still needs a system python3 on PATH — this image doesn't have one, by design. Fixed by picking the real self-contained `yt-dlp_linux*` binary via `uname -m` at build time instead — this orchestrator image is built on whatever host runs it (arm64 on a Raspberry Pi or Apple Silicon Mac, amd64 on an Intel Mac via OrbStack/Docker Desktop), so a single hardcoded asset would only have been correct for one of them.
- `CLEAN`'s local-edit-preservation step (the one that protects `/add-telegram`-style channel skill wiring from being wiped) silently swallowing fixes to the Dockerfile patches themselves — confirmed against a real `CLEAN` run whose own output showed it happening: the step snapshotted the (stale, pre-fix) `container/Dockerfile`, hard-reset the checkout, then reapplied that stale snapshot verbatim, so `apply_media_tools_patch()`'s idempotency check saw the old broken `yt-dlp` line again immediately and skipped re-patching — meaning the `yt-dlp`/python3 fix above could never actually land via `CLEAN`, and neither could any future fix to either Dockerfile-patching function. Fixed by excluding `container/Dockerfile`/`container/entrypoint.sh` from that snapshot/reapply mechanism, since both are already owned and unconditionally regenerated by `apply_mnemon_patch`/`apply_media_tools_patch` right after the reset.
- The post-deploy summary (`lib/info-lib.sh`, invoked via `lib/run-info.sh`) garbling its own emoji into raw hex-byte escapes (`<F0><9F><93><81>` etc.) when this environment's `run.sh` is invoked directly rather than through `deploy.sh`'s menu — confirmed against a real run's captured output. Root cause: `lib/locale-lib.sh` (which forces a UTF-8 locale specifically to prevent this) is sourced by `deploy.sh` and the other top-level entry scripts, but no per-environment `run.sh` — including this one — ever sourced it, so a shell with no UTF-8 locale already active hits exactly the failure mode `locale-lib.sh`'s own header comment describes. Fixed by sourcing it early in this environment's `run.sh`. The same gap exists in every other environment's `run.sh` in this repo (none of them source it either) — not fixed here since it wasn't reproduced against those, but the same one-line fix applies if it comes up.

**Not independently re-verified**: the identical `rm -rf`-based CLEAN data-loss bug and the missing-`.git` recovery fallback were also fixed in the plain `nanoclaw` environment's `run.sh` (both `container` and `host` mode branches), reasoned through against the same upstream `.gitignore` and mirroring the pattern already confirmed above — but not independently tested against a real plain-`nanoclaw` deploy in this session.

**Still not directly confirmed**: that `whisper-cli`/`yt-dlp` actually run correctly end-to-end once the build succeeds (the build itself was the part that failed and got fixed — a successful compile doesn't by itself prove the binary transcribes correctly), and that the agent can genuinely reach a model file placed under a group's own `models/` folder. Worth confirming on your own first successful `CLEAN` after this fix.

**Confirmed working, live, end-to-end**: the agent-improvised rootless path, in both its forms — first `yt-dlp` binary + `ffmpeg-static` + `@xenova/transformers` (WASM) + `wavefile`, then upgraded to a real, native `whisper.cpp` binary (prebuilt release + a manually-extracted `libgomp` `.deb`) — all inside `/workspace/agent`. A real agent downloaded a real GGML model and produced a real transcription with genuine `whisper.cpp`, independent of anything this repo builds. The persistence claim (bind-mounted, survives respawns and agent-image rebuilds, lost only if the group's own folder is wiped) is verified directly against `container-runner.ts`'s own mount logic, not just taken on faith.

**Not yet exercised**: the Ollama MCP tool patch (`apply_ollama_tool_patch()`) end-to-end against a truly stock NanoClaw clone, and the standing smoke-test instruction itself — `entrypoint.sh`'s `/root/CLAUDE.md` tells the admin `claude` session to proactively run a checklist covering all three patches (mnemon, media tools, Ollama) the first time it connects after a fresh install or a TEARDOWN/CLEAN reset, rather than waiting for something to look broken, writing results to `pi-bootstrap-patches.md`'s sibling `pi-bootstrap-smoke-test.md`. The mechanism itself (when it triggers, what it checks) hasn't been confirmed against a real deploy yet — see `docs/lessons-learned/nanoclaw-mnemon.md`'s own entry for the full design.

Same caveat as the plain `nanoclaw` environment: this covers what's been tested, not a guarantee against everything upstream might change — treat your own first deploy as the real test, and see `MANUAL-STEPS.md` if you ever want to understand or reproduce any of this by hand.

---

## 📚 Further Reading

- **NanoClaw** — [nanocoai/nanoclaw](https://github.com/nanocoai/nanoclaw): the orchestrator and per-group agent sandbox this environment wraps. Its own `.claude/skills/` directory documents every skill referenced above (`/add-mnemon`, `/add-karpathy-llm-wiki`, `/add-telegram`, `/add-ollama-tool`, `/add-ollama-provider`, `/add-dashboard`, and more).
- **Claude Code** — [code.claude.com/docs](https://code.claude.com/docs): the CLI/SDK NanoClaw's agent containers run on — slash commands, skills, hooks, MCP servers, and the OAuth/subscription sign-in flow covered above.
- **Mnemon** — [mnemon-dev/mnemon](https://github.com/mnemon-dev/mnemon): the persistent-memory tool patched into the agent sandbox here. Its own `docs/USAGE.md` has the full CLI reference (`remember`, `recall`, `link`, `forget`, `gc`, `embed --status`, `embed --all`) and `docs/design/` covers the four-graph model.
- **Ollama** — [ollama.com](https://ollama.com): the optional local inference server mnemon's hybrid recall uses purely for embeddings, never for chat (see "Verifying Ollama & Mnemon" above). [ollama.com/download](https://ollama.com/download) for manual installs; [ollama.com/library](https://ollama.com/library) for browsing models beyond the default `nomic-embed-text`.
- **[`MEMORY-EXPLAINED.md`](./MEMORY-EXPLAINED.md)** — in this directory: a plain-language walkthrough of a single message through mnemon, the same for the proposed OKF graph wiki, and a glossary translating BM25, RRF, embeddings, hop decay, trust tiers and the rest.
- **Karpathy's LLM Wiki pattern** — [the original gist](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f): the source pattern `/add-karpathy-llm-wiki` implements. `GIST-PARITY.md` in this directory compares this environment's implementation against it and five other independent implementations of the same pattern.
- **The gist this environment follows** — [VivianBalakrishnan's gist](https://gist.github.com/VivianBalakrishnan/a7d4eec3833baee4971a0ee54b08f322): NanoClaw + mnemon + local embeddings + wiki + Obsidian sync as a "second brain," with the credibility caveat discussed at the top of this README.
- **A second, later gist by the same author** — ["OKF Graph Wiki"](https://gist.github.com/VivianBalakrishnan/83d1ea5f929d0ae51bca7fe25129b0d7): a full retrieval spec for a Karpathy-pattern wiki built on Google Cloud's [Open Knowledge Format](https://cloud.google.com/blog/products/data-analytics/how-the-open-knowledge-format-can-improve-data-sharing) (v0.1, June 2026), which evaluates mnemon and rejects it. Not implemented here and not planned. `GIST-PARITY.md`'s "The second gist" section carries its component-by-component status against this environment; [`docs/future-enhancements/okf-graph-wiki.md`](../../docs/future-enhancements/okf-graph-wiki.md) has the full analysis and what building any of it would involve.
