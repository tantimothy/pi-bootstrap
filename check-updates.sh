#!/usr/bin/env bash
# Checks whether any currently-running container's image has a newer version
# available upstream. Scanning alone never restarts, recreates, or applies
# anything — pulling only refreshes Docker's local cache. This repo
# deliberately doesn't auto-update (see docs/future-enhancements/
# pihole-wireguard-additional-services.md's "Not recommended: Watchtower"
# section for why); this is the on-demand, you're-still-in-control
# alternative to that. --apply is the one thing here that actually changes
# anything, and it always asks first, per container.
#
# How it works: for each running container, this pulls its exact image
# reference fresh — pulling only ever refreshes docker's LOCAL image cache;
# a container that's already running keeps using the image ID it actually
# started from regardless of what a later pull fetches, so this is safe to
# run at any time without affecting anything live. The freshly-pulled image
# ID is then compared against the ID the container is actually running. A
# mismatch means an update is available but not yet applied.
#
# Images with no matching upstream registry entry (built locally, e.g.
# darkstat/ntopng/dragonos-sdr/kali-pentest/nanoclaw-mnemon/
# infinite-mac/claude-cli/classic-mac-vnc's own Dockerfile builds) can't be
# checked that way — there's no registry tag for the built image itself to
# compare against. For those,
# see check_locally_built() below instead.
#
# Usage:
#   ./check-updates.sh            # scan only, report what's out of date
#   ./check-updates.sh --apply    # scan, then offer to recreate each
#                                  # flagged container individually

set -uo pipefail
# Deliberately not "-e": one unpullable/locally-built image failing its pull
# is an expected, common case here, not a reason to abort the whole scan.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Force a UTF-8 locale before any emoji-laden output below prints — see
# lib/locale-lib.sh's own comment for why.
source "$REPO_DIR/lib/locale-lib.sh" || true

source "$REPO_DIR/lib/deploy-lib.sh"
source "$REPO_DIR/lib/maintenance-lib.sh"
DOCKER="${DOCKER_CMD:-docker}"
if ! $DOCKER ps &>/dev/null; then DOCKER="sudo $DOCKER"; fi

if command -v docker-compose &>/dev/null; then
    DOCKER_COMPOSE="docker-compose"
else
    DOCKER_COMPOSE="$DOCKER compose"
fi

APPLY=false
[ "${1:-}" = "--apply" ] && APPLY=true

# Live `apt-get update` inside a container is bounded (a container with dead
# DNS otherwise stalls the whole scan). Registry pulls are NOT bounded by
# default — a multi-hundred-MB image on a Pi is legitimately slow — but
# CHECK_UPDATES_PULL_TIMEOUT=<seconds> opts in. Slowness is made visible by
# the progress line instead, not cut off.
PULL_TIMEOUT="${CHECK_UPDATES_PULL_TIMEOUT:-0}"   # 0 = no limit: a big pull on a slow link is legitimate
EXEC_TIMEOUT="${CHECK_UPDATES_EXEC_TIMEOUT:-120}"

