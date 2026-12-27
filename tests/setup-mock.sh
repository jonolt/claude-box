#!/usr/bin/env bash
# =============================================================================
#  tests/setup-mock.sh – checks claude-box-setup's run control: the device-only run (item 16:
#  option detection incl. --base-only with device options (BO-9: a --base-only run, not device-only),
#  the installed-box check incl. the base-inputs label (BO-11), the stop after step 6c) and the run log (item 17:
#  folder checks, file mode, first/last line on success, abort, exit code and Ctrl-C, the tee with
#  a closed terminal pipe, retention, step-7 timestamps). No root, no network, no podman; writes
#  only to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/setup-mock.sh      (exit 0 = all PASS)
#
#  Like the other mock tests, the code under test is cut out of setup (functions by name, two
#  top-level slices by their first/last line) and never copied here: the option parser (from
#  'build_flags=()' up to the --show-updates dispatch) and the tail of setup (from the
#  device-only stop after step 6c to the end of the file, i.e. the image builds and step 7) run
#  with stubs (as_claude logs its argv, podman_build logs and exits 99). The log functions run for
#  real (tee, noclobber, a process group's SIGINT) with two test-only PATH stubs: stat maps the test
#  user's uid to 0, chown does nothing. A revoke-only run runs end to end from the option parser to
#  the device-only stop (BO-13; udevadm, install and the access probes stubbed, rule paths in $TMP).
#  NOT covered: steps 1–6c of other runs (they need root and udev), anything podman or udev does,
#  a real terminal (sudo's pty, hangup), root-owned /var/log.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)") && [[ -d $TMP && $TMP == /?* ]] || { echo "FAIL: cannot create a temp folder (mktemp -d)"; exit 1; }
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()   { grep -qF -- "$2" "$1"; }
hasnt() { [[ -f $1 ]] && ! grep -qF -- "$2" "$1"; }
# line FILE TEXT – number of the first line that is exactly TEXT (empty if none)
line()  { grep -nxF -- "$2" "$1" | head -1 | cut -d: -f1; }

# extract FILE NAME – the same extractor as tests/serial-mock.sh
extract() {
  awk -v n="$2" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$1"
}
# slice FILE FIRST [LAST] – the lines from the one that is exactly FIRST up to (not including) the
# one that is exactly LAST (to the end without LAST)
slice() {
  awk -v a="$2" -v b="${3-}" '$0 == a { on = 1 } on && b != "" && $0 == b { exit } on { print }' "$1"
}

# ---- the code under test
missing=()
extract "$SETUP" abort >"$TMP/abort.sh"; [[ -s $TMP/abort.sh ]] || missing+=("setup:abort")
extract "$SETUP" devices_only_ok >"$TMP/dook.sh"; [[ -s $TMP/dook.sh ]] || missing+=("setup:devices_only_ok")
# the pins-label reader devices_only_ok calls (BO-9: one reader, shared with step 7)
extract "$SETUP" image_pins >>"$TMP/dook.sh"; grep -qF 'image_pins() {' "$TMP/dook.sh" || missing+=("setup:image_pins")
# BO-11 (BO-10 F.2): the base-inputs label check – the label reader, the hash, and the writer of the
# base context (its here-docs hold a '}' line, so it is cut up to its own end line, not by extract)
for f in image_base_inputs base_inputs_hash; do
  extract "$SETUP" "$f" >>"$TMP/dook.sh"; grep -qF "$f() {" "$TMP/dook.sh" || missing+=("setup:$f")
done
awk '/^write_base_ctx\(\) \{/ { on = 1 } on { print } on && /^\}   # write_base_ctx$/ { exit }' "$SETUP" >"$TMP/wbc.sh"
[[ $(tail -1 "$TMP/wbc.sh") == '}   # write_base_ctx' ]] || missing+=("setup:write_base_ctx")
cat "$TMP/wbc.sh" >>"$TMP/dook.sh"
extract "$SETUP" bctx_cleanup >>"$TMP/dook.sh"   # BO-12 item 8 (absent before: not required here)
extract "$SETUP" revoke_checks >>"$TMP/dook.sh"   # BO-13 item 1 (absent before: not required here)
slice "$SETUP" 'build_flags=()' 'if (( show_updates )); then show_updates; exit 0; fi' >"$TMP/opts.sh"
grep -qF 'devices_only=1' "$TMP/opts.sh" || missing+=("setup:option parser with devices_only")
slice "$SETUP" '# DEVICE-ONLY RUN: stop after step 6c – no proxy/base build, no step 7 (no plugin build, no' >"$TMP/tail.sh"
grep -qF 'podman_build "$PROXY_IMAGE:new"' "$TMP/tail.sh" || missing+=("setup:tail from the device-only stop")
if (( ${#missing[@]} )); then
  echo "FAIL extract: not found: ${missing[*]}"; exit 1
fi

# ---- 1. which option sets make a device-only run
# opts ARG… – run the parser slice, print devices_only
opts() {
  # shellcheck disable=SC1090
  ( set -euo pipefail; source "$TMP/abort.sh"; show_updates() { :; }
    set -- "$@"; source "$TMP/opts.sh"; echo "devices_only=$devices_only"; echo "revoke_only=${revoke_only-unset}" )
}
dcase() {  # dcase WANT ARG…
  local want=$1; shift
  opts "$@" >"$TMP/o" 2>&1
  check "16 options: '$*' -> devices_only=$want" "$TMP/o" grep -qx "devices_only=$want" "$TMP/o"
}
dcase 1 --usb-serial 10c4:ea60:ABC
dcase 1 --usb-serial=10c4:ea60:ABC --usb-serial 303a:1001:58:E6:C5:19:A1:F8
dcase 1 --usb-serial off
dcase 1 --usb-dfu 2886:0045
dcase 1 --usb-dfu=off
dcase 1 --usb-dfu off --usb-serial off
dcase 0
dcase 0 --update
dcase 0 --plugins-only
dcase 0 --update --usb-serial 10c4:ea60:ABC
dcase 0 --usb-dfu 2886:0045 --plugins-only
dcase 0 --usb-serial off --update --plugins-only
# BO-9 combined rule: --base-only is an "other" option – with device options it is a --base-only run
dcase 0 --base-only
dcase 0 --base-only --usb-serial 10c4:ea60:ABC
dcase 0 --usb-dfu off --base-only
dcase 0 --update --base-only --usb-dfu 2886:0045
# B2 revised (G6): a device-only run with ALL device arguments 'off' is revoke-only
rcase() {  # rcase WANT ARG…
  local want=$1; shift
  opts "$@" >"$TMP/o" 2>&1
  check "16 options (B2 revised): '$*' -> revoke_only=$want" "$TMP/o" grep -qx "revoke_only=$want" "$TMP/o"
}
rcase 1 --usb-dfu off
rcase 1 --usb-dfu=off
rcase 1 --usb-serial off
rcase 1 --usb-dfu off --usb-serial off
rcase 1 --usb-serial=off --usb-dfu off
rcase 0 --usb-dfu 2886:0045
rcase 0 --usb-dfu off --usb-serial 10c4:ea60:ABC
rcase 0 --usb-serial 10c4:ea60:ABC --usb-dfu off
rcase 0 --usb-dfu 2886:0045 --usb-serial off
rcase 0 --usb-dfu off --base-only
rcase 0 --usb-serial off --update
rcase 0
opts --base-only --usb-serial 10c4:ea60:ABC --plugins-only >"$TMP/o" 2>&1
check "16 options (BO-9): --base-only --plugins-only with a device option still aborts (exclude each other)" "$TMP/o" eval \
  "has '$TMP/o' '--plugins-only and --base-only exclude each other (nothing changed)' && ! grep -q '^devices_only=' '$TMP/o'"
# allowlist: a new option (test-only rewrite: a dummy '--foo' branch in the parser) is not a device option
sed 's/^    --update)    build_flags=(--no-cache) ;;$/    --foo) ;;\n&/' "$TMP/opts.sh" >"$TMP/opts-foo.sh"
grep -qx '    --foo) ;;' "$TMP/opts-foo.sh" || { echo "FAIL extract: --foo rewrite did not apply"; exit 1; }
cp "$TMP/opts.sh" "$TMP/opts.orig"; cp "$TMP/opts-foo.sh" "$TMP/opts.sh"
dcase 0 --foo
dcase 0 --usb-serial 10c4:ea60:ABC --foo
dcase 0 --foo --usb-dfu off
dcase 1 --usb-dfu off
cp "$TMP/opts.orig" "$TMP/opts.sh"
opts --foo >"$TMP/o" 2>&1
check "16 options: an unknown option still aborts (unchanged parser)" "$TMP/o" eval "has '$TMP/o' \"Unknown option '--foo'\""

# ---- 2. devices_only_ok: user, runtime dir, podman answering, both images, base pins label
# dook CASE… – run devices_only_ok with stubs, settings as VAR=VALUE words:
#   UEX=0|1 (user exists), RT=0|1 (runtime dir exists), INFO=0|1 (podman info works),
#   MISS=<image that does not exist>, BPINS=<label the base image reports>, BBI=<its base-inputs
#   label; default: the hash of this setup's base context, BBI_GOOD>; the stub as_claude logs argv.
#   TMPDIR is $TMP/dtmp (emptied first): devices_only_ok's temp base context must be gone afterwards.
PINS='docker.io/library/debian@sha256:x 2.1.332 https://claude.ai/install.sh abc'
mkdir -p "$TMP/bctx-ref"
BBI_GOOD=$( source "$TMP/dook.sh"; write_base_ctx "$TMP/bctx-ref"; base_inputs_hash "$TMP/bctx-ref" ) || BBI_GOOD=""
dook() {
  local UEX=1 RT=1 INFO=1 MISS=none BPINS=$PINS BBI=$BBI_GOOD REVOKE=0 kv
  for kv in "$@"; do local "${kv%%=*}=${kv#*=}"; done
  : >"$TMP/dook.log"
  mkdir -p "$TMP/rt"; rm -rf "$TMP/rt/1000"; if (( RT )); then mkdir "$TMP/rt/1000"; fi
  rm -rf "$TMP/dtmp"; mkdir "$TMP/dtmp"
  # shellcheck disable=SC1090
  ( set -euo pipefail; export TMPDIR=$TMP/dtmp; source "$TMP/abort.sh"; source "$TMP/dook.sh"
    U=claude IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy pins_str=$PINS revoke_only=$REVOKE CONF=$TMP/dconf
    id() { (( UEX )); }
    udevadm() { :; }; root_policy() { return 0; }   # revoke_checks (BO-13): present, $CONF a root folder
    claude_runtime_dir() { echo "$TMP/rt/1000"; }
    as_claude() {
      echo "as_claude $*" >>"$TMP/dook.log"
      case $* in
        "podman info "*) (( INFO )) ;;
        "podman image exists $MISS") return 1 ;;
        "podman image exists "*) return 0 ;;
        *'claude-box.pins'*" localhost/claude-box") printf '%s\n' "$BPINS" ;;
        *'claude-box.base-inputs'*" localhost/claude-box") printf '%s\n' "$BBI" ;;
        *'{{.Created}}'*" localhost/claude-box") (( ${NOCREATED:-0} )) && return 125; printf '2026-12-20 10:11:12.5 +0000 UTC\e[2J%s\n' "$(printf 'x%.0s' {1..60})" ;;
        *) return 9 ;;
      esac
    }
    devices_only_ok; echo "OK"; echo "created=${base_created-}" ) >"$TMP/d" 2>&1
  rc=$?
}
dook
check "16 check: all present, pins and base-inputs equal -> passes; asks info, both images, the base pins and base-inputs labels" "$TMP/d" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d' OK && [[ \$(cut -d' ' -f2-4 '$TMP/dook.log') == \$'podman info --format\npodman image exists\npodman image exists\npodman image inspect\npodman image inspect\npodman image inspect' ]] \
   && [[ \$(sed -n 5p '$TMP/dook.log') == *'claude-box.base-inputs'* ]] && [[ -z \$(ls -A '$TMP/dtmp') ]] \
   && grep -qx 'as_claude podman image exists localhost/claude-box' '$TMP/dook.log' && grep -qx 'as_claude podman image exists localhost/claude-box-proxy' '$TMP/dook.log'"
check "16 check: the base image's build time is read for the 'devices only' line (printable only, at most 40 characters)" "$TMP/d" eval \
  "grep -qx 'created=2026-12-20 10:11:12.5 +0000 UTC\\[2Jxxxxxx' '$TMP/d' && tail -1 '$TMP/dook.log' | grep -qF \"{{.Created}}\""
NOCREATED=1 dook
check "16 check: build time unreadable -> still passes, empty (the line then says 'unknown')" "$TMP/d" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d' OK && grep -qx 'created=' '$TMP/d'"
dook MISS=localhost/claude-box
check "16 check: base image missing -> abort with the hint to run plain setup first" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && hasnt '$TMP/d' OK && has '$TMP/d' 'localhost/claude-box does not exist (first install?)' && has '$TMP/d' 'run first: sudo claude-box-setup   (without options'"
dook MISS=localhost/claude-box-proxy
check "16 check: proxy image missing -> abort with the hint" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && hasnt '$TMP/d' OK && has '$TMP/d' 'localhost/claude-box-proxy does not exist' && has '$TMP/d' 'run first: sudo claude-box-setup'"
dook UEX=0
check "16 check: user claude missing -> abort before podman is asked" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' \"user 'claude' does not exist yet (first install)\" && [[ ! -s '$TMP/dook.log' ]]"
dook RT=0
check "16 check: runtime dir missing -> its own abort (linger hint), podman not asked, no 'image missing' text" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' 'its runtime dir $TMP/rt/1000 does not exist' && has '$TMP/d' 'loginctl show-user claude -p Linger' \
   && hasnt '$TMP/d' 'does not exist (first install?)' && [[ ! -s '$TMP/dook.log' ]]"
dook INFO=0
check "16 check: podman not answering -> its own abort, images not checked, not reported as missing" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' \"'podman info' as claude fails\" && has '$TMP/d' 'this is not the same as a missing image' \
   && hasnt '$TMP/d' 'does not exist (first install?)' && ! grep -q 'image exists' '$TMP/dook.log'"
dook "BPINS=docker.io/library/debian@sha256:old 2.1.300 https://claude.ai/install.sh abc"
check "16 check: base image built with other pins -> abort before step 1, hint plain setup" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && hasnt '$TMP/d' OK && has '$TMP/d' 'was built with other pins than this script' \
   && has '$TMP/d' 'run plain: sudo claude-box-setup   (rebuilds the images with these pins)' && has '$TMP/d' \"pins:  \$PINS\""
dook BPINS=
check "16 check: base image without pins label -> abort" "$TMP/d" eval "[[ \$rc == 1 ]] && has '$TMP/d' 'other pins'"
# BO-11 (BO-10 F.2): the base-inputs label against the hash of this script's base context
dook BBI="$(printf '6%.0s' {1..64})"
check "16 check (BO-11): base image built from other base input files (other base-inputs hash) -> abort before step 1, hint plain setup, temp context removed" "$TMP/d" eval \
  "[[ \$rc == 1 && \$BBI_GOOD =~ ^[0-9a-f]{64}\$ ]] && hasnt '$TMP/d' OK && has '$TMP/d' 'was built from other input files than this script' \
   && has '$TMP/d' 'run plain: sudo claude-box-setup   (rebuilds the images from these files)' && has '$TMP/d' \"script: \$BBI_GOOD\" \
   && has '$TMP/d' \"image:  '\$(printf '6%.0s' {1..64})'\" && [[ -z \$(ls -A '$TMP/dtmp') ]]"
dook BBI=
check "16 check (BO-11): base image without base-inputs label (older setup) -> abort" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' 'other input files' && [[ -z \$(ls -A '$TMP/dtmp') ]]"
dook BBI="$BBI_GOOD"
check "16 check (BO-11) control: base-inputs label equal to the script's hash -> passes" "$TMP/d" eval "[[ \$rc == 0 ]] && has '$TMP/d' OK"
dook "BPINS=other" BBI="$(printf '6%.0s' {1..64})"
check "16 check (BO-11): pins AND base-inputs differ -> the pins abort comes first (as --plugins-only)" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' 'other pins' && hasnt '$TMP/d' 'other input files'"
# BO-12 item 8 (G6 triage ALERT note, BO-11 NOT-shown): write_base_ctx fails (/tmp full) -> set -e ends
# the run, the EXIT trap's hooks remove the temp base context
rm -rf "$TMP/dtmp"; mkdir "$TMP/dtmp"
( set -euo pipefail; export TMPDIR=$TMP/dtmp; source "$TMP/abort.sh"; source "$TMP/dook.sh"
  exit_hooks=(); trap 'for h in "${exit_hooks[@]}"; do "$h" || true; done' EXIT
  U=claude IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy pins_str=$PINS revoke_only=0
  id() { :; }; claude_runtime_dir() { echo "$TMP"; }
  as_claude() { case $* in *claude-box.pins*) echo "$PINS" ;; esac; return 0; }
  write_base_ctx() { : >"$1/Containerfile"; return 1; }
  devices_only_ok; echo OK ) >"$TMP/d-wf" 2>&1; rc=$?
check "16 check (BO-12 item 8): write_base_ctx fails -> the run ends (set -e) and the temp base context is removed by the EXIT hook" "$TMP/d-wf" eval \
  "(( rc != 0 )) && hasnt '$TMP/d-wf' OK && [[ -z \$(ls -A '$TMP/dtmp') ]]"
