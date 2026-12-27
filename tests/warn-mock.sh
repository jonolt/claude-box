#!/usr/bin/env bash
# =============================================================================
#  tests/warn-mock.sh – checks that every '! ' warning of claude-box-start goes through warn (and is
#  counted), that warn_pause sits before the re-checks and the podman run, and what warn_pause
#  does: no warning – reads nothing; input typed before the prompt is drained; only an empty line
#  (Enter) continues; any other reply, end of input or a read error – aborts. (d): the start lock
#  (fd 8) is held from the first-session decision through the pause and the re-checks and released
#  right before the podman run; a busy lock prints a waiting message before blocking (functional
#  test with a second process on a temp lock file, Ctrl-C while waiting included); cleanup releases
#  the project lock (fd 7) first and waits for fd 8 at most 5 s, else leaves the proxy running
#  (functional: free, released after 1 s, held throughout).
#  No root, no network, no podman; writes only to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/warn-mock.sh      (exit 0 = all PASS)
#
#  The functions under test are cut out of claude-box-start by name (never copied here), so the
#  test always runs the code as committed. What it does NOT cover: a real terminal (Ctrl-C ends the
#  script through its EXIT trap – checked by hand), and that Claude's screen really clears. The
#  typeahead drain is tested through a pipe (queued data, then the answer once the prompt is out),
#  not a pty: a terminal's canonical mode (a half-typed line is not readable yet) is not covered.
#  (a) is a grep over the source: it finds only literal '! ' strings ("! … or '! …); a '! ' line
#  built at run time (e.g. from a variable or printf format) is not seen.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
TMP=$(realpath "$(mktemp -d)") && [[ -d $TMP && $TMP == /?* ]] || { echo "FAIL: cannot create a temp folder (mktemp -d)"; exit 1; }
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
         '! --serial: ${serial_found[i]} (${serial_nodes[i]}, ${serial_infos[i]}) is in the container' \
         '! --serial: $id is not connected – skipped"' \
         '! --serial: $id is not connected – skipped; a ${id:0:9} with serial number'; do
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
# the --serial skip notices (warn in match_serial) come from the loud first find_serial, before the
# pause; the re-check after it passes 'quiet' (checked below), which prints and counts nothing
l_ms=$(line '^match_serial\(\) \{')
l_loud=$(line '^  find_serial$')
check "b: the loud find_serial (skip notices) runs before the pause, after match_serial is defined" - \
  eval "(( $l_ms > 0 && $l_loud > $l_ms && $l_loud < $l_pause ))"
awk -v p="$l_pause" -v r="$l_run" 'NR > p && NR < r && /^[[:space:]]*find_serial$/ { print NR": "$0 }' "$START" >"$TMP/b.loud"
check "b: the re-check after the pause is quiet (no loud find_serial between pause and run)" "$TMP/b.loud" \
  eval "[[ ! -s '$TMP/b.loud' ]]"

# ---- (c) warn_pause itself (with abort, warn and drain_typeahead as in start)
{ extract abort; cat "$TMP/warn.sh"; extract drain_typeahead; extract warn_pause; } >"$TMP/pause.sh"
check "c: abort, warn, drain_typeahead and warn_pause extracted" - eval "grep -q '^warn_pause() {' '$TMP/pause.sh' \
  && grep -q '^abort() {' '$TMP/pause.sh' && grep -q '^drain_typeahead() {' '$TMP/pause.sh'"