# _with_timeout <seconds> <command...> — exit status 124 on timeout, like
# coreutils timeout. Falls back to a background watchdog where neither
# `timeout` nor `gtimeout` exists (stock macOS). Stdin is always /dev/null so
# nothing here can block waiting for input either.
_with_timeout() {
    local secs="$1"; shift
    if [ "$secs" = "0" ]; then "$@" </dev/null; return $?; fi
    if command -v timeout >/dev/null 2>&1; then
        timeout "$secs" "$@" </dev/null; return $?
    elif command -v gtimeout >/dev/null 2>&1; then
        gtimeout "$secs" "$@" </dev/null; return $?
    fi
    "$@" </dev/null &
    local pid=$! wd rc
    # Watchdog output goes to /dev/null so it can't hold open the pipe of a
    # surrounding $(...) after the command itself has finished.
    ( sleep "$secs"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    wd=$!
    wait "$pid" 2>/dev/null; rc=$?
    if kill -0 "$wd" 2>/dev/null; then
        kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
    else
        rc=124
    fi
    return $rc
}

# Transient "currently checking X" line (terminal only), overwritten by the
# result line, so a hang shows exactly which container/step is stuck.
_progress() { [ -t 1 ] && printf '\r\033[K⏳ %s' "$1"; return 0; }
_clear_progress() { [ -t 1 ] && printf '\r\033[K'; return 0; }

UP_TO_DATE=0
SKIPPED=0
UPDATES_AVAILABLE=()
# Parallel to UPDATES_AVAILABLE — "pullable" (registry image, already fetched
# during the scan, applying is just a recreate) or "local" (apt-based build,
# applying means an actual rebuild first). Tracked separately so --apply
# knows which mechanism each flagged container needs without re-deriving it.
UPDATE_KINDS=()

# Finds which environment directory a running container belongs to, and how
# it's managed there — needed by --apply to know where to cd and which
# mechanism applies: a compose service can be recreated on its own (leaving
# every other service in that same stack untouched), but a plain-docker
# environment (with or without its own run.sh — dragonos-sdr/kali-pentest
# have one, but a bare Dockerfile-only environment doesn't need one) only
# has the one container, so lib/deploy-lib.sh's deploy_environment() — the
# same shared mechanics deploy.sh itself uses — handles it directly rather
# than this script reimplementing build/run logic of its own. Echoes
# "<dir>|compose" or "<dir>|plaindocker" on a match, nothing on no match.
#
# Compose containers are matched via Docker's own
# com.docker.compose.project.working_dir label, set on every container
# Compose creates — NOT by re-parsing docker-compose.yml's container_name:
# line ourselves, since every environment here now templates that field
# (${CONTAINER_NAME:-default} for the primary service, ${CONTAINER_NAME:+
# ${CONTAINER_NAME}-} prefixing for sidecars) rather than a literal name;
# Compose already resolved it once when the container was actually
# created, so asking Docker directly is both simpler and correct regardless
# of which templating pattern a given service uses. The compose SERVICE key
# (com.docker.compose.service) is also read here and returned as a third
# field — `docker compose build`/`up` take the service key, e.g. "darkstat",
# never the actual (possibly CONTAINER_NAME-prefixed) container name, e.g.
# "pihole-darkstat"; those two are only the same string when CONTAINER_NAME
# happens to be unset. Plain-docker environments have no such label at all,
# so they're matched by reading whatever CONTAINER_NAME is *actually*
# configured right now (.env if present, else .env.example's default) —
# the same resolution order run.sh/deploy.sh themselves already use.
_resolve_environment_for_container() {
    local name="$1" dir working_dir service
    working_dir=$($DOCKER inspect "$name" --format '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' 2>/dev/null)
    case "$working_dir" in
        "$REPO_DIR/environments/"*)
            if [ -f "${working_dir}/docker-compose.yml" ]; then
                service=$($DOCKER inspect "$name" --format '{{ index .Config.Labels "com.docker.compose.service" }}' 2>/dev/null)
                echo "${working_dir}|compose|${service:-$name}"
                return 0
            fi
            ;;
    esac
    for dir in "$REPO_DIR"/environments/*/; do
        [ -f "${dir}docker-compose.yml" ] && continue
        { [ -f "${dir}run.sh" ] || [ -f "${dir}Dockerfile" ]; } || continue
        local cn=""
        if [ -f "${dir}.env" ] && grep -q "^CONTAINER_NAME=" "${dir}.env"; then
            cn=$(grep "^CONTAINER_NAME=" "${dir}.env" | cut -d= -f2- | tr -d "\"'")
        elif [ -f "${dir}.env.example" ] && grep -q "^CONTAINER_NAME=" "${dir}.env.example"; then
            cn=$(grep "^CONTAINER_NAME=" "${dir}.env.example" | cut -d= -f2-)
        fi
        local tok
        for tok in $cn; do
            if [ "$tok" = "$name" ]; then
                echo "${dir}|plaindocker"
                return 0
            fi
        done
    done
    return 1
}

# Recreates a single flagged container with its already-fetched (registry
# case) or freshly-rebuilt (local-build case) image, after an individual
# y/N confirmation — or "a" to apply this and every remaining flagged
# container without asking again, or "c" to cancel and leave every
# remaining container (including this one) untouched. APPLY_ALL/
# APPLY_CANCELLED are globals so they persist across calls in the caller's
# loop below. The new image is always ready BEFORE the old container is
# touched in every path below: registry images were already pulled during
# the scan; compose-based local builds run `compose build` (which only
# ever produces a new image — it doesn't touch the running container)
# before the `--force-recreate` swap; plain-docker environments delegate to
# lib/deploy-lib.sh's deploy_environment() — the same shared mechanics
# deploy.sh itself uses — whose CLEAN already only tears the old container
# down after a successful rebuild.
apply_update() {
    local name="$1" kind="$2" resolved dir env_kind rest service

    resolved=$(_resolve_environment_for_container "$name") || {
        echo "   ⚠️  Couldn't determine which environment manages '$name' — apply it manually."
        return
    }
    dir="${resolved%%|*}"
    rest="${resolved#*|}"
    env_kind="${rest%%|*}"
    # Only meaningful for env_kind=compose — the compose service key (e.g.
    # "darkstat"), which is NOT always the same as $name: CONTAINER_NAME
    # prefixing (e.g. "pihole-darkstat") changes the actual container name
    # without renaming the service key `docker compose build`/`up` expect.
    service="${rest#*|}"

    if [ "$kind" = "local" ] && [ "$env_kind" = "plaindocker" ]; then
        echo ""
        echo "⚠️   $name is a locally-built image — applying this rebuilds it from"
        echo "    scratch (apt-get install, no cache), which can take several minutes"
        echo "    for a large image."
    fi

    if [ "$APPLY_ALL" = "true" ]; then
        echo "Recreating $name ('a' selected earlier — applying without asking again)..."
    else
        local ans
        read -rp "Recreate $name with the fresh image? [y/N/a=all/c=cancel] " ans
        case "$ans" in
            [Aa]*) APPLY_ALL=true ;;
            [Cc]*)
                APPLY_CANCELLED=true
                echo "   🚫 Cancelled — this and every remaining flagged container left untouched."
                return
                ;;
            [Yy]*) ;;
            *)
                echo "   ⏭️  Skipped."
                return
                ;;
        esac
    fi

    if [ "$kind" = "remote" ]; then
        local ref
        ref=$($DOCKER inspect "$name" --format '{{.Config.Image}}' 2>/dev/null)
        echo "⬇️  Pulling $ref (the scan only compared digests)..."
        $DOCKER pull "$ref" </dev/null || { echo "   ❌ Pull failed — $name left untouched."; return; }
    fi

    if [ "$env_kind" = "plaindocker" ]; then
        # Single-container environment — deploy_environment's CLEAN already
        # does exactly "rebuild, then only replace the running container
        # once that succeeds," so there's no separate targeted mechanism
        # to build here, and no run.sh requirement either.
        deploy_environment "$dir" CLEAN "$DOCKER"
        return
    fi

    # Compose-managed: --no-deps scopes the recreate to just this one
    # service, leaving every other container in the same stack untouched.
    # Passed by service key ($service), not by the container's actual
    # ($name) — see the field-parsing comment above.
    (
        cd "$dir" || exit 1
        if [ "$kind" = "local" ]; then
            echo "🛠️  Rebuilding $name (this does not affect the currently running container)..."
            $DOCKER_COMPOSE build --no-cache "$service"
        fi
        echo "📸 Keeping the current image of $name for ROLLBACK..."
        DEPLOY_COMPOSE_CMD="$DOCKER_COMPOSE" snapshot_for_rollback "$DOCKER" "$(basename "$dir")" "$service"
        echo "🔄 Recreating $name..."
        $DOCKER_COMPOSE up -d --no-deps --force-recreate "$service"
    )
}

_local_image_config() {
    local metadata env_dir dockerfile apt_updates
    metadata=$(local_image_metadata "$1") || return 1
    IFS='|' read -r env_dir dockerfile apt_updates <<< "$metadata"
    printf '%s|%s\n' "${env_dir}/${dockerfile}" "$apt_updates"
}

# Resolves an image's manifest entry ONCE, into $LOCAL_IMAGE_DOCKERFILE (empty
# when this repo doesn't recognize the image as one of its own local builds)
# and $LOCAL_IMAGE_APT_RELEVANT.
#
# Worth doing deliberately because the lookup is not cheap: local_image_metadata
# walks every environments/*/maintenance.yaml, spawning a yq per file until it
# matches. check_locally_built used to ask four separate times per image — twice
# for the Dockerfile path, twice for the apt flag — for data that cannot change
# while it runs.
_resolve_local_image() {
    local config
    LOCAL_IMAGE_DOCKERFILE=""
    LOCAL_IMAGE_APT_RELEVANT=false
    config=$(_local_image_config "$1") || return 1
    LOCAL_IMAGE_DOCKERFILE="${config%%|*}"
    [ "${config##*|}" = "true" ] && LOCAL_IMAGE_APT_RELEVANT=true
    return 0
}

# For an image with no matching upstream registry entry, "an update" means
# one of two separate things a plain `docker pull` can never see, since
# there's no registry tag for the assembled image itself to compare
# against:
#   1. The Debian base image named in its Dockerfile's FROM line has moved
#      (a rebuild would pick up newer base OS/security patches even if the
#      package this environment actually installs hasn't changed version).
#   2. An apt package baked into the image (e.g. darkstat itself) has a
#      newer version available in Debian's own repos.
# Both are only checkable by actually asking — pulling the base tag fresh,
# and running `apt-get update` live inside the container. Neither mutates
# anything: apt-get update only refreshes local package-list metadata, and
# pulling the base tag never touches the already-running container.
check_locally_built() {
    local name="$1" image_ref="$2" container_id="$3" pull_output="$4"

    local dockerfile apt_relevant
    _resolve_local_image "$image_ref" || true
    dockerfile="$LOCAL_IMAGE_DOCKERFILE"
    apt_relevant="$LOCAL_IMAGE_APT_RELEVANT"

    _progress "Checking $name ($image_ref): looking for apt..."
    local has_apt=false
    _with_timeout "$EXEC_TIMEOUT" $DOCKER exec "$container_id" sh -c 'command -v apt-get' >/dev/null 2>&1 && has_apt=true

    # Neither a Dockerfile this repo recognizes as one of its own local
    # builds, nor apt-get inside — this isn't a known local build at all,
    # so the pull almost certainly SHOULD have succeeded (e.g. a normal
    # registry image like prom/prometheus) and something else went wrong
    # instead: a Docker Hub rate limit, DNS, a network blip. Surface the
    # actual pull error rather than a generic "skipped," which otherwise
    # looks identical to a genuinely local, never-pullable image like
    # darkstat or ntopng and hides what's actually worth investigating.
    if [ -z "$dockerfile" ] && [ "$has_apt" = "false" ]; then
        _clear_progress
        echo "❓  $name ($image_ref) — pull failed, and this isn't a recognized local build:"
        echo "$pull_output" | sed 's/^/       /'
        SKIPPED=$((SKIPPED + 1))
        return
    fi

    if [ "$has_apt" = "false" ]; then
        _clear_progress
        echo "⏭️   $name ($image_ref) — skipped, not pullable and not apt-based"
        SKIPPED=$((SKIPPED + 1))
        return
    fi

    local upgradable=""
    if [ "$apt_relevant" = "true" ]; then
        _progress "Checking $name ($image_ref): apt-get update inside container (up to ${EXEC_TIMEOUT}s)..."
        upgradable=$(_with_timeout "$EXEC_TIMEOUT" $DOCKER exec "$container_id" sh -c \
            'apt-get update -qq >/dev/null 2>&1 && apt list --upgradable 2>/dev/null' \
            | grep -v '^Listing' || true)
    fi

    local base_msg="" base_ref base_layers image_layers
    if [ -n "$dockerfile" ] && [ -f "$dockerfile" ]; then
        # The LAST `FROM` line, not the first (`grep -m1` — what this used
        # to do): NanoClaw's Dockerfile is multi-stage
        # (`FROM docker:27-cli AS docker-cli` first, just to grab the
        # `docker` CLI binary via `COPY --from=`; `FROM node:20-slim`
        # second, the actual base the final image builds on). `grep -m1`
        # picked the first-stage image every time, whose layers are never
        # part of the final image's own `RootFS.Layers` prefix at all (a
        # `COPY --from=` copies specific files, not that stage's layers)
        # — so the comparison below failed unconditionally, flagging
        # "base image has moved" on literally every scan regardless of
        # whether it had, confirmed directly against a container rebuilt
        # seconds earlier. Every other Dockerfile this repo tracks here is
        # single-stage, where first and last `FROM` are the same line, so
        # this is a strict improvement with no behavior change for them.
        base_ref=$(grep '^FROM' "$dockerfile" | tail -1 | awk '{print $2}')
        if [ -n "$base_ref" ] && { _progress "Checking $name ($image_ref): pulling base $base_ref..."; _with_timeout "$PULL_TIMEOUT" $DOCKER pull "$base_ref" >/dev/null 2>&1; }; then
            # NOT `docker history`'s IMAGE column (what this used to compare
            # against) — under BuildKit, Docker's default builder since
            # 23.0, that column reads `<missing>` for every layer except the
            # image's own final one, so the old check compared the freshly-
            # pulled base image's ID against a column that could never
            # contain it, flagging "moved" unconditionally on every single
            # scan regardless of whether the base had actually changed.
            # Confirmed directly: this fired seconds after a fresh
            # --no-cache rebuild, when the base plainly hadn't moved.
            # RootFS.Layers is the actual content-addressed (sha256 diff-ID)
            # layer list making up an image, base-to-top — a derived image's
            # own list always starts with its base image's list verbatim,
            # since FROM copies those layers unchanged. Comparing that
            # prefix directly is correct regardless of which builder
            # produced either image.
            base_layers=$($DOCKER inspect "$base_ref" --format '{{json .RootFS.Layers}}' 2>/dev/null)
            image_layers=$($DOCKER inspect "$image_ref" --format '{{json .RootFS.Layers}}' 2>/dev/null)
            if [ -n "$base_layers" ] && [ -n "$image_layers" ]; then
                base_layers="${base_layers#[}"; base_layers="${base_layers%]}"
                image_layers="${image_layers#[}"; image_layers="${image_layers%]}"
                case "$image_layers" in
                    "$base_layers"*) ;;  # base's layers are still a prefix — unchanged
                    *) base_msg="base image $base_ref has moved since this was last built" ;;
                esac
            fi
        fi
    fi

    _clear_progress
    if [ -n "$upgradable" ] || [ -n "$base_msg" ]; then
        echo "⬆️   $name ($image_ref) — UPDATE AVAILABLE (locally built — rebuild with CLEAN to apply)"
        [ -n "$base_msg" ] && echo "       🧱 $base_msg"
        if [ -n "$upgradable" ]; then
            echo "       📦 apt packages with newer versions available:"
            echo "$upgradable" | sed 's/^/          /'
        fi
        UPDATES_AVAILABLE+=("$name")
        UPDATE_KINDS+=("local")
    else
        if [ "$apt_relevant" = "true" ]; then
            echo "✅  $name ($image_ref) — up to date (base image + all installed apt packages current)"
        else
            echo "✅  $name ($image_ref) — up to date (base image current; apt packages not tracked — see this environment's maintenance.yaml, updates.local_images[].apt_updates)"
        fi
        UP_TO_DATE=$((UP_TO_DATE + 1))
    fi
}