# B2 revised (G6 F-sonnet F.1, S.1, S-sonnet.1, D-opus.1): all device arguments 'off' -> no image check
dook REVOKE=1 BPINS= BBI= RT=1
check "16 check (B2 revised): all 'off' with a main-era base (no pins, no base-inputs label) -> passes, podman not asked" "$TMP/d" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d' OK && [[ ! -s '$TMP/dook.log' ]] && [[ -z \$(ls -A '$TMP/dtmp') ]]"
dook REVOKE=1 INFO=0 MISS=localhost/claude-box RT=0
check "16 check (B2 revised): all 'off' with podman broken (info fails, image missing, no runtime dir) -> passes" "$TMP/d" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d' OK && [[ ! -s '$TMP/dook.log' ]]"
dook REVOKE=1 UEX=0
check "16 check (BO-13, G6 S-opus.1): all 'off' does not need user claude -> passes, podman not asked" "$TMP/d" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d' OK && hasnt '$TMP/d' \"user 'claude' does not exist yet\" && [[ ! -s '$TMP/dook.log' ]]"
dook REVOKE=0 BBI=
check "16 check (B2 revised): an add (VID:PID) with a stale base still aborts, and names the --base-only route and that 'off' needs no current image" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' 'other input files' && has '$TMP/d' 'sudo claude-box-setup --base-only <the same --usb-… options>' && has '$TMP/d' \"all device options 'off' – needs no current image\""
dook REVOKE=0 BPINS=old
check "16 check (B2 revised): the pins abort names the --base-only route too" "$TMP/d" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d' 'other pins' && has '$TMP/d' 'sudo claude-box-setup --base-only <the same --usb-… options>'"
# the run of steps 1–6 (top-level slice from the STEP 1 header to session_lock_held, before 6b): in a
# revoke-only run no command runs at all. PATH is an empty folder and command_not_found_handle logs
# every external command; as_claude/abort log too. Control: revoke_only=0 runs commands.
slice "$SETUP" '# STEP 1 – dedicated user "claude"' '# session_lock_held FILE – true only if a lock file of claude-box-start (FILE: a regular file, no' >"$TMP/s1_6.sh"
grep -qF '# STEP 6 – prepare the network filter' "$TMP/s1_6.sh" || { echo "FAIL extract: steps 1–6 slice"; exit 1; }
s1_6() {  # s1_6 REVOKE
  rm -rf "$TMP/s16"; mkdir -p "$TMP/s16/bin"; : >"$TMP/s16.log"
  ( set -euo pipefail; source "$TMP/abort.sh"
    command_not_found_handle() { echo "cmd $1" >>"$TMP/s16.log"; return 127; }
    as_claude() { echo "as_claude $*" >>"$TMP/s16.log"; return 1; }
    abort() { echo "abort $1" >>"$TMP/s16.log"; exit 1; }
    U=claude CONF=$TMP/s16/conf PROJECT_PLUGINS=$TMP/s16/pp PROJECT_IMAGES=$TMP/s16/pi PROJECT_MANIFESTS=$TMP/s16/pm
    revoke_only=$1 tmp="" PATH=$TMP/s16/bin
    source "$TMP/s1_6.sh"; echo "END" ) >"$TMP/s16.out" 2>&1
  rc=$?
}
s1_6 1
check "16 revoke-only (B2 revised): steps 1–6 run no command at all (no useradd, linger, sudoers, podman, \$CONF/net)" "$TMP/s16.log" eval \
  "[[ \$rc == 0 && ! -s '$TMP/s16.log' && ! -e '$TMP/s16/conf' ]] && has '$TMP/s16.out' END"
s1_6 0
check "16 revoke-only control: with revoke_only=0 the same slice runs commands (harness self-check)" "$TMP/s16.log" eval \
  "[[ -s '$TMP/s16.log' ]] && grep -q '^cmd id' '$TMP/s16.log'"
# the base build writes its context with the same function, and nothing else writes one: run setup's
# own top-level lines (mktemp … base_inputs=) and compare with devices_only_ok's hash
slice "$SETUP" '# Claude image: a Debian with Claude Code, git and dfu-util in it' 'if (( ! plugins_only )); then   # (not indented: unchanged base build)' >"$TMP/bbuild.sh"
bb=$( set -euo pipefail; export TMPDIR=$TMP/dtmp; source "$TMP/abort.sh"; source "$TMP/dook.sh"; source "$TMP/bbuild.sh"
      ( cd "$ctx" && find . -printf '%P %m\n' | LC_ALL=C sort | tr '\n' ' ' ); echo "| $base_inputs"; rm -rf -- "$ctx" ) 2>&1 || bb="failed: $bb"
check "16 check (BO-11): the base build's context comes from write_base_ctx – same files, modes and base-inputs hash as devices_only_ok's" - eval \
  "[[ \$(wc -l <'$TMP/bbuild.sh') == 6 && \$(sed -n 2p '$TMP/bbuild.sh') == 'ctx=\$(mktemp -d); chmod 755 \"\$ctx\"' && \$(sed -n 3p '$TMP/bbuild.sh') == 'write_base_ctx \"\$ctx\"   '* \
     && \$bb == ' 755 Containerfile 644 box-entry 755 managed-settings.json 644 | '\"\$BBI_GOOD\" ]] \
   && [[ \$(grep -cxF \"cat > \\\"\\\$ctx/managed-settings.json\\\" <<'EOF'\" '$SETUP') == 1 && \$(grep -c '^write_base_ctx ' '$SETUP') == 1 ]] \
   && [[ \$(grep -cxF '  write_base_ctx \"\$bctx\"' '$SETUP') == 1 ]]"
# BO-11 regression pin: the base context is byte-for-byte the one bf4b454 wrote inline (its
# base_inputs_hash, measured on both, SUITES-BO-11). A deliberate change of the Containerfile,
# managed-settings.json or box-entry changes it: then update this value in the same commit.
check "16 check (BO-11): the base context is unchanged by the move into write_base_ctx (base-inputs hash of bf4b454's context)" - eval \
  "[[ \$BBI_GOOD == c62868daaa4685f3128bd8e1037d0642360bac9f7f30022292b4a7e11d16cb71 ]]"
# the label read and the pins string are step 7's (same reader image_pins; pins_str set once, before both)
check "16 check: the pins-label read is the same as step 7's (--plugins-only): image_pins, the one reader (BO-9)" - eval \
  "grep -qxF '  bpins=\$(image_pins \"\$IMAGE\") || bpins=\"\"' '$TMP/dook.sh' \
   && [[ \$(grep -cF '{{index .Labels \"claude-box.pins\"}}' '$SETUP') == 1 ]] && ! grep -qF 'podman image inspect' <(extract '$SETUP' devices_only_ok | grep -F pins)"
check "16 check: pins_str is set once, before the device-only check and step 7" - eval \
  "[[ \$(grep -c '^ *pins_str=' '$SETUP') == 1 ]] && (( \$(grep -n '^pins_str=' '$SETUP' | cut -d: -f1) < \$(line '$SETUP' 'if (( devices_only )); then devices_only_ok; fi') ))"
check "16 check: claude_runtime_dir is /run/user/<uid of claude>, as as_claude's" - eval \
  "grep -qxF 'claude_runtime_dir() { echo \"/run/user/\$(id -u \"\$U\")\"; }' '$SETUP' && grep -qF 'XDG_RUNTIME_DIR=\"/run/user/\$uid\"' '$SETUP'"

# ---- 3. the tail of setup (image builds, step 7) with stubs
# tailrun DEVICES_ONLY PLUGINS_ONLY [BASE_ONLY] – stubs: as_claude/inspect_id/in_image log, podman_build logs and
# exits 99 (the proxy build), stale_build_containers logs and exits 97 (the first call of step 7)
tailrun() {
  rm -rf "$TMP/conf" "$TMP/tail.log"; mkdir -p "$TMP/conf"
  printf 'proj: %s\n' "$(printf 'a%.0s' {1..64})" >"$TMP/conf/project-images"
  cp "$TMP/conf/project-images" "$TMP/pi.before"
  {
    echo 'set -euo pipefail'
    cat "$TMP/abort.sh"
    cat <<EOF
LOG='$TMP/tail.log'
as_claude() { echo "as_claude \$*" >>"\$LOG"; return 0; }
podman_build() { echo "podman_build \$1" >>"\$LOG"; echo "\${building_tags[*]-}" >"\$LOG.bt"; exit 99; }
space_check() { echo "space_check \$*" >"\$LOG.sc"; }
inspect_id() { echo "inspect_id \$*" >>"\$LOG"; echo x; }
in_image() { echo "in_image \$*" >>"\$LOG"; }
base_ok() { return 0; }
root_policy() { return 0; }
stale_build_containers() { echo "stale_build_containers" >>"\$LOG"; exit 97; }
base_inputs_hash() { echo "base_inputs_hash" >>"\$LOG"; echo h; }
$(cat "$TMP/wbc.sh")
U=claude IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy ALPINE_REF=a DEBIAN_REF=d
NET_SUBNET=10.89.99.0/24 PROXY_IP=10.89.99.2 CONF='$TMP/conf' PROJECT_IMAGES='$TMP/conf/project-images'
PROJECT_PLUGINS='$TMP/conf/project-plugins' PROJECT_MANIFESTS='$TMP/conf/project-manifests'
build_flags=() PROJECTS=() tmp="" ctx="" snap="" pwork="" devices_only=$1 plugins_only=$2 base_only=${3:-0} revoke_only=${4:-0} MAPPING_PRESENT=1 base_created='2026-12-20 10:11:12 +0000 UTC'
declare -A proj_image=() PROJ_PLUGINS=() ; building_tags=() SPACE_MIN=2000000000
EOF
    cat "$TMP/tail.sh"
  } >"$TMP/tailrun.sh"
  TMPDIR=$TMP bash "$TMP/tailrun.sh"
}
tailrun 1 0 >"$TMP/t1" 2>&1; rc=$?
check "16 device-only: stops after 6c with rc 0 and the 'devices only' line, then 'Start with'" "$TMP/t1" eval \
  "[[ \$rc == 0 && \$(cat '$TMP/t1') == \$'  devices only – proxy, base and plugin images unchanged (base image built 2026-12-20 10:11:12 +0000 UTC; rebuild: sudo claude-box-setup)\nStart with: claude-box-start' ]]"
check "16 device-only: no podman call at all (no build, no run, no inspect, no step-7 cleanup)" "$TMP/t1" eval "[[ ! -e '$TMP/tail.log' ]]"
check "16 device-only: project-images untouched" - cmp -s "$TMP/pi.before" "$TMP/conf/project-images"
tailrun 1 0 0 1 >"$TMP/t1r" 2>&1; rc=$?
check "16 revoke-only (B2 revised): stops after 6c with rc 0 and its own line (images not checked), no podman call" "$TMP/t1r" eval \
  "[[ \$rc == 0 && \$(wc -l <'$TMP/t1r') == 2 && \$(tail -1 '$TMP/t1r') == 'Start with: claude-box-start' && ! -e '$TMP/tail.log' ]] && has '$TMP/t1r' \"  devices only, all 'off' – steps 1–6 skipped, images not checked or changed\" && cmp -s '$TMP/pi.before' '$TMP/conf/project-images'"
tailrun 0 0 >"$TMP/t2" 2>&1; rc=$?
check "16 full run (no device-only): goes on to the proxy image build as before" "$TMP/t2" eval \
  "[[ \$rc == 99 ]] && [[ \$(head -1 '$TMP/tail.log') == 'podman_build localhost/claude-box-proxy:new' ]] && hasnt '$TMP/t2' 'devices only'"
tailrun 0 1 >"$TMP/t3" 2>&1; rc=$?
check "16 --plugins-only: no proxy/base build, goes on to step 7 as before" "$TMP/t3" eval \
  "[[ \$rc == 97 ]] && has '$TMP/t3' '--plugins-only: proxy and base image not built' && ! grep -q podman_build '$TMP/tail.log' \
   && grep -qx stale_build_containers '$TMP/tail.log' && hasnt '$TMP/t3' 'devices only'"

tailrun 0 0 1 >"$TMP/t4" 2>&1; rc=$?
cp "$TMP/tail.log.bt" "$TMP/t4.bt" 2>/dev/null || : >"$TMP/t4.bt"; cp "$TMP/tail.log.sc" "$TMP/t4.sc" 2>/dev/null || : >"$TMP/t4.sc"
check "16 tail with base_only=1, devices_only=0 (a --base-only run, BO-9): goes on to the proxy image build, no 'devices only' line (option combination: dcase above; step 7 not reached here)" "$TMP/t4" eval \
  "[[ \$rc == 99 ]] && [[ \$(head -1 '$TMP/tail.log') == 'podman_build localhost/claude-box-proxy:new' ]] && hasnt '$TMP/t4' 'devices only'"

# BO-12 item 7 (G6 S-opus.5, S-sonnet.3): before the proxy build, the free-space floor; during the
# proxy/base builds the :new names are in building_tags (on_exit untags them on an abort)
check "base builds (BO-12 item 7): the free-space floor runs before the proxy build (SPACE_MIN, step 7's floor)" "$TMP/t4.sc" eval \
  "[[ \$(cat '$TMP/t4.sc') == 'space_check the proxy and base image builds 2000000000' ]]"
check "base builds (BO-12 item 7): during the proxy build both :new names are in building_tags (on_exit untags them on an abort)" "$TMP/t4.bt" eval \
  "[[ \$(cat '$TMP/t4.bt') == 'localhost/claude-box-proxy:new localhost/claude-box:new' ]]"
check "base builds wiring (BO-12 item 7): building_tags is emptied right after the go-live's untags" - eval \
  "grep -A1 -xF 'as_claude podman untag \"\$IMAGE:new\" \"\$IMAGE:new\"' '$SETUP' | tail -1 | grep -q '^building_tags=()'"
{ extract "$SETUP" store_avail; extract "$SETUP" space_check; } >"$TMP/spc.sh"
spc() {  # spc OUT AVAIL – df stub answers AVAIL ('x': unreadable)
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/spc.sh"; U=claude
    getent() { echo "claude:x:999:999::$TMP/spchome:/usr/sbin/nologin"; }
    df() { printf 'Avail\n%s\n' "$AVAIL"; }
    AVAIL=$2; space_check "the proxy and base image builds" 2000000000; echo "rc=0" ) >"$1" 2>&1
  rc=$?
}
mkdir -p "$TMP/spchome"
spc "$TMP/sp1" 1500000000
check "base builds (BO-12 item 7): 1.5 GB free -> abort before the builds with a setup-authored hint" "$TMP/sp1" eval \
  "(( rc == 1 )) && has '$TMP/sp1' 'only 1 GB free in $TMP/spchome, need at least 2 GB before the proxy and base image builds – nothing built' && has '$TMP/sp1' 'never'"
spc "$TMP/sp2" 2500000000
check "base builds (BO-12 item 7) control: 2.5 GB free -> passes" "$TMP/sp2" eval "(( rc == 0 ))"
spc "$TMP/sp3" x
check "base builds (BO-12 item 7): free space unreadable -> abort" "$TMP/sp3" eval "(( rc == 1 )) && has '$TMP/sp3' 'cannot read the free space in'"
# step 6's 'podman info': a failure aborts with setup's own hint (G6 S-opus.5), not a bare set -e exit
awk '/^backend=\$\(as_claude podman info/ { on = 1 } on { print } on && /apt install netavark/ { exit }' "$SETUP" >"$TMP/s6info.sh"
grep -qF 'netavark' "$TMP/s6info.sh" || { echo "FAIL extract: step 6 podman info block"; exit 1; }
( set -euo pipefail; source "$TMP/abort.sh"; U=claude uid=999
  as_claude() { echo "Error: podman stub failure" >&2; return 125; }
  source "$TMP/s6info.sh"; echo "rc=0" ) >"$TMP/s6i" 2>&1; rc=$?
check "step 6 (BO-12 item 7): 'podman info' fails -> '6 ✗ ABORT' with the check command, podman's message kept" "$TMP/s6i" eval \
  "(( rc == 1 )) && has '$TMP/s6i' \"6 ✗ ABORT: 'podman info' as claude fails\" && has '$TMP/s6i' 'check: sudo -u claude XDG_RUNTIME_DIR=/run/user/999 podman info' && has '$TMP/s6i' 'podman stub failure'"
( set -euo pipefail; source "$TMP/abort.sh"; U=claude uid=999
  as_claude() { echo netavark; }
  source "$TMP/s6info.sh"; echo "rc=0" ) >"$TMP/s6i2" 2>&1; rc=$?
check "step 6 (BO-12 item 7) control: 'podman info' answers netavark -> goes on" "$TMP/s6i2" eval "(( rc == 0 )) && has '$TMP/s6i2' rc=0"

# ---- 4. wiring (grep level): where the pieces sit in setup
l_6c=$(line "$SETUP" '  echo "6c ✓ serial: no enablement (enable with: sudo claude-box-setup --usb-serial VID:PID:SERIAL (find the values with: claude-box-start --list-serial))"')
l_stop=$(line "$SETUP" 'if (( devices_only )); then')
l_build=$(line "$SETUP" '# Build images (part of setup, but already runs as "claude", not as root)')
l_proxy=$(grep -nF 'podman_build "$PROXY_IMAGE:new"' "$SETUP" | head -1 | cut -d: -f1)
l_check=$(line "$SETUP" 'if (( devices_only )); then devices_only_ok; fi')
l_4e=$(line "$SETUP" 'check_4e')
l_step1=$(line "$SETUP" '# STEP 1 – dedicated user "claude"')
l_snap=$(line "$SETUP" '  plugins_snapshot "$snap"')
l_snapif=$(line "$SETUP" 'if (( base_only || devices_only )); then')
l_snapelse=$((l_snapif + 2)); [[ -n $l_snapif ]] && s_else=$(sed -n "${l_snapelse}p" "$SETUP") || s_else=""
echo "     | lines: 6c-end=$l_6c stop=$l_stop build=$l_build proxy=$l_proxy check=$l_check 4e=$l_4e snapif=$l_snapif snap=$l_snap step1=$l_step1"
check "16 wiring: the device-only stop sits after step 6c's last message and before the image builds" - \
  eval "[[ -n $l_6c && -n $l_stop && -n $l_build && -n $l_proxy ]] && (( l_6c < l_stop && l_stop < l_build && l_build < l_proxy ))"
