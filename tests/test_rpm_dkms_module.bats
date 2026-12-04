#!/usr/bin/env bats
# amneziawg-dkms inside an RPM system is left alone: whoever brought a DKMS build onto
# Fedora or Enterprise Linux knows what they are doing. The installer therefore warns
# instead of refusing, and gives up its own module package - two amneziawg modules in
# one depmod tree make the load order a lottery, and the foreign one is already there.
# Both installers are checked: the RPM path has no live host in CI, so a drift between
# the port and the original shows up nowhere else.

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

# The predicate and what it calls, as a sourceable file. $2 names the packages the fake
# rpm must report as installed (space separated). The constants come from the installer
# itself, so this file cannot drift away from them.
_dkms_body() { # installer, installed names, output file
    {
        printf 'AWG_FAKE_RPM_DB="%s"\n' "$2"
        printf 'rpm() { local p; for p in $AWG_FAKE_RPM_DB; do [[ "$2" == "$p" ]] && return 0; done; return 1; }\n'
        grep -E '^AWG_RPM_FOREIGN_PKGS=' "$1"
        printf 'log_debug() { :; }\n'
        _extract "$1" _rpm_foreign_pkgs
        _extract "$1" _rpm_module_from_foreign_pkg
    } > "$3"
}

# The predicate of $1 when $2 are installed; the expected code is $3.
_says() { # installer, installed names, expected code
    local body="$BATS_TEST_TMPDIR/body.sh"
    _dkms_body "$1" "$2" "$body"
    run bash -c '. "$1"; _rpm_module_from_foreign_pkg' _ "$body"
    [ "$status" -eq "$3" ]
}

# What step 2 says the moment it has found the foreign packages: the block from the
# detection up to its closing fi.
_step2_foreign_block() { # installer
    _extract "$1" step2_install_rpm | awk '
        !got && /foreign="\$\(_rpm_foreign_pkgs\)"/ { got = 1; next }
        got && $0 == "    fi" { exit }
        got { print }
    '
}

@test 'rpm: an apt-path package owns the module, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        if ! _says "$inst" "amneziawg-dkms" 0; then
            echo "$(basename "$inst"): amneziawg-dkms must mean the module is not ours to install"
            return 1
        fi
        if ! _says "$inst" "amneziawg-kmod-amnezia" 0; then
            echo "$(basename "$inst"): amneziawg-kmod-amnezia carries a module too"
            return 1
        fi
    done
}

@test 'rpm: an ordinary RPM host still gets the COPR module package, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        if ! _says "$inst" "" 1; then
            echo "$(basename "$inst"): with no foreign package the COPR package is the module source"
            return 1
        fi
        if ! _says "$inst" "kernel-devel" 1; then
            echo "$(basename "$inst"): an unrelated package must not change where the module comes from"
            return 1
        fi
    done
}

@test 'rpm: step 2 warns about an apt-path module instead of refusing to install' {
    local inst block
    for inst in "$RU" "$EN"; do
        block="$(_step2_foreign_block "$inst")"
        if [ -z "$block" ]; then
            echo "$(basename "$inst"): the foreign check was not found in step2_install_rpm"
            return 1
        fi
        if ! printf '%s\n' "$block" | grep -q 'log_warn'; then
            echo "$(basename "$inst"): the foreign package must produce a warning"
            return 1
        fi
        if printf '%s\n' "$block" | grep -q 'die '; then
            echo "$(basename "$inst"): step 2 must not die on a package someone installed on purpose"
            return 1
        fi
    done
}

@test 'rpm: step 2 installs the tools alone when the module comes from the apt path' {
    local inst body
    for inst in "$RU" "$EN"; do
        body="$(_extract "$inst" step2_install_rpm)"
        if ! printf '%s\n' "$body" | grep -q 'install_packages "\$AWG_RPM_TOOLS"$'; then
            echo "$(basename "$inst"): there must be a call installing only the tools"
            return 1
        fi
        if ! printf '%s\n' "$body" | grep -q 'install_packages "\$AWG_RPM_TOOLS" "\$modpkg"'; then
            echo "$(basename "$inst"): the ordinary path with the COPR module package must stay"
            return 1
        fi
        if ! printf '%s\n' "$body" | grep -q '_rpm_module_wait'; then
            echo "$(basename "$inst"): the ordinary module wait must stay for the COPR path"
            return 1
        fi
    done
}

@test 'rpm: COPR is not asked for a module package that will not be installed' {
    local inst body guard demand
    for inst in "$RU" "$EN"; do
        body="$(_extract "$inst" _rpm_repo_setup)"
        if ! printf '%s\n' "$body" | grep -q '_rpm_module_from_foreign_pkg'; then
            echo "$(basename "$inst"): the module check of the repository must be guarded"
            return 1
        fi
        # Guarded, not deleted: the demand is still there for the ordinary path, and it
        # has to come after the guard, otherwise nothing is guarded at all.
        guard="$(printf '%s\n' "$body" | grep -n '_rpm_module_from_foreign_pkg' | head -n 1 | cut -d: -f1)"
        demand="$(printf '%s\n' "$body" | grep -n '_rpm_repo_has "\$modpkg"' | head -n 1 | cut -d: -f1)"
        if [ -z "$demand" ]; then
            echo "$(basename "$inst"): the ordinary COPR check for the module package disappeared"
            return 1
        fi
        if [ -z "$guard" ] || [ "$guard" -ge "$demand" ]; then
            echo "$(basename "$inst"): the guard must come before the demand for the module package"
            return 1
        fi
    done
}

@test 'rpm: --repair-module does not send an apt-path host to the COPR package' {
    local inst body
    for inst in "$RU" "$EN"; do
        body="$(_extract "$inst" _rpm_repair_module)"
        if ! printf '%s\n' "$body" | grep -q '_rpm_module_from_foreign_pkg'; then
            echo "$(basename "$inst"): repairing must know the module belongs to DKMS here"
            return 1
        fi
    done
}

