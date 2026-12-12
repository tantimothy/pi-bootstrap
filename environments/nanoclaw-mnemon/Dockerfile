# NanoClaw orchestrator runtime — Node.js + pnpm + the Docker CLI, so the
# containerized host process can shell out to the HOST's Docker daemon
# (via the bind-mounted socket run.sh passes in) to spawn per-conversation-
# group agent containers as siblings of this one, not nested inside it
# (Docker-outside-of-Docker, not Docker-in-Docker).
#
# NanoClaw's own source is deliberately NOT baked into this image — it's
# git-cloned into a bind-mounted volume at container start (see run.sh),
# exactly like the host-native deployment already does. That keeps
# `git pull` picking up upstream updates without rebuilding this image,
# and keeps this Dockerfile a stable "runtime" layer independent of
# NanoClaw's own release cadence.
#
# This is the ORCHESTRATOR's own runtime image, identical to the plain
# `nanoclaw` environment's — the mnemon patch this environment additionally
# applies targets a completely different Dockerfile: NanoClaw's own
# container/Dockerfile (the per-conversation-group agent sandbox), inside
# the git-cloned install path, not this file. See run.sh.

# Borrow just the `docker` CLI binary (plus its bundled buildx/compose
# plugins) from the official image rather than adding Docker's apt repo —
# smaller image, no apt-key/repo setup. The bare binary alone isn't enough:
# NanoClaw's own agent-sandbox build uses BuildKit `--mount=type=cache`,
# and this same CLI is what nested `docker build`/`docker compose` calls
# use (see run.sh's -e DOCKER_BUILDKIT=1) — without the plugins directory,
# both fail outright ("buildx component is missing", "Docker Compose is
# not available") since there's no cli-plugins dir at all to find them in.
# /usr/local/libexec/docker/cli-plugins is one of the Docker CLI's built-in
# plugin search paths, so copying straight to the same path here is enough
# for it to be found with no extra config — verified against the upstream
# docker-library/docker Dockerfile for this exact tag, which installs
# docker-buildx and docker-compose to precisely that path.
FROM docker:27-cli AS docker-cli

# Node 22: NanoClaw's package.json declares engines.node >=22 (as of
# 2026.10.1-rc.2); on node:20 pnpm prints "Unsupported engine" at install time.
FROM node:22-slim

COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