check "16 wiring: the installed-box check runs after the up-front checks and before step 1" - \
  eval "[[ -n $l_check && -n $l_4e && -n $l_step1 ]] && (( l_4e < l_check && l_check < l_step1 ))"
check "16 wiring: the plugin snapshot is skipped in a device-only run (BO-9: the --base-only/device-only branch, snapshot in its else)" - \
  eval "[[ -n $l_snap && -n $l_snapif && \$s_else == else ]] && (( l_check < l_snapif && l_snapif + 3 == l_snap && l_snap < l_step1 ))"
check "16 wiring: devices_only is set only in the option block" - \
  eval "[[ \$(grep -c 'devices_only=' '$SETUP') == 2 ]]"

# ---- 4b. step 6b (top-level slice from 'UDEV_RULE=' to the 6c header) with stubs: udevadm logs,
# install copies, session_lock_held answers $HELD; the rule path points into $TMP (TEST ONLY rewrite)
slice "$SETUP" 'UDEV_RULE=/etc/udev/rules.d/71-claude-box-dfu.rules' "# STEP 6c – enable the USB serial port(s) for 'claude-box-start --serial' (udev rule)" \
  | sed "s#^UDEV_RULE=/etc/udev/rules.d/71-claude-box-dfu.rules#UDEV_RULE=\$CONF/71-claude-box-dfu.rules#" >"$TMP/s6b.sh"
grep -qF 'UDEV_RULE=$CONF/71-claude-box-dfu.rules' "$TMP/s6b.sh" && grep -qF '6b ✓ USB' "$TMP/s6b.sh" || { echo "FAIL extract: step 6b slice"; exit 1; }
extract "$SETUP" entries >"$TMP/entries.sh"
s6b() {  # s6b OUT USB_ARG [OLD] – OLD: a stored VID:PID (conf file and rule present)
  local out=$1 ua=$2 old=${3-}
  rm -rf "$TMP/c6b"; mkdir -p "$TMP/c6b"; : >"$TMP/udev.log"
  if [[ -n $old ]]; then printf '# x\n%s\n' "$old" >"$TMP/c6b/usb-dfu"; : >"$TMP/c6b/71-claude-box-dfu.rules"; fi
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/entries.sh"
    CONF=$TMP/c6b U=claude SUDO_USER=$(id -un) usb_arg=$ua tmp="" revoke_only=${REVOKE:-0}
    udevadm() { echo "udevadm $*" >>"$TMP/udev.log"; }
    install() { cp -- "${@: -2:1}" "${@: -1}"; }
    session_lock_held() { echo "probe $1" >>"$TMP/udev.log"; [[ ${HELD:-0} == 1 ]]; }
    TMPDIR=$TMP/c6b; source "$TMP/s6b.sh"; rc=$?; rm -f -- "$tmp"; exit $rc ) >"$out" 2>&1   # setup's EXIT trap removes $tmp
  rc=$?
}
s6b "$TMP/b1" off
check "6b: 'off' with nothing stored (e.g. an interrupted earlier 'off') -> says re-plug the device, no udev call (D-opus.5)" "$TMP/b1" eval \
  "[[ \$rc == 0 ]] && has '$TMP/b1' 're-plug the device to drop access' && ! grep -q '^udevadm' '$TMP/udev.log'"
s6b "$TMP/b2" ""
check "6b: no option, nothing stored -> the usual 'enable with' line, no re-plug text" "$TMP/b2" eval \
  "[[ \$rc == 0 ]] && has '$TMP/b2' '6b ✓ USB: no enablement (enable with: sudo claude-box-setup --usb-dfu VID:PID)' && hasnt '$TMP/b2' 're-plug'"
s6b "$TMP/b3" off 2886:0045
check "6b: 'off' with a stored VID:PID -> files removed, its node triggered, no re-plug text" "$TMP/b3" eval \
  "[[ \$rc == 0 && ! -e '$TMP/c6b/usb-dfu' && ! -e '$TMP/c6b/71-claude-box-dfu.rules' ]] && has '$TMP/b3' 'rule and $TMP/c6b/usb-dfu removed' \
   && grep -qx 'udevadm trigger --subsystem-match=usb --attr-match=idVendor=2886 --attr-match=idProduct=0045' '$TMP/udev.log' && hasnt '$TMP/b3' 're-plug'"
HELD=1 s6b "$TMP/b4" 2886:0046 2886:0045
check "6b: a --usb session holds start's lock -> warning before the udev trigger, run goes on (D-opus.3, Bishop.4)" "$TMP/b4" eval \
  "[[ \$rc == 0 ]] && has '$TMP/b4' '! Warning: a --usb session is running' && has '$TMP/b4' 'only 2886:0046 enabled' \
   && [[ \$(head -1 '$TMP/udev.log') == 'probe /run/user/'\$(id -u)'/claude-box.usb.lock' ]] && grep -q '^udevadm trigger' '$TMP/udev.log'"
HELD=0 s6b "$TMP/b5" 2886:0046 2886:0045
check "6b: no --usb session -> no warning" "$TMP/b5" eval "[[ \$rc == 0 ]] && hasnt '$TMP/b5' 'session is running' && grep -q '^probe ' '$TMP/udev.log'"
check "6b: the mock's temp files stay below \$TMP (none left in the 6b conf folder)" - eval "[[ -z \$(find '$TMP/c6b' -name 'tmp.*') ]]"

# ---- 4b2. BO-13 item 1 (G6 S-opus.1, S-opus.5, D-opus.3, S-sonnet.6): a revoke-only run END TO END,
# from the option parser to the device-only stop (one top-level slice: 'build_flags=()' up to the
# "Build images" header), with podman, newuidmap, visudo and loginctl missing (asserted below), the
# PINS unset, can_access_as answering "claude CAN read the reviewed folder" (rc 0) and a broken file
# of the OTHER device class. TEST ONLY rewrites: the lock file, the two udev rule paths -> $TMP.
# The checks before this slice (root, step 0, log_start) are not run here.
slice "$SETUP" 'build_flags=()' '# Build images (part of setup, but already runs as "claude", not as root)' \
  | sed -e 's#^exec 9> /run/claude-box-setup.lock$#exec 9> "$E2E/setup.lock"#' \
        -e 's#^UDEV_RULE=/etc/udev/rules.d/71-claude-box-dfu.rules$#UDEV_RULE=$RULES/71-claude-box-dfu.rules#' \
        -e 's#^SERIAL_RULE=/etc/udev/rules.d/72-claude-box-serial.rules$#SERIAL_RULE=$RULES/72-claude-box-serial.rules#' >"$TMP/e2e.sh"
{ grep -qxF 'exec 9> "$E2E/setup.lock"' "$TMP/e2e.sh" && grep -qxF 'UDEV_RULE=$RULES/71-claude-box-dfu.rules' "$TMP/e2e.sh" \
  && grep -qxF 'SERIAL_RULE=$RULES/72-claude-box-serial.rules' "$TMP/e2e.sh" && ! grep -qE '^(exec 9> /run/|UDEV_RULE=/etc/|SERIAL_RULE=/etc/)' "$TMP/e2e.sh" \
  && grep -qF "  devices only, all 'off' – steps 1–6 skipped" "$TMP/e2e.sh"; } || { echo "FAIL extract: revoke end-to-end slice"; exit 1; }
{ for f in entries root_policy pins_ok check_4c check_4d check_4e; do extract "$SETUP" "$f"; done; } >"$TMP/e2efn.sh"
for f in entries root_policy pins_ok check_4c check_4d check_4e; do
  grep -qF "$f() {" "$TMP/e2efn.sh" || { echo "FAIL extract: setup:$f"; exit 1; }
