#!/usr/bin/env bash
# =============================================================================
#  tests/ncs3-4-plugin-mock.sh – checks the parts of plugins/ncs3-4.plugin that run without NCS, the
#  Zephyr SDK or an ARM compiler: setup's parse_plugin accepts its header; the UF2 checker
#  (start address, family, end, vector table) on UF2 files written like the project's uf2conv.py;
#  the west-ncs wrapper's build-folder parsing and UF2 check on a fake west; sum_pick,
#  zephyr_version, judge_default; build() against fake curl/git/python3 -m venv/pip/west (checksum
#  and version failures, BUILD-INFO, wrappers, selftest files, no scratch path left); verify()
#  against fake tools (network check, track-1 and track-2 UF2 checks, both track-2 builds hard, the
#  BLE sample build: path present, UF2, CONFIG_BT=y and CONFIG_BT_LL_SOFTDEVICE=y in its .config).
#  Real upstream data used as fixtures (facts bundle D-97): the v1.0.1 sha256.sum linux lines, the
#  asset names, the VERSION formats, the zephyr requirement file names.
#  No root, no network; writes only to a mktemp directory.
#  Run from anywhere:  bash tests/ncs3-4-plugin-mock.sh      (exit 0 = all PASS)
#  Optional: NRF_UF2CONV=/path/to/uf2conv.py also cross-checks the checker against that converter
#  (e.g. the project's fw/vendor/uf2conv.py).
#
#  The functions under test come from the plugin file itself (sourced up to its 'case' dispatch,
#  never copied here); only build() and verify() get their scratch paths rewritten.
#  NOT covered: the real downloads, west, pip, the real compilers and Zephyr build (host build),
#  whether the recalled URLs, west behaviour (project-filter, the build folder without -d, -t,
#  --cmake-only, ls-remote's peeled line), the hashed west
#  install on this Python, the SDK tarball layout and env variables are right. verify() checks the
#  no-'-d' path and 'build -h' against the real west on the host build.
#  Modelled from a measurement (D-136, host log 2026-12-25-ubuntu-ncs3-4-build-1.log, west 1.4.0):
#  the fake west refuses 'manifest --freeze' without --active-only while manifest.project-filter is
#  set (that message; rc non-zero – west's own rc is not in the log, the plugin's fail() gave the
#  log's 'exit status 1'; the fake uses 1, NRF-13 TOP 2).
#  Modelled from host build 2 (D-139, 2026-12-25-ubuntu-ncs3-4-build-2.log :4077, :4998): the fake west
#  update clones a 'tools/bsim' whose Makefile is a dangling link to components/common/Makefile.
#  link_audit is checked against setup's lchk lists here, but run on the mock's tree, not on a real
#  mounted image.
#  Modelled from host build 3 (D-143, 2026-12-26-ubuntu-ncs3-4-build-3.log :4693, :5024, :5045): the fake
#  cmake configure (fakezc) picks Zephyr's user cache as recalled – $HOME/.cache/zephyr only if
#  $HOME/.cache exists and is writable, else $ZEPHYR_BASE/.cache – and fails writing there when it is
#  read-only. The rule itself is [MEMORY] (user_cache.cmake not in the facts bundle); build() and
#  verify() check the real one on the host.
#  Modelled from host build 4 (D-147, 2026-12-26-ubuntu-ncs3-4-build-4.log :4933): the selftest's west run
#  writes the workspace's .west/config (fakewcfg). The key is MEASURED since host build 5b (D-147,
#  2026-12-26-ubuntu-ncs3-4-build-5b.log :5018-5029: '+[zephyr]', '+base = zephyr'); whether west
#  writes it only while it is unset is [MEMORY] (west's source is not in the facts bundle). The fakes
#  read and write .west/config with Python's configparser (fakecfg), whose write() format reproduces
#  both sha256s of build 5b's diff (NRF-20). 'west config zephyr.base VALUE' (build()'s pre-set,
#  NRF-20 item 1) and 'west config manifest.project-filter -- VALUE' write it there too.
#  FAKE_WCFG=once (default): [zephyr] base = zephyr, only while unset; every: rewritten on every
#  'build'; otherkey: a [fake] key = 1 section while unset (a west writing a key the pre-set does not
#  cover); sibling: another file below .west on every 'build'; none: no write. A refused write prints
#  a 'Permission denied' line naming the file (FAKE_WMSG=split: the path on the next line) and the
#  fake carries on (rc 0) – the quiet case verify must still catch; the host shows 'Read-only file
#  system' instead. FAKE_WCFG can be set in the environment of the whole run (negative controls).
#  Optional: NRF_FACTS=<facts bundle> also checks west_lock() byte for byte against its
#  zephyr/scripts/requirements-west.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PLUGIN=$HERE/../plugins/ncs3-4.plugin
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)")
trap 'chmod -R u+w -- "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT
npass=0 nfail=0
# tpass/tfail: the plugin has its own fail(), sourced below
tpass() { echo "PASS $1"; npass=$((npass + 1)); }
tfail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then tpass "$n"; else tfail "$n" "${f#-}"; fi; }

extract() {  # the same extractor as tests/plugin-mock.sh
  awk -v n="$2" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$1"
}
var() { grep -E "^$2=" "$1"; }

# ---- 0. syntax and header
check "plugin: bash -n" - bash -n "$PLUGIN"
: >"$TMP/setup.sh"; missing=()
for f in abort env_key_denied plugin_path_ok writes_path_ok parse_plugin; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f"); cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in PLUGIN_NAME_RE WRITES_ROOT_RE WRITES_NEVER WRITES_NEVER_GLOB; do var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v"); done
# The plugin's variables and functions: the file up to its final 'case' dispatch, without its
# 'set -euo pipefail' (its heredocs hold lines that are a bare '}', so the awk extractor above
# would cut functions short); each function under test must exist (declare -F)
sed -e '/^case "\${1-}" in$/,$d' -e '/^set -euo pipefail$/d' "$PLUGIN" >"$TMP/plugin.sh"
for f in uf2_py uf2_check ncs_env west_ncs_run sum_pick zephyr_version fail freeze_norm link_audit pip_constraints west_lock req_tree selftest_files judge_default build verify; do
  ( source "$TMP/plugin.sh"; declare -F "$f" >/dev/null ) || missing+=("plugin:$f")
done
for v in P NCS_TAG NCS_COMMIT WEST_VERSION WEST_LOCK_SHA256 ZEPHYR_COMMIT ZEPHYR_REV ZEPHYR_URL NCS_FREEZE_SHA256 BSIM_KNOWN_DANGLING BLE_SAMPLE NCS_URL ZEPHYR_EXPECT SDK_VERSION SDK_URL SDK_SUM_SHA256 SDK_DIR REQ_FILES BOARD APP_BASE NCS_APP_END GUARD_TEXT TC_BIN; do
  var "$PLUGIN" "$v" >/dev/null || missing+=("plugin:$v")
