#!/usr/bin/env bash
# =============================================================================
#  tests/serial-mock.sh – checks the serial-port list and match logic of claude-box-start /
#  claude-box-setup against mock sysfs trees (udev, stat and the /dev node check stubbed). No root, no network, no hardware, no podman; writes only to a
#  mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/serial-mock.sh      (exit 0 = all PASS)
#
#  The functions under test are cut out of the two scripts by name (never copied here), so the
#  test always runs the code as committed; the few test-only rewrites (paths) are listed where
#  they are made and checked to have applied. What it does NOT cover: real udev (rule matching,
#  usb_id's ID_SERIAL_SHORT), real /dev nodes and their owners, setpriv/runuser as root, podman
#  --device, the top-level double find_serial comparison and the ttyACM banner of start, the
#  kernel's behaviour on re-enumeration – those need the host test (README, serial section).
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$TMP"' EXIT
ESC=$'\e'
HOSTILE=$'a;b$(x)\e[31m\e]0;pwn\a'
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
# check NAME OUTFILE CMD... – PASS if CMD succeeds (OUTFILE is shown on FAIL, '-' for none)
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()    { grep -qF -- "$2" "$1"; }        # has FILE TEXT
hasnt()  { [[ -f $1 ]] && ! grep -qF -- "$2" "$1"; }
no_esc() { [[ -f $1 ]] && ! grep -q "$ESC" "$1"; }

# extract FILE NAME – one function definition, by name: a one-line 'name() { …; }' or from
# 'name() {' up to the first line that is only '}'
extract() {
  awk -v n="$2" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$1"
}
# var FILE NAME – the line 'NAME=…' (top level) of FILE
var() { grep -E "^$2=" "$1"; }

# run OUT FUNC… – run in a subshell with errexit (as in the scripts); exit status in $rc
run() {
  local f=$1; shift
  ( set -e; "$@" ) >"$f" 2>&1
  rc=$?
}

# ---- the code under test
START_FUNCS=(abort entries usb_str safe_str tty_usbdev entry_matches udev_short load_serial_ids
             list_serial match_serial session_md)
SETUP_FUNCS=(abort entries serial_check serial_report serial_rule_line tty_usbdev entry_matches)
: >"$TMP/start.sh"; : >"$TMP/setup.sh"
missing=()
for f in "${START_FUNCS[@]}"; do
  extract "$START" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("start:$f")
  cat "$TMP/fn" >>"$TMP/start.sh"
done
for v in SERIAL_MAX SN_RE; do var "$START" "$v" >>"$TMP/start.sh" || missing+=("start:$v"); done
for f in "${SETUP_FUNCS[@]}"; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f")
  cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in SERIAL_MAX SERIAL_RE; do var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v"); done