done
# BO-14 item 1: the slice runs with a PATH of its own, so "missing" means missing in THAT PATH on any
# host (the user's Ubuntu host has podman, newuidmap, visudo, loginctl and udevadm installed). The PATH
# is $E2E/bin (the control's stubs, PODSTUB=1) then $E2E_TOOLS: symlinks to the real tools the slice
# runs, each resolved to an absolute path here once. Nothing else of the host's PATH is reachable.
# ASSUMPTION: this list is every external command the slice and its functions run for these cases;
# a tool not in it shows up as 'command not found' in the case's output and fails its check (the
# "no 'command not found'" check below names it).
E2E_TOOLS=$TMP/e2e-tools; mkdir -p "$E2E_TOOLS"
# (measured BO-14: logging wrappers for every /usr/bin, /usr/sbin tool, the 11 cases below, in the box:
# awk … tr ran; getent find sha256sum df are only looked up, by setup's dependency list (PODSTUB=1 case))
E2E_NEEDS=(awk cat flock grep head id mktemp rm sort stat tr getent find sha256sum df)
E2E_ABSENT=(podman newuidmap newgidmap visudo loginctl udevadm sudo ip)   # must NOT be in that PATH
for c in "${E2E_NEEDS[@]}"; do
  p=$(type -P "$c") && [[ $p == /* ]] || { echo "FAIL extract: tool '$c' for the revoke end-to-end PATH not found"; exit 1; }
  ln -s "$p" "$E2E_TOOLS/$c"
done
for c in "${E2E_ABSENT[@]}"; do
  [[ ! -e $E2E_TOOLS/$c ]] || { echo "FAIL extract: '$c' must not be in the revoke end-to-end PATH"; exit 1; }
done
VALID_PIN=2886:0045 VALID_SER=10c4:ea60:ABC
# e2e OUT [ARG…] – env: DFU=valid|broken|none SER=valid|broken|none UDEV=1|0 CONFOK=1|0 (0: the real
# root_policy on $CONF, a folder of the test user -> not root-owned) NOCONF=1 ($CONF absent)
e2e() {
  local out=$1; shift
  E2E=$TMP/e2e; rm -rf "$E2E"; mkdir -p "$E2E/conf" "$E2E/rules" "$E2E/tmp" "$E2E/reviewed"
  case ${DFU:-valid} in
    valid)  printf '# x\n%s\n' "$VALID_PIN" >"$E2E/conf/usb-dfu"; : >"$E2E/rules/71-claude-box-dfu.rules" ;;
    broken) printf '# x\nzz\n' >"$E2E/conf/usb-dfu"; : >"$E2E/rules/71-claude-box-dfu.rules" ;;
  esac
  case ${SER:-valid} in
    valid)  printf '# x\n%s\n' "$VALID_SER" >"$E2E/conf/usb-serial"; : >"$E2E/rules/72-claude-box-serial.rules" ;;
    broken) printf '# only comments left\n' >"$E2E/conf/usb-serial"; : >"$E2E/rules/72-claude-box-serial.rules" ;;
  esac
  if [[ ${NOCONF:-0} == 1 ]]; then rm -rf "$E2E/conf"; fi
  if [[ ${RULE71:-0} == 1 ]]; then : >"$E2E/rules/71-claude-box-dfu.rules"; fi
  ( find "$E2E/conf" "$E2E/rules" -type f -exec sha256sum {} + 2>/dev/null | LC_ALL=C sort ) >"$E2E.before"
  : >"$E2E.log"
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/e2efn.sh"
    abort() { echo "abort $1" >>"$E2E.log"; echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
    as_claude() { echo "as_claude $*" >>"$E2E.log"; return 1; }
    can_access_as() { echo "can_access_as $*" >>"$E2E.log"; caa_why=stub; return 0; }
    access_probe_check() { echo "access_probe_check" >>"$E2E.log"; return 0; }
    log_fds_close() { :; }
    show_updates() { :; }
    if [[ ${UDEV:-1} == 1 ]]; then udevadm() { echo "udevadm $*" >>"$E2E.log"; }; fi
    if [[ ${CONFOK:-1} == 1 ]]; then root_policy() { echo "root_policy $*" >>"$E2E.log"; return 0; }; fi
    id() { if [[ $* == "$U" ]]; then return 0; fi; command id "$@"; }   # user claude exists (check_4d's probe is reached)
    mkdir -p "$E2E/bin"
    if [[ ${PODSTUB:-0} == 1 ]]; then   # control only: the dependencies present as stubs
      for c in podman newuidmap newgidmap visudo loginctl ip sudo; do printf '#!/bin/sh\necho "%s version 9.9.9"\n' "$c" >"$E2E/bin/$c"; chmod 755 "$E2E/bin/$c"; done
    fi
    PATH=$E2E/bin:$E2E_TOOLS   # BO-14 item 1: the slice's own PATH (see E2E_TOOLS above)
    hash -r
    echo "PATH=$PATH" >>"$E2E.log"
    # harness facts (PATH lookups only, type -P: a shell function does not count): what is missing in
    # THIS PATH, and whether udevadm is reachable at all (function or PATH: command -v)
    for c in podman newuidmap visudo loginctl udevadm; do type -P "$c" >/dev/null || echo "$c missing" >>"$E2E.log"; done
    command -v udevadm >/dev/null || echo "udevadm unreachable (no function, not in PATH)" >>"$E2E.log"
    exit_hooks=() U=claude SUDO_USER=$(id -un) self_path=$SETUP RULES=$E2E/rules
    # the PINS empty (pins_ok rejects them: a box whose reviewed setup has no PINS set)
    ALPINE_TAG= DEBIAN_TAG= ALPINE_DIGEST= DEBIAN_DIGEST= CLAUDE_VERSION= INSTALL_SH_URL= INSTALL_SH_SHA256=
    if [[ ${PINSOK:-0} == 1 ]]; then   # well-formed PINS (control: the run then reaches the dependency list)
      ALPINE_TAG=docker.io/library/alpine:3.20 DEBIAN_TAG=docker.io/library/debian:trixie-slim
      ALPINE_DIGEST=sha256:$(printf 'a%.0s' {1..64}) DEBIAN_DIGEST=sha256:$(printf 'b%.0s' {1..64})
      CLAUDE_VERSION=2.1.0 INSTALL_SH_URL=https://claude.ai/install.sh INSTALL_SH_SHA256=$(printf 'c%.0s' {1..64})
    fi
    CONF=$E2E/conf PROJECT_PLUGINS=$E2E/conf/project-plugins PROJECT_IMAGES=$E2E/conf/project-images
    PROJECT_MANIFESTS=$E2E/conf/project-manifests REVIEWED_ROOT=$E2E/reviewed TEAM_ROOT=$E2E/teams
    INBOX_ROOT=$E2E/inbox OLD_INBOX_ROOT=$E2E/images IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy PODMAN_MIN=4.4
    PLUGIN_IMAGE_PREFIX=localhost/claude-box-p
    export TMPDIR=$E2E/tmp
    trap 'for h in "${exit_hooks[@]}"; do "$h"; done' EXIT
    set -- "$@"; source "$TMP/e2e.sh"; echo "fell through the stop" ) >"$out" 2>&1
  rc=$?
  ( find "$E2E/conf" "$E2E/rules" -type f -exec sha256sum {} + 2>/dev/null | LC_ALL=C sort ) >"$E2E.after"
  { cat "$out"; echo "--- rc=$rc; harness log $E2E.log:"; cat "$E2E.log"; } >"$out.diag"   # BO-14: printed on a failure
}
# gone FILE… / kept FILE… – relative to $E2E; kept = present with the same sha256 as before
gone() { local f; for f; do [[ ! -e $E2E/$f ]] || return 1; done; }
kept() { local f; for f; do grep -qF " $E2E/$f" "$E2E.before" && grep -qxF "$(grep -F " $E2E/$f" "$E2E.before")" "$E2E.after" || return 1; done; }
STOP="  devices only, all 'off' – steps 1–6 skipped, images not checked or changed (rebuild: sudo claude-box-setup)"
DFU=broken SER=valid e2e "$TMP/rv1" --usb-serial off
check "16 revoke end to end (BO-13, BO-14 item 1): harness preconditions – podman, newuidmap, visudo, loginctl, udevadm missing in the slice's own PATH (udevadm a stub function)" "$E2E.log" eval \
  "grep -qx 'podman missing' '$E2E.log' && grep -qx 'newuidmap missing' '$E2E.log' && grep -qx 'visudo missing' '$E2E.log' && grep -qx 'loginctl missing' '$E2E.log' \
   && grep -qx 'udevadm missing' '$E2E.log' && ! grep -qx 'udevadm unreachable (no function, not in PATH)' '$E2E.log' && grep -qx 'PATH=$E2E/bin:$E2E_TOOLS' '$E2E.log'"
check "16 revoke end to end (BO-13): '--usb-serial off' with a broken usb-dfu, podman missing, PINS unset, can_access_as 0 -> rc 0, the stop line, serial rule and file removed" "$TMP/rv1" eval \
  "[[ \$rc == 0 ]] && grep -qxF \"\$STOP\" '$TMP/rv1' && gone conf/usb-serial rules/72-claude-box-serial.rules && hasnt '$TMP/rv1' 'fell through'"
check "16 revoke end to end (BO-13): '--usb-serial off' leaves the broken usb-dfu and its rule untouched, 6b says 'not changed', no USB trigger" "$TMP/rv1" eval \
  "kept conf/usb-dfu rules/71-claude-box-dfu.rules && has '$TMP/rv1' '6b ✓ USB: not changed (this run only removes the serial enablement' \
   && ! grep -q 'subsystem-match=usb' '$E2E.log' && grep -qx 'udevadm control --reload' '$E2E.log' && grep -q '^udevadm trigger --subsystem-match=tty' '$E2E.log'"
check "16 revoke end to end (BO-13): no podman, no PINS, no 4c/4d/4e, no user check – no as_claude, can_access_as or access probe call, no abort" "$E2E.log" eval \
  "! grep -qE '^(as_claude|can_access_as|access_probe_check|abort)' '$E2E.log' && hasnt '$TMP/rv1' 'PINS' && hasnt '$TMP/rv1' 'user'"
DFU=valid SER=broken e2e "$TMP/rv2" --usb-dfu off
check "16 revoke end to end (BO-13): '--usb-dfu off' with a broken (comments-only) usb-serial -> rc 0, the stop line, DFU rule and file removed, no ABORT" "$TMP/rv2" eval \
  "[[ \$rc == 0 ]] && grep -qxF \"\$STOP\" '$TMP/rv2' && gone conf/usb-dfu rules/71-claude-box-dfu.rules && ! grep -q '^abort' '$E2E.log' \
   && grep -qx 'udevadm trigger --subsystem-match=usb --attr-match=idVendor=2886 --attr-match=idProduct=0045' '$E2E.log'"
check "16 revoke end to end (BO-13): '--usb-dfu off' leaves the broken usb-serial and its rule untouched, 6c says 'not changed', no tty trigger" "$TMP/rv2" eval \
  "kept conf/usb-serial rules/72-claude-box-serial.rules && has '$TMP/rv2' '6c ✓ serial: not changed (this run only removes the USB (DFU) enablement' && ! grep -q 'subsystem-match=tty' '$E2E.log'"
DFU=valid SER=valid e2e "$TMP/rv3" --usb-dfu off --usb-serial off
check "16 revoke end to end (BO-13): both 'off' -> rc 0, both rules and files removed" "$TMP/rv3" eval \
  "[[ \$rc == 0 ]] && grep -qxF \"\$STOP\" '$TMP/rv3' && gone conf/usb-dfu conf/usb-serial rules/71-claude-box-dfu.rules rules/72-claude-box-serial.rules"
NOCONF=1 RULE71=1 DFU=none SER=none e2e "$TMP/rv4" --usb-dfu off
check "16 revoke end to end (BO-13): \$CONF absent -> rc 0, the stop line, a left-over DFU rule file still removed" "$TMP/rv4" eval \
  "[[ \$rc == 0 && ! -e '$E2E/conf' ]] && grep -qxF \"\$STOP\" '$TMP/rv4' && ! grep -q '^root_policy' '$E2E.log' && gone rules/71-claude-box-dfu.rules"
UDEV=0 e2e "$TMP/rv5" --usb-dfu off
check "16 revoke end to end (BO-13, BO-14 item 1): udevadm missing (no stub, not in the slice's PATH) -> abort before anything is removed, names the manual route" "$TMP/rv5.diag" eval \
  "grep -qx 'udevadm unreachable (no function, not in PATH)' '$E2E.log' && [[ \$rc == 1 ]] && has '$TMP/rv5' \"'udevadm' is missing\" && has '$TMP/rv5' 'manual route' && kept conf/usb-dfu conf/usb-serial rules/71-claude-box-dfu.rules rules/72-claude-box-serial.rules"
CONFOK=0 e2e "$TMP/rv6" --usb-serial off
check "16 revoke end to end (BO-13): \$CONF not a root-owned folder (the real root_policy) -> abort, nothing removed" "$TMP/rv6" eval \
  "[[ \$rc == 1 ]] && has '$TMP/rv6' 'is not a root-owned folder nobody else can write' && kept conf/usb-dfu conf/usb-serial rules/71-claude-box-dfu.rules rules/72-claude-box-serial.rules"
DFU=valid SER=valid e2e "$TMP/rv7" --usb-dfu 2886:0046
check "16 revoke end to end control (BO-13): an add (VID:PID) in the same harness still runs the up-front checks and aborts, nothing changed (harness self-check)" "$TMP/rv7" eval \
  "[[ \$rc == 1 ]] && grep -q '^abort' '$E2E.log' && kept conf/usb-dfu conf/usb-serial rules/71-claude-box-dfu.rules rules/72-claude-box-serial.rules"
PINSOK=1 DFU=valid SER=valid e2e "$TMP/rv8" --usb-dfu 2886:0046
check "16 revoke end to end control (BO-13): an add with well-formed PINS reaches the dependency list and aborts on the missing podman, nothing changed (harness self-check)" "$TMP/rv8.diag" eval \
  "[[ \$rc == 1 ]] && has '$TMP/rv8' \"✗ ABORT: 'podman' is missing\" && kept conf/usb-dfu conf/usb-serial rules/71-claude-box-dfu.rules rules/72-claude-box-serial.rules"
PINSOK=1 DFU=broken SER=valid e2e "$TMP/rv9" --usb-serial off
check "16 revoke end to end (BO-13): '--usb-serial off' with well-formed PINS: the same rc 0 and stop line (the dependency list is skipped, not only the PINS)" "$TMP/rv9" eval \
  "[[ \$rc == 0 ]] && grep -qxF \"\$STOP\" '$TMP/rv9' && gone conf/usb-serial rules/72-claude-box-serial.rules && kept conf/usb-dfu"
PODSTUB=1 PINSOK=1 DFU=valid SER=valid e2e "$TMP/rv10" --usb-dfu 2886:0046
check "16 revoke end to end control (BO-13): an add with the dependencies present reaches check_4d, whose can_access_as stub (0) aborts it (harness self-check)" "$TMP/rv10" eval \
  "[[ \$rc == 1 ]] && has '$TMP/rv10' \"4d ✗ ABORT: 'claude' can read or enter\" && grep -q '^can_access_as claude ' '$E2E.log' && kept conf/usb-dfu rules/71-claude-box-dfu.rules"
PODSTUB=1 PINSOK=1 DFU=broken SER=valid e2e "$TMP/rv11" --usb-serial off
check "16 revoke end to end (BO-13): the same revoke with the dependencies present -> rc 0, can_access_as never asked" "$TMP/rv11" eval \
  "[[ \$rc == 0 ]] && grep -qxF \"\$STOP\" '$TMP/rv11' && ! grep -q '^can_access_as' '$E2E.log' && gone conf/usb-serial && kept conf/usb-dfu"
check "16 revoke end to end (BO-13): the mock's temp files stay below \$TMP (none left in its TMPDIR)" - eval "[[ -z \$(ls -A '$E2E/tmp') ]]"
# BO-14 item 1: every tool the 11 cases ran was in the slice's PATH (E2E_NEEDS); on a failure the lines are printed
grep -H 'command not found' "$TMP"/rv[0-9]* >"$TMP/rvcnf" 2>/dev/null
check "16 revoke end to end (BO-14 item 1): no 'command not found' in any case (E2E_NEEDS covers the slice)" "$TMP/rvcnf" eval "[[ ! -s '$TMP/rvcnf' ]]"

# ---- 4c. BO-12 item 2 (G6 D-opus.2, D-sonnet.1): before the base go-live, the plugin projects whose
# image labels differ from the new base's are named (golive_label_warning, stubs for the label readers)
extract "$SETUP" golive_label_warning >"$TMP/glw.sh"
glw() {  # glw OUT BASE_ONLY – project-images: same (both labels equal), oldpins, nobi (no base-inputs label)
  local out=$1
  mkdir -p "$TMP/glw"
  { printf 'same: %s\n' "$(printf 'a%.0s' {1..64})"; printf 'oldpins: %s\n' "$(printf 'b%.0s' {1..64})"
    printf '# x\nnobi: %s\n' "$(printf 'c%.0s' {1..64})"
    [[ ${GLW_GONE:-0} == 0 ]] || printf 'gone: %s\n' "$(printf 'd%.0s' {1..64})"; } >"$TMP/glw/pi"
  [[ ${GLW_ALLSAME:-0} == 0 ]] || printf 'same: %s\n' "$(printf 'a%.0s' {1..64})" >"$TMP/glw/pi"
  ( set -euo pipefail; source "$TMP/glw.sh"
    PROJECT_IMAGES=$TMP/glw/pi pins_str=P base_inputs=B base_only=$2
    root_policy() { return 0; }
    # GLW_EAT=1: the reader eats its stdin, as sudo with use_pty may (G6 D-opus.1); d…: no such image
    image_pins() { [[ ${GLW_EAT:-0} == 0 ]] || cat >/dev/null; case $1 in b*) echo OLD ;; d*) return 125 ;; *) echo P ;; esac; }
    image_base_inputs() { case $1 in c*) echo "" ;; *) echo B ;; esac; }
    golive_label_warning; echo "rc=$?" ) >"$out" 2>&1
}
glw "$TMP/g1" 0
check "upgrade window (BO-12 item 2): full run -> '7 !' warning names the projects with other labels, 'until step 7 rebuilds them'" "$TMP/g1" eval \
  "has '$TMP/g1' '7 ! upgrade window: the new base image' && grep -qxF '    oldpins nobi' '$TMP/g1' && has '$TMP/g1' 'refused by start until step 7 rebuilds them' && has '$TMP/g1' rc=0 && hasnt '$TMP/g1' 'same'"
glw "$TMP/g2" 1
check "upgrade window (BO-12 item 2): --base-only -> 'until sudo claude-box-setup --plugins-only'" "$TMP/g2" eval \
  "grep -qxF '    oldpins nobi' '$TMP/g2' && has '$TMP/g2' 'refused by start until sudo claude-box-setup --plugins-only' && hasnt '$TMP/g2' 'step 7 rebuilds'"
GLW_EAT=1 glw "$TMP/g4" 0
check "upgrade window (BO-13 item 2, G6 D-opus.1): a label reader that eats stdin (sudo use_pty) still lets every project be listed" "$TMP/g4" eval \
  "grep -qxF '    oldpins nobi' '$TMP/g4' && has '$TMP/g4' rc=0"
check "upgrade window (BO-13 item 2, G6 D-opus.2): the full-run text says a failed rebuild keeps it and every later one refused" "$TMP/g1" eval \
  "has '$TMP/g1' '(a failed rebuild keeps it and every later one refused)' && hasnt '$TMP/g1' 'keeps one refused'"
GLW_GONE=1 glw "$TMP/g5" 0
check "upgrade window (BO-13 item 2, G6 D-sonnet rt.2): an image podman cannot inspect is named 'image missing or unreadable'" "$TMP/g5" eval \
  "grep -qxF '    oldpins nobi gone (image missing or unreadable)' '$TMP/g5' && has '$TMP/g5' 'or their image is missing'"
check "upgrade window wiring (BO-13 item 2): project-images is read into an array first, every label read gets </dev/null" - eval \
  "grep -qxF '  mapfile -t lines < \"\$PROJECT_IMAGES\" || return 0' '$TMP/glw.sh' && ! grep -q 'done < ' '$TMP/glw.sh' \
   && [[ \$(grep -c 'image_pins\|image_base_inputs' '$TMP/glw.sh') == \$(grep -c '</dev/null)' '$TMP/glw.sh') ]]"
# BO-13 item 2 (G6 D-opus.2): a failed plugin build says, as the verify abort does, that the mapped
# projects after it are not rebuilt (build_stop_note, set per project in step 7); a base build does not
extract "$SETUP" podman_build >"$TMP/pb.sh"
pb() {  # pb OUT RC NOTE
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/pb.sh"; U=claude BUILD_TIMEOUT=7200 BUILD_KILL_AFTER=30
    as_claude() { return "$RC"; }
    RC=$2 build_stop_note=$3; podman_build "localhost/claude-box-p-x:proj" -t y; echo "rc=0" ) >"$1" 2>&1
}
NOTE="setup stopped here: 'proj' and the mapped projects after it are not rebuilt (and unmapped projects not removed) – fix 'proj' or remove its line in /etc/claude-box/project-plugins, then run setup again"
for brc in 1 124 137; do
  pb "$TMP/pb$brc" $brc "$NOTE"
  check "plugin build abort (BO-13 item 2, G6 D-opus.2): exit $brc with step 7's note -> the abort names the mapped projects after it as not rebuilt" "$TMP/pb$brc" eval \
    "has '$TMP/pb$brc' '✗ ABORT: the build of localhost/claude-box-p-x:proj' && grep -qxF \"    \$NOTE\" '$TMP/pb$brc' && hasnt '$TMP/pb$brc' rc=0"
done
pb "$TMP/pb0" 1 ""
check "plugin build abort (BO-13 item 2) control: no note (the base builds) -> the abort as before, one line" "$TMP/pb0" eval \
  "[[ \$(cat '$TMP/pb0') == '✗ ABORT: the build of localhost/claude-box-p-x:proj failed (podman build exit code 1) – not used' ]]"
pbwire() {
  local l_note l_psys l_unmap
  l_note=$(grep -n '^  build_stop_note="setup stopped here: ' "$SETUP" | cut -d: -f1)
  l_psys=$(grep -nF '  podman_build "$psys"' "$SETUP" | head -1 | cut -d: -f1)
  l_unmap=$(grep -n '^unmap_projects$' "$SETUP" | cut -d: -f1)
  [[ -n $l_note && -n $l_psys && -n $l_unmap ]] && (( l_note < l_psys )) \
    && [[ $(grep -c '^build_stop_note=""$' "$SETUP") == 2 && $(sed -n "$((l_unmap - 3)),$((l_unmap - 2))p" "$SETUP") == $'done\nbuild_stop_note=""' ]] \
    && grep -qF "  build_stop_note=\"setup stopped here: '\$proj' and the mapped projects after it are not rebuilt (and unmapped projects not removed)" "$SETUP" \
    && grep -qF "\"setup stopped here: '\$proj' and the mapped projects after it are not rebuilt (and unmapped\" \\" "$SETUP"
}
check "plugin build abort wiring (BO-13 item 2): step 7 sets the note before its first plugin build with the verify abort's wording, and clears it after the loop" - pbwire
GLW_ALLSAME=1 glw "$TMP/g3" 0
check "upgrade window (BO-12 item 2): all labels equal -> no warning" "$TMP/g3" eval "[[ \$(cat '$TMP/g3') == rc=0 ]]"
l_glw=$(line "$SETUP" 'golive_label_warning'); l_tag=$(line "$SETUP" 'as_claude podman tag "$IMAGE:new" "$IMAGE"')
l_bi=$(grep -n '^base_inputs=' "$SETUP" | head -1 | cut -d: -f1)
check "upgrade window wiring (BO-12 item 2): the warning runs after base_inputs is set and before the base go-live" - eval \
  "[[ -n \$l_glw && -n \$l_tag && -n \$l_bi ]] && (( l_bi < l_glw && l_glw < l_tag ))"
check "texts (BO-12 item 2): no setup/README text promises a kept plugin image on its pins alone" - eval \
  "! grep -qE \"only while the image's pins label equals|pins equal the base image's, its mapping|pins-equal plugin images\" '$SETUP' \
   && ! grep -qF \"and the base image's pins) does\" '$HERE/../README.md'"

# ---- 4d. BO-12 item 3 (G6 Bishop B.3, H2): setup's as_claude does not hand fd 9 (the setup lock) to
# the program; TMPDIR is reset next to PATH (G6 F-sonnet F.3, S-sonnet.5)
{ extract "$SETUP" log_fds_close; extract "$SETUP" as_claude; } >"$TMP/asc.sh"
( source "$TMP/asc.sh"; U=$(id -un)
  id() { echo 1000; }
  sudo() { ls /proc/$BASHPID/fd; }
  exec 9>"$TMP/lock9"; as_claude podman info ) >"$TMP/asc.out" 2>&1
check "fd 9 (BO-12 item 3): as_claude's program does not get setup's lock fd 9 (control: fd 1 is there)" "$TMP/asc.out" eval \
  "grep -qx 1 '$TMP/asc.out' && ! grep -qx 9 '$TMP/asc.out'"
check "TMPDIR (BO-12 item 3): 'export TMPDIR=/tmp' right after the PATH reset" - eval \
  "[[ \$(grep -A3 -xF 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin' '$SETUP' | grep -cx 'export TMPDIR=/tmp') == 1 ]] && (( \$(grep -c '^export TMPDIR=' '$SETUP') == 1 ))"

# ---- 4e. BO-12 item 5 (G6 S-sonnet.4): an existing mapping with no project while project-images has
# entries aborts before step 1, unless the file has the line '# unmap-all'
extract "$SETUP" empty_mapping_check >"$TMP/emc.sh"
emc() {  # emc OUT MAPPING_TEXT PRESENT NPROJ IMAGES_TEXT – MAPPING_TEXT '-': a 0-byte file
  local out=$1
  mkdir -p "$TMP/emc"; if [[ $2 == - ]]; then : >"$TMP/emc/pp"; else printf '%s' "$2" >"$TMP/emc/pp"; fi
  printf '%s' "$5" >"$TMP/emc/pi"
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/emc.sh"
    PROJECT_PLUGINS=/etc/claude-box/project-plugins PROJECT_IMAGES=$TMP/emc/pi MAPPING_PRESENT=$3
    PROJECTS=(); (( $4 == 0 )) || PROJECTS=(p1)
    root_policy() { return 0; }
    empty_mapping_check "$TMP/emc/pp"; echo "rc=0" ) >"$out" 2>&1
  rc=$?
}
E1="proj: $(printf 'a%.0s' {1..64})"$'\n'
emc "$TMP/e1" $'# Image plugins per project\n# myproject: hello\n' 1 0 "$E1"
check "emptied mapping (BO-12 item 5): comments only, project-images has an entry -> abort before step 1, remedy: restore or '# unmap-all'" "$TMP/e1" eval \
  "(( rc == 1 )) && has '$TMP/e1' 'maps no project, but $TMP/emc/pi has 1 entry/entries' && has '$TMP/e1' 'nothing changed' \
   && has '$TMP/e1' 'restore it from your' && grep -qxF '      # unmap-all' '$TMP/e1' && hasnt '$TMP/e1' rc=0"
emc "$TMP/e2" - 1 0 "$E1"
check "emptied mapping (BO-12 item 5): a 0-byte (truncated) file -> abort" "$TMP/e2" eval "(( rc == 1 )) && has '$TMP/e2' 'maps no project'"
emc "$TMP/e3" $'# x\n# unmap-all\n' 1 0 "$E1"
check "emptied mapping (BO-12 item 5): opt-in line '# unmap-all' -> passes (step 7 then unmaps every project)" "$TMP/e3" eval "(( rc == 0 )) && has '$TMP/e3' rc=0"
emc "$TMP/e4" $'#  unmap-all\n# unmap-all please\n' 1 0 "$E1"
check "emptied mapping (BO-12 item 5): only the exact line counts ('#  unmap-all', '# unmap-all please' -> abort)" "$TMP/e4" eval "(( rc == 1 ))"
emc "$TMP/e5" 'p1: hello' 1 1 "$E1"
check "emptied mapping (BO-12 item 5) control: a mapping with a project -> passes" "$TMP/e5" eval "(( rc == 0 ))"
emc "$TMP/e6" - 1 0 $'# none\n'
check "emptied mapping (BO-12 item 5) control: project-images without entries (first install) -> passes" "$TMP/e6" eval "(( rc == 0 ))"
emc "$TMP/e7" - 0 0 "$E1"
check "emptied mapping (BO-12 item 5) control: no mapping file (MAPPING_PRESENT=0: step 7 unmaps nothing) -> passes" "$TMP/e7" eval "(( rc == 0 ))"
l_emc=$(line "$SETUP" '  empty_mapping_check "$snap/project-plugins"   # an emptied mapping does not unmap everything (G6 S-sonnet.4)')
check "emptied mapping wiring (BO-12 item 5): checked in the snapshot branch, after plugins_snapshot and before step 1" - eval \
  "[[ -n \$l_emc && -n \$l_snap && -n \$l_step1 ]] && (( l_snap < l_emc && l_emc < l_step1 ))"

# ---- 4f. BO-12 item 8: texts (G6 R1-opus.1/.3/.6, T.4, T.6, R2-opus.1, triage ALERT 2), grep level
R=$HERE/..
check "texts (BO-12 item 8): no 'as claude-box-review does' parity claim; 'bash parses' (not 'runs') in start" - eval \
  "! grep -qF 'does (D-opus.11' '$R/README.md' && ! grep -qF 'as claude-box-review does' '$R/claude-box-start' \
   && ! grep -qF 'parse and run them' '$R/claude-box-start' && grep -qF 'bash 5.3.9 parse them' '$R/claude-box-start'"
check "texts (BO-12 item 8): tee abort names 'a tee with a working -p'; podman exit codes marked from memory; start's freshness comment names base-inputs" - eval \
  "grep -qF 'needs a tee with a working -p' '$SETUP' && ! grep -qF 'GNU coreutils tee needed' '$SETUP' && grep -qF '(from memory, not host-measured: podman run returns' '$SETUP' \
   && ! grep -qF 'label is the only freshness check' '$R/claude-box-start'"
check "texts (BO-12 item 8): smoke rule names its exception; docs say 'smoke since v2, now v3'" - eval \
  "grep -qF 'assert a non-zero status plus the' '$R/README.md' && grep -qF '(smoke since v2, now v3)' '$R/docs/plugin-workflow.md'"
check "tests (BO-12 item 8, triage ALERT 2): all 7 suites stop when mktemp -d fails" - eval \
  "[[ \$(grep -lxF 'TMP=\$(realpath \"\$(mktemp -d)\") && [[ -d \$TMP && \$TMP == /?* ]] || { echo \"FAIL: cannot create a temp folder (mktemp -d)\"; exit 1; }' '$R'/tests/*.sh | wc -l) == 7 ]]"

# ---- 5. the run log (item 17): log_start/log_end/on_exit_all/log_prune with setup's own root_policy
# Test-only: a PATH stub for stat maps the test user's uid to 0 ('%u'), a no-op chown; LOG_DIR is
# set per case (the line 'LOG_DIR=…' of setup is not used).
LOG_FUNCS=(abort on_signal root_policy log_dir_ok log_dir_open log_prune log_create log_start log_tee_start log_tee_revive log_unlogged log_end on_exit_all step_ts)
: >"$TMP/log.sh"
for f in "${LOG_FUNCS[@]}"; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || { echo "FAIL extract: not found: setup:$f"; exit 1; }
  cat "$TMP/fn" >>"$TMP/log.sh"
done
grep -E '^LOG_KEEP=' "$SETUP" >>"$TMP/log.sh" || { echo "FAIL extract: not found: setup:LOG_KEEP"; exit 1; }
mkdir -p "$TMP/stub"
REAL_STAT=$(command -v stat)
cat >"$TMP/stub/stat" <<EOF
#!/bin/bash
out=\$('$REAL_STAT' "\$@") || exit \$?
if [[ " \$* " == *%u* ]]; then out=\$(sed -E 's/(^| )$(id -u)( |\$)/\\10\\2/' <<< "\$out"); fi
printf '%s\n' "\$out"
EOF
printf '#!/bin/sh\nexit 0\n' >"$TMP/stub/chown"
chmod 755 "$TMP/stub/stat" "$TMP/stub/chown"
# The harness: setup's traps and log_start as at the top of setup, then a scripted end
cat >"$TMP/logh.sh" <<EOF
set -euo pipefail
PATH=\${TEESTUB:+\$TEESTUB:}'$TMP/stub':\$PATH
source '$TMP/log.sh'
trap on_signal INT TERM HUP
LOG_DIR=\$1 mode=\$2; shift 2
if [[ -n \${LOGH_DIAG:-} ]]; then   # BO-14 item 2 (test-only facts for the Ctrl-C cases; unset elsewhere)
  { echo "stand-in: pid=\$\$ mode=\$mode args=\$*"; echo "stand-in: trap at start: \$(trap -p INT)"
    grep -E '^Sig(Ign|Blk|Cgt):' /proc/\$\$/status | tr '\\n\\t' '  ' | sed 's/^/stand-in: /'; echo; } >>"\$LOGH_DIAG"
  eval "orig_\$(declare -f on_signal)"
  on_signal() { echo "stand-in: on_signal ran" >>"\$LOGH_DIAG"; orig_on_signal; }
fi
self_path='$TMP/logh.sh'
exit_hooks=(test_hook)
test_hook() { echo "hook ran" >&2; }
log_start "\$@"
[[ -z \${LOGH_DIAG:-} ]] || echo "stand-in: log_tee=\$log_tee" >>"\$LOGH_DIAG"
echo "out line"; echo "err line" >&2
case \$mode in
  ok)    exit 0 ;;
  abort) abort "✗ ABORT: test abort" "hint line" ;;
  rc3)   exit 3 ;;
  sleep) sleep 20; echo "not reached" ;;
  wait)  for _ in \$(seq 100); do [[ -e '$TMP/go' ]] && break; sleep 0.1; done; echo "after the swap" ;;
  many)  for i in \$(seq 2000); do echo "line \$i"; done; echo "after many" >&2 ;;
  linger) ( exec sleep 7 ) & echo "child left holding the pipe" ;;
  ts)    step_ts "'p': sys build start" ;;
  fds)   echo "\$log_out \$log_err" >'$TMP/logfds'; ls -1 /proc/\$log_tee/fd >'$TMP/teefds' ;;
esac
EOF
LRE='^setup-[0-9]{8}-[0-9]{6}\.log$'
# logs DIR – the log names in DIR (pattern only)
logs() { ls -1 "$1" 2>/dev/null | grep -E "$LRE"; }
newlog() { echo "$1/$(logs "$1" | tail -1)"; }
mkparent() { rm -rf "$1"; mkdir -p "$1/var/log"; chmod 755 "$1" "$1/var" "$1/var/log"; }
ISO='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}'

# 5a. success, folder missing (created 0750), options with a serial number
mkparent "$TMP/l1"; D1=$TMP/l1/var/log/claude-box
bash "$TMP/logh.sh" "$D1" ok --usb-serial 10c4:ea60:X1 --usb-dfu off >"$TMP/l1.term" 2>&1; rc=$?
F1=$(newlog "$D1")
check "17 log: success -> rc 0, one log file, folder created 0750" "$TMP/l1.term" eval \
  "[[ \$rc == 0 && \$(logs '$D1' | wc -l) == 1 && \$('$REAL_STAT' -c %a '$D1') == 750 ]]"
check "17 log: file mode 600" - eval "[[ \$('$REAL_STAT' -c %a '$F1') == 600 ]]"
check "17 log: first line = start time (ISO 8601 + zone), setup sha256 and path, the options" "$F1" eval \
  "head -1 '$F1' | grep -qE '^$ISO claude-box-setup start, sha256 [0-9a-f]{64} \\($TMP/logh.sh\\), options: --usb-serial 10c4:ea60:X1 --usb-dfu off\$'"
check "17 log: last line = end time, duration, done" "$F1" eval \
  "tail -1 '$F1' | grep -qE '^$ISO claude-box-setup end, [0-9]+ s, done\$'"
check "17 log: stdout, stderr and the EXIT hooks' output are in the log, before the last line" "$F1" eval \
  "[[ \$(sed -n '2,\$p' '$F1' | head -n -1) == \$'out line\nerr line\nhook ran' ]]"
check "17 log: terminal output unchanged (no start/end line), then 'log: <path>' as its last line" "$TMP/l1.term" eval \
  "[[ \$(cat '$TMP/l1.term') == \$'out line\nerr line\nhook ran\nlog: $F1' ]] && hasnt '$F1' 'log: '"
bash "$TMP/logh.sh" "$D1" ok >"$TMP/l1b.term" 2>&1
check "17 log: no options -> 'options: (none)'" - eval "head -1 '$(newlog "$D1")' | grep -q 'options: (none)\$'"

# 5a2. the name is UTC (G5 S-opus.5, Franks@sonnet.7): under a zone 14 h ahead the name's date and hour
# are those of 'date -u' (taken before and after the run), not the local ones
mkparent "$TMP/l24"; D24=$TMP/l24/var/log/claude-box
u1=$(date -u +%Y%m%d-%H); TZ=XYZ-14 bash "$TMP/logh.sh" "$D24" ok >"$TMP/l24.term" 2>&1; rc=$?; u2=$(date -u +%Y%m%d-%H)
n24=$(logs "$D24"); n24=${n24#setup-}
check "17 log: the file name is UTC (TZ 14 h ahead: name = date -u, not local time)" "$TMP/l24.term" eval \
  "[[ \$rc == 0 && ( \${n24:0:11} == $u1 || \${n24:0:11} == $u2 ) && \$(TZ=XYZ-14 date +%Y%m%d-%H) != \${n24:0:11} ]]"

# 5b. abort and another exit code
mkparent "$TMP/l2"; D2=$TMP/l2/var/log/claude-box
bash "$TMP/logh.sh" "$D2" abort >"$TMP/l2.term" 2>&1; rc=$?; F2=$(newlog "$D2")
check "17 log: abort -> rc 1, the abort message in the log, last line 'ABORT 1'" "$F2" eval \
  "[[ \$rc == 1 ]] && has '$F2' '✗ ABORT: test abort' && has '$F2' '    hint line' && has '$F2' 'hook ran' \
   && tail -1 '$F2' | grep -qE '^$ISO claude-box-setup end, [0-9]+ s, ABORT 1\$' && [[ \$('$REAL_STAT' -c %a '$F2') == 600 ]]"
check "17 log: abort -> the terminal's last line is 'log: <path>', after the abort message" "$TMP/l2.term" eval \
  "[[ \$(tail -1 '$TMP/l2.term') == 'log: $F2' ]] && has '$TMP/l2.term' '✗ ABORT: test abort'"
mkparent "$TMP/l3"; D3=$TMP/l3/var/log/claude-box
bash "$TMP/logh.sh" "$D3" rc3 >"$TMP/l3.term" 2>&1; rc=$?; F3=$(newlog "$D3")
check "17 log: exit 3 -> setup's exit status stays 3, last line 'ABORT 3'" "$F3" eval \
  "[[ \$rc == 3 ]] && tail -1 '$F3' | grep -q 'ABORT 3\$'"

# 5c. Ctrl-C: SIGINT to the whole process group (as a terminal sends it) – tee must outlive it.
# BO-14 item 2: the stand-in is started as a job of its own ('set -m' just for the launch): bash gives
# it its own process group (pgid = its pid) and does NOT set SIGINT to ignored, as it does for a
# background job without job control – no setsid, no 'env --default-signal' (on the user's Ubuntu host
# env is uutils 0.10.0; the BO-13 form ended 'done' there with no 'interrupted'). Before the signal the
# test records the facts (pids, process groups, signal masks, programs) in $TMP/l4.diag, checks them
# (the harness check below), sends INT to the group it READ, and prints the facts on any failure.
# NOT covered here: a real terminal (that is the pty variant 5c-pty below, if script(1) is there).
# procfacts PID – one line: pid, ppid, pgid, sid, program, SigIgn/SigBlk/SigCgt (hex masks; SIGINT = bit 0x2)
procfacts() {
  local l f; read -r l <"/proc/$1/stat" 2>/dev/null || { echo "pid $1: gone"; return 0; }
  f=${l##*) }; read -r _ f2 f3 f4 _ <<<"$f"
  echo "pid $1 ppid=$f2 pgid=$f3 sid=$f4 exe=$(readlink "/proc/$1/exe" 2>/dev/null) $(grep -E '^Sig(Ign|Blk|Cgt):' "/proc/$1/status" 2>/dev/null | tr '\n\t' '  ')"
}
# kids PID – its child pids (all threads' children files), then theirs (two levels: sleep, tee, tee's)
kids() { local p c; for p in "$@"; do for c in $(cat /proc/"$p"/task/*/children 2>/dev/null); do echo "$c"; kids "$c"; done; done; }
sigint_ignored() { local m; m=$(awk '/^SigIgn:/ {print $2}' "/proc/$1/status" 2>/dev/null) && [[ -n $m ]] && (( 0x$m & 0x2 )); }
mkparent "$TMP/l4"; D4=$TMP/l4/var/log/claude-box; : >"$TMP/l4.diag"
set -m
LOGH_DIAG=$TMP/l4.diag bash "$TMP/logh.sh" "$D4" sleep </dev/null >"$TMP/l4.term" 2>&1 &
cpid=$!
set +m
for _ in $(seq 50); do [[ -n $(logs "$D4") ]] && grep -q 'err line' "$(newlog "$D4")" 2>/dev/null && break; sleep 0.1; done
sleep 0.2   # the stand-in is in 'sleep 20' (its tee and sleep are started)
pg4=$(awk '{ sub(/^.*\) /, ""); print $3 }' "/proc/$cpid/stat" 2>/dev/null)
{ echo "test shell: $(procfacts $$)"; echo "launch: set -m job, \$!=$cpid, its pgid read from /proc: ${pg4:-none}"
  for p in $cpid $(kids "$cpid"); do echo "before INT: $(procfacts "$p")"; done; } >>"$TMP/l4.diag"
