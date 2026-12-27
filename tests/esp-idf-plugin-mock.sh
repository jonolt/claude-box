#!/usr/bin/env bash
# =============================================================================
#  tests/esp-idf-plugin-mock.sh – checks the parts of plugins/esp-idf.plugin that run without
#  ESP-IDF: setup's parse_plugin accepts its header; the idf wrapper's terminal guard (menuconfig
#  refused without a terminal, the monitor hint) on a fake idf.py; the pin list and the mirror
#  version check on a fake mirror; the judges verify and smoke use; and a whole 'smoke' run against
#  fake idf/idf-esptool/picocom/sox/python3 (judging, PASS/FAIL/MEAS lines, SUMMARY, exit status,
#  writes only below the smoke folder). No root, no network; writes only to a mktemp directory.
#  Run from anywhere:  bash tests/esp-idf-plugin-mock.sh      (exit 0 = all PASS)
#
#  Like tests/plugin-mock.sh, the functions under test are cut out of the scripts by name (never
#  copied here). NOT covered: build() and verify() themselves (they need ESP-IDF and the network:
#  host build), real idf.py/esp-idf-monitor behaviour, the serial part against a real port.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PLUGIN=$HERE/../plugins/esp-idf.plugin
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)") && [[ -d $TMP && $TMP == /?* ]] || { echo "FAIL: cannot create a temp folder (mktemp -d)"; exit 1; }
trap 'chmod -R u+w -- "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT
npass=0 nfail=0
pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }

extract() {  # the same extractor as tests/plugin-mock.sh
  awk -v n="$2" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$1"
}
arr() { awk -v n="$2" 'index($0, n "=(") == 1 { on = 1 } on { print } on && $0 == ")" { exit }' "$1"; }
var() { grep -E "^$2=" "$1"; }

# ---- 0. syntax and header
check "plugin: bash -n" - bash -n "$PLUGIN"
: >"$TMP/setup.sh"; missing=()
for f in abort env_key_denied plugin_path_ok writes_path_ok parse_plugin; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f"); cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in PLUGIN_NAME_RE WRITES_ROOT_RE WRITES_NEVER WRITES_NEVER_GLOB; do var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v"); done
: >"$TMP/plugin.sh"
PFUNCS=(idf_tty_guard dep_name dep_spec pins mirror_has_version check_pins judge_missing_dep judge_guard
        judge_hint count_banners count_heartbeat sm_res sm_judge sm_sec sm_cap sm_cfg smoke smoke_variant
        smoke_defaults smoke_serial lock_get lock_set smoke_lock
        hb_first hb_last judge_continuity sm_capture_res lock_awk mirror_unpinned check_strict kconfig_has
        hb_monotonic judge_9e)
for f in "${PFUNCS[@]}"; do
  extract "$PLUGIN" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("plugin:$f"); cat "$TMP/fn" >>"$TMP/plugin.sh"
