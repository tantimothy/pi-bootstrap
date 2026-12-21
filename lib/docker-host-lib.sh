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
#   - A daemon restart can interrupt EVERY container, so the user is asked
#     first. Declining is remembered and not re-asked.
#   - Daemon defaults only apply to containers CREATED after the restart; a
#     CLEAN deploy recreates them. Existing containers retain their settings.
#   - Values come from DOCKER_LOG_MAX_SIZE / DOCKER_LOG_MAX_FILE (root .env or
#     environment; defaults 10m / 3). Set DOCKER_LOG_MAX_SIZE=off to disable.
#   - bash 3.2 compatible.

_DOCKER_LOG_DECLINED_FLAG="${HOME}/.pi-bootstrap/docker-log-cap-declined"

# Query only the rootful LOCAL systemd-managed daemon, not a remote Docker
# context or DOCKER_HOST. Bound individual API calls as well as the retry count.
_docker_log_daemon_ready() {
    sudo systemctl is-active --quiet docker >/dev/null 2>&1 &&
        sudo timeout 5s env -u DOCKER_CONTEXT -u DOCKER_HOST -u DOCKER_TLS_VERIFY \
            docker --host unix:///var/run/docker.sock ps >/dev/null 2>&1
}

_docker_log_restart_and_wait() {
    if ! sudo systemctl restart docker; then
        echo "❌ Docker restart failed." >&2
        return 1
    fi

    local attempt
    for ((attempt = 1; attempt <= 30; attempt++)); do
        if _docker_log_daemon_ready; then
            return 0
        fi
        if [ "$attempt" -lt 30 ]; then
            sleep 1
        fi
    done
    echo "❌ Docker did not become ready after 30 checks." >&2
    return 1
}

# Restore atomically from a retained backup, or restore the absence of a file.
# Do not restart if restoration itself fails.
_docker_log_restore() {
    local conf="$1" backup="$2" restored
    if [ -z "$backup" ]; then
        sudo rm -f -- "$conf"
        return $?
    fi

    restored=$(sudo mktemp "${conf}.restore.XXXXXXXX") || return 1
    if ! sudo cp -p -- "$backup" "$restored" ||
       ! sudo mv -fT -- "$restored" "$conf"; then
        sudo rm -f -- "$restored"
        return 1
    fi
}

# Configuration problems the operator must fix by hand are reported once per
# distinct (problem, settings, file contents), then stay quiet, so they do not
# repeat on every deploy. Returns 1 the first time (cap not applied), 0 after.
_docker_log_warn_once() {
    local msg="$1" conf="$2" key seen_file="${HOME}/.pi-bootstrap/docker-log-cap-warned"
    key=$(printf '%s|%s|%s|%s' "$msg" "${DOCKER_LOG_MAX_SIZE:-}" "${DOCKER_LOG_MAX_FILE:-}" \
        "$(cksum < "$conf" 2>/dev/null || sudo cksum < "$conf" 2>/dev/null)" | cksum | tr -d ' ')
    if [ -f "$seen_file" ] && grep -qx -- "$key" "$seen_file" 2>/dev/null; then
        return 0
    fi
    echo "$msg" >&2
    mkdir -p "$(dirname "$seen_file")" 2>/dev/null && printf '%s\n' "$key" >> "$seen_file" 2>/dev/null
    return 1
}

# 0 = skipped or applied; 1 = cap not applied (no change or recovered);
# 2 = rollback/recovery failed, deployment must stop.
# The public entry point always targets the system config; the explicit path
# on the private helper lets the regression tests use a disposable directory.
ensure_docker_log_caps() {
    _ensure_docker_log_caps "${1:-.}" /etc/docker/daemon.json
}