h4=()
[[ $pg4 == "$cpid" ]] || h4+=("the stand-in is not the leader of its own process group (pgid ${pg4:-none}, pid $cpid)")
! sigint_ignored "$cpid" || h4+=("SIGINT is ignored in the stand-in (SigIgn bit 0x2) – its INT trap cannot be set")
grep -q "^stand-in: trap at start: trap -- 'on_signal' SIGINT\$" "$TMP/l4.diag" || h4+=("the stand-in's INT trap is not on_signal ($(grep 'trap at start' "$TMP/l4.diag"))")
# never signal a group the stand-in does not lead: that would be the test's own group (mutation-tested:
# the suite then dies with 130); the process alone gets INT instead and the harness check fails
if [[ $pg4 == "$cpid" ]]; then ksent="kill -INT -- -$pg4"; kill -INT -- "-$pg4"; krc=$?
else ksent="kill -INT $cpid (process only: not a group leader)"; kill -INT "$cpid"; krc=$?; fi
echo "$ksent: rc=$krc" >>"$TMP/l4.diag"
wait "$cpid"; rc=$?; F4=$(newlog "$D4")
{ echo "wait $cpid: rc=$rc"; for p in $(kids "$cpid"); do echo "after: left over: $(procfacts "$p")"; done
  echo "--- terminal ($TMP/l4.term):"; cat "$TMP/l4.term"; echo "--- log ($F4):"; cat "$F4" 2>/dev/null; } >>"$TMP/l4.diag"
check "17 log: Ctrl-C harness (BO-14 item 2): the stand-in leads its own process group, SIGINT not ignored, its INT trap is on_signal, the group signal was sent (rc 0)" "$TMP/l4.diag" eval \
  "(( \${#h4[@]} == 0 )) && [[ \$krc == 0 ]] || { printf 'harness: %s\\n' \"\${h4[@]}\" \"kill rc \$krc\" >>'$TMP/l4.diag'; false; }"
check "17 log: Ctrl-C -> rc 130, '✗ interrupted' and the cleanup hook logged, last line 'ABORT 130'" "$TMP/l4.diag" eval \
  "[[ \$rc == 130 ]] && grep -qx 'stand-in: on_signal ran' '$TMP/l4.diag' && has '$F4' '✗ interrupted' && has '$F4' 'hook ran' && hasnt '$F4' 'not reached' \
   && tail -1 '$F4' | grep -qE '^$ISO claude-box-setup end, [0-9]+ s, ABORT 130\$'"
check "17 log: Ctrl-C -> the terminal still got the messages after the signal" "$TMP/l4.diag" eval \
  "has '$TMP/l4.term' '✗ interrupted' && has '$TMP/l4.term' 'hook ran'"
