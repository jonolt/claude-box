#!/usr/bin/env bash
# =============================================================================
#  tests/setup-mock.sh – checks claude-box-setup's run control: the device-only run (item 16:
#  option detection, the installed-box check, the stop after step 6c). No root, no network, no
#  podman; writes only to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/setup-mock.sh      (exit 0 = all PASS)
#
#  Like the other mock tests, the code under test is cut out of setup (functions by name, two
#  top-level slices by their first/last line) and never copied here: the option parser (from
#  'build_flags=()' up to the --show-updates dispatch) and the tail of setup (from the
#  device-only stop after step 6c to the end of the file, i.e. the image builds and step 7) run
#  with stubs (as_claude logs its argv, podman_build logs and exits 99). NOT covered: steps 1–6c
#  themselves (they need root and udev), anything podman does.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)")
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
    set -- "$@"; source "$TMP/opts.sh"; echo "devices_only=$devices_only" )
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

# ---- 2. devices_only_ok: user, base image and proxy image must exist (as start checks them)
# dook USER_EXISTS MISSING_IMAGE – run devices_only_ok with stubs; the stub as_claude logs argv
dook() {
  local uexists=$1 miss=$2
  # shellcheck disable=SC1090
  ( set -euo pipefail; source "$TMP/abort.sh"; source "$TMP/dook.sh"
    U=claude IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy
    id() { (( uexists )); }
    as_claude() { echo "as_claude $*" >>"$TMP/dook.log"; [[ $* != "podman image exists $miss" ]]; }
    devices_only_ok; echo "OK" )
}
: >"$TMP/dook.log"; dook 1 none >"$TMP/d1" 2>&1; rc=$?
check "16 check: user + both images present -> passes, asks podman 'image exists' for both" "$TMP/d1" eval \
  "[[ \$rc == 0 ]] && has '$TMP/d1' OK && [[ \$(cat '$TMP/dook.log') == \$'as_claude podman image exists localhost/claude-box\nas_claude podman image exists localhost/claude-box-proxy' ]]"
: >"$TMP/dook.log"; dook 1 localhost/claude-box >"$TMP/d2" 2>&1; rc=$?
check "16 check: base image missing -> abort with the hint to run plain setup first" "$TMP/d2" eval \
  "[[ \$rc == 1 ]] && hasnt '$TMP/d2' OK && has '$TMP/d2' 'localhost/claude-box does not exist (first install?)' && has '$TMP/d2' 'run first: sudo claude-box-setup   (without options'"
: >"$TMP/dook.log"; dook 1 localhost/claude-box-proxy >"$TMP/d3" 2>&1; rc=$?
check "16 check: proxy image missing -> abort with the hint" "$TMP/d3" eval \
  "[[ \$rc == 1 ]] && hasnt '$TMP/d3' OK && has '$TMP/d3' 'localhost/claude-box-proxy does not exist' && has '$TMP/d3' 'run first: sudo claude-box-setup'"
: >"$TMP/dook.log"; dook 0 none >"$TMP/d4" 2>&1; rc=$?
check "16 check: user claude missing -> abort before podman is asked" "$TMP/d4" eval \
  "[[ \$rc == 1 ]] && has '$TMP/d4' \"user 'claude' does not exist yet (first install)\" && [[ ! -s '$TMP/dook.log' ]]"

