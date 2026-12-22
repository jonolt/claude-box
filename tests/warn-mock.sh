#!/usr/bin/env bash
# =============================================================================
#  tests/warn-mock.sh – checks that every '! ' warning of claude-box-start goes through warn (and is
#  counted), that warn_pause sits before the re-checks and the podman run, and what warn_pause
#  does: no warning – reads nothing; Enter – continues; end of input or a read error – aborts.
#  No root, no network, no podman; writes only to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/warn-mock.sh      (exit 0 = all PASS)
#
#  The functions under test are cut out of claude-box-start by name (never copied here), so the
#  test always runs the code as committed. What it does NOT cover: a real terminal (Ctrl-C ends the
#  script through its EXIT trap – checked by hand), and that Claude's screen really clears.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
TMP=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
# check NAME OUTFILE CMD... – PASS if CMD succeeds (OUTFILE is shown on FAIL, '-' for none)
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()    { grep -qF -- "$2" "$1"; }        # has FILE TEXT
hasnt()  { [[ -f $1 ]] && ! grep -qF -- "$2" "$1"; }
# extract NAME – one function definition of start, by name: a one-line 'name() { …; }' or from
# 'name() {' up to the first line that is only '}'
extract() {
  awk -v n="$1" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$START"
}
# line NUMBER of the first line matching the ERE (0 if none)
line() { grep -nE -- "$1" "$START" | head -1 | cut -d: -f1 | grep . || echo 0; }

# ---- (a) every '! ' line goes through warn (grep level)
# code lines (no comment lines) with a string that starts with '! ' – column 0 of the output
grep -nE "[\"']! " "$START" | grep -vE '^[0-9]+:[[:space:]]*#' >"$TMP/bang"
grep -vE "^[0-9]+:([[:space:]]*|.*[|&;{(][[:space:]]*)warn \"! " "$TMP/bang" >"$TMP/bang.other" || true
check "a: every string starting with '! ' is the first argument of a warn call" "$TMP/bang.other" \
  eval "[[ ! -s '$TMP/bang.other' ]]"
check "a: there are warn '! ' sites at all (at least 10)" "$TMP/bang" eval "(( \$(wc -l <'$TMP/bang') >= 10 ))"
grep -nE "(echo|printf)[^#]*[\"']! " "$START" >"$TMP/bang.echo" || true
check "a: no echo/printf prints a '! ' line directly" "$TMP/bang.echo" eval "[[ ! -s '$TMP/bang.echo' ]]"
# the indented '    ! Warning' lines belong to --list-serial (exits before anything starts) – only there
awk '/^list_serial\(\) \{/ { on = 1 } on && /^}$/ { on = 0 } !on && /echo "[[:space:]]+! / { print NR": "$0 }' \
  "$START" >"$TMP/bang.ind"
check "a: indented '! ' lines only inside list_serial (the --list-serial mode)" "$TMP/bang.ind" \
  eval "[[ ! -s '$TMP/bang.ind' ]]"
# known texts (byte-identical to before the helper; tests/inbox-mock.sh greps some of them)
for t in '! --team without a project name: /work is ephemeral' \
         '! Note: the running proxy no longer matches $CONF/' \
         '! Note: $INBOX_ROOT does not exist or cannot be reached by' \
         '! --recover: the home volume is NOT cleaned.' \
         '! --usb: $usb_id ($usb_node) is in the container' \
         '! --serial: ${serial_found[i]} (${serial_nodes[i]}, ${serial_infos[i]}) is in the container'; do
  check "a: warn \"$t…\"" - grep -qF -- "warn \"$t" "$START"
done
# warn itself: prints its arguments as lines, unchanged, and counts one warning per call
{ grep -xF 'warnings=0' "$START"; extract warn; } >"$TMP/warn.sh"
( source "$TMP/warn.sh"; warn '! a  b' '  -n x' '\t'; warn '! c'; echo "count=$warnings" ) >"$TMP/w.out" 2>&1
printf '%s\n' '! a  b' '  -n x' '\t' '! c' 'count=2' >"$TMP/w.want"
check "a: warn prints each argument as one line, byte for byte, and counts per call" "$TMP/w.out" \
  cmp -s "$TMP/w.out" "$TMP/w.want"