# BO-15 item 3a (H4, D-250): the started log tee itself ignores SIGINT, TERM and HUP (SigIgn bits 0x2,
# 0x4000, 0x1) – read from /proc before the INT ('before INT' lines above, pid = the stand-in's
# $log_tee); and the stand-in's foreground child (sleep) does NOT ignore SIGPIPE (0x1000): PIPE is
# ignored only from on_signal on. Box bash 5.2.37 passes this on fb36913 too (the bash 5.3.9 effect
# cannot be made here); the negative control is case 5d below and a mutation (no trap in the fresh bash).
sigmask() { sed -nE "s/^before INT: pid $1 .*SigIgn: *([0-9a-f]+) .*/\1/p" "$TMP/l4.diag" | head -1; }
tee4=$(sed -n 's/^stand-in: log_tee=//p' "$TMP/l4.diag" | head -1)
m4=$(sigmask "$tee4"); sl4=$(grep -E '^before INT: pid [0-9]+ .*exe=[^ ]*/sleep ' "$TMP/l4.diag" | head -1 | sed -nE 's/.*SigIgn: *([0-9a-f]+) .*/\1/p')
echo "check 3a: log_tee=${tee4:-none} SigIgn=${m4:-none}; sleep SigIgn=${sl4:-none}" >>"$TMP/l4.diag"
check "17 log (BO-15 item 3a, H4): the started log tee ignores SIGINT, TERM and HUP (its /proc status SigIgn, read before the INT)" "$TMP/l4.diag" eval \
  "[[ \$tee4 =~ ^[0-9]+\$ && \$m4 =~ ^[0-9a-f]+\$ ]] && (( (0x\$m4 & 0x4003) == 0x4003 )) && grep -qE '^before INT: pid '\$tee4' .*exe=[^ ]*tee ' '$TMP/l4.diag'"
check "17 log (BO-15 item 3a): SIGPIPE is not ignored for the run – the stand-in's child (sleep) has SigIgn bit 0x1000 clear" "$TMP/l4.diag" eval \
  "[[ \$sl4 =~ ^[0-9a-f]+\$ ]] && (( (0x\$sl4 & 0x1000) == 0 ))"

# 5d. BO-15 item 3b (H4, D-250): the log tee is DEAD when the Ctrl-C comes (stands in for bash 5.3.9,
# where the Ctrl-C itself killed it): the stand-in as in 5c, its tee ($log_tee) killed with KILL and
# gone, then INT to the stand-in's group. Expect: rc 130 (never 141 = SIGPIPE in on_signal),
# on_signal ran, '✗ interrupted' and the hook on the terminal side and in the log, last line
# 'ABORT 130 – INCOMPLETE: the log tee ended before setup (status 137) …'.
mkparent "$TMP/l4k"; D4K=$TMP/l4k/var/log/claude-box; : >"$TMP/l4k.diag"
set -m
LOGH_DIAG=$TMP/l4k.diag bash "$TMP/logh.sh" "$D4K" sleep </dev/null >"$TMP/l4k.term" 2>&1 &
cpk=$!
set +m
for _ in $(seq 50); do [[ -n $(logs "$D4K") ]] && grep -q 'err line' "$(newlog "$D4K")" 2>/dev/null && break; sleep 0.1; done
sleep 0.2
pgk=$(awk '{ sub(/^.*\) /, ""); print $3 }' "/proc/$cpk/stat" 2>/dev/null)
teek=$(sed -n 's/^stand-in: log_tee=//p' "$TMP/l4k.diag" | head -1)
{ echo "launch: set -m job, \$!=$cpk, pgid ${pgk:-none}, log_tee ${teek:-none}"
  for p in $cpk $(kids "$cpk"); do echo "before KILL: $(procfacts "$p")"; done; } >>"$TMP/l4k.diag"
hk=()
[[ $pgk == "$cpk" ]] || hk+=("the stand-in is not the leader of its own process group (pgid ${pgk:-none}, pid $cpk)")
[[ $teek =~ ^[0-9]+$ ]] && grep -qE "^before KILL: pid $teek .*exe=[^ ]*tee " "$TMP/l4k.diag" || hk+=("log_tee ${teek:-none} is not a running tee")
if (( ${#hk[@]} == 0 )); then
  kill -KILL "$teek"; for _ in $(seq 50); do [[ -e /proc/$teek ]] || break; sleep 0.1; done
  [[ ! -e /proc/$teek ]] || hk+=("tee $teek still there after KILL")
  for p in $cpk $(kids "$cpk"); do echo "after KILL: $(procfacts "$p")"; done >>"$TMP/l4k.diag"
  kill -INT -- "-$pgk"; krck=$?
else kill -INT "$cpk"; krck=$?; fi
echo "INT sent: rc=$krck" >>"$TMP/l4k.diag"
wait "$cpk"; rck=$?; F4K=$(newlog "$D4K")
{ echo "wait $cpk: rc=$rck"; echo "--- terminal ($TMP/l4k.term):"; cat "$TMP/l4k.term"; echo "--- log ($F4K):"; cat "$F4K" 2>/dev/null
  printf 'harness: %s\n' "${hk[@]}"; } >>"$TMP/l4k.diag"
check "17 log (BO-15 item 3b, H4): tee dead before the Ctrl-C -> rc 130 (not 141), on_signal ran, '✗ interrupted' and the hook on the terminal side" "$TMP/l4k.diag" eval \
  "(( \${#hk[@]} == 0 )) && [[ \$krck == 0 && \$rck == 130 ]] && grep -qx 'stand-in: on_signal ran' '$TMP/l4k.diag' && has '$TMP/l4k.term' '✗ interrupted' && has '$TMP/l4k.term' 'hook ran'"
check "17 log (BO-15 item 3b, H4): tee dead before the Ctrl-C -> the log has '✗ interrupted' and the hook, last line 'ABORT 130 – INCOMPLETE: the log tee ended before setup (status 137) …', the terminal's 'log:' line says INCOMPLETE" "$TMP/l4k.diag" eval \
  "has '$F4K' '✗ interrupted' && has '$F4K' 'hook ran' && hasnt '$F4K' 'not reached' \
   && tail -1 '$F4K' | grep -qE '^$ISO claude-box-setup end, [0-9]+ s, ABORT 130 – INCOMPLETE: the log tee ended before setup \\(status 137\\) and was restarted – output written in between is missing\$' \
   && grep -qxF 'log: $F4K – INCOMPLETE: the log tee ended before setup (status 137) and was restarted – output written in between is missing' '$TMP/l4k.term'"

# 5c-pty (BO-14 item 2): the same, with a real pty – script(1) (util-linux) runs the stand-in on a pty
# and a ^C byte is typed into it, so the pty's line discipline sends SIGINT to its foreground process
# group, as a terminal does. Runs only where util-linux script is installed; otherwise one SKIP line.
SCRIPT_BIN=$(type -P script || true)
if [[ -n $SCRIPT_BIN ]] && "$SCRIPT_BIN" --version 2>/dev/null | grep -q util-linux; then
  mkparent "$TMP/l4p"; D4P=$TMP/l4p/var/log/claude-box; : >"$TMP/l4p.diag"
  echo "script: $SCRIPT_BIN ($("$SCRIPT_BIN" --version 2>&1 | head -1))" >>"$TMP/l4p.diag"
  # the typist: waits for 'err line' in the log, types ^C, keeps the pty's input open until the run ended
  { for _ in $(seq 50); do [[ -n $(logs "$D4P") ]] && grep -q 'err line' "$(newlog "$D4P")" 2>/dev/null && break; sleep 0.1; done
    sleep 0.2; printf '\003'; echo "typed ^C" >>"$TMP/l4p.diag"
    for _ in $(seq 100); do [[ -n $(logs "$D4P") ]] && grep -q 'claude-box-setup end' "$(newlog "$D4P")" 2>/dev/null && break; sleep 0.1; done
  } | SHELL=$(type -P bash) LOGH_DIAG=$TMP/l4p.diag timeout 60 "$SCRIPT_BIN" -q -e -c "bash '$TMP/logh.sh' '$D4P' sleep" /dev/null >"$TMP/l4p.term" 2>&1
  rcp=$?; F4P=$(newlog "$D4P")
  tr -d '\r' <"$TMP/l4p.term" >"$TMP/l4p.term.lf"
  { echo "script rc=$rcp"; echo "--- pty output ($TMP/l4p.term, CR removed):"; cat "$TMP/l4p.term.lf"; echo "--- log ($F4P):"; cat "$F4P" 2>/dev/null; } >>"$TMP/l4p.diag"
  check "17 log: Ctrl-C on a pty (script, ^C typed) -> rc 130, on_signal ran, '✗ interrupted' and the hook logged, last line 'ABORT 130', the pty got the messages" "$TMP/l4p.diag" eval \
    "[[ \$rcp == 130 ]] && grep -qx 'stand-in: on_signal ran' '$TMP/l4p.diag' && has '$F4P' '✗ interrupted' && has '$F4P' 'hook ran' && hasnt '$F4P' 'not reached' \
     && tail -1 '$F4P' | grep -qE '^$ISO claude-box-setup end, [0-9]+ s, ABORT 130\$' && has '$TMP/l4p.term.lf' '✗ interrupted' && has '$TMP/l4p.term.lf' 'hook ran'"
else
  echo "SKIP 17 log: Ctrl-C on a pty – no util-linux script(1) in PATH (${SCRIPT_BIN:-not found}); the group-signal cases above still ran"
fi

# 5c2. device-only run with the log: the tail of setup (section 3) behind log_start
mkparent "$TMP/l13"; D13=$TMP/l13/var/log/claude-box
tailrun 1 0 >/dev/null 2>&1   # (re)writes $TMP/tailrun.sh for devices_only=1
{ echo 'set -euo pipefail'; echo "PATH='$TMP/stub':\$PATH"; cat "$TMP/log.sh"
  echo 'trap on_signal INT TERM HUP'
  echo "LOG_DIR='$D13' self_path='$TMP/logh.sh'; exit_hooks=()"
  echo 'log_start --usb-serial 10c4:ea60:X1'
  sed 1d "$TMP/tailrun.sh"; } >"$TMP/devlog.sh"
rm -f "$TMP/tail.log"
TMPDIR=$TMP bash "$TMP/devlog.sh" >"$TMP/l13.term" 2>&1; rc=$?; F13=$(newlog "$D13")
check "17 log: device-only run -> rc 0, no podman call, terminal ends with the devices-only line and 'log: <path>'" "$TMP/l13.term" eval \
  "[[ \$rc == 0 && ! -e '$TMP/tail.log' && \$(cat '$TMP/l13.term') == \$'  devices only – proxy, base and plugin images unchanged (base image built 2026-12-20 10:11:12 +0000 UTC; rebuild: sudo claude-box-setup)\nStart with: claude-box-start\nlog: $F13' ]]"
check "17 log: device-only run -> logged, last line done" "$F13" eval \
  "has '$F13' '  devices only – proxy, base and plugin images unchanged' && tail -1 '$F13' | grep -q ', done\$' && head -1 '$F13' | grep -q 'options: --usb-serial 10c4:ea60:X1\$'"

# 5d. the terminal side goes away early ('| head -1'): tee -p keeps logging, setup is not killed
mkparent "$TMP/l5"; D5=$TMP/l5/var/log/claude-box
bash "$TMP/logh.sh" "$D5" many 2>&1 | head -1 >"$TMP/l5.term"; rc=${PIPESTATUS[0]}; F5=$(newlog "$D5")
check "17 log: closed terminal pipe -> setup runs to the end (rc 0), the log has everything" "$F5" eval \
  "[[ \$rc == 0 ]] && grep -qx 'line 2000' '$F5' && grep -qx 'after many' '$F5' && tail -1 '$F5' | grep -q ', done\$'"

# 5e. retention: 25 old logs + the new one -> the newest 20 stay; other names, symlinks untouched
mkparent "$TMP/l6"; D6=$TMP/l6/var/log/claude-box; mkdir -m 750 "$D6"
for d in $(seq -w 1 25); do : >"$D6/setup-202601$d-000000.log"; done
: >"$D6/setup-keep.txt"; : >"$D6/notes.log"; : >"$D6/setup-2026-01-01.log"; : >"$D6/setup-20250101-000000.log.bak"
echo victim >"$TMP/victim"; ln -s "$TMP/victim" "$D6/setup-20000101-000000.log"
bash "$TMP/logh.sh" "$D6" ok >"$TMP/l6.term" 2>&1; rc=$?
kept() { find "$D6" -maxdepth 1 -type f -regextype posix-extended -regex ".*/setup-[0-9]{8}-[0-9]{6}\.log" | wc -l; }
check "17 retention: 20 logs kept (the new one and the 19 newest old ones), the 6 oldest removed" "$TMP/l6.term" eval \
  "[[ \$rc == 0 && \$(kept) == 20 && ! -e '$D6/setup-20260106-000000.log' && -e '$D6/setup-20260107-000000.log' \
     && -e '$D6/setup-20260125-000000.log' ]] && tail -1 '$(newlog "$D6")' | grep -q ', done\$'"
check "17 retention: other names and a symlink with a log name are untouched (target intact)" - eval \
  "[[ -e '$D6/setup-keep.txt' && -e '$D6/notes.log' && -e '$D6/setup-2026-01-01.log' && -e '$D6/setup-20250101-000000.log.bak' \
     && -L '$D6/setup-20000101-000000.log' && \$(cat '$TMP/victim') == victim ]]"

# 5e2. future-dated logs (clock stepped back, G5 Bishop.6/S-opus.5): 25 logs named after the run's own
# time -> the folder is pruned BEFORE the new file is created, so the current log survives, with line 1, 0600
mkparent "$TMP/l15"; D15=$TMP/l15/var/log/claude-box; mkdir -m 750 "$D15"
for d in $(seq -w 1 25); do : >"$D15/setup-209912$d-000000.log"; done
bash "$TMP/logh.sh" "$D15" ok >"$TMP/l15.term" 2>&1; rc=$?
F15=$(sed -n 's/^log: //p' "$TMP/l15.term")
check "17 retention: 25 future-dated logs -> the current log survives (line 1, mode 600, last line), 20 in all" "$TMP/l15.term" eval \
  "[[ \$rc == 0 && -f '$F15' && \$('$REAL_STAT' -c %a '$F15') == 600 && \$(logs '$D15' | wc -l) == 20 ]] \
   && head -1 '$F15' | grep -q ' claude-box-setup start, sha256 ' && tail -1 '$F15' | grep -q ', done\$' \
   && [[ ! -e '$D15/setup-20991201-000000.log' && -e '$D15/setup-20991207-000000.log' ]]"

# 5e3. the folder is swapped DURING the run (G5 Franks@opus.1, Bishop.1, R-sonnet.2: a group-writable
# parent lets that group rename it): the old folder is moved away and a symlink to another folder put
# in its place -> nothing lands in the symlink's target; the rest of the run and the last line go to
# the file that was created (it is written through its fd, never reopened by path)
mkparent "$TMP/l16"; D16=$TMP/l16/var/log/claude-box; mkdir -m 750 "$TMP/l16/elsewhere"; rm -f "$TMP/go"
bash "$TMP/logh.sh" "$D16" wait >"$TMP/l16.term" 2>&1 &
cpid=$!
for _ in $(seq 50); do [[ -n $(logs "$D16") ]] && grep -q 'err line' "$(newlog "$D16")" 2>/dev/null && break; sleep 0.1; done
n16=$(logs "$D16"); mv "$D16" "$D16.old"; ln -s "$TMP/l16/elsewhere" "$D16"; touch "$TMP/go"
wait "$cpid"; rc=$?
check "17 swap: folder swapped for a symlink during the run -> nothing in the target, the moved file has the rest and the last line" "$TMP/l16.term" eval \
  "[[ \$rc == 0 && -n '$n16' && -z \$(ls -A '$TMP/l16/elsewhere') ]] && grep -qx 'after the swap' '$D16.old/$n16' \
   && tail -1 '$D16.old/$n16' | grep -q ', done\$' && [[ \$('$REAL_STAT' -c %a '$D16.old/$n16') == 600 ]]"
rm -f "$TMP/go"
# swaps between the path check and the folder fd: log_dir_open checks the HELD folder
# dopen KIND – log_dir_ok on a good folder, then KIND replaces it, then log_dir_open (rc printed)
dopen() {
  local b=$TMP/l17-$1; mkparent "$b"; mkdir -m 750 "$b/other"
  ( PATH=$TMP/stub:$PATH; source "$TMP/log.sh"; LOG_DIR=$b/var/log/claude-box
    log_dir_ok || { echo "log_dir_ok failed"; exit 9; }
    mv "$LOG_DIR" "$LOG_DIR.old"
    case $1 in
      symlink) ln -s "$b/other" "$LOG_DIR" ;;
      foreign) mkdir -m 770 "$LOG_DIR"; chmod 770 "$LOG_DIR" ;;
      fifo)    mkfifo "$LOG_DIR" ;;
      same)    mv "$LOG_DIR.old" "$LOG_DIR" ;;
    esac
    timeout 5 bash -c 'source "$1"; LOG_DIR=$2; log_dir_open' _ "$TMP/log.sh" "$LOG_DIR"; echo "rc=$?" ) >"$TMP/dopen.out" 2>&1
}
for k in symlink foreign fifo; do
  dopen "$k"
  check "17 swap: folder replaced by a $k between the check and the open -> log_dir_open refuses (no hang)" "$TMP/dopen.out" \
    eval "grep -qx 'rc=1' '$TMP/dopen.out'"
done
dopen same
check "17 swap: control – the same folder -> log_dir_open accepts it" "$TMP/dopen.out" eval "grep -qx 'rc=0' '$TMP/dopen.out'"
# a created file that fails the check (here: not root's – no stat stub) is removed again, no stub left
mkparent "$TMP/l18"; D18=$TMP/l18/var/log/claude-box; mkdir -m 750 "$D18"
( source "$TMP/log.sh"; exec {log_dfd}<"$D18"; log_create "/proc/self/fd/$log_dfd/setup-20260101-000000.log"; echo "rc=$? fd=${log_fd:-none}" ) >"$TMP/l18.out" 2>&1
check "17 create: a new file that fails the owner/mode check -> rc 1, removed again, no fd kept" "$TMP/l18.out" eval \
  "grep -qx 'rc=1 fd=none' '$TMP/l18.out' && [[ -z \$(ls -A '$D18') ]]"