echo "🔍 Checking for image updates on all running containers..."
echo ""

# Keep the container list on its own descriptor instead of stdin. Commands
# below (notably Docker pulls on some runtimes) may read from stdin even
# though they never prompt; when this loop also used stdin, the first
# container could consume every remaining `docker ps` row and silently make
# the scan stop after one result.
SCAN_INDEX=0
SCAN_TOTAL=$($DOCKER ps -q 2>/dev/null | wc -l | tr -d ' ')
while IFS=$'\t' read -r NAME CONTAINER_ID <&3; do
    [ -z "$NAME" ] && continue

    RUNNING_IMAGE_ID=$($DOCKER inspect "$CONTAINER_ID" --format '{{.Image}}' 2>/dev/null)
    if [ -z "$RUNNING_IMAGE_ID" ]; then
        continue
    fi

    # NOT `docker ps --format '{{.Image}}'` — Docker silently falls back to a
    # bare image ID there once the tag a container was created from no
    # longer points at the image it's actually running (e.g. a later pull —
    # including one from a PRIOR run of this very script — already moved
    # that tag forward without the container being redeployed). `docker
    # inspect --format '{{.Config.Image}}'` instead returns the original
    # image reference the container was actually created with, which stays
    # a stable, correct repo:tag string regardless of where the tag points
    # now.
    IMAGE_REF=$($DOCKER inspect "$CONTAINER_ID" --format '{{.Config.Image}}' 2>/dev/null)
    if [ -z "$IMAGE_REF" ]; then
        continue
    fi

    # Retried: a registry pull dropped mid-layer ("failed to copy: failed to
    # send write: EOF", connection reset) is a network blip, not a verdict on
    # the image, and the layers already fetched make the retry cheap.
    SCAN_INDEX=$((SCAN_INDEX + 1))

    # Fast path: ask the registry for the image's manifest digest (a few KB)
    # instead of downloading the image. The running image's RepoDigests lists
    # the digests it was pulled as; a match means up to date, no pull needed.
    # A mismatch is reported as an update WITHOUT downloading it (--apply pulls
    # it). Any failure to get either digest (old buildx, local build, registry
    # error) falls through to the full pull below, which stays authoritative.
    _progress "[$SCAN_INDEX/$SCAN_TOTAL] $NAME ($IMAGE_REF): checking registry digest..."
    REMOTE_DIGEST=$(_with_timeout "$EXEC_TIMEOUT" $DOCKER buildx imagetools inspect "$IMAGE_REF" --format '{{.Manifest.Digest}}' 2>/dev/null | head -1)
    case "$REMOTE_DIGEST" in sha256:*) ;; *) REMOTE_DIGEST="" ;; esac
    LOCAL_DIGESTS=$($DOCKER inspect "$RUNNING_IMAGE_ID" --format '{{json .RepoDigests}}' 2>/dev/null)
    if [ -n "$REMOTE_DIGEST" ] && [ -n "$LOCAL_DIGESTS" ] && [ "$LOCAL_DIGESTS" != "[]" ] && [ "$LOCAL_DIGESTS" != "null" ]; then
        _clear_progress
        case "$LOCAL_DIGESTS" in
            *"@$REMOTE_DIGEST"*)
                echo "✅  $NAME ($IMAGE_REF) — up to date"
                UP_TO_DATE=$((UP_TO_DATE + 1))
                ;;
            *)
                echo "⬆️   $NAME ($IMAGE_REF) — UPDATE AVAILABLE (newer image in registry; downloaded on --apply)"
                UPDATES_AVAILABLE+=("$NAME")
                UPDATE_KINDS+=("remote")
                ;;
        esac
        continue
    fi

    PULL_OK=false
    _progress "[$SCAN_INDEX/$SCAN_TOTAL] $NAME ($IMAGE_REF): pulling (no digest shortcut; may take a while)..."
    for PULL_ATTEMPT in 1 2 3; do
        if PULL_OUTPUT=$(_with_timeout "$PULL_TIMEOUT" $DOCKER pull "$IMAGE_REF" 2>&1); then
            PULL_OK=true
            break
        fi
        [ "$PULL_ATTEMPT" -lt 3 ] && sleep $((PULL_ATTEMPT * 3))
    done
    if [ "$PULL_OK" != "true" ]; then
        [ -z "$PULL_OUTPUT" ] && PULL_OUTPUT="pull produced no output (timed out after ${PULL_TIMEOUT}s?)"
        # Keep only the failure line(s), not the per-layer progress spam.
        PULL_OUTPUT=$(echo "$PULL_OUTPUT" | grep -viE 'Pulling fs layer|Waiting|Download complete|Pull complete|Already exists|Verifying Checksum|Extracting|Downloading' || true)
        check_locally_built "$NAME" "$IMAGE_REF" "$CONTAINER_ID" "$PULL_OUTPUT"
        continue
    fi

    PULLED_IMAGE_ID=$($DOCKER inspect "$IMAGE_REF" --format '{{.Id}}' 2>/dev/null)
    _clear_progress

    if [ "$PULLED_IMAGE_ID" = "$RUNNING_IMAGE_ID" ]; then
        echo "✅  $NAME ($IMAGE_REF) — up to date"
        UP_TO_DATE=$((UP_TO_DATE + 1))
    else
        echo "⬆️   $NAME ($IMAGE_REF) — UPDATE AVAILABLE (pulled fresh; not applied yet)"
        UPDATES_AVAILABLE+=("$NAME")
        UPDATE_KINDS+=("pullable")
    fi
