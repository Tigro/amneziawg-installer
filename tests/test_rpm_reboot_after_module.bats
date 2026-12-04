#!/usr/bin/env bats
# On RPM the module package is usable in the same boot: the .ko lands in the tree of
# the running kernel (weak-updates on EL, akmods builds it against the running kernel
# on Fedora). A reboot after installing kernel modules is therefore not part of the
# RPM flow, and the texts must stop promising one. Two reboots remain real: when a
# different kernel is the one set to boot, and when Secure Boot wants a MOK key
# written. Both installers are checked - the RPM path has no live host in CI.

setup() {
    ROOT="${BATS_TEST_DIRNAME}/.."
    RU="$ROOT/install_amneziawg.sh"
    EN="$ROOT/install_amneziawg_en.sh"
    [ -f "$RU" ] && [ -f "$EN" ]
}

# One function, header included, up to its closing brace at column zero.
_extract() { # file, name
    awk -v n="$2" '
        !got && index($0, n "() {") == 1 { got = 1; print; next }
        got && $0 == "}" { print; exit }
        got { print }
    ' "$1"
}

# The RPM branch of step 2: from the _rpm_on guard to the fi that closes it.
_rpm_branch() { # installer
    _extract "$1" step2_install_amnezia | awk '
        !got && /if _rpm_on; then/ { got = 1; print; next }
        got && $0 == "    fi" { print; exit }
        got { print }
    '
}

# Code without comment lines. A comment is allowed to name request_reboot while it
# explains why this code does not call it - only a line the shell runs is a reboot.
_code() {
    grep -v '^[[:space:]]*#'
}

@test 'rpm: step 2 of the RPM path never asks for a reboot, RU and EN' {
    local inst body
    for inst in "$RU" "$EN"; do
        body="$(_extract "$inst" step2_install_rpm)"
        if [ -z "$body" ]; then
            echo "$(basename "$inst"): step2_install_rpm was not found"
            return 1
        fi
        if printf '%s\n' "$body" | _code | grep -q 'request_reboot'; then
            echo "$(basename "$inst"): the module package is ready in this boot, step 2 must not reboot"
            return 1
        fi
        # The RPM branch hands control back, so the main loop runs step 3 at once.
        if ! printf '%s\n' "$(_rpm_branch "$inst")" | grep -q 'return 0'; then
            echo "$(basename "$inst"): the RPM branch of step 2 must return to the main loop"
            return 1
        fi
        if printf '%s\n' "$(_rpm_branch "$inst")" | _code | grep -q 'request_reboot'; then
            echo "$(basename "$inst"): the RPM branch of step 2 must not reboot either"
            return 1
        fi
    done
}

@test 'rpm: no RPM-only function reboots the machine, RU and EN' {
    local inst fn
    for inst in "$RU" "$EN"; do
        for fn in _rpm_module_wait _rpm_repair_module _rpm_module_depmod _rpm_repo_setup \
                  step2_install_rpm step1_update_rpm setup_firewalld _rpm_uninstall_packages; do
            if _extract "$inst" "$fn" | _code | grep -qE 'request_reboot|^[[:space:]]*reboot[;[:space:]]'; then
                echo "$(basename "$inst"): $fn must not reboot the server"
                return 1
            fi
        done
    done
}

@test 'rpm: the module advice reloads the module instead of rebooting, RU and EN' {
    local inst fn
    for inst in "$RU" "$EN"; do
        for fn in _rpm_module_wait _rpm_repair_module step2_install_rpm; do
            # "sudo reboot" only ever appears here as advice to a person, never as a
            # command these functions run - so the grep is about the advice.
            if _extract "$inst" "$fn" | grep -q 'sudo reboot'; then
                echo "$(basename "$inst"): $fn still advises a server reboot"
                return 1
            fi
            if ! _extract "$inst" "$fn" | grep -q 'sudo modprobe amneziawg'; then
                echo "$(basename "$inst"): $fn must name the reload instead: sudo modprobe amneziawg"
                return 1
            fi
        done
    done
}

@test 'rpm: the refusal about an outdated module names the reload, RU and EN' {
    local inst line hits
    for inst in "$RU" "$EN"; do
        # The lines that send a person to the COPR module package and back to the
        # installer: an updated .ko is taken up by reloading the module, the machine
        # itself does not have to go down for it.
        hits="$(grep -E 'dnf -y install akmod-amneziawg' "$inst" | grep -cE 'установщик снова|installer again')"
        if [ "${hits:-0}" -eq 0 ]; then
            echo "$(basename "$inst"): the COPR advice for an outdated module is gone"
            return 1
        fi
        while IFS= read -r line; do
            case "$line" in
                *'rmmod amneziawg'*) ;;
                *)
                    echo "$(basename "$inst"): the COPR advice still sends a person to reboot the server"
                    printf '%s\n' "${line:0:200}"
                    return 1
                    ;;
            esac
        done < <(grep -E 'dnf -y install akmod-amneziawg' "$inst" | grep -E 'установщик снова|installer again')
    done
}

@test 'rpm: the reboot Secure Boot really needs is still advised, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        # A MOK key is written by the firmware on the next boot: this reboot is real,
        # and dropping it here would leave a Secure Boot host without a way out.
        if ! _extract "$inst" _rpm_secureboot_note | grep -q 'sudo reboot'; then
            echo "$(basename "$inst"): the MOK enrollment must still ask for a reboot"
            return 1
        fi
    done
}

@test 'docs: the reboot count is told apart by package family' {
    grep -q 'На RPM - одна' "$ROOT/README.md" \
        || { echo "README.md: the reboot bullet does not name the RPM count"; return 1; }
    grep -q 'One on RPM' "$ROOT/README.en.md" \
        || { echo "README.en.md: the reboot bullet does not name the RPM count"; return 1; }
    grep -q 'одна на RPM' "$ROOT/ADVANCED.md" \
        || { echo "ADVANCED.md: --no-reboot does not name the RPM count"; return 1; }
    grep -q 'one on RPM' "$ROOT/ADVANCED.en.md" \
        || { echo "ADVANCED.en.md: --no-reboot does not name the RPM count"; return 1; }
    grep -q 'перезагрузка одна' "$ROOT/INSTALL_VPS.ru.md" \
        || { echo "INSTALL_VPS.ru.md: the flow does not name the RPM count"; return 1; }
    grep -q 'there is one reboot' "$ROOT/INSTALL_VPS.md" \
        || { echo "INSTALL_VPS.md: the flow does not name the RPM count"; return 1; }
    grep -q 'once on RPM' "$ROOT/.devin/wiki.json" \
        || { echo ".devin/wiki.json: the install fact still counts two reboots for every family"; return 1; }
}