done
for a in SELFTEST_DEPS EXTRA_DEPS; do arr "$PLUGIN" "$a" >"$TMP/fn"; [[ -s $TMP/fn ]] || missing+=("plugin:$a"); cat "$TMP/fn" >>"$TMP/plugin.sh"; done
for v in IDF_TAG IDF_COMMIT TARGET GUARD_TEXT HINT_TEXT PROBE SM_T_CFG; do var "$PLUGIN" "$v" >>"$TMP/plugin.sh" || missing+=("plugin:$v"); done
if (( ${#missing[@]} )); then echo "FAIL extract: not found: ${missing[*]}"; exit 1; fi

hdr() { ( source "$TMP/setup.sh"; PLUGIN_DIR=$TMP; parse_plugin "$PLUGIN" esp-idf \
          && echo "OK v=$P_VERSION path=${P_PATH[*]} git=${P_GIT[*]} apt=${#P_APT[@]}" ) >"$TMP/hdr" 2>&1; }
check "header: setup's parse_plugin accepts it, @version 9, @path, @git-safe" "$TMP/hdr" eval \
  'hdr && grep -qxF "OK v=9 path=/opt/esp-idf/bin git=/opt/esp-idf/idf /opt/esp-idf/idf/* apt=10" "$TMP/hdr"'

source "$TMP/plugin.sh"

# ---- 1. wrapper guard and hint on a fake idf.py
mkdir -p "$TMP/bin"
printf '#!/bin/bash\necho "FAKE-IDF-PY $#:$*"\n' >"$TMP/bin/idf.py"; chmod 755 "$TMP/bin/idf.py"
{ echo '#!/bin/bash'; echo 'set -e'; idf_tty_guard; echo 'exec idf.py "$@"'; } >"$TMP/idf"; chmod 755 "$TMP/idf"
w() { local o=$1; shift; rc=0; PATH=$TMP/bin:$PATH "$TMP/idf" "$@" >"$o.out" 2>"$o.err" </dev/null || rc=$?; cat "$o.out" "$o.err" >"$o"; }
w "$TMP/w1" menuconfig
check "wrapper: menuconfig without a terminal -> rc 2, guard text, idf.py not run" "$TMP/w1" eval \
  '[[ $rc == 2 ]] && grep -qF "$GUARD_TEXT" "$TMP/w1.err" && ! grep -q FAKE "$TMP/w1"'
check "wrapper: the refusal names delete sdkconfig / set-target / reconfigure" "$TMP/w1" eval \
  'grep -qF "delete sdkconfig" "$TMP/w1.err" && grep -qF "set-target" "$TMP/w1.err" && grep -qF "reconfigure" "$TMP/w1.err"'
w "$TMP/w2" -C proj menuconfig
check "wrapper: menuconfig after other args also refused" "$TMP/w2" eval '[[ $rc == 2 ]] && ! grep -q FAKE "$TMP/w2"'
w "$TMP/w3" -p /dev/ttyUSB0 monitor --no-reset
check "wrapper: monitor without a terminal -> one hint line on stderr, then runs with args intact" "$TMP/w3" eval \
  '[[ $rc == 0 ]] && [[ $(grep -c "$HINT_TEXT" "$TMP/w3.err") == 1 ]] && [[ $(wc -l <"$TMP/w3.err") == 1 ]] \
   && grep -qxF "FAKE-IDF-PY 4:-p /dev/ttyUSB0 monitor --no-reset" "$TMP/w3.out"'
check "wrapper: hint judged as printed" "$TMP/w3" eval 'judge_hint "$(cat "$TMP/w3.err")" >/dev/null'
w "$TMP/w4" build
check "wrapper: build -> no hint, no refusal" "$TMP/w4" eval '[[ $rc == 0 ]] && [[ ! -s $TMP/w4.err ]] && grep -qxF "FAKE-IDF-PY 1:build" "$TMP/w4.out"'
w "$TMP/w5" -D 'A=b c' build
check "wrapper: arguments with spaces stay intact" "$TMP/w5" eval 'grep -qxF "FAKE-IDF-PY 3:-D A=b c build" "$TMP/w5.out"'
w "$TMP/w6" flash monitor
check "wrapper: flash monitor -> hint, runs" "$TMP/w6" eval '[[ $rc == 0 ]] && grep -qF "$HINT_TEXT" "$TMP/w6.err" && grep -q FAKE "$TMP/w6.out"'
# with a terminal (script(1) gives a pty for stdin and stdout)
if command -v script >/dev/null 2>&1; then
  ( cd "$TMP" && SHELL=$(type -P bash) PATH=$TMP/bin:$PATH script -qec "$TMP/idf menuconfig" /dev/null ) >"$TMP/w7" 2>&1 </dev/null
  check "wrapper: menuconfig with a terminal is passed on" "$TMP/w7" eval 'grep -qF "FAKE-IDF-PY 1:menuconfig" "$TMP/w7" && ! grep -qF "$GUARD_TEXT" "$TMP/w7"'
  ( cd "$TMP" && SHELL=$(type -P bash) PATH=$TMP/bin:$PATH script -qec "$TMP/idf monitor" /dev/null ) >"$TMP/w8" 2>&1 </dev/null
  check "wrapper: monitor with a terminal -> no hint" "$TMP/w8" eval 'grep -qF "FAKE-IDF-PY 1:monitor" "$TMP/w8" && ! grep -qF "$HINT_TEXT" "$TMP/w8"'
else
  echo "SKIP wrapper with a terminal (no script(1))"
fi
check "build(): the idf wrapper is guard, env, exec idf.py – in that order" - \
  grep -qF "{ echo '#!/bin/bash'; echo 'set -e'; idf_tty_guard; idf_env; echo 'exec idf.py \"\$@\"'; } > \"\$P/bin/idf\"" "$PLUGIN"
check "case: build, verify, smoke dispatch" - eval 'grep -qxF "  build|verify) \"\$1\" ;;" "$PLUGIN" && grep -qxF "  smoke) shift; smoke \"\$@\" ;;" "$PLUGIN"'

# ---- 2. pins and the mirror version check
pins >"$TMP/pins"
printf '%s\n' 'espressif/usb_device_uac 1.3.2' 'espressif/tinyusb 0.19.0~3' 'espressif/cmake_utilities 1.4.1' \
  'espressif/mdns 1.16.1' 'espressif/esp_tinyusb 3.0.1' >"$TMP/pins.exp"
check "pins: the three SELFTEST_DEPS pins + the two EXTRA_DEPS pins of host build 4" "$TMP/pins" cmp -s "$TMP/pins" "$TMP/pins.exp"
check "EXTRA_DEPS: mdns ==1.16.1 and esp_tinyusb ==3.0.1, nothing else" - eval \
  '[[ ${#EXTRA_DEPS[@]} == 2 && $(dep_name "${EXTRA_DEPS[0]}") == espressif/mdns && $(dep_spec "${EXTRA_DEPS[0]}") == ==1.16.1 && $(dep_name "${EXTRA_DEPS[1]}") == espressif/esp_tinyusb && $(dep_spec "${EXTRA_DEPS[1]}") == ==3.0.1 ]]'
M=$TMP/mirror; mkdir -p "$M/components/espressif"
mj() { python3 -c 'import json,sys; print(json.dumps({"name": sys.argv[1], "versions": [{"version": v, "url": "x"} for v in sys.argv[2:]]}))' "$@"; }
mj usb_device_uac 1.3.1 1.3.2 >"$M/components/espressif/usb_device_uac.json"
mj tinyusb 0.19.0~3 0.20.0 >"$M/components/espressif/tinyusb.json"
mj cmake_utilities 1.4.1 >"$M/components/espressif/cmake_utilities.json"
mj mdns 1.16.1 >"$M/components/espressif/mdns.json"; mj esp_tinyusb 3.0.1 >"$M/components/espressif/esp_tinyusb.json"
check "mirror_has_version: present" - mirror_has_version "$M" espressif/tinyusb 0.19.0~3
check "mirror_has_version: other version -> no" - eval '! mirror_has_version "$M" espressif/tinyusb 0.19.0'
check "mirror_has_version: missing file -> no" - eval '! mirror_has_version "$M" espressif/led_strip 1.0.0'
echo '{not json' >"$M/components/espressif/broken.json"
check "mirror_has_version: invalid json -> no" - eval '! mirror_has_version "$M" espressif/broken 1.0.0'
check_pins "$M" >"$TMP/cp1"; cprc=$?
check "check_pins: all pins present -> 0, nothing printed" "$TMP/cp1" eval '[[ $cprc == 0 && ! -s $TMP/cp1 ]]'
mj usb_device_uac 1.3.3 >"$M/components/espressif/usb_device_uac.json"; rm "$M/components/espressif/cmake_utilities.json"
check_pins "$M" >"$TMP/cp2"; cprc=$?
check "check_pins: a newer version only / no metadata -> 1, both named" "$TMP/cp2" eval \
  '[[ $cprc == 1 ]] && grep -qxF "espressif/usb_device_uac 1.3.2" "$TMP/cp2" && grep -qxF "espressif/cmake_utilities 1.4.1" "$TMP/cp2" && [[ $(wc -l <"$TMP/cp2") == 2 ]]'

# ---- 3. judges
P_OK="WARNING: Component \"$PROBE\" not found"
j() { judge_missing_dep "$@" >/dev/null; }
check "judge_missing_dep: rc 2 + exact text -> pass" - j 2 "x"$'\n'"$P_OK"$'\n'"y"
check "judge_missing_dep: rc 0 -> fail" - eval '! j 0 "$P_OK"'
check "judge_missing_dep: rc 124 (hang) -> fail" - eval '! j 124 "$P_OK"'
check "judge_missing_dep: another component's 'not found' -> fail" - eval '! j 2 "Component \"espressif/led_strip\" not found"'
check "judge_missing_dep: 'Build directory … not found' -> fail" - eval '! j 2 "Build directory /x/build not found. Nothing to clean."'
check "judge_missing_dep: names components-file.espressif.com -> fail" - eval '! j 2 "$P_OK https://components-file.espressif.com"'
check "judge_guard: rc 2 + text -> pass" - eval 'judge_guard 2 "$GUARD_TEXT (stdin and stdout)" >/dev/null'
check "judge_guard: rc 2 without text (e.g. 'CMakeLists.txt not found') -> fail" - eval '! judge_guard 2 "CMakeLists.txt not found" >/dev/null'
check "judge_guard: rc 1 + text -> fail" - eval '! judge_guard 1 "$GUARD_TEXT" >/dev/null'
check "judge_guard: rc 124 -> fail" - eval '! judge_guard 124 "" >/dev/null'
check "judge_hint: no hint -> fail" - eval '! judge_hint "No esp32s3 device found" >/dev/null'
printf 'ESP-ROM:esp32s3-20210327\nrst:0x1 (POWERON)\nselftest: alive 1\nselftest: alive 2\nselftest: alive\n' >"$TMP/cap"
check "count_banners: one boot (ESP-ROM + rst lines) = 1; count_heartbeat" - eval '[[ $(count_banners "$TMP/cap") == 1 && $(count_heartbeat "$TMP/cap") == 2 && $(count_banners /nonexistent) == 0 ]]'

# a real lock entry (SolvedComponent, models.py:961): a nested 'dependencies:' list with
# name/registry_url/require/version entries, sorted before the component's own version
L=$TMP/lock; printf '%s\n' dependencies: '  espressif/tinyusb:' '    source:' '      registry_url: http://127.0.0.1:9' \
  '      type: service' '    version: 0.19.0~3' '  espressif/usb_device_uac:' '    component_hash: abc' '    dependencies:' \
  '    - name: espressif/cmake_utilities' '      registry_url: https://components.espressif.com' '      require: private' \
  "      version: '*'" '    - name: espressif/tinyusb' '      registry_url: https://components.espressif.com' '      require: public' \
  "      version: '>=0.15.0~10'" '    - name: idf' '      require: private' "      version: '>=5.0'" '    source:' \
  '      registry_url: http://127.0.0.1:9' '      type: service' '    targets:' '    - esp32s3' '    version: 1.3.2' '  idf:' '    source:' \
  '      type: idf' '    version: 6.1.1' 'direct_dependencies:' '- espressif/usb_device_uac' 'target: esp32s3' >"$L"
check "lock_get: version and nested registry_url of one component" - eval \
  '[[ $(lock_get "$L" espressif/usb_device_uac version) == 1.3.2 && $(lock_get "$L" espressif/usb_device_uac registry_url) == http://127.0.0.1:9 && -z $(lock_get "$L" espressif/nope version) ]]'
cp "$L" "$L.orig"; lock_set "$L" espressif/usb_device_uac version 1.3.1; lock_set "$L" espressif/usb_device_uac registry_url https://components.espressif.com
check "lock_set: changes only that component's own two lines (nested dependencies untouched), indentation kept" "$L" eval \
  '[[ $(diff "$L.orig" "$L" | grep -c "^[<>]") == 4 ]] && grep -qxF "    version: 1.3.1" "$L" && grep -qxF "      registry_url: https://components.espressif.com" "$L" \
   && [[ $(lock_get "$L" espressif/tinyusb version) == 0.19.0~3 && $(lock_get "$L" espressif/tinyusb registry_url) == http://127.0.0.1:9 ]] \
   && grep -qxF "      version: '"'"'>=0.15.0~10'"'"'" "$L" && [[ $(grep -c "registry_url: https://components.espressif.com" "$L") == 3 ]]'
check "lock_get/lock_set: other keys refused" - eval '! lock_get "$L" espressif/usb_device_uac component_hash && ! lock_set "$L" espressif/usb_device_uac require x'
printf '%s\n' dependencies: '  espressif/x:' "    version: '1.0.0'" >"$TMP/lq"
check "lock_get: quotes dropped" - eval '[[ $(lock_get "$TMP/lq" espressif/x version) == 1.0.0 ]]'
mkdir -p "$TMP/mu/components/espressif"
mj a 1.0.0 >"$TMP/mu/components/espressif/a.json"; mj b 2.0.0 2.1.0 >"$TMP/mu/components/espressif/b.json"; mj c 1.0.0 >"$TMP/mu/components/espressif/c.json"
mkdir -p "$TMP/mu/components/espressif/b/2.0.0"; echo '{}' >"$TMP/mu/components/espressif/b/2.0.0/CHECKSUMS.json"
o=$(mirror_unpinned "$TMP/mu" "espressif/a 1.0.0" "espressif/b 2.0.0"); r=$?
check "mirror_unpinned: a version next to the pin and an unpinned component -> both listed, status 1 (CHECKSUMS ignored)" - eval \
  '[[ $r == 1 && $o == "espressif/b 2.1.0"$'"'"'\n'"'"'"espressif/c 1.0.0" ]]'
check "mirror_unpinned: exactly the pins -> 0" - mirror_unpinned "$TMP/mu" "espressif/a 1.0.0" "espressif/b 2.0.0" "espressif/b 2.1.0" "espressif/c 1.0.0"
check "check_strict: names 'upstream published' and the missing pins" - eval \
  'o=$(check_strict "$TMP/mu"); [[ $? == 1 && $o == *"pinned versions missing in the mirror: espressif/usb_device_uac 1.3.2"* && $o == *"upstream published espressif/a 1.0.0"*"review and move the pin" ]]'
printf '%s\n' 'selftest: alive 5' 'selftest: alive 6' 'selftest: alive 1' >"$TMP/hbr"; : >"$TMP/empty1"; printf '%s\n' 'selftest: alive 7' 'x' 'selftest: alive 8' >"$TMP/hbi"
check "hb_monotonic: increasing yes, restart no, empty yes" - eval '[[ $(hb_monotonic "$TMP/hbi") == yes && $(hb_monotonic "$TMP/hbr") == no && $(hb_monotonic "$TMP/empty1") == yes ]]'
j9() { judge_9e "$@" >/dev/null; }
check "judge_9e: PASS only rc 124 + heartbeat + no boot + increasing + continuity" - eval \
  'j9 124 0 5 n/a yes && j9 124 0 5 continued yes && ! j9 0 0 5 n/a yes && ! j9 124 0 0 n/a yes && ! j9 124 1 5 n/a yes \
   && ! j9 124 0 5 n/a no && ! j9 124 0 5 restarted yes && ! j9 124 0 5 jumped yes && ! j9 124 0 5 unknown yes'
check "judge_9e: failure texts" - eval '[[ $(judge_9e 0 0 5 n/a yes) == "exited early"* && $(judge_9e 124 0 0 n/a yes) == "NO DATA"* && $(judge_9e 124 1 5 n/a yes) == "restarted"* ]]'

printf '%s\n' 'selftest: alive 41' 'x' 'selftest: alive 42' 'selftest: alive 43' >"$TMP/hb"
check "hb_first / hb_last; none -> empty" - eval '[[ $(hb_first "$TMP/hb") == 41 && $(hb_last "$TMP/hb") == 43 && -z $(hb_first "$TMP/w1") ]]'
check "judge_continuity: continued / restarted / jumped / unknown" - eval \
  '[[ $(judge_continuity 40 0 41) == continued && $(judge_continuity 40 2 45) == continued && $(judge_continuity 40 0 1) == restarted \
     && $(judge_continuity 40 0 40) == restarted && $(judge_continuity 40 0 90) == jumped && $(judge_continuity "" 0 41) == unknown && $(judge_continuity 40 0 "") == unknown ]]'
SM_LOG=$TMP/smlog SM_PASS=0 SM_FAIL=0
: >"$TMP/empty"; printf '\n  \n' >"$TMP/blank"
o1=$(sm_capture_res "9c x" "$TMP/blank" 0 40 0); r1=$?
o2=$(sm_capture_res "9c x" "$TMP/hb" 0 40 0); r2=$?
o3=$(sm_capture_res "9c x" "$TMP/cap" 0 40 0)
o4=$(sm_capture_res "9c x" "$TMP/hb" 1 40 0)
check "sm_capture_res: NO DATA -> FAIL" - eval '[[ $r1 == 1 && $o1 == "FAIL 9c x – NO DATA"* ]]'
check "sm_capture_res: heartbeat continued -> MEAS with boots, N range, continuity" - eval \
  '[[ $r2 == 0 && $o2 == "MEAS 9c x – boots 0, N 41..43, after previous N 40 (+0 s): continued" ]]'
check "sm_capture_res: a boot + N back to 1 -> MEAS restarted" - eval '[[ $o3 == "MEAS 9c x – boots 1, N 1..2, after previous N 40 (+0 s): restarted" ]]'
check "sm_capture_res: capture error -> FAIL" - eval '[[ $o4 == "FAIL 9c x – capture failed (rc=1)"* ]]'

# ---- 4. a whole smoke run against fakes
F=$TMP/fake; mkdir -p "$F"
# fake idf.py: set-target/reconfigure write sdkconfig (defaults applied also to an existing one, as
# measured in D-59; FAKE_DEFAULTS_EXISTING=0: only when sdkconfig is new), build writes build/selftest.bin, the probe fails 'not found'
cat >"$F/idf.py" <<'EOF'
#!/bin/bash
mklock() { printf '%s\n' dependencies: '  espressif/usb_device_uac:' '    dependencies:' '    - name: espressif/tinyusb' \
  '      registry_url: https://components.espressif.com' "      version: '>=0.15.0'" '    source:' '      registry_url: http://127.0.0.1:9' \
  '      type: service' '    version: 1.3.2' '  idf:' '    version: 6.1.1' 'target: esp32s3' > dependencies.lock; }
mkcfg() { { echo "# fake"; echo "CONFIG_ESPTOOLPY_FLASHSIZE_2MB=y"; [ -f sdkconfig.defaults ] && cat sdkconfig.defaults; } > sdkconfig; }
for a in "$@"; do case $a in
  --version) echo "ESP-IDF v6.1.1 (fake)"; exit 0 ;;
  set-target) mkcfg; [ -f dependencies.lock ] || mklock ;;
  reconfigure)
    if [ -f dependencies.lock ] && grep -qx '    version: 1.3.1' dependencies.lock; then
      if grep -qx '      registry_url: http://127.0.0.1:9' dependencies.lock; then echo "NOTE: solving dependencies."; mklock; exit 0; fi
      echo "ERROR: Cannot establish a connection to the component registry. Are you connected to the internet?" >&2
      echo "CMake Error at /opt/esp-idf/idf/tools/cmake/build.cmake:600 (message): failed" >&2; exit 2
    fi
    if grep -q not_mirrored_probe main/idf_component.yml 2>/dev/null; then
      case ${FAKE_MODE-} in
        badmsg) echo "Cannot establish a connection … components-file.espressif.com" >&2 ;;
        *) echo 'WARNING: Component "claudebox/not_mirrored_probe" not found' >&2 ;;
      esac
      exit 2
    fi
    if [ ! -f sdkconfig ] || [ "${FAKE_DEFAULTS_EXISTING-1}" = 1 ]; then mkcfg; fi ;;
  build) [ "${FAKE_MODE-}" = nobuild ] && exit 1; [ -f sdkconfig ] || mkcfg; mkdir -p build; echo bin > build/selftest.bin ;;
  menuconfig) exit 0 ;;
  monitor) exit 1 ;;
