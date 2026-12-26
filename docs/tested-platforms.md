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


**Project page status** comes from the maintainer's own [project page](https://www.mindfault.com/projects/pi-bootstrap/) ("tested, in use", "exploring", "coded, not run"). It does not say which machine each one was run on, so the Mac and Pi columns are filled only from the repo evidence in the last column; a ❓ there can still sit beside "Tested, in use" until the machine is confirmed.

| Environment | Project page status | Mac | Pi | Evidence / notes |
|:---|:---|:---:|:---:|:---|
| mac-terminal-setup | Tested, in use | ✅ | — | Apple Silicon, fixed round by round on a real Mac ([lessons](lessons-learned/mac-terminal-setup.md)) |
| pi-barebones | Tested, in use | — | ✅ | Real hardware, including an incident ([lessons](lessons-learned/pi-barebones.md)) |
| dragonos-sdr | Exploring | — | ✅ | Built and launched on a real Pi with a real RTL-SDR ([lessons](lessons-learned/dragonos-sdr.md)) |
| kali-pentest | Exploring | — | ✅ | Real `docker build` runs on the target Pi ([lessons](lessons-learned/kali-pentest.md)) |
| macintoshpi | Coded, not run | — | ❓ | Upstream MacintoshPi scripts are confirmed on real Pi hardware, but this environment has not been run (project page) |
| nanoclaw-mnemon | Tested, in use | ✅ | ❓ | Full CLEAN redeploys on a real Mac ([lessons](lessons-learned/nanoclaw-mnemon.md)). Pi: some Pi-side behavior is reasoned, not recorded as run |
| claude-cli | Tested, in use | ❓ | ✅ | First real deploy was on an actual Pi ([lessons](lessons-learned/claude-cli.md)). README says Mac works; no record |
| ollama | Tested, in use | ✅ | ❓ | Native host Ollama seen running on the Mac; Pi installer path not recorded as run |
| codex-cli | Tested, in use | ❓ | ❓ | Supports both per README; no live record |
| browser | Tested, in use | ❓ | ❓ | Its README still lists Xvfb/arm64 and macOS VNC as unverified; that note may be out of date given the project page |
| earendil-pi-agent | Coded, not run | ❓ | ❓ | Rename (#337) explicitly untested |
| classic-mac-vnc | Coded, not run | ❓ | ❓ | Dockerfile marked UNVERIFIED in its README |
| ntopng | Tested, in use | — | ❓ | Local-build path unverified on Pi (README) |
| herdr-client, collie-client, executor, hermes, opencode | Coded, not run | ❓ | ❓ | Recorded as "built, none deployed" as of 2026-09-11 ([pending](pending-activities.md)) |
| pihole-wireguard | Tested, in use | — | ❓ | Pi-targeted; machine not recorded in the docs |
| portainer | Tested, in use | ❓ | ❓ | Machine not recorded in the docs |
| internet-pi | Coded, not run | — | ❓ | Pi-targeted; not run (project page) |
| chat-frontends, llm-gateways, openclaw, aider, infinite-mac | Coded, not run | ❓ | ❓ | No test record in the docs |
| metasploit, legion | Exploring | — | ❓ | Split out of kali-pentest; not recorded separately |
