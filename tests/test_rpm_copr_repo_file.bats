#!/usr/bin/env bats
# COPR publishes one directory per major branch: rhel-9 and rhel-10. Checked at the
# source on 2026-12-04: results/tigro/amneziawg/rhel-9-x86_64/ answers 200, while
# rhel-9.9-x86_64/ answers 404 - a chroot with a minor simply is not there.
# Enterprise Linux writes VERSION_ID with a minor ("9.5" on AlmaLinux, Rocky and
# RHEL alike), so a chroot assembled straight from it points at a repository that
# does not exist, and the same minor spoils the epel-release address, which is
# epel-release-latest-9.noarch.rpm and nothing else. These tests run the real
# helpers of both installers against a fake /etc/os-release and compare the written
# .repo file with the block COPR itself publishes.

setup() {
    ROOT="${BATS_TEST_DIRNAME}/.."
    RU="$ROOT/install_amneziawg.sh"
    EN="$ROOT/install_amneziawg_en.sh"
    MATRIX="$ROOT/docs/support-matrix.json"
    [ -f "$RU" ] && [ -f "$EN" ] && [ -f "$MATRIX" ]
}

# One function, header included, up to its closing brace at column zero.
_extract() { # file, name
    awk -v n="$2" '
        !got && index($0, n "() {") == 1 { got = 1; print; next }
        got && $0 == "}" { print; exit }
        got { print }
    ' "$1"
}

# The repository helpers as a sourceable file. The constants come from the
# installer itself, so this file cannot drift away from them, and /etc/os-release
# is replaced with the fake release the case provides.
_body() { # installer, fake os-release, out file
    {
        grep -E '^AWG_(RPM_MODULE|RPM_TOOLS|COPR|EPEL)[A-Z0-9_]*=' "$1"
        printf 'AWG_FW_ZONE=amneziawg\n_install_temp_files=()\n'
        printf 'log() { :; }\nlog_debug() { :; }\nlog_error() { echo "ERR: $*" >&2; }\n'
        for f in _os_vars_fill _rpm_target _rpm_module_pkg _rpm_repo_write; do
            _extract "$1" "$f"
        done
    } | sed "s|/etc/os-release|$2|g" > "$3"
}

# Detection plus the repository file the installer would leave on the host, for one
# release. Output: "OS_VERSION|chroot", then the file itself.
# $1 installer, $2 ID, $3 VERSION_ID
_probe() {
    local rel body out
    rel="$BATS_TEST_TMPDIR/os-release"
    printf 'ID=%s\nVERSION_ID="%s"\nVERSION_CODENAME=x\n' "$2" "$3" > "$rel"
    body="$BATS_TEST_TMPDIR/body.sh"
    _body "$1" "$rel" "$body"
    out="$BATS_TEST_TMPDIR/repo-$2-$3.repo"
    REPO="$out" bash -c '. "$1"
        OS_ID=""; OS_VERSION=""; OS_CODENAME=""
        AWG_COPR_REPO_FILE="$REPO"
        _os_vars_fill
        _rpm_repo_write "$(_rpm_target)" || exit 3
        printf "%s|%s\n" "$OS_VERSION" "$(_rpm_target)"
        printf "%s\n" "---FILE---"
        cat "$AWG_COPR_REPO_FILE"
    ' _ "$body"
}

# The block COPR publishes for tigro/amneziawg, key for key, as the project page and
# `dnf copr enable` write it. $1 - chroot.
_canonical_repo() {
    printf '[copr:copr.fedorainfracloud.org:tigro:amneziawg]\n'
    printf 'name=Copr repo for amneziawg owned by tigro\n'
    printf 'baseurl=https://download.copr.fedorainfracloud.org/results/tigro/amneziawg/%s-$basearch/\n' "$1"
    printf 'type=rpm-md\nskip_if_unavailable=True\ngpgcheck=1\n'
    printf 'gpgkey=https://download.copr.fedorainfracloud.org/results/tigro/amneziawg/pubkey.gpg\n'
    printf 'repo_gpgcheck=0\nenabled=1\nenabled_metadata=1\n'
}