# the inbox block (as tests/inbox-mock.sh cuts it) counts its note
{ cat "$TMP/warn.sh"; awk '/^inbox_mount=\(\)$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$START"; } >"$TMP/inbox.sh"
( U=claude INBOX_ROOT=$TMP/none/inbox OLD_INBOX_ROOT=$TMP/none/old
  as_claude() { "$@"; }
  source "$TMP/inbox.sh"; echo "count=$warnings" ) >"$TMP/ib.out" 2>&1
check "a: an inbox note is counted as a warning" "$TMP/ib.out" eval \
  "has '$TMP/ib.out' '! Note: $TMP/none/inbox does not exist' && has '$TMP/ib.out' 'count=1'"

# ---- (b) order: the pause before every re-check and before the podman run, no warning after it
n_pause=$(grep -cxE 'warn_pause' "$START")
check "b: warn_pause is called exactly once (top level)" - eval "(( $n_pause == 1 ))"
l_pause=$(line '^warn_pause$')
l_usb=$(awk '/^  usb_prev=\$usb_node$/ { p = 1; next } p && /^  find_usb$/ { print NR; exit }' "$START")
l_ser=$(line '^  find_serial quiet$')
l_proj=$(awk -v p="$l_pause" 'NR > p && /realpath -e -- "\$path"/ { print NR; exit }' "$START")
l_team=$(grep -nF 'why=$(LC_ALL=C verify_team "$team_dir")' "$START" | tail -1 | cut -d: -f1)
l_cp=$(line 'as_claude cp -- "\$team_dir/preamble\.md"')
l_run=$(line '^as_claude podman run --rm -it ')
l_lastwarn=$(grep -nE "(^|[|&;{(])[[:space:]]*warn \"! " "$START" | tail -1 | cut -d: -f1)
echo "     | lines: pause=$l_pause usb-recheck=${l_usb:-?} serial-recheck=$l_ser project-recheck=${l_proj:-?} team-reverify=${l_team:-?} preamble-copy=$l_cp podman-run=$l_run last-warn=$l_lastwarn"
check "b: pause before the --usb re-check (find_usb)"         - eval "(( $l_pause > 0 && ${l_usb:-0} > $l_pause ))"
check "b: pause before the --serial re-check (find_serial quiet)" - eval "(( $l_pause > 0 && $l_ser > $l_pause ))"
check "b: the project folder is re-checked after the pause"   - eval "(( ${l_proj:-0} > $l_pause ))"
check "b: team re-verify and preamble copy after the pause"  - eval "(( ${l_team:-0} > $l_pause && $l_cp > $l_pause ))"
check "b: pause before the final podman run"                  - eval "(( $l_run > $l_pause ))"
check "b: no warning is printed after the pause"              - eval "(( $l_lastwarn < $l_pause ))"
awk -v p="$l_pause" -v r="$l_run" 'NR > p && NR < r && /^[[:space:]]*find_serial$/ { print NR": "$0 }' "$START" >"$TMP/b.loud"
check "b: the re-check after the pause is quiet (no loud find_serial between pause and run)" "$TMP/b.loud" \
  eval "[[ ! -s '$TMP/b.loud' ]]"

# ---- (c) warn_pause itself (with abort and warn as in start)
{ extract abort; cat "$TMP/warn.sh"; extract warn_pause; } >"$TMP/pause.sh"
check "c: abort, warn and warn_pause extracted" - eval "grep -q '^warn_pause() {' '$TMP/pause.sh' && grep -q '^abort() {' '$TMP/pause.sh'"
# pause N INPUT-MODE – N warnings, then warn_pause; afterwards reads the rest of stdin (what it left)
pause() {
  local n=$1 rc
  ( source "$TMP/pause.sh"; for ((k = 0; k < n; k++)); do warn "! w$k" >/dev/null; done
    warn_pause; rc=$?; IFS= read -r rest || rest="<eof>"; echo; echo "rc=$rc rest=$rest" )
}
printf 'left\n' | pause 0 >"$TMP/c0" 2>&1; rc=$?
check "c: zero warnings -> no output, reads nothing (stdin untouched), success" "$TMP/c0" \
  eval "(( $rc == 0 )) && [[ \$(cat '$TMP/c0') == \$'\\nrc=0 rest=left' ]]"
printf '\nleft\n' | pause 2 >"$TMP/c1" 2>&1; rc=$?
check "c: 2 warnings, input Enter -> summary, prompt, success, reads one line only" "$TMP/c1" \
  eval "(( $rc == 0 )) && has '$TMP/c1' '2 warning(s) above' && has '$TMP/c1' 'Enter: start Claude' \
        && has '$TMP/c1' 'rc=0 rest=left'"
printf 'some text\n' | pause 1 >"$TMP/c2" 2>&1; rc=$?
check "c: 1 warning, a typed line then Enter -> success" "$TMP/c2" eval "(( $rc == 0 )) && has '$TMP/c2' 'rc=0 rest=<eof>'"
pause 1 </dev/null >"$TMP/c3" 2>&1; rc=$?
check "c: 1 warning, EOF -> aborts non-zero, nothing after it runs" "$TMP/c3" \
  eval "(( $rc != 0 )) && has '$TMP/c3' 'no confirmation' && hasnt '$TMP/c3' 'rc='"
printf 'half' | pause 1 >"$TMP/c4" 2>&1; rc=$?
check "c: 1 warning, a partial line then EOF -> aborts (fail closed)" "$TMP/c4" \
  eval "(( $rc != 0 )) && has '$TMP/c4' 'no confirmation' && hasnt '$TMP/c4' 'rc='"
pause 1 <&- >"$TMP/c5" 2>&1; rc=$?
check "c: 1 warning, stdin closed (read error) -> aborts non-zero" "$TMP/c5" \
  eval "(( $rc != 0 )) && hasnt '$TMP/c5' 'rc='"
pause 0 <&- >"$TMP/c6" 2>&1; rc=$?
check "c: zero warnings, stdin closed -> still success (no read at all)" "$TMP/c6" \
  eval "(( $rc == 0 )) && has '$TMP/c6' 'rc=0 rest=<eof>'"
grep -A12 '^warn_pause() {' "$START" | awk '{ print } /^}$/ { exit }' >"$TMP/c.def"
check "c: warn_pause has no read timeout (-t)" "$TMP/c.def" eval "! grep -qE 'read [^|]*-t' '$TMP/c.def'"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