# 5f. refused folders: nothing is written, setup aborts before its first output
refused() {  # refused NAME DIR
  bash "$TMP/logh.sh" "$2" ok >"$TMP/r.term" 2>&1; rc=$?
  check "17 refused: $1 -> abort, no log, no further output" "$TMP/r.term" eval \
    "[[ \$rc == 1 ]] && has '$TMP/r.term' 'the log folder $2 is not a real folder owned by root' && hasnt '$TMP/r.term' 'out line' && hasnt '$TMP/r.term' 'hook ran'"
}
mkparent "$TMP/l7"; mkdir -m 750 "$TMP/l7/real"; ln -s "$TMP/l7/real" "$TMP/l7/var/log/claude-box"
refused "symlinked log folder" "$TMP/l7/var/log/claude-box"
check "17 refused: nothing written into the symlink's target" - eval "[[ -z \$(ls -A '$TMP/l7/real') ]]"
mkparent "$TMP/l8"; mkdir -m 770 "$TMP/l8/var/log/claude-box"; chmod 770 "$TMP/l8/var/log/claude-box"
refused "group-writable log folder" "$TMP/l8/var/log/claude-box"
mkparent "$TMP/l9"; : >"$TMP/l9/var/log/claude-box"
refused "a file instead of the folder" "$TMP/l9/var/log/claude-box"
mkparent "$TMP/l10"; chmod 777 "$TMP/l10/var/log"; mkdir -m 750 "$TMP/l10/var/log/claude-box"
refused "world-writable parent" "$TMP/l10/var/log/claude-box"
mkparent "$TMP/l11"; ln -s "$TMP/l11/var/log" "$TMP/l11/linklog"; mkdir -m 750 "$TMP/l11/var/log/claude-box"
refused "parent is a symlink" "$TMP/l11/linklog/claude-box"

# 5f2. the log cannot be created or written (D-85 Q2): setup warns and runs on WITHOUT a log, the
# terminal's last line is 'run not logged: <reason>'; an unsafe folder still aborts (5f). Test-only
# means: a folder (or parent) without write permission stands in for a read-only or full /var/log
# (the create fails: EACCES instead of EROFS/ENOSPC – the same path in setup), and 'ulimit -f'
# with SIGXFSZ ignored makes writes to the file fail (EFBIG instead of ENOSPC).
unlogged() {  # unlogged NAME TERM DIR – rc 0, warning, the run itself and the hooks went on, the last line
  check "17 no log: $1 -> warning, run goes on (rc 0, output, hook), last line 'run not logged: …'" "$2" eval \
    "[[ \$rc == 0 ]] && grep -q '^! Warning: run log: .* – setup goes on WITHOUT a run log\$' '$2' && has '$2' 'out line' \
     && has '$2' 'hook ran' && tail -1 '$2' | grep -q '^run not logged: ' && ! grep -q '^log: ' '$2' && [[ -z \$(logs '$3') ]]"
}
mkparent "$TMP/l19"; D19=$TMP/l19/var/log/claude-box; chmod 555 "$TMP/l19/var/log"
bash "$TMP/logh.sh" "$D19" ok >"$TMP/l19.term" 2>&1; rc=$?
unlogged "folder missing and not creatable" "$TMP/l19.term" "$D19"
check "17 no log: the reason names the folder and the error" "$TMP/l19.term" eval \
  "[[ \$(tail -1 '$TMP/l19.term') == 'run not logged: cannot create $D19 (Permission denied)' && ! -e '$D19' ]]"
chmod 755 "$TMP/l19/var/log"
mkparent "$TMP/l20"; D20=$TMP/l20/var/log/claude-box; mkdir -m 550 "$D20"
bash "$TMP/logh.sh" "$D20" ok >"$TMP/l20.term" 2>&1; rc=$?
unlogged "file not creatable in the folder" "$TMP/l20.term" "$D20"
check "17 no log: the reason names the file and the error; the folder stays empty" "$TMP/l20.term" eval \
  "tail -1 '$TMP/l20.term' | grep -qE '^run not logged: cannot create $D20/setup-[0-9]{8}-[0-9]{6}\\.log \\(Permission denied\\)\$' && [[ -z \$(ls -A '$D20') ]]"
chmod 750 "$D20"
mkparent "$TMP/l21"; D21=$TMP/l21/var/log/claude-box
bash -c 'ulimit -f 0; trap "" XFSZ; exec bash "$@"' _ "$TMP/logh.sh" "$D21" ok 2>&1 | cat >"$TMP/l21.term"; rc=${PIPESTATUS[0]}
unlogged "line 1 cannot be written" "$TMP/l21.term" "$D21"
check "17 no log: line 1 failed -> the file is removed again (no empty stub), reason 'cannot write'" "$TMP/l21.term" eval \
  "tail -1 '$TMP/l21.term' | grep -qE '^run not logged: cannot write $D21/setup-[0-9]{8}-[0-9]{6}\\.log \\(File too large\\)\$' && [[ -z \$(ls -A '$D21') ]]"
# the disk runs full DURING the run: the run goes on, the terminal gets everything, the last line says INCOMPLETE
mkparent "$TMP/l22"; D22=$TMP/l22/var/log/claude-box
bash -c 'ulimit -f 1; trap "" XFSZ; exec bash "$@"' _ "$TMP/logh.sh" "$D22" many 2>&1 | cat >"$TMP/l22.term"; rc=${PIPESTATUS[0]}
F22=$(newlog "$D22")
check "17 no log: disk full mid-run -> rc 0, terminal complete, 'log: <path> – INCOMPLETE …' last" "$TMP/l22.term" eval \
  "[[ \$rc == 0 ]] && grep -qx 'line 2000' '$TMP/l22.term' && grep -qx 'after many' '$TMP/l22.term' \
   && [[ \$(tail -1 '$TMP/l22.term') == 'log: $F22 – INCOMPLETE: its last line could not be written (File too large); tee exited with status 1 – tee reported a write error (log or terminal) during the run (a gap in the log possible)' ]] \
   && head -1 '$F22' | grep -q ' claude-box-setup start, sha256 '"
# tee fails mid-run and space "comes back" (G5 Franks@opus.2): a tee stub that behaves like GNU tee
# after a failed write (reports it, stops writing the file, keeps the terminal, exits 1 at EOF);
# setup's own last line then succeeds – the terminal must still say INCOMPLETE
REAL_TEE=$(command -v tee); mkdir -p "$TMP/teefail"
cat >"$TMP/teefail/tee" <<EOF
#!/bin/bash
f=\${@: -1}
[[ \$f == /dev/null ]] && exec '$REAL_TEE' "\$@"
n=0
while IFS= read -r l; do printf '%s\\n' "\$l"; if (( n++ < 2 )); then printf '%s\\n' "\$l" >>"\$f"; elif (( n == 4 )); then echo "tee: \$f: No space left on device" >&2; fi; done
exit 1
EOF
chmod 755 "$TMP/teefail/tee"
mkparent "$TMP/l25"; D25=$TMP/l25/var/log/claude-box
TEESTUB=$TMP/teefail bash "$TMP/logh.sh" "$D25" many 2>&1 | cat >"$TMP/l25.term"; rc=${PIPESTATUS[0]}
F25=$(newlog "$D25")
check "17 log: tee fails mid-run, the last line written (space back) -> 'INCOMPLETE: tee exited with status 1 …' last, rc 0" "$TMP/l25.term" eval \
  "[[ \$rc == 0 ]] && grep -qx 'after many' '$TMP/l25.term' && tail -1 '$F25' | grep -q ' claude-box-setup end, .* done – INCOMPLETE: tee exited with status 1 – tee reported a write error (log or terminal) during the run (a gap in the log possible)\$' \
   && ! grep -qx 'line 2000' '$F25' \
   && [[ \$(tail -1 '$TMP/l25.term') == 'log: $F25 – INCOMPLETE: tee exited with status 1 – tee reported a write error (log or terminal) during the run (a gap in the log possible)' ]]"
# BO-12 item 6 (G6 Bishop B.2(c)): tee's status 127 ('wait' cannot tell) is INCOMPLETE, not clean;
# the reason is in the file's last line too (B.2(a)). Stub: the real tee, then exit 127 (not for the
# 'tee -p … /dev/null' probe).
mkdir -p "$TMP/tee127"
printf '#!/bin/bash\n%q "$@"; r=$?\n[[ ${@: -1} == /dev/null ]] && exit $r\nexit 127\n' "$REAL_TEE" >"$TMP/tee127/tee"; chmod 755 "$TMP/tee127/tee"
mkparent "$TMP/l27"; D27=$TMP/l27/var/log/claude-box
TEESTUB=$TMP/tee127 bash "$TMP/logh.sh" "$D27" many 2>&1 | cat >"$TMP/l27.term"; rc=${PIPESTATUS[0]}
F27=$(newlog "$D27")
check "17 log (BO-12 item 6): tee status 127 -> 'INCOMPLETE: tee status unknown …' on the terminal and in the file's last line, rc 0" "$TMP/l27.term" eval \
  "[[ \$rc == 0 && -n '$F27' ]] && [[ \$(tail -1 '$TMP/l27.term') == 'log: $F27 – INCOMPLETE: tee status unknown (wait returned 127) – a gap in the log cannot be ruled out' ]] \
   && tail -1 '$F27' | grep -q ' claude-box-setup end, .* done – INCOMPLETE: tee status unknown (wait returned 127) – a gap in the log cannot be ruled out\$'"
check "17 log (BO-12 item 6) control: a clean run's file ends with '… done' (no INCOMPLETE)" "$TMP/l1b.term" eval \
  "f=\$(tail -1 '$TMP/l1b.term' | sed 's/^log: //'); [[ -f \$f ]] && tail -1 \"\$f\" | grep -q ' claude-box-setup end, .* done\$'"
# a child still holding tee's pipe after the 5 s wait -> INCOMPLETE (later output may be missing)
mkparent "$TMP/l26"; D26=$TMP/l26/var/log/claude-box
bash "$TMP/logh.sh" "$D26" linger 2>&1 | cat >"$TMP/l26.term"; rc=${PIPESTATUS[0]}
F26=$(newlog "$D26")
check "17 log: tee still running after the wait -> 'INCOMPLETE: tee still running after 5 s …' last, rc 0" "$TMP/l26.term" eval \
  "[[ \$rc == 0 ]] && grep -qF 'log: $F26 – INCOMPLETE: tee still running after 5 s (a child holds its pipe) – later output may be missing' '$TMP/l26.term'"
check "17 log: control – a plain successful run ends with exactly 'log: <path>'" "$TMP/l1b.term" eval \
  "tail -1 '$TMP/l1b.term' | grep -qxE 'log: .*/setup-[0-9]{8}-[0-9]{6}\\.log'"
# a device-only '--usb-dfu off' still completes when the log folder cannot be written (D-opus.4)
mkparent "$TMP/l23"; D23=$TMP/l23/var/log/claude-box; mkdir -m 550 "$D23"
sed -e "s#^LOG_DIR='[^']*' #LOG_DIR='$D23' #" -e 's/^log_start --usb-serial 10c4:ea60:X1$/log_start --usb-dfu off/' "$TMP/devlog.sh" >"$TMP/devlog23.sh"
grep -qx 'log_start --usb-dfu off' "$TMP/devlog23.sh" && grep -qF "LOG_DIR='$D23' " "$TMP/devlog23.sh" || { echo "FAIL extract: devlog23 rewrite"; exit 1; }
rm -f "$TMP/tail.log"
TMPDIR=$TMP bash "$TMP/devlog23.sh" >"$TMP/l23.term" 2>&1; rc=$?
check "17 no log: device-only --usb-dfu off with an unwritable log folder -> completes (rc 0), devices-only line, 'run not logged'" "$TMP/l23.term" eval \
  "[[ \$rc == 0 && ! -e '$TMP/tail.log' ]] && has '$TMP/l23.term' '  devices only – proxy, base and plugin images unchanged' \
   && grep -q '^! Warning: run log: cannot create ' '$TMP/l23.term' && tail -1 '$TMP/l23.term' | grep -q '^run not logged: cannot create ' && [[ -z \$(ls -A '$D23') ]]"
chmod 750 "$D23"

# 5g. step_ts format
mkparent "$TMP/l12"; D12=$TMP/l12/var/log/claude-box
bash "$TMP/logh.sh" "$D12" ts >"$TMP/l12.term" 2>&1
check "17 step_ts: '  [HH:MM:SS] text' on the terminal and in the log" "$TMP/l12.term" eval \
  "grep -qE \"^  \\[[0-9]{2}:[0-9]{2}:[0-9]{2}\\] 'p': sys build start\$\" '$TMP/l12.term' && grep -qE \"^  \\[[0-9:]{8}\\] 'p': sys build start\$\" '$(newlog "$D12")'"

# 5h. the saved terminal fds ({log_out}, {log_err}) are not handed to tee, as_claude's programs
# or the lock probe (a lingering child then holds at most tee's pipe, never a second terminal copy)
mkparent "$TMP/l14"; D14=$TMP/l14/var/log/claude-box
bash "$TMP/logh.sh" "$D14" fds >"$TMP/l14.term" 2>&1; rc=$?
read -r lo le <"$TMP/logfds" 2>/dev/null || lo="" le=""
check "17 fds: tee holds neither saved terminal fd" "$TMP/teefds" eval \
  "[[ \$rc == 0 && \$lo =~ ^[0-9]+\$ && \$le =~ ^[0-9]+\$ ]] && ! grep -qxE \"\$lo|\$le\" '$TMP/teefds' && grep -qx 1 '$TMP/teefds'"
{ extract "$SETUP" as_claude; extract "$SETUP" log_fds_close; } >"$TMP/asc.sh"
grep -q '^log_fds_close() {' "$TMP/asc.sh" && grep -q '^as_claude() {' "$TMP/asc.sh" || { echo "FAIL extract: as_claude/log_fds_close"; exit 1; }
mkdir -p "$TMP/stub2"; printf '#!/bin/bash
ls -1 /proc/$$/fd
' >"$TMP/stub2/sudo"; chmod 755 "$TMP/stub2/sudo"
# shellcheck disable=SC1090
( PATH=$TMP/stub2:$PATH; source "$TMP/asc.sh"; U=$(id -un); exec {log_out}>&1 {log_err}>&2
  echo "$log_out $log_err" >"$TMP/asfds.n"; as_claude podman x ) >"$TMP/asfds" 2>&1; rc=$?
read -r lo le <"$TMP/asfds.n"
check "17 fds: as_claude's program gets stdout/stderr but not the saved terminal fds" "$TMP/asfds" eval \
  "[[ \$rc == 0 ]] && ! grep -qxE '$lo|$le' '$TMP/asfds' && grep -qx 1 '$TMP/asfds' && grep -qx 2 '$TMP/asfds'"
# shellcheck disable=SC1090
( PATH=$TMP/stub2:$PATH; source "$TMP/asc.sh"; U=$(id -un); unset log_out log_err; as_claude podman x ) >"$TMP/asfds2" 2>&1; rc=$?
check "17 fds: as_claude before log_start (no saved fds) works unchanged" "$TMP/asfds2" eval "[[ \$rc == 0 ]] && grep -qx 1 '$TMP/asfds2' && hasnt '$TMP/asfds2' 'ambiguous'"
check "17 fds: the serial-lock probe (setpriv/runuser) closes them too" - eval \
  "[[ \$(grep -cE 'lock_state=\\\$\\(log_fds_close; (setpriv|runuser) ' '$SETUP') == 2 ]]"

# ---- 6. wiring of the log (grep level)
l_root=$(line "$SETUP" '  || abort "Please run as a normal user like this: sudo $self_path"')
l_ls=$(line "$SETUP" 'log_start "$@"')
l_opt=$(line "$SETUP" 'build_flags=()')
l_lock=$(line "$SETUP" 'exec 9> /run/claude-box-setup.lock')
echo "     | lines: root-check=$l_root log_start=$l_ls options=$l_opt lock=$l_lock"
check "17 wiring: log_start right after the root check, before the options and the lock (tee holds no lock fd)" - \
  eval "[[ -n $l_root && -n $l_ls && -n $l_opt && -n $l_lock ]] && (( l_ls == l_root + 3 && l_ls < l_opt && l_opt < l_lock ))"
check "17 wiring: the only EXIT trap of setup itself is on_exit_all, set in log_start and log_unlogged (facts script's own trap aside)" - eval \
  "[[ \$(grep -E '(^|[;&|[:space:]])trap .*EXIT' '$SETUP' | grep -v '^[[:space:]]*#' | grep -vF 'podman image unmount') == \$'  trap on_exit_all EXIT\n  trap on_exit_all EXIT' ]] \
   && extract '$SETUP' log_start | grep -qx '  trap on_exit_all EXIT' && extract '$SETUP' log_unlogged | grep -qx '  trap on_exit_all EXIT'"
check "17 wiring: on_exit runs as an EXIT hook, show_updates' temp file too" - eval \
  "grep -qx 'exit_hooks+=(on_exit) .*' '$SETUP' && grep -qF 'su=\$(mktemp); exit_hooks+=(show_updates_cleanup)' '$SETUP'"
ts_order() {
  local prev=0 n t
  for t in "sys build start" "bodies build start" "final build start" "image checks start" "verify start" "recorded"; do
    n=$(grep -nxF "  step_ts \"'\$proj': $t\"" "$SETUP" | cut -d: -f1)
    [[ $n =~ ^[0-9]+$ ]] && (( n > prev )) || { echo "step_ts '$t': line '${n}' after $prev"; return 1; }
    prev=$n
  done
  (( prev < $(line "$SETUP" 'unmap_projects') ))
}
check "17 wiring: step-7 timestamps (sys, bodies, final, image checks, verify, recorded) in this order in the loop" - ts_order
check "17 wiring: each step_ts sits right before its sub-step" - eval \
  "grep -A1 -xF \"  step_ts \\\"'\\\$proj': sys build start\\\"\" '$SETUP' | grep -qF 'podman_build \"\$psys\"' \
   && grep -A1 -xF \"  step_ts \\\"'\\\$proj': bodies build start\\\"\" '$SETUP' | grep -qF 'podman_build \"\$pbod\"' \
   && grep -A1 -xF \"  step_ts \\\"'\\\$proj': final build start\\\"\" '$SETUP' | grep -qF 'podman_build \"\$pnew\"' \
   && grep -B1 -xF \"  step_ts \\\"'\\\$proj': recorded\\\"\" '$SETUP' | grep -qx '  plugin_go_live'"

