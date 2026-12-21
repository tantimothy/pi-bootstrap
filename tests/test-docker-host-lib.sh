#!/usr/bin/env bash
# Simulate daemon configuration and recovery. Never call real sudo, systemctl,
# dockerd, docker, apt-get or sleep, and never touch /etc/docker.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v jq >/dev/null 2>&1 || { echo "These tests require jq." >&2; exit 1; }
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT
export HOME="$TEST_ROOT/home"
# Extra guard if future code uses "command sudo" or bypasses our functions.
export DOCKER_LOG_TEST_ESCAPE="$TEST_ROOT/unexpected-command"
mkdir -p "$TEST_ROOT/bin"
for forbidden in sudo systemctl dockerd docker apt-get timeout; do
    cat > "$TEST_ROOT/bin/$forbidden" <<'STUB'
#!/bin/sh
printf 'Unexpected external command: %s\n' "$0" >> "$DOCKER_LOG_TEST_ESCAPE"
exit 97
STUB
    chmod +x "$TEST_ROOT/bin/$forbidden"
done
export PATH="$TEST_ROOT/bin:$PATH"
source "$ROOT_DIR/lib/docker-host-lib.sh"

fail() {
    echo "FAIL [$CASE_NAME]: $*" >&2
    printf '%s\n' "$*" >> "$CASE_DIR/mock-failure"
    command cat "$OUTPUT" "$EVENTS" >&2
    exit 1
}
assert_eq() { [ "$1" = "$2" ] || fail "expected '$2', got '$1'"; }
assert_status() { assert_eq "$STATUS" "$1"; }
assert_count() { assert_eq "$(grep -c "^$1$" "$EVENTS" || true)" "$2"; }
assert_message() { grep -Fq "$1" "$OUTPUT" || fail "missing message: $1"; }
assert_no_success() { ! grep -Fq "Docker log cap set" "$OUTPUT" || fail "false success"; }
assert_unchanged() {
    cmp -s "$ORIGINAL" "$CONF" || fail "original config changed"
    assert_eq "$(file_mode "$CONF")" "$(file_mode "$ORIGINAL")"
}
assert_absent() { [ ! -e "$CONF" ] || fail "unexpected config"; }
assert_no_stage() {
    [ -z "$(find "$CASE_DIR/docker" -name 'daemon.json.tmp.*' -o -name 'daemon.json.restore.*')" ] || fail "temporary config left behind"
}
assert_backup() {
    local backup
    backup=$(find "$CASE_DIR/docker" -name 'daemon.json.bak.*')
    [ -f "$backup" ] && cmp -s "$ORIGINAL" "$backup" || fail "backup differs from original"
    assert_eq "$(file_mode "$backup")" "$(file_mode "$ORIGINAL")"
}
file_mode() {
    # GNU stat on Linux / BSD stat on macOS.
    if stat -c '%a' "$1" >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%Lp' "$1"; fi
}
event() { printf '%s\n' "$1" >> "$EVENTS"; }