if (( ${#missing[@]} )); then
  echo "FAIL extract: not found: ${missing[*]}"; exit 1
fi
# serial_report reads /sys and /dev – point it at a mock tree ($MOCK)
sed -i -e 's#/sys/class/#$MOCK/class/#g' -e 's#tty_usbdev /sys #tty_usbdev "$MOCK" #g' "$TMP/setup.sh"
grep -q '/sys' "$TMP/setup.sh" && { echo "FAIL extract: setup functions still use /sys"; exit 1; }

# The two step-6c blocks of setup that are top-level code: the stored-list check and the
# running-session notice (its lock path pointed at $TESTRUN).
awk '/^old_serial=\(\)$/ { on = 1 } on && /^if \(\( \$\{#USB_SERIAL\[@\]\} \)\) \|\|/ { exit } on { print }' \
  "$SETUP" >"$TMP/setup-keep.sh"
awk '/^  serial_lock=/ { on = 1 } on { print } on && /^  fi$/ { exit }' "$SETUP" \
  | sed 's#/run/user/$(id -u "$SUDO_USER")#$TESTRUN#' >"$TMP/setup-lock.sh"
for f in setup-keep.sh setup-lock.sh; do
  [[ -s $TMP/$f ]] || { echo "FAIL extract: $f empty"; exit 1; }
done
grep -qF '$TESTRUN/claude-box.serial.lock' "$TMP/setup-lock.sh" \
  || { echo "FAIL extract: setup lock path not redirected"; exit 1; }
# start's find_serial, TEST ONLY rewritten: sysfs -> $MOCK, and its /dev node -> a regular file
# under $TESTDEV (a character device cannot be created without root, so '-c' becomes '-f')
extract "$START" find_serial | sed -e 's#match_serial /sys #match_serial "$MOCK" #' \
  -e 's#node=/dev/#node=$TESTDEV/#' -e 's#\[\[ -c \$node #[[ -f $node #' >"$TMP/find.sh"
for p in 'match_serial "$MOCK" ' 'node=$TESTDEV/' '[[ -f $node '; do
  grep -qF -- "$p" "$TMP/find.sh" || { echo "FAIL extract: find_serial rewrite '$p' did not apply"; exit 1; }
done
grep -qE '/sys|node=/dev/|-c \$node' "$TMP/find.sh" && { echo "FAIL extract: find_serial still uses /sys or /dev"; exit 1; }

S() { source "$TMP/start.sh"; }      # load start's functions (inside a subshell)
T() { source "$TMP/setup.sh"; }      # load setup's functions (inside a subshell)
# TEST ONLY: the mock config files belong to the test user, not root
trusted()   { root_policy() { [[ ! -L $2 && -f $2 ]]; }; }
untrusted() { root_policy() { false; }; }

# mkmock ROOT SPEC… – SPEC = port|vid|pid|serial ('-' = none)|tty[,tty]|manufacturer
mkmock() {
  local root=$1 spec port vid pid sn ttys manu d t; shift
  rm -rf "$root"; mkdir -p "$root/class/tty" "$root/devices/pci0/usb1"
  printf '1d6b\n' >"$root/devices/pci0/usb1/idVendor"; printf '0002\n' >"$root/devices/pci0/usb1/idProduct"
  for spec in "$@"; do
    IFS='|' read -r port vid pid sn ttys manu <<<"$spec"
    d=$root/devices/pci0/usb1/$port
    mkdir -p "$d/$port:1.0"
    printf '%s\n' "$vid" >"$d/idVendor"; printf '%s\n' "$pid" >"$d/idProduct"
    [[ $sn == - ]] || printf '%s\n' "$sn" >"$d/serial"
    printf '%s\n' "${manu:-Maker}" >"$d/manufacturer"; printf 'Board\n' >"$d/product"
    IFS=, read -ra tl <<<"$ttys"
    for t in "${tl[@]}"; do
      mkdir -p "$d/$port:1.0/$t/tty/$t"
      ln -s ../.. "$d/$port:1.0/$t/tty/$t/device"
      printf 'MAJOR=166\nDEVNAME=%s\n' "$t" >"$d/$port:1.0/$t/tty/$t/uevent"
      ln -s "../../devices/pci0/usb1/$port/$port:1.0/$t/tty/$t" "$root/class/tty/$t"
    done
  done
}
conf() { CONF=$TMP/conf-$1; rm -rf "$CONF"; mkdir -p "$CONF"; shift; printf '%s\n' "$@" >"$CONF/usb-serial"; }
noconf() { CONF=$TMP/conf-$1; rm -rf "$CONF"; mkdir -p "$CONF"; }
# BASEPFX: the base-command line (only the enabled entries); base_tokens OUTFILE – its --usb-serial
# values; cand_tokens OUTFILE – the token of each candidate row (the rows under CANDHDR), 'BAD' for
# a row that does not end in '--usb-serial TOKEN'
BASEPFX='Base command (keeps the enabled list): sudo claude-box-setup'
CANDHDR='Candidates – append only the ones that are YOUR boards:'
has_base() { grep -q "^$BASEPFX" "$1"; }
base_ok()  { ! has_base "$1" || grep -qE "^Base command \(keeps the enabled list\): sudo claude-box-setup( --usb-serial [^ ]+)*\$" "$1"; }
base_tokens() { sed -n "s/^$BASEPFX//p" "$1" | grep -o -- '--usb-serial [^ ]*' | cut -d' ' -f2; }
cand_tokens() { awk -v h="$CANDHDR" '$0 == h { on = 1; next }
                  on && /^    / { print ($(NF-1) == "--usb-serial" ? $NF : "BAD"); next } on { exit }' "$1"; }

NRF=2886:8045:3712289D886D0781 ESP=303a:1001:58:E6:C5:19:A1:F8
MA=$TMP/mockA MB=$TMP/mockB MC=$TMP/mockC MD=$TMP/mockD ME=$TMP/mockE MF=$TMP/mockF
# A: the two boards plus one unrelated, pinnable, unique device
mkmock "$MA" "1-1|2886|8045|3712289D886D0781|ttyACM0|Seeed" "1-2|303a|1001|58:E6:C5:19:A1:F8|ttyACM1|Espressif" \
             "1-3|0483|5740|ABC123|ttyACM2|STMicro"
# B: one board plus everything that must never be added
mkmock "$MB" "1-1|2886|8045|3712289D886D0781|ttyACM0|Seeed" "1-3|10c4|ea60|AB CD|ttyUSB0|Silabs" \
             "1-4|1a86|7523|-|ttyUSB1|QinHeng" "1-5|0403|6001|$HOSTILE|ttyUSB2|$HOSTILE" \
             "1-7|0403|6001|-|ttyUSB5|NoSerial" "1-6|0403|6010|FT123|ttyUSB3,ttyUSB4|FTDI"
# C: same VID:PID twice (different serials) and twice with the same serial
mkmock "$MC" "1-1|10c4|ea60|AAA|ttyUSB0|Silabs" "1-2|10c4|ea60|BBB|ttyUSB1|Silabs" \
             "1-3|1a86|55d4|SAME|ttyACM0|QinHeng" "1-4|1a86|55d4|SAME|ttyACM1|QinHeng"
# D: for the live (udev) cases
mkmock "$MD" "1-1|2886|8045|3712289D886D0781|ttyACM0|Seeed" "1-3|10c4|ea60|ABCD|ttyUSB0|Silabs"
# E: a tty whose uevent DEVNAME is not a tty name
mkmock "$ME" "1-1|2886|8045|3712289D886D0781|ttyACM0|Seeed"
printf 'MAJOR=166\nDEVNAME=tty%s\n' "$HOSTILE" >"$ME/devices/pci0/usb1/1-1/1-1:1.0/ttyACM0/tty/ttyACM0/uevent"
# F: sysfs "AB CD" and "AB_CD" on one VID:PID – udev's usb_id may turn the first into AB_CD too
mkmock "$MF" "1-1|10c4|ea60|AB CD|ttyUSB0|Silabs" "1-2|10c4|ea60|AB_CD|ttyUSB1|Silabs"
MG=$TMP/mockG MH=$TMP/mockH
# G: port paths – one behind a hub (1-3.2), one with a sysfs name that is not a port path
mkmock "$MG" "1-3.2|10c4|ea60|AAA|ttyUSB0|Silabs" "1-4.x|10c4|ea60|BBB|ttyUSB1|Silabs"
# H: a pinnable board and a serial-less twin of the same VID:PID
mkmock "$MH" "1-1|10c4|ea60|AAA|ttyUSB0|Silabs" "1-2|10c4|ea60|-|ttyUSB1|NoSerial"

echo "== (a) copies in setup and start"
for f in tty_usbdev entry_matches; do
  check "a: $f byte-identical in setup and start" - cmp -s <(extract "$START" "$f") <(extract "$SETUP" "$f")
done
check "a: entries byte-identical in setup and start" - cmp -s <(extract "$START" entries) <(extract "$SETUP" entries)
# setup's entries (the one the scripts run under errexit/pipefail): an empty or comment-only file is
# not an error, comments and blank lines are dropped
en() { T; printf '' >"$TMP/en0"; printf '# c\n\n   \n' >"$TMP/en1"; printf ' A\n  # x\nB\n' >"$TMP/en2"
       x=$(entries "$TMP/en0"); y=$(entries "$TMP/en1"); z=$(entries "$TMP/en2" | tr '\n' '|')
       echo "OK [$x] [$y] [$z]"; }
run "$TMP/en" en
check "a: setup entries – empty/comment-only file is not an error under errexit" "$TMP/en" eval \
  "[[ \$rc == 0 ]] && has '$TMP/en' 'OK [] [] [ A|B|]'"
check "a: SERIAL_MAX equal" - test "$(var "$START" SERIAL_MAX | cut -d' ' -f1)" == "$(var "$SETUP" SERIAL_MAX | cut -d' ' -f1)"
filter="tr -cd '[:alnum:] ._:/()+-'"
check "a: character filter identical in usb_str, safe_str, serial_report" - \
  test "$(grep -cF -- "$filter" "$TMP/start.sh")" == 2 -a "$(grep -cF -- "$filter" "$TMP/setup.sh")" == 1

echo "== (b) setup serial_check and start load_serial_ids accept the same entries"
L64=$(printf 'A%.0s' {1..64}); L65=${L64}A
samples=(2886:8045 "$NRF" "$ESP" 10c4:ea60:a.b_c-d "1a86:7523:$L64" 10C4:EA60:AbC
         2886:804 2886:8045: "2886:8045:AB#CD" "2886:8045:$L65" 2886:8045:a/b zz86:8045 2886-8045
         "2886:8045:ab*" "2886:8045:x${ESC}y" "2886:8045:ä" "2886:8045:a=b" "2886:8045:a@b")
lists=("1a86:7523 1a86:7523" "1a86:7523 1a86:7523:X" "1a86:7523:X 1a86:7523:Y" "1a86:7523:X 1a86:7523:X"
       "2886:8045 303a:1001" "$NRF $ESP 10c4:ea60:A 10c4:ea60:B" "$NRF $ESP 10c4:ea60:A 10c4:ea60:B 1a86:7523"
       "10C4:EA60:X 10c4:ea60:X")
# setup accepts e (and normalises it) ⇔ start accepts the normalised form (setup writes that one)
setup_ok() { ( T; serial_check t "$@" >/dev/null; printf '%s\n' "${serial_list[@]}" >"$TMP/norm" ); }
start_ok() { ( S; printf '%s\n' "$@" >"$TMP/b-conf"; load_serial_ids "$TMP/b-conf" ); }
lower() { local e; for e in "$@"; do printf '%s%s\n' "$(tr A-F a-f <<<"${e:0:9}")" "${e:9}"; done; }
bcase() {
  local s=0 t=0
  if setup_ok "$@"; then s=1; mapfile -t norm <"$TMP/norm"; else mapfile -t norm < <(lower "$@"); fi
  start_ok "${norm[@]}" && t=1
  check "b: [$(printf '%s' "$*" | cat -v)] setup=$s start=$t" - test $s == $t
}
for e in "${samples[@]}"; do bcase "$e"; done
for l in "${lists[@]}"; do read -ra a <<<"$l"; bcase "${a[@]}"; done

echo "== (c) matching and the suggested line"
# T1: the enabled boards are found, each on its own tty
t1() { S; trusted; conf c1 "$NRF" "$ESP"; load_serial_ids "$CONF/usb-serial"; match_serial "$MA"
       for i in "${!serial_names[@]}"; do echo "FOUND ${serial_found[i]} ${serial_names[i]}"; done; }
run "$TMP/o" t1
check "c/T1: both boards matched" "$TMP/o" eval \
  "[[ \$rc == 0 ]] && has '$TMP/o' 'FOUND $NRF ttyACM0' && has '$TMP/o' 'FOUND $ESP ttyACM1'"

# T2: two boards enabled plus an unrelated, pinnable, unique device -> base command = ONLY the
# enabled entries; the device is an opt-in candidate row (tty, USB port path, maker, token)
t2() { S; trusted; conf c2 "$NRF" "$ESP"; list_serial "$MA"; }
run "$TMP/t2" t2
mapfile -t btok < <(base_tokens "$TMP/t2"); mapfile -t ctok < <(cand_tokens "$TMP/t2")
check "c/T2: base command = the enabled entries only" "$TMP/t2" eval \
  "base_ok '$TMP/t2' && [[ '${btok[*]}' == '$NRF $ESP' ]]"
check "c/T2: candidate = 0483:5740:ABC123, only as its own row" "$TMP/t2" test "${ctok[*]}" == "0483:5740:ABC123"
check "c/T2: candidate row: tty, USB port path, maker/product, token" "$TMP/t2" \
  has "$TMP/t2" "    ttyACM2  USB port 1-3  (STMicro / Board)  --usb-serial 0483:5740:ABC123"
check "c/T2: opt-in wording, replaces-the-list and total-of-4 notice, identify hint" "$TMP/t2" eval \
  "has '$TMP/t2' '$CANDHDR' && has '$TMP/t2' 'REPLACES the enabled one as a whole (hence the base command)' \
   && has '$TMP/t2' 'at most 4 entries in total: 2 enabled, so append at most 2.' \
   && has '$TMP/t2' 'Not sure which is which? Unplug one board and run --list-serial again; the port path shows the physical USB port.' \
   && hasnt '$TMP/t2' 'Suggested line'"
check "c/T2: identify hint warns about boards in use ('not a board a running …')" "$TMP/t2" \
  has "$TMP/t2" "  – not a board a running --serial session or a host program is using (it loses its port)."

# T4b: base command + candidate tokens chosen for the two boards: setup accepts them, start matches
# them without an abort. (1) NRF enabled, ESP a candidate (ABC123 left out); (2) nothing enabled,
# both boards candidates; (3) control: T2's base + its candidate (3 ports)
t4l() { S; trusted; if (( $# )); then conf c4l "$@"; else noconf c4l; fi; list_serial "$MA"; }
pick() { local t; for t in "$@"; do [[ $t == "$NRF" || $t == "$ESP" ]] && echo "$t"; done; }
t4b() { S; trusted; conf c4b "${sel[@]}"; load_serial_ids "$CONF/usb-serial"; match_serial "$MA"
        echo "FOUND ${#serial_names[@]} SKIPPED ${#serial_skipped[@]}"; }
for v in 1 2 3; do
  case $v in
    1) run "$TMP/t4l1" t4l "$NRF"; mapfile -t btok < <(base_tokens "$TMP/t4l1")
       mapfile -t ctok < <(cand_tokens "$TMP/t4l1"); mapfile -t sel < <(pick "${btok[@]}" "${ctok[@]}"); want=2 ;;
    2) run "$TMP/t4l2" t4l; mapfile -t btok < <(base_tokens "$TMP/t4l2")
       mapfile -t ctok < <(cand_tokens "$TMP/t4l2"); mapfile -t sel < <(pick "${btok[@]}" "${ctok[@]}"); want=2 ;;
    3) mapfile -t btok < <(base_tokens "$TMP/t2"); mapfile -t ctok < <(cand_tokens "$TMP/t2")
       sel=("${btok[@]}" "${ctok[@]}"); want=3 ;;
  esac
  printf '%s\n' "base: ${btok[*]}" "cand: ${ctok[*]}" "sel: ${sel[*]}" >"$TMP/t4b$v.in"
  setup_ok "${sel[@]}"; src=$?
  run "$TMP/t4b$v" t4b; cat "$TMP/t4b$v.in" >>"$TMP/t4b$v"
  check "c/T4b($v): base + chosen candidates accepted by setup, matched by start ($want ports, no abort)" "$TMP/t4b$v" eval \
    "[[ $src == 0 && \$rc == 0 && ${#sel[@]} == $want ]] && has '$TMP/t4b$v' 'FOUND $want SKIPPED 0'"
done
check "c/T4b(1): base = NRF, candidates = ESP and ABC123" "$TMP/t4l1" eval \
  "[[ \$(base_tokens '$TMP/t4l1') == '$NRF' && \$(cand_tokens '$TMP/t4l1' | tr '\n' ' ') == '$ESP 0483:5740:ABC123 ' ]]"
check "c/T4b(2): nothing enabled -> base command is bare 'sudo claude-box-setup'" "$TMP/t4l2" \
  grep -qx "$BASEPFX" "$TMP/t4l2"

# Port path: '1-3.2' printed as is; a sysfs name that is not bus-port[.port…] -> '?'
tg() { S; trusted; noconf cg; list_serial "$MG"; }
run "$TMP/tg" tg
check "c: USB port path 1-3.2 shown, a non-port name shown as '?'" "$TMP/tg" eval \
  "has '$TMP/tg' '    ttyUSB0  USB port 1-3.2  (Silabs / Board)  --usb-serial 10c4:ea60:AAA' \
   && has '$TMP/tg' '    ttyUSB1  USB port ?  (Silabs / Board)  --usb-serial 10c4:ea60:BBB'"

# T3: unpinnable, ambiguous, multi-port and hostile devices -> never added, never a bare VID:PID
t3() { S; trusted; conf c3 "$NRF" "$ESP"; list_serial "$MB"; }
run "$TMP/t3" t3
check "c/T3: nothing addable -> no candidates, 'Nothing to add'" "$TMP/t3" eval \
  "[[ -z \$(cand_tokens '$TMP/t3') ]] && hasnt '$TMP/t3' '$CANDHDR' && has '$TMP/t3' 'Nothing to add'"
# T3a: config NRF+ESP, nothing addable -> the base command (exactly the enabled entries, after
# 'Nothing to add') and the REPLACES note are still printed: the notes invite enabling by hand
mapfile -t btok < <(base_tokens "$TMP/t3")
check "c/T3a: nothing addable -> Base command with exactly the enabled entries, after 'Nothing to add'" "$TMP/t3" eval \
  "base_ok '$TMP/t3' && [[ \$(grep -c '^Base command' '$TMP/t3') == 1 && '${btok[*]}' == '$NRF $ESP' ]] \
   && [[ \$(grep -n 'Nothing to add' '$TMP/t3' | cut -d: -f1) -lt \$(grep -n '^Base command' '$TMP/t3' | cut -d: -f1) ]]"
check "c/T3a: nothing addable -> REPLACES note and total, no identify hint" "$TMP/t3" eval \
  "has '$TMP/t3' 'REPLACES the enabled one as a whole (hence the base command)' \
   && has '$TMP/t3' 'at most 4 entries in total: 2 enabled, so append at most 2.' && hasnt '$TMP/t3' 'Not sure which is which'"
# T3b: no port at all, no config -> bare base command and the note
t3b() { S; trusted; noconf c3b; mkdir -p "$TMP/mockEmpty/class/tty"; list_serial "$TMP/mockEmpty"; }
run "$TMP/t3b" t3b
check "c/T3b: no port, no config -> bare base command and REPLACES note, no 'Nothing to add'" "$TMP/t3b" eval \
  "grep -qx '$BASEPFX' '$TMP/t3b' && has '$TMP/t3b' 'REPLACES the enabled one' && hasnt '$TMP/t3b' 'Nothing to add' \
   && has '$TMP/t3b' 'No USB serial port'"
for p in "ttyUSB0: not added – cannot be pinned (serial number outside" \
         "ttyUSB1: not added – cannot be pinned (no serial number); enable only by hand if you accept that EVERY device with 1a86:7523 is handed over" \
         "ttyUSB2: not added – cannot be pinned" "ttyUSB5: not added – cannot be pinned (no serial number)" \
         "ttyUSB3 ttyUSB4: not added – multi-port adapter"; do
  check "c/T3: note '${p:0:48}…'" "$TMP/t3" has "$TMP/t3" "$p"
done
check "c/T3: hostile strings printed without ESC" "$TMP/t3" no_esc "$TMP/t3"

# T5: same VID:PID on two devices: different serial numbers -> both added (pinned); identical
# serial numbers -> neither added; no config at all
t5() { S; trusted; noconf c5; list_serial "$MC"; }
run "$TMP/t5" t5
mapfile -t tok < <(cand_tokens "$TMP/t5")
check "c/T5: AAA and BBB (same VID:PID, different serials) both candidates" "$TMP/t5" \
  test "${tok[*]}" == "10c4:ea60:AAA 10c4:ea60:BBB"
check "c/T5: SAME/SAME not added, both noted" "$TMP/t5" eval \
  "has '$TMP/t5' 'ttyACM0: not added – 2 connected devices have 1a86:55d4 with serial number SAME' \
   && has '$TMP/t5' 'ttyACM1: not added – 2 connected devices have 1a86:55d4 with serial number SAME'"
check "c/T5: candidate rows tell them apart only by port and serial; identify hint shown" "$TMP/t5" eval \
  "has '$TMP/t5' '    ttyUSB0  USB port 1-1  (Silabs / Board)  --usb-serial 10c4:ea60:AAA' \
   && has '$TMP/t5' '    ttyUSB1  USB port 1-2  (Silabs / Board)  --usb-serial 10c4:ea60:BBB' \
   && has '$TMP/t5' 'Unplug one board and run --list-serial again' && grep -qx '$BASEPFX' '$TMP/t5'"
# T5b: live; AAA is enabled and its udev value is unknown -> BBB is not added (devices that match
# an enabled entry are checked too)
t5b() { S; trusted; conf c5b 10c4:ea60:AAA; udevadm() { :; }
        udev_short() { case $1 in ttyUSB0) printf '' ;; ttyUSB1) printf BBB ;; *) printf SAME ;; esac; }
        list_serial "$MC" live; }
run "$TMP/t5b" t5b
check "c/T5b: enabled twin with unknown udev value -> BBB not added" "$TMP/t5b" eval \
  "[[ -z \$(cand_tokens '$TMP/t5b') ]] && has '$TMP/t5b' 'ttyUSB1: not added – ttyUSB0 (also 10c4:ea60) has a udev ID_SERIAL_SHORT'"
# T5c: live, udev agrees with sysfs -> AAA and BBB added; T5d: BBB's udev value unknown -> AAA
# (whose rule could then also match BBB) refused, BBB added with the settle note
t5c() { S; trusted; noconf c5c; udevadm() { :; }
        udev_short() { case $1 in ttyUSB0) printf AAA ;; ttyUSB1) printf BBB ;; *) printf SAME ;; esac; }
        list_serial "$MC" live; }
