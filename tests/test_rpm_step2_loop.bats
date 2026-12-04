#!/usr/bin/env bats
# The main loop leaves step 2 only if something moves the counter. On apt that is
# request_reboot 3, which reboots the machine or exits with code 75, so the loop never
# comes back to step 2. On RPM step 2 finishes in the same boot and returns to the loop,
# and for a long time nothing moved the counter there: the installer called dnf over and
# over, one step 2 every few seconds, on every Fedora and Enterprise Linux host. Both
# installers are checked - the RPM path has no live host in CI.

setup() {
    ROOT="${BATS_TEST_DIRNAME}/.."
    RU="$ROOT/install_amneziawg.sh"
    EN="$ROOT/install_amneziawg_en.sh"
    [ -f "$RU" ] && [ -f "$EN" ]
    WORK="$(mktemp -d)"
}

teardown() {
    [ -n "${WORK:-}" ] && rm -rf "$WORK"
}

# One function, header included, up to its closing brace at column zero.
_extract() { # file, name
    awk -v n="$2" '
        !got && index($0, n "() {") == 1 { got = 1; print; next }
        got && $0 == "}" { print; exit }
        got { print }
    ' "$1"
}

# The step machine: from the while header through the line that finishes the install.
_loop() { # file
    awk '
        !got && /^while \(\( current_step < 99 \)\); do/ { got = 1; print; next }
        got { print }
        got && /step99_finish/ { exit }
    ' "$1"
}

# Stubs for everything the step machine and step 2 touch, plus the trace the tests read.
_harness() { # installer, extra setup
    local inst="$1" extra="$2"
    _extract "$inst" step2_install_amnezia > "$WORK/step2.sh"
    _loop "$inst" > "$WORK/loop.sh"
    cat > "$WORK/harness.sh" <<'EOS'
set -u -o pipefail
AWG_DIR="$WORK/awg"
STATE_FILE="$WORK/state"
LOG_FILE="$WORK/log"
mkdir -p "$AWG_DIR"
: > "$WORK/trace"
log()        { printf '%s\n' "$1" >> "$WORK/log"; }
log_warn()   { printf '%s\n' "$1" >> "$WORK/log"; }
log_debug()  { :; }
log_msg()    { :; }
die()        { printf 'DIE: %s\n' "$1" >&2; exit 1; }
update_state() { printf '%s\n' "$1" > "$STATE_FILE"; }
request_reboot() { printf 'reboot:%s\n' "$1" >> "$WORK/trace"; exit 0; }
step2_install_rpm() { printf 'rpm-step2\n' >> "$WORK/trace"; }
step3_check_module() { printf '3\n' >> "$WORK/trace"; }
step4_setup_firewall() { printf '4\n' >> "$WORK/trace"; }
step5_download_scripts() { printf '5\n' >> "$WORK/trace"; }
step6_generate_configs() { printf '6\n' >> "$WORK/trace"; }
step7_start_service() { printf '7\n' >> "$WORK/trace"; }
step99_finish() { printf '99\n' >> "$WORK/trace"; }
current_step=2
source "$WORK/step2.sh"
EOS
    # The extras come last: a test that replaces step2_install_amnezia has to win over
    # the real definition the line above brought in.
    printf '%s\n' "$extra" >> "$WORK/harness.sh"
    cat >> "$WORK/harness.sh" <<'EOS'
source "$WORK/loop.sh"
cat "$WORK/trace"
printf 'state=%s\n' "$(cat "$STATE_FILE")"
EOS
    WORK="$WORK" timeout 30 bash "$WORK/harness.sh"
}

@test 'rpm: step 2 of the RPM path moves the loop to step 3, RU and EN' {
    local inst out
    for inst in "$RU" "$EN"; do
        out="$(_harness "$inst" '_rpm_on() { return 0; }' 2>&1)" || true
        if [ "$(printf '%s\n' "$out" | tr '\n' ' ')" != "rpm-step2 3 4 5 6 7 99 state=3 " ]; then
            echo "$(basename "$inst"): the RPM path did not run the steps once each: $(printf '%s\n' "$out" | tr '\n' ' ')"
            return 1
        fi
    done
}

@test 'rpm: the RPM branch leaves the apt path of step 2 alone, RU and EN' {
    local inst out
    for inst in "$RU" "$EN"; do
        # A host without dnf must still reach the reboot gate that closes step 2, and
        # must not be handed to step 3 by the RPM branch.
        if ! _extract "$inst" step2_install_amnezia | grep -q 'request_reboot 3'; then
            echo "$(basename "$inst"): step 2 no longer ends in request_reboot 3 for apt hosts"
            return 1
        fi
        out="$(_harness "$inst" '_rpm_on() { return 1; }
apt_update_tolerant() { return 1; }' 2>&1)" || true
        case "$out" in
            *'DIE: '*|*'Error: apt update'*) ;;
            *)
                echo "$(basename "$inst"): an apt host was not sent through the apt path: $out"
                return 1
                ;;
        esac
        if printf '%s\n' "$out" | grep -qx 'rpm-step2'; then
            echo "$(basename "$inst"): the RPM branch ran on an apt host"
            return 1
        fi
    done
}

@test 'rpm: the step machine refuses to repeat a step, RU and EN' {
    local inst out rc
    for inst in "$RU" "$EN"; do
        # Every step returns without moving the counter - exactly the bug. The loop has
        # to stop with a report, not to call the same step until a person intervenes.
        rc=0
        out="$(_harness "$inst" '_rpm_on() { return 1; }
step2_install_amnezia() { printf "2\n" >> "$WORK/trace"; }' 2>&1)" || rc=$?
        if [ "$rc" -eq 124 ]; then
            echo "$(basename "$inst"): the loop still spins on one step"
            return 1
        fi
        if [ "$rc" -eq 0 ]; then
            echo "$(basename "$inst"): a step that does not advance was accepted"
            return 1
        fi
        case "$out" in
            *[Ll]oop*|*зациклился*) ;;
            *)
                echo "$(basename "$inst"): the loop did not report the spin (rc=$rc): $out"
                return 1
                ;;
        esac
    done
}