PROMPT='Enter (empty line): start Claude'
# pause N [MARK] – N warnings, then warn_pause (after MARK exists, if given: the typeahead is queued);
# afterwards reads the rest of stdin (what it left)
pause() {
  local n=$1 mark=${2:-} rc k
  ( source "$TMP/pause.sh"; for ((k = 0; k < n; k++)); do warn "! w$k" >/dev/null; done
    if [[ -n $mark ]]; then for ((k = 0; k < 200; k++)); do [[ -e $mark ]] && break; sleep 0.05; done; fi
    warn_pause; rc=$?; IFS= read -r rest || rest="<eof>"; echo; echo "rc=$rc rest=$rest" )
}
# feed OUT MARK TYPEAHEAD ANSWER – writes TYPEAHEAD at once (then creates MARK), and ANSWER only once
# OUT shows the prompt, i.e. after the drain: the answer is what a user types at the prompt
feed() {
  local k
  printf '%s' "$3"; : >"$2"
  for ((k = 0; k < 200; k++)); do grep -qF -- "$PROMPT" "$1" 2>/dev/null && break; sleep 0.05; done
  printf '%s' "$4"
}
# ask N TYPEAHEAD ANSWER OUT – one pause run fed as above; exit status in rc
ask() {
  rm -f -- "$TMP/mark"; : >"$4"
  feed "$4" "$TMP/mark" "$2" "$3" | pause "$1" "$TMP/mark" >"$4" 2>&1; rc=$?
}
printf 'left\n' | pause 0 >"$TMP/c0" 2>&1; rc=$?
check "c: zero warnings -> no output, reads nothing (stdin untouched), success" "$TMP/c0" \
  eval "(( $rc == 0 )) && [[ \$(cat '$TMP/c0') == \$'\\nrc=0 rest=left' ]]"
ask 2 '' $'\nleft\n' "$TMP/c1"
check "c: 2 warnings, input Enter -> summary, prompt, success, reads one line only" "$TMP/c1" \
  eval "(( $rc == 0 )) && has '$TMP/c1' '2 warning(s) above' && has '$TMP/c1' '$PROMPT' \
        && has '$TMP/c1' 'anything else or Ctrl-C: abort' && has '$TMP/c1' 'rc=0 rest=left'"
ask 1 '' $'some text\n' "$TMP/c2"
check "c: 1 warning, a typed line then Enter -> aborts, reply shown quoted (%q), nothing after it runs" "$TMP/c2" \
  eval "(( $rc != 0 )) && has '$TMP/c2' '✗ ABORT: some\\ text is not Enter (an empty line) – Claude not started' \
        && hasnt '$TMP/c2' 'rc='"
ask 1 '' $' \n' "$TMP/c2b"
check "c: 1 warning, only a blank (not empty) -> aborts" "$TMP/c2b" \
  eval "(( $rc != 0 )) && has '$TMP/c2b' 'is not Enter' && hasnt '$TMP/c2b' 'rc='"
ask 1 '' $'\e[2Jx\n' "$TMP/c2c"
check "c: 1 warning, a reply with ESC -> aborts, printed escaped (no raw ESC)" "$TMP/c2c" \
  eval "(( $rc != 0 )) && has '$TMP/c2c' \"\\\$'\\\\E[2Jx' is not Enter\" && ! grep -q \$'\\e' '$TMP/c2c'"
ask 1 $'\n\nearly text\n' $'\nleft\n' "$TMP/c7"
check "c: typeahead (Enter, Enter, a line) queued before the prompt is drained; the Enter after it continues" "$TMP/c7" \
  eval "(( $rc == 0 )) && has '$TMP/c7' 'rc=0 rest=left' && hasnt '$TMP/c7' 'is not Enter'"
ask 1 $'\n' '' "$TMP/c8"
check "c: an Enter typed ahead, then end of input -> aborts (the drained Enter does not confirm)" "$TMP/c8" \
  eval "(( $rc != 0 )) && has '$TMP/c8' 'no confirmation' && hasnt '$TMP/c8' 'rc='"
ask 1 $'\n' $'no\n' "$TMP/c9"
check "c: an Enter typed ahead, then a non-empty answer -> aborts" "$TMP/c9" \
  eval "(( $rc != 0 )) && has '$TMP/c9' 'no is not Enter' && hasnt '$TMP/c9' 'rc='"