run "$TMP/t5c" t5c
mapfile -t tok < <(cand_tokens "$TMP/t5c")
check "c/T5c: live, udev = sysfs -> AAA and BBB added" "$TMP/t5c" test "${tok[*]}" == "10c4:ea60:AAA 10c4:ea60:BBB"
t5d() { S; trusted; noconf c5d; udevadm() { :; }
        udev_short() { case $1 in ttyUSB0) printf AAA ;; ttyUSB1) printf '' ;; *) printf SAME ;; esac; }
        list_serial "$MC" live; }
run "$TMP/t5d" t5d
mapfile -t tok < <(cand_tokens "$TMP/t5d")
check "c/T5d: other device's udev unknown -> AAA refused, BBB added with note" "$TMP/t5d" eval \
  "[[ '${tok[*]}' == 10c4:ea60:BBB ]] && has '$TMP/t5d' 'ttyUSB0: not added – ttyUSB1 (also 10c4:ea60) has a udev ID_SERIAL_SHORT that is equal to this serial number or unknown' \
   && has '$TMP/t5d' 'ttyUSB1: udev value not available'"

# T5e: live; a serial-less twin of the same VID:PID has no udev value -> not a conflict (a rule
# pinned to AAA cannot match a device without ID_SERIAL_SHORT): AAA a candidate, the twin noted
t5e() { S; trusted; noconf c5e; udevadm() { :; }
        udev_short() { case $1 in ttyUSB0) printf AAA ;; *) printf '' ;; esac; }
        list_serial "$MH" live; }