# ---- 3. the tail of setup (image builds, step 7) with stubs
# tailrun DEVICES_ONLY PLUGINS_ONLY – stubs: as_claude/inspect_id/in_image log, podman_build logs and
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
podman_build() { echo "podman_build \$1" >>"\$LOG"; exit 99; }
inspect_id() { echo "inspect_id \$*" >>"\$LOG"; echo x; }
in_image() { echo "in_image \$*" >>"\$LOG"; }
base_ok() { return 0; }
root_policy() { return 0; }
stale_build_containers() { echo "stale_build_containers" >>"\$LOG"; exit 97; }
U=claude IMAGE=localhost/claude-box PROXY_IMAGE=localhost/claude-box-proxy ALPINE_REF=a DEBIAN_REF=d
NET_SUBNET=10.89.99.0/24 PROXY_IP=10.89.99.2 CONF='$TMP/conf' PROJECT_IMAGES='$TMP/conf/project-images'
PROJECT_PLUGINS='$TMP/conf/project-plugins' PROJECT_MANIFESTS='$TMP/conf/project-manifests'
build_flags=() PROJECTS=() tmp="" ctx="" snap="" pwork="" devices_only=$1 plugins_only=$2
declare -A proj_image=() PROJ_PLUGINS=()
EOF
    cat "$TMP/tail.sh"
  } >"$TMP/tailrun.sh"
  TMPDIR=$TMP bash "$TMP/tailrun.sh"
}
tailrun 1 0 >"$TMP/t1" 2>&1; rc=$?
check "16 device-only: stops after 6c with rc 0 and the 'devices only' line, then 'Start with'" "$TMP/t1" eval \
  "[[ \$rc == 0 && \$(cat '$TMP/t1') == \$'  devices only – proxy, base and plugin images unchanged (rebuild: sudo claude-box-setup)\nStart with: claude-box-start' ]]"
check "16 device-only: no podman call at all (no build, no run, no inspect, no step-7 cleanup)" "$TMP/t1" eval "[[ ! -e '$TMP/tail.log' ]]"
check "16 device-only: project-images untouched" - cmp -s "$TMP/pi.before" "$TMP/conf/project-images"
tailrun 0 0 >"$TMP/t2" 2>&1; rc=$?
check "16 full run (no device-only): goes on to the proxy image build as before" "$TMP/t2" eval \
  "[[ \$rc == 99 ]] && [[ \$(head -1 '$TMP/tail.log') == 'podman_build localhost/claude-box-proxy:new' ]] && hasnt '$TMP/t2' 'devices only'"
tailrun 0 1 >"$TMP/t3" 2>&1; rc=$?
check "16 --plugins-only: no proxy/base build, goes on to step 7 as before" "$TMP/t3" eval \
  "[[ \$rc == 97 ]] && has '$TMP/t3' '--plugins-only: proxy and base image not built' && ! grep -q podman_build '$TMP/tail.log' \
   && grep -qx stale_build_containers '$TMP/tail.log' && hasnt '$TMP/t3' 'devices only'"

# ---- 4. wiring (grep level): where the pieces sit in setup
l_6c=$(line "$SETUP" '  echo "6c ✓ serial: no enablement (enable with: sudo claude-box-setup --usb-serial VID:PID:SERIAL (find the values with: claude-box-start --list-serial))"')
l_stop=$(line "$SETUP" 'if (( devices_only )); then')
l_build=$(line "$SETUP" '# Build images (part of setup, but already runs as "claude", not as root)')
l_proxy=$(grep -nF 'podman_build "$PROXY_IMAGE:new"' "$SETUP" | head -1 | cut -d: -f1)
l_check=$(line "$SETUP" 'if (( devices_only )); then devices_only_ok; fi')
l_4e=$(line "$SETUP" 'check_4e')
l_step1=$(line "$SETUP" '# STEP 1 – dedicated user "claude"')
l_snap=$(line "$SETUP" '  plugins_snapshot "$snap"')
l_snapif=$(line "$SETUP" 'if (( ! devices_only )); then')
echo "     | lines: 6c-end=$l_6c stop=$l_stop build=$l_build proxy=$l_proxy check=$l_check 4e=$l_4e snapif=$l_snapif snap=$l_snap step1=$l_step1"
check "16 wiring: the device-only stop sits after step 6c's last message and before the image builds" - \
  eval "[[ -n $l_6c && -n $l_stop && -n $l_build && -n $l_proxy ]] && (( l_6c < l_stop && l_stop < l_build && l_build < l_proxy ))"
check "16 wiring: the installed-box check runs after the up-front checks and before step 1" - \
  eval "[[ -n $l_check && -n $l_4e && -n $l_step1 ]] && (( l_4e < l_check && l_check < l_step1 ))"
check "16 wiring: the plugin snapshot is skipped in a device-only run" - \
  eval "[[ -n $l_snap && -n $l_snapif ]] && (( l_check < l_snapif && l_snapif + 2 == l_snap && l_snap < l_step1 ))"
check "16 wiring: devices_only is set only in the option block" - \
  eval "[[ \$(grep -c 'devices_only=' '$SETUP') == 2 ]]"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