# spaced typeahead: Enters 0.2 s apart (a key-repeat / repeated-press rate, longer than the old
# 0.1 s window) before the prompt, then end of input – all drained, none taken as the answer
{ for k in 1 2 3 4 5; do printf '\n'; sleep 0.2; done; } | pause 1 >"$TMP/c10" 2>&1; rc=$?
check "c: Enters 0.2 s apart typed ahead, then end of input -> all drained, aborts (no confirmation)" "$TMP/c10" \
  eval "(( $rc != 0 )) && has '$TMP/c10' 'no confirmation' && hasnt '$TMP/c10' 'rc='"
# input that never stops (more than the drain's 1000 lines) -> abort before the prompt, no real read
yes '' | pause 1 >"$TMP/c11" 2>&1; rc=$?
check "c: input that keeps arriving (drain cap hit) -> aborts before the prompt, nothing after it runs" "$TMP/c11" \
  eval "(( $rc != 0 )) && has '$TMP/c11' '✗ ABORT: input keeps arriving – Claude not started' \
        && hasnt '$TMP/c11' '$PROMPT' && hasnt '$TMP/c11' 'rc='"
check "c: the drain's quiet window is 0.5 s" - grep -qF 'IFS= read -r -t 0.5 _ || return 0' "$START"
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
# order inside warn_pause: the drain right before the prompt, the prompt before the read
awk '/^warn_pause\(\) \{/ { on = 1 } on { print } on && /^}$/ { exit }' "$START" >"$TMP/c.def"
check "c: warn_pause drains the typeahead right before printing the prompt, then reads" "$TMP/c.def" \
  eval "grep -A1 -x '  drain_typeahead' '$TMP/c.def' | grep -qF \"printf '%s' \\\"\$PROMPT\" \
        && (( \$(grep -n -x '  drain_typeahead' '$TMP/c.def' | cut -d: -f1) < \$(grep -n 'IFS= read -r reply' '$TMP/c.def' | cut -d: -f1) ))"
check "c: warn_pause's confirmation read has no timeout (-t)" "$TMP/c.def" eval "! grep -qE 'read [^|]*-t' '$TMP/c.def'"

# ---- (d) the start lock (fd 8) is held through the pause and the re-checks
# code lines only (comments dropped), with their line numbers
grep -nvE '^[[:space:]]*#' "$START" >"$TMP/d.code"
grep -E '^[0-9]+:.*flock -u 8' "$TMP/d.code" >"$TMP/d.unlock" || true
l_unlock=$(cut -d: -f1 "$TMP/d.unlock" | head -1)
l_first=$(line '^if flock -xn 9; then first=1; else first=0; fi$')
l_md=$(line '\| as_claude tee "\$session_dir/CLAUDE\.md" >/dev/null')
l_exec8=$(line '^exec 8>>"\$lockdir/claude-box\.start\.lock" ')
l_acq=$(line '^wait_start_lock "Waiting: another claude-box start is in progress')
# the best-effort EXIT trap only (W8-3; Franks W8-4 new.3): the older forms no longer match
l_trap=$(line "^trap 'restore_terminal \\|\\| true; cleanup \\|\\| true; session_end_line \\|\\| true' EXIT$")
echo "     | lines: exec8=$l_exec8 acquire=$l_acq first=$l_first trap=$l_trap pause=$l_pause session-file=$l_md unlock=${l_unlock:-?} podman-run=$l_run"
check "d: exactly one 'flock -u 8' in the code" "$TMP/d.unlock" eval "(( \$(wc -l <'$TMP/d.unlock') == 1 ))"
check "d: the release is after warn_pause and after every re-check (usb, serial, project, team, preamble)" - \
  eval "(( ${l_unlock:-0} > $l_pause && ${l_unlock:-0} > ${l_usb:-0} && ${l_unlock:-0} > $l_ser \
        && ${l_unlock:-0} > ${l_proj:-0} && ${l_unlock:-0} > ${l_team:-0} && ${l_unlock:-0} > $l_cp ))"