run "$TMP/t5e" t5e
mapfile -t tok < <(cand_tokens "$TMP/t5e")
check "c/T5e: serial-less twin with empty udev value -> AAA a candidate, twin not" "$TMP/t5e" eval \
  "[[ '${tok[*]}' == 10c4:ea60:AAA ]] && has '$TMP/t5e' 'ttyUSB1: not added – cannot be pinned (no serial number)' \
   && hasnt '$TMP/t5e' 'ttyUSB0: not added'"

# T10: sysfs "AB CD" and "AB_CD", udev reports AB_CD for both -> neither added ("AB CD" cannot be
# pinned; a rule for AB_CD would also hand over the "AB CD" device). Without udev (control): AB_CD
# would be added – so it is the udev check that refuses it.
t10() { S; trusted; noconf c10; udevadm() { :; }; udev_short() { printf AB_CD; }; list_serial "$MF" live; }
run "$TMP/t10" t10
check "c/T10: 'AB CD'/'AB_CD' with udev AB_CD for both -> neither added" "$TMP/t10" eval \
  "[[ -z \$(cand_tokens '$TMP/t10') ]] && has '$TMP/t10' 'ttyUSB0: not added – cannot be pinned (serial number outside' \
   && has '$TMP/t10' 'ttyUSB1: not added – ttyUSB0 (also 10c4:ea60) has a udev ID_SERIAL_SHORT that is equal to this serial number or unknown'"
t10b() { S; trusted; noconf c10b; list_serial "$MF"; }
run "$TMP/t10b" t10b
mapfile -t tok < <(cand_tokens "$TMP/t10b")
check "c/T10: control without udev -> AB_CD added" "$TMP/t10b" test "${tok[*]}" == "10c4:ea60:AB_CD"

# T6: live mode, udev stubbed: empty udev value = unknown (pinned form kept, note); a different
# udev value = cannot be pinned (not added)
t6() { S; trusted; noconf c6; udevadm() { :; }
       udev_short() { case $1 in ttyACM0) printf '' ;; ttyUSB0) printf 'OTHER' ;; esac; }
       list_serial "$MD" live; }
