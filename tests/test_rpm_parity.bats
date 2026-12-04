#!/usr/bin/env bats
# install_amneziawg_en.sh is a port of install_amneziawg.sh, and on the RPM path the
# two must behave the same way: the same COPR chroot, the same module package, the same
# firewalld and the same uninstall sequence. A port drifts exactly where nobody looks -
# the RPM path has no live host in CI - so here the structure of every RPM function is
# compared between the files, and the detection helpers of both are run against a fake
# /etc/os-release for every platform of docs/support-matrix.json.

setup() {
    ROOT="${BATS_TEST_DIRNAME}/.."
    RU="$ROOT/install_amneziawg.sh"
    EN="$ROOT/install_amneziawg_en.sh"
    MATRIX="$ROOT/docs/support-matrix.json"
    [ -f "$RU" ] && [ -f "$EN" ] && [ -f "$MATRIX" ]
}

# The helpers of the RPM path, including the steps they branch into.
_rpm_funcs() {
    printf '%s\n' \
        _awg_pkg_family _os_vars_fill _rpm_on _rpm_target _rpm_module_pkg \
        _rpm_repo_write _rpm_copr_enable _rpm_repo_has _rpm_repo_setup \
        _rpm_install_tolerant _rpm_foreign_pkgs _rpm_module_from_foreign_pkg \
        _rpm_module_ready _rpm_module_depmod \
        _rpm_secureboot_state _rpm_secureboot_note _rpm_module_wait _rpm_module_info \
        _rpm_repair_module _rpm_copr_repo_files _rpm_uninstall_packages \
        setup_firewalld _firewalld_teardown step1_finalize step1_update_rpm \
        step2_install_rpm repair_module_cmd
}

# One function, header included, up to its closing brace at column zero.
_extract() { # file, name
    awk -v n="$2" '
        !got && index($0, n "() {") == 1 { got = 1; print; next }
        got && $0 == "}" { print; exit }
        got { print }
    ' "$1"
}

# The skeleton of a function: what it does, without the prose. Strings go first (a
# Russian and an English message are the same statement), then comments, then layout.
# Stripping comments before strings would eat the '#' inside "${x##*/vmlinuz-}".
_skeleton() {
    sed -e 's/"[^"]*"/""/g' \
        -e "s/'[^']*'/''/g" \
        -e 's/#.*$//' \
        -e 's/^[[:space:]]*//' \
        -e 's/[[:space:]]\{2,\}/ /g' \
        | grep -v '^[[:space:]]*$'
}

# The RPM helpers of one installer as a sourceable file. $2 is the fake os-release the
# helpers must read instead of /etc/os-release; the constants come from the installer
# itself, so this file cannot drift away from them.
_rpm_body() { # installer, fake os-release, output file
    {
        grep -E '^AWG_(RPM_MODULE|RPM_TOOLS|COPR)[A-Z0-9_]*=' "$1"
        printf 'AWG_FW_ZONE=amneziawg\nlog_debug() { :; }\n'
        _rpm_funcs | while read -r f; do _extract "$1" "$f"; done
    } | sed "s|/etc/os-release|$2|g" > "$3"
}

# What the detection says about a distribution: family|is it RPM|COPR chroot|module
# package. $1 installer, $2 ID, $3 VERSION_ID.
_probe() {
    local rel body
    rel="$BATS_TEST_TMPDIR/os-release"
    printf 'ID=%s\nVERSION_ID="%s"\nVERSION_CODENAME=x\n' "$2" "$3" > "$rel"
    body="$BATS_TEST_TMPDIR/body.sh"
    _rpm_body "$1" "$rel" "$body"
    bash -c '. "$1"
        AWG_PKG_MGR=""; OS_ID=""; OS_VERSION=""; OS_CODENAME=""
        fam=$(_awg_pkg_family)
        on=off; _rpm_on && on=on
        _os_vars_fill
        printf "%s|%s|%s|%s\n" "$fam" "$on" "$(_rpm_target)" "$(_rpm_module_pkg)"
    ' _ "$body"
}

# Matrix platforms, as id|version|copr_chroot|module_package and as id|version.
_matrix_dnf() {
    python3 -c "
import io, json, sys
d = json.load(io.open(sys.argv[1], encoding='utf-8'))
for p in d['platforms']:
    if p.get('pkg_mgr') == 'dnf':
        print('%s|%s|%s|%s' % (p['os'], p['version'], p['copr_chroot'], p['module_package']))
" "$MATRIX"
}