esac; done
exit 0
EOF
printf '#!/bin/bash\necho "esptool v5.7.0"\n' >"$F/idf-esptool"
printf '#!/bin/bash\nexit 0\n' >"$F/picocom"; printf '#!/bin/bash\necho sox fake\n' >"$F/sox"; printf '#!/bin/bash\nexit 0\n' >"$F/python3"
{ echo '#!/bin/bash'; echo 'set -e'; idf_tty_guard; echo "exec $F/idf.py \"\$@\""; } >"$F/idf"
chmod 755 "$F"/*
OPT=$TMP/opt; mkdir -p "$OPT/selftest/main" "$OPT/mirror/components/espressif"
echo 'dependencies:' >"$OPT/selftest/main/idf_component.yml"
printf 'dependencies:\n  espressif/usb_device_uac:\n    version: 1.3.2\n' >"$OPT/selftest/dependencies.lock"
{ echo "esp-idf $IDF_TAG $IDF_COMMIT"; echo '--- dependencies.lock'; cat "$OPT/selftest/dependencies.lock"; } >"$OPT/BUILD-INFO"
mj usb_device_uac 1.3.2 >"$OPT/mirror/components/espressif/usb_device_uac.json"
mj tinyusb 0.19.0~3 >"$OPT/mirror/components/espressif/tinyusb.json"
mj cmake_utilities 1.4.1 >"$OPT/mirror/components/espressif/cmake_utilities.json"
mj mdns 1.16.1 >"$OPT/mirror/components/espressif/mdns.json"; mj esp_tinyusb 3.0.1 >"$OPT/mirror/components/espressif/esp_tinyusb.json"
mkdir -p "$OPT/idf/components/esptool_py" "$OPT/idf/components/esp_psram" "$OPT/idf/components/partition_table"
printf '%s\n' 'choice ESPTOOLPY_FLASHSIZE' '    config ESPTOOLPY_FLASHSIZE_8MB' '        bool "8 MB"' '    config ESPTOOLPY_FLASHSIZE_16MB' \
  '        bool "16 MB"' 'endchoice' >"$OPT/idf/components/esptool_py/Kconfig.projbuild"
printf '%s\n' 'menuconfig SPIRAM' '    bool "PSRAM"' 'config SPIRAM_MODE_OCT' '    bool "oct"' >"$OPT/idf/components/esp_psram/Kconfig"
printf '%s\n' 'config PARTITION_TABLE_CUSTOM' '    bool "c"' 'config PARTITION_TABLE_CUSTOM_FILENAME' '    string "f"' \
  >"$OPT/idf/components/partition_table/Kconfig.projbuild"
OPTK=$TMP/opt-nokconfig; cp -r "$OPT" "$OPTK"; mv "$OPTK/idf/components/esptool_py/Kconfig.projbuild" "$OPTK/idf/components/esptool_py/unused.txt"
printf '%s\n' 'config ESPTOOLPY_FLASHSIZE_16MB' >"$OPTK/idf/components/esptool_py/Kconfig"
chmod -R a-w "$OPT" "$OPTK"
WK=$TMP/work; mkdir -p "$WK"; echo keep >"$WK/project-file"
runsmoke() {  # runsmoke OUT ENV… [-- ARGS…]
  local o=$1; shift; local -a e=() a=()
  while (( $# )) && [[ $1 != -- ]]; do e+=("$1"); shift; done; [[ ${1-} == -- ]] && shift; a=("$@")
  ( cd "$WK" && env "${e[@]}" PATH="$F:$PATH" bash -c 'set -euo pipefail; source "$1"; P=$2 SMOKE_ROOT=$3; shift 3; smoke "$@"' \
      sm "$TMP/plugin.sh" "${SMOKE_OPT:-$OPT}" "$WK" "${a[@]}" ) >"$o" 2>&1 </dev/null
  src=$?
}
runsmoke "$TMP/s1" FAKE_MODE=
check "smoke (fakes ok): rc 0, SUMMARY 0 failed, no FAIL line" "$TMP/s1" eval \
  '[[ $src == 0 ]] && grep -qE "^SUMMARY: [0-9]+ passed, 0 failed" "$TMP/s1" && ! grep -q "^FAIL" "$TMP/s1"'
for t in "1 offline build" "2 rebuild" "3 unmirrored dependency" "4 menuconfig refused" "5 monitor hint" "6a tools" \
         "6b /opt read-only" "6c BUILD-INFO commit" "6d mirror holds exactly the pins" "6e locks name usb_device_uac" \
         "7 N16R8/Wi-Fi variant build" "8a defaults applied to an existing sdkconfig" "8b delete sdkconfig" "8c set-target again"; do
  check "smoke (fakes ok): PASS $t" "$TMP/s1" grep -qF "PASS $t" "$TMP/s1"
done
check "smoke (fakes ok): MEAS 10a box lock re-solves, 10b default-registry lock fails" "$TMP/s1" eval \
  'grep -qxF "MEAS 10a lock usb_device_uac 1.3.1, registry_url http://127.0.0.1:9 – rc=0, re-solved: yes, lock now: 1.3.2, last error: -" "$TMP/s1" \
   && grep -qF "MEAS 10b lock usb_device_uac 1.3.1, registry_url https://components.espressif.com – rc=2, re-solved: no, lock now: 1.3.1, last error: ERROR: Cannot establish" "$TMP/s1"'
check "smoke (fakes ok): 10b last error is the manager's message, not the CMake trailer" "$TMP/s1" eval '! grep -q "^MEAS 10b.*CMake Error" "$TMP/s1"'
check "smoke (fakes ok): PASS 8a names before no / after yes" "$TMP/s1" grep -qF "PASS 8a defaults applied to an existing sdkconfig – before: no, after reconfigure: yes" "$TMP/s1"
check "smoke: SKIP 9 serial without a PORT" "$TMP/s1" grep -qF "SKIP 9 serial" "$TMP/s1"
check "smoke: one result line per test (PASS/FAIL/MEAS/SKIP) + SUMMARY, nothing else on stdout" "$TMP/s1" eval \
  '! grep -vE "^(PASS|FAIL|MEAS|SKIP) |^SUMMARY: " "$TMP/s1"'
check "smoke: leaves only the log next to the project's files" - eval \
  '[[ $(cd "$WK" && ls -A | LC_ALL=C sort | tr "\n" " ") == "esp-idf-smoke.log project-file " ]]'
runsmoke "$TMP/s1b" FAKE_DEFAULTS_EXISTING=0
check "smoke: defaults not applied to an existing sdkconfig -> FAIL 8a (header/guard text wrong), rc 1" "$TMP/s1b" eval \
  '[[ $src == 1 ]] && grep -qF "FAIL 8a defaults applied to an existing sdkconfig – before: no, after: no – the header and guard text are wrong" "$TMP/s1b"'
SMOKE_OPT=$OPTK runsmoke "$TMP/s1c"
check "smoke: Kconfig lacks FLASHSIZE_8MB -> MEAS 8c option unknown, not FAIL; 7 runs" "$TMP/s1c" eval \
  '[[ $src == 0 ]] && grep -qF "MEAS 8c set-target again applies the defaults – not run – option unknown in $OPTK/idf: CONFIG_ESPTOOLPY_FLASHSIZE_8MB" "$TMP/s1c" \
   && grep -qF "PASS 7 N16R8/Wi-Fi variant build" "$TMP/s1c" && grep -qF "PASS 8a" "$TMP/s1c" && ! grep -q "^FAIL" "$TMP/s1c"'
chmod u+w "$OPTK/idf/components/esp_psram"; mv "$OPTK/idf/components/esp_psram/Kconfig" "$OPTK/idf/components/esp_psram/unused.txt"; chmod a-w "$OPTK/idf/components/esp_psram"
SMOKE_OPT=$OPTK runsmoke "$TMP/s1d"
check "smoke: Kconfig lacks SPIRAM options -> MEAS 7 option unknown naming them, not FAIL" "$TMP/s1d" eval \
  '[[ $src == 0 ]] && grep -qF "MEAS 7 N16R8/Wi-Fi variant build – not run – option unknown in $OPTK/idf: CONFIG_SPIRAM CONFIG_SPIRAM_MODE_OCT" "$TMP/s1d"'
check "kconfig_has: indented 'config' in a choice and 'menuconfig' count; absent -> no" - eval \
  '( P=$OPT; kconfig_has ESPTOOLPY_FLASHSIZE_8MB && kconfig_has SPIRAM && ! kconfig_has ESPTOOLPY_FLASHSIZE_8 && ! kconfig_has NO_SUCH_SYMBOL )'
runsmoke "$TMP/s2" FAKE_MODE=badmsg
check "smoke: 'no internet' text for the probe -> FAIL 3, rc 1" "$TMP/s2" eval \
  '[[ $src == 1 ]] && grep -qF "FAIL 3 unmirrored dependency" "$TMP/s2" && grep -qE "^SUMMARY: .* 1 failed" "$TMP/s2"'
runsmoke "$TMP/s3" FAKE_MODE=nobuild
check "smoke: builds fail -> FAIL 1, FAIL 7, rc 1" "$TMP/s3" eval \
  '[[ $src == 1 ]] && grep -qF "FAIL 1 offline build" "$TMP/s3" && grep -qF "FAIL 7 N16R8" "$TMP/s3"'
# guard missing: a wrapper without idf_tty_guard
cp "$F/idf" "$TMP/idf.guarded"; printf '#!/bin/bash\nexec %s "$@"\n' "$F/idf.py" >"$F/idf"
runsmoke "$TMP/s4"
cp "$TMP/idf.guarded" "$F/idf"
check "smoke: wrapper without the guard -> FAIL 4 and FAIL 5" "$TMP/s4" eval \
  '[[ $src == 1 ]] && grep -qF "FAIL 4 menuconfig refused" "$TMP/s4" && grep -qF "FAIL 5 monitor hint" "$TMP/s4"'
chmod u+w "$OPT/mirror/components/espressif"; rm -f "$OPT/mirror/components/espressif/tinyusb.json"; chmod a-w "$OPT/mirror/components/espressif"
runsmoke "$TMP/s5"
check "smoke: a pin missing in the mirror -> FAIL 6d naming it" "$TMP/s5" eval \
  '[[ $src == 1 ]] && grep -qF "FAIL 6d mirror holds exactly the pins – pinned versions missing in the mirror: espressif/tinyusb 0.19.0~3" "$TMP/s5"'
runsmoke "$TMP/s6" -- --flash
check "smoke: --flash without PORT -> rc 2, nothing run" "$TMP/s6" eval '[[ $src == 2 ]] && ! grep -q "^PASS" "$TMP/s6"'
runsmoke "$TMP/s7" -- /dev/null
check "smoke: PORT that is no serial device -> capture FAIL, not a vacuous 'no reset' PASS" "$TMP/s7" eval \
  '[[ $src == 1 ]] && grep -qF "PASS 9a port /dev/null read/write" "$TMP/s7" && grep -qF "FAIL 9c pyserial default open, 5 s – capture failed" "$TMP/s7" \
   && ! grep -qF "PASS 9c" "$TMP/s7" && grep -qF "SKIP 9b flash" "$TMP/s7"'
check "smoke: plain 'smoke PORT' skips 9c' (no reset of a running app, D-61), last line" "$TMP/s7" eval \
  '[[ $(grep -E "^(PASS|FAIL|MEAS|SKIP) 9" "$TMP/s7" | tail -1) == "SKIP 9c'"'"' dtr/rts False open – resets a running app: only with --reset-test" ]] \
   && ! grep -q "^\(MEAS\|FAIL\) 9c'"'"'" "$TMP/s7"'
runsmoke "$TMP/s9" -- /dev/null --reset-test
check "smoke: --reset-test runs 9c' (here: capture failed -> FAIL)" "$TMP/s9" eval \
  'grep -qF "FAIL 9c'"'"' pyserial dtr/rts False before open, 5 s (--reset-test) – capture failed" "$TMP/s9"'
runsmoke "$TMP/s10" -- --reset-test
check "smoke: --reset-test without PORT -> rc 2" "$TMP/s10" eval '[[ $src == 2 ]]'
check "wrapper hint: one line naming --no-reset and the pyserial trap" "$TMP/w3.err" eval \
  '[[ $(wc -l <"$TMP/w3.err") == 1 ]] && grep -qF "a boot was seen on each of 2 pyserial opens with dtr/rts=False" "$TMP/w3.err" && ! grep -q never "$TMP/w3.err"'
runsmoke "$TMP/s8" -- /dev/nonexistent-port
check "smoke: missing PORT -> FAIL 9a" "$TMP/s8" eval '[[ $src == 1 ]] && grep -qF "FAIL 9a port /dev/nonexistent-port" "$TMP/s8"'

# ---- 5. build() against fakes (git, install.sh/export.sh, idf.py, compote). One test-only
# rewrite: the scratch folder /tmp/dl -> $TMP/dl (in build() and check_mirror; moved aside per run)
B=$TMP/fb; mkdir -p "$B"
{ for f in build check_mirror selftest_files idf_env; do extract "$PLUGIN" "$f"; done; } \
  | sed "s#/tmp/dl#$TMP/dl#g" >"$TMP/build.sh"
cat >"$B/git" <<'EOF'
#!/bin/bash
if [ "$1" = clone ]; then d=${!#}; mkdir -p "$d"
  printf '#!/bin/bash\nexit 0\n' >"$d/install.sh"; chmod 755 "$d/install.sh"
  echo 'export PATH=$FAKEB:$PATH' >"$d/export.sh"; exit 0; fi
if [ "$1" = -C ] && [ "$3" = rev-parse ]; then echo "${FAKE_HEAD:?}"; exit 0; fi
exit 1
EOF
cat >"$B/idf.py" <<'EOF'
#!/bin/bash
case $1 in
  set-target) exit 0 ;;
  reconfigure) { echo "dependencies:"
    sed -n 's/^  \([^:]*\): "\(==\)\{0,1\}\([^"]*\)"$/\1 \3/p' main/idf_component.yml | while read -r n v; do
      [ "$v" = "*" ] && v=9.9.9; printf '  %s:\n    source: %s\n    version: %s\n' "$n" "$PWD" "$v"; done
    echo "direct_dependencies: []"; } > dependencies.lock ;;
esac
EOF
cat >"$B/compote" <<'EOF'
#!/bin/bash
out=${!#}; pd=$4
find "$pd" -name idf_component.yml -path '*/main/*' | while read -r m; do
  sed -n 's/^  \([^:]*\): "\(==\)\{0,1\}\([^"]*\)"$/\1 \3/p' "$m" | while read -r n v; do
    [ "$v" = "*" ] && v=9.9.9; [ "$n" = "${FAKE_SYNC_SKIP-}" ] && continue
    mkdir -p "$out/components/${n%/*}" "$out/components/$n/$v"; : >"$out/components/$n/$v/a.zip"
    printf '{"versions": [{"version": "%s"}]}' "$v" >"$out/components/$n.json"; done; done
EOF
chmod 755 "$B"/*
nb=0
runbuild() {  # runbuild OUT ENV… – O: the fake /opt/esp-idf of this run
  local o=$1; shift; nb=$((nb + 1)); O=$TMP/opt-b$nb; mkdir -p "$O"
  [ ! -e "$TMP/dl" ] || mv "$TMP/dl" "$TMP/dl.old$nb"
  ( env FAKEB="$B" FAKE_HEAD="$IDF_COMMIT" "$@" PATH="$B:$PATH" bash -c \
      'set -euo pipefail; source "$1"; source "$2"; P=$3; build' sb "$TMP/plugin.sh" "$TMP/build.sh" "$O" ) >"$o" 2>&1
  brc=$?
}
runbuild "$TMP/b1"
check "build (fakes): rc 0" "$TMP/b1" eval '[[ $brc == 0 ]]'
printf '%s\n' 'dependencies:' '  espressif/usb_device_uac: "==1.3.2"' '  espressif/tinyusb: "==0.19.0~3"' \
  '  espressif/cmake_utilities: "==1.4.1"' >"$TMP/m.exp"
check "build: selftest manifest = the three exact pins" "$O/selftest/main/idf_component.yml" cmp -s "$TMP/m.exp" "$O/selftest/main/idf_component.yml"
printf '%s\n' 'dependencies:' '  espressif/mdns: "==1.16.1"' '  espressif/esp_tinyusb: "==3.0.1"' >"$TMP/mx.exp"
check "build: selftest-extra manifest = mdns, esp_tinyusb" "$O/selftest-extra/main/idf_component.yml" cmp -s "$TMP/mx.exp" "$O/selftest-extra/main/idf_component.yml"
check "build: selftest main.c heartbeat + uac; extra main.c mdns_init + tinyusb.h" - eval \
  'grep -qF "selftest: alive %u" "$O/selftest/main/main.c" && grep -qF "uac_device_init" "$O/selftest/main/main.c" \
   && grep -qF "mdns_init()" "$O/selftest-extra/main/main.c" && grep -qF "#include \"tinyusb.h\"" "$O/selftest-extra/main/main.c"'
check "build: both locks shipped, scratch paths rewritten, no scratch path left" - eval \
  'grep -qxF "    source: /opt/esp-idf/selftest" "$O/selftest/dependencies.lock" && grep -qxF "    source: /opt/esp-idf/selftest-extra" "$O/selftest-extra/dependencies.lock" \
   && ! grep -rqF "$TMP/dl" "$O"'
check "build: BUILD-INFO commit line, both lock parts, mirror list" "$O/BUILD-INFO" eval \
  '[[ $(head -1 "$O/BUILD-INFO") == "esp-idf $IDF_TAG $IDF_COMMIT" ]] && grep -qxF -- "--- dependencies.lock" "$O/BUILD-INFO" \
   && grep -qxF -- "--- selftest-extra/dependencies.lock" "$O/BUILD-INFO" && grep -qxF -- "--- mirror files" "$O/BUILD-INFO" \
   && sed -n "/^--- dependencies.lock$/,/^--- selftest-extra/p" "$O/BUILD-INFO" | grep -qF espressif/usb_device_uac \
   && grep -qF "./components/espressif/mdns.json" "$O/BUILD-INFO"'
check "build: wrappers idf (guard before the env) and idf-esptool, mode 755, bash -n" - eval \
  '[[ $(stat -c %a "$O/bin/idf") == 755 && $(stat -c %a "$O/bin/idf-esptool") == 755 ]] \
   && (( $(grep -n "^_idf_mon=0" "$O/bin/idf" | cut -d: -f1) < $(grep -n "^export IDF_PATH" "$O/bin/idf" | cut -d: -f1) )) \
   && [[ $(tail -1 "$O/bin/idf") == "exec idf.py \"\$@\"" ]] && bash -n "$O/bin/idf" && bash -n "$O/bin/idf-esptool"'
runbuild "$TMP/b2" FAKE_SYNC_SKIP=espressif/tinyusb
check "build: a pin the sync did not mirror -> build fails naming it" "$TMP/b2" eval \
  '[[ $brc != 0 ]] && grep -qF "pinned versions missing" "$TMP/b2" && grep -qF "espressif/tinyusb 0.19.0~3" "$TMP/b2"'
runbuild "$TMP/b3" FAKE_SYNC_SKIP=espressif/mdns
check "build: a pinned extra the sync did not mirror -> build fails naming it" "$TMP/b3" eval \
  '[[ $brc != 0 ]] && grep -qF "pinned versions missing" "$TMP/b3" && grep -qF "espressif/mdns 1.16.1" "$TMP/b3"'
runbuild "$TMP/b4" FAKE_HEAD=0000000000000000000000000000000000000000
check "build: tag at another commit than IDF_COMMIT -> fails" "$TMP/b4" eval '[[ $brc != 0 ]] && grep -qF "not IDF_COMMIT" "$TMP/b4"'

echo "esp-idf-plugin-mock.sh: bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