# All privileged calls are intercepted by this function. Only file operations
# on the per-test fixture directory may be forwarded to real coreutils.
sudo() {
    local op="$1" arg restarts probes
    shift
    case "$op" in
        systemctl)
            case "$*" in
                'is-active --quiet docker') return 0 ;;
                'restart docker')
                    event restart
                    restarts=$(grep -c '^restart$' "$EVENTS")
                    if [ -e "$CONF" ]; then
                        command cp -p "$CONF" "$CASE_DIR/restart.$restarts.json"
                    fi
                    case "$RESTART_FAIL" in
                        all) return 1 ;;
                        first) [ "$restarts" -ne 1 ] || return 1 ;;
                        second) [ "$restarts" -ne 2 ] || return 1 ;;
                    esac
                    return 0 ;;
                *) fail "unexpected systemctl arguments: $*" ;;
            esac ;;
        timeout)
            assert_eq "$*" "5s env -u DOCKER_CONTEXT -u DOCKER_HOST -u DOCKER_TLS_VERIFY docker --host unix:///var/run/docker.sock ps"
            restarts=$(grep -c '^restart$' "$EVENTS" || true)
            event "probe.$restarts"
            probes=$(grep -c "^probe\.$restarts$" "$EVENTS")
            case "$restarts" in
                0) [ "$PREFLIGHT_FAIL" = 0 ] ;;
                1) [ "$probes" -gt "$FIRST_UNREADY" ] ;;
                *) [ "$probes" -gt "$RECOVERY_UNREADY" ] ;;
            esac ;;
        dockerd)
            event validate
            [ "$#" -eq 3 ] && [ "$1" = --validate ] && [ "$2" = --config-file ] || fail "dockerd must only validate"
            case "$3" in "$CASE_DIR/docker/daemon.json.tmp."*) ;; *) fail "validation outside fixture";; esac
            if [ -f "$ORIGINAL" ]; then assert_unchanged; else assert_absent; fi
            jq -e 'type == "object" and (."log-opts"."max-size" | type == "string")' "$3" >/dev/null || fail "bad staged JSON"
            command cp "$3" "$CASE_DIR/validated.json"
            if [ "$CONCURRENT_CHANGE" = 1 ]; then printf '{"changed":true}\n' > "$CONF"; fi
            [ "$VALIDATE_FAIL" = 0 ] ;;
        mkdir|mktemp|cat|cp|tee|mv|rm|cmp|test)
            for arg in "$@"; do
                case "$arg" in
                    -p|-f|-fT|-s|-e|-L|--) ;;
                    "$CASE_DIR/docker"|"$CASE_DIR/docker/"*) ;;
                    *) fail "unsafe sudo $op argument: $arg" ;;
                esac
            done
            case "$op:$*" in
                cat:*"$CONF") [ "$READ_FAIL" = 0 ] || return 1 ;;
                cp:*daemon.json.bak.*)
                    if [ "$BACKUP_FAIL" = 1 ]; then return 1; fi ;;
            esac
            case "$op:$*" in
                tee:*) if [ "$WRITE_FAIL" = 1 ]; then return 1; fi ;;
                mv:*daemon.json.tmp.*)
                    if [ "$INSTALL_FAIL" = 1 ]; then return 1; fi ;;
                mv:*daemon.json.restore.*|rm:*"-- $CONF")
                    if [ "$RESTORE_FAIL" = 1 ]; then return 1; fi ;;
            esac
            if [ "$op" = mv ] && [ "$1" = -fT ] && [ "$(command uname -s)" = Darwin ]; then
                [ ! -d "$4" ] || return 1
                shift
                command mv -f "$@"
            elif [ "$op" = test ]; then
                builtin test "$@"
            else
                command "$op" "$@"
            fi ;;
        *) fail "unexpected privileged command: $op $*" ;;
    esac
}

# Defense in depth: even if the library regresses to an unprivileged call,
# no real process can restart/query Docker or install packages.
cat() {
    if [ "$#" -eq 2 ] && [ "$2" = "$CONF" ] && [ "$READ_FAIL" = 1 ]; then return 1; fi
    command cat "$@"
}
docker() { fail "unexpected direct Docker call"; }
dockerd() { fail "unexpected direct dockerd call"; }
systemctl() { fail "unexpected direct systemctl call"; }
apt-get() { fail "unexpected package install"; }
timeout() { fail "unexpected direct timeout"; }
uname() { printf '%s\n' "$FAKE_OS"; }
dialog() { event prompt; [ "$DECLINE" = 0 ]; }
clear() { :; }
sleep() { :; }

new_case() {
    CASE_NAME="$1"
    CASE_DIR="$TEST_ROOT/$CASE_NAME"
    mkdir -p "$CASE_DIR/docker" "$CASE_DIR/project"
    CONF="$CASE_DIR/docker/daemon.json"
    ORIGINAL="$CASE_DIR/original"
    EVENTS="$CASE_DIR/events"
    OUTPUT="$CASE_DIR/output"
    : > "$EVENTS"; : > "$OUTPUT"
    _DOCKER_LOG_DECLINED_FLAG="$CASE_DIR/declined"
    unset DOCKER_LOG_MAX_SIZE DOCKER_LOG_MAX_FILE
    FAKE_OS=Linux DECLINE=0 VALIDATE_FAIL=0 READ_FAIL=0 BACKUP_FAIL=0 WRITE_FAIL=0 INSTALL_FAIL=0 RESTORE_FAIL=0
    RESTART_FAIL=none FIRST_UNREADY=0 RECOVERY_UNREADY=0 PREFLIGHT_FAIL=0 CONCURRENT_CHANGE=0
}
fixture() {
    printf '%s\n' "$1" > "$CONF"
    chmod 640 "$CONF"
    cp -p "$CONF" "$ORIGINAL"
}
run_cap() {
    STATUS=0
    ( _ensure_docker_log_caps "$CASE_DIR/project" "$CONF" ) > "$OUTPUT" 2>&1 || STATUS=$?
    [ ! -e "$CASE_DIR/mock-failure" ] || fail "mock assertion failed"
    [ ! -e "$DOCKER_LOG_TEST_ESCAPE" ] || fail "unexpected external command"
}
pass() { echo "PASS $CASE_NAME"; }
no_restart() { assert_count restart 0; assert_no_success; assert_no_stage; }