_matrix_apt() {
    python3 -c "
import io, json, sys
d = json.load(io.open(sys.argv[1], encoding='utf-8'))
for p in d['platforms']:
    if p.get('pkg_mgr') == 'apt':
        print('%s|%s' % (p['os'], p['version']))
" "$MATRIX"
}

@test 'rpm: the RPM path helpers exist in both installers' {
    local f missing=0
    while read -r f; do
        grep -q "^$f() {" "$RU" || { echo "missing in the RU installer: $f"; missing=1; }
        grep -q "^$f() {" "$EN" || { echo "missing in the EN installer: $f"; missing=1; }
    done < <(_rpm_funcs)
    [ "$missing" -eq 0 ]
}

@test 'rpm: RU and EN carry the same RPM code, prose aside' {
    local f bad=0
    while read -r f; do
        _extract "$RU" "$f" | _skeleton > "$BATS_TEST_TMPDIR/ru.$f"
        _extract "$EN" "$f" | _skeleton > "$BATS_TEST_TMPDIR/en.$f"
        [ -s "$BATS_TEST_TMPDIR/ru.$f" ] || { echo "could not extract $f from the RU installer"; bad=1; continue; }
        if ! diff -q "$BATS_TEST_TMPDIR/ru.$f" "$BATS_TEST_TMPDIR/en.$f" > /dev/null; then
            echo "divergence in $f (left RU, right EN):"
            diff "$BATS_TEST_TMPDIR/ru.$f" "$BATS_TEST_TMPDIR/en.$f" || true
            bad=1
        fi
    done < <(_rpm_funcs)
    [ "$bad" -eq 0 ]
}

@test 'rpm: detection on a dnf platform follows the matrix, RU and EN alike' {
    local id ver chroot mod inst got want bad=0
    [ -n "$(_matrix_dnf)" ] || { echo "the matrix lists no dnf platforms"; return 1; }
    while IFS='|' read -r id ver chroot mod; do
        [ -n "$id" ] || continue
        for inst in "$RU" "$EN"; do
            got="$(_probe "$inst" "$id" "$ver")"
            want="dnf|on|$chroot|$mod"
            [ "$got" = "$want" ] || { echo "$(basename "$inst") $id $ver: got [$got], want [$want]"; bad=1; }
        done
    done < <(_matrix_dnf)
    [ "$bad" -eq 0 ]
}

@test 'rpm: an apt platform never takes the RPM branch, RU and EN alike' {
    local id ver inst fam on target bad=0
    [ -n "$(_matrix_apt)" ] || { echo "the matrix lists no apt platforms"; return 1; }
    while IFS='|' read -r id ver; do
        [ -n "$id" ] || continue
        for inst in "$RU" "$EN"; do
            got="$(_probe "$inst" "$id" "$ver")"
            fam="$(printf '%s' "$got" | cut -d'|' -f1)"
            on="$(printf '%s' "$got" | cut -d'|' -f2)"
            target="$(printf '%s' "$got" | cut -d'|' -f3)"
            [ "$fam" = "apt" ] || { echo "$(basename "$inst") $id: the family must be apt, got [$got]"; bad=1; }
            [ "$on" = "off" ] || { echo "$(basename "$inst") $id: the RPM branch is on for an apt release"; bad=1; }
            [ -z "$target" ] || { echo "$(basename "$inst") $id: a COPR chroot was picked for an apt release [$target]"; bad=1; }
        done
    done < <(_matrix_apt)
    [ "$bad" -eq 0 ]
}

@test 'rpm: an unknown distribution is not taken for RPM, RU and EN alike' {
    local inst got fam on target
    for inst in "$RU" "$EN"; do
        got="$(_probe "$inst" sles 15)"
        fam="$(printf '%s' "$got" | cut -d'|' -f1)"
        on="$(printf '%s' "$got" | cut -d'|' -f2)"
        target="$(printf '%s' "$got" | cut -d'|' -f3)"
        [ -z "$fam" ] || { echo "$(basename "$inst"): unknown family $fam must stay empty, got [$got]"; return 1; }
        [ "$on" = "off" ] || { echo "$(basename "$inst"): an unknown distribution must not take the RPM branch, got [$got]"; return 1; }
        [ -z "$target" ] || { echo "$(basename "$inst"): an unknown distribution must not get a COPR chroot, got [$got]"; return 1; }
    done
}