# ---- 4/4d isolation probes (W3, A6, G2 R-sonnet.4): "claude must NOT read or enter X" is decided by
# real operations (ls), not only by coreutils' test, which gave false negatives on an ACL-only folder
# (D-20). sudo is stubbed: it drops '-u USER' and runs the program through env as you (so 'test' is a
# program found on PATH, as under the real sudo – not bash's builtin). You own the folders, so the
# owner bits decide. NOT covered: real ACLs and sudo (host, W1), another ls than the box's.
extract "$SETUP" can_access_as >"$TMP/caa.sh"; extract "$SETUP" check_4d >"$TMP/c4d.sh"; extract "$SETUP" check_4_home >"$TMP/c4h.sh"
extract "$SETUP" log_fds_close >"$TMP/lfc.sh"
# the runtime control (D-81 (4)), TEST ONLY rewritten: its temp folder goes below $TMP, and the
# root-only folder gets mode 000 (the test user owns it – mode 700 would give it access; 000 is
# what "root's, 700" is for '$U' on the host)
{ extract "$SETUP" access_probe_cleanup; extract "$SETUP" access_probe_check; extract "$SETUP" test_version; } \
  | sed -e "s#mktemp -d /tmp/claude-box-probe#mktemp -d $TMP/claude-box-probe#" \
        -e 's#^  mkdir -m 700 -- "$access_probe_dir/own" "$access_probe_dir/root"$#  mkdir -m 700 -- "$access_probe_dir/own"; mkdir -m 000 -- "$access_probe_dir/root"#' >"$TMP/apc.sh"
check "4 isolation: can_access_as, check_4d, check_4_home, access_probe_check extracted (control rewrite applied)" - eval \
  "[[ -s $TMP/caa.sh && -s $TMP/c4d.sh && -s $TMP/c4h.sh ]] && grep -qF 'mkdir -m 000 -- \"\$access_probe_dir/root\"' '$TMP/apc.sh' && grep -qF 'mktemp -d $TMP/claude-box-probe' '$TMP/apc.sh'"
mkdir -p "$TMP/notest"; printf '#!/bin/sh\nexit 1\n' >"$TMP/notest/test"; chmod 755 "$TMP/notest/test"
# LS=deny|allow: a stub ls that always gives rc 2 (denied) or 0, whatever the folder (a host whose ls
# does not mean what setup assumes); SUDO1=PREFIX: sudo -u fails with rc 1 (no program run) for paths starting with PREFIX
mkdir -p "$TMP/lsdeny" "$TMP/lsallow"
printf '#!/bin/sh\nexit 2\n' >"$TMP/lsdeny/ls"; printf '#!/bin/sh\nexit 0\n' >"$TMP/lsallow/ls"; chmod 755 "$TMP/lsdeny/ls" "$TMP/lsallow/ls"
iso() {  # iso NOTEST FUNC ARG… – runs FUNC with the stubs; NOTEST=1: 'test' always answers no (D-20)
  local nt=$1; shift
  ( source "$TMP/abort.sh"; source "$TMP/lfc.sh"; source "$TMP/caa.sh"; source "$TMP/c4d.sh"; source "$TMP/c4h.sh"; source "$TMP/apc.sh"
    exit_hooks=() access_probe_ok=0 access_probe_dir="" caa_why=""
    # LOGFDS=1: the run log's fds are open as after log_start; the stub lists the fds its child sees
    if [[ -n ${LOGFDS:-} ]]; then exec {log_out}>&1 {log_err}>&2 {log_fd}>>"$TMP/lfd.log"; echo "$log_out $log_err $log_fd" >"$TMP/lfd.n"; fi
    sudo() { [[ $1 == -u ]] && shift 2
             [[ -z ${LOGFDS:-} ]] || ls -1 /proc/self/fd >>"$TMP/lfd.seen"
             if [[ -n ${SUDO1:-} && " $* " == *" $SUDO1"* ]]; then echo "sudo: stub failure" >&2; return 1; fi
             env "$@"; }
    U=$(id -un) SUDO_USER=$(id -un)
    (( nt )) && PATH=$TMP/notest:$PATH
    [[ ${LS:-} == deny ]] && PATH=$TMP/lsdeny:$PATH
    [[ ${LS:-} == allow ]] && PATH=$TMP/lsallow:$PATH
    "$@"; rc=$?; for h in "${exit_hooks[@]}"; do "$h"; done; exit $rc ) >"$TMP/iso.out" 2>&1
}
for m in 700 500 400 100 000; do mkdir -p "$TMP/iso$m"; chmod "$m" "$TMP/iso$m"; done
for m in 700 500 400 100; do
  iso 0 can_access_as x "$TMP/iso$m"; r0=$?
  iso 1 can_access_as x "$TMP/iso$m"; r1=$?
  check "4 isolation: mode $m -> access found (real test: rc $r0; test always 'no': rc $r1)" - eval "(( r0 == 0 && r1 == 0 ))"
done
iso 0 can_access_as x "$TMP/iso000"; r0=$?; iso 1 can_access_as x "$TMP/iso000"; r1=$?
check "4 isolation: mode 000 -> no access (rc 1 both ways)" - eval "(( r0 == 1 && r1 == 1 ))"
# the stub really reproduces the false negative: the test probes alone say "no" for a 700 folder
( PATH=$TMP/notest:$PATH; env test -r "$TMP/iso700" || env test -x "$TMP/iso700" ); rnt=$?
check "4 isolation: control – with the stub, 'test -r || test -x' says no for a folder you can list (the D-20 case)" - eval "(( rnt != 0 ))"
iso1d() { local d=$1; ( REVIEWED_ROOT=$d; iso 1 check_4d ); }
iso1d "$TMP/iso700"; rc=$?
check "4d isolation: reviewed folder you can list, test says no -> abort 'can read or enter'" "$TMP/iso.out" eval \
  "(( rc != 0 )) && grep -qF \"4d ✗ ABORT: '\$(id -un)' can read or enter $TMP/iso700\" '$TMP/iso.out'"
iso1d "$TMP/iso000"; rc=$?
check "4d isolation: reviewed folder mode 000 -> passes" "$TMP/iso.out" eval "(( rc == 0 )) && [[ ! -s $TMP/iso.out ]]"
iso 1 check_4_home "$TMP/iso500"; rc=$?
check "4 isolation: home you can enter, test says no -> abort with both fixes" "$TMP/iso.out" eval \
  "(( rc != 0 )) && grep -qF \"can read or enter $TMP/iso500\" '$TMP/iso.out' && grep -qF 'undo: chmod 500' '$TMP/iso.out'"
iso 1 check_4_home "$TMP/iso000"; rc=$?
check "4 isolation: home mode 000 -> passes" "$TMP/iso.out" eval "(( rc == 0 ))"
check "4 wiring: both sites use can_access_as; test -r/-x only inside it" - eval \
  "grep -qF 'if can_access_as \"\$U\" \"\$REVIEWED_ROOT\"; then' '$TMP/c4d.sh' && grep -qF 'if can_access_as \"\$U\" \"\$home\"; then' '$TMP/c4h.sh' \
   && grep -qxF 'check_4_home \"\$home\"' '$SETUP' && [[ \$(grep -c 'sudo -u \"\$[a-zA-Z_]*\" test -[rx]' '$SETUP') == 1 ]] && grep -qF 'test -r \"\$d\" || sudo -u \"\$u\" test -x \"\$d\"' '$TMP/caa.sh'"
# the runtime control (D-81 (4), G5 Franks@sonnet.1): on this box it passes (the checks above ran
# with it); an ls that says "denied" for everything, or "ok" for everything, is caught before any
# answer counts – abort "unreliable" with the versions, for check_4d and check_4_home alike
iso 1 access_probe_check; rc=$?
check "4 control: own 700 folder -> access, root-only folder -> none: passes, temp folder removed" "$TMP/iso.out" eval \
  "(( rc == 0 )) && [[ ! -s $TMP/iso.out && -z \$(ls -d $TMP/claude-box-probe.* 2>/dev/null) ]]"
LS=deny REVIEWED_ROOT=$TMP/iso700 iso 1 check_4d; rc=$?
check "4 control: ls always 'denied' (and test always no) -> 4d aborts 'unreliable', names the failed positive control, ls/test/sudo versions" "$TMP/iso.out" eval \
  "(( rc == 1 )) && has '$TMP/iso.out' 'the access probe is unreliable on this host' \
   && has '$TMP/iso.out' \"a folder of '\$(id -un)' (mode 700) gave NO access ('ls -A' and 'ls -d DIR/.' exit status 2, 'test -r'/'-x' false) – expected access\" \
   && grep -q '^    ls:   ' '$TMP/iso.out' && grep -q '^    test: ' '$TMP/iso.out' && grep -q '^    sudo: ' '$TMP/iso.out' \
   && grep -qE '^    test: /[^ ]*/test, (.*coreutils.*|\(no version\))\$' '$TMP/iso.out' \
   && hasnt '$TMP/iso.out' 'can read or enter' && [[ -z \$(ls -d $TMP/claude-box-probe.* 2>/dev/null) ]]"
# the "test:" line is never empty (GNU test has no --version): the path, and coreutils' version via
# '[' or '(no version)' – here once with a '[' that prints an error instead (no coreutils in it)
mkdir -p "$TMP/nobr"; printf '#!/bin/sh\necho "[: missing ]" >&2; exit 2\n' >"$TMP/nobr/["; chmod 755 "$TMP/nobr/["
tv1=$( source "$TMP/apc.sh"; test_version ); tv2=$( source "$TMP/apc.sh"; PATH=$TMP/nobr:$PATH; test_version )
check "4 control: test_version names test's path and a coreutils version, or '(no version)' for a '[' without one" - eval \
  "[[ \$tv1 =~ ^/[^\ ]*/test,\ .*coreutils && \$tv2 =~ ^/[^\ ]*/test,\ \\(no\ version\\)\$ ]]"
LS=allow iso 0 check_4_home "$TMP/iso000"; rc=$?
check "4 control: ls always 'ok' -> step 4 aborts 'unreliable' (root-only folder gave ACCESS, ls rc 0) instead of passing or blaming the home" "$TMP/iso.out" eval \
  "(( rc == 1 )) && has '$TMP/iso.out' 'the access probe is unreliable on this host' \
   && has '$TMP/iso.out' \"a root-only folder (mode 700) gave ACCESS ('ls -A' exit status 0) – expected none\" && hasnt '$TMP/iso.out' 'can read or enter'"
# sudo failing with rc 1 (G5 Franks@opus.9): for the probe folders it is caught by the control; for
# the checked folder alone it counts as access (fail closed) and the abort names the probe and its rc
SUDO1=$TMP/claude-box-probe iso 1 check_4_home "$TMP/iso000"; rc=$?
check "4 control: sudo rc 1 on the control folders -> 'unreliable'" "$TMP/iso.out" eval \
  "(( rc == 1 )) && has '$TMP/iso.out' 'the access probe is unreliable on this host'"
SUDO1=$TMP/iso000 REVIEWED_ROOT=$TMP/iso000 iso 1 check_4d; rc=$?
check "4 control: sudo rc 1 on the checked folder only -> 4d aborts (fail closed), text names 'ls -A' exit status 1" "$TMP/iso.out" eval \
  "(( rc == 1 )) && grep -qF \"can read or enter $TMP/iso000 (\" '$TMP/iso.out' && has '$TMP/iso.out' \"found by: 'ls -A' exit status 1)\""
iso 1 check_4_home "$TMP/iso500"; rc=$?
check "4 isolation: the 'can read or enter' text names the probe that found access and its exit status" "$TMP/iso.out" eval \
  "(( rc == 1 )) && has '$TMP/iso.out' \"found by: 'ls -A' exit status 0)\""
check "4 wiring: check_4d and check_4_home run access_probe_check after 'sudo -u true', before can_access_as" - eval \
  "grep -A1 -F 'commands cannot be run as' '$TMP/c4d.sh' | grep -qx '  access_probe_check' && grep -A1 -F 'commands cannot be run as' '$TMP/c4h.sh' | grep -qx '  access_probe_check'"
# the probes run as '$U' after log_start: none of them may get the run log's fds (G5 Franks@sonnet.3) –
# the 'sudo -u true' first, the control, and the checked folder (all four probes: 000 needs every one)
: >"$TMP/lfd.seen"; LOGFDS=1 iso 1 check_4_home "$TMP/iso000"; rc=$?
read -r lo le lf <"$TMP/lfd.n" 2>/dev/null || lo="" le="" lf=""
check "4 fds: the sudo -u probes of check_4_home (true, control, ls -A, ls -d, test -r/-x) get none of the log's fds" "$TMP/lfd.seen" eval \
  "(( rc == 0 )) && [[ \$lf =~ ^[0-9]+\$ && \$(grep -c . '$TMP/lfd.seen') -ge 4 ]] && grep -qx 1 '$TMP/lfd.seen' && ! grep -qxE \"\$lo|\$le|\$lf\" '$TMP/lfd.seen'"
: >"$TMP/lfd.seen"; LOGFDS=1 REVIEWED_ROOT=$TMP/iso000 iso 1 check_4d; rc=$?
read -r lo le lf <"$TMP/lfd.n" 2>/dev/null || lo="" le="" lf=""
check "4d fds: check_4d's sudo -u probes get none of the log's fds" "$TMP/lfd.seen" eval \
  "(( rc == 0 )) && [[ \$lf =~ ^[0-9]+\$ ]] && [[ -s '$TMP/lfd.seen' ]] && ! grep -qxE \"\$lo|\$le|\$lf\" '$TMP/lfd.seen'"
check "4 wiring: every 'sudo -u \"\$U\"/\"\$u\"' program call in setup runs after log_fds_close (as_claude's included)" - eval \
  "[[ -z \$(grep -nE 'sudo -u \"\\\$[uU]\"' '$SETUP' | grep -v '^[0-9]*: *#' | grep -vF 'log_fds_close') ]]"
for m in 700 500 400 100 000; do chmod 700 "$TMP/iso$m"; done   # so the EXIT trap can remove them

# ---- texts (BO-13 item 3, sev <= 2): the README/start/setup wording the G6 re-tests asked for
R=$HERE/../README.md START=$HERE/../claude-box-start
txt() { local n=$1; shift; check "texts (BO-13 item 3): $n" - "$@"; }
txt "'Going back to main' names main 8345406 and says to re-check if main changes (R-opus.1, S-opus.4)" eval \
  "grep -qF 'main 8345406' '$R' && grep -qF 'change after 8345406, re-check each point against them' '$R' && ! grep -qF 'main 76dbdac, read in the box' '$R'"
txt "the parse claims are dated to the 41e3811-era lines, the current lines not re-parsed (R-opus.2)" eval \
  "grep -qF 'Measured on Ubuntu (D-183) on the 41e3811-era lines' '$R' && grep -qF 'were not re-parsed (NOT host-measured, H5; G6' '$R' \
   && grep -qF 'on the 41e3811-era lines; the current ones' '$START'"
txt "the /root cleanup-glob explanation is marked NOT host-measured in README and start (R-opus.3)" eval \
  "grep -qF 'this explanation is NOT host-measured' '$R' && grep -qF \"nothing – and stops with \\\"no matches found\\\" in zsh; NOT host-measured\" '$START'"
txt "'within 10 s' notes the cold sudo prompt case (R-opus.4, Bishop N.2) and the user-side open (Bishop N.1)" eval \
  "grep -qF 'if sudo' '$R' && grep -qF 'asks for your password there' '$R' && grep -qF 'G6 R-opus.4, Bishop N.2' '$R' && grep -qF 'Bishop N.1)' '$R'"
txt "exit 125 carries the from-memory caveat (Todd T.6)" eval "grep -qF 'podman uses 125 for its own errors is from memory, not host-measured' '$R'"
txt "the first-install line's second reason is claude-box-review's symlink report (F.9-new.1)" eval \
  "grep -qF '\`claude-box-review\` reports committed symlinks (mode 120000)' '$R' && ! grep -qF 'the next setup run hashes the installed file into the build record' '$R'"
txt "tee's non-zero status reads 'tee reported a write error (log or terminal)' (Bishop N.3)" eval \
  "grep -qF 'tee reported a write error (log or terminal) during the run' '$SETUP' && ! grep -qF 'a write to the log failed during the run (gap)' '$SETUP'"
txt "devices_only_ok registers bctx_cleanup before the mktemp (F.2-RT)" eval \
  "grep -qF '  exit_hooks+=(bctx_cleanup); bctx=\$(mktemp -d)' '$SETUP' && ! grep -qF 'bctx=\$(mktemp -d); exit_hooks+=(bctx_cleanup)' '$SETUP'"
txt "README states what a revoke needs and the manual route with both rule files, both stored files, reload and trigger (S-opus.1, S-opus.2)" eval \
  "grep -qF 'What it still needs, exactly:' '$R' && grep -qF '**Manual route**' '$R' && grep -qF 'sudo rm -f /etc/udev/rules.d/71-claude-box-dfu.rules /etc/claude-box/usb-dfu' '$R' \
   && grep -qF 'sudo rm -f /etc/udev/rules.d/72-claude-box-serial.rules /etc/claude-box/usb-serial' '$R' && grep -qF 'sudo udevadm control --reload' '$R' && grep -qF 'sudo udevadm trigger' '$R' \
   && grep -qF \"run's lock stays until that run ends\" '$R' && ! grep -qF 'it checks root and that user \`claude\` exists' '$R'"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
