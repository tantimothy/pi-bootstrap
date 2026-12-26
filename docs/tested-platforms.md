# Tested platforms

Which environments have actually been run on a Mac and on a Raspberry Pi.
"Tested" means the maintainer ran it on that machine, not that a PR merged: the
cloud sessions that write most of this code have no Docker, so a merged PR is not
evidence. Where the repo holds no clear record, the cell says **unconfirmed**
rather than guessing.

Legend: ✅ run on real hardware (evidence linked) · ⚠️ partly run, or known gaps ·
❓ unconfirmed (no record in the repo) · — not applicable to that platform.

Evidence is taken from `docs/lessons-learned/`, `docs/pending-activities.md` and
each environment's own README, so it is only as current as those. When you test
something, update this table in the same pass.

| Environment | Mac | Pi | Evidence / notes |
|:---|:---:|:---:|:---|
| mac-terminal-setup | ✅ | — | Apple Silicon, fixed round by round on a real Mac ([lessons](lessons-learned/mac-terminal-setup.md)) |
| pi-barebones | — | ✅ | Real hardware, including an incident ([lessons](lessons-learned/pi-barebones.md)) |
| dragonos-sdr | — | ✅ | Built and launched on a real Pi with a real RTL-SDR ([lessons](lessons-learned/dragonos-sdr.md)) |
| kali-pentest | — | ✅ | Real `docker build` runs on the target Pi ([lessons](lessons-learned/kali-pentest.md)) |
| macintoshpi | — | ✅ | Upstream scripts confirmed on real Pi hardware (per classic-mac-vnc README); Pi 4/5 unsupported |
| nanoclaw-mnemon | ✅ | ❓ | Full CLEAN redeploys on a real Mac ([lessons](lessons-learned/nanoclaw-mnemon.md)). Pi: some Pi-side behavior is reasoned, not recorded as run |
| claude-cli | ❓ | ✅ | First real deploy was on an actual Pi ([lessons](lessons-learned/claude-cli.md)). README says Mac works; no record |
| ollama | ✅ | ❓ | Native host Ollama seen running on the Mac; Pi installer path not recorded as run |
| codex-cli | ❓ | ❓ | Supports both per README; no live record |
| browser | ❓ | ❓ | Written without Docker; Chromium under Xvfb on arm64 and VNC from macOS explicitly unverified |
| earendil-pi-agent | ❓ | ❓ | Rename (#337) explicitly untested |
| classic-mac-vnc | ❓ | ❓ | Dockerfile marked UNVERIFIED in its README |
| ntopng | — | ❓ | Local-build path unverified on Pi (README) |
| herdr-client, collie-client, executor, hermes, opencode | ❓ | ❓ | Recorded as "built, none deployed" as of 2026-09-11 ([pending](pending-activities.md)) |
| pihole-wireguard, internet-pi, portainer | — | ❓ | Pi-targeted; no explicit test record in the docs |
| chat-frontends, llm-gateways, openclaw, aider, infinite-mac | ❓ | ❓ | No test record in the docs |
| metasploit, legion | — | ❓ | Split out of kali-pentest; not recorded separately |
