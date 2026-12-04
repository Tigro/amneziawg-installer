#!/usr/bin/env bats
# The RPM path installs by the package names of its own family. Two faults met in one
# line of step 1: the installer asked dnf for "gpg", a name no RPM package carries
# (gnupg2 ships it as a virtual Provides), and _rpm_pkg_present trusted "rpm -q" alone.
# So dnf installed gnupg2, the check after it found no package named gpg, and the
# strict _rpm_install_packages died - on every RPM host. Both installers are checked:
# the RPM path has no live host in CI, so drift shows up nowhere else.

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

# A sourceable file: _rpm_pkg_present over an rpm shim. $2 names the packages the shim
# reports under "rpm -q <name>", $3 the names it reports only under
# "rpm -q --whatprovides <name>" - which is how gnupg2 and its "Provides: gpg" look to
# rpm. Every call is logged, so a test can tell which query answered.
_present_body() { # installer, real names, virtual names, output file
    {
        printf 'AWG_FAKE_RPM_DB="%s"\n' "$2"
        printf 'AWG_FAKE_RPM_PROVIDES="%s"\n' "$3"
        printf 'rpm() {\n'
        printf '    printf "%%s\\n" "$*" >> "$AWG_RPM_CALLS"\n'
        printf '    local name="" p want_provides=0\n'
        printf '    [[ "${1:-}" == "-q" ]] || return 2\n'
        printf '    shift\n'
        printf '    for p in "$@"; do\n'
        printf '        [[ "$p" == "--whatprovides" ]] && want_provides=1\n'
        printf '    done\n'
        printf '    for p in "$@"; do [[ "$p" == -* ]] || name="$p"; done\n'
        printf '    if [[ "$want_provides" -eq 1 ]]; then\n'
        printf '        for p in $AWG_FAKE_RPM_PROVIDES; do [[ "$name" == "$p" ]] && return 0; done\n'
        printf '        return 1\n'
        printf '    fi\n'
        printf '    for p in $AWG_FAKE_RPM_DB; do [[ "$name" == "$p" ]] && return 0; done\n'
        printf '    return 1\n'
        printf '}\n'
        _extract "$1" _rpm_pkg_present
    } > "$4"
}

# Ask the real function of the real installer: $2 real names, $3 virtual names,
# $4 the name to ask about, $5 the exit code expected.
_asks() { # installer, real names, virtual names, queried name, expected code
    local body="$BATS_TEST_TMPDIR/pkg_present.sh"
    _present_body "$1" "$2" "$3" "$body"
    export AWG_RPM_CALLS="$BATS_TEST_TMPDIR/calls"
    : > "$AWG_RPM_CALLS"
    run bash -c '. "$1"; _rpm_pkg_present "$2"' _ "$body" "$4"
    [ "$status" -eq "$5" ]
}

@test 'rpm: a name carried only as Provides is an installed package, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        # The live shape: gnupg2 is installed and carries the virtual name gpg.
        if ! _asks "$inst" "gnupg2" "gpg" "gpg" 0; then
            echo "$(basename "$inst"): dnf installs gnupg2 for the name gpg, so gpg is present"
            return 1
        fi
    done
}

@test 'rpm: a real package name is answered by the plain query, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        if ! _asks "$inst" "amneziawg-tools" "" "amneziawg-tools" 0; then
            echo "$(basename "$inst"): an installed package under its own name must pass"
            return 1
        fi
        # The fallback is a fallback: an installed package must not pay for a second
        # rpm query, or every call in the installer would run two of them.
        if grep -q -- '--whatprovides' "$AWG_RPM_CALLS"; then
            echo "$(basename "$inst"): the plain query answered, --whatprovides must not run"
            return 1
        fi
    done
}

@test 'rpm: a package that is not there is still reported missing, RU and EN' {
    local inst
    for inst in "$RU" "$EN"; do
        if ! _asks "$inst" "" "" "gpg" 1; then
            echo "$(basename "$inst"): nothing installed must not pass - the fallback is not a yes"
            return 1
        fi
        # Installed, but not carrying that name: the virtual query must not invent it.
        if ! _asks "$inst" "gnupg2" "" "gpg" 1; then
            echo "$(basename "$inst"): a name nothing provides must stay missing"
            return 1
        fi
    done
}

@test 'rpm: step 1 asks for gnupg2 on RPM and gpg on apt, RU and EN' {
    local inst body n_rpm n_rpm_pkg n_else n_apt_pkg
    for inst in "$RU" "$EN"; do
        body="$(_extract "$inst" step1_finalize)"
        n_rpm="$(printf '%s\n' "$body" | grep -n 'if _rpm_on; then' | head -n 1 | cut -d: -f1)"
        n_rpm_pkg="$(printf '%s\n' "$body" | grep -n 'install_packages curl wget gnupg2 sudo' | head -n 1 | cut -d: -f1)"
        n_else="$(printf '%s\n' "$body" | grep -n '^    else$' | head -n 1 | cut -d: -f1)"
        n_apt_pkg="$(printf '%s\n' "$body" | grep -n 'install_packages curl wget gpg sudo' | head -n 1 | cut -d: -f1)"
        if [ -z "$n_rpm" ] || [ -z "$n_rpm_pkg" ] || [ -z "$n_else" ] || [ -z "$n_apt_pkg" ]; then
            echo "$(basename "$inst"): step 1 must install gnupg2 on RPM and gpg on apt"
            printf '%s\n' "$body" | grep -n 'install_packages curl'
            return 1
        fi
        # A name in the wrong branch is the same death, only on the other family.
        if [ "$n_rpm" -ge "$n_rpm_pkg" ] || [ "$n_rpm_pkg" -ge "$n_else" ]; then
            echo "$(basename "$inst"): gnupg2 must sit inside the _rpm_on branch"
            return 1
        fi
        if [ "$n_else" -ge "$n_apt_pkg" ]; then
            echo "$(basename "$inst"): the apt name gpg must sit in the apt branch"
            return 1
        fi
    done
}

@test 'rpm: both twins carry the RPM package name and the virtual-name query' {
    local inst
    for inst in "$RU" "$EN"; do
        if ! grep -q 'install_packages curl wget gnupg2 sudo' "$inst"; then
            echo "$(basename "$inst"): the RPM name is missing from this twin"
            return 1
        fi
        if ! grep -q 'rpm -q --whatprovides' "$inst"; then
            echo "$(basename "$inst"): the virtual-name query is missing from this twin"
            return 1
        fi
    done
}