@test 'rpm: an EL VERSION_ID with a minor still gives the major chroot (RU + EN)' {
    local f id ver want got bad=0
    # Real VERSION_ID values - AlmaLinux 9.5, Rocky 9.4, RHEL 10.0 - all of them
    # have to land on the one directory COPR publishes for the branch.
    while IFS='|' read -r id ver want; do
        [ -n "$id" ] || continue
        for f in "$RU" "$EN"; do
            run _probe "$f" "$id" "$ver"
            [ "$status" -eq 0 ] || { echo "$(basename "$f") $id $ver: rc=$status $output"; bad=1; continue; }
            got="$(printf '%s\n' "$output" | sed -n 1p | cut -d'|' -f2)"
            [ "$got" = "$want" ] || { echo "$(basename "$f") $id $ver: chroot [$got], want [$want]"; bad=1; }
        done
    done <<'CASES'
almalinux|9.5|rhel-9
rocky|9.4|rhel-9
rhel|10.0|rhel-10
almalinux|10.0|rhel-10
CASES
    [ "$bad" -eq 0 ]
}

@test 'rpm: OS_VERSION of an EL host keeps no minor for the rest of the RPM path (RU + EN)' {
    local f id ver want got bad=0
    # The same major feeds the epel-release address and the kmod weak-updates path,
    # so a minor left here spoils more than the repository file.
    while IFS='|' read -r id ver want; do
        [ -n "$id" ] || continue
        for f in "$RU" "$EN"; do
            run _probe "$f" "$id" "$ver"
            got="$(printf '%s\n' "$output" | sed -n 1p | cut -d'|' -f1)"
            [ "$got" = "$want" ] || { echo "$(basename "$f") $id $ver: OS_VERSION [$got], want [$want]"; bad=1; }
        done
    done <<'CASES'
almalinux|9.5|9
rhel|10.0|10
fedora|43|43
centos|10|10
CASES
    [ "$bad" -eq 0 ]
}

@test 'rpm: the .repo file is the block COPR publishes, byte for byte (RU + EN)' {
    local f want got_file
    for f in "$RU" "$EN"; do
        run _probe "$f" almalinux 9.5
        [ "$status" -eq 0 ] || { echo "$(basename "$f"): rc=$status $output"; return 1; }
        want="$(_canonical_repo rhel-9)"
        got_file="$(printf '%s\n' "$output" | sed -n '/^---FILE---$/,$p' | sed '1d')"
        if [ "$got_file" != "$want" ]; then
            echo "$(basename "$f") wrote a repository file different from the COPR block:"
            diff <(printf '%s\n' "$want") <(printf '%s\n' "$got_file") || true
            return 1
        fi
    done
}

@test 'rpm: no address written for an EL host carries a minor version (RU + EN)' {
    local f pair bad=0
    for f in "$RU" "$EN"; do
        for pair in "almalinux 9.5" "rhel 10.0" "rocky 9.4"; do
            set -- $pair
            run _probe "$f" "$1" "$2"
            # A dot between digits in baseurl or gpgkey is a chroot that does not
            # exist (rhel-9.5). $basearch carries no digits, so it cannot fire here.
            if printf '%s\n' "$output" | grep -E '^(baseurl|gpgkey)=' | grep -qE '[0-9]\.[0-9]'; then
                echo "$(basename "$f") $1 $2: a version with a minor reached the repository file:"
                printf '%s\n' "$output" | grep -E '^(baseurl|gpgkey)='
                bad=1
            fi
        done
    done
    [ "$bad" -eq 0 ]
}

@test 'rpm: the file leaves basearch for dnf and never bakes in the runner (RU + EN)' {
    local f base
    for f in "$RU" "$EN"; do
        run _probe "$f" almalinux 9.5
        [ "$status" -eq 0 ] || { echo "$(basename "$f"): rc=$status"; return 1; }
        base="$(printf '%s\n' "$output" | sed -n 's/^baseurl=//p')"
        [ -n "$base" ] || { echo "$(basename "$f"): no baseurl written"; return 1; }
        printf '%s' "$base" | grep -qF -- '-$basearch/' \
            || { echo "$(basename "$f"): baseurl lost the dnf variable: $base"; return 1; }
        # The architecture of the machine running the test must not appear.
        if printf '%s' "$base" | grep -qF -- "$(uname -m)"; then
            echo "$(basename "$f"): baseurl carries the runner architecture: $base"
            return 1
        fi
    done
}

@test 'rpm: the support matrix never names a chroot with a minor' {
    local bad
    bad=$(python3 -c "
import io, json, sys
d = json.load(io.open(sys.argv[1], encoding='utf-8'))
print('\n'.join(
    '%s %s -> %s' % (p['os'], p['version'], p['copr_chroot'])
    for p in d['platforms']
    if p.get('pkg_mgr') == 'dnf'
    and ('.' in p['copr_chroot'] or not p['copr_chroot'].endswith(str(p['version'])))))
" "$MATRIX")
    [ -z "$bad" ] || { echo "chroots that are not one directory per major branch:"; printf '%s\n' "$bad"; return 1; }
}