done
# build() and verify(): the scratch folder /tmp/dl -> $TMP/dl, verify's /work -> $TMP/work
( source "$TMP/plugin.sh"; declare -f build ) | sed "s#/tmp/dl#$TMP/dl#g" >"$TMP/build.sh"; [[ -s $TMP/build.sh ]] || missing+=("plugin:build")
( source "$TMP/plugin.sh"; declare -f verify ) | sed "s#/work#$TMP/work#g" >"$TMP/verify.sh"; [[ -s $TMP/verify.sh ]] || missing+=("plugin:verify")
if (( ${#missing[@]} )); then echo "FAIL extract: not found: ${missing[*]}"; exit 1; fi

hdr() { ( source "$TMP/setup.sh"; PLUGIN_DIR=$TMP; parse_plugin "$PLUGIN" ncs3-4 \
          && echo "OK v=$P_VERSION path=${P_PATH[*]} git=${P_GIT[*]} apt=${P_APT[*]} env=${#P_ENV[@]} writes=${#P_WRITES[@]}" ) >"$TMP/hdr" 2>&1; }
check "header: setup's parse_plugin accepts it: @version 3 (NRF-22), @path, @git-safe, the apt list, no @env/@writes" "$TMP/hdr" eval \
  'hdr && grep -qxF "OK v=3 path=/opt/ncs3-4/bin git=/opt/ncs3-4/ncs/* apt=gcc-arm-none-eabi binutils-arm-none-eabi make python3-venv cmake ninja-build device-tree-compiler gperf xz-utils file env=0 writes=0" "$TMP/hdr"'
check "header (NRF-22 item 4): the Layout names both v3 checks of ncs/.west/config (sha256, NRF-21 F.3; no printf | grep -q, F.1)" - eval \
  'grep -qF "v3, in the file'"'"'s sha256 (NRF-21 F.3)" "$PLUGIN" && grep -qF "matched without '"'"'printf | grep -q'"'"' since v3 (NRF-21 F.1)" "$PLUGIN"'
check "header: no newlib, no nrfutil/J-Link package" - eval '! grep -E "^# @apt:.*(newlib|nrfutil|jlink)" "$PLUGIN"'
# the rename to ncs3-4 (D-132, NRF-10): name, folder and prefixes; the naming policy in the header
check "name: P=/opt/ncs3-4, no /opt/nrf, no 'nrf:' / 'nrf verify:' / BUILD-INFO 'nrf ' prefix left; naming policy (D-132) stated" - eval \
  'grep -qx "P=/opt/ncs3-4" "$PLUGIN" && ! grep -qE "/opt/nrf\b|\"nrf:|nrf verify:|\"nrf \\\$NCS_TAG" "$PLUGIN" \
   && grep -qF "the plugin name carries them (ncs3-4 = NCS v3.4.x" "$PLUGIN" && grep -qF "A new minor is a new plugin file next to this one" "$PLUGIN"'
check "header text: build only / no flash wrapper, SWD rule, --recover, offline west update, versions from Gibbs" - eval \
  'grep -qF "BUILD ONLY" "$PLUGIN" && grep -qF "no flash wrapper" "$PLUGIN" && grep -qF "NEVER flash over SWD" "$PLUGIN" \
   && grep -qF -- "--recover" "$PLUGIN" && grep -qF "'"'"'west-ncs update'"'"' (and west init, pip install) needs the network" "$PLUGIN" \
   && grep -qF "chosen by Gibbs (D-92), NOT by the project" "$PLUGIN"'
check "header text (NRF-6 new findings 5, 6, 7, 8; D-136): allowlist pins only as strong as zephyr/west.yml, bsim import not pinned, no PIP_CONSTRAINTS name, ninja -C build gap, --freeze refusal MEASURED (no ASSUMPTION left)" - eval \
  'grep -qF "The allowlisted modules are only as pinned as the revisions that zephyr/west.yml" "$PLUGIN" && grep -qF "the projects that bsim'"'"'s import brings" "$PLUGIN" \
   && ! grep -qF PIP_CONSTRAINTS "$PLUGIN" && [[ $(grep -c "bare '"'"'ninja -C build'"'"'" "$PLUGIN") == 2 ]] \
   && grep -qF "BUILD-INFO. MEASURED on the first host build (D-136; host log" "$PLUGIN" && grep -qF "2026-12-25-ubuntu-ncs3-4-build-1.log, west 1.4.0): plain '"'"'west manifest" "$PLUGIN" \
   && ! grep -qF "west freezes the manifest" "$PLUGIN" && ! grep -qF "the first host build decides" "$PLUGIN"'
check "header text: only west update is shallow; west init clones the manifest repo in full (finding 9)" - eval \
  'grep -qF "clones the" "$PLUGIN" && grep -qF "manifest repo ncs/nrf in full" "$PLUGIN" && grep -qF "Only '"'"'west update --narrow --fetch-opt=--depth=1'"'"' is" "$PLUGIN" \
   && ! grep -qF -- "--depth=1: shallow, no other branches/tags" "$PLUGIN"'
# naming_ok FILE NAME – the D-132 naming policy (NRF-11 TOP 1): plugin ncs<MAJOR>-<MINOR> holds NCS
# v<MAJOR>.<MINOR>.<patch> only, @name/P= say the same name, and ZEPHYR_EXPECT is the Zephyr minor of
# that NCS minor. MAJOR/MINOR come from NAME (the file name), so a copy to ncs3-5.plugin gets the same
# guard; the NCS -> Zephyr minor table below must then get its row (no row: FAIL, never a guess).
# ncs3-4 -> 4.4: facts bundle D-97 (zephyr/VERSION:1-3 says 4/4/2 for NCS v3.4.3)
declare -A NCS_ZEPHYR=([3.4]=4.4)
naming_ok() {
  local f=$1 n=$2 ma mi
  [[ $n =~ ^ncs([0-9]+)-([0-9]+)$ ]] || return 1
  ma=${BASH_REMATCH[1]} mi=${BASH_REMATCH[2]}
  [[ -n ${NCS_ZEPHYR[$ma.$mi]-} ]] || return 1
  [[ $(grep -c "^NCS_TAG=" "$f") == 1 && $(grep -c "^ZEPHYR_EXPECT=" "$f") == 1 ]] \
    && grep -qxE "NCS_TAG=v$ma\.$mi\.[0-9]+" "$f" \
    && grep -qE "^ZEPHYR_EXPECT=${NCS_ZEPHYR[$ma.$mi]//./\\.}( |\$)" "$f" \
    && grep -qx "# @name: $n" "$f" && grep -qx "P=/opt/$n" "$f"
}
PNAME=$(basename "$PLUGIN" .plugin) PMM=$(basename "$PLUGIN" .plugin | sed -n 's/^ncs\([0-9]*\)-\([0-9]*\)$/\1.\2/p')
check "naming policy (D-132, NRF-11 TOP 1): $PNAME.plugin holds NCS_TAG v${PMM:-?}.<patch> and ZEPHYR_EXPECT ${NCS_ZEPHYR[${PMM:-x}]-?}; @name and P= match the file name" - naming_ok "$PLUGIN" "$PNAME"
nmut() { sed -e "$1" "$PLUGIN" >"$TMP/named"; naming_ok "$TMP/named" "$PNAME"; }
check "naming policy: mutants fail – NCS_TAG v3.5.0, v4.4.3, v3.4, v3.4.3-rc1, v3.40.1; ZEPHYR_EXPECT 4.5, 4.40; a second NCS_TAG line; the same file named ncs3-5 or nrf" - eval \
  '! nmut "s/^NCS_TAG=.*/NCS_TAG=v3.5.0/" && ! nmut "s/^NCS_TAG=.*/NCS_TAG=v4.4.3/" && ! nmut "s/^NCS_TAG=.*/NCS_TAG=v3.4/" \
   && ! nmut "s/^NCS_TAG=.*/NCS_TAG=v3.4.3-rc1/" && ! nmut "s/^NCS_TAG=.*/NCS_TAG=v3.40.1/" \
   && ! nmut "s/^ZEPHYR_EXPECT=4\.4 /ZEPHYR_EXPECT=4.5 /" && ! nmut "s/^ZEPHYR_EXPECT=4\.4 /ZEPHYR_EXPECT=4.40 /" \
   && ! nmut "/^NCS_TAG=/a NCS_TAG=v3.5.0" && ! naming_ok "$PLUGIN" ncs3-5 && ! naming_ok "$PLUGIN" nrf \
   && nmut "s/^NCS_TAG=.*/NCS_TAG=v3.4.4/"'
# pins_ok FILE: NCS v3.4.3, Zephyr 4.4, SDK 1.0.1; NCS_COMMIT and ZEPHYR_COMMIT empty or 40-hex,
# SDK_SUM_SHA256 empty or 64-hex (filled from BUILD-INFO or the facts bundle, finding 10); a 64-hex
# string on no other line (no hash written from memory)
pins_ok() {
  grep -qx "NCS_TAG=v3.4.3" "$1" && grep -qx "ZEPHYR_EXPECT=4.4 .*" "$1" && grep -qx "SDK_VERSION=1.0.1" "$1" \
    && [[ $(grep -c "^NCS_COMMIT=" "$1") == 1 && $(grep -c "^SDK_SUM_SHA256=" "$1") == 1 && $(grep -c "^ZEPHYR_COMMIT=" "$1") == 1 ]] \
    && grep -qE '^NCS_COMMIT="([0-9a-f]{40})?"( |$)' "$1" && grep -qE '^SDK_SUM_SHA256="([0-9a-f]{64})?"( |$)' "$1" \
    && grep -qE '^ZEPHYR_COMMIT="([0-9a-f]{40})?"( |$)' "$1" \
    && [[ $(grep -c "^NCS_FREEZE_SHA256=" "$1") == 1 ]] && grep -qE '^NCS_FREEZE_SHA256="([0-9a-f]{64})?"( |$)' "$1" \
    && ! sed -e '/^pip_constraints() {$/,/^}$/d' -e '/^west_lock() {$/,/^}$/d' "$1" | grep -vE '^(SDK_SUM_SHA256|NCS_FREEZE_SHA256|WEST_LOCK_SHA256|WEST_CFG_5B_SHA256)=' | grep -qE '[0-9a-f]{64}'
}
check "pins: NCS v3.4.3, Zephyr 4.4, SDK 1.0.1; commit and sum pins empty or hex (recorded, not invented)" - pins_ok "$PLUGIN"
# D-98 (a): the values of the facts bundle (D-97: sha256 of sdk-ng v1.0.1 sha256.sum; zephyr-commit.txt:1)
check "pins (D-98 g, D-155, NRF-22 item 1): NCS_FREEZE_SHA256 = the normalised freeze sha256 on which host builds 4 and 5b agree, with its evidence; the header says what is and is NOT pinned" - eval \
  'grep -qxF "NCS_FREEZE_SHA256=\"9b2960990a2e08c7ea92b4ee5e57771351e312867a95a362833d7ddea0094bca\"" "$PLUGIN" \
   && grep -qF "# PINNED in v3 (Gibbs, NRF-22 item 1; D-155, D-166) – two host builds agree on it." "$PLUGIN" \
   && grep -qF "of the 5040 orders of the 7 top-level group-filter lines of" "$PLUGIN" && grep -qF "So builds 4 and 5b differ ONLY in that" "$PLUGIN" \
   && grep -qF "#   pinned (v3, NRF-22 item 1): the frozen manifest (NCS_FREEZE_SHA256" "$PLUGIN" && ! grep -qF "a moved tag there goes unnoticed" "$PLUGIN" \
   && grep -qF "What is pinned NOW (v3" "$PLUGIN" && ! grep -qF "NOT pinned: the sdk-nrf commit" "$PLUGIN" && grep -qF "pinned:     the sdk-nrf commit (NCS_COMMIT, v2)" "$PLUGIN" \
   && grep -qF "NOT done in v1, v2 or v3" "$PLUGIN" && ! grep -qF "NOT done in v1 or v2" "$PLUGIN" && grep -qF "pip fetches to build docopt'"'"'s sdist (setuptools/wheel" "$PLUGIN" \
   && grep -qF "the FILES of the Python" "$PLUGIN" && ! grep -qF "still empty in v2" "$PLUGIN" && ! grep -qF "Still to do: the '"'"'west-freeze normalised sha256'"'"' of two" "$PLUGIN" && ! grep -qF "pinnable, NOT pinned yet" "$PLUGIN" \
   && ! grep -qF "NCS_COMMIT stays empty" "$PLUGIN" && ! grep -qF "empty in v1" "$PLUGIN" \
   && ! grep -qF "a moved tag or a replaced release then fails the build" "$PLUGIN"'
check "pins: SDK_SUM_SHA256 and ZEPHYR_COMMIT hold the facts-bundle values (D-98 a); NCS_COMMIT = host build 5b's BUILD-INFO line 1 (NRF-20 item 4)" - eval \
  'grep -qxF "SDK_SUM_SHA256=\"ea547002a221dc5eceec908feab1c04977bb95589e22b6bfc6d6661c0cf7456a\"" "$PLUGIN" \
   && grep -qxF "ZEPHYR_COMMIT=\"d3802faa1ae4b60a4434cd87329bd100164d8a91\"" "$PLUGIN" && grep -qxF "NCS_COMMIT=\"6df3695c42f7e3d0ae1d1a2632b3754c49e934f8\"" "$PLUGIN"'
# NRF-20 item 4: pip_constraints() = host build 5b's '--- pip freeze' (BUILD-INFO-5b :306-374) without the
# lock's 9 packages – 60 'name==version' lines after one comment line; these are the 60 (first, last, count)
check "pins (NRF-20 item 4): pip_constraints() holds 1 comment + 60 name==version lines (build 5b's pip freeze minus west's lock), none a lock package, no hashes" - eval \
  'pc=$(source "$TMP/plugin.sh"; pip_constraints) && [[ $(printf "%s\n" "$pc" | wc -l) == 61 && $(printf "%s\n" "$pc" | grep -c "^#") == 1 ]] \
   && [[ $(printf "%s\n" "$pc" | grep -cE "^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?==[A-Za-z0-9.+!_-]+$") == 60 ]] \
   && [[ $(printf "%s\n" "$pc" | sed -n 2p) == anytree==2.13.0 && $(printf "%s\n" "$pc" | tail -1) == zcbor==0.8.1 ]] \
   && printf "%s\n" "$pc" | grep -qxF setuptools==84.2.1 && printf "%s\n" "$pc" | grep -qxF Jinja2==3.1.6 \
   && ! printf "%s\n" "$pc" | grep -qiE "^(colorama|docopt|packaging|pykwalify|python[-_.]dateutil|pyyaml|ruamel[-_.]yaml|six|west)==" && ! printf "%s\n" "$pc" | grep -qF -- "--hash"'

# NRF-6 new finding 3: west from zephyr's hashed lock, embedded byte for byte (facts zephyr/scripts/requirements-west.txt)
check "west lock: west_lock() hashes to WEST_LOCK_SHA256, pins west==1.4.0 with hashes, uv header for Python 3.12" - eval \
  '[[ $(source "$TMP/plugin.sh"; west_lock | sha256sum | cut -d" " -f1) == "$(var "$PLUGIN" WEST_LOCK_SHA256 | cut -d\" -f2)" ]] \
   && grep -qxF "WEST_VERSION=1.4.0" "$PLUGIN" && grep -qxF "WEST_LOCK_SHA256=\"8dca43c1238fe62453241aa666131968b61d63580c80d4deecdab46ea3fc01e1\"" "$PLUGIN" \
   && (source "$TMP/plugin.sh"; west_lock) | grep -qxF "west==1.4.0 \\" \
   && [[ $( (source "$TMP/plugin.sh"; west_lock) | grep -c -- "--hash=sha256:[0-9a-f]\{64\}") == 88 && $( (source "$TMP/plugin.sh"; west_lock) | wc -l) == 108 ]] \
   && (source "$TMP/plugin.sh"; west_lock) | sed -n 2p | grep -qF -- "--python-version 3.12 --generate-hashes"'
if [[ -n ${NRF_FACTS:-} ]]; then
  check "west lock: west_lock() is byte-identical to $NRF_FACTS/zephyr/scripts/requirements-west.txt" - eval \
    '(source "$TMP/plugin.sh"; west_lock) | cmp -s - "$NRF_FACTS/zephyr/scripts/requirements-west.txt"'
else
  echo "SKIP west_lock() against the facts bundle's requirements-west.txt (set NRF_FACTS)"
fi
H40=$(printf '4%.0s' {1..40}) H64=$(printf 'a6%.0s' {1..32})
pin() { sed -e "s/^NCS_COMMIT=\"[0-9a-f]*\"/NCS_COMMIT=\"$1\"/" -e "s/^SDK_SUM_SHA256=\"[0-9a-f]*\"/SDK_SUM_SHA256=\"$2\"/" "$PLUGIN" >"$TMP/pinned"; }  # whatever the pins hold now
check "pins: filled pins (40-hex commit, 64-hex sum) pass; one filled, the other empty pass" - eval \
  'pin "$H40" "$H64" && pins_ok "$TMP/pinned" && pin "$H40" "" && pins_ok "$TMP/pinned" && pin "" "$H64" && pins_ok "$TMP/pinned"'
check "pins: a 39-hex or 64-hex commit, a 63-hex or upper-case sum, a 64-hex string on another line -> fail" - eval \
  '! { pin "${H40:1}" ""; pins_ok "$TMP/pinned"; } && ! { pin "$H64" ""; pins_ok "$TMP/pinned"; } \
   && ! { pin "" "${H64:1}"; pins_ok "$TMP/pinned"; } && ! { pin "" "${H64^^}"; pins_ok "$TMP/pinned"; } \
   && ! { pin "" ""; echo "# $H64" >>"$TMP/pinned"; pins_ok "$TMP/pinned"; }'
check "case: build and verify dispatch, nothing else (no flash/smoke command)" - eval \
  'grep -qxF "  build|verify) \"\$1\" ;;" "$PLUGIN" && [[ $(grep -c "^  [a-z|]*) " "$PLUGIN") == 1 ]]'

source "$TMP/plugin.sh"

# ---- 1. the UF2 checker
F=$TMP/fake; mkdir -p "$F"
# mkuf2 OUT BASE [FAMILY|none] [SP] [RESET] [NBYTES] – blocks as fw/vendor/uf2conv.py:120-140 writes them
cat >"$F/mkuf2" <<'EOF'
#!/usr/bin/python3 -I
import struct, sys
out, base = sys.argv[1], int(sys.argv[2], 0)
fam = sys.argv[3] if len(sys.argv) > 3 else "0xADA52840"
sp = int(sys.argv[4], 0) if len(sys.argv) > 4 else 0x20040000
rv = int(sys.argv[5], 0) if len(sys.argv) > 5 else base + 0xBD
nb = int(sys.argv[6], 0) if len(sys.argv) > 6 else 700
data = struct.pack("<2I", sp, rv) + bytes(nb - 8)
n = (len(data) + 255) // 256
o = b""
for i in range(n):
    c = data[256 * i:256 * i + 256].ljust(256, b"\0")
    fl, fid = (0, 0) if fam == "none" else (0x2000, int(fam, 0))
    o += struct.pack("<8I", 0x0A324655, 0x9E5D5157, fl, base + 256 * i, 256, i, n, fid) + c + bytes(476 - 256) + struct.pack("<I", 0x0AB16F30)
open(out, "wb").write(o)
EOF
chmod 755 "$F/mkuf2"
U=$TMP/u; mkdir -p "$U"
uc() { uf2_check "$@" >"$TMP/uc.out" 2>&1; }
"$F/mkuf2" "$U/ok.uf2" 0x27000
check "uf2_check: 0x27000, family, SP 0x20040000 -> pass, summary line" "$TMP/uc.out" eval \
  'uc "$U/ok.uf2" 0x27000 0xADA52840 0xED000 0x20040000 && grep -qF "start 0x27000, end 0x27300, 3 blocks, family 0xADA52840, SP 0x20040000, reset 0x000270BD" "$TMP/uc.out"'
"$F/mkuf2" "$U/b26.uf2" 0x26000
check "uf2_check: base 0x26000 -> fail, names the start and 'never runs'" "$TMP/uc.out" eval \
  '! uc "$U/b26.uf2" 0x27000 0xADA52840 0xED000 && grep -qF "starts at 0x26000" "$TMP/uc.out" && grep -qF "never runs" "$TMP/uc.out"'
"$F/mkuf2" "$U/b0.uf2" 0x0 0xADA52840 0x20040000 0x1
check "uf2_check: base 0x0 (e.g. a whole-flash partition) -> fail" - eval '! uc "$U/b0.uf2" 0x27000 0xADA52840 0xED000'
"$F/mkuf2" "$U/fam.uf2" 0x27000 0xE48BFF56
check "uf2_check: other family -> fail" "$TMP/uc.out" eval '! uc "$U/fam.uf2" 0x27000 0xADA52840 0xED000 && grep -qF "family 0xE48BFF56" "$TMP/uc.out"'
"$F/mkuf2" "$U/nofam.uf2" 0x27000 none
check "uf2_check: no family flag -> fail" "$TMP/uc.out" eval '! uc "$U/nofam.uf2" 0x27000 0xADA52840 0xED000 && grep -qF "flag 0x2000" "$TMP/uc.out"'
"$F/mkuf2" "$U/sp.uf2" 0x27000 0xADA52840 0x2003FF00
check "uf2_check: SP other than the expected one -> fail; without SP argument -> pass (in RAM)" - eval \
  '! uc "$U/sp.uf2" 0x27000 0xADA52840 0xED000 0x20040000 && uc "$U/sp.uf2" 0x27000 0xADA52840 0xED000'
"$F/mkuf2" "$U/sprom.uf2" 0x27000 0xADA52840 0x00027000
check "uf2_check: SP not in RAM -> fail" - eval '! uc "$U/sprom.uf2" 0x27000 0xADA52840 0xED000'
"$F/mkuf2" "$U/even.uf2" 0x27000 0xADA52840 0x20040000 0x270BC
"$F/mkuf2" "$U/rvout.uf2" 0x27000 0xADA52840 0x20040000 0x1001
check "uf2_check: even reset vector / reset vector outside the app -> fail" - eval \
  '! uc "$U/even.uf2" 0x27000 0xADA52840 0xED000 && ! uc "$U/rvout.uf2" 0x27000 0xADA52840 0xED000'
"$F/mkuf2" "$U/big.uf2" 0x27000 0xADA52840 0x20040000 0x270BD 0xC6001
check "uf2_check: beyond 0xED000 (the bootloader) -> fail" "$TMP/uc.out" eval '! uc "$U/big.uf2" 0x27000 0xADA52840 0xED000 && grep -qF "beyond 0xED000" "$TMP/uc.out"'
head -c 1000 "$U/ok.uf2" >"$U/trunc.uf2"; : >"$U/empty.uf2"
printf 'X' | dd of="$U/magic.uf2" bs=1 seek=0 conv=notrunc 2>/dev/null; cat "$U/ok.uf2" >"$U/magic.uf2"; printf 'X' | dd of="$U/magic.uf2" bs=1 seek=512 conv=notrunc 2>/dev/null
check "uf2_check: truncated, empty, bad magic in block 1, missing file -> fail" - eval \
  '! uc "$U/trunc.uf2" 0x27000 0xADA52840 0xED000 && ! uc "$U/empty.uf2" 0x27000 0xADA52840 0xED000 \
   && ! uc "$U/magic.uf2" 0x27000 0xADA52840 0xED000 && ! uc "$U/none.uf2" 0x27000 0xADA52840 0xED000'
check "uf2_py: no single quote (it is embedded single-quoted in west-ncs)" - eval '! uf2_py | grep -qF "'"'"'"'
if [[ -n ${NRF_UF2CONV:-} ]]; then
  python3 -c 'import struct; open("'"$U"'/x.bin","wb").write(struct.pack("<2I",0x20040000,0x270BD)+bytes(600))'
  /usr/bin/python3 -I "$NRF_UF2CONV" "$U/x.bin" -b 0x27000 -f 0xADA52840 -c -o "$U/x.uf2" >/dev/null 2>&1
  /usr/bin/python3 -I "$NRF_UF2CONV" "$U/x.bin" -b 0x26000 -f 0xADA52840 -c -o "$U/y.uf2" >/dev/null 2>&1
  check "uf2_check vs $NRF_UF2CONV: -b 0x27000 passes, -b 0x26000 fails" "$TMP/uc.out" eval \
    'uc "$U/x.uf2" 0x27000 0xADA52840 0xED000 0x20040000 && ! uc "$U/y.uf2" 0x27000 0xADA52840 0xED000'
else
  echo "SKIP uf2_check against a real uf2conv.py (set NRF_UF2CONV)"
fi

# ---- 2. the west-ncs wrapper's build part on a fake west
mkdir -p "$TMP/bin"
# fake west: logs its args; 'build' writes zephyr.uf2 below its build folder (FAKE_BASE, default
# 0x27000) unless FAKE_NOUF2; FAKE_RC: its exit status. The build folder as west picks it
# (ASSUMPTION, recalled): -d, else the cwd if it holds CMakeCache.txt, else build.dir-fmt
# (FAKE_DIRFMT), else ./build. 'config build.dir-fmt': prints FAKE_DIRFMT (rc 0), else rc 1
# (unset); FAKE_CFG_RC forces its status. Its log line goes to stderr (stdout is the value).
cat >"$TMP/bin/west" <<EOF
#!/bin/bash
if [ "\${1-}" = config ]; then
  echo "FAKE-WEST-CONFIG \$*" >&2
  [ -n "\${FAKE_CFG_RC-}" ] && exit "\$FAKE_CFG_RC"
  [ -n "\${FAKE_DIRFMT-}" ] && { echo "\$FAKE_DIRFMT"; exit 0; }
  exit 1
fi
echo "FAKE-WEST \$#:\$*"
d=""; prev=""
for a in "\$@"; do
  [ "\$prev" = 1 ] && { d=\$a; prev=""; continue; }
  case \$a in -d|--build-dir) prev=1 ;; --build-dir=*) d=\${a#--build-dir=} ;; -d?*) d=\${a#-d} ;; esac
done
if [ -z "\$d" ]; then if [ -f CMakeCache.txt ]; then d=.; elif [ -n "\${FAKE_DIRFMT-}" ]; then d=\$FAKE_DIRFMT; else d=build; fi; fi
if [ "\${1-}" = build ] && [ -z "\${FAKE_NOUF2-}" ]; then mkdir -p "\$d/zephyr"; "$F/mkuf2" "\$d/zephyr/zephyr.uf2" "\${FAKE_BASE:-0x27000}"; fi
exit "\${FAKE_RC:-0}"
EOF
chmod 755 "$TMP/bin/west"
{ echo '#!/bin/bash'; echo 'set -e'; west_ncs_run; } >"$TMP/west-ncs"; chmod 755 "$TMP/west-ncs"
check "wrapper: bash -n" - bash -n "$TMP/west-ncs"
W=$TMP/wd; mkdir -p "$W"
wn() { local o=$1; shift; rc=0; ( cd "${WD:-$W}" && env PATH="$TMP/bin:$PATH" "$@" ) >"$o.out" 2>"$o.err" </dev/null || rc=$?; cat "$o.out" "$o.err" >"$o"; }
wn "$TMP/n1" "$TMP/west-ncs" build -b xiao_ble --no-sysbuild app
check "wrapper: build -> west run with args intact, default ./build checked: 'UF2 ok' at 0x27000, rc 0" "$TMP/n1" eval \
  '[[ $rc == 0 ]] && grep -qxF "FAKE-WEST 5:build -b xiao_ble --no-sysbuild app" "$TMP/n1.out" && grep -qF "west-ncs: UF2 ok – build/zephyr/zephyr.uf2: start 0x27000" "$TMP/n1.err"'
rm -rf "$W/build"
wn "$TMP/n2" env FAKE_BASE=0x26000 "$TMP/west-ncs" build -b xiao_ble app
check "wrapper: a zephyr.uf2 at 0x26000 -> exit 3, GUARD_TEXT, 'do not flash'" "$TMP/n2" eval \
  '[[ $rc == 3 ]] && grep -qF "$GUARD_TEXT" "$TMP/n2.err" && grep -qF "starts at 0x26000" "$TMP/n2.err" && grep -qF "do not flash" "$TMP/n2.err"'
wn "$TMP/n2b" env NRF_UF2_BASE=0x26000 FAKE_BASE=0x26000 "$TMP/west-ncs" build app
check "wrapper: NRF_UF2_BASE=0x26000 accepts that image" "$TMP/n2b" eval '[[ $rc == 0 ]] && grep -qF "UF2 ok" "$TMP/n2b.err"'
"$F/mkuf2" "$U/end-ec.uf2" 0x27000 0xADA52840 0x20040000 0x270BD 0xC5000; "$F/mkuf2" "$U/end-ec1.uf2" 0x27000 0xADA52840 0x20040000 0x270BD 0xC5001
check "uf2_check: an image exactly up to 0xEC000 passes the track-2 end, one byte more fails (D-98 d)" "$TMP/uc.out" eval \
  'uc "$U/end-ec.uf2" 0x27000 0xADA52840 "$NCS_APP_END" && ! uc "$U/end-ec1.uf2" 0x27000 0xADA52840 "$NCS_APP_END" && grep -qF "beyond 0xEC000" "$TMP/uc.out"'
check "wrapper: default NRF_UF2_END is 0xEC000 (NCS app end, D-98 d), not the bare-metal 0xED000" - eval \
  'west_ncs_run | grep -qF "\${NRF_UF2_END:-0xEC000}" && ! west_ncs_run | grep -qF 0xED000 && [[ $NCS_APP_END == 0xEC000 && $APP_END == 0xED000 ]]'
wn "$TMP/n3" env NRF_UF2_BASE=off FAKE_BASE=0x0 "$TMP/west-ncs" build app
check "wrapper: NRF_UF2_BASE=off -> rc 0, says the check is skipped" "$TMP/n3" eval '[[ $rc == 0 ]] && grep -qF "UF2 check skipped" "$TMP/n3.err"'
rm -rf "$W/build"
for form in "-d out1" "-dout2" "--build-dir out3" "--build-dir=out4"; do
  o=out${form: -1}
  wn "$TMP/n4" env FAKE_BASE=0x26000 "$TMP/west-ncs" build $form -b xiao_ble app
  check "wrapper: build folder from '$form' is checked ($o)" "$TMP/n4" eval '[[ $rc == 3 ]] && grep -qF "$o/zephyr/zephyr.uf2: starts at 0x26000" "$TMP/n4.err"'
  rm -rf "$W/$o"
done
mkdir -p "$W/build/zephyr"; "$F/mkuf2" "$W/build/zephyr/zephyr.uf2" 0x26000
wn "$TMP/n5" "$TMP/west-ncs" build -d fresh app -- -DFOO=-d -DX=build
check "wrapper: words after -- are not parsed (only 'fresh' checked, not the stale ./build)" "$TMP/n5" eval \
  '[[ $rc == 0 ]] && grep -qF "fresh/zephyr/zephyr.uf2: start 0x27000" "$TMP/n5.err" && ! grep -qF "build/zephyr" "$TMP/n5.err"'
wn "$TMP/n6" "$TMP/west-ncs" list
check "wrapper: a stale wrong ./build is not checked for 'list'; list is exec'd unchanged" "$TMP/n6" eval \
  '[[ $rc == 0 ]] && grep -qxF "FAKE-WEST 1:list" "$TMP/n6.out" && [[ ! -s $TMP/n6.err ]]'
wn "$TMP/n7" "$TMP/west-ncs" -v build -b xiao_ble app
check "wrapper: a global option before build; the stale ./build/zephyr.uf2 at 0x26000 is refused" "$TMP/n7" eval '[[ $rc == 3 ]]'
rm -rf "$W/build" "$W/fresh"
wn "$TMP/n8" env FAKE_RC=1 FAKE_BASE=0x0 "$TMP/west-ncs" build app
check "wrapper: west build fails -> its status, no UF2 check" "$TMP/n8" eval '[[ $rc == 1 ]] && ! grep -qF "UF2" "$TMP/n8.err"'
rm -rf "$W/build"
wn "$TMP/n9" env FAKE_NOUF2=1 "$TMP/west-ncs" build app
check "wrapper: build rc 0 but no zephyr.uf2 -> exit 4 (not 0) naming CONFIG_BUILD_OUTPUT_UF2 and NRF_UF2_BASE=off" "$TMP/n9" eval \
  '[[ $rc == 4 ]] && grep -qF "CONFIG_BUILD_OUTPUT_UF2=y?" "$TMP/n9.err" && grep -qF "no zephyr.uf2 below build was checked" "$TMP/n9.err" && grep -qF "NRF_UF2_BASE=off" "$TMP/n9.err"'
# D-98 (h): -t TARGET / --cmake-only produce no image -> no exit 4; a plain build without UF2 still exits 4
for form in "-t menuconfig" "-tguiconfig" "--target pristine" "--target=rom_report" "--cmake-only"; do
  # shellcheck disable=SC2086
  wn "$TMP/n9t" env FAKE_NOUF2=1 "$TMP/west-ncs" build $form -b xiao_ble app
  check "wrapper: '$form' with no zephyr.uf2 -> rc 0, note 'none expected' (D-98 h)" "$TMP/n9t" eval \
    '[[ $rc == 0 ]] && grep -qF "none expected (-t/--target or --cmake-only)" "$TMP/n9t.err"'
done
for form in "build -h" "build --help -b xiao_ble app" "-h build"; do
  # shellcheck disable=SC2086
  wn "$TMP/n9h" env FAKE_NOUF2=1 "$TMP/west-ncs" $form
  check "wrapper: '$form' is exec'd unchanged (help builds nothing): rc 0, no UF2 check, no exit 4" "$TMP/n9h" eval \
    '[[ $rc == 0 ]] && grep -qxF "FAKE-WEST $(set -- $form; echo $#):$form" "$TMP/n9h.out" && ! grep -qF "west-ncs:" "$TMP/n9h.err" && ! grep -qF FAKE-WEST-CONFIG "$TMP/n9h.err"'
done
# NRF-6 new finding 2: west's device commands and build's device targets -> exit 4 before west runs
rm -rf "$W/build"
for form in "flash" "debug" "debugserver" "attach" "rtt" "-v flash -r uf2" "-z /x flash" "build -t flash" "build -tdebug" \
            "build --target debugserver" "build --target=attach" "build -b xiao_ble app -t flash" "build -t menuconfig -t flash" "flash -h" \
            "build -t rtt" "build -trtt" "build --target rtt" "build --target=rtt"; do
  # shellcheck disable=SC2086
  wn "$TMP/nf" "$TMP/west-ncs" $form
  check "wrapper: '$form' -> exit 4, 'builds only', west not run" "$TMP/nf" eval \
    '[[ $rc == 4 ]] && grep -qF "west-ncs: refusing" "$TMP/nf.err" && grep -qF "builds only; flash on the host" "$TMP/nf.err" && ! grep -q "^FAKE-WEST" "$TMP/nf.out" && ! grep -qF FAKE-WEST-CONFIG "$TMP/nf.err"'
done
wn "$TMP/nf2" env FAKE_NOUF2=1 "$TMP/west-ncs" build -t flashx -b xiao_ble app
check "wrapper: 'build -t flashx' (not a device target) -> runs, -t exemption (rc 0)" "$TMP/nf2" eval '[[ $rc == 0 ]] && grep -q "^FAKE-WEST" "$TMP/nf2.out"'
wn "$TMP/nf3" env FAKE_NOUF2=1 "$TMP/west-ncs" build -b xiao_ble app -- -t flash
check "wrapper: '-t flash' only after '--' (a cmake arg) is not a west target -> not refused (exit 4 for no UF2)" "$TMP/nf3" eval '[[ $rc == 4 ]] && ! grep -qF "refusing" "$TMP/nf3.err"'
wn "$TMP/n9u" env FAKE_NOUF2=1 "$TMP/west-ncs" build -b xiao_ble app -- -t menuconfig
check "wrapper: '-t' only after '--' (a cmake arg) does not exempt -> exit 4" "$TMP/n9u" eval '[[ $rc == 4 ]]'
mkdir -p "$W/build/zephyr"; "$F/mkuf2" "$W/build/zephyr/zephyr.uf2" 0x0 0xADA52840 0x20040000 0x1
wn "$TMP/n9v" env FAKE_NOUF2=1 "$TMP/west-ncs" build -t menuconfig
check "wrapper: '-t menuconfig' with a wrong zephyr.uf2 present -> still checked, exit 3" "$TMP/n9v" eval '[[ $rc == 3 ]] && grep -qF "$GUARD_TEXT" "$TMP/n9v.err"'
rm -rf "$W/build"
wn "$TMP/n9b" env FAKE_NOUF2=1 NRF_UF2_BASE=off "$TMP/west-ncs" build -t menuconfig
check "wrapper: no zephyr.uf2 with NRF_UF2_BASE=off -> rc 0, check skipped (the escape)" "$TMP/n9b" eval '[[ $rc == 0 ]] && grep -qF "UF2 check skipped" "$TMP/n9b.err"'
mkdir -p "$W/build/a/zephyr" "$W/build/b/zephyr"; "$F/mkuf2" "$W/build/a/zephyr/zephyr.uf2" 0x27000; "$F/mkuf2" "$W/build/b/zephyr/zephyr.uf2" 0x0 0xADA52840 0x20040000 0x1
wn "$TMP/n10" env FAKE_NOUF2=1 "$TMP/west-ncs" build app
check "wrapper: sysbuild layout, one of two images wrong -> exit 3" "$TMP/n10" eval '[[ $rc == 3 ]] && grep -qF "b/zephyr/zephyr.uf2: starts at 0x0" "$TMP/n10.err"'
rm -rf "$W/build"; mkdir -p "$W/build/zephyr"; "$F/mkuf2" "$W/build/zephyr/zephyr.uf2" 0x27000
wn "$TMP/n11" "$TMP/west-ncs" -z /x build -b 'a b' "app dir"
check "wrapper: -z VALUE before the command; arguments with spaces intact" "$TMP/n11" eval \
  '[[ $rc == 0 ]] && grep -qxF "FAKE-WEST 6:-z /x build -b a b app dir" "$TMP/n11.out" && grep -qF "UF2 ok" "$TMP/n11.err"'
# NRF-4 finding 1: the build folder without -d – cwd build dir, build.dir-fmt, refusal before the build
rm -rf "$W/build"; mkdir -p "$W/build"; : >"$W/build/CMakeCache.txt"
WD=$W/build wn "$TMP/n12" env FAKE_BASE=0x0 "$TMP/west-ncs" build
check "wrapper: 'cd build && west-ncs build' (cwd holds CMakeCache.txt) with a 0x0 zephyr.uf2 -> exit 3, ./zephyr checked" "$TMP/n12" eval \
  '[[ $rc == 3 ]] && grep -qF "./zephyr/zephyr.uf2: starts at 0x0" "$TMP/n12.err" && grep -qF "$GUARD_TEXT" "$TMP/n12.err"'
WD=$W/build wn "$TMP/n12b" "$TMP/west-ncs" build
check "wrapper: 'cd build && west-ncs build' with a 0x27000 image -> rc 0, UF2 ok, build.dir-fmt not asked" "$TMP/n12b" eval \
  '[[ $rc == 0 ]] && grep -qF "UF2 ok – ./zephyr/zephyr.uf2: start 0x27000" "$TMP/n12b.err" && ! grep -qF FAKE-WEST-CONFIG "$TMP/n12b.err"'
rm -rf "$W/build"
wn "$TMP/n13" env FAKE_DIRFMT=outfmt FAKE_BASE=0x26000 "$TMP/west-ncs" build -b xiao_ble app
check "wrapper: build.dir-fmt 'outfmt' (no -d) -> that folder is checked, 0x26000 refused (exit 3)" "$TMP/n13" eval \
  '[[ $rc == 3 ]] && grep -qF "outfmt/zephyr/zephyr.uf2: starts at 0x26000" "$TMP/n13.err" && grep -qF "FAKE-WEST-CONFIG config build.dir-fmt" "$TMP/n13.err"'
rm -rf "$W/outfmt"
wn "$TMP/n14" env "FAKE_DIRFMT=build/{board}" FAKE_BASE=0x0 "$TMP/west-ncs" build -b xiao_ble app
check "wrapper: build.dir-fmt with a {placeholder} (no -d) -> exit 4 before building, says pass -d" "$TMP/n14" eval \
  '[[ $rc == 4 ]] && ! grep -q "^FAKE-WEST [0-9]*:build" "$TMP/n14.out" && grep -qF "cannot tell the build folder" "$TMP/n14.err" && grep -qF "pass -d DIR" "$TMP/n14.err"'
wn "$TMP/n15" env FAKE_CFG_RC=2 "$TMP/west-ncs" build app
check "wrapper: west config fails (rc 2, no -d) -> exit 4 before building" "$TMP/n15" eval '[[ $rc == 4 ]] && ! grep -q "^FAKE-WEST [0-9]*:build" "$TMP/n15.out"'
wn "$TMP/n16" env "FAKE_DIRFMT=build/{board}" "$TMP/west-ncs" build -d given app
check "wrapper: with -d the build.dir-fmt is not asked (a {placeholder} there does not matter)" "$TMP/n16" eval \
  '[[ $rc == 0 ]] && grep -qF "given/zephyr/zephyr.uf2: start 0x27000" "$TMP/n16.err" && ! grep -qF FAKE-WEST-CONFIG "$TMP/n16.err"'
rm -rf "$W/given"

# ---- 3. sum_pick, zephyr_version, judge_default
A=$(printf 'a%.0s' {1..64}) B=$(printf 'b%.0s' {1..64}) C=$(printf 'c%.0s' {1..64})
printf '%s\n' "$A  zephyr-sdk-1.0.1_linux-x86_64_minimal.tar.xz" "$B *toolchain_linux-x86_64_arm-zephyr-eabi.tar.xz" \
  "$C  toolchain_macos-x86_64_arm-zephyr-eabi.tar.xz" "$C  toolchain_windows-x86_64_arm-zephyr-eabi.7z" \
  "$C  toolchain_linux-x86_64_arm-zephyr-eabi.tar.xz.sig" >"$TMP/sum"
check "sum_pick: the one linux minimal / the one linux arm toolchain ('*' dropped; .sig, macos, windows ignored)" - eval \
  '[[ $(sum_pick "$TMP/sum" linux-x86_64 minimal) == "$A zephyr-sdk-1.0.1_linux-x86_64_minimal.tar.xz" \
     && $(sum_pick "$TMP/sum" linux-x86_64 arm-zephyr-eabi) == "$B toolchain_linux-x86_64_arm-zephyr-eabi.tar.xz" ]]'
check "sum_pick: none -> status 1 with a message" "$TMP/sp" eval '! sum_pick "$TMP/sum" linux-aarch64 minimal 2>"$TMP/sp" && grep -qF "has 0 .tar.xz assets" "$TMP/sp"'
echo "$C  toolchain_gnu_linux-x86_64_arm-zephyr-eabi.tar.xz" >>"$TMP/sum"
check "sum_pick: two candidates -> status 1, both named" "$TMP/sp" eval \
  '! sum_pick "$TMP/sum" linux-x86_64 arm-zephyr-eabi 2>"$TMP/sp" && grep -qF "has 2" "$TMP/sp" && grep -qF toolchain_gnu_linux "$TMP/sp"'
printf '%s\n' "nothex  zephyr-sdk_linux-x86_64_minimal.tar.xz" >"$TMP/sum2"; printf '%s\n' "$A  ../x_linux-x86_64_minimal.tar.xz" >"$TMP/sum3"
check "sum_pick: a non-hex hash or a name with / -> status 1" - eval '! sum_pick "$TMP/sum2" linux-x86_64 minimal 2>/dev/null && ! sum_pick "$TMP/sum3" linux-x86_64 minimal 2>/dev/null'
# the linux lines of sdk-ng v1.0.1's sha256.sum as fetched by the user (facts bundle D-97, sha256.sum:2,8,40-50,146,152-154)
cat >"$TMP/sum-facts" <<'EOF'
4d90f2d9a42802bc76bfaacd2bb52e6c30a046a425148e1ed1a7311cb66bde60  hosttools_linux-x86_64.tar.xz
b9805b691f2f0a8926c92694cae378d05ba07b76abca745e216fcc52753cc4d6  toolchain_gnu_linux-aarch64_arm-zephyr-eabi.tar.xz
01c0cfe1daaab2d2a0f71165f11a066d983ef97e51c4a3753186afa6ae55c24b  toolchain_gnu_linux-x86_64_aarch64-zephyr-elf.tar.xz
3b2c499772a6a56d8e72fda4db35d3f3443a75f287968fcf6e80657f3b4f48ca  toolchain_gnu_linux-x86_64_arc-zephyr-elf.tar.xz
e5247c0b9bc741782be373a6e60d2f7d81bced8ce0d68cc65c1e7e161e5cf05e  toolchain_gnu_linux-x86_64_arc64-zephyr-elf.tar.xz
21b85981cb5a1818d9bc53d82af80f208946ec038b982ff1907287572ed3a634  toolchain_gnu_linux-x86_64_arm-zephyr-eabi.tar.xz
b7d09ab56ad141f43c0b9b835e1449ce4d0afeb645ec2d93a77bfaa30b30f48b  toolchain_gnu_linux-x86_64_microblazeel-zephyr-elf.tar.xz
6b0ee0f71bd1f2fd15d91950fced546b9542ba81dbcceff1456530ab95dac0bc  toolchain_gnu_linux-x86_64_mips-zephyr-elf.tar.xz
b64ab85519bd53a08f87811040267883dba94ea59ca7b9b8f622ac43729cd2ea  toolchain_gnu_linux-x86_64_or1k-zephyr-elf.tar.xz
01750834c471fbdb335c1b8b8aee17010a1968938957db85640c366235771a38  toolchain_gnu_linux-x86_64_riscv64-zephyr-elf.tar.xz
d3200cde7ab547094024900a6d289a62f0be05958d89131704d03e3e9499112d  toolchain_gnu_linux-x86_64_rx-zephyr-elf.tar.xz
d11759fbe6accf4106601c79864270494ab6b1e6539fd29e8223e8e124fa609e  toolchain_gnu_linux-x86_64_sparc-zephyr-elf.tar.xz
960fd8d8690ce130b141736e494a7bae7da1f96956f8da405de66429670b62e9  toolchain_gnu_linux-x86_64_x86_64-zephyr-elf.tar.xz
6de38597ccab887a9e602db068d1bea374f9bb5a8243d7386722553667ec175c  toolchain_llvm_linux-x86_64.tar.xz
37a8c5b5569c2b482d39099c65fe3ddac4e43524996c731907e1e9f5818cbba7  zephyr-sdk-1.0.1_linux-x86_64_gnu.tar.xz
13b96230c90025105ec9bdc914b1ccb6c4b319f68a44518ec4e86ef293f3dce8  zephyr-sdk-1.0.1_linux-x86_64_llvm.tar.xz
ca9bc0ff66fafca1dac9d592a36d953cf16d096a9d09b1c0357f021cf9f6a7eb  zephyr-sdk-1.0.1_linux-x86_64_minimal.tar.xz
EOF
check "sum_pick on the real v1.0.1 names (facts sha256.sum): x86_64 minimal bundle and toolchain_gnu_…_arm-zephyr-eabi, each unique" - eval \
  '[[ $(sum_pick "$TMP/sum-facts" linux-x86_64 minimal) == "ca9bc0ff66fafca1dac9d592a36d953cf16d096a9d09b1c0357f021cf9f6a7eb zephyr-sdk-1.0.1_linux-x86_64_minimal.tar.xz" \
     && $(sum_pick "$TMP/sum-facts" linux-x86_64 arm-zephyr-eabi) == "21b85981cb5a1818d9bc53d82af80f208946ec038b982ff1907287572ed3a634 toolchain_gnu_linux-x86_64_arm-zephyr-eabi.tar.xz" ]]'
printf '%s\n' 'VERSION_MAJOR = 4' 'VERSION_MINOR = 4' 'PATCHLEVEL = 99' 'VERSION_TWEAK = 0' 'EXTRAVERSION =' >"$TMP/V"
printf '%s\n' 'VERSION_MAJOR = 4' 'PATCHLEVEL = 1' >"$TMP/V2"
printf '%s\n' 'VERSION_MAJOR = 3' 'VERSION_MINOR = 4' 'PATCHLEVEL = 3' 'VERSION_TWEAK = 0' 'EXTRAVERSION =' 'VERSION_METADATA = lts' >"$TMP/NV"
check "zephyr_version: the nrf/VERSION format of the facts bundle (ncs-VERSION, VERSION_METADATA = lts) -> 3.4.3" - eval '[[ $(zephyr_version "$TMP/NV") == 3.4.3 ]]'
check "zephyr_version: 4.4.99; a missing key or file -> status 1" - eval \
  '[[ $(zephyr_version "$TMP/V") == 4.4.99 ]] && ! zephyr_version "$TMP/V2" && ! zephyr_version "$TMP/nope"'
check "judge_default (hard, D-98 d): only rc 0 with every zephyr.uf2 ok passes; 0+bad, 3+bad, 3+ok, other rc fail" - eval \
  'judge_default 0 " ok ok" >/dev/null && ! judge_default 0 " ok bad" >/dev/null && ! judge_default 3 " bad" >/dev/null \
   && ! judge_default 3 " ok" >/dev/null && ! judge_default 1 "" >/dev/null && [[ $(judge_default 1 "") == "build failed (rc 1)" ]]'
check "judge_default: 0 with no zephyr.uf2 fail; 4 with none fail (names exit 4); 4 with an image fail" - eval \
  '! judge_default 0 "" >/dev/null && ! judge_default 4 "" >/dev/null && [[ $(judge_default 4 "") == *"no zephyr.uf2 (wrapper exit 4)"* ]] && ! judge_default 4 " ok" >/dev/null'

# ---- 4. build() against fakes
B=$TMP/fb; mkdir -p "$B" "$TMP/rel"; ARCH=$(uname -m)
# a fake SDK release: minimal bundle (gzip content, .tar.xz name – GNU tar detects it) + toolchain
# the toolchain asset as SDK 1.0.1 names it (facts sha256.sum:43, D-98 c); its content is faked
TCN=toolchain_gnu_linux-${ARCH}_arm-zephyr-eabi.tar.xz
# mkrel [SDKVERFILE] [LAYOUT] [TCNAME] – (re)write the release in $TMP/rel. LAYOUT: the toolchain
# tarball's top folder: plain (arm-zephyr-eabi/, default), gnu (gnu/arm-zephyr-eabi/), odd (x/arm-zephyr-eabi/)
mkrel() {
  local s=$TMP/relsrc t=${3:-$TCN} top; rm -rf "$s" "$TMP/rel"/*; mkdir -p "$s/m/zephyr-sdk-1.0.1/cmake"
  case ${2:-plain} in plain) top=$s/t ;; gnu) top=$s/t/gnu ;; odd) top=$s/t/x ;; esac
  mkdir -p "$top/arm-zephyr-eabi/bin"
  echo "${1:-1.0.1}" >"$s/m/zephyr-sdk-1.0.1/sdk_version"; : >"$s/m/zephyr-sdk-1.0.1/cmake/Zephyr-sdkConfig.cmake"
  printf '#!/bin/sh\necho "arm-zephyr-eabi-gcc (Zephyr SDK 1.0.1) 14.3.0"\n' >"$top/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
  chmod 755 "$top/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc"
  tar -czf "$TMP/rel/zephyr-sdk-1.0.1_linux-${ARCH}_minimal.tar.xz" -C "$s/m" .
  tar -czf "$TMP/rel/$t" -C "$s/t" .
  echo junk >"$TMP/rel/toolchain_windows-x86_64_arm-zephyr-eabi.7z"
  (cd "$TMP/rel" && sha256sum -- *.tar.xz *.7z >sha256.sum)
}
cat >"$B/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >>"$FAKEB/log"
o="" url=${!#}; while [ $# -gt 0 ]; do [ "$1" = -o ] && o=$2; shift; done
n=${url##*/}
case $url in https://*) ;; *) exit 1 ;; esac
[ -n "${FAKE_NET-}" ] && [ -z "$o" ] && exit 0
[ -f "$FAKE_REL/$n" ] && [ "$n" != "${FAKE_404-}" ] || exit 22
cp "$FAKE_REL/$n" "$o"
EOF
cat >"$B/git" <<'EOF'
#!/bin/bash
echo "git $*" >>"$FAKEB/log"
# ls-remote of sdk-zephyr's tag (NRF-6 new finding 4): an annotated tag at 5555… (tag object 9999…);
# FAKE_ZTAG=moved: peeled 7777…; light: only the tag's own line (lightweight tag); none: no output;
# extra: also ncs-v3.4.30 (tag object 8888…, peeled 4444…) after it, in ls-remote's name order
# (NRF-8 new finding 1).
# The ref list is filtered by the patterns as globs, whole name or a '/'-tail (git's matching as
# recalled, [MEMORY]); no pattern: all lines
if [ "$1" = ls-remote ]; then
  r=refs/tags/ncs-v3.4.3 z=5555555555555555555555555555555555555555 o=9999999999999999999999999999999999999999
  x=refs/tags/ncs-v3.4.30
  case ${FAKE_ZTAG-} in
    moved) refs=("$o" "$r" 7777777777777777777777777777777777777777 "$r^{}") ;;
    light) refs=("$z" "$r") ;;
    none) refs=() ;;
    extra) refs=("$o" "$r" "$z" "$r^{}" 8888888888888888888888888888888888888888 "$x" 4444444444444444444444444444444444444444 "$x^{}") ;;
    *) refs=("$o" "$r" "$z" "$r^{}") ;;
  esac
  pats=("${@:3}")
  for ((i = 0; i < ${#refs[@]}; i += 2)); do
    n=${refs[i+1]} hit=$(( ${#pats[@]} == 0 ))
    for p in "${pats[@]}"; do
      # shellcheck disable=SC2053
      [[ $n == $p || $n == */$p ]] && hit=1
    done
    [ "$hit" = 1 ] && printf '%s\t%s\n' "${refs[i]}" "$n"
  done
  exit 0
fi
# ncs/zephyr: FAKE_ZHEAD (default 5555…, runbuild pins ZEPHYR_COMMIT to it)
case $2 in */zephyr) [ "$3" = rev-parse ] && echo "${FAKE_ZHEAD:-5555555555555555555555555555555555555555}"; exit 0 ;; esac
# FAKE_HEAD_AFTER: the commit once west update has run (its zephyr/VERSION exists)
if [ "$3" = rev-parse ] && [ -n "${FAKE_HEAD_AFTER-}" ] && [ -f "$2/../zephyr/VERSION" ]; then echo "$FAKE_HEAD_AFTER"; exit 0; fi
[ "$3" = rev-parse ] && echo "${FAKE_HEAD:-1111111111111111111111111111111111111111}"
EOF
cat >"$B/python3" <<'EOF'
#!/bin/bash
if [ "$1 $2" = "-m venv" ]; then mkdir -p "$3/bin"; cp "$FAKEB/venv-pip" "$3/bin/pip"; cp "$FAKEB/venv-west" "$3/bin/west"; exit 0; fi
exec /usr/bin/python3 "$@"
EOF
cat >"$B/venv-pip" <<'EOF'
#!/bin/bash
echo "pip $*" >>"$FAKEB/log"
case $1 in
  install) [ "${2-}" = --require-hashes ] && [ -n "${FAKE_HASH_RC-}" ] && exit "$FAKE_HASH_RC"
           shift; while [ $# -gt 0 ]; do [ "$1" = -r ] && { [ -f "$2" ] || exit 1; }; shift; done ;;
  freeze) echo "west==${FAKE_WESTV:-1.4.0}" ;;
esac
EOF
# fake cmake configure, the Zephyr user-cache choice as recalled (D-143, host build 3: log :4693,
# :5024, :5045; Zephyr's user_cache.cmake is not in the facts bundle – the rule is [MEMORY]):
# $HOME/.cache/zephyr if $HOME/.cache EXISTS and is writable, else $ZEPHYR_BASE/.cache; then a
# write there as zephyr_check_compiler_flag does it, which fails (rc 1, CMake's message) when it is
# read-only. Called by both fake wests' 'build'. FAKE_ZC=elsewhere: a Zephyr that puts its cache in
# $HOME/.cache/other instead (the recalled rule wrong in a way the plugin must catch)
cat >"$F/fakezc" <<'EOF'
#!/bin/bash
if [ -n "${HOME-}" ] && [ -d "$HOME/.cache" ] && [ -w "$HOME/.cache" ]; then
  d=$HOME/.cache/zephyr; [ "${FAKE_ZC-}" = elsewhere ] && d=$HOME/.cache/other
else d=${ZEPHYR_BASE-}/.cache; fi
echo "-- Cache files will be written to: $d"
if ! { mkdir -p "$d/ToolchainCapabilityDatabase" && echo x >>"$d/ToolchainCapabilityDatabase/log.txt"; } 2>/dev/null; then
  echo "CMake Error at extensions.cmake (file): file failed to open for writing: $d/ToolchainCapabilityDatabase/log.txt (fake)" >&2
  exit 1
fi
EOF
chmod 755 "$F/fakezc"
# fakecfg FILE get SECTION KEY | FILE set SECTION KEY VALUE – west's local config through Python's
# configparser (that west uses it is [MEMORY]; its write() format reproduces both sha256s of host build
# 5b's .west/config diff, D-147, NRF-20). get: the value, rc 1 if unset; set: the new text on stdout
cat >"$F/fakecfg" <<'EOF'
#!/usr/bin/python3 -I
import configparser, sys
f, op, sec, key = sys.argv[1:5]
c = configparser.ConfigParser()
c.read(f)
if op == "get":
    v = c.get(sec, key, fallback=None)
    if v is None:
        sys.exit(1)
    print(v)
    sys.exit(0)
if not c.has_section(sec):
    c.add_section(sec)
c.set(sec, key, sys.argv[5])
c.write(sys.stdout)
EOF
chmod 755 "$F/fakecfg"
# fake west writing its local config (D-147, host build 4 :4933, key as host build 5b :5018-5029), the
# workspace found by ZEPHYR_BASE; called by both fake wests' 'build'. FAKE_WCFG: once (default) |
# every | otherkey | sibling | none | stealth (NRF-21 F.3: otherkey, then 'touch -r $FAKE_STAMP' – the
# file's mtime set back to the build's stamp, so 'find -newer' does not list it); FAKE_WMSG=split (see header)
cat >"$F/fakewcfg" <<'EOF'
#!/bin/bash
m=${FAKE_WCFG:-once} c=${ZEPHYR_BASE%/*}/.west/config cfg=${0%/*}/fakecfg
[ "$m" = none ] && exit 0
[ "$m" = sibling ] && { echo x >"${c%/*}/config.fake-bak"; } 2>/dev/null
sec=zephyr key=base val=zephyr; case $m in otherkey|stealth) sec=fake key=key val=1 ;; esac
has=0; "$cfg" "$c" get "$sec" "$key" >/dev/null 2>&1 && has=1
[ "$has" = 1 ] && [ "$m" != every ] && exit 0
new=$("$cfg" "$c" set "$sec" "$key" "$val"; echo x); new=${new%x}
if ! { printf '%s' "$new" >"$c"; } 2>/dev/null; then
  if [ "${FAKE_WMSG-}" = split ]; then printf "FATAL ERROR: [Errno 13] Permission denied:\n  '%s'\n" "$c" >&2
  else echo "FATAL ERROR: [Errno 13] Permission denied: '$c' (fake west writing its local config)" >&2; fi
elif [ "$m" = stealth ]; then touch -r "$FAKE_STAMP" -- "$c"
fi
exit 0
EOF
chmod 755 "$F/fakewcfg"
cat >"$B/venv-west" <<EOF
#!/bin/bash
echo "west \$* (cwd \$PWD)" >>"\$FAKEB/log"
case \$1 in
  --version) echo "West version: v\${FAKE_WESTV:-1.4.0}"; exit 0 ;;
  init) d=\${!#}; mkdir -p "\$d/.west" "\$d/nrf/scripts"
        # west's local config (contents faked; FAKE_NOWCFG: none written)
        [ -n "\${FAKE_NOWCFG-}" ] || printf '[manifest]\npath = nrf\nfile = west.yml\n\n' >"\$d/.west/config"
        printf -- '-r requirements-base.txt\n-r requirements-build.txt\n' >"\$d/nrf/scripts/requirements.txt"
        # nrf's build-only files (not in the facts bundle); FAKE_NRF_INC: an extra line in requirements-build.txt
        echo "nrf-base" >"\$d/nrf/scripts/requirements-base.txt"
        printf 'nrf-build\n%s\n' "\${FAKE_NRF_INC-}" >"\$d/nrf/scripts/requirements-build.txt"
        # nrf/VERSION as in the facts bundle (ncs-VERSION: 'KEY = value' lines); FAKE_NRFV_RAW: the file's whole text
        v=\${FAKE_NRFV:-3.4.3}
        if [ -n "\${FAKE_NRFV_RAW+x}" ]; then [ -n "\$FAKE_NRFV_RAW" ] && printf '%s\n' "\$FAKE_NRFV_RAW" >"\$d/nrf/VERSION"
        else printf 'VERSION_MAJOR = %s\nVERSION_MINOR = %s\nPATCHLEVEL = %s\nVERSION_TWEAK = 0\nEXTRAVERSION =\nVERSION_METADATA = lts\n' "\${v%%.*}" "\$(echo "\$v" | cut -d. -f2)" "\${v##*.}" >"\$d/nrf/VERSION"; fi
        exit 0 ;;
  update) mkdir -p zephyr/scripts/build zephyr/.git; v=\${FAKE_ZV:-4.4.2}
          printf 'VERSION_MAJOR = %s\nVERSION_MINOR = %s\nPATCHLEVEL = %s\n' "\${v%%.*}" "\$(echo "\$v" | cut -d. -f2)" "\${v##*.}" >zephyr/VERSION
          # zephyr's files as in the facts bundle (zephyr/scripts/requirements*.txt), contents faked
          printf -- '-r requirements-base.txt\n-r requirements-build-test.txt\n-r requirements-run-test.txt\n-r requirements-extras.txt\n-r requirements-compliance.txt\n' >zephyr/scripts/requirements.txt
          for r in build-test run-test extras compliance actions; do echo "zephyr-\$r" >zephyr/scripts/requirements-\$r.txt; done
          [ -n "\${FAKE_NOREQ-}" ] || echo "zephyr-base" >zephyr/scripts/requirements-base.txt
          [ -n "\${FAKE_NOSDKV-}" ] || echo "\${FAKE_SDKV:-1.0.1}" >zephyr/SDK_VERSION
          echo "# uf2conv" >zephyr/scripts/build/uf2conv.py
          # FAKE_NOFAM: no uf2families.json next to it (NRF-6 Q2)
          [ -n "\${FAKE_NOFAM-}" ] || echo "[]" >zephyr/scripts/build/uf2families.json
          mkdir -p modules/hal/nordic; echo x >modules/hal/nordic/f
          # the BLE sample verify builds (NRF-14 item 5; path as BLE_SAMPLE, contents faked)
          mkdir -p zephyr/samples/bluetooth/peripheral_hr/src
          echo "project(peripheral_hr)" >zephyr/samples/bluetooth/peripheral_hr/CMakeLists.txt
          echo "CONFIG_BT=y" >zephyr/samples/bluetooth/peripheral_hr/prj.conf
          # FAKE_MATTER=dir: a west that fetched matter anyway (project-filter ignored)
          [ "\${FAKE_MATTER-}" = dir ] && mkdir -p modules/lib/matter
          [ -n "\${FAKE_LEAK-}" ] && echo "url file://$TMP/d""l/x" >zephyr/leak.txt
          # bsim as on host build 2 (D-139, log :4077, :4998): tools/bsim cloned, its Makefile a link into
          # components/ (not fetched). FAKE_BSIM=none: no bsim; other: the link names another target;
          # resolves: components/common/Makefile exists (the link does not dangle)
          if [ "\${FAKE_BSIM-}" != none ]; then
            mkdir -p tools/bsim; echo "manifest: {}" >tools/bsim/west.yml
            case \${FAKE_BSIM-} in
              other) ln -s components/other/Makefile tools/bsim/Makefile ;;
              resolves) mkdir -p tools/bsim/components/common; echo x >tools/bsim/components/common/Makefile; ln -s components/common/Makefile tools/bsim/Makefile ;;
              *) ln -s components/common/Makefile tools/bsim/Makefile ;;
            esac
          fi
          # FAKE_LINK (NRF-14 item 2): dangle – a dangling link outside bsim; out – a link out of the
          # image root's allowed places (into the mock's /tmp, outside \$P); runtime – a link to /dev/null (allowed)
          case \${FAKE_LINK-} in
            dangle) mkdir -p modules/lib/fake; ln -s ../nothere modules/lib/fake/dead ;;
            out) mkdir -p "$TMP/elsewhere" modules/lib/fake; ln -s "$TMP/elsewhere" modules/lib/fake/out ;;
            runtime) mkdir -p modules/lib/fake; ln -s /dev/null modules/lib/fake/null ;;
          esac
          exit 0 ;;
  # manifest --freeze as west 1.4.0 behaves (D-136, measured on the first host build): while
  # manifest.project-filter is set, refused without --active-only (that message; rc non-zero, west's own
  # rc is not in the log – the fake uses 1, NRF-13 TOP 2)
  manifest) [ -n "\${FAKE_FREEZE_RC-}" ] && exit "\$FAKE_FREEZE_RC"
            if [ -s .west/fake-project-filter ] && [[ " \$* " != *" --active-only "* ]]; then
              echo 'FATAL ERROR: "west manifest --freeze" is not (yet) supported when the manifest.project-filter option is set. Add --active-only to freeze only the projects currently active in the workspace. Alternatively, please clear the project-filter configuration option and re-run this command, or contact the west developers if you have a use case for resolving the manifest while projects are made inactive by the project filter.' >&2
              exit 1
            fi
            # FAKE_GF="ITEM …": a multi-line freeze whose top-level group-filter lists the items in that
            # order (D-155: west's order varies between runs), with a project 'groups:' list (zz, aa)
            if [ -n "\${FAKE_GF-}" ]; then
              printf 'manifest:\n  group-filter:\n'; for g in \$FAKE_GF; do printf '  - %s\n' "\$g"; done
              printf '  projects:\n  - name: fake%s\n    revision: 1111111111111111111111111111111111111111\n    groups:\n    - zz\n    - aa\n  self:\n    path: nrf\n' "\${FAKE_FREEZE_X-}"
            else echo "manifest: {projects: [fake\${FAKE_FREEZE_X-}]}"; fi ;;
  # build (the build-time selftest through the built west-ncs): west's local config first (fakewcfg, D-147),
  # then Zephyr's user cache (fakezc, D-143) – the same order as verify's fake (NRF-19 TOP 1) –, a UF2
  # below -d at FAKE_STB_BASE; FAKE_STB_RC. FAKE_STB_WRITE=1: also writes a .pyc below ZEPHYR_BASE (any
  # other write into the workspace); FAKE_STB_GIT=1: touches ZEPHYR_BASE/.git/index (git's index refresh)
  build) [ -n "\${FAKE_STB_RC-}" ] && exit "\$FAKE_STB_RC"
         "$F/fakewcfg"
         "$F/fakezc" || exit 1
         [ -n "\${FAKE_STB_WRITE-}" ] && { mkdir -p "\$ZEPHYR_BASE/scripts/__pycache__"; echo x >"\$ZEPHYR_BASE/scripts/__pycache__/fake.pyc"; }
         [ -n "\${FAKE_STB_GIT-}" ] && echo x >"\$ZEPHYR_BASE/.git/index"
         d=build; p=""; for a in "\$@"; do [ "\$p" = 1 ] && d=\$a; p=""; [ "\$a" = -d ] && p=1; done
         mkdir -p "\$d/zephyr"; "$F/mkuf2" "\$d/zephyr/zephyr.uf2" "\${FAKE_STB_BASE:-0x27000}"; exit 0 ;;
  # active projects; FAKE_MATTER=list: matter still listed
  list) [ "\${2-}" = -f ] && { echo "nrf nrf"; echo "zephyr zephyr"; echo "hal_nordic modules/hal/nordic"; [ "\${FAKE_MATTER-}" = list ] && echo "matter modules/lib/matter"; } ; exit 0 ;;
  # config: 'config manifest.project-filter -- VALUE' stores VALUE in the workspace (.west/fake-project-filter,
  # and in .west/config if it exists, as west's local config); 'config manifest.project-filter' reads it
  # back (FAKE_PF, even empty, overrides). 'config zephyr.base VALUE' sets it in .west/config (NRF-20 item 1;
  # FAKE_ZBSET_RC: its status instead), 'config zephyr.base' reads it back (FAKE_ZB_RB overrides)
  config) if [ "\$#" = 4 ] && [ "\$2" = manifest.project-filter ] && [ "\$3" = -- ]; then mkdir -p .west; printf '%s\n' "\$4" >.west/fake-project-filter
            if [ -f .west/config ]; then n=\$("$F/fakecfg" .west/config set manifest project-filter "\$4"; echo x); printf '%s' "\${n%x}" >.west/config; fi
          elif [ "\$#" = 2 ] && [ "\$2" = manifest.project-filter ]; then
            if [ -n "\${FAKE_PF+x}" ]; then echo "\$FAKE_PF"; else cat .west/fake-project-filter 2>/dev/null || true; fi
          elif [ "\$#" = 3 ] && [ "\$2" = zephyr.base ]; then
            [ -n "\${FAKE_ZBSET_RC-}" ] && exit "\$FAKE_ZBSET_RC"
            n=\$("$F/fakecfg" .west/config set zephyr base "\$3"; echo x); printf '%s' "\${n%x}" >.west/config
          elif [ "\$#" = 2 ] && [ "\$2" = zephyr.base ]; then
            [ -n "\${FAKE_ZB_RB+x}" ] && { echo "\$FAKE_ZB_RB"; exit 0; }
            exec "$F/fakecfg" .west/config get zephyr base
          fi; exit 0 ;;
esac
EOF
chmod 755 "$B"/*
nb=0
# runbuild OUT [SHELL-SNIPPET] [ENV…] – O: the fake /opt/ncs3-4 of this run; the snippet runs after the
# plugin's variables and after the pins are set to the fakes (SDK_SUM_SHA256: the fake release's
# sha256.sum; ZEPHYR_COMMIT and NCS_COMMIT: the fake git's defaults; NCS_FREEZE_SHA256 empty, record
# only, since the fake freezes differ per run – b7f/b7g/b7q/b7r set it, b7z keeps the plugin's real pin,
# NRF-22 item 1) – the plugin's real pins are checked in section 0
runbuild() {
  local o=$1 snip=${2-}; shift; shift || true; nb=$((nb + 1)); O=$TMP/opt-b$nb; mkdir -p "$O"; : >"$B/log"
  rm -rf "$TMP/dl"
  # the build HOME: fresh and empty, like setup's 'mkdir -p /tmp/h && HOME=/tmp/h' (host log :4011);
  # the plugin file where setup's COPY puts it (log :4010)
  BH=$TMP/bhome-$nb; rm -rf "$BH"; mkdir -p "$BH"; cp "$PLUGIN" "$O/.plugin"
  snip="SDK_SUM_SHA256=$(sha256sum "$TMP/rel/sha256.sum" | cut -d' ' -f1); ZEPHYR_COMMIT=5555555555555555555555555555555555555555; NCS_COMMIT=1111111111111111111111111111111111111111; NCS_FREEZE_SHA256=\"\"; $snip"
  ( env FAKEB="$B" FAKE_REL="$TMP/rel" HOME="$BH" "$@" PATH="$B:$PATH" bash -c \
      'set -euo pipefail; source "$1"; source "$2"; P=$3; SDK_DIR=$P/zephyr-sdk-$SDK_VERSION; eval "$4"; build' sb "$TMP/plugin.sh" "$TMP/build.sh" "$O" "$snip" ) >"$o" 2>&1
  brc=$?
}
mkrel
runbuild "$TMP/b1"
cp "$B/log" "$TMP/b1.log"
brc_b1=$brc OV1=$O
check "build (fakes): rc 0" "$TMP/b1" eval '[[ $brc == 0 ]]'
check "build: sha256.sum then exactly the two linux assets fetched over https from the SDK release (not the .7z)" "$TMP/b1.log" eval \
  '[[ $(grep -c "^curl " "$TMP/b1.log") == 3 ]] && grep -qF "$SDK_URL/sha256.sum" "$TMP/b1.log" \
   && grep -qF "$SDK_URL/zephyr-sdk-1.0.1_linux-${ARCH}_minimal.tar.xz" "$TMP/b1.log" && grep -qF "$SDK_URL/$TCN" "$TMP/b1.log" \
   && ! grep -qF ".7z" "$TMP/b1.log" && [[ $(grep -c -- "--proto =https" "$TMP/b1.log") == 3 ]]'
check "build: SDK unpacked to zephyr-sdk-1.0.1, toolchain_gnu_… (top arm-zephyr-eabi/) into its gnu/ subfolder; archives removed (finding 5)" - eval \
  '[[ -x $O/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc && -f $O/zephyr-sdk-1.0.1/sdk_version && ! -e $O/zephyr-sdk-1.0.1/arm-zephyr-eabi ]] && ! ls "$TMP/dl"/*.tar.xz >/dev/null 2>&1'
check "build: the build-time selftest: west-ncs build --no-sysbuild of selftest-zephyr into the scratch folder, UF2 checked, removed (D-98 c)" "$TMP/b1" eval \
  'grep -qF "west build -b xiao_ble --no-sysbuild -d $TMP/dl/zb $O/selftest-zephyr (cwd $TMP/dl)" "$TMP/b1.log" \
   && grep -qF "west-ncs: UF2 ok – $TMP/dl/zb/zephyr/zephyr.uf2: start 0x27000" "$TMP/b1" && [[ ! -e $TMP/dl/zb ]]'
BH1=$BH
check "build (D-143): the selftest's Zephyr user cache is in the fresh build HOME ($BH1/.cache/zephyr), nothing in $O/ncs/zephyr/.cache, reported" "$TMP/b1" eval \
  'grep -qxF -- "-- Cache files will be written to: $BH1/.cache/zephyr" "$TMP/b1" && [[ -f $BH1/.cache/zephyr/ToolchainCapabilityDatabase/log.txt ]] \
   && [[ ! -e $O/ncs/zephyr/.cache ]] && grep -qxF "ncs3-4: build-time selftest: Zephyr user cache in $BH1/.cache/zephyr (the discarded build HOME), not in $O/ncs/zephyr/.cache" "$TMP/b1" \
   && ! grep -qF "wrote below .git" "$TMP/b1"'
check "build (D-143): both wrappers create \$HOME/.cache before west/cmake runs (the env part, ahead of the command)" - eval \
  '( for w in west-ncs ncs-env; do grep -qF "mkdir -p -- \"\$HOME/.cache\"" "$O/bin/$w" || exit 1
     [[ $(grep -n "mkdir -p -- \"\$HOME/.cache\"" "$O/bin/$w" | cut -d: -f1) -lt $(grep -n -m1 "exec " "$O/bin/$w" | cut -d: -f1) ]] || exit 1; done )'
rm -rf "$TMP/nh"; mkdir -p "$TMP/nh" "$TMP/roh"; chmod a-w "$TMP/roh"
rc=0; env -i PATH=/usr/bin:/bin HOME="$TMP/nh" "$O/bin/ncs-env" true >"$TMP/nh.out" 2>&1 || rc=$?
rc2=0; env -i PATH=/usr/bin:/bin HOME="$TMP/roh" "$O/bin/ncs-env" true >"$TMP/roh.out" 2>&1 || rc2=$?
rc3=0; env -i PATH=/usr/bin:/bin "$O/bin/ncs-env" true >"$TMP/noh.out" 2>&1 || rc3=$?
check "build (D-143): ncs-env with a fresh home makes ~/.cache silently; a read-only home or no HOME -> a loud warning naming D-143, the command still runs" "$TMP/roh.out" eval \
  '[[ $rc == 0 && -d $TMP/nh/.cache && ! -s $TMP/nh.out ]] && [[ $rc2 == 0 && ! -e $TMP/roh/.cache ]] && grep -qF "no writable \$HOME/.cache (HOME='"'"'$TMP/roh'"'"')" "$TMP/roh.out" \
   && grep -qF "(D-143)" "$TMP/roh.out" && [[ $rc3 == 0 ]] && grep -qF "no writable \$HOME/.cache (HOME='"''"')" "$TMP/noh.out"'
chmod u+w "$TMP/roh"
check "build: west init -m sdk-nrf --mr v3.4.3, update --narrow --fetch-opt=--depth=1 in the workspace" "$TMP/b1.log" eval \
  'grep -qF "west init -m https://github.com/nrfconnect/sdk-nrf --mr v3.4.3 $O/ncs" "$TMP/b1.log" \
   && grep -qF "west update --narrow --fetch-opt=--depth=1 (cwd $O/ncs)" "$TMP/b1.log"'
# NRF-8 TOP 2: the lock's 9 name==version lines (west and its 8 dependencies), from facts requirements-west.txt
LOCKPINS='colorama==0.4.6
docopt==0.6.2
packaging==26.0
pykwalify==1.8.0
python-dateutil==2.9.0.post0
pyyaml==6.0.3
ruamel-yaml==0.19.1
six==1.17.0
west==1.4.0'
check "build: the constraints file holds the lock's 9 name==version lines (west + 8 dependencies, NRF-8 TOP 2), then pip_constraints() (NRF-20 item 4); BUILD-INFO says so and names its sha256" "$O/BUILD-INFO" eval \
  '[[ $(wc -l < "$O/pip-constraints.txt") == 70 && $(head -9 "$O/pip-constraints.txt") == "$LOCKPINS" ]] \
   && [[ $(head -9 "$O/pip-constraints.txt") == "$(grep -E "^[^[:space:]#]" "$O/requirements-west.txt" | cut -d" " -f1)" ]] \
   && [[ $(tail -n +10 "$O/pip-constraints.txt") == "$(pip_constraints)" ]] \
   && grep -qxF "pip constraints: $O/pip-constraints.txt sha256 $(sha256sum "$O/pip-constraints.txt" | cut -d" " -f1): west'"'"'s lock (west==1.4.0 and its dependencies) + pip_constraints()" "$O/BUILD-INFO"'
check "build: west from the embedded lock: requirements-west.txt = west_lock(), pip --require-hashes before west init (NRF-6 new finding 3)" "$TMP/b1.log" eval \
  'west_lock | cmp -s - "$O/requirements-west.txt" && grep -qxF "pip install --require-hashes -r $O/requirements-west.txt" "$TMP/b1.log" \
   && [[ $(grep -n "^pip install --require-hashes" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "^west init" "$TMP/b1.log" | cut -d: -f1) ]] \
   && ! grep -qxF "pip install west" "$TMP/b1.log"'
check "build: BUILD-INFO records west's version (pip freeze and west --version), the lock sha256 and python" "$O/BUILD-INFO" eval \
  'grep -qxF "west 1.4.0: West version: v1.4.0 (zephyr'"'"'s requirements-west.txt, --require-hashes, sha256 $WEST_LOCK_SHA256)" "$O/BUILD-INFO" \
   && grep -qE "^python Python 3\.[0-9]+" "$O/BUILD-INFO"'
FZ=$(printf '%s\n' "manifest: {projects: [fake]}" | sha256sum | cut -d' ' -f1)
check "build: BUILD-INFO records the frozen manifest and its sha256 (not pinned in v1)" "$O/BUILD-INFO" eval \
  'grep -qxF "west-freeze sha256 $FZ (raw)" "$O/BUILD-INFO" && grep -qxF "west-freeze normalised sha256 $FZ (not pinned: NCS_FREEZE_SHA256 empty)" "$O/BUILD-INFO" \
   && grep -qxF "manifest: {projects: [fake]}" "$O/BUILD-INFO"'
check "build log (D-155, NRF-20 item 3): the whole frozen manifest between marker lines, then the raw and the normalised sha256 (equal here: no group-filter)" "$TMP/b1" eval \
  'b=$(grep -nxF "ncs3-4: --- west manifest --freeze --active-only (begin, D-155)" "$TMP/b1" | cut -d: -f1) && e=$(grep -nxF "ncs3-4: --- west manifest --freeze --active-only (end)" "$TMP/b1" | cut -d: -f1) \
   && [[ -n $b && -n $e && $(sed -n "$((b + 1)),$((e - 1))p" "$TMP/b1") == "manifest: {projects: [fake]}" ]] \
   && [[ $(sed -n "$((e + 1))p" "$TMP/b1") == "ncs3-4: west-freeze sha256 $FZ, 0 projects" ]] \
   && [[ $(sed -n "$((e + 2))p" "$TMP/b1") == "ncs3-4: west-freeze normalised sha256 $FZ (group-filter items sorted, freeze_norm, D-155)" ]]'
# freeze_norm on its own (D-155): only the top-level group-filter items are sorted
GFA=$'manifest:\n  group-filter:\n  - -nrf-802154\n  - -find-my\n  - -dragoon\n  - -bsec\n  projects:\n  - name: coremark\n    groups:\n    - zz\n    - aa\n  self:\n    path: nrf'
GFB=$'manifest:\n  group-filter:\n  - -bsec\n  - -dragoon\n  - -nrf-802154\n  - -find-my\n  projects:\n  - name: coremark\n    groups:\n    - zz\n    - aa\n  self:\n    path: nrf'
GFS=$'manifest:\n  group-filter:\n  - -bsec\n  - -dragoon\n  - -find-my\n  - -nrf-802154\n  projects:\n  - name: coremark\n    groups:\n    - zz\n    - aa\n  self:\n    path: nrf'
check "freeze_norm (D-155): two group-filter orders give the same text (items sorted, in place); a project's 'groups:' list, project lines and the rest unchanged; raw texts differ" - eval \
  '[[ $(printf "%s\n" "$GFA" | freeze_norm) == "$GFS" && $(printf "%s\n" "$GFB" | freeze_norm) == "$GFS" && "$GFA" != "$GFB" ]] \
   && [[ $(printf "%s\n" "$GFS" | freeze_norm) == "$GFS" && $(printf "%s\n" "manifest: {projects: [fake]}" | freeze_norm) == "manifest: {projects: [fake]}" ]] \
   && [[ $(printf "%s\n" "manifest:" "  group-filter:" "  - -b" "  - -a" | freeze_norm) == $(printf "%s\n" "manifest:" "  group-filter:" "  - -a" "  - -b") ]] \
   && [[ $(printf "%s\n" "$GFA" | sed "s/coremark/other/" | freeze_norm) != "$GFS" ]]'
check "build: the hashed west install, then the three build-only requirements files in one call with -c (finding 12, D-98 f)" "$TMP/b1.log" eval \
  'grep -qxF "pip install --require-hashes -r $O/requirements-west.txt" "$TMP/b1.log" && grep -qxF "pip install -c $O/pip-constraints.txt -r $O/ncs/zephyr/scripts/requirements-base.txt -r $O/ncs/nrf/scripts/requirements-base.txt -r $O/ncs/nrf/scripts/requirements-build.txt" "$TMP/b1.log" \
   && [[ $(grep -c "^pip install" "$TMP/b1.log") == 2 ]] && ! grep -qE "requirements(-(build-test|run-test|extras|compliance|actions))?\.txt" "$TMP/b1.log"'
check "build: BUILD-INFO names the requirement files installed" "$O/BUILD-INFO" eval \
  'grep -qxF "pip requirements: nrf/scripts/requirements-base.txt nrf/scripts/requirements-build.txt zephyr/scripts/requirements-base.txt " "$O/BUILD-INFO"'
check "build: BUILD-INFO: line 1 ncs3-4 + sdk-nrf tag+commit, zephyr 4.4.2, sdk + sum sha256, assets, toolchain, frozen manifest, pip freeze, sizes" "$O/BUILD-INFO" eval \
  '[[ $(head -1 "$O/BUILD-INFO") == "ncs3-4 v3.4.3 1111111111111111111111111111111111111111" ]] && grep -qxF "zephyr 4.4.2" "$O/BUILD-INFO" \
   && grep -qxF "zephyr-commit 5555555555555555555555555555555555555555 (= ZEPHYR_COMMIT)" "$O/BUILD-INFO" \
   && grep -qxF "zephyr-sdk 1.0.1 sha256.sum $(sha256sum "$TMP/rel/sha256.sum" | cut -d" " -f1)" "$O/BUILD-INFO" \
   && [[ $(grep -c "^asset [0-9a-f]\{64\} " "$O/BUILD-INFO") == 2 ]] && grep -qF "arm-zephyr-eabi-gcc zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc: arm-zephyr-eabi-gcc (Zephyr SDK 1.0.1)" "$O/BUILD-INFO" \
   && grep -qxF -- "--- west manifest --freeze --active-only" "$O/BUILD-INFO" && grep -qxF "west==1.4.0" "$O/BUILD-INFO" && grep -qxF -- "--- sizes" "$O/BUILD-INFO" \
   && grep -qxF "uf2conv $O/ncs/zephyr/scripts/build/uf2conv.py" "$O/BUILD-INFO"'
check "build: matter excluded before west update (project-filter -matter), NCS's group-filter untouched (finding 7, D-98 e)" "$TMP/b1.log" eval \
  'grep -qxF "west config manifest.project-filter -- -matter (cwd $O/ncs)" "$TMP/b1.log" \
   && [[ $(grep -n "west config manifest.project-filter -- -matter" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "west update" "$TMP/b1.log" | cut -d: -f1) ]] \
   && ! grep -qF "group-filter" "$TMP/b1.log" && ! grep -qE "^[^#]*manifest\.group-filter" "$PLUGIN"'
# D-136 (CONFIRMED DEFECT, measured on the first host build): west 1.4.0 refuses a plain --freeze while
# manifest.project-filter is set. First the fake itself, then build() against it
FW=$TMP/fw; mkdir -p "$FW/ws/.west" "$FW/nopf/.west"
( cd "$FW/ws" && FAKEB=$B "$B/venv-west" config manifest.project-filter -- -matter \
  && FAKEB=$B "$B/venv-west" manifest --freeze >"$FW/plain.out" 2>"$FW/plain.err"; echo "$?" >"$FW/plain.rc"
  FAKEB=$B "$B/venv-west" manifest --freeze --active-only >"$FW/ao.out" 2>&1; echo "$?" >"$FW/ao.rc" )
( cd "$FW/nopf" && FAKEB=$B "$B/venv-west" manifest --freeze >"$FW/nopf.out" 2>&1; echo "$?" >"$FW/nopf.rc" )
check "mock: fake west models west 1.4.0 (D-136): project-filter set -> plain 'manifest --freeze' rc 1 (the fake's choice; real west: non-zero) with west's FATAL message, nothing on stdout; --active-only prints the frozen manifest; no filter -> plain --freeze works" "$FW/plain.err" eval \
  '[[ $(cat "$FW/plain.rc") == 1 && ! -s $FW/plain.out ]] && grep -qF "FATAL ERROR: \"west manifest --freeze\" is not (yet) supported when the manifest.project-filter option is set. Add --active-only" "$FW/plain.err" \
   && [[ $(cat "$FW/ao.rc") == 0 && $(cat "$FW/ao.out") == "manifest: {projects: [fake]}" ]] \
   && [[ $(cat "$FW/nopf.rc") == 0 && $(cat "$FW/nopf.out") == "manifest: {projects: [fake]}" ]]'
check "build: west manifest --freeze --active-only in the workspace after project-filter -matter and west update; no plain --freeze (D-136)" "$TMP/b1.log" eval \
  'grep -qxF "west manifest --freeze --active-only (cwd $O/ncs)" "$TMP/b1.log" && ! grep -qxF "west manifest --freeze (cwd $O/ncs)" "$TMP/b1.log" \
   && [[ $(grep -n "^west update" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "^west manifest --freeze --active-only" "$TMP/b1.log" | cut -d: -f1) ]] \
   && [[ $brc_b1 == 0 ]] && ! grep -qF "FATAL ERROR" "$TMP/b1"'
check "build: BUILD-INFO sizes: totals and one line per west project" "$O/BUILD-INFO" eval \
  'grep -qxF -- "--- sizes per west project (D-98 e)" "$O/BUILD-INFO" && grep -qE "^[0-9.]+[KMG]?	hal_nordic modules/hal/nordic$" "$O/BUILD-INFO" \
   && grep -qE "^[0-9.]+[KMG]?	zephyr zephyr$" "$O/BUILD-INFO" && grep -qE "^[0-9.]+[KMG]?	nrf nrf$" "$O/BUILD-INFO"'
check "build: wrappers west-ncs and ncs-env only, mode 755, bash -n; no flash wrapper" - eval \
  '[[ $(ls "$O/bin" | tr "\n" " ") == "ncs-env west-ncs " && $(stat -c %a "$O/bin/west-ncs") == 755 && $(stat -c %a "$O/bin/ncs-env") == 755 ]] \
   && bash -n "$O/bin/west-ncs" && bash -n "$O/bin/ncs-env"'
check "build: wrapper env: ZEPHYR_BASE, variant zephyr, ZEPHYR_SDK_INSTALL_DIR, venv + toolchain first on PATH" "$O/bin/west-ncs" eval \
  'grep -qxF "export ZEPHYR_BASE=$O/ncs/zephyr" "$O/bin/west-ncs" && grep -qxF "export ZEPHYR_TOOLCHAIN_VARIANT=zephyr" "$O/bin/west-ncs" \
   && grep -qxF "export ZEPHYR_SDK_INSTALL_DIR=$O/zephyr-sdk-1.0.1" "$O/bin/west-ncs" \
   && grep -qxF "export PATH=$O/venv/bin:$O/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin:\$PATH" "$O/bin/west-ncs" && grep -qxF "export PATH=$O/venv/bin:$O/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin:\$PATH" "$O/bin/ncs-env"'
rc=0; env -i PATH=/usr/bin:/bin "$O/bin/ncs-env" >/dev/null 2>"$TMP/ne" || rc=$?
check "build: ncs-env without a command -> usage, rc 2; with one -> runs it in the env" "$TMP/ne" eval \
  '[[ $rc == 2 ]] && grep -qF usage "$TMP/ne" && [[ $(env -i PATH=/usr/bin:/bin "$O/bin/ncs-env" sh -c "echo \$ZEPHYR_SDK_INSTALL_DIR") == "$O/zephyr-sdk-1.0.1" ]]'
# NRF-4 finding 1: ncs-env refuses what would build or flash without the UF2 check; the rest runs
ne() { : >"$B/log"; rc=0; env -i PATH=/usr/bin:/bin FAKEB="$B" "$O/bin/ncs-env" "$@" >"$TMP/ne" 2>&1 || rc=$?; }
for c in "west build -b xiao_ble app" "west -v build" "west -z /x build -d b app" "$O/venv/bin/west build" "west build -t flash" "ninja" "ninja -C build" "cmake --build build"; do
  # shellcheck disable=SC2086
  ne $c
  check "build: ncs-env refuses '$c' -> exit 4, points to west-ncs, nothing run" "$TMP/ne" eval \
    '[[ $rc == 4 ]] && grep -qF "ncs-env: refusing" "$TMP/ne" && grep -qF "west-ncs build" "$TMP/ne" && [[ ! -s $B/log ]]'
done
for c in "west flash" "west debug" "west debugserver" "west attach" "west rtt" "west -v flash" "$O/venv/bin/west -z /x attach"; do
  # shellcheck disable=SC2086
  ne $c
  check "build: ncs-env refuses '$c' -> exit 4, build only, nothing run (NRF-6 new finding 2)" "$TMP/ne" eval \
    '[[ $rc == 4 ]] && grep -qF "ncs-env: refusing" "$TMP/ne" && grep -qF "builds only; flash on the host" "$TMP/ne" && [[ ! -s $B/log ]]'
done
for c in "west list" "west -z /x list" "west config build.dir-fmt"; do
  # shellcheck disable=SC2086
  ne $c
  check "build: ncs-env runs '$c' (the venv's west)" "$TMP/ne" eval '[[ $rc == 0 ]] && grep -qF "west ${c#west }" "$B/log"'
done
ne sh -c 'echo "cmake --version" ninja'
check "build: ncs-env runs other commands (the words cmake/ninja/--build as arguments do not trigger)" "$TMP/ne" eval '[[ $rc == 0 ]] && grep -qxF "cmake --version ninja" "$TMP/ne"'
check "build: selftest-bare: linker script 0x27000/0xC6000 + RAM 0x20006000/0x3A000, project flags, UF2 call, workspace uf2conv" - eval \
  'grep -qF "FLASH (rx)  : ORIGIN = 0x00027000, LENGTH = 0x000C6000" "$O/selftest-bare/app.ld" && grep -qF "RAM   (rwx) : ORIGIN = 0x20006000, LENGTH = 0x0003A000" "$O/selftest-bare/app.ld" \
   && grep -qF -- "-mcpu=cortex-m4 -mthumb -mfloat-abi=soft -Os -g3 -std=c11 -Wall -Wextra -Werror" "$O/selftest-bare/Makefile" \
   && grep -qF -- "-ffreestanding -fno-common -fno-builtin -ffunction-sections -fdata-sections" "$O/selftest-bare/Makefile" \
   && grep -qF -- "-T app.ld -nostdlib -Wl,--gc-sections" "$O/selftest-bare/Makefile" \
   && grep -qxF "> \$(PYTHON) \$(UF2CONV) \$< -b \$(APP_BASE) -f \$(UF2_FAMILY) -c -o \$@" "$O/selftest-bare/Makefile" \
   && grep -qxF "APP_BASE   := 0x27000" "$O/selftest-bare/Makefile" && grep -qxF "UF2_FAMILY := 0xADA52840" "$O/selftest-bare/Makefile" \
   && grep -qxF "UF2CONV    ?= $O/ncs/zephyr/scripts/build/uf2conv.py" "$O/selftest-bare/Makefile" && ! grep -q "	" "$O/selftest-bare/Makefile" \
   && grep -qF "#include <stdint.h>" "$O/selftest-bare/main.c"'
check "build: selftest-zephyr: CONFIG_BUILD_OUTPUT_UF2=y, find_package(Zephyr … ZEPHYR_BASE), main.c" - eval \
  '[[ $(cat "$O/selftest-zephyr/prj.conf") == CONFIG_BUILD_OUTPUT_UF2=y ]] && grep -qF "find_package(Zephyr REQUIRED HINTS \$ENV{ZEPHYR_BASE})" "$O/selftest-zephyr/CMakeLists.txt" \
   && grep -qF "int main(void)" "$O/selftest-zephyr/src/main.c"'
check "build: no file below /opt/ncs3-4 names the scratch folder" - eval '! grep -rqF "$TMP/dl" "$O"'
# the built wrapper end to end: its own venv/bin/west first on PATH (here the fake venv west) – 'list' exec'd
rc=0; (cd "$TMP" && FAKEB=$B "$O/bin/west-ncs" list) >/dev/null 2>&1 || rc=$?
check "build: the built west-ncs runs the venv's west" - eval '[[ $rc == 0 ]] && grep -qF "west list" "$B/log"'

cp "$TMP/rel/$TCN" "$TMP/tc.keep"; echo x >>"$TMP/rel/$TCN"
runbuild "$TMP/b2"
check "build: an asset that does not match sha256.sum -> fails naming it" "$TMP/b2" eval '[[ $brc != 0 ]] && grep -qF "does not match its sha256.sum line" "$TMP/b2"'
cp "$TMP/tc.keep" "$TMP/rel/$TCN"
runbuild "$TMP/b3" "" FAKE_404=sha256.sum
check "build: no sha256.sum (release missing) -> fails, nothing unpacked" "$TMP/b3" eval '[[ $brc != 0 ]] && grep -qF "sha256.sum not downloadable" "$TMP/b3" && [[ ! -e $O/zephyr-sdk-1.0.1 ]]'
runbuild "$TMP/b3b" "" FAKE_404="$TCN"
check "build: an asset named in sha256.sum but not downloadable -> fails" "$TMP/b3b" eval '[[ $brc != 0 ]] && grep -qF "not downloadable" "$TMP/b3b"'
echo "$(printf 'd%.0s' {1..64})  toolchain_other_linux-${ARCH}_arm-zephyr-eabi.tar.xz" >>"$TMP/rel/sha256.sum"
runbuild "$TMP/b4"
check "build: two arm toolchain assets in sha256.sum -> fails (need exactly one)" "$TMP/b4" eval '[[ $brc != 0 ]] && grep -qF "need exactly one" "$TMP/b4"'
mkrel
runbuild "$TMP/b5" 'SDK_SUM_SHA256=0000000000000000000000000000000000000000000000000000000000000000'
check "build: SDK_SUM_SHA256 pinned and the published file differs -> fails" "$TMP/b5" eval '[[ $brc != 0 ]] && grep -qF "not SDK_SUM_SHA256" "$TMP/b5"'
runbuild "$TMP/b5b" "SDK_SUM_SHA256=$(sha256sum "$TMP/rel/sha256.sum" | cut -d' ' -f1)"
check "build: SDK_SUM_SHA256 pinned and equal -> rc 0" "$TMP/b5b" eval '[[ $brc == 0 ]]'
runbuild "$TMP/b6" 'NCS_COMMIT=2222222222222222222222222222222222222222'
cp "$B/log" "$TMP/b6.log"
check "build: the tag at another commit than NCS_COMMIT -> fails" "$TMP/b6" eval '[[ $brc != 0 ]] && grep -qF "not NCS_COMMIT" "$TMP/b6"'
check "build: the NCS_COMMIT check runs right after west init, before west update (finding 8)" "$TMP/b6.log" eval \
  'grep -qF "west init " "$TMP/b6.log" && grep -qF "rev-parse HEAD" "$TMP/b6.log" && ! grep -qF "west update" "$TMP/b6.log"'
runbuild "$TMP/b6c" "" FAKE_HEAD_AFTER=3333333333333333333333333333333333333333
check "build: west update moves nrf away from the checked commit -> fails" "$TMP/b6c" eval '[[ $brc != 0 ]] && grep -qF "west update moved" "$TMP/b6c"'
runbuild "$TMP/b6b" 'NCS_COMMIT=1111111111111111111111111111111111111111'
check "build: NCS_COMMIT pinned and equal -> rc 0, BUILD-INFO line 1 names it" "$TMP/b6b" eval \
  '[[ $brc == 0 && $(head -1 "$O/BUILD-INFO") == "ncs3-4 v3.4.3 1111111111111111111111111111111111111111" ]]'
runbuild "$TMP/b6d" "" FAKE_ZHEAD=6666666666666666666666666666666666666666
check "build: ncs/zephyr at another commit than ZEPHYR_COMMIT -> fails naming both (D-98 a)" "$TMP/b6d" eval \
  '[[ $brc != 0 ]] && grep -qF "ncs/zephyr is at 6666666666666666666666666666666666666666, not ZEPHYR_COMMIT 5555555555555555555555555555555555555555" "$TMP/b6d"'
check "build: the sdk-zephyr tag's peeled commit is compared before west update (NRF-6 new finding 4)" "$TMP/b1.log" eval \
  'grep -qxF "git ls-remote https://github.com/nrfconnect/sdk-zephyr refs/tags/ncs-v3.4.3*" "$TMP/b1.log" \
   && [[ $(grep -n "^git ls-remote" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "^west update" "$TMP/b1.log" | cut -d: -f1) ]]'
runbuild "$TMP/b6g" "" FAKE_ZTAG=moved
cp "$B/log" "$TMP/b6g.log"
check "build: sdk-zephyr's ncs-v3.4.3 moved (peeled 7777…) -> fails naming both, before west update (log order)" "$TMP/b6g" eval \
  '[[ $brc != 0 ]] && grep -qF "tag ncs-v3.4.3 is commit 7777777777777777777777777777777777777777, not ZEPHYR_COMMIT 5555555555555555555555555555555555555555" "$TMP/b6g" \
   && grep -q "^git ls-remote" "$TMP/b6g.log" && ! grep -q "^west update" "$TMP/b6g.log"'
runbuild "$TMP/b6x" "" FAKE_ZTAG=extra
check "build: an extra ref ncs-v3.4.30 next to ncs-v3.4.3 -> the exact-match filter still takes ncs-v3.4.3's peeled commit, rc 0 (NRF-8 new finding 1)" "$TMP/b6x" eval \
  '[[ $brc == 0 ]] && ! grep -qF "is commit 4444" "$TMP/b6x" && ! grep -qF "is commit 8888" "$TMP/b6x"'
runbuild "$TMP/b6h" "" FAKE_ZTAG=light
check "build: a lightweight tag (no peeled line) at ZEPHYR_COMMIT -> rc 0" "$TMP/b6h" eval '[[ $brc == 0 ]]'
runbuild "$TMP/b6i" "" FAKE_ZTAG=none
cp "$B/log" "$TMP/b6i.log"
check "build: no such tag in sdk-zephyr -> fails before west update" "$TMP/b6i" eval \
  '[[ $brc != 0 ]] && grep -qF "has no tag ncs-v3.4.3" "$TMP/b6i" && ! grep -q "^west update" "$TMP/b6i.log"'
runbuild "$TMP/b6e" 'ZEPHYR_COMMIT=""' FAKE_ZHEAD=6666666666666666666666666666666666666666
check "build: ZEPHYR_COMMIT empty -> any zephyr commit passes, no ls-remote, BUILD-INFO records it" "$TMP/b6e" eval \
  '[[ $brc == 0 ]] && grep -qxF "zephyr-commit 6666666666666666666666666666666666666666" "$O/BUILD-INFO" && ! grep -q "^git ls-remote" "$B/log"'
runbuild "$TMP/b6f" "SDK_SUM_SHA256=ea547002a221dc5eceec908feab1c04977bb95589e22b6bfc6d6661c0cf7456a"
check "build: the plugin's real SDK_SUM_SHA256 against a release whose sha256.sum differs -> fails before any asset" "$TMP/b6f" eval \
  '[[ $brc != 0 ]] && grep -qF "not SDK_SUM_SHA256 ea547002a221dc5eceec908feab1c04977bb95589e22b6bfc6d6661c0cf7456a" "$TMP/b6f" && [[ ! -e $O/zephyr-sdk-1.0.1 ]]'
runbuild "$TMP/b7m" "" FAKE_MATTER=dir
check "build: west update fetched modules/lib/matter anyway -> fails naming project-filter (D-98 e)" "$TMP/b7m" eval \
  '[[ $brc != 0 ]] && grep -qF "west update fetched matter" "$TMP/b7m"'
runbuild "$TMP/b7n" "" FAKE_MATTER=list
check "build: west list still names matter -> fails (D-98 e)" "$TMP/b7n" eval '[[ $brc != 0 ]] && grep -qF "west list still names matter" "$TMP/b7n"'
runbuild "$TMP/b7o" "" FAKE_PF=
cp "$B/log" "$TMP/b7o.log"
check "build: project-filter does not read back as -matter -> fails before west update" "$TMP/b7o" eval \
  '[[ $brc != 0 ]] && grep -qF "reads back as" "$TMP/b7o" && ! grep -qF "west update" "$TMP/b7o.log"'
runbuild "$TMP/b7f" "NCS_FREEZE_SHA256=$FZ" FAKE_FREEZE_X=-moved
check "build: NCS_FREEZE_SHA256 set and the frozen manifest differs -> fails naming both (finding 3, D-98 g)" "$TMP/b7f" eval \
  '[[ $brc != 0 ]] && grep -qF "not NCS_FREEZE_SHA256 $FZ" "$TMP/b7f" && grep -qF "frozen manifest" "$TMP/b7f"'
runbuild "$TMP/b7g" "NCS_FREEZE_SHA256=$FZ"
check "build: NCS_FREEZE_SHA256 set and equal -> rc 0, BUILD-INFO says pinned" "$TMP/b7g" eval \
  '[[ $brc == 0 ]] && grep -qxF "west-freeze normalised sha256 $FZ (= NCS_FREEZE_SHA256)" "$O/BUILD-INFO"'
runbuild "$TMP/b7p" "" "FAKE_GF=-nrf-802154 -find-my -dragoon"
FZN=$(sed -n "s/^ncs3-4: west-freeze normalised sha256 \([0-9a-f]\{64\}\) .*/\1/p" "$TMP/b7p") FZR=$(sed -n "s/^ncs3-4: west-freeze sha256 \([0-9a-f]\{64\}\), .*/\1/p" "$TMP/b7p")
runbuild "$TMP/b7q" "NCS_FREEZE_SHA256=$FZN" "FAKE_GF=-dragoon -nrf-802154 -find-my"
check "build (D-155): NCS_FREEZE_SHA256 = the normalised sha256 of one run; another run whose group-filter order differs -> raw sha256 differs, normalised equal, rc 0" "$TMP/b7q" eval \
  '[[ $brc == 0 && -n $FZN && -n $FZR ]] && grep -qxF "west-freeze normalised sha256 $FZN (= NCS_FREEZE_SHA256)" "$O/BUILD-INFO" && ! grep -qxF "west-freeze sha256 $FZR (raw)" "$O/BUILD-INFO" \
   && grep -qE "^west-freeze sha256 [0-9a-f]{64} \(raw\)$" "$O/BUILD-INFO" && grep -qxF "  - -dragoon" "$TMP/b7q"'
runbuild "$TMP/b7r" "NCS_FREEZE_SHA256=$FZN" "FAKE_GF=-dragoon -nrf-802154 -find-my" FAKE_FREEZE_X=-moved
check "build (D-155): same group-filter set, a project changed -> normalised sha256 differs -> fails, the freeze is in the log" "$TMP/b7r" eval \
  '[[ $brc != 0 ]] && grep -qF "normalised sha256 is" "$TMP/b7r" && grep -qF "not NCS_FREEZE_SHA256 $FZN" "$TMP/b7r" && grep -qxF "  - name: fake-moved" "$TMP/b7r"'
# NRF-22 item 1: the plugin's real pin (not the record-only default of runbuild) against the fake freeze ->
# a mismatch now fails the build, naming both values, before BUILD-INFO
runbuild "$TMP/b7z" "NCS_FREEZE_SHA256=$(var "$PLUGIN" NCS_FREEZE_SHA256 | cut -d'"' -f2)"
check "build (NRF-22 item 1): NCS_FREEZE_SHA256 as pinned in the plugin (9b296099…4bca) and a freeze that normalises to another value -> build FAILS naming both, no BUILD-INFO" "$TMP/b7z" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qxF "ncs3-4: the frozen manifest'"'"'s normalised sha256 is $FZ, not NCS_FREEZE_SHA256 9b2960990a2e08c7ea92b4ee5e57771351e312867a95a362833d7ddea0094bca (a manifest project'"'"'s tag moved? the whole freeze is in the log above, D-155)" "$TMP/b7z" \
   && grep -qxF "ncs3-4: west-freeze normalised sha256 $FZ (group-filter items sorted, freeze_norm, D-155)" "$TMP/b7z" && ! grep -q "^west build -b" "$B/log"'
runbuild "$TMP/b7h" "" FAKE_FREEZE_RC=1
check "build: west manifest --freeze fails -> build fails (not an empty record)" "$TMP/b7h" eval '[[ $brc != 0 ]] && grep -qF "west manifest --freeze --active-only in" "$TMP/b7h"'
runbuild "$TMP/b7i" 'pip_constraints() { printf "%s\n" "# from BUILD-INFO" "west==1.4.0" "pyelftools==0.32"; }'
cp "$B/log" "$TMP/b7i.log"
check "build: a filled pip_constraints() -> appended after the lock's 9 lines in /opt/ncs3-4/pip-constraints.txt, the requirements install gets -c, BUILD-INFO names its sha256 (finding 2)" "$TMP/b7i.log" eval \
  '[[ $brc == 0 ]] && [[ $(head -9 "$O/pip-constraints.txt") == "$LOCKPINS" ]] \
   && [[ $(tail -n +10 "$O/pip-constraints.txt") == "$(printf "%s\n" "# from BUILD-INFO" "west==1.4.0" "pyelftools==0.32")" ]] \
   && grep -qxF "pip install --require-hashes -r $O/requirements-west.txt" "$TMP/b7i.log" \
   && grep -qF "pip install -c $O/pip-constraints.txt -r $O/ncs/zephyr/scripts/requirements-base.txt" "$TMP/b7i.log" \
   && grep -qxF "pip constraints: $O/pip-constraints.txt sha256 $(sha256sum "$O/pip-constraints.txt" | cut -d" " -f1): west'"'"'s lock (west==1.4.0 and its dependencies) + pip_constraints()" "$O/BUILD-INFO"'
runbuild "$TMP/b7i2" 'west_lock() { printf "%s\n" "west==1.4.0 \\" "foo>=1.0 \\"; }; WEST_LOCK_SHA256=$(west_lock | sha256sum | cut -d" " -f1)'
check "build: a lock line that is not 'name==version \\' (cannot go into -c) -> fails before the venv (NRF-8 TOP 2)" "$TMP/b7i2" eval \
  '[[ $brc != 0 ]] && grep -qF "the west lock has requirement lines that are not" "$TMP/b7i2" && ! grep -q "^pip " "$B/log"'
runbuild "$TMP/b7j" 'pip_constraints() { printf "%s\n" "# only a comment" ""; }'
check "build: a pip_constraints() with only comments/blank lines counts as empty -> BUILD-INFO says 'lock … only'" "$TMP/b7j" eval \
  '[[ $brc == 0 ]] && [[ $(head -9 "$O/pip-constraints.txt") == "$LOCKPINS" ]] && grep -qF "and its dependencies) only (pip_constraints() is empty" "$O/BUILD-INFO"'
runbuild "$TMP/b7k" 'pip_constraints() { printf "%s\n" "West == 1.3.0"; }'
check "build: pip_constraints() names another west -> fails before the venv (NRF-6 new finding 3)" "$TMP/b7k" eval \
  '[[ $brc != 0 ]] && grep -qF "pip_constraints() names another west than 1.4.0: West == 1.3.0" "$TMP/b7k" && ! grep -q "^pip " "$B/log"'
# NRF-20 item 4: pip_constraints() lines must be name==version; a lock package only at the lock's version
runbuild "$TMP/b7k2" 'pip_constraints() { printf "%s\n" "# c" "foo>=1.0" "bar==1.0 --hash=sha256:00" "ok==1"; }'
check "build (NRF-20 item 4): pip_constraints() lines that are not name==version (a range, a hash) -> fails naming them, before the venv" "$TMP/b7k2" eval \
  '[[ $brc != 0 ]] && grep -qF "pip_constraints() has lines that are not '"'"'name==version'"'"': foo>=1.0, bar==1.0 --hash=sha256:00" "$TMP/b7k2" && ! grep -q "^pip " "$B/log"'
runbuild "$TMP/b7k3" 'pip_constraints() { printf "%s\n" "PyYAML==6.0.2" "ruamel.yaml==0.19.1"; }'
check "build (NRF-20 item 4): pip_constraints() pins a lock package at another version (PyYAML 6.0.2 vs pyyaml 6.0.3, PEP 503 names) -> fails naming it; the same version (ruamel.yaml) is not named" "$TMP/b7k3" eval \
  '[[ $brc != 0 ]] && grep -qF "pins a package of west'"'"'s lock at another version: PyYAML==6.0.2 (lock: 6.0.3)" "$TMP/b7k3" && ! grep -qF "ruamel.yaml==0.19.1 (lock" "$TMP/b7k3" && ! grep -q "^pip " "$B/log"'
runbuild "$TMP/b7k4" 'pip_constraints() { printf "%s\n" "Ruamel_Yaml==0.19.1" "six==1.17.0"; }'
check "build (NRF-20 item 4): lock packages at the lock's versions (any spelling) -> rc 0" "$TMP/b7k4" eval '[[ $brc == 0 ]]'
runbuild "$TMP/b6r" "NCS_COMMIT=$(var "$PLUGIN" NCS_COMMIT | cut -d'"' -f2)"
check "build (NRF-20 item 4): the plugin's real NCS_COMMIT against the fake tag commit 1111… -> fails right after west init naming both" "$TMP/b6r" eval \
  '[[ $brc != 0 ]] && grep -qF "v3.4.3 is commit 1111111111111111111111111111111111111111, not NCS_COMMIT 6df3695c42f7e3d0ae1d1a2632b3754c49e934f8" "$TMP/b6r" && ! grep -qF "west update" "$B/log"'
runbuild "$TMP/b7l" "" FAKE_HASH_RC=1
cp "$B/log" "$TMP/b7l.log"
check "build: the hashed west install fails (e.g. no hash for this Python) -> fails loudly naming Python 3.12 and this python, before west init" "$TMP/b7l" eval \
  '[[ $brc != 0 ]] && grep -qF "pip install --require-hashes of zephyr'"'"'s west lock failed" "$TMP/b7l" && grep -qF "compiled for Python 3.12" "$TMP/b7l" \
   && grep -qF "this is Python 3." "$TMP/b7l" && ! grep -q "^west init" "$TMP/b7l.log"'
runbuild "$TMP/b7m2" "" FAKE_WESTV=1.5.0
check "build: the venv has another west after the hashed install -> fails naming both" "$TMP/b7m2" eval '[[ $brc != 0 ]] && grep -qF "the venv has west '"'"'1.5.0'"'"', not 1.4.0" "$TMP/b7m2"'
runbuild "$TMP/b7n2" 'west_lock() { printf "west==1.4.0 \\\\\n    --hash=sha256:%s\n" "$(printf "0%.0s" {1..64})"; }'
check "build: west_lock() edited (no longer the facts file) -> fails naming WEST_LOCK_SHA256, nothing installed" "$TMP/b7n2" eval \
  '[[ $brc != 0 ]] && grep -qF "west_lock() does not match WEST_LOCK_SHA256" "$TMP/b7n2" && ! grep -q "^pip " "$B/log"'
runbuild "$TMP/b7" "" FAKE_ZV=4.3.0
check "build: the workspace's Zephyr is not 4.4 -> fails naming both" "$TMP/b7" eval '[[ $brc != 0 ]] && grep -qF "brings Zephyr 4.3.0, not 4.4" "$TMP/b7"'
runbuild "$TMP/b7b" "" FAKE_ZV=4.4.7
check "build: Zephyr 4.4.7 (another 4.4.x) passes (ZEPHYR_EXPECT 4.4)" "$TMP/b7b" eval '[[ $brc == 0 ]] && grep -qxF "zephyr 4.4.7" "$O/BUILD-INFO"'
runbuild "$TMP/b8" "" FAKE_NRFV=3.4.2
cp "$B/log" "$TMP/b8.log"
check "build: nrf/VERSION (KEY = value lines) other than 3.4.3 -> fails right after west init, before west update; 3.4.3 passes" "$TMP/b8" eval \
  '[[ $brc != 0 ]] && grep -qF "says 3.4.2, not 3.4.3" "$TMP/b8" && ! grep -qF "west update" "$TMP/b8.log" && { runbuild "$TMP/b8b" "" FAKE_NRFV=3.4.3; [[ $brc == 0 ]]; }'
runbuild "$TMP/b8c" "" FAKE_NRFV_RAW=3.4.3
check "build: nrf/VERSION as one bare line '3.4.3' (not the real format) -> fails, names the format" "$TMP/b8c" eval \
  '[[ $brc != 0 ]] && grep -qF "nrf/VERSION missing or not in the expected format" "$TMP/b8c"'
runbuild "$TMP/b8d" "" FAKE_NRFV_RAW=
check "build: no nrf/VERSION -> fails" "$TMP/b8d" eval '[[ $brc != 0 ]] && grep -qF "nrf/VERSION missing" "$TMP/b8d"'
runbuild "$TMP/b9" "" FAKE_SDKV=0.17.4
check "build: zephyr/SDK_VERSION other than 1.0.1 -> fails" "$TMP/b9" eval '[[ $brc != 0 ]] && grep -qF "names SDK 0.17.4" "$TMP/b9"'
runbuild "$TMP/b9b" "" FAKE_NOSDKV=1
check "build: no zephyr/SDK_VERSION -> fails" "$TMP/b9b" eval '[[ $brc != 0 ]] && grep -qF "zephyr/SDK_VERSION missing" "$TMP/b9b"'
mkrel 1.0.0
runbuild "$TMP/b10"
check "build: the SDK's sdk_version file says another version -> fails" "$TMP/b10" eval '[[ $brc != 0 ]] && grep -qF "sdk_version says 1.0.0" "$TMP/b10"'
mkrel "" gnu
runbuild "$TMP/b10b"
check "build: toolchain tarball with top folder gnu/ -> unpacked at the SDK root, same gnu/arm-zephyr-eabi path (D-98 c)" "$TMP/b10b" eval \
  '[[ $brc == 0 && -x $O/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc && ! -e $O/zephyr-sdk-1.0.1/gnu/gnu ]]'
mkrel "" odd
runbuild "$TMP/b10c"
check "build: toolchain tarball with another top folder -> fails naming it, before west init (D-98 c)" "$TMP/b10c" eval \
  '[[ $brc != 0 ]] && grep -qF "top folder(s) '"'"'x'"'"', expected '"'"'gnu/ or arm-zephyr-eabi/'"'"'" "$TMP/b10c" && ! grep -qF "west init" "$B/log"'
mkrel "" plain "toolchain_linux-${ARCH}_arm-zephyr-eabi.tar.xz"
runbuild "$TMP/b10d"
check "build: an asset name without a kind word (toolchain_linux-…) -> toolchain at the SDK root" "$TMP/b10d" eval \
  '[[ $brc == 0 && -x $O/zephyr-sdk-1.0.1/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc ]]'
mkrel
runbuild "$TMP/b10e" "" FAKE_STB_RC=1
check "build: the build-time selftest build fails (cmake cannot find the toolchain) -> build fails naming SDK and toolchain (D-98 c)" "$TMP/b10e" eval \
  '[[ $brc != 0 ]] && grep -qF "build-time selftest" "$TMP/b10e" && grep -qF "toolchain at $O/zephyr-sdk-1.0.1/gnu/arm-zephyr-eabi/bin" "$TMP/b10e" && [[ ! -e $O/BUILD-INFO ]]'
# D-143 (host build 3): the build-time selftest must leave nothing below $P – a wrapper without
# ncs_user_cache (f84ba6e) lets the fake fall back to $P/ncs/zephyr/.cache, which build() must refuse
runbuild "$TMP/b10u" 'ncs_user_cache() { :; }'
check "build (D-143): wrappers without the \$HOME/.cache step -> Zephyr's fallback \$P/ncs/zephyr/.cache -> build fails naming it, no BUILD-INFO" "$TMP/b10u" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO && -e $O/ncs/zephyr/.cache ]] && grep -qxF -- "-- Cache files will be written to: $O/ncs/zephyr/.cache" "$TMP/b10u" \
   && grep -qF "the build-time selftest wrote Zephyr'"'"'s user cache into $O/ncs/zephyr/.cache (read-only in the image: every later build fails, D-143)" "$TMP/b10u"'
runbuild "$TMP/b10v" "" FAKE_ZC=elsewhere
check "build (D-143): Zephyr's cache somewhere else in the home (the recalled rule wrong) -> build fails naming \$HOME/.cache/zephyr and what is there" "$TMP/b10v" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "no Zephyr user cache in $BH/.cache/zephyr after the build-time selftest (D-143; the cache rule is from memory) – below $BH/.cache: other" "$TMP/b10v"'
runbuild "$TMP/b10w" "" FAKE_STB_WRITE=1
check "build (D-143): the selftest writes another file below \$P (a .pyc) -> build fails naming it, no BUILD-INFO" "$TMP/b10w" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "the build-time selftest wrote below $O, which is read-only at run time" "$TMP/b10w" && grep -qF "$O/ncs/zephyr/scripts/__pycache__/fake.pyc" "$TMP/b10w"'
runbuild "$TMP/b10x" "" FAKE_STB_GIT=1
check "build (D-143): a selftest write below a .git folder (git's index refresh) is listed, not refused -> rc 0" "$TMP/b10x" eval \
  '[[ $brc == 0 && -s $O/BUILD-INFO ]] && grep -qF "ncs3-4: the build-time selftest wrote below .git (allowed, git'"'"'s index refresh): " "$TMP/b10x" && grep -qF "$O/ncs/zephyr/.git/index" "$TMP/b10x"'
# D-147 (host build 4 :4933; key MEASURED on host build 5b :5018-5029): build() pre-sets zephyr.base with
# 'west config' before the stamp (NRF-20 item 1), logs the selftest's .west/config diff always, and a
# selftest write to .west/config fails the build (no exemption any more)
check "build (D-147, NRF-20 item 1): 'west config zephyr.base zephyr' in the workspace after west update and before the selftest; reads back zephyr; the file logged with its sha256 = host build 5b's post-selftest file (the fakes write configparser's format)" "$TMP/b1" eval \
  '[[ $brc_b1 == 0 ]] && grep -qxF "west config zephyr.base zephyr (cwd $OV1/ncs)" "$TMP/b1.log" && grep -qxF "west config zephyr.base (cwd $OV1/ncs)" "$TMP/b1.log" \
   && [[ $(grep -n "^west update" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "^west config zephyr.base zephyr" "$TMP/b1.log" | cut -d: -f1) ]] \
   && [[ $(grep -n "^west config zephyr.base zephyr" "$TMP/b1.log" | cut -d: -f1) -lt $(grep -n "^west build -b xiao_ble" "$TMP/b1.log" | cut -d: -f1) ]] \
   && grep -qxF "ncs3-4: $OV1/ncs/.west/config after '"'"'west config zephyr.base zephyr'"'"' (D-147): sha256 $WEST_CFG_5B_SHA256, identical to host build 5b'"'"'s post-selftest file:" "$TMP/b1" \
   && grep -qxF "  | [zephyr]" "$TMP/b1" && grep -qxF "  | base = zephyr" "$TMP/b1" && grep -qxF "  | project-filter = -matter" "$TMP/b1" \
   && [[ $(sha256sum <"$OV1/ncs/.west/config" | cut -d" " -f1) == "$WEST_CFG_5B_SHA256" ]] && grep -qxF "WEST_CFG_5B_SHA256=\"79a3a552e12b02b816d966caf0c9689708dfde1d812271e599c76ef467b33943\"" "$PLUGIN"'
check "build (D-147, NRF-20 item 1): FAKE_WCFG=once (default, b1) – the selftest writes nothing: header and '(no change: identical)' logged right after the selftest, before its cache line (NRF-19 TOP 1), no exemption, rc 0" "$TMP/b1" eval \
  '[[ $brc_b1 == 0 ]] && grep -qxF "ncs3-4: .west/config changed by the selftest:" "$TMP/b1" && grep -qE "^  sha256 before ([0-9a-f]{64}), after \1$" "$TMP/b1" \
   && grep -qxF "  (no change: identical)" "$TMP/b1" && ! grep -qF "exempt" "$TMP/b1" && ! grep -qF "ONLY path" "$PLUGIN" \
   && [[ $(grep -n "^west-ncs: UF2 ok – $TMP/dl/zb/" "$TMP/b1" | cut -d: -f1) -lt $(grep -n "^ncs3-4: .west/config changed by the selftest:" "$TMP/b1" | cut -d: -f1) ]] \
   && [[ $(grep -n "^ncs3-4: .west/config changed by the selftest:" "$TMP/b1" | cut -d: -f1) -lt $(grep -n "^ncs3-4: build-time selftest: Zephyr user cache" "$TMP/b1" | cut -d: -f1) ]] \
   && [[ ! -e $TMP/dl/west-config.before ]]'
runbuild "$TMP/b12n" "" FAKE_WCFG=none
check "build (D-147): FAKE_WCFG=none – the header and '(no change: identical)' are still logged, rc 0" "$TMP/b12n" eval \
  '[[ $brc == 0 ]] && grep -qxF "ncs3-4: .west/config changed by the selftest:" "$TMP/b12n" && grep -qxF "  (no change: identical)" "$TMP/b12n"'
runbuild "$TMP/b12e" "" FAKE_WCFG=every
check "build (D-147, NRF-20 item 1): FAKE_WCFG=every (west rewrites the file on every run) -> build FAILS naming .west/config and the pre-set, no BUILD-INFO" "$TMP/b12e" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "the build-time selftest wrote $O/ncs/.west/config although zephyr.base was pre-set" "$TMP/b12e" && grep -qxF "  (no change: identical)" "$TMP/b12e"'
runbuild "$TMP/b12o" "" FAKE_WCFG=otherkey
check "build (D-147, NRF-20 item 1): the selftest writes another key ([fake] key = 1) -> the diff is logged (+[fake], +key = 1), build FAILS naming .west/config, no BUILD-INFO" "$TMP/b12o" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qxF "  +[fake]" "$TMP/b12o" && grep -qxF "  +key = 1" "$TMP/b12o" && grep -qxF "  --- before $O/ncs/.west/config" "$TMP/b12o" \
   && grep -qF "wrote $O/ncs/.west/config although zephyr.base was pre-set" "$TMP/b12o"'
runbuild "$TMP/b12s" "" FAKE_WCFG=sibling
check "build (D-147): the selftest writes another file below .west -> build fails naming it and the .west folder, not .west/config, no BUILD-INFO" "$TMP/b12s" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "the build-time selftest wrote below $O, which is read-only at run time" "$TMP/b12s" \
   && grep -qF "$O/ncs/.west/config.fake-bak" "$TMP/b12s" && grep -qE "(: |, )$O/ncs/\.west(, |$)" "$TMP/b12s" && ! grep -qE "(: |, )$O/ncs/\.west/config(, |$)" "$TMP/b12s"'
runbuild "$TMP/b12m" "" FAKE_NOWCFG=1
check "build (D-147): no .west/config after west init -> build fails before the pre-set and the selftest naming it" "$TMP/b12m" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "no $O/ncs/.west/config after west init and west config (west'"'"'s local config; D-147)" "$TMP/b12m" && ! grep -qF "build -b xiao_ble --no-sysbuild -d" "$B/log" && ! grep -qF "config zephyr.base" "$B/log"'
runbuild "$TMP/b12z" "" FAKE_ZB_RB=zephyrx
check "build (D-147, NRF-20 item 1): zephyr.base does not read back as zephyr -> fails before the selftest" "$TMP/b12z" eval \
  '[[ $brc != 0 ]] && grep -qF "zephyr.base reads back as '"'"'zephyrx'"'"', not zephyr (D-147)" "$TMP/b12z" && ! grep -qF "build -b xiao_ble --no-sysbuild -d" "$B/log"'
runbuild "$TMP/b12y" "" FAKE_ZBSET_RC=2
check "build (D-147, NRF-20 item 1): 'west config zephyr.base zephyr' fails -> build fails naming it, before the selftest" "$TMP/b12y" eval \
  '[[ $brc != 0 ]] && grep -qF "west config zephyr.base zephyr in $O/ncs failed (D-147)" "$TMP/b12y" && ! grep -qF "build -b xiao_ble --no-sysbuild -d" "$B/log"'
runbuild "$TMP/b12x" "WEST_CFG_5B_SHA256=$H64"
check "build (D-147, NRF-20 item 1): a pre-set file other than build 5b's -> logged as NOT identical (informational), rc 0" "$TMP/b12x" eval \
  '[[ $brc == 0 ]] && grep -qF "NOT identical to host build 5b'"'"'s post-selftest file (sha256 $H64) – informational" "$TMP/b12x"'
# NRF-21 F.3: a write the mtime check cannot see (mtime set back to the stamp) -> the sha256 check fails the build
runbuild "$TMP/b12t" "" FAKE_WCFG=stealth FAKE_STAMP="$TMP/dl/selftest.stamp"
check "build (NRF-21 F.3): the selftest rewrites .west/config with another key and sets its mtime back to the stamp (touch -r) -> not listed by find -newer, but the sha256 differs -> the diff (+[fake]) is logged, then the build FAILS naming both sha256s, no BUILD-INFO" "$TMP/b12t" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qxF "  +[fake]" "$TMP/b12t" && grep -qxF "[fake]" "$O/ncs/.west/config" && ! grep -qF "wrote $O/ncs/.west/config although" "$TMP/b12t" \
   && h=$(sha256sum <"$O/ncs/.west/config" | cut -d" " -f1) && grep -qF "the build-time selftest changed $O/ncs/.west/config although zephyr.base was pre-set (sha256 before $WEST_CFG_5B_SHA256, after $h; not newer than the stamp" "$TMP/b12t" \
   && [[ $(grep -n "^  +\[fake\]$" "$TMP/b12t" | cut -d: -f1) -lt $(grep -n "^ncs3-4: the build-time selftest changed" "$TMP/b12t" | cut -d: -f1) ]]'
runbuild "$TMP/b12d" 'command() { if [ "$1 ${2-}" = "-v diff" ]; then return 1; fi; builtin command "$@"; }' FAKE_WCFG=otherkey
check "build (D-147): diff missing from the image -> both files printed in full (before '<', after '>') before the build fails" "$TMP/b12d" eval \
  '[[ $brc != 0 ]] && grep -qxF "  (diff not in the image) before:" "$TMP/b12d" && grep -qxF "  < path = nrf" "$TMP/b12d" && grep -qxF "  > [fake]" "$TMP/b12d" && ! grep -qxF "  < [fake]" "$TMP/b12d"'
runbuild "$TMP/b10f" "" FAKE_STB_BASE=0x0
check "build: the build-time selftest's UF2 at 0x0 -> build fails (wrapper exit 3)" "$TMP/b10f" eval \
  '[[ $brc != 0 ]] && grep -qF "$GUARD_TEXT" "$TMP/b10f" && grep -qF "build-time selftest" "$TMP/b10f"'
# NRF-19 TOP 1: the .west/config diff on the selftest's fail paths too, before the fail line
runbuild "$TMP/b10g" "" FAKE_STB_BASE=0x0 FAKE_WCFG=otherkey
check "build (NRF-19 TOP 1): the selftest writes .west/config and then fails (wrapper exit 3) -> the diff (+[fake], +key = 1) is logged BEFORE the fail line, which names rc 3" "$TMP/b10g" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qxF "ncs3-4: .west/config changed by the selftest:" "$TMP/b10g" && grep -qxF "  +[fake]" "$TMP/b10g" \
   && f=$(grep -n "^ncs3-4: the build-time selftest (west-ncs build -b xiao_ble --no-sysbuild selftest-zephyr) failed (rc 3)" "$TMP/b10g" | cut -d: -f1) && [[ -n $f ]] \
   && [[ $(grep -n "^ncs3-4: .west/config changed by the selftest:" "$TMP/b10g" | cut -d: -f1) -lt $f && $(grep -n "^  +\[fake\]$" "$TMP/b10g" | cut -d: -f1) -lt $f ]]'
check "build (NRF-19 TOP 1): the selftest fails before west touches anything (b10e) -> header and '(no change: identical)' still logged before the fail line" "$TMP/b10e" eval \
  'f=$(grep -n "^ncs3-4: the build-time selftest (west-ncs build" "$TMP/b10e" | cut -d: -f1) && [[ -n $f ]] \
   && [[ $(grep -n "^ncs3-4: .west/config changed by the selftest:" "$TMP/b10e" | cut -d: -f1) -lt $f && $(grep -n "^  (no change: identical)$" "$TMP/b10e" | cut -d: -f1) -lt $f ]]'
runbuild "$TMP/b11" "" FAKE_NOREQ=1
check "build: a requirements file missing -> fails naming it" "$TMP/b11" eval '[[ $brc != 0 ]] && grep -qF "zephyr/scripts/requirements-base.txt missing" "$TMP/b11"'
runbuild "$TMP/b11b" "" "FAKE_NRF_INC=-r ../../zephyr/scripts/requirements-base.txt"
check "build: nrf's file includes zephyr's requirements-base.txt -> allowed, rc 0" "$TMP/b11b" eval '[[ $brc == 0 ]]'
runbuild "$TMP/b11c" "" "FAKE_NRF_INC=-r ../../zephyr/scripts/requirements.txt"
check "build: nrf's file includes zephyr's umbrella requirements.txt -> fails before pip, names the left-out files (D-98 f)" "$TMP/b11c" eval \
  '[[ $brc != 0 ]] && grep -qF "pull in a left-out zephyr file" "$TMP/b11c" && grep -qF "zephyr/scripts/requirements-extras.txt" "$TMP/b11c" && [[ $(grep -c "^pip install" "$B/log") == 1 ]]'
runbuild "$TMP/b11d" "" "FAKE_NRF_INC=--requirement=../../zephyr/scripts/requirements-compliance.txt"
check "build: an include in --requirement=FILE form of a left-out file -> fails" "$TMP/b11d" eval '[[ $brc != 0 ]] && grep -qF "requirements-compliance.txt" "$TMP/b11d"'
runbuild "$TMP/b11e" "" "FAKE_NRF_INC=-r nothere.txt"
check "build: an included requirement file that is missing -> fails" "$TMP/b11e" eval '[[ $brc != 0 ]] && grep -qF "requirement file" "$TMP/b11e" && grep -qF "nothere.txt missing" "$TMP/b11e"'
runbuild "$TMP/b11f" "" FAKE_NOFAM=1
check "build: no uf2families.json next to the workspace's uf2conv.py -> fails naming it, before the wrappers (NRF-6 Q2)" "$TMP/b11f" eval \
  '[[ $brc != 0 ]] && grep -qF "no uf2families.json next to $O/ncs/zephyr/scripts/build/uf2conv.py" "$TMP/b11f" && [[ ! -e $O/bin/west-ncs ]]'
runbuild "$TMP/b12" "" FAKE_LEAK=1
check "build: a file naming the scratch folder -> fails naming the file" "$TMP/b12" eval '[[ $brc != 0 ]] && grep -qF "name the discarded $TMP/dl" "$TMP/b12" && grep -qF leak.txt "$TMP/b12"'

# D-139 (CONFIRMED DEFECT, host build 2): item 1 – only the known dangling bsim link is deleted; item 2 –
# build() fails before BUILD-INFO on any symlink setup's image check would reject
check "build: the known dangling bsim link (tools/bsim/Makefile -> components/common/Makefile) deleted after west update, the rest of bsim kept; BUILD-INFO: count 1 and the link (D-139 item 1)" "$OV1/BUILD-INFO" eval \
  '[[ ! -L $OV1/ncs/tools/bsim/Makefile && -f $OV1/ncs/tools/bsim/west.yml ]] && grep -qxF "bsim dangling symlinks removed (D-139): 1" "$OV1/BUILD-INFO" \
   && grep -qxF "  removed ncs/tools/bsim/Makefile -> components/common/Makefile" "$OV1/BUILD-INFO" && [[ -z $(find "$OV1" -xtype l) ]]'
check "build: BSIM_KNOWN_DANGLING names exactly the one link setup rejected on host build 2 (log :4998); bsim is not project-filtered (D-139)" - eval \
  '[[ $(grep -c "^BSIM_KNOWN_DANGLING=" "$PLUGIN") == 1 ]] && grep -qxF "BSIM_KNOWN_DANGLING=(tools/bsim/Makefile=components/common/Makefile)" "$PLUGIN" \
   && grep -qxF "west config manifest.project-filter -- -matter (cwd $OV1/ncs)" "$TMP/b1.log" && ! grep -qE "^[^#]*project-filter[^#]*bsim" "$PLUGIN"'
runbuild "$TMP/b13" "" FAKE_BSIM=none
check "build: no bsim in the workspace -> rc 0, BUILD-INFO count 0, no 'removed' line" "$TMP/b13" eval \
  '[[ $brc == 0 ]] && grep -qxF "bsim dangling symlinks removed (D-139): 0" "$O/BUILD-INFO" && ! grep -q "^  removed " "$O/BUILD-INFO"'
runbuild "$TMP/b13b" "" FAKE_BSIM=resolves
check "build: the bsim link resolves (its target exists) -> kept, rc 0, count 0" "$TMP/b13b" eval \
  '[[ $brc == 0 && -L $O/ncs/tools/bsim/Makefile ]] && grep -qxF "bsim dangling symlinks removed (D-139): 0" "$O/BUILD-INFO"'
runbuild "$TMP/b13c" "" FAKE_BSIM=other
check "build: the bsim Makefile dangles to ANOTHER target -> not deleted, build fails before BUILD-INFO naming it (item 2)" "$TMP/b13c" eval \
  '[[ $brc != 0 && -L $O/ncs/tools/bsim/Makefile && ! -e $O/BUILD-INFO ]] \
   && grep -qF "ncs3-4: dangling symlinks below $O – claude-box-setup'"'"'s image check would reject the image ('"'"'symlink dangles'"'"')" "$TMP/b13c" \
   && grep -qF "$O/ncs/tools/bsim/Makefile" "$TMP/b13c"'
runbuild "$TMP/b14" "" FAKE_LINK=dangle
check "build: west update leaves another dangling link -> build fails before BUILD-INFO with the item-2 message naming it (D-139 item 2)" "$TMP/b14" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "ncs3-4: dangling symlinks below $O – claude-box-setup'"'"'s image check would reject the image" "$TMP/b14" \
   && grep -qF "$O/ncs/modules/lib/fake/dead" "$TMP/b14" && grep -qF "west-ncs: UF2 ok" "$TMP/b14"'
runbuild "$TMP/b14b" "" FAKE_LINK=out
check "build: a link that resolves outside the allowed places (into /tmp, outside \$P) -> build fails before BUILD-INFO, link_audit names it 'out' (setup's 'symlink resolves into /tmp, …')" "$TMP/b14b" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qF "symlinks below $O that claude-box-setup'"'"'s image check would reject (D-139): out $O/ncs/modules/lib/fake/out -> $TMP/elsewhere" "$TMP/b14b"'
runbuild "$TMP/b14c" "" FAKE_LINK=runtime
check "build: a link to /dev/null (a run-time target setup allows) -> rc 0" "$TMP/b14c" eval '[[ $brc == 0 && -L $O/ncs/modules/lib/fake/null ]]'
# link_audit on its own: the cases of setup's lchk; P set to the test tree
LA=$TMP/la; mkdir -p "$LA/p/a/b" "$LA/q"
ln -s b "$LA/p/a/ok"; ln -s ../a/b/nothere "$LA/p/a/dang"; ln -s y "$LA/p/a/x"; ln -s x "$LA/p/a/y"; ln -s /dev/null "$LA/p/a/null"
ln -s /dev/fd/3 "$LA/p/a/fd"; ln -s /proc/self/fd/x "$LA/p/a/badfd"; ln -s "$LA/q" "$LA/p/a/outabs"; ln -s ../../q "$LA/p/a/outrel"
ln -s ok "$LA/p/a/chain"; ln -s /home "$LA/p/a/home"
( source "$TMP/plugin.sh"; P=$LA/p; link_audit "$LA/p" "$LA/list" ) >"$TMP/la.out" 2>&1
check "link_audit (D-139 item 2): dangling, loop (both links), out (absolute and relative into /tmp, /home, /proc/self/fd/x) reported; ok, chain, /dev/null, /dev/fd/3 not; list file removed" "$TMP/la.out" eval \
  '[[ $(wc -l < "$TMP/la.out") == 7 ]] && grep -qxF "dangling $LA/p/a/dang -> ../a/b/nothere" "$TMP/la.out" \
   && grep -qxF "loop $LA/p/a/x -> y" "$TMP/la.out" && grep -qxF "loop $LA/p/a/y -> x" "$TMP/la.out" \
   && grep -qxF "out $LA/p/a/outabs -> $LA/q" "$TMP/la.out" && grep -qxF "out $LA/p/a/outrel -> ../../q" "$TMP/la.out" \
   && grep -qxF "out $LA/p/a/home -> /home" "$TMP/la.out" && grep -qxF "out $LA/p/a/badfd -> /proc/self/fd/x" "$TMP/la.out" && [[ ! -e $LA/list ]]'
# at least as strict as setup: the same forbidden and run-time lists and the same 40-hop limit as setup's lchk
lpat() { grep -oE '(/[^ )|]*\|)*/[^ )|]*\) return 0' | sort; }
check "link_audit uses setup's lchk lists (forbidden prefixes, run-time targets) and its 40-hop limit word for word (D-139 item 2)" - eval \
  '[[ -n $(sed -n "/^lchk=/,/^done'"'"'/p" "$SETUP" | lpat) && $(sed -n "/^lchk=/,/^done'"'"'/p" "$SETUP" | lpat) == "$(sed -n "/^link_audit() {/,/^}/p" "$PLUGIN" | lpat)" ]] \
   && sed -n "/^lchk=/,/^done'"'"'/p" "$SETUP" | grep -qF "if [ \"\$hops\" -gt 40 ]; then st=loop; break; fi" \
   && sed -n "/^link_audit() {/,/^}/p" "$PLUGIN" | grep -qF "if [ \"\$hops\" -gt 40 ]; then st=loop; break; fi"'

# NRF-15 TOP 1: link_audit resolves in the live build root – a path into /dev (other than setup's exact
# run-time strings) or into the RUN's bind-mounted /etc/hosts, /etc/resolv.conf, /etc/hostname may be
# missing in the committed image, so it is reported 'dangling' even though it resolves here
LB=$TMP/lb; mkdir -p "$LB/p"
ln -s /dev/ptmx "$LB/p/ptmx"; ln -s /dev/pts "$LB/p/pts"; ln -s /etc/resolv.conf "$LB/p/resolv"; ln -s /etc/hosts "$LB/p/hosts"; ln -s /etc/hostname "$LB/p/hostname"
ln -s /dev/null "$LB/p/null"; ln -s /dev/fd/3 "$LB/p/fd"; ln -s /dev/shm "$LB/p/shm"; ln -s /etc/passwd "$LB/p/passwd"
( source "$TMP/plugin.sh"; P=$LB/p; link_audit "$LB/p" "$LB/list" ) >"$TMP/lb.out" 2>&1
check "link_audit (NRF-15 TOP 1): /dev/ptmx, /dev/pts, /etc/resolv.conf, /etc/hosts, /etc/hostname -> 'dangling' (live mounts); /dev/null, /dev/fd/3 ok; /dev/shm 'out'; /etc/passwd ok" "$TMP/lb.out" eval \
  '[[ $(wc -l < "$TMP/lb.out") == 6 ]] && grep -qxF "dangling $LB/p/ptmx -> /dev/ptmx" "$TMP/lb.out" && grep -qxF "dangling $LB/p/pts -> /dev/pts" "$TMP/lb.out" \
   && grep -qxF "dangling $LB/p/resolv -> /etc/resolv.conf" "$TMP/lb.out" && grep -qxF "dangling $LB/p/hosts -> /etc/hosts" "$TMP/lb.out" \
   && grep -qxF "dangling $LB/p/hostname -> /etc/hostname" "$TMP/lb.out" && grep -qxF "out $LB/p/shm -> /dev/shm" "$TMP/lb.out"'
# NRF-15 TOP 2: the plugin sha256 and the freeze sha256 in the build log, also when the image is rejected
PSHA=$(sha256sum <"$PLUGIN" | cut -d' ' -f1)
check "build log (NRF-15 TOP 2): the plugin's sha256 first, the west-freeze sha256 + project count after the freeze (run b1)" "$TMP/b1" eval \
  '[[ $(grep -m1 "^ncs3-4: " "$TMP/b1") == "ncs3-4: plugin $OV1/.plugin sha256 $PSHA" ]] && grep -qxF "ncs3-4: west-freeze sha256 $FZ, 0 projects" "$TMP/b1"'
runbuild "$TMP/b7h" "NCS_FREEZE_SHA256=$FZ" FAKE_FREEZE_X=-moved
FZM=$(printf '%s\n' "manifest: {projects: [fake-moved]}" | sha256sum | cut -d' ' -f1)
check "build log (NRF-15 TOP 2): a freeze mismatch (image rejected, no BUILD-INFO) still logs both sha256 lines" "$TMP/b7h" eval \
  '[[ $brc != 0 && ! -e $O/BUILD-INFO ]] && grep -qxF "ncs3-4: plugin $O/.plugin sha256 $PSHA" "$TMP/b7h" && grep -qxF "ncs3-4: west-freeze sha256 $FZM, 0 projects" "$TMP/b7h" \
   && grep -qF "not NCS_FREEZE_SHA256 $FZ" "$TMP/b7h"'

# ---- 5. verify() against fakes (the image of run b1, made read-only like the image)
runbuild "$TMP/bv"; OV=$O; chmod -R a-w "$OV"
V=$TMP/fv; mkdir -p "$V"
for t in arm-none-eabi-gcc cmake ninja dtc; do printf '#!/bin/sh\necho "fake %s 1.0"\n' "$t" >"$V/$t"; done
# fake make: 'make -C DIR' writes DIR/build/selftest.uf2 (FAKE_BARE_BASE, default 0x27000; SP 0x20040000)
printf '#!/bin/bash\n[ "$1" = --version ] && { echo "GNU Make 4.4.1"; exit 0; }\nmkdir -p "$2/build"; "%s" "$2/build/selftest.uf2" "${FAKE_BARE_BASE:-0x27000}" 0xADA52840 "${FAKE_BARE_SP:-0x20040000}"\n' "$F/mkuf2" >"$V/make"
printf '#!/bin/bash\n[ -n "${FAKE_NET-}" ] && exit 0\nexit 7\n' >"$V/curl"
printf '#!/bin/bash\n[ -n "${FAKE_GIT_REFUSE-}" ] && exit 128\necho 1111\n' >"$V/git"
chmod 755 "$V"/*
# the image's venv west (verify reaches it through the built west-ncs): build writes the UF2 like a
# --no-sysbuild (DIR/zephyr) or a sysbuild build (DIR/zs/zephyr), .config and zephyr.dts
chmod u+w "$OV/venv/bin"; chmod u+w "$OV/venv/bin/west" 2>/dev/null
# Without -d (NRF-6 new finding 1): the cwd if it holds CMakeCache.txt (a re-run keeps the cached
# sysbuild choice), else ./build; 'config build.dir-fmt' unset (rc 1). Misbehaving on purpose:
# FAKE_ND=elsewhere (no -d: writes ./out), FAKE_ND=nocwd (in a build folder: writes ./build again),
# FAKE_CFG_RC (config's status), FAKE_HELP=old ('build -h' without --cmake-only)
# FAKE_VER_WMSG (NRF-19 TOP 3): '--version' also prints a refused write of .west/config with the path
# on the NEXT line (split13: Errno 13 / Permission denied; split30: Errno 30 / Read-only file system),
# or names the path with no error (pathonly), rc 0; bigfill (NRF-21 F.1): the refused write first
# (Errno 13, one line), then 3000 filler lines (about 230 KiB, far above a 64 KiB pipe buffer), rc 0. FAKE_SLEEP=N (NRF-19 TOP 2): a build prints a
# cmake and a ninja line, then sleeps N s and exits 1 (a hung build that setup's timeout kills)
cat >"$OV/venv/bin/west" <<EOF
#!/bin/bash
case \$1 in
  --version) echo "West version: v9.9"
             case \${FAKE_VER_WMSG-} in
               split13) printf "FATAL ERROR: [Errno 13] Permission denied:\\n  '%s'\\n" "$OV/ncs/.west/config" >&2 ;;
               split30) printf "OSError: [Errno 30] Read-only file system:\\n  '%s'\\n" "$OV/ncs/.west/config" >&2 ;;
               pathonly) echo "west: local config $OV/ncs/.west/config" >&2 ;;
               bigfill) echo "FATAL ERROR: [Errno 13] Permission denied: '$OV/ncs/.west/config'" >&2
                        for i in \$(seq 3000); do printf 'west: filler line %05d – nothing to see here, just a long and chatty west output\n' "\$i"; done ;;
             esac
             exit 0 ;;
  list) exit 0 ;;
  config) [ -n "\${FAKE_CFG_RC-}" ] && exit "\$FAKE_CFG_RC"; exit 1 ;;
  build) ;;
  *) exit 0 ;;
esac
for a in "\$@"; do case \$a in -h|--help)
  echo "usage: west build [-h] [-b BOARD] [-d BUILD_DIR] [-t TARGET] [-p {auto,always,never}] ..."
  echo "  -t TARGET, --target TARGET"
  [ "\${FAKE_HELP-}" = old ] || echo "  --cmake-only          just run cmake; don't build"
  exit 0 ;; esac; done
# west's local config (D-147, fakewcfg), then cmake configure: Zephyr's user cache (D-143) – in the
# read-only image's fallback it fails like host build 3
"$F/fakewcfg"
"$F/fakezc" || exit 1
[ -n "\${FAKE_SLEEP-}" ] && { echo "-- Configuring done (fake, FAKE_SLEEP)"; echo "[1/200] Building C object (fake, FAKE_SLEEP)"; sleep "\$FAKE_SLEEP"; exit 1; }
d="" sb=1 prev=""
for a in "\$@"; do [ "\$prev" = 1 ] && { d=\$a; prev=""; continue; }; case \$a in -d) prev=1 ;; --no-sysbuild) sb=0 ;; esac; done
if [ -z "\$d" ]; then
  if [ -f CMakeCache.txt ]; then d=.; [ "\${FAKE_ND-}" = nocwd ] && d=build; grep -qx SB=0 CMakeCache.txt && sb=0
  else d=build; [ "\${FAKE_ND-}" = elsewhere ] && d=out; fi
fi
mkdir -p "\$d"; echo "SB=\$sb" >"\$d/CMakeCache.txt"
if [ \$sb = 0 ]; then z=\$d/zephyr; b=\${FAKE_NSB_BASE:-0x27000}; else [ -n "\${FAKE_SB_RC-}" ] && exit "\$FAKE_SB_RC"; [ -n "\${FAKE_SB_NOUF2-}" ] && exit 0; z=\$d/zs/zephyr; b=\${FAKE_SB_BASE:-0x27000}; fi
if [ \$sb = 0 ]; then nb=\${FAKE_NSB_SIZE:-700}; else nb=\${FAKE_SB_SIZE:-700}; fi
# the BLE sample (NRF-14 item 5): FAKE_BT_RC (build status), FAKE_BT_BASE (its UF2 base),
# FAKE_BT_CFG=nosdc (Zephyr's own link layer instead of the SoftDevice Controller) or nobt (no CONFIG_BT)
bt=0; case " \$* " in *"/samples/bluetooth/"*) bt=1; [ -n "\${FAKE_BT_RC-}" ] && exit "\$FAKE_BT_RC"; b=\${FAKE_BT_BASE:-\$b} ;; esac
mkdir -p "\$z"; "$F/mkuf2" "\$z/zephyr.uf2" "\$b" 0xADA52840 0x20010000 "\$((b + 0x101))" "\$nb"
echo "CONFIG_FLASH_LOAD_OFFSET=\$b" >"\$z/.config"
if [ \$bt = 1 ]; then
  case \${FAKE_BT_CFG-} in
    nosdc) printf 'CONFIG_BT=y\nCONFIG_BT_LL_SW_SPLIT=y\n# CONFIG_BT_LL_SOFTDEVICE is not set\n' >>"\$z/.config" ;;
    nobt) echo "# CONFIG_BT is not set" >>"\$z/.config" ;;
    *) printf 'CONFIG_BT=y\nCONFIG_BT_PERIPHERAL=y\nCONFIG_BT_LL_SOFTDEVICE=y\n' >>"\$z/.config" ;;
  esac
fi
printf 'code_partition: partition@27000 {\n  label = "code_partition";\n  reg = < 0x27000 0xc5000 >;\n};\n' >"\$z/zephyr.dts"
EOF
chmod 755 "$OV/venv/bin/west"; chmod a-w "$OV/venv/bin"
runverify() {  # runverify OUT [ENV…] – VPRE: a folder put first on PATH (a patched wrapper); VCACHE=1: a home with .cache;
  # NCS_COMMIT: the fake image's 1111… (as runbuild); VSNIP: shell code run after that, before verify;
  # VTIMEOUT=N: under 'timeout N' (it signals its whole process group, so the fake west and its sleep end too)
  # the home: fresh and empty every run, like setup's verify tmpfs (setup:2364) and a new claude-box-home
  local o=$1; shift; rm -rf "$TMP/work" "$TMP/vhome"; mkdir -p "$TMP/work" "$TMP/vhome"
  [ -z "${VCACHE-}" ] || mkdir "$TMP/vhome/.cache"
  ( cd "$TMP/work" && ${VTIMEOUT:+timeout "$VTIMEOUT"} env HOME="$TMP/vhome" "$@" PATH="${VPRE:+$VPRE:}$V:$OV/bin:$PATH" bash -c \
      'set -euo pipefail; source "$1"; source "$2"; P=$3; SDK_DIR=$P/zephyr-sdk-$SDK_VERSION; NCS_COMMIT=1111111111111111111111111111111111111111; eval "$4"; verify' \
      sv "$TMP/plugin.sh" "$TMP/verify.sh" "$OV" "${VSNIP-}" ) >"$o" 2>&1
  vrc=$?
}
runverify "$TMP/v1"
check "verify (fakes): rc 0; track 1 and track 2 UF2 lines, .config/.dts report, default build reported" "$TMP/v1" eval \
  '[[ $vrc == 0 ]] && grep -qF "work/bare/build/selftest.uf2: start 0x27000" "$TMP/v1" && grep -qF "SP 0x20040000" "$TMP/v1" \
   && grep -qF "work/zb1/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" && grep -qF "ncs3-4 verify: --no-sysbuild .config: CONFIG_FLASH_LOAD_OFFSET=0x27000" "$TMP/v1" \
   && grep -qF "code partition: reg = < 0x27000 0xc5000 >;" "$TMP/v1" && grep -qF "ncs3-4 verify: default build: builds, every zephyr.uf2 at 0x27000" "$TMP/v1" \
   && [[ -z $(ls -A "$TMP/work") ]]'
check "verify: the no-'-d' path (NRF-6 new finding 1): fresh folder -> build/zephyr/zephyr.uf2, inside it -> ./zephyr/zephyr.uf2, build -h lists both options" "$TMP/v1" eval \
  'grep -qF "west-ncs: UF2 ok – build/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" && grep -qF "west-ncs: UF2 ok – ./zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" \
   && grep -qF "work/nd/build/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" \
   && grep -qxF "ncs3-4 verify: no -d: build/zephyr/zephyr.uf2 and ./zephyr/zephyr.uf2 checked; west build -h lists --cmake-only and --target" "$TMP/v1"'
check "verify: one timestamp line per step (start, 1, 2, 2b, 2b incremental, 3, 4 bt, end; NRF-8 new finding 6, NRF-14 item 5)" "$TMP/v1" eval \
  '[[ $(grep -cE "^ncs3-4 verify: step (start|1 track 1|2 zb1|2b nd|2b nd incremental|3 zb2|4 bt|end) [0-9]{2}:[0-9]{2}:[0-9]{2}Z$" "$TMP/v1") == 8 ]] \
   && [[ $(grep -n "^ncs3-4 verify: step 3 zb2" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: step 4 bt" "$TMP/v1" | cut -d: -f1) ]] \
   && [[ $(grep -n "^ncs3-4 verify: step 4 bt" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: step end" "$TMP/v1" | cut -d: -f1) ]]'
check "verify: the BLE sample (NRF-14 item 5) – $BLE_SAMPLE from the workspace for xiao_ble, --no-sysbuild into work/zbt; UF2 checked by the wrapper and by verify; CONFIG_BT=y and CONFIG_BT_LL_SOFTDEVICE=y reported" "$TMP/v1" eval \
  'grep -qxF "BLE_SAMPLE=zephyr/samples/bluetooth/peripheral_hr" "$PLUGIN" \
   && grep -qF "west-ncs: UF2 ok – $TMP/work/zbt/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" && grep -qF "work/zbt/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1" \
   && [[ $(grep -c "zbt/zephyr/zephyr.uf2: start 0x27000" "$TMP/v1") == 2 ]] \
   && grep -qxF "ncs3-4 verify: BLE zephyr/samples/bluetooth/peripheral_hr: builds, UF2 ok, CONFIG_BT=y, CONFIG_BT_LL_SOFTDEVICE=y" "$TMP/v1" \
   && grep -qF "BLE_SAMPLE/CMakeLists.txt" "$PLUGIN" && grep -qF -- "--no-sysbuild -d /work/zbt \"\$P/ncs/\$BLE_SAMPLE\"" "$PLUGIN"'
check "verify (D-143): no \$P/ncs/zephyr/.cache before step 2; after it Zephyr's user cache is in the fresh home, logged as an 'ncs3-4 verify:' line" "$TMP/v1" eval \
  'grep -qxF "ncs3-4 verify: Zephyr user cache: $TMP/vhome/.cache/zephyr (1 files), none in $OV/ncs/zephyr/.cache" "$TMP/v1" \
   && grep -qxF -- "-- Cache files will be written to: $TMP/vhome/.cache/zephyr" "$TMP/v1" && [[ ! -e $OV/ncs/zephyr/.cache ]] \
   && [[ $(grep -n "^ncs3-4 verify: step 2 zb1" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: Zephyr user cache:" "$TMP/v1" | cut -d: -f1) ]] \
   && [[ $(grep -n "^ncs3-4 verify: Zephyr user cache:" "$TMP/v1" | cut -d: -f1) -lt $(grep -n -m1 "^ncs3-4 verify: step 2b nd" "$TMP/v1" | cut -d: -f1) ]]'
# host build 3 (D-143) replayed: both built wrappers without their $HOME/.cache step (as f84ba6e built
# them), a fresh home -> the fake cmake falls back to the read-only $OV/ncs/zephyr/.cache and fails;
# verify fails at step 2
PC=$TMP/pc; mkdir -p "$PC"
for w in west-ncs ncs-env; do
  grep -vF 'mkdir -p -- "$HOME/.cache"' "$OV/bin/$w" | sed '/^  echo "ncs3-4: no writable/,/^fi$/d' >"$PC/$w"; chmod 755 "$PC/$w"
done
check "mock: the patched wrappers lack only the 3 lines of the \$HOME/.cache step" - eval \
  '( for w in west-ncs ncs-env; do [[ $(diff "$OV/bin/$w" "$PC/$w" | grep -c "^<") == 3 && $(diff "$OV/bin/$w" "$PC/$w" | grep -c "^>") == 0 ]] && ! grep -qF ".cache" "$PC/$w" || exit 1; done )'
VPRE=$PC runverify "$TMP/v1k"
check "verify (D-143): host build 3's wrappers (no \$HOME/.cache step) -> verify FAILS before step 2, at the ncs-env check (NRF-17 TOP 1)" "$TMP/v1k" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: ncs-env did not create $TMP/vhome/.cache in a fresh home (D-143" "$TMP/v1k" \
   && ! grep -qF "ncs3-4 verify: step 2 zb1" "$TMP/v1k" && [[ ! -e $OV/ncs/zephyr/.cache ]]'
# NRF-17 TOP 1: each wrapper on its own – only ncs-env without the step, then only west-ncs
PC1=$TMP/pc1 PC2=$TMP/pc2; mkdir -p "$PC1" "$PC2"; cp "$PC/ncs-env" "$PC1/"; cp "$PC/west-ncs" "$PC2/"
VPRE=$PC1 runverify "$TMP/v1n"
check "verify (D-143, NRF-17 TOP 1): only ncs-env lacks the \$HOME/.cache step (west-ncs intact) -> verify FAILS at the ncs-env check, before step 1" "$TMP/v1n" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: ncs-env did not create $TMP/vhome/.cache in a fresh home (D-143" "$TMP/v1n" && ! grep -qF "ncs3-4 verify: step 1" "$TMP/v1n"'
VPRE=$PC2 runverify "$TMP/v1o"
check "verify (D-143, NRF-17 TOP 1): only west-ncs lacks the step (ncs-env intact) -> verify FAILS at the west-ncs check, after ncs-env's check passed" "$TMP/v1o" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: west-ncs did not create $TMP/vhome/.cache in a fresh home (D-143" "$TMP/v1o" && ! grep -qF "ncs-env did not create" "$TMP/v1o"'
VCACHE=1 runverify "$TMP/v1p"
check "verify (D-143): a home that already holds .cache -> verify FAILS before the first wrapper run (the check would prove nothing)" "$TMP/v1p" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: $TMP/vhome/.cache exists before the first wrapper run" "$TMP/v1p" && ! grep -qF "ncs3-4 verify: step 1" "$TMP/v1p"'
# D-147 (host build 4 :4933): the image ships .west/config with zephyr.base pre-set by build() (NRF-20
# item 1); a session's west must not write it
check "verify (D-147): the shipped .west/config holds the pre-set key; sha256 logged before and after step 2, equal, around zb1 and 2b" "$TMP/v1" eval \
  'grep -qxF "[zephyr]" "$OV/ncs/.west/config" && h=$(sha256sum <"$OV/ncs/.west/config" | cut -d" " -f1) \
   && grep -qxF "ncs3-4 verify: .west/config sha256 before step 2: $h" "$TMP/v1" && grep -qxF "ncs3-4 verify: .west/config sha256 after step 2: $h" "$TMP/v1" \
   && [[ $(grep -n "^ncs3-4 verify: .west/config sha256 before" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: step 2 zb1" "$TMP/v1" | cut -d: -f1) ]] \
   && [[ $(grep -n "^ncs3-4 verify: step 2b nd incremental" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: .west/config sha256 after" "$TMP/v1" | cut -d: -f1) ]] \
   && [[ $(grep -n "^ncs3-4 verify: .west/config sha256 after" "$TMP/v1" | cut -d: -f1) -lt $(grep -n "^ncs3-4 verify: step 3 zb2" "$TMP/v1" | cut -d: -f1) ]] \
   && ! grep -qF "Permission denied" "$TMP/v1"'
runverify "$TMP/v12e" FAKE_WCFG=every
check "verify (D-147): a west that writes .west/config on EVERY run -> its refused write on the read-only image -> verify FAILS loudly at zb1 naming the file, the image unchanged" "$TMP/v12e" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: '"'"'west-ncs build -b xiao_ble --no-sysbuild'"'"' tried to write below $OV/ncs/.west (west'"'"'s local config), read-only in every session" "$TMP/v12e" \
   && grep -qF "(D-147): FATAL ERROR: [Errno 13] Permission denied: '"'"'$OV/ncs/.west/config'"'"'" "$TMP/v12e" && ! grep -qF "ncs3-4 verify: step 2b nd" "$TMP/v12e" && [[ ! -w $OV/ncs/.west/config ]]'
# an image that ships the pre-selftest file (no key): a write-once west then writes in the first session
chmod u+w "$OV/ncs/.west/config"; cp "$OV/ncs/.west/config" "$TMP/wcfg.keep"; printf '[manifest]\npath = nrf\nfile = west.yml\n' >"$OV/ncs/.west/config"; chmod a-w "$OV/ncs/.west/config"
runverify "$TMP/v12k"
check "verify (D-147): an image whose .west/config lacks the key (write-once west, first session run) -> verify FAILS loudly naming the file" "$TMP/v12k" eval \
  '[[ $vrc != 0 ]] && grep -qF "tried to write below $OV/ncs/.west (west'"'"'s local config)" "$TMP/v12k" && grep -qF "Permission denied: '"'"'$OV/ncs/.west/config'"'"'" "$TMP/v12k"'
# the same with the file writable (the write succeeds, no error text): only the sha256 check sees it
chmod u+w "$OV/ncs/.west/config"
runverify "$TMP/v12w"
check "verify (D-147): .west/config written during step 2 without an error (writable file) -> verify FAILS on the sha256 change" "$TMP/v12w" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: $OV/ncs/.west/config changed during step 2 (" "$TMP/v12w" && grep -qF "a session'"'"'s west writes it (D-147)" "$TMP/v12w" && ! grep -qF "Permission denied" "$TMP/v12w"'
cp "$TMP/wcfg.keep" "$OV/ncs/.west/config"; chmod a-w "$OV/ncs/.west/config"
runverify "$TMP/v12r"
check "verify (D-147): the image restored (post-selftest .west/config, read-only) -> rc 0" "$TMP/v12r" eval '[[ $vrc == 0 ]] && cmp -s "$TMP/wcfg.keep" "$OV/ncs/.west/config" && [[ ! -w $OV/ncs/.west/config ]]'
# NRF-19 TOP 3: the refused-write check does not depend on line breaks, and covers the first west run
runverify "$TMP/v12s" FAKE_WCFG=every FAKE_WMSG=split
check "verify (NRF-19 TOP 3): a refused .west/config write at zb1 reported with the path on the NEXT line, rc 0 -> verify FAILS naming both lines" "$TMP/v12s" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: '"'"'west-ncs build -b xiao_ble --no-sysbuild'"'"' tried to write below $OV/ncs/.west" "$TMP/v12s" \
   && grep -qF "(D-147): FATAL ERROR: [Errno 13] Permission denied:;   '"'"'$OV/ncs/.west/config'"'"'" "$TMP/v12s" && ! grep -qF "ncs3-4 verify: step 2b nd" "$TMP/v12s"'
for m in split13 split30; do
  runverify "$TMP/v12v-$m" FAKE_VER_WMSG=$m
  check "verify (NRF-19 TOP 3): the first west run 'west-ncs --version' reports a refused .west write ($m, path on the next line, rc 0) -> verify FAILS before step 1" "$TMP/v12v-$m" eval \
    '[[ $vrc != 0 ]] && grep -qF "verify: '"'"'west-ncs --version'"'"' tried to write below $OV/ncs/.west (west'"'"'s local config)" "$TMP/v12v-$m" && ! grep -qF "ncs3-4 verify: step 1" "$TMP/v12v-$m"'
done
# NRF-21 F.1: an early refused write followed by more output than a pipe buffer holds – a 'printf | grep -q'
# under pipefail would end in SIGPIPE (rc 141) and skip the check; the bash pattern match does not
runverify "$TMP/v12f" FAKE_VER_WMSG=bigfill
check "verify (NRF-21 F.1): 'west-ncs --version' prints a refused .west write FIRST, then about 230 KiB of output, rc 0 -> verify FAILS before step 1, naming the line" "$TMP/v12f" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: '"'"'west-ncs --version'"'"' tried to write below $OV/ncs/.west (west'"'"'s local config)" "$TMP/v12f" \
   && grep -qF "(D-147): FATAL ERROR: [Errno 13] Permission denied: '"'"'$OV/ncs/.west/config'"'"'" "$TMP/v12f" && grep -qxF "west: filler line 03000 – nothing to see here, just a long and chatty west output" "$TMP/v12f" \
   && ! grep -qF "ncs3-4 verify: step 1" "$TMP/v12f" && [[ $(stat -c %s "$TMP/v12f") -gt 102400 ]]'
sed -n '/^west_cfg_write_seen() {$/,/^}$/p' "$PLUGIN" >"$TMP/wcws"
check "plugin (NRF-21 F.1): no 'printf … | grep -q' in west_cfg_write_seen (two bash [[ ]] tests instead) or in build()'s D-147 .west/config check" "$TMP/wcws" eval \
  '[[ -s $TMP/wcws ]] && ! grep -qE "\| *grep -q" "$TMP/wcws" && [[ $(grep -c "^  \[\[ " "$TMP/wcws") == 2 ]] \
   && ! grep -qF "| grep -qxF -- \"\$wcfg\"" "$PLUGIN" && grep -qF "!= *\$'"'"'\\n'"'"'\"\$wcfg\"\$'"'"'\\n'"'"'* ]]" "$PLUGIN"'
runverify "$TMP/v12p" FAKE_VER_WMSG=pathonly
check "verify (NRF-19 TOP 3): output that names .west/config with no error text -> no alarm, rc 0" "$TMP/v12p" eval '[[ $vrc == 0 ]] && grep -qF "west: local config $OV/ncs/.west/config" "$TMP/v12p"'
# NRF-19 TOP 2: zb1 streams – a build that hangs until the timeout still leaves its output in the log
VTIMEOUT=5 runverify "$TMP/v13" FAKE_SLEEP=30
check "verify (NRF-19 TOP 2): zb1 hangs and 'timeout 5' kills verify (rc 124) -> the log already holds zb1's cmake and ninja lines" "$TMP/v13" eval \
  '[[ $vrc == 124 ]] && grep -qF "ncs3-4 verify: step 2 zb1" "$TMP/v13" && grep -qxF -- "-- Cache files will be written to: $TMP/vhome/.cache/zephyr" "$TMP/v13" \
   && grep -qxF "[1/200] Building C object (fake, FAKE_SLEEP)" "$TMP/v13"'
check "verify (NRF-19 TOP 2): zb1 and both 2b builds go through tee into a file below /work, removed after; west-ncs list stays captured" - eval \
  '[[ $(grep -c "2>&1 ) | tee /work/[a-z0-9-]*\.out || rc=\$?" "$PLUGIN") == 3 ]] && [[ $(grep -c "^  out=\$(cat /work/[a-z0-9-]*\.out); rm -f /work/[a-z0-9-]*\.out$" "$PLUGIN") == 3 ]]'
runverify "$TMP/v1l" FAKE_ZC=elsewhere
check "verify (D-143): Zephyr's cache elsewhere in the home (the recalled rule wrong) -> verify FAILS after step 2 naming \$HOME/.cache/zephyr" "$TMP/v1l" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: after step 2 no Zephyr user cache in $TMP/vhome/.cache/zephyr (D-143; the rule is from memory) – below $TMP/vhome/.cache: other" "$TMP/v1l" \
   && ! grep -qF "ncs3-4 verify: step 2b nd" "$TMP/v1l"'
# an image that ships Zephyr's cache (f84ba6e's build() did): made below the read-only image and removed again
chmod u+w "$OV/ncs/zephyr"; mkdir -p "$OV/ncs/zephyr/.cache/ToolchainCapabilityDatabase"; chmod -R a-w "$OV/ncs/zephyr"
runverify "$TMP/v1m"
chmod u+w "$OV/ncs/zephyr" && chmod -R u+w "$OV/ncs/zephyr/.cache" && rm -rf "$OV/ncs/zephyr/.cache"; chmod a-w "$OV/ncs/zephyr"
check "verify (D-143): an image with \$P/ncs/zephyr/.cache -> verify FAILS before step 2 naming it; the image restored" "$TMP/v1m" eval \
  '[[ $vrc != 0 ]] && grep -qF "verify: the image holds $OV/ncs/zephyr/.cache" "$TMP/v1m" && ! grep -qF "ncs3-4 verify: step 2 zb1" "$TMP/v1m" \
   && [[ ! -e $OV/ncs/zephyr/.cache && ! -w $OV/ncs/zephyr ]]'
runverify "$TMP/v1f" FAKE_BT_CFG=nosdc
check "verify: BLE .config without CONFIG_BT_LL_SOFTDEVICE=y (Zephyr's own link layer) -> verify FAILS naming the LL it found" "$TMP/v1f" eval \
  '[[ $vrc != 0 ]] && grep -qF "BLE: zephyr/samples/bluetooth/peripheral_hr'"'"'s .config has no CONFIG_BT_LL_SOFTDEVICE=y – not NCS'"'"'s SoftDevice Controller (CONFIG_BT_LL_SW_SPLIT=y" "$TMP/v1f" \
   && ! grep -qF "ncs3-4 verify: step end" "$TMP/v1f"'
runverify "$TMP/v1g" FAKE_BT_CFG=nobt
check "verify: BLE .config without CONFIG_BT=y -> verify FAILS" "$TMP/v1g" eval '[[ $vrc != 0 ]] && grep -qF "BLE: zephyr/samples/bluetooth/peripheral_hr'"'"'s .config has no CONFIG_BT=y" "$TMP/v1g"'
runverify "$TMP/v1h" FAKE_BT_RC=1
check "verify: the BLE build fails -> verify FAILS naming it" "$TMP/v1h" eval '[[ $vrc != 0 ]] && grep -qF "BLE: west-ncs build -b xiao_ble --no-sysbuild zephyr/samples/bluetooth/peripheral_hr failed" "$TMP/v1h"'
runverify "$TMP/v1i" FAKE_BT_BASE=0x0
check "verify: the BLE image at 0x0 -> the wrapper refuses it, verify fails" "$TMP/v1i" eval \
  '[[ $vrc != 0 ]] && grep -qF "$GUARD_TEXT" "$TMP/v1i" && grep -qF "BLE: west-ncs build -b xiao_ble --no-sysbuild" "$TMP/v1i"'
# the sample missing from the image: moved away and back (the image is read-only)
BT=$OV/ncs/zephyr/samples/bluetooth
chmod u+w "$BT" "$BT/peripheral_hr" && mv "$BT/peripheral_hr" "$TMP/phr.keep"
runverify "$TMP/v1j"
mv "$TMP/phr.keep" "$BT/peripheral_hr"; chmod a-w "$BT" "$BT/peripheral_hr"
check "verify: BLE_SAMPLE missing in the workspace -> verify fails LOUDLY naming the path (from memory) before building it; sample restored read-only" "$TMP/v1j" eval \
  '[[ -f $BT/peripheral_hr/prj.conf && ! -w $BT/peripheral_hr ]] && [[ $vrc != 0 ]] && grep -qF "BLE: no sample at $OV/ncs/zephyr/samples/bluetooth/peripheral_hr (CMakeLists.txt + prj.conf) – BLE_SAMPLE is from memory" "$TMP/v1j" && ! grep -qF "zbt/zephyr" "$TMP/v1j"'
runverify "$TMP/v1b" FAKE_ND=elsewhere
check "verify: a west that builds into another folder without -d -> wrapper exit 4, verify fails naming the no-'-d' build" "$TMP/v1b" eval \
  '[[ $vrc != 0 ]] && grep -qF "no zephyr.uf2 below build was checked" "$TMP/v1b" && grep -qF "west-ncs build without -d in a fresh folder: rc 4" "$TMP/v1b"'
runverify "$TMP/v1c" FAKE_ND=nocwd
check "verify: a west that ignores the cwd build folder (writes ./build again) -> verify fails (./zephyr/zephyr.uf2 not checked)" "$TMP/v1c" eval \
  '[[ $vrc != 0 ]] && grep -qF "inside the build folder did not check ./zephyr/zephyr.uf2 alone" "$TMP/v1c"'
runverify "$TMP/v1d" FAKE_CFG_RC=2
check "verify: west config build.dir-fmt fails (rc 2) -> the wrapper refuses without -d (exit 4), verify fails" "$TMP/v1d" eval \
  '[[ $vrc != 0 ]] && grep -qF "cannot tell the build folder" "$TMP/v1d" && grep -qF "without -d in a fresh folder: rc 4" "$TMP/v1d"'
runverify "$TMP/v1e" FAKE_HELP=old
check "verify: 'west-ncs build -h' without --cmake-only -> verify fails naming D-98 h" "$TMP/v1e" eval \
  '[[ $vrc != 0 ]] && grep -qF "does not list --cmake-only and --target" "$TMP/v1e"'
runverify "$TMP/v2" FAKE_NET=1
check "verify: network reachable -> fails before any build" "$TMP/v2" eval '[[ $vrc != 0 ]] && grep -qF "network reachable" "$TMP/v2" && ! grep -qF selftest.uf2 "$TMP/v2"'
runverify "$TMP/v3" FAKE_BARE_BASE=0x26000
check "verify: track-1 UF2 at 0x26000 -> fails" "$TMP/v3" eval '[[ $vrc != 0 ]] && grep -qF "track 1: UF2 check failed" "$TMP/v3"'
runverify "$TMP/v3b" FAKE_BARE_SP=0x20030000
check "verify: track-1 SP not the RAM top 0x20040000 -> fails" "$TMP/v3b" eval '[[ $vrc != 0 ]] && grep -qF "initial SP 0x20030000, expected 0x20040000" "$TMP/v3b"'
runverify "$TMP/v4" FAKE_NSB_BASE=0x0
check "verify: --no-sysbuild image at 0x0 -> the wrapper refuses it, verify fails" "$TMP/v4" eval \
  '[[ $vrc != 0 ]] && grep -qF "$GUARD_TEXT" "$TMP/v4" && grep -qF "west-ncs build -b xiao_ble --no-sysbuild failed" "$TMP/v4"'
runverify "$TMP/v5" FAKE_SB_BASE=0x0
check "verify: default (sysbuild) image at 0x0 -> refused by the wrapper, verify FAILS (hard since D-98 d)" "$TMP/v5" eval \
  '[[ $vrc != 0 ]] && grep -qF "track 2: default (sysbuild) build: the wrapper refused a wrong UF2 (exit 3)" "$TMP/v5"'
runverify "$TMP/v6" FAKE_SB_RC=1
check "verify: default build fails -> verify FAILS (D-98 d)" "$TMP/v6" eval '[[ $vrc != 0 ]] && grep -qF "default (sysbuild) build: build failed (rc 1)" "$TMP/v6"'
runverify "$TMP/v6b" FAKE_SB_SIZE=0xC5001
check "verify: default image 1 byte past 0xEC000 (into NCS settings storage) -> verify fails (D-98 d)" "$TMP/v6b" eval \
  '[[ $vrc != 0 ]] && grep -qF "beyond 0xEC000" "$TMP/v6b" && grep -qF "track 2: default (sysbuild) build" "$TMP/v6b"'
runverify "$TMP/v6c" FAKE_NSB_SIZE=0xC5001
check "verify: --no-sysbuild image 1 byte past 0xEC000 -> the wrapper refuses it (default end 0xEC000), verify fails" "$TMP/v6c" eval \
  '[[ $vrc != 0 ]] && grep -qF "$GUARD_TEXT" "$TMP/v6c" && grep -qF "beyond 0xEC000" "$TMP/v6c"'
runverify "$TMP/v6e" FAKE_SB_SIZE=0xC5001 NRF_UF2_BASE=off
check "verify: wrapper check off, default image 1 byte past 0xEC000 -> verify's own check (end NCS_APP_END) fails it" "$TMP/v6e" eval \
  '[[ $vrc != 0 ]] && grep -qF "the wrapper'"'"'s check missed it" "$TMP/v6e" && grep -qF "beyond 0xEC000" "$TMP/v6e"'
runverify "$TMP/v6d" FAKE_SB_SIZE=0xC5000 FAKE_NSB_SIZE=0xC5000
check "verify: both images exactly up to 0xEC000 -> rc 0" "$TMP/v6d" eval '[[ $vrc == 0 ]]'
runverify "$TMP/v7" FAKE_SB_BASE=0x0 NRF_UF2_BASE=off
check "verify: wrapper check off and a wrong default image -> verify fails (its own check)" "$TMP/v7" eval '[[ $vrc != 0 ]] && grep -qF "the wrapper'"'"'s check missed it" "$TMP/v7"'
runverify "$TMP/v7b" FAKE_SB_NOUF2=1
check "verify: default build writes no zephyr.uf2 -> the wrapper exits 4, verify FAILS (D-98 d)" "$TMP/v7b" eval \
  '[[ $vrc != 0 ]] && grep -qF "default (sysbuild) build: builds, but no zephyr.uf2 (wrapper exit 4)" "$TMP/v7b"'
runverify "$TMP/v8" FAKE_GIT_REFUSE=1
check "verify: git refuses the workspace (safe.directory) -> fails" "$TMP/v8" eval '[[ $vrc != 0 ]] && grep -qF "safe.directory" "$TMP/v8"'
# NRF-4 finding 11: negative cases for verify's own checks
chmod u+w "$OV" "$OV/BUILD-INFO"; cp "$OV/BUILD-INFO" "$TMP/bi.keep"
sed -i '1s/.*/ncs3-4 v3.4.2 1111111111111111111111111111111111111111/' "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
runverify "$TMP/v9"
check "verify: BUILD-INFO line 1 names another tag -> fails naming the line" "$TMP/v9" eval \
  '[[ $vrc != 0 ]] && grep -qF "BUILD-INFO line 1: ncs3-4 v3.4.2 1111" "$TMP/v9" && ! grep -qF selftest.uf2 "$TMP/v9"'
chmod u+w "$OV" "$OV/BUILD-INFO"; sed -i '1d' "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
runverify "$TMP/v9b"
check "verify: BUILD-INFO line 1 missing (file starts with the zephyr line) -> fails" "$TMP/v9b" eval '[[ $vrc != 0 ]] && grep -qF "BUILD-INFO line 1: zephyr 4.4.2" "$TMP/v9b"'
chmod u+w "$OV" "$OV/BUILD-INFO"; cp "$TMP/bi.keep" "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
VSNIP="NCS_COMMIT=$(var "$PLUGIN" NCS_COMMIT | cut -d'"' -f2)" runverify "$TMP/v9c"
check "verify (NRF-20 item 4): the plugin's real NCS_COMMIT, an image whose BUILD-INFO line 1 names 1111… -> fails naming the expected line" "$TMP/v9c" eval \
  '[[ $vrc != 0 ]] && grep -qF "BUILD-INFO line 1: ncs3-4 v3.4.3 1111111111111111111111111111111111111111 (expected: ncs3-4 v3.4.3 6df3695c42f7e3d0ae1d1a2632b3754c49e934f8)" "$TMP/v9c"'
chmod u+w "$OV" "$OV/BUILD-INFO"; sed -i '1s/$/ extra/' "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
runverify "$TMP/v9d"
VSNIP='NCS_COMMIT=""' runverify "$TMP/v9e"
chmod u+w "$OV" "$OV/BUILD-INFO"; sed -i '1s/.*/ncs3-4 v3.4.3 /' "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
VSNIP='NCS_COMMIT=""' runverify "$TMP/v9f"
chmod u+w "$OV" "$OV/BUILD-INFO"; cp "$TMP/bi.keep" "$OV/BUILD-INFO"; chmod a-w "$OV" "$OV/BUILD-INFO"
VSNIP='NCS_COMMIT=""' runverify "$TMP/v9g"
chmod u+w "$OV"
check "verify (NRF-20 item 4): line 1 = the pinned line plus text -> fails (exact match); NCS_COMMIT empty: the same line, and 'ncs3-4 v3.4.3 ' without a commit -> fail, the original line (40-hex) -> rc 0" "$TMP/v9f" eval \
  '[[ $(grep -c "BUILD-INFO line 1: ncs3-4 v3.4.3 1111111111111111111111111111111111111111 extra" "$TMP/v9d") == 1 ]] && grep -qF "BUILD-INFO line 1: ncs3-4 v3.4.3 1111111111111111111111111111111111111111 extra" "$TMP/v9e" \
   && grep -qxF "ncs3-4: BUILD-INFO line 1: ncs3-4 v3.4.3 " "$TMP/v9f" && [[ $(sed -n 1p "$OV/BUILD-INFO") == "ncs3-4 v3.4.3 1111111111111111111111111111111111111111" ]] && grep -qF "ncs3-4 verify: step end" "$TMP/v9g"'
chmod u+w "$OV" "$OV/BUILD-INFO"; cp "$TMP/bi.keep" "$OV/BUILD-INFO"; chmod a-w "$OV/BUILD-INFO"
runverify "$TMP/v10"
rm -f "$OV/x"; chmod a-w "$OV"
check "verify: /opt/ncs3-4 writable -> fails before any build" "$TMP/v10" eval '[[ $vrc != 0 ]] && grep -qF "$OV is writable" "$TMP/v10" && ! grep -qF selftest.uf2 "$TMP/v10"'
runverify "$TMP/v10b"
check "verify: back read-only with the original BUILD-INFO -> rc 0 (the cases above restored the image)" "$TMP/v10b" eval '[[ $vrc == 0 ]]'
PW=$TMP/pw; mkdir -p "$PW"; sed 's/^    exit 3$/    exit 0/' "$OV/bin/west-ncs" >"$PW/west-ncs"; chmod 755 "$PW/west-ncs"
check "mock: the patched wrapper differs from the built one only in its exit 3" - eval \
  '[[ $(diff "$OV/bin/west-ncs" "$PW/west-ncs" | grep -c "^[<>]") == 2 ]] && ! grep -qx "    exit 3" "$PW/west-ncs"'
VPRE=$PW runverify "$TMP/v11" FAKE_NSB_BASE=0x0
check "verify: a wrapper patched to exit 0 on a wrong UF2, --no-sysbuild image at 0x0 -> verify's own track-2 check fails" "$TMP/v11" eval \
  '[[ $vrc != 0 ]] && grep -qF "$GUARD_TEXT" "$TMP/v11" && grep -qF "track 2: UF2 check failed" "$TMP/v11" && ! grep -qF -- "--no-sysbuild failed" "$TMP/v11"'

VPRE=$PW runverify "$TMP/v11b" FAKE_BT_BASE=0x0
check "verify: a wrapper patched to exit 0 on a wrong UF2, BLE image at 0x0 -> verify's own BLE UF2 check fails (NRF-14 item 5)" "$TMP/v11b" eval \
  '[[ $vrc != 0 ]] && grep -qF "BLE: UF2 check of zephyr/samples/bluetooth/peripheral_hr failed" "$TMP/v11b"'

echo "ncs3-4-plugin-mock.sh: bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