new_case default_new
run_cap
assert_status 0
assert_count validate 1
assert_count restart 1
assert_count probe.1 1
assert_message 'Docker log cap set (10m x 3)'
jq -e '."log-driver" == "json-file" and ."log-opts" == {"max-size":"10m","max-file":"3"}' "$CONF" >/dev/null || fail "defaults"
cmp -s "$CONF" "$CASE_DIR/validated.json" || fail "installed config differs from validated candidate"
assert_eq "$(file_mode "$CONF")" 600
assert_no_stage
pass

new_case preserve_and_override
fixture '{"log-driver":"local","log-opts":{"max-file":"7","compress":"true"},"dns":["1.1.1.1"],"features":{"buildkit":true}}'
printf 'DOCKER_LOG_MAX_SIZE=20m\nDOCKER_LOG_MAX_FILE=9\n' > "$CASE_DIR/project/.env"
DOCKER_LOG_MAX_SIZE=30m
FIRST_UNREADY=29
run_cap
assert_status 0
assert_count restart 1
assert_count probe.1 30
assert_message 'Docker log cap set (20m x 7)'
jq -e '."log-driver" == "local" and ."log-opts" == {"max-size":"20m","max-file":"7","compress":"true"} and .dns == ["1.1.1.1"] and .features == {"buildkit":true}' "$CONF" >/dev/null || fail "existing settings not preserved"
assert_eq "$(file_mode "$CONF")" 640
assert_backup
assert_no_stage
pass

for case_name in existing_cap unlimited_cap custom_driver off non_linux remembered_decline; do
    new_case "$case_name"
    case "$case_name" in
        existing_cap) fixture '{"log-opts":{"max-size":"20m"}}' ;;
        unlimited_cap) fixture '{"log-opts":{"max-size":"-1","max-file":"6"}}' ;;
        custom_driver) fixture '{"log-driver":"journald","log-opts":{"tag":"custom"}}' ;;
        off) fixture '{}'; DOCKER_LOG_MAX_SIZE=off ;;
        non_linux) fixture '{}'; FAKE_OS=Darwin ;;
        remembered_decline) fixture '{}'; : > "$_DOCKER_LOG_DECLINED_FLAG" ;;
    esac
    run_cap
    assert_status 0
    assert_count prompt 0
    assert_count validate 0
    assert_unchanged
    no_restart
    pass
done

new_case decline
fixture '{}'
DECLINE=1
run_cap
assert_status 0
[ -f "$_DOCKER_LOG_DECLINED_FLAG" ] || fail "decline not remembered"
assert_unchanged
no_restart
run_cap
assert_status 0
assert_count prompt 1
no_restart
pass

for case_name in bad_json empty_json multiple_json invalid_root invalid_driver invalid_opts invalid_opt_value invalid_size invalid_count read_failed; do
    new_case "$case_name"
    case "$case_name" in
        bad_json) fixture '{"dns":' ;;
        empty_json) fixture '' ;;
        multiple_json) fixture '{} {}' ;;
        invalid_root) fixture '[]' ;;
        invalid_driver) fixture '{"log-driver":null}' ;;
        invalid_opts) fixture '{"log-opts":[]}' ;;
        invalid_opt_value) fixture '{"log-opts":{"max-file":3}}' ;;
        invalid_size) fixture '{}'; DOCKER_LOG_MAX_SIZE=-5m ;;
        invalid_count) fixture '{}'; DOCKER_LOG_MAX_FILE=0 ;;
        read_failed) fixture '{}'; READ_FAIL=1 ;;
    esac
    run_cap
    assert_status 1
    assert_count prompt 0
    assert_count validate 0
    assert_unchanged
    no_restart
    pass
done

for case_name in validation_failed validation_failed_new write_failed backup_failed install_failed preflight_failed; do
    new_case "$case_name"
    if [ "$case_name" != validation_failed_new ]; then fixture '{"dns":["9.9.9.9"]}'; fi
    case "$case_name" in
        validation_failed|validation_failed_new) VALIDATE_FAIL=1 ;;
        write_failed) WRITE_FAIL=1 ;;
        backup_failed) BACKUP_FAIL=1 ;;
        install_failed) INSTALL_FAIL=1 ;;
        preflight_failed) PREFLIGHT_FAIL=1 ;;
    esac
    run_cap
    assert_status 1
    if [ "$case_name" = validation_failed_new ]; then assert_absent; else assert_unchanged; fi
    [ ! -e "$_DOCKER_LOG_DECLINED_FLAG" ] || fail "failure remembered as a decline"
    no_restart
    pass
