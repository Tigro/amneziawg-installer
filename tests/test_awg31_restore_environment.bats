#!/usr/bin/env bats
# The third-line environment check restore runs (decision Р6) is a COPY of the
# installer's, because the installer needs it at step 3 and the library only
# arrives at step 5. These cases pin the copies to the installer in SOURCE, per
# language (the RU and EN twins differ in their messages, so each library is
# compared with the installer of its own language), and check the restore
# blocker's own order and codes. The end-to-end restore cases live in
# test_awg31_backup_restore.bats.

bats_require_minimum_version 1.5.0

R="${BATS_TEST_DIRNAME}/.."

# _src <file> <function> : the function's source from its header line to the
# closing brace or parenthesis at column 0, CR stripped (Windows checkouts).
_src() {
    awk -v n="$2" '
        !on && ($0 == n "() {" || $0 == n "() (") { on = 1; close_ = ($0 ~ /\{$/) ? "}" : ")" }
        on { print }
        on && $0 == close_ { exit }
    ' "$1" | tr -d '\r'
}

# The skeleton of a function: what it does, without the prose. The same normalizer
# as in tests/test_rpm_parity.bats - strings go first (a Russian and an English
# message are the same statement), then comments, then layout. Stripping comments
# before strings would eat the '#' inside "${x##*/vmlinuz-}".
_skeleton() {
    sed -e 's/"[^"]*"/""/g' \
        -e "s/'[^']*'/''/g" \
        -e 's/#.*$//' \
        -e 's/^[[:space:]]*//' \
        -e 's/[[:space:]]\{2,\}/ /g' \
        | grep -v '^[[:space:]]*$'
}

# The family resolver of either file under one name. The library copy is named
# differently on purpose - it must not shadow the installer's function when the
# installer sources the library at step 5 - so the comparison compares the table,
# not the header.
_fam_skel() { # file, name
    _src "$1" "$2" | sed "1s|^$2() {|pkg_family() {|" | _skeleton
}

@test "the copied environment functions match the installer in source, both languages" {
    local f pair inst lib a b
    for pair in "install_amneziawg.sh awg_common.sh" "install_amneziawg_en.sh awg_common_en.sh"; do
        read -r inst lib <<< "$pair"
        for f in _kernel_supports_awg3 _awg31_host_arch awg31_tools_support awg31_module_support _awg31_module_probe; do
            a=$(_src "$R/$inst" "$f")
            b=$(_src "$R/$lib" "$f")
            [ -n "$a" ] || { echo "missing in $inst: $f"; return 1; }
            [ -n "$b" ] || { echo "missing in $lib: $f"; return 1; }
            [ "$a" = "$b" ] || { echo "$f: $lib diverges from $inst"; diff <(echo "$a") <(echo "$b") | head -20; return 1; }
        done
    done
}

@test "the family table is the same in the installer and both libraries" {
    # awg31_restore_blocker resolves an unset AWG_PKG_MGR through its own copy of
    # the family table, because manage never runs step 0. The copy exists so the
    # library cannot overwrite the installer's own function; that also means its
    # ID list can rot in silence - an EL9 host would then be read as apt and the
    # restore would refuse 3.1 with reason `kernel`. Prose differs, the table may
    # not, so the comparison is made on the skeleton: strings and comments out.
    local a b pair inst lib
    for pair in "install_amneziawg.sh awg_common.sh" "install_amneziawg_en.sh awg_common_en.sh"; do
        read -r inst lib <<< "$pair"
        a=$(_fam_skel "$R/$inst" _awg_pkg_family)
        b=$(_fam_skel "$R/$lib" _awg31_pkg_family)
        [ -n "$a" ] || { echo "missing in $inst: _awg_pkg_family"; return 1; }
        [ -n "$b" ] || { echo "missing in $lib: _awg31_pkg_family"; return 1; }
        [ "$a" = "$b" ] || { echo "$lib: the family table diverges from $inst";
            diff <(echo "$a") <(echo "$b") | head -20; return 1; }
    done
    a=$(_fam_skel "$R/awg_common.sh" _awg31_pkg_family)
    b=$(_fam_skel "$R/awg_common_en.sh" _awg31_pkg_family)
    [ "$a" = "$b" ] || { echo "the two libraries resolve the family differently";
        diff <(echo "$a") <(echo "$b") | head -20; return 1; }
}

@test "the restore blocker is the same logic in both languages" {
    local a b
    a=$(_src "$R/awg_common.sh" awg31_restore_blocker)
    b=$(_src "$R/awg_common_en.sh" awg31_restore_blocker)
    [ -n "$a" ]
    [ "$a" = "$b" ]
}

# _blocker <arch> <kernel> [tools_ok 0|1] [module rc] [family apt|dnf|""] [os_id] :
# run the real blocker from the library with the host facts and the two
# capabilities stubbed. The family is passed explicitly and defaults to apt: the
# assertions below describe the apt rule, while an unset marker makes the library
# resolve it from the HOST (/etc/os-release), so on an RPM build box every apt
# assertion would silently measure the RPM rule instead. An empty family leaves the
# marker unset and tests that resolution itself; then os_id pins the recorded OS_ID
# so the result does not depend on the build machine either.
_blocker() {
    local lib="$1" arch="$2" kver="$3" tools="${4:-0}" mod="${5:-0}" mgr="${6-apt}" osid="${7-}"
    ARCH="$arch" KVER="$kver" TOOLS="$tools" MOD="$mod" MGR="$mgr" OSID="$osid" timeout 30 bash -c '
        log() { :; }; log_warn() { :; }; log_error() { :; }; log_debug() { :; }
        source "$1" >/dev/null 2>&1 || true
        [[ -z "$MGR" ]] || export AWG_PKG_MGR="$MGR"
        [[ -z "$OSID" ]] || export OS_ID="$OSID"
        _awg31_host_arch() { printf "%s" "$ARCH"; }
        uname() { [[ "$1" == -r ]] && { echo "$KVER"; return 0; }; command uname "$@"; }
        awg31_tools_support() { return "$TOOLS"; }
        awg31_module_support() { return "$MOD"; }
        awg31_restore_blocker
    ' _ "$lib"
}

@test "restore blocker: codes and their order, both languages" {
    local lib
    for lib in "$R/awg_common.sh" "$R/awg_common_en.sh"; do
        [ "$(_blocker "$lib" amd64 6.8.0)" = pass ]
        [ "$(_blocker "$lib" x86_64 6.8.0)" = pass ]
        [ "$(_blocker "$lib" "" 6.8.0)" = arch_unknown ]
        # 64-bit ARM is judged like x86_64 since v6.2.0; 32-bit ARM and
        # big-endian aarch64 keep the arm code
        [ "$(_blocker "$lib" arm64 6.8.0)" = pass ]
        [ "$(_blocker "$lib" aarch64 6.8.0)" = pass ]
        [ "$(_blocker "$lib" arm64 6.1.0-25-arm64)" = kernel ]
        [ "$(_blocker "$lib" arm64 6.8.0 0 1)" = module_line2 ]
        [ "$(_blocker "$lib" armhf 6.8.0)" = arm ]
        [ "$(_blocker "$lib" armv7l 6.8.0)" = arm ]
        [ "$(_blocker "$lib" aarch64_be 6.8.0)" = arm ]
        [ "$(_blocker "$lib" riscv64 6.8.0)" = arch_unsupported ]
        [ "$(_blocker "$lib" amd64 6.1.0-25-amd64)" = kernel ]
        # architecture and kernel come BEFORE the tools: 32-bit ARM with old tools is arm
        [ "$(_blocker "$lib" armhf 6.8.0 1)" = arm ]
        [ "$(_blocker "$lib" arm64 6.8.0 1)" = tools_old ]
        [ "$(_blocker "$lib" amd64 6.1.0 1)" = kernel ]
        [ "$(_blocker "$lib" amd64 6.8.0 1)" = tools_old ]
        # tools BEFORE the module: the probe runs with those tools
        [ "$(_blocker "$lib" amd64 6.8.0 1 1)" = tools_old ]
        [ "$(_blocker "$lib" amd64 6.8.0 0 1)" = module_line2 ]
        [ "$(_blocker "$lib" amd64 6.8.0 0 2)" = module_probe_failed ]
    done
}

@test "restore blocker: the RPM path ignores the kernel threshold, both languages" {
    # The 6.7 threshold is an apt/PPA rule about HOW the module gets built. On RPM
    # the module arrives from COPR already built for the family, so an EL9 host with
    # a 5.14 kernel must be allowed to restore a 3.1 backup - refusing it would bury
    # a server whose module does understand the third line (the same bypass the
    # installer gate has; the library copy must not fall behind it).
    local lib
    for lib in "$R/awg_common.sh" "$R/awg_common_en.sh"; do
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 dnf)" = pass ]
        [ "$(_blocker "$lib" x86_64 5.14.0-427.44.1.el9_4.x86_64 0 0 dnf)" = pass ]
        [ "$(_blocker "$lib" aarch64 5.14.0-427.44.1.el9_4.aarch64 0 0 dnf)" = pass ]
        # the same host under the apt rule does get the kernel code: what decides is
        # the family, not the kernel
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 apt)" = kernel ]
        # on RPM the probes still decide - the bypass is not a blank cheque
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 1 0 dnf)" = tools_old ]
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 1 dnf)" = module_line2 ]
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 2 dnf)" = module_probe_failed ]
        # and the architecture still comes first: 32-bit ARM is not a third-line host
        [ "$(_blocker "$lib" armhf 5.14.0-427.44.1.el9_4.x86_64 0 0 dnf)" = arm ]
    done
}