run "$TMP/t6" t6
mapfile -t tok < <(cand_tokens "$TMP/t6")
check "c/T6: empty udev -> pinned form kept, only that port added" "$TMP/t6" test "${tok[*]}" == "$NRF"
check "c/T6: empty udev -> 'equal: unknown' and settle note" "$TMP/t6" eval \
  "has '$TMP/t6' '(equal: unknown)' && has '$TMP/t6' 'ttyACM0: udev value not available – re-run after the device settles'"
check "c/T6: udev differs -> not added" "$TMP/t6" \
  has "$TMP/t6" "ttyUSB0: not added – cannot be pinned (udev ID_SERIAL_SHORT differs from the sysfs serial number)"

# T7: invalid or untrusted enabled list -> no line at all (it would drop the list)
t7a() { S; trusted; conf c7 2886:8045 2886:8045:X; list_serial "$MA"; }
t7b() { S; untrusted; conf c7 "$NRF"; list_serial "$MA"; }
run "$TMP/t7a" t7a
check "c/T7: invalid config -> no base command, no candidates, says why" "$TMP/t7a" eval \
  "! has_base '$TMP/t7a' && hasnt '$TMP/t7a' '$CANDHDR' && has '$TMP/t7a' 'No base command and no candidates: the enabled list is invalid'"
run "$TMP/t7b" t7b
check "c/T7: untrusted config -> no base command, no candidates, says why" "$TMP/t7b" eval \
  "! has_base '$TMP/t7b' && hasnt '$TMP/t7b' '$CANDHDR' && has '$TMP/t7b' 'No base command and no candidates: the enabled list is not trusted'"

# T8: SERIAL_MAX entries already enabled -> base keeps them, the candidate is shown, "no room"
t8() { S; trusted; conf c8 "$NRF" "$ESP" 10c4:ea60:X 1a86:7523:Y; list_serial "$MA"; }
run "$TMP/t8" t8
check "c/T8: 4 enabled -> base = the 4, candidate listed, 'append at most 0' and 'No room left'" "$TMP/t8" eval \
  "[[ \$(base_tokens '$TMP/t8' | wc -l) == 4 && \$(cand_tokens '$TMP/t8') == 0483:5740:ABC123 ]] \
   && has '$TMP/t8' '4 enabled, so append at most 0.' && has '$TMP/t8' 'No room left'"

# T9: a bare entry with two matching devices -> start aborts (ambiguous)
t9() { S; trusted; conf c9 0403:6001; load_serial_ids "$CONF/usb-serial"; match_serial "$MB"; }
run "$TMP/t9" t9
check "c/T9: bare entry on two devices aborts as ambiguous" "$TMP/t9" eval \
  "[[ \$rc != 0 ]] && has '$TMP/t9' '2 serial ports of 0403:6001 (ttyUSB2 ttyUSB5) – ambiguous'"