_ensure_docker_log_caps() {
    [ "$(uname -s)" = "Linux" ] || return 0

    local project_dir="$1" conf="$2"
    if [ -f "$project_dir/.env" ]; then
        local had_allexport=0 env_status=0
        case "$-" in *a*) had_allexport=1 ;; esac
        set -a
        source "$project_dir/.env" || env_status=$?
        [ "$had_allexport" -eq 1 ] || set +a
        if [ "$env_status" -ne 0 ]; then
            echo "❌ Could not read $project_dir/.env — log cap not applied." >&2
            return 1
        fi
    fi
    local max_size="${DOCKER_LOG_MAX_SIZE:-10m}"
    local max_file="${DOCKER_LOG_MAX_FILE:-3}"
    case "$max_size" in off|OFF|0|"") return 0 ;; esac
    [ -f "$_DOCKER_LOG_DECLINED_FLAG" ] && return 0

    # Already capped? Skip before any package install or prompt.
    if command -v jq >/dev/null 2>&1 && [ -f "$conf" ] && [ ! -L "$conf" ]; then
        local early
        if early=$(cat -- "$conf" 2>/dev/null || sudo cat -- "$conf" 2>/dev/null) &&
           printf '%s' "$early" | jq -e '(."log-opts" // {}) | has("max-size")' >/dev/null 2>&1; then
            return 0
        fi
    fi

    command -v jq >/dev/null 2>&1 || sudo apt-get install -y jq >/dev/null 2>&1
    if ! command -v jq >/dev/null 2>&1; then
        echo "⚠️  jq unavailable — skipping Docker log cap. Set log-opts in $conf manually." >&2
        return 1
    fi

    local existing='{}' had_conf=0
    # Never replace a symlink or special file with a regular file.
    if [ -L "$conf" ] || { [ -e "$conf" ] && [ ! -f "$conf" ]; }; then
        echo "❌ $conf is not a regular configuration file — leaving it alone." >&2
        return 1
    fi
    if [ -f "$conf" ]; then
        had_conf=1
        if ! existing=$(cat -- "$conf" 2>/dev/null) && ! existing=$(sudo cat -- "$conf"); then
            echo "❌ Could not read $conf — leaving it alone." >&2
            return 1
        fi
    fi
    if ! printf '%s' "$existing" | jq -es 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1; then
        _docker_log_warn_once "❌ $conf is not a single JSON object — leaving it alone." "$conf"
        return $?
    fi

    local drv
    if ! drv=$(printf '%s' "$existing" | jq -er '
        if has("log-driver") then ."log-driver" | select(type == "string" and length > 0) else "json-file" end'); then
        _docker_log_warn_once "❌ Invalid log-driver in $conf — leaving it alone." "$conf"
        return $?
    fi
    # Leave intentionally selected non-rotating/custom drivers alone.
    case "$drv" in json-file|local) ;; *) return 0 ;; esac

    # Docker requires log-opts to be an object containing string values.
    if ! printf '%s' "$existing" | jq -e '
        if has("log-opts") then
            ."log-opts" | if type == "object" then all(.[]; type == "string") else false end
        else true end' >/dev/null 2>&1; then
        _docker_log_warn_once "❌ Invalid log-opts in $conf — leaving it alone." "$conf"
        return $?
    fi
    # An explicitly configured size (including an administrator's choice of
    # unlimited) is left alone, as before. Do not restart an already-set host.
    if printf '%s' "$existing" | jq -e '."log-opts" // {} | has("max-size")' >/dev/null; then
        return 0
    fi

    local merged effective_file
    if ! merged=$(printf '%s' "$existing" | jq --arg s "$max_size" --arg f "$max_file" '
        if has("log-driver") then . else ."log-driver" = "json-file" end
        | ."log-opts" = ({"max-size": $s, "max-file": $f} + (."log-opts" // {}))'); then
        echo "❌ Could not merge Docker log defaults." >&2
        return 1
    fi
    effective_file=$(printf '%s' "$merged" | jq -er '."log-opts"."max-file"') || return 1
    # Validate the positive cap and effective count before prompting. Keep an
    # existing max-file even when it differs from the requested default.
    if ! [[ "$max_size" =~ ^[0-9]*[1-9][0-9]*([kKmMgG]([bB])?)?$ ]] ||
       ! [[ "$effective_file" =~ ^[0-9]*[1-9][0-9]*$ ]]; then
        _docker_log_warn_once "❌ Invalid Docker log cap — use a positive size (e.g. 10m) and positive max-file count." "$conf"
        return $?
    fi

    local msg="Docker logs can fill the drive and wear out an SD card.

Set a default cap of ${max_size} x ${effective_file} files per container in $conf?

This restarts Docker and can interrupt EVERY container on this host. It only affects containers created afterwards (a CLEAN deploy recreates them)."
    local answer=1 a
    if command -v dialog >/dev/null 2>&1; then
        dialog --title " Docker log cap " --yesno "$msg" 16 70 && answer=0
        clear
    else
        printf '%s\n[y/N] ' "$msg"
        if read -r a && [ "$a" = "y" ]; then answer=0; fi
    fi
    if [ "$answer" -ne 0 ]; then
        if ! mkdir -p "$(dirname "$_DOCKER_LOG_DECLINED_FLAG")" ||
           ! : > "$_DOCKER_LOG_DECLINED_FLAG"; then
            echo "⚠️  Could not remember the Docker log cap decline." >&2
            return 1
        fi
        echo "Skipped Docker log cap (delete $_DOCKER_LOG_DECLINED_FLAG to be asked again)."
        return 0
    fi

    # A healthy local daemon is needed before attempting a disruptive change.
    if ! _docker_log_daemon_ready; then
        echo "❌ Local Docker service is not ready — log cap not applied." >&2
        return 1
    fi

    local backup='' candidate='' original_now
    if ! sudo mkdir -p -- "$(dirname "$conf")"; then
        echo "❌ Could not create the Docker configuration directory." >&2
        return 1
    fi

    # Stage on the same filesystem, so installation is an atomic rename.
    # A backup uses a unique name even if deployments occur in the same second.
    if ! candidate=$(sudo mktemp "${conf}.tmp.XXXXXXXX"); then
        echo "❌ Could not stage the Docker configuration." >&2
        return 1
    fi
    if [ "$had_conf" -eq 1 ]; then
        if ! backup=$(sudo mktemp "${conf}.bak.$(date +%Y%m%d%H%M%S).XXXXXXXX") ||
           ! sudo cp -p -- "$conf" "$backup"; then
            echo "❌ Could not back up $conf — leaving it alone." >&2
            [ -z "$backup" ] || sudo rm -f -- "$backup"
            sudo rm -f -- "$candidate"
            return 1
        fi
        # Recheck the snapshot in case it changed while the prompt was open.
        if ! original_now=$(sudo cat -- "$backup") || [ "$original_now" != "$existing" ] ||
           ! sudo cp -p -- "$backup" "$candidate"; then
            echo "❌ Could not stage the original configuration (it may have changed) — leaving it alone." >&2
            sudo rm -f -- "$candidate"
            return 1
        fi
    fi

    if ! printf '%s\n' "$merged" | sudo tee "$candidate" >/dev/null; then
        echo "❌ Could not write the staged Docker configuration — leaving $conf alone." >&2
        sudo rm -f -- "$candidate"
        return 1
    fi

    # --validate does NOT start dockerd. Fail closed on older engines without
    # this flag or any invalid configuration; never fall back to starting it.
    if ! sudo dockerd --validate --config-file "$candidate"; then
        echo "❌ Docker configuration validation failed — leaving $conf alone." >&2
        echo "   (dockerd --validate needs Docker 23 or newer; check 'dockerd --version'.)" >&2
        sudo rm -f -- "$candidate"
        return 1
    fi

    if [ "$had_conf" -eq 1 ]; then
        if [ -L "$conf" ] || ! sudo cmp -s -- "$backup" "$conf"; then
            echo "❌ $conf changed during validation — leaving it alone." >&2
            sudo rm -f -- "$candidate"
            return 1
        fi
    elif sudo test -e "$conf" || sudo test -L "$conf"; then
        # Check as root too: the directory may not be searchable by the user.
        echo "❌ $conf already exists or appeared during validation — leaving it alone." >&2
        sudo rm -f -- "$candidate"
        return 1
    fi
    if ! sudo mv -fT -- "$candidate" "$conf"; then
        echo "❌ Could not install the validated Docker configuration." >&2
        sudo rm -f -- "$candidate"
        return 1
    fi

    echo "🔄 Restarting Docker to apply log caps..."
    if _docker_log_restart_and_wait; then
        echo "✅ Docker log cap set (${max_size} x ${effective_file})."
        return 0
    fi

    echo "⚠️  Docker log cap not applied — rolling back $conf." >&2
    if ! _docker_log_restore "$conf" "$backup"; then
        echo "❌ Docker configuration rollback failed. Do not continue deployment." >&2
        if [ -n "$backup" ]; then
            echo "Restore $conf from $backup manually before restarting Docker." >&2
        else
            echo "Remove the newly created $conf manually before restarting Docker." >&2
        fi
        return 2
    fi
    echo "🔄 Previous configuration restored; attempting Docker recovery..." >&2
    if ! _docker_log_restart_and_wait; then
        echo "❌ Docker recovery failed after restoring the previous configuration. Check systemctl status docker and the Docker journal before continuing." >&2
        [ -z "$backup" ] || echo "Backup retained at $backup." >&2
        return 2
    fi
    echo "⚠️  Docker recovered with the previous configuration; log cap not applied." >&2
    [ -z "$backup" ] || echo "Backup retained at $backup." >&2
    return 1
}
