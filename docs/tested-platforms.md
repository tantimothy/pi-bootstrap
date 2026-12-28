# Tested platforms

Which environments have actually been run, and on which machine. "Tested" means
the maintainer ran it on that machine, not that a PR merged: the cloud sessions
that write most of this code have no Docker, so a merged PR is not evidence.

**The split, per the maintainer's [project page](https://www.mindfault.com/projects/pi-bootstrap/)
and a [direct statement (2026-12-26)](https://github.com/tantimothy/pi-bootstrap/commit/2bc11a76de1573b49db8e096c3e9320188c54390):** the "Personal Agents and related" group
(claude-cli, codex-cli, nanoclaw-mnemon, ollama, browser) and mac-terminal-setup
run on macOS (using OrbStack for containers); the other active/exploring
non-frontend environments run on Raspberry Pi OS. This describes the general
split, not every historical run; exceptions and evidence gaps are noted below.
The page's own caveat applies: anything tested was tested only against the
maintainer's own environment and requirements.

Legend: ✅ confirmed run on that platform (not necessarily every feature or
current revision) · ❓ unconfirmed or incomplete evidence · — no recorded run
there (or not applicable).

**Page status** mirrors the project page as of 2026-12-28 ([Mindfault PR #66](https://github.com/tantimothy/Mindfault/pull/66));
it is independent of historical platform evidence. In particular, "Exploring"
does not establish a successful platform test, and a historical run can predate
a rename or differ from the page's current classification.

Evidence is from `docs/lessons-learned/`, `docs/pending-activities.md`, each
environment's README, live-run reports in PRs and the maintainer's statements.
A merged PR, a build-only or simulated check, and an upstream project's test
are not equivalent to a live run of this environment. When you test something,
update this table in the same pass.

| Environment | Page status | Mac | Pi | Notes |
|:---|:---|:---:|:---:|:---|
| claude-cli | Tested, in use | ✅ | ✅ | Real Pi deploy also recorded in [lessons](lessons-learned/claude-cli.md) |
| codex-cli | Tested, in use | ✅ | — | Live CLEAN/startup debugging recorded in [lessons](lessons-learned/codex-cli.md); Mac per maintainer |
| nanoclaw-mnemon | Tested, in use | ✅ | — | Full CLEAN redeploys on a real Mac ([lessons](lessons-learned/nanoclaw-mnemon.md)); some Pi paths are reasoned, not run |
| ollama | Tested, in use | ✅ | — | Runs on the host (not a container) for Mac GPU acceleration |
| browser | Tested, in use | ✅ | — | First live deployment attempt recorded in [#331](https://github.com/tantimothy/pi-bootstrap/pull/331); Mac per maintainer. The [README](../environments/browser/README.md#not-verified-yet) still records arm64/Xvfb and macOS VNC caveats; the VNC action in [#332](https://github.com/tantimothy/pi-bootstrap/pull/332) was only simulated |
| mac-terminal-setup | Tested, in use | ✅ | — | Apple Silicon ([lessons](lessons-learned/mac-terminal-setup.md)) |
| pi-barebones | Tested, in use | — | ✅ | [lessons](lessons-learned/pi-barebones.md) |
| pihole-wireguard | Tested, in use | — | ✅ | 14 containers; the stack's run does not independently verify every service (e.g. the older [pending activities](pending-activities.md) note about nettools) |
| portainer | Tested, in use | — | ✅ | |
| ntopng | Tested, in use | — | ✅ | |
| dragonos-sdr | Exploring | — | ✅ | Real RTL-SDR on a Pi ([lessons](lessons-learned/dragonos-sdr.md)) |
| kali-pentest | Exploring | — | ✅ | [lessons](lessons-learned/kali-pentest.md) |
| legion | Exploring | — | ✅ | Maintainer's Pi platform split; earlier standalone CLEAN/attach was unconfirmed in [pending activities](pending-activities.md), later TEARDOWN reported in [lessons](lessons-learned/general.md#desktop-entries-one-environments-failure-silently-skipped-every-environment-after-it-2026-09-03); a standalone successful tool session is not documented there |
| metasploit | Exploring | — | ✅ | Same evidence and caveat as legion (both split out of kali-pentest) |
| internet-pi | Coded, not run | — | — | |
| opencode | Coded, not run | ❓ | — | [SSH mount fix](https://github.com/tantimothy/pi-bootstrap/commit/b672c9bd72247fb8131a4faed65ed438b7c0800c) covers both pi and opencode after a failed Mac deployment; the report does not identify a separate successful OpenCode run |
| earendil-pi-agent | Coded, not run | ✅ | — | Historical run as `pi` on OrbStack: [README](../environments/earendil-pi-agent/README.md) records the sandbox preflight failing and Pi running unsandboxed; the [rename/migration](https://github.com/tantimothy/pi-bootstrap/pull/337) is unverified live |
| aider, hermes, executor, openclaw | Coded, not run | — | — | |
| herdr-client | Coded, not run | ❓ | — | Mac install failure in [#306](https://github.com/tantimothy/pi-bootstrap/pull/306); live Herdr session in [#311](https://github.com/tantimothy/pi-bootstrap/pull/311), but successful deployment via this environment not established |
| collie-client | Coded, not run | — | — | Client-side tool; real Tailscale path unverified |
| chat-frontends: Open WebUI | Exploring | ✅ | — | [Maintainer confirmed](https://github.com/tantimothy/pi-bootstrap/commit/9eba661e97f760f760b0efe3c5c12906c329e9b2) prior testing and use on macOS as the front end for host Ollama (2026-12-26); not necessarily in active use now |
| chat-frontends: SillyTavern | Exploring | ❓ | — | Probably run on Mac once, but not properly tested; the page status change is not new platform evidence |
| chat-frontends: LobeHub (with lobehub-postgres), NextChat, AnythingLLM | Coded, not run | — | — | |
| llm-gateways: LiteLLM (with litellm-postgres), Portkey Gateway | Coded, not run | — | — | |
| macintoshpi | Coded, not run | — | — | Upstream scripts are confirmed on real Pi hardware, this environment is not |
| classic-mac-vnc, infinite-mac | Coded, not run | — | — | |