@test "restore blocker: with no marker the family is resolved, OS_ID first, both languages" {
    # manage never runs step 0, so AWG_PKG_MGR is empty when it calls the blocker;
    # the library then resolves the family on its own. OS_ID - recorded at install
    # time - wins over /etc/os-release, which also keeps this check independent of
    # whatever machine it runs on.
    local lib
    for lib in "$R/awg_common.sh" "$R/awg_common_en.sh"; do
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 "" almalinux)" = pass ]
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 "" fedora)" = pass ]
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 "" ubuntu)" = kernel ]
        # an unknown family is not dnf: the apt rule stays, the conservative choice
        [ "$(_blocker "$lib" amd64 5.14.0-427.44.1.el9_4.x86_64 0 0 "" somegdistro)" = kernel ]
    done
}

# _reason_txt <lib> <code> <family apt|dnf|""> [os_id] : the reason text of the
# library with the family pinned the way restore gets it. An empty family leaves
# the marker unset, so the resolution itself is what runs - then os_id keeps the
# result independent of the machine the suite runs on.
_reason_txt() {
    local lib="$1" code="$2" mgr="${3-apt}" osid="${4-}"
    MGR="$mgr" OSID="$osid" timeout 30 bash -c '
        log() { :; }; log_warn() { :; }; log_error() { :; }; log_debug() { :; }
        source "$1" >/dev/null 2>&1 || true
        [[ -z "$MGR" ]] || export AWG_PKG_MGR="$MGR"
        [[ -z "$OSID" ]] || export OS_ID="$OSID"
        _awg31_restore_blocker_reason "$2"
    ' _ "$lib" "$code"
}