done

new_case symlink
printf '{}\n' > "$CASE_DIR/docker/target.json"
ln -s "$CASE_DIR/docker/target.json" "$CONF"
run_cap
assert_status 1
[ -L "$CONF" ] || fail "symlink replaced"
assert_count prompt 0
no_restart
pass

new_case concurrent_change
fixture '{}'
CONCURRENT_CHANGE=1
run_cap
assert_status 1
jq -e '.changed == true' "$CONF" >/dev/null || fail "concurrent change clobbered"
no_restart
pass

for case_name in restart_failed restart_failed_new readiness_timeout readiness_timeout_new recovery_restart_failed recovery_timeout rollback_failed rollback_failed_new; do
    new_case "$case_name"
    case "$case_name" in *_new) ;; *) fixture '{ "dns": ["9.9.9.9"], "debug": false }';; esac
    case "$case_name" in
        restart_failed|restart_failed_new) RESTART_FAIL=first ;;
        readiness_timeout|readiness_timeout_new) FIRST_UNREADY=30 ;;
        recovery_restart_failed) RESTART_FAIL=all ;;
        recovery_timeout) FIRST_UNREADY=30; RECOVERY_UNREADY=30 ;;
        rollback_failed|rollback_failed_new) RESTART_FAIL=first; RESTORE_FAIL=1 ;;
    esac
    run_cap
    assert_count validate 1
    assert_no_success
    [ ! -e "$_DOCKER_LOG_DECLINED_FLAG" ] || fail "failure remembered as a decline"
    assert_message 'rolling back'
    case "$case_name" in
        rollback_failed|rollback_failed_new)
            assert_status 2
            assert_count restart 1
            assert_message 'rollback failed'
            cmp -s "$CONF" "$CASE_DIR/validated.json" || fail "unrestored config unexpectedly changed" ;;
        *)
            assert_count restart 2
            case "$case_name" in
                *_new) assert_absent; [ ! -e "$CASE_DIR/restart.2.json" ] || fail "new config was not removed before recovery" ;;
                *) assert_unchanged; cmp -s "$ORIGINAL" "$CASE_DIR/restart.2.json" || fail "recovery restarted with wrong config" ;;
            esac
            case "$case_name" in
                recovery_restart_failed|recovery_timeout) assert_status 2; assert_message 'recovery failed' ;;
                *) assert_status 1; assert_message 'Docker recovered with the previous configuration' ;;
            esac ;;
    esac
    case "$case_name" in
        readiness_timeout|readiness_timeout_new|recovery_timeout) assert_count probe.1 30 ;;
        *) assert_count probe.1 0 ;;
    esac
    if [ "$case_name" = recovery_timeout ]; then assert_count probe.2 30; fi
    if [ -f "$ORIGINAL" ]; then assert_backup; fi
    assert_no_stage
    pass
done

# Exercise the actual call-site logic in isolation, never deploy.sh itself.
# Only extract the bounded log-cap block and substitute a fake library.
new_case deploy_status
mkdir -p "$CASE_DIR/project/lib"
printf '%s\n' 'ensure_docker_log_caps() { return "$TEST_CAP_STATUS"; }' > "$CASE_DIR/project/lib/docker-host-lib.sh"
awk '/^# One-time host default: cap Docker container logs/ { in_block=1 }
     /^# --- DIAGNOSTIC BLOCK ---/ { in_block=0 }
     in_block { print }' "$ROOT_DIR/deploy.sh" > "$CASE_DIR/call-site.sh"
grep -q '^if ensure_docker_log_caps' "$CASE_DIR/call-site.sh" || fail "could not locate deploy call site"
printf '%s\n' 'echo "deployment continued"' >> "$CASE_DIR/call-site.sh"
for simulated_status in 0 1 2; do
    STATUS=0
    PROJECT_DIR="$CASE_DIR/project" TEST_CAP_STATUS="$simulated_status" \
        bash "$CASE_DIR/call-site.sh" > "$OUTPUT" 2>&1 || STATUS=$?
    if [ "$simulated_status" = 2 ]; then
        assert_status 1
        assert_message 'stopping deployment'
        ! grep -q 'deployment continued' "$OUTPUT" || fail "deployment continued after unrecovered Docker"
    else
        assert_status 0
        assert_message 'deployment continued'
        if [ "$simulated_status" = 1 ]; then assert_message 'log cap was not applied'; fi
    fi
done
[ ! -e "$DOCKER_LOG_TEST_ESCAPE" ] || fail "unexpected external command"
pass

echo "All Docker log cap tests passed (no live services touched)."