check "d: the release is after the session file is written and right before the final podman run" - \
  eval "(( $l_md > 0 && ${l_unlock:-0} > $l_md && ${l_unlock:-0} + 1 == $l_run ))"
awk -F: -v a="$l_first" -v b="$l_pause" '$1 > a && $1 < b && /flock -u 8/' "$TMP/d.code" >"$TMP/d.early"
check "d: no 'flock -u 8' between the first-session decision and warn_pause" "$TMP/d.early" \
  eval "(( $l_first > 0 )) && [[ ! -s '$TMP/d.early' ]]"
check "d: the start lock is taken (wait_start_lock) after opening fd 8 and before the first-session decision" - \
  eval "(( $l_exec8 > 0 && $l_acq > $l_exec8 && $l_first > $l_acq ))"
check "d: the cleanup EXIT trap is set only after the start lock is taken (Ctrl-C while waiting runs no cleanup)" - \
  eval "(( $l_trap > $l_acq ))"
extract wait_start_lock >"$TMP/d.def"
check "d: wait_start_lock tries 'flock -xn 8' first, then prints its message, then blocks with 'flock -x 8'" "$TMP/d.def" \
  eval "(( \$(grep -n 'flock -xn 8 && return 0' '$TMP/d.def' | cut -d: -f1) < \$(grep -n -x '  echo \"\$1\"' '$TMP/d.def' | cut -d: -f1) \
        && \$(grep -n -x '  echo \"\$1\"' '$TMP/d.def' | cut -d: -f1) < \$(grep -n -x '  flock -x 8' '$TMP/d.def' | cut -d: -f1) ))"
grep -E '^[0-9]+:.*flock -x 8' "$TMP/d.code" | grep -vE '^[0-9]+:  flock -x 8$' >"$TMP/d.bare" || true
check "d: no blocking 'flock -x 8' outside wait_start_lock" "$TMP/d.bare" eval "[[ ! -s '$TMP/d.bare' ]] && (( \$(grep -cE '^[0-9]+:  flock -x 8$' '$TMP/d.code') == 1 ))"
awk '/^cleanup\(\) \{/ { on = 1 } on { print } on && /^}$/ { exit }' "$START" >"$TMP/d.cleanup"
check "d: cleanup releases the project lock (fd 7, only with a project) before it takes the start lock" "$TMP/d.cleanup" \
  eval "l7=\$(grep -n -x '  if \[\[ -n \$project \]\]; then exec 7>&-; fi' '$TMP/d.cleanup' | cut -d: -f1); \
        l8=\$(grep -n 'cleanup_start_lock && flock -xn 9; then as_claude podman stop' '$TMP/d.cleanup' | cut -d: -f1); \
        [[ -n \$l7 && -n \$l8 ]] && (( l7 < l8 ))"
check "d: cleanup never blocks unbounded on fd 8 (no wait_start_lock, no 'flock -x 8')" "$TMP/d.cleanup" \
  eval "! grep -qE 'wait_start_lock|flock -x 8' '$TMP/d.cleanup'"
check "d: the proxy is stopped only if cleanup_start_lock succeeded and fd 9 is free" "$TMP/d.cleanup" \
  eval "(( \$(grep -c 'podman stop' '$TMP/d.cleanup') == 1 )) \
        && grep 'podman stop' '$TMP/d.cleanup' | grep -qF 'if cleanup_start_lock && flock -xn 9; then'"
extract cleanup_start_lock >"$TMP/d.cdef"
check "d: cleanup_start_lock tries 'flock -xn 8' first, then prints a line, then waits at most 5 s" "$TMP/d.cdef" \
  eval "a=\$(grep -n 'flock -xn 8 && return 0' '$TMP/d.cdef' | cut -d: -f1); b=\$(grep -n '^  echo \"Waiting' '$TMP/d.cdef' | cut -d: -f1); \
        c=\$(grep -n -x '  flock -x -w 5 8 || rc=\$?' '$TMP/d.cdef' | cut -d: -f1); \
        [[ -n \$a && -n \$b && -n \$c ]] && (( a < b && b < c ))"
