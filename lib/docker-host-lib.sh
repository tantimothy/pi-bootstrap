#!/usr/bin/env bash
# Host-level Docker daemon defaults applied once by deploy.sh (Linux only).
#
# Docker's default json-file log driver has NO size cap: a chatty container
# grows its log forever, which on a Pi means a full drive and constant SD-card
# writes. This sets daemon-wide defaults in /etc/docker/daemon.json:
#   "log-driver": "json-file", "log-opts": {"max-size": ..., "max-file": ...}
#
# Rules:
#   - Existing daemon.json keys are NEVER overwritten; only missing ones are
#     added (merged with jq), and the original is backed up first.
#   - A daemon restart is required and restarts EVERY container, so the user
#     is asked first. Declining is remembered and not re-asked.
#   - Daemon defaults only apply to containers CREATED after the restart; a
#     CLEAN deploy recreates them. Existing containers keep unbounded logs.
#   - Values come from DOCKER_LOG_MAX_SIZE / DOCKER_LOG_MAX_FILE (root .env or
#     environment; defaults 10m / 3). Set DOCKER_LOG_MAX_SIZE=off to disable.
#   - bash 3.2 compatible.

_DOCKER_LOG_DECLINED_FLAG="${HOME}/.pi-bootstrap/docker-log-cap-declined"

# $1 = project dir (to find an optional root .env)
ensure_docker_log_caps() {
    [ "$(uname -s)" = "Linux" ] || return 0

    local project_dir="${1:-.}"
    if [ -f "$project_dir/.env" ]; then
        set -a; source "$project_dir/.env"; set +a
    fi
    local max_size="${DOCKER_LOG_MAX_SIZE:-10m}"
    local max_file="${DOCKER_LOG_MAX_FILE:-3}"
    case "$max_size" in off|OFF|0|"") return 0 ;; esac
    [ -f "$_DOCKER_LOG_DECLINED_FLAG" ] && return 0

    local conf=/etc/docker/daemon.json

    # Already capped? Nothing to do.
    if [ -f "$conf" ] && command -v jq >/dev/null 2>&1 \
       && jq -e '."log-opts"."max-size"' "$conf" >/dev/null 2>&1; then
        return 0
    fi

    command -v jq >/dev/null 2>&1 || sudo apt-get install -y jq >/dev/null 2>&1
    if ! command -v jq >/dev/null 2>&1; then
        echo "⚠️  jq unavailable — skipping Docker log cap. Set log-opts in $conf manually."
        return 0
    fi

    local existing='{}'
    if [ -f "$conf" ]; then
        existing=$(sudo cat "$conf")
        if ! printf '%s' "$existing" | jq -e 'type == "object"' >/dev/null 2>&1; then
            echo "⚠️  $conf is not valid JSON — leaving it alone. Add log-opts manually."
            return 0
        fi
        # A non-rotating driver (syslog, journald, ...) was chosen on purpose.
        local drv
        drv=$(printf '%s' "$existing" | jq -r '."log-driver" // "json-file"')
        case "$drv" in json-file|local) ;; *) return 0 ;; esac
    fi

    local merged
    merged=$(printf '%s' "$existing" | jq --arg s "$max_size" --arg f "$max_file" '
        ."log-driver" //= "json-file"
        | ."log-opts" = ({"max-size": $s, "max-file": $f} + (."log-opts" // {}))') || return 0

    local msg="Docker has no log size limit by default, so a noisy container can fill the drive and wear out an SD card.

Set a default cap of ${max_size} x ${max_file} files per container in $conf?

This restarts Docker, which restarts EVERY container on this host. It only affects containers created afterwards (a CLEAN deploy recreates them)."
    local answer=1
    if command -v dialog >/dev/null 2>&1; then
        dialog --title " Docker log cap " --yesno "$msg" 16 70 && answer=0
        clear
    else
        printf '%s\n[y/N] ' "$msg"; read -r a; [ "$a" = "y" ] && answer=0
    fi
    if [ "$answer" -ne 0 ]; then
        mkdir -p "$(dirname "$_DOCKER_LOG_DECLINED_FLAG")"
        : > "$_DOCKER_LOG_DECLINED_FLAG"
        echo "Skipped Docker log cap (delete $_DOCKER_LOG_DECLINED_FLAG to be asked again)."
        return 0
    fi

    sudo mkdir -p /etc/docker
    [ -f "$conf" ] && sudo cp "$conf" "${conf}.bak.$(date +%Y%m%d%H%M%S)"
    printf '%s\n' "$merged" | sudo tee "$conf" >/dev/null
    echo "🔄 Restarting Docker to apply log caps..."
    sudo systemctl restart docker
    local _
    for _ in $(seq 1 30); do
        docker ps >/dev/null 2>&1 || sudo docker ps >/dev/null 2>&1 && break
        sleep 1
    done
    echo "✅ Docker log cap set (${max_size} x ${max_file})."
}
