# Tested platforms

Which environments have actually been run, and on which machine. "Tested" means
the maintainer ran it on that machine, not that a PR merged: the cloud sessions
that write most of this code have no Docker, so a merged PR is not evidence.

**The split, per the maintainer's [project page](https://www.mindfault.com/projects/pi-bootstrap/)
and a direct statement (2026-12-26):** the "Personal Agents and related" group
(claude-cli, codex-cli, nanoclaw-mnemon, ollama, browser) and mac-terminal-setup
run on macOS (OrbStack). Everything else that has been run runs on Raspberry Pi OS.
The page's own caveat applies: anything tested was tested only against the
maintainer's own environment and requirements.

Legend: ✅ run on that platform · ❓ unconfirmed · — not run there (or not
applicable) · **Page status** is the project page's own label.

Evidence is from `docs/lessons-learned/`, `docs/pending-activities.md`, each
environment's README and the project page. When you test something, update this
table in the same pass.

| Environment | Page status | Mac | Pi | Notes |
|:---|:---|:---:|:---:|:---|
| claude-cli | Tested, in use | ✅ | ✅ | Real Pi deploy also recorded in [lessons](lessons-learned/claude-cli.md) |
| codex-cli | Tested, in use | ✅ | — | |
| nanoclaw-mnemon | Tested, in use | ✅ | — | Full CLEAN redeploys on a real Mac ([lessons](lessons-learned/nanoclaw-mnemon.md)); some Pi paths are reasoned, not run |
| ollama | Tested, in use | ✅ | — | Runs on the host (not a container) for Mac GPU acceleration |
| browser | Tested, in use | ✅ | — | Its README still lists Xvfb/arm64 and macOS VNC as unverified; likely out of date |
| mac-terminal-setup | Tested, in use | ✅ | — | Apple Silicon ([lessons](lessons-learned/mac-terminal-setup.md)) |
| pi-barebones | Tested, in use | — | ✅ | [lessons](lessons-learned/pi-barebones.md) |
| pihole-wireguard | Tested, in use | — | ✅ | 14 containers |
| portainer | Tested, in use | — | ✅ | |
| ntopng | Tested, in use | — | ✅ | |
| dragonos-sdr | Exploring | — | ✅ | Real RTL-SDR on a Pi ([lessons](lessons-learned/dragonos-sdr.md)) |
| kali-pentest | Exploring | — | ✅ | [lessons](lessons-learned/kali-pentest.md) |
| legion | Exploring | — | ✅ | Split out of kali-pentest |
| metasploit | Exploring | — | ✅ | Split out of kali-pentest |
| internet-pi | Coded, not run | — | — | |
| opencode, earendil-pi-agent, aider, hermes, executor, openclaw | Coded, not run | — | — | |
| herdr-client, collie-client | Coded, not run | — | — | Client-side tools |
| chat-frontends: Open WebUI | Coded, not run | ✅ | — | Page still lists it as never run. The maintainer says directly that it was tested and used on macOS before, as the front end for the host's Ollama; not necessarily in use now |
| chat-frontends: SillyTavern | Coded, not run | ❓ | — | Probably run on the Mac once, not properly tested |
| chat-frontends: LobeHub, NextChat, AnythingLLM | Coded, not run | — | — | |
| llm-gateways | Coded, not run | — | — | |
| macintoshpi | Coded, not run | — | — | Upstream scripts are confirmed on real Pi hardware, this environment is not |
| classic-mac-vnc, infinite-mac | Coded, not run | — | — | |