# functional: the extracted cleanup_start_lock on a temp lock file (the production 5 s timeout)
CLOCK=$TMP/cstart.lock; : >"$CLOCK"
cwaiter() { bash -c 'source "$1"; exec 8>>"$2"; s=$SECONDS; if cleanup_start_lock; then echo "stop-check after $((SECONDS - s))s"; else echo "skipped after $((SECONDS - s))s"; fi' _ "$TMP/d.cdef" "$CLOCK"; }
cwaiter >"$TMP/d.c1" 2>&1
check "d (functional): cleanup lock free -> taken at once, no message" "$TMP/d.c1" \
  eval "has '$TMP/d.c1' 'stop-check after 0s' && hasnt '$TMP/d.c1' Waiting && hasnt '$TMP/d.c1' 'Proxy left'"
( exec 8>>"$CLOCK"; flock -x 8; exec sleep 30 ) >/dev/null 2>&1 & holder=$!
for _ in $(seq 50); do flock -n -x "$CLOCK" true || break; sleep 0.1; done
( sleep 1; kill "$holder" ) & killer=$!
cwaiter >"$TMP/d.c2" 2>&1
wait "$killer"; wait "$holder" 2>/dev/null
check "d (functional): cleanup lock held, released after 1 s -> message, then proceeds to the stop check" "$TMP/d.c2" \
  eval "has '$TMP/d.c2' 'Waiting (at most 5 s)' && grep -qE 'stop-check after [12]s' '$TMP/d.c2' && hasnt '$TMP/d.c2' 'Proxy left'"
( exec 8>>"$CLOCK"; flock -x 8; exec sleep 30 ) >/dev/null 2>&1 & holder=$!
for _ in $(seq 50); do flock -n -x "$CLOCK" true || break; sleep 0.1; done
timeout 15 bash -c "$(declare -f cwaiter); TMP='$TMP' CLOCK='$CLOCK'; cwaiter" >"$TMP/d.c3" 2>&1; rc=$?
kill "$holder"; wait "$holder" 2>/dev/null
check "d (functional): cleanup lock held throughout -> gives up after ~5 s, proxy left running (one line)" "$TMP/d.c3" \
  eval "(( $rc == 0 )) && has '$TMP/d.c3' 'Waiting (at most 5 s)' && grep -qE 'skipped after [56]s' '$TMP/d.c3' \
        && (( \$(grep -c 'Proxy left running – another start is in progress and will reuse it.' '$TMP/d.c3') == 1 ))"
# functional: the extracted wait_start_lock on a temp lock file, with a second process holding it
LOCK=$TMP/start.lock; : >"$LOCK"
# waiter MSG – opens fd 8 on $LOCK as start does, takes the lock, prints 'got'
waiter() { bash -c 'source "$1"; exec 8>>"$2"; wait_start_lock "$3" || exit 7; echo got; if [[ ${4:-} ]]; then wait_start_lock "again" && echo "got again"; fi' _ "$TMP/d.def" "$LOCK" "$@"; }
waiter "Waiting: busy" >"$TMP/d.f1" 2>&1; rc=$?
check "d (functional): a free lock is taken at once, no waiting message" "$TMP/d.f1" \
  eval "(( $rc == 0 )) && has '$TMP/d.f1' got && hasnt '$TMP/d.f1' 'Waiting'"
waiter "Waiting: busy" twice >"$TMP/d.f2" 2>&1; rc=$?
check "d (functional): taking it again while this process holds it returns at once (cleanup during the hold)" "$TMP/d.f2" \
  eval "(( $rc == 0 )) && has '$TMP/d.f2' 'got again' && hasnt '$TMP/d.f2' 'Waiting' && ! grep -qx again '$TMP/d.f2'"