done 3< <($DOCKER ps --format '{{.Names}}\t{{.ID}}')

echo ""
echo "=========================================================="
echo "📊 ${#UPDATES_AVAILABLE[@]} update(s) available, $UP_TO_DATE up to date, $SKIPPED skipped/failed (see ⏭️/❓ lines above for why)"
if [ ${#UPDATES_AVAILABLE[@]} -gt 0 ]; then
    echo ""
    if [ "$APPLY" = "true" ]; then
        echo "Going through each flagged container — confirm individually, 'a' to apply all remaining, or 'c' to cancel:"
        echo ""
        APPLY_ALL=false
        APPLY_CANCELLED=false
        for i in "${!UPDATES_AVAILABLE[@]}"; do
            apply_update "${UPDATES_AVAILABLE[$i]}" "${UPDATE_KINDS[$i]}"
            [ "$APPLY_CANCELLED" = "true" ] && break
        done
        echo ""
        echo "🧹 Cleaning up any now-dangling images from what was just rebuilt/recreated..."
        $DOCKER image prune -f >/dev/null 2>&1 || true
    else
        echo "Local builds were checked live via apt; registry images were compared by digest (or already pulled) — --apply downloads what's needed."
        echo "To apply these, either re-run with --apply to recreate just the flagged"
        echo "containers individually, or redeploy the whole environment with CLEAN"
        echo "(FAST won't pick it up on its own if the container is already running):"
        echo ""
        for name in "${UPDATES_AVAILABLE[@]}"; do
            echo "   $name"
        done
        echo ""
        echo "   ./check-updates.sh --apply      # just the flagged containers"
        echo "   REBUILD_POLICY=CLEAN ./run.sh   # the whole environment, from its directory"
    fi
fi
echo "=========================================================="