# jq: NanoClaw's own channel skills (/add-telegram, /add-discord, etc.) pipe
# curl'd API responses through it directly (e.g. add-telegram's own
# `curl ... | jq -er '.result.username'` credential-validation step) —
# without it that step fails with a plain exit 127, which silently cascades
# into every later step of the skill (restart, pairing) getting skipped too,
# since they depend on it completing. Confirmed directly against a live
# /add-telegram run.
#
# tesseract-ocr / poppler-utils: same "read what a user sends" role ffmpeg
# plays for audio (see whisper.cpp below) — tesseract-ocr extracts text from
# images, poppler-utils (pdftoppm/pdftotext) renders/extracts PDF pages so
# they can be OCR'd or read directly. Both have plain Debian packages, no
# build-from-source needed unlike whisper.cpp.
RUN apt-get update && apt-get install -y --no-install-recommends \
        git \
        git-lfs \
        procps \
        curl \
        ca-certificates \
        iproute2 \
        jq \
        ffmpeg \
        tesseract-ocr \
        poppler-utils \
        tmux \
    && git lfs install --system \
    && rm -rf /var/lib/apt/lists/* \
    && corepack enable \
    && corepack prepare pnpm@latest --activate

# whisper.cpp (whisper-cli) — local, offline speech-to-text. No Debian package
# exists for it, so it's built from source here rather than baked into an
# image alongside a model file (models range 148MB-3GB+ and are a user
# choice, not this image's to make — see the README for the one-time
# download step). build-essential/cmake/clang are installed and removed
# again in this same layer so the final image doesn't carry their weight,
# only the compiled binary.
#
# Built with clang, not GCC: confirmed directly against a real build
# failure on arm64 (Raspberry Pi) — Debian bookworm's default GCC 12 hits a
# known ggml/whisper.cpp incompatibility, "inlining failed in call to
# 'always_inline' float16x8_t vfmaq_f16(...): target specific option
# mismatch", in ggml's ARM NEON fp16 vector-arithmetic codepath
# (ggml-cpu/vec.cpp, ops.cpp) — GCC 12's arm_neon.h marks these intrinsics
# always_inline under a target() attribute that conflicts with the
# per-file -march flags ggml's own CMake generates, which GCC 12
# (unlike GCC 13+ or clang) fails outright on instead of just warning.
# clang doesn't have this conflict, so switching just this build's
# compiler sidesteps it without needing a newer GCC than bookworm ships.
#
# -DBUILD_SHARED_LIBS=OFF: whisper.cpp's cmake defaults to a dynamically
# linked whisper-cli, against libwhisper.so.1/libggml*.so — libraries that
# live under /tmp/whisper.cpp/build and get deleted along with the rest of
# that tree two lines down, since only the binary is copied out. Without
# this flag the copied-out whisper-cli fails at runtime with "libwhisper.so.1:
# cannot open shared object file: No such file or directory". Confirmed
# directly: `whisper-cli --help` errored; a static build (or manually
# exporting LD_LIBRARY_PATH to wherever the matching .so files happen to
# live) is required. Statically linking is the fix here since nothing else
# in this image provides those libraries at runtime.
RUN apt-get update && apt-get install -y --no-install-recommends build-essential cmake clang \
    && git clone --depth 1 https://github.com/ggml-org/whisper.cpp.git /tmp/whisper.cpp \
    && cmake -B /tmp/whisper.cpp/build -S /tmp/whisper.cpp -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DBUILD_SHARED_LIBS=OFF \
    && cmake --build /tmp/whisper.cpp/build --config Release -j"$(nproc)" \
    && cp /tmp/whisper.cpp/build/bin/whisper-cli /usr/local/bin/whisper-cli \
    && rm -rf /tmp/whisper.cpp \
    && apt-get purge -y --auto-remove build-essential cmake clang \
    && rm -rf /var/lib/apt/lists/*

# yt-dlp — the standalone, dependency-free binary release (no Python install
# needed in this image just for it). Must be an arch-matched `yt-dlp_linux*`
# asset, not the plain `yt-dlp` asset: that one is a zipimport script
# (shebang `#!/usr/bin/env python3`) that still needs a system python3 on
# PATH to run at all — confirmed against a real failure ("python3: No such
# file or directory"), since this image has no python3 installed by design.
# This orchestrator image is built on whatever host runs it — arm64 on a
# Raspberry Pi or an Apple Silicon Mac (OrbStack), amd64 on an Intel Mac —
# so the asset is picked via `uname -m` at build time rather than hardcoded.
RUN set -eu; \
    case "$(uname -m)" in \
        x86_64) yt_asset=yt-dlp_linux ;; \
        aarch64) yt_asset=yt-dlp_linux_aarch64 ;; \
        armv7l) yt_asset=yt-dlp_linux_armv7l ;; \
        *) echo "Unsupported architecture for yt-dlp: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/yt-dlp/yt-dlp/releases/latest/download/${yt_asset}" -o /usr/local/bin/yt-dlp \
    && chmod a+rx /usr/local/bin/yt-dlp

# NanoClaw's own setup wizard installs the Claude CLI reactively, on demand,
# via this exact same installer (setup/install-claude.sh) — but only when a
# failure-recovery flow ("Claude CLI is needed to diagnose this") needs it,
# and that script already skips the install cleanly if `claude` is already
# on PATH. Pre-installing it here means it's simply already there whenever
# that flow (or anything else in the container) needs it, rather than a
# slow first-time curl install triggered mid-failure.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/root/.local/bin:${PATH}"

# The ENV PATH above only helps a non-login shell. Every `docker exec ...
# bash -lc "..."` this repo uses (run.sh's own calls, and the README's own
# "Launching Claude CLI Directly" instructions) runs bash as a LOGIN shell,
# which sources /etc/profile — and Debian's default /etc/profile does an
# unconditional `PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:
# /sbin:/bin"` for root, overwriting the ENV PATH entirely. Confirmed
# directly: `docker exec ... bash -lc 'echo $PATH'` showed the plain
# Debian default, no /root/.local/bin at all, on a freshly-built image.
# Symlinking into /usr/local/bin — already on that fixed default — survives
# both login and non-login shells regardless of PATH.
RUN ln -sf /root/.local/bin/claude /usr/local/bin/claude

COPY scripts/entrypoint.sh /usr/local/bin/nanoclaw-entrypoint.sh
RUN chmod +x /usr/local/bin/nanoclaw-entrypoint.sh

# See systemctl-shim.sh for why: NanoClaw's own channel installers (Telegram,
# Discord, Slack, etc.) restart the live service via `systemctl --user
# restart` on Linux with no nohup-aware fallback, and there's no real
# systemd/systemctl in this container at all — that restart has always
# silently no-op'd here.
COPY scripts/systemctl-shim.sh /usr/local/bin/systemctl
RUN chmod +x /usr/local/bin/systemctl

# Backs "Open a Claude Session" (info.yaml's custom_actions) — a persistent,
# detachable tmux "claude" session inside this container, same grouped-
# session pattern as the standalone claude-cli environment's own
# bashrc-tmux-attach.sh (see that file's comment for the full explanation
# of why grouped, not `-A` attach-or-create). Here it's invoked directly via
# `docker exec` rather than sourced from a login-shell profile, since this
# container has no SSH server of its own.
COPY scripts/claude-tmux.sh /usr/local/bin/nanoclaw-claude-tmux.sh
RUN chmod +x /usr/local/bin/nanoclaw-claude-tmux.sh
COPY .tmux.conf /root/.tmux.conf

ENTRYPOINT ["/usr/local/bin/nanoclaw-entrypoint.sh"]