# Over all list_serial runs: every candidate carries a serial number (never a bare VID:PID), no
# candidate token ever appears on the base-command line, and the base line holds nothing else
allpinned=1 baseclean=1 nbase=0
: >"$TMP/allc.log"
for f in t2 t3 t3b t4l1 t4l2 tg t5 t5b t5c t5d t5e t6 t7a t7b t8 t10 t10b; do
  while read -r t; do [[ $t != BAD && ${#t} -gt 10 ]] || { allpinned=0; echo "$f: bare/bad candidate $t" >>"$TMP/allc.log"; }; done \
    < <(cand_tokens "$TMP/$f")
  base_ok "$TMP/$f" || { baseclean=0; echo "$f: base line malformed" >>"$TMP/allc.log"; }
  has_base "$TMP/$f" && nbase=$((nbase + 1))
  while read -r t; do
    ! grep -qxF -- "$t" <(base_tokens "$TMP/$f") || { baseclean=0; echo "$f: candidate $t on the base line" >>"$TMP/allc.log"; }
  done < <(cand_tokens "$TMP/$f")
done
check "c: no bare VID:PID among the candidates" "$TMP/allc.log" test $allpinned == 1
check "c: no candidate token on any base-command line ($nbase base lines checked)" "$TMP/allc.log" \
  test $baseclean == 1 -a $nbase -ge 8

check "c: start's missing-config hint asks for VID:PID:SERIAL and points to --list-serial" - eval \
  "grep -qF 'enable with: sudo claude-box-setup --usb-serial VID:PID:SERIAL (find the values with: claude-box-start --list-serial)' '$START' \
   && ! grep -qF -- '--usb-serial VID:PID\"' '$START'"

check "c: setup no longer promises a 'ready --usb-serial line'" - eval "! grep -qF 'ready --usb-serial line' '$SETUP'"
check "c: setup's enable hints ask for VID:PID:SERIAL and point to --list-serial (6c footer, empty-list abort)" - eval \
  "grep -qF 'echo \"6c ✓ serial: no enablement (enable with: sudo claude-box-setup --usb-serial VID:PID:SERIAL (find the values with: claude-box-start --list-serial))\"' '$SETUP' \
   && grep -qF '\"set it with: sudo claude-box-setup --usb-serial VID:PID:SERIAL [--usb-serial …] (find the values with: claude-box-start --list-serial)\"' '$SETUP' \
   && ! grep -qE '(enable|set it) with: sudo claude-box-setup --usb-serial VID:PID\\[' '$SETUP'"

echo "== (e) no control characters from config or device names"
e1() { S; conf e1 "2886:8045:a${ESC}[31mb"; load_serial_ids "$CONF/usb-serial" || abort "${serial_err[@]}"; }
run "$TMP/e1" e1
check "e: load_serial_ids format error printed without ESC" "$TMP/e1" eval \
  "[[ \$rc != 0 ]] && has '$TMP/e1' 'is not VID:PID[:SERIAL]' && no_esc '$TMP/e1'"
e2() { S; trusted; conf e2 "${NRF:0:9}"; list_serial "$ME"; conf e2 "2886:8045:a${ESC}b"; list_serial "$ME"; }
run "$TMP/e2" e2
check "e: list_serial config-invalid line without ESC" "$TMP/e2" no_esc "$TMP/e2"
e3() { S; trusted; conf e3 "$NRF"; load_serial_ids "$CONF/usb-serial"; match_serial "$ME"; }
run "$TMP/e3" e3
check "e: match_serial 'unexpected device name' without ESC" "$TMP/e3" eval \
  "[[ \$rc != 0 ]] && has '$TMP/e3' 'unexpected device name' && no_esc '$TMP/e3'"

echo "== (f) skipped entries: notice once, listed in the session file"
f1() { S; trusted; conf f1 "$NRF" "$ESP"; load_serial_ids "$CONF/usb-serial"
       match_serial "$MB"; echo "SKIPPED ${serial_skipped[*]}"; match_serial "$MB" quiet; echo "SKIPPED2 ${serial_skipped[*]}"
       # session_md with the values start would have; only the serial part is checked
       box_wipe=1 recover=0 first=1 PROXY_IP=10.89.99.2 image_id=0123456789abcdef IMAGE=localhost/claude-box
       MEMORY=4g PIDS=512 project= WORK_SIZE=2g inbox_mount=() forwards=() team= usb=0 serial=1
       serial_nodes=(/dev/ttyACM0)
       session_md >"$TMP/f1.md"; }
run "$TMP/f1" f1
check "f: skipped entry recorded in both passes" "$TMP/f1" eval \
  "has '$TMP/f1' 'SKIPPED $ESP' && has '$TMP/f1' 'SKIPPED2 $ESP'"
check "f: 'not connected – skipped' printed once" "$TMP/f1" test "$(grep -c 'is not connected – skipped' "$TMP/f1")" == 1
check "f: session file lists the found port" "$TMP/f1.md" has "$TMP/f1.md" "- Serial port (--serial): $NRF at /dev/ttyACM0."
check "f: session file lists the skipped entry" "$TMP/f1.md" \
  has "$TMP/f1.md" "- Serial port (--serial): $ESP enabled but NOT connected at start – not available in this session."

echo "== (g) setup step 6c"
# stored list without entries -> abort (no silent removal)
g1() { T; CONF=$TMP/conf-g1; mkdir -p "$CONF"; printf '# only a comment\n' >"$CONF/usb-serial"
       serial_args=(); source "$TMP/setup-keep.sh"; echo "USB_SERIAL=${USB_SERIAL[*]}"; }
run "$TMP/g1" g1
check "g: empty stored list aborts" "$TMP/g1" eval "[[ \$rc != 0 ]] && has '$TMP/g1' 'contains no entry'"
g2() { T; CONF=$TMP/conf-g2; mkdir -p "$CONF"; printf '%s\n' "$NRF" >"$CONF/usb-serial"
       serial_args=(); source "$TMP/setup-keep.sh"; echo "USB_SERIAL=${USB_SERIAL[*]}"; }
run "$TMP/g2" g2
check "g: stored list kept" "$TMP/g2" eval "[[ \$rc == 0 ]] && has '$TMP/g2' 'USB_SERIAL=$NRF'"
# a new list replacing the stored one: 'removed:' names the dropped entries (only when there are
# any), 'kept:'/'added:' the rest; stored VID:PID compared in lower case
g5() { T; CONF=$TMP/conf-g5; rm -rf "$CONF"; mkdir -p "$CONF"; read -ra old <<<"$OLD"; printf '%s\n' "${old[@]}" >"$CONF/usb-serial"
       read -ra serial_args <<<"$NEW"; serial_new=("${serial_args[@]}")
       source "$TMP/setup-keep.sh"; echo "USB_SERIAL=${USB_SERIAL[*]}"; }
OLD="$NRF $ESP" NEW=$NRF run "$TMP/g5a" g5
check "g: list shrinks -> 'removed:' lists the dropped entry, 'kept:' the rest, nothing added" "$TMP/g5a" eval \
  "[[ \$rc == 0 ]] && has '$TMP/g5a' '  removed: $ESP' && has '$TMP/g5a' '  kept: $NRF' && hasnt '$TMP/g5a' 'added:' \
   && has '$TMP/g5a' 'USB_SERIAL=$NRF'"
OLD=$NRF NEW="$NRF $ESP" run "$TMP/g5b" g5
check "g: only adding -> 'added:', nothing about removal" "$TMP/g5b" eval \
  "[[ \$rc == 0 ]] && has '$TMP/g5b' '  added: $ESP' && has '$TMP/g5b' '  kept: $NRF' && hasnt '$TMP/g5b' 'removed'"
OLD=10C4:EA60:X NEW=10c4:ea60:X run "$TMP/g5c" g5
check "g: stored VID:PID in upper case = same entry -> kept, not removed" "$TMP/g5c" eval \
  "[[ \$rc == 0 ]] && has '$TMP/g5c' '  kept: 10c4:ea60:X' && hasnt '$TMP/g5c' 'removed'"
OLD=$NRF NEW=off run "$TMP/g5d" g5
check "g: 'off' -> no replace notice" "$TMP/g5d" eval "[[ \$rc == 0 ]] && hasnt '$TMP/g5d' 'replaces the stored one'"
# running --serial session (lock held) -> notice; no session, no lock file, a symlink or a FIFO ->
# silent. setpriv and runuser are stubbed (the test is not root): they log their arguments, whether
# fd 9 (setup's own lock) reached them, and run the probe as the test user. PATH holds only the
# tools the probe needs, so the host's real setpriv/runuser are never found. HAVE picks which
# stubs exist; FAIL makes them fail like for a non-root caller; PRE/POST print around the probe
# (like a PAM module would).
LOCK=$TMP/run/claude-box.serial.lock RULOG=$TMP/runuser.log FDLOG=$TMP/fd9.log
mkdir -p "$TMP/bin"
for c in timeout bash flock id; do ln -sf "$(command -v "$c")" "$TMP/bin/$c"; done
g3() { TESTRUN=$TMP/run; SUDO_USER=$(id -un); PATH=$TMP/bin
       exec 9>/dev/null   # stands in for setup's 'exec 9> /run/claude-box-setup.lock'
       [[ $( [[ -e /proc/self/fd/9 ]] && echo y ) == y ]] && echo "CTL fd9 inherited without 9>&-"
       fd9() { [[ ! -e /proc/self/fd/9 ]] || echo "FD9 $1" >>"$FDLOG"; }
       if [[ ${HAVE:-} == *setpriv* ]]; then
         setpriv() { printf 'setpriv %s\n' "$*" >>"$RULOG"; fd9 setpriv
                     [[ -z ${FAIL:-} ]] || { echo "setpriv: setgroups failed" >&2; return 1; }
                     [[ $1 == --reuid=$(id -u) && $2 == --regid=$(id -g) && $3 == --init-groups && $4 == -- ]] || return 1
                     shift 4; printf '%b' "${PRE:-}"; "$@"; printf '%b' "${POST:-}"; }
       fi
       if [[ ${HAVE:-} == *runuser* ]]; then
         runuser() { printf 'runuser %s\n' "$*" >>"$RULOG"; fd9 runuser
                     [[ -z ${FAIL:-} ]] || { echo "runuser: may not be used by non-root users" >&2; return 1; }
                     [[ $1 == -u && $2 == "$SUDO_USER" && $3 == -- ]] || return 1
                     shift 3; printf '%b' "${PRE:-}"; "$@"; printf '%b' "${POST:-}"; }
       fi
       source "$TMP/setup-lock.sh"; echo END; }
mkdir -p "$TMP/run"; : >"$FDLOG"
: >"$RULOG"; HAVE=setpriv,runuser run "$TMP/g3a" g3
check "g: no lock file -> no notice, nothing run" "$TMP/g3a" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3a' 'session is running' && [[ ! -s '$RULOG' ]]"
check "g: control – fd 9 is inherited unless closed (else the fd-9 test proves nothing)" "$TMP/g3a" \
  has "$TMP/g3a" "CTL fd9 inherited"
: >"$LOCK"
: >"$RULOG"; HAVE=setpriv,runuser run "$TMP/g3b" g3
check "g: lock free -> no notice" "$TMP/g3b" eval "[[ \$rc == 0 ]] && hasnt '$TMP/g3b' 'session is running'"
check "g: probe runs via setpriv as \$SUDO_USER first, runuser not called" "$RULOG" eval \
  "[[ \$(wc -l <'$RULOG') == 1 ]] && grep -q '^setpriv --reuid=$(id -u) --regid=$(id -g) --init-groups -- timeout 5 bash -c ' '$RULOG'"
# the holder IS the process that holds the lock (exec, no fork), so killing it frees the lock and
# leaves nothing behind (a forked 'flock … sleep' would keep sleep, the lock and the output open)
( exec 9<"$LOCK"; flock -x 9; exec sleep 60 ) >/dev/null 2>&1 & holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do flock -n -s "$LOCK" true || break; sleep 0.2; done
: >"$RULOG"; HAVE=setpriv,runuser run "$TMP/g3c" g3
check "g: lock held -> notice (via setpriv), no abort" "$TMP/g3c" eval \
  "[[ \$rc == 0 ]] && has '$TMP/g3c' '! Warning: a --serial session is running' && has '$TMP/g3c' END \
   && grep -q '^setpriv ' '$RULOG' && ! grep -q '^runuser ' '$RULOG'"
: >"$RULOG"; HAVE=runuser run "$TMP/g3r" g3
check "g: no setpriv -> runuser fallback (-u \$SUDO_USER --), notice" "$TMP/g3r" eval \
  "[[ \$rc == 0 ]] && has '$TMP/g3r' 'session is running' && [[ \$(wc -l <'$RULOG') == 1 ]] \
   && grep -q '^runuser -u $(id -un) -- timeout 5 bash -c ' '$RULOG'"
: >"$RULOG"; HAVE=setpriv PRE='Last login: today\nWelcome\n' run "$TMP/g3p" g3
check "g: lines printed before 'held' (PAM-like) -> still a notice (last line counts)" "$TMP/g3p" \
  has "$TMP/g3p" 'session is running'
: >"$RULOG"; HAVE=runuser POST='bye\n' run "$TMP/g3q" g3
check "g: 'held' not on the last line -> silent" "$TMP/g3q" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3q' 'session is running' && has '$TMP/g3q' END"
: >"$RULOG"; HAVE=setpriv FAIL=1 run "$TMP/g3f" g3
check "g: setpriv fails -> silent (not read as 'held')" "$TMP/g3f" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3f' 'session is running' && has '$TMP/g3f' END && [[ -s '$RULOG' ]]"
: >"$RULOG"; HAVE=runuser FAIL=1 run "$TMP/g3g" g3
check "g: runuser fails -> silent (not read as 'held')" "$TMP/g3g" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3g' 'session is running' && has '$TMP/g3g' END && [[ -s '$RULOG' ]]"
: >"$RULOG"; HAVE= run "$TMP/g3n" g3
check "g: neither setpriv nor runuser -> silent, nothing run" "$TMP/g3n" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3n' 'session is running' && has '$TMP/g3n' END && [[ ! -s '$RULOG' ]]"
check "g: the probe never inherits setup's lock fd 9 (setpriv and runuser)" "$FDLOG" eval \
  "[[ ! -s '$FDLOG' ]] && has '$TMP/g3c' 'CTL fd9' && has '$TMP/g3r' 'CTL fd9'"
# the held lock file moved aside, the lock path now a symlink to it: never followed, nothing run
mv "$LOCK" "$TMP/held.lock"; ln -s "$TMP/held.lock" "$LOCK"
: >"$RULOG"; HAVE=setpriv,runuser run "$TMP/g3d" g3
check "g: lock path is a symlink (to a held lock) -> silent, nothing opened" "$TMP/g3d" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3d' 'session is running' && has '$TMP/g3d' END && [[ ! -s '$RULOG' ]]"
rm -f "$LOCK"; mkfifo "$LOCK"
: >"$RULOG"; HAVE=setpriv,runuser run "$TMP/g3e" g3
check "g: lock path is a FIFO -> silent, nothing opened" "$TMP/g3e" eval \
  "[[ \$rc == 0 ]] && hasnt '$TMP/g3e' 'session is running' && has '$TMP/g3e' END && [[ ! -s '$RULOG' ]]"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# serial_report: the udev value goes through the filter and is marked when it changed
g4() { T; MOCK=$MA U=claude USB_SERIAL=("$NRF"); stat() { echo root; }
       udevadm() { printf 'ID_SERIAL_SHORT=%s\n' "$UDEVVAL"; }; serial_report; }
UDEVVAL=$HOSTILE run "$TMP/g4a" g4
check "g: serial_report hostile udev value -> '(sanitised)', no ESC" "$TMP/g4a" eval \
  "has '$TMP/g4a' 'rule did not apply' && has '$TMP/g4a' ' (sanitised))' && no_esc '$TMP/g4a'"
UDEVVAL=3712289D886D0781 run "$TMP/g4b" g4
check "g: serial_report clean udev value -> no marker" "$TMP/g4b" eval \
  "has '$TMP/g4b' 'ID_SERIAL_SHORT=3712289D886D0781)' && hasnt '$TMP/g4b' 'sanitised'"
# serial_report's filter copy == start's safe_str, for every value (compare before cutting to 64)
L70=$(printf 'B%.0s' {1..70})
fok=1
for v in "$HOSTILE" "$L70" "" "$ESC" 3712289D886D0781 "AB CD" "${L70}$ESC" "a)b"; do
  UDEVVAL=$v run "$TMP/g4c" g4
  got=$(sed -n 's/.*(udev ID_SERIAL_SHORT=\(.*\))$/\1/p' "$TMP/g4c")
  want=$( S; safe_str "$v" )
  [[ $got == "$want" ]] || { fok=0; printf 'MISMATCH [%s] setup=[%s] start=[%s]\n' "$v" "$got" "$want" | cat -v >>"$TMP/g4c.log"; }
done
check "g: serial_report filter gives exactly safe_str's output (8 values)" "$TMP/g4c.log" test $fok == 1
UDEVVAL=$L70 run "$TMP/g4d" g4
check "g: clean 70-char udev value -> cut to 64, no marker" "$TMP/g4d" eval \
  "has '$TMP/g4d' 'ID_SERIAL_SHORT=${L70:0:64})' && hasnt '$TMP/g4d' 'sanitised'"

echo "== (h) setup's udev rule text"
rl() { T; U=claude; for e in 2886:8045 "$NRF" "$ESP"; do serial_rule_line "$e"; done; }
run "$TMP/rl" rl
printf '%s\n' \
  'SUBSYSTEM=="tty", KERNEL=="ttyUSB[0-9]*|ttyACM[0-9]*", IMPORT{builtin}="usb_id", ENV{ID_VENDOR_ID}=="2886", ENV{ID_MODEL_ID}=="8045", OWNER="claude"' \
  'SUBSYSTEM=="tty", KERNEL=="ttyUSB[0-9]*|ttyACM[0-9]*", IMPORT{builtin}="usb_id", ENV{ID_VENDOR_ID}=="2886", ENV{ID_MODEL_ID}=="8045", ENV{ID_SERIAL_SHORT}=="3712289D886D0781", OWNER="claude"' \
  'SUBSYSTEM=="tty", KERNEL=="ttyUSB[0-9]*|ttyACM[0-9]*", IMPORT{builtin}="usb_id", ENV{ID_VENDOR_ID}=="303a", ENV{ID_MODEL_ID}=="1001", ENV{ID_SERIAL_SHORT}=="58:E6:C5:19:A1:F8", OWNER="claude"' \
  >"$TMP/rl.want"
check "h: rule lines (bare, pinned, serial with ':') exactly as expected" "$TMP/rl" eval \
  "[[ \$rc == 0 ]] && cmp -s '$TMP/rl' '$TMP/rl.want'"
check "h: setup writes the rule only through serial_rule_line" - eval \
  "[[ \$(grep -c 'serial_rule_line \"\$e\" >> \"\$tmp\"' '$SETUP') == 1 && \$(grep -cF 'KERNEL==\\\"ttyUSB[0-9]*' '$SETUP') == 1 ]]"

echo "== (i) start find_serial: the node's owner, and udev's view when the rule did not apply"
mkdir -p "$TMP/dev"; : >"$TMP/dev/ttyACM0"
# STATUID = the node owner stat reports; the node is "owned" when it is the test user's uid
fs() { S; source "$TMP/find.sh"; trusted; conf fs "$NRF"; load_serial_ids "$CONF/usb-serial"
       MOCK=$MD TESTDEV=${FSDEV:-$TMP/dev} U=$(id -un)
       stat() { case $2 in %u) echo "$STATUID" ;; *) echo 'root 600' ;; esac; }
       as_claude() { "$@"; }; udevadm() { :; }; udev_short() { printf '%s' "$UDEVVAL"; }
       find_serial; echo "NODES ${serial_nodes[*]}"; }
STATUID=$(id -u) UDEVVAL= run "$TMP/i1" fs
check "i: owned node -> passed" "$TMP/i1" eval "[[ \$rc == 0 ]] && has '$TMP/i1' 'NODES $TMP/dev/ttyACM0'"
notme=$(( $(id -u) + 1 ))
STATUID=$notme UDEVVAL= run "$TMP/i2" fs
check "i: not owned, udev empty -> abort 'not available'" "$TMP/i2" eval \
  "[[ \$rc != 0 ]] && has '$TMP/i2' 'udev ID_SERIAL_SHORT not available' && hasnt '$TMP/i2' NODES"
STATUID=$notme UDEVVAL=3712289D886D0781 run "$TMP/i3" fs
check "i: not owned, udev same -> abort 'rule not applied'" "$TMP/i3" eval \
  "[[ \$rc != 0 ]] && has '$TMP/i3' 'entry=3712289D886D0781: same – rule not applied'"
STATUID=$notme UDEVVAL=$HOSTILE run "$TMP/i4" fs
check "i: not owned, udev differs (hostile) -> abort 'cannot be pinned', no ESC" "$TMP/i4" eval \
  "[[ \$rc != 0 ]] && has '$TMP/i4' ': differs – cannot be pinned' && has '$TMP/i4' '(sanitised)' && no_esc '$TMP/i4'"
mkdir -p "$TMP/dev2"; ln -s "$TMP/dev/ttyACM0" "$TMP/dev2/ttyACM0"
STATUID=$(id -u) UDEVVAL= FSDEV=$TMP/dev2 run "$TMP/i5" fs
check "i: node is a symlink (to an owned node) -> abort 'not a device node'" "$TMP/i5" eval \
  "[[ \$rc != 0 ]] && has '$TMP/i5' '$TMP/dev2/ttyACM0 is not a device node' && hasnt '$TMP/i5' NODES"

# ---- inbox note: which note when /inbox is not mounted (the block from 'inbox_mount=()' to its 'fi').
# as_claude is stubbed: CL_SEES=1 – '$U' can reach the path (runs the test), 0 – '$U' cannot (fails)
awk '/^inbox_mount=\(\)$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$START" >"$TMP/inbox.sh"
inbox() {  # inbox DIR – runs the block with INBOX_ROOT=DIR/inbox; output in $TMP/inbox.out
  ( U=claude INBOX_ROOT=$1/inbox OLD_INBOX_ROOT=$1/old
    as_claude() { (( CL_SEES )) && "$@"; }
    source "$TMP/inbox.sh" ) >"$TMP/inbox.out" 2>&1
}
check "inbox: block extracted" - eval "[[ -s '$TMP/inbox.sh' ]] && grep -q 'cannot be reached by' '$TMP/inbox.sh'"
mkdir -p "$TMP/ib1"
CL_SEES=1 inbox "$TMP/ib1"
check "inbox: missing for both -> 'does not exist or cannot be reached'" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib1/inbox does not exist or cannot be reached by 'claude'"
mkdir -p "$TMP/ib2/inbox"
CL_SEES=1 inbox "$TMP/ib2"
check "inbox: a folder '\$U' can read is mounted" "$TMP/inbox.out" has "$TMP/inbox.out" "Inbox: $TMP/ib2/inbox (host)"
CL_SEES=0 inbox "$TMP/ib2"
check "inbox: exists for you, '\$U' cannot reach it -> 'not a folder ... can open'" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib2/inbox is not a folder 'claude' can open"
# exists only for '$U' (a parent you cannot search): as_claude answers -e from another tree
mkdir -p "$TMP/ib3"
inbox_hidden() { ( U=claude INBOX_ROOT=$TMP/ib3/inbox OLD_INBOX_ROOT=$TMP/ib3/old
    as_claude() { [[ $1 == test && $2 == -e ]] && return 0; return 1; }
    source "$TMP/inbox.sh" ) >"$TMP/inbox.out" 2>&1; }
inbox_hidden
check "inbox: exists only for '\$U' (you cannot search a parent) -> not reported as missing" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib3/inbox is not a folder 'claude' can open"

# '$U' sees a folder but cannot read it (test -d ok, test -r fails) -> not mounted, the 'not readable' note
inbox_noread() { ( U=claude INBOX_ROOT=$TMP/ib2/inbox OLD_INBOX_ROOT=$TMP/ib2/old
    as_claude() { [[ $1 == test && $2 == -d ]]; }
    source "$TMP/inbox.sh"; echo "mount=${#inbox_mount[@]}" ) >"$TMP/inbox.out" 2>&1; }
inbox_noread
check "inbox: '\$U' sees the folder but cannot read it -> 'not readable for', not mounted" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib2/inbox is not readable for' && has '$TMP/inbox.out' 'mount=0'"
# '$U' can list the folder but not search it (test -d and -r ok, -x fails) -> not mounted, the
# 'not a folder ... can open' note (G1-RT2 S-opus.4, the -x point)
inbox_nox() { ( U=claude INBOX_ROOT=$TMP/ib2/inbox OLD_INBOX_ROOT=$TMP/ib2/old
    as_claude() { [[ $1 == test && ( $2 == -d || $2 == -r ) ]]; }
    source "$TMP/inbox.sh"; echo "mount=${#inbox_mount[@]}" ) >"$TMP/inbox.out" 2>&1; }
inbox_nox
check "inbox: '\$U' can read but not search the folder (-x fails) -> 'not a folder ... can open', not mounted" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib2/inbox is not a folder' && has '$TMP/inbox.out' 'mount=0' && ! has '$TMP/inbox.out' 'Inbox: '"
# the old name: only the old folder exists -> the rename note
mkdir -p "$TMP/ib4/old"
CL_SEES=1 inbox "$TMP/ib4"
check "inbox: only the old folder exists -> the rename note" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib4/old is now called $TMP/ib4/inbox"
CL_SEES=0 inbox "$TMP/ib4"
check "inbox: only the old folder, '\$U' sees nothing -> the rename note" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib4/old is now called $TMP/ib4/inbox"
# old AND new exist, '$U' cannot open the new one: the new folder's problem, not a rename (setup
# refuses to rename onto an existing folder) – G1 S-opus.4
mkdir -p "$TMP/ib4/inbox"
CL_SEES=0 inbox "$TMP/ib4"
check "inbox: old and new folder, '\$U' cannot open the new one -> 'not a folder ... can open', no rename note" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib4/inbox is not a folder' && ! has '$TMP/inbox.out' 'is now called'"
CL_SEES=1 inbox "$TMP/ib4"
check "inbox: old and new folder, '\$U' can read the new one -> mounted" "$TMP/inbox.out" has "$TMP/inbox.out" "Inbox: $TMP/ib4/inbox (host)"
echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