@test "restore: the repair commands belong to the package family, both languages" {
    # A restore refusal on RPM that advised apt-get sent the owner of a Fedora box
    # after a package manager the system does not have: there the tools and the
    # module package come from COPR. The text follows the same family the verdict
    # was made under, and manage resolves it without step 0 (OS_ID, then
    # /etc/os-release) - the marker alone is not enough there.
    local lib code apttxt dnftxt
    for lib in "$R/awg_common.sh" "$R/awg_common_en.sh"; do
        for code in tools_old module_line2; do
            apttxt=$(_reason_txt "$lib" "$code" apt)
            dnftxt=$(_reason_txt "$lib" "$code" dnf)
            [ -n "$apttxt" ] && [ -n "$dnftxt" ] || { echo "$lib $code: an empty text"; return 1; }
            [[ "$apttxt" != "$dnftxt" ]] || { echo "$lib $code: one text for both families"; return 1; }
            [[ "$apttxt" == *"apt-get"* ]] || { echo "$lib $code (apt): lost apt-get: $apttxt"; return 1; }
            [[ "$dnftxt" == *"dnf -y install"* ]] || { echo "$lib $code (dnf): no dnf command: $dnftxt"; return 1; }
            [[ "$dnftxt" != *"apt-get"* ]] || { echo "$lib $code (dnf): advises apt: $dnftxt"; return 1; }
            [[ "$dnftxt" != *"dkms"* ]] || { echo "$lib $code (dnf): advises dkms: $dnftxt"; return 1; }
        done
        # The COPR packages by name, each in its own refusal.
        [[ "$(_reason_txt "$lib" tools_old dnf)" == *"amneziawg-tools"* ]] \
            || { echo "$lib tools_old (dnf): the tools package is not named"; return 1; }
        dnftxt=$(_reason_txt "$lib" module_line2 dnf)
        [[ "$dnftxt" == *"akmod-amneziawg"* && "$dnftxt" == *"kmod-amneziawg"* ]] \
            || { echo "$lib module_line2 (dnf): the module packages are not named: $dnftxt"; return 1; }
        # Without the marker - the manage path - the recorded OS_ID decides, so an
        # RPM server gets the RPM advice and an apt server keeps the PPA one.
        for code in tools_old module_line2; do
            [[ "$(_reason_txt "$lib" "$code" "" almalinux)" == *"dnf -y install"* ]] \
                || { echo "$lib $code: an EL server without the marker did not get the RPM advice"; return 1; }
            [[ "$(_reason_txt "$lib" "$code" "" ubuntu)" == *"apt-get"* ]] \
                || { echo "$lib $code: an apt server without the marker lost the PPA advice"; return 1; }
        done
    done
}

@test "restore blocker: every code has its own reason text, both languages" {
    local lib code txt seen
    for lib in "$R/awg_common.sh" "$R/awg_common_en.sh"; do
        seen=""
        for code in arch_unknown arm arch_unsupported kernel tools_old module_line2 module_probe_failed ""; do
            txt=$(timeout 30 bash -c 'log(){ :; }; log_warn(){ :; }; log_error(){ :; }; log_debug(){ :; }; source "$1" >/dev/null 2>&1; _awg31_restore_blocker_reason "$2"' _ "$lib" "$code")
            [ -n "$txt" ] || { echo "$lib: no text for $code"; return 1; }
            [[ "$txt" != *"'$code'"* ]] || { echo "$lib: $code falls to the unknown branch"; return 1; }
            [[ "$seen" != *"|$txt|"* ]] || { echo "$lib: $code repeats another text"; return 1; }
            seen+="|$txt|"
        done
    done
}