# gone PID [TENTHS] – waits until PID has ended, at most TENTHS/10 s (default 5 s); bash only (BO-14
# item 3: replaces 'timeout 5 tail --pid', a GNU tail option)
gone() { local i; for (( i = 0; i < ${2:-50}; i++ )); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
# a holder (as at the warning prompt) – exec sleep: no forked child keeps the lock after the kill
( exec 8>>"$LOCK"; flock -x 8; exec sleep 30 ) >/dev/null 2>&1 & holder=$!
for _ in $(seq 50); do flock -n -x "$LOCK" true || break; sleep 0.1; done
waiter "Waiting: busy" >"$TMP/d.f3" 2>&1 & w=$!
sleep 1
cp "$TMP/d.f3" "$TMP/d.f3.during"
kill "$holder"; wait "$holder" 2>/dev/null
gone "$w"; wait "$w"; rc=$?
check "d (functional): a held lock -> waiting message at once, no 'got' while held" "$TMP/d.f3.during" \
  eval "has '$TMP/d.f3.during' 'Waiting: busy' && hasnt '$TMP/d.f3.during' got"
check "d (functional): ... and the waiter gets the lock once the holder lets go" "$TMP/d.f3" \
  eval "(( $rc == 0 )) && has '$TMP/d.f3' got"
# Ctrl-C while waiting: SIGINT to the waiter's process group (SIGINT not ignored, as in a terminal –
# a background job without job control would ignore it) ends it, its EXIT trap runs, no lock taken.
# BO-14 item 3: started as a job of its own ('set -m' for the launch: own process group, SIGINT at its
# default) instead of 'setsid env --default-signal=INT' (GNU env option; the host's env is uutils);
# the group is signalled only if the waiter leads it; the facts are printed on a failure.
( exec 8>>"$LOCK"; flock -x 8; exec sleep 30 ) >/dev/null 2>&1 & holder=$!
for _ in $(seq 50); do flock -n -x "$LOCK" true || break; sleep 0.1; done
set -m
bash -c 'source "$1"; trap "echo exit-trap" EXIT; exec 8>>"$2"; wait_start_lock "Waiting: busy" || exit 7; echo got' \
  _ "$TMP/d.def" "$LOCK" </dev/null >"$TMP/d.f4" 2>&1 & w=$!
set +m
for _ in $(seq 50); do has "$TMP/d.f4" 'Waiting: busy' && break; sleep 0.1; done
sleep 0.3
pgw=$(awk '{ sub(/^.*\) /, ""); print $3 }' "/proc/$w/stat" 2>/dev/null)
igw=$(awk '/^SigIgn:/ { print $2 }' "/proc/$w/status" 2>/dev/null)
if [[ $pgw == "$w" ]]; then kill -INT -- "-$w"; krc=$?; ksent="kill -INT -- -$w"
else kill -INT "$w"; krc=$?; ksent="kill -INT $w (process only: not a group leader)"; fi
gone "$w"; wait "$w"; rc=$?
kill "$holder"; wait "$holder" 2>/dev/null
{ cat "$TMP/d.f4"; echo "--- waiter pid $w pgid ${pgw:-gone} SigIgn ${igw:-?} (SIGINT = bit 0x2); $ksent rc=$krc; wait rc=$rc"; } >"$TMP/d.f4.diag"
check "d (functional): Ctrl-C harness (BO-14 item 3): the waiter leads its own process group, SIGINT not ignored, the group signal was sent" "$TMP/d.f4.diag" \
  eval "[[ \$pgw == \$w && -n \$igw ]] && (( (0x\$igw & 0x2) == 0 && krc == 0 ))"
check "d (functional): Ctrl-C (SIGINT to the group) while waiting -> exits non-zero, EXIT trap runs, no 'got'" "$TMP/d.f4.diag" \
  eval "(( $rc != 0 )) && has '$TMP/d.f4' 'Waiting: busy' && has '$TMP/d.f4' exit-trap && hasnt '$TMP/d.f4' got"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
