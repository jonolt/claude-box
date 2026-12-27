#!/usr/bin/env bash
# =============================================================================
#  tests/exit-mock.sh – checks how claude-box-start ends a session (W8, D-89/D-103): the final
#  podman run's exit code is kept and named in one last line ("Session ended: exit N", with a
#  hint for 139, 137, 143, 125 and 126/127, nothing extra for 0); the script exits with that code; cleanup (session
#  dir removal, proxy stop by the last session) still runs on a non-zero exit; restore_terminal
#  sends the mode-reset sequence (mouse, paste, alt screen, cursor) on a terminal and not into a
#  pipe; the session's podman run carries --init; an abort before the session prints no end line.
#  The EXIT trap is best-effort: a failing restore_terminal (stub, or writes into /dev/full) still
#  leaves cleanup and the exit code intact.
#  The end line is checked on stdout alone (stderr apart), after the reset by byte offset, and the
#  reset guard on stdout is told from stdin/stderr (a case with only stdout a file).
#  No root, no network, no podman; writes only to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/exit-mock.sh      (exit 0 = all PASS)
#
#  The pieces under test are cut out of claude-box-start (functions by name, the trap line, the
#  block from 'flock -u 8' to the final 'exit') – never copied here – and run under set -euo
#  pipefail with a stubbed as_claude (it logs its argv; 'podman run' returns the code under test)
#  and real flock on temp lock files. The terminal case runs under script(1) (a real pty).
#  NOT covered (host only): a real podman/catatonit – --init keeping 139 and podman stop giving 143
#  are measured on Ubuntu with stand-ins (sh, sleep; D-110), Ctrl-C and resize with a bash stand-in
#  (D-111), but not with Claude Code itself; how a real terminal emulator reacts to the sequence
#  (D-112: Konsole, normal screen only; host check: after a session, mouse moves print nothing).
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
TMP=$(realpath "$(mktemp -d)") && [[ -d $TMP && $TMP == /?* ]] || { echo "FAIL: cannot create a temp folder (mktemp -d)"; exit 1; }
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
# (sed '$a\': a file ending without a newline – the title pop – still ends its last shown line)
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed -e '$a\' -e 's/^/     | /' "$2" | cat -v; }
# check NAME OUTFILE CMD... – PASS if CMD succeeds (OUTFILE is shown on FAIL, '-' for none)
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()    { grep -qF -- "$2" "$1"; }        # has FILE TEXT
hasnt()  { [[ -f $1 ]] && ! grep -qF -- "$2" "$1"; }
# extract NAME – one function definition of start, by name (as in tests/warn-mock.sh)
extract() {
  awk -v n="$1" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$START"
}
line() { grep -nE -- "$1" "$START" | head -1 | cut -d: -f1 | grep . || echo 0; }

# the title-stack pop (CSI 23;0t) restore_terminal prints without a newline (pre-existing, sent
# unconditionally) is stripped before comparing lines
POP=$'\033[23;0t'
lastline() { tail -n1 "$1" | sed "s/^${POP//[/\\[}//"; }
# ?1047l, not ?1049l (D-112: 1049l restores a stale cursor in Konsole on the normal screen)
RESET=$'\033[?1000l\033[?1002l\033[?1003l\033[?1006l\033[?1015l\033[?2004l\033[?1047l\033[?25h'
MSG139='Session ended: exit 139 (SIGSEGV – Claude Code crashed; scroll up and save the terminal output before closing the tab; restart with --recover to keep the home and its transcripts)'
MSG137='Session ended: exit 137 (SIGKILL – memory limit or killed)'
MSG143='Session ended: exit 143 (SIGTERM – the container was stopped)'
MSG125='Session ended: exit 125 (podman itself failed – see the message above)'
MSG127='Session ended: exit 127 (the container could not start claude – check the image)'

# ---- static: the pieces exist, in the order the EXIT trap needs
TRAP="trap 'restore_terminal || true; cleanup || true; session_end_line || true' EXIT"
l_trap=$(grep -nxF -- "$TRAP" "$START" | head -1 | cut -d: -f1 | grep . || echo 0)
l_rcinit=$(line '^session_rc=$')
l_endfn=$(line '^session_end_line\(\) \{$')
l_unlock=$(line '^flock -u 8$')
l_run=$(line '^as_claude podman run --rm -it ')
l_exit=$(line '^exit "\$session_rc"$')
echo "     | lines: session_rc=$l_rcinit session_end_line=$l_endfn trap=$l_trap unlock=$l_unlock run=$l_run exit=$l_exit"
check "static: EXIT trap is best-effort, in order: '$TRAP'" - eval "(( $l_trap > 0 ))"
check "static: session_rc= and session_end_line are defined before the trap (an abort there finds them)" - \
  eval "(( $l_rcinit > 0 && $l_endfn > 0 && $l_rcinit < $l_trap && $l_endfn < $l_trap ))"
check "static: one session podman run, after 'flock -u 8', followed by exit \"\$session_rc\" at the end" - \
  eval "(( \$(grep -c '^as_claude podman run --rm -it ' '$START') == 1 && $l_run == $l_unlock + 1 && $l_exit > $l_run \
        && $l_exit == \$(wc -l <'$START') ))"

# ---- the harness: extracted code + stubs
{
  echo 'set -euo pipefail'
  echo 'U=claude PROXY=claude-box-proxy claude_run=/run/user/1001'
  echo 'session_dir=$claude_run/claude-box-session.ABCDEFGH project=p konsole_title='
  echo 'NET=claude-box-net PROXY_IP=10.0.0.2 box_wipe=0 MEMORY=4g PIDS=512 image_id=sha256:feed'
  echo 'term_env=() work_mount=() inbox_mount=() usb_dev=() serial_dev=() team_mount=()'
  echo 'as_claude() { printf "%s\n" "$*" >>"$ASLOG"; if [[ $1 == podman && $2 == run ]]; then return "$RC"; fi; return 0; }'
  echo 'exec 7>>"$LK/p.lock" 8>>"$LK/start.lock" 9>>"$LK/sitzung.lock"; flock -x 8; flock -s 9'
  for f in session_dir_ok cleanup cleanup_start_lock restore_terminal session_end_line; do extract "$f"; done
  grep -x 'session_rc=' "$START"
  echo '[[ ${RT_FAIL:-0} == 1 ]] && restore_terminal() { echo "restore_terminal: stub fails"; return 1; }'
  # the trap line by pattern, not exact: a non-best-effort trap still runs here, so the functional
  # best-effort cases below catch it on their own (the static check above wants the exact line)
  grep -E -- "^trap '[^']*session_end_line[^']*' EXIT$" "$START"
  echo '[[ ${ABORT:-0} == 1 ]] && { echo "✗ ABORT: test"; exit 1; }'
  awk '/^flock -u 8$/ { on = 1 } on { print }' "$START"
} >"$TMP/h.sh"
mkdir "$TMP/lk"
# run RC [ABORT] – run the harness with stdout into a file (a pipe-like non-tty) and stderr into a
# separate file (the end line must be on stdout, Franks W8-2 finding 8); sets $rc
run() {
  : >"$TMP/as.$1"
  ASLOG=$TMP/as.$1 LK=$TMP/lk RC=$1 ABORT=${2:-0} bash "$TMP/h.sh" >"$TMP/out.$1" 2>"$TMP/err.$1" </dev/null
  rc=$?
}
for c in 0 1 125 127 137 139 143; do
  run "$c"
  check "exit $c: start exits with the session's code" "$TMP/out.$c" eval "(( rc == $c ))"
  case $c in
    0)   want='Session ended: exit 0' ;;
    1)   want='Session ended: exit 1' ;;
    125) want=$MSG125 ;;
    127) want=$MSG127 ;;
    137) want=$MSG137 ;;
    143) want=$MSG143 ;;
    139) want=$MSG139 ;;
  esac
  check "exit $c: last line of stdout is exactly '$want'" "$TMP/out.$c" eval '[[ $(lastline "$TMP/out.$c") == "$want" ]]'
  check "exit $c: exactly one 'Session ended' line, on stdout (none on stderr)" "$TMP/out.$c" eval \
    "(( \$(grep -c 'Session ended' '$TMP/out.$c') == 1 )) && ! grep -q 'Session ended' '$TMP/err.$c'"
  check "exit $c: cleanup ran (session dir removed, last session stops the proxy)" "$TMP/as.$c" eval \
    "has '$TMP/as.$c' 'rm -rf -- /run/user/1001/claude-box-session.ABCDEFGH' && has '$TMP/as.$c' 'podman stop -t 2 claude-box-proxy'"
  check "exit $c: stdout not a terminal -> no mode-reset sequence" "$TMP/out.$c" eval \
    "! grep -qF -- \"\$RESET\" '$TMP/out.$c' && ! grep -qF -- \"\$RESET\" '$TMP/err.$c'"
done
check "exit 0: nothing after 'exit 0' on the line" "$TMP/out.0" eval '[[ $(lastline "$TMP/out.0") == "Session ended: exit 0" ]]'
# the session's podman run argv (as_claude logs "$*")
grep '^podman run --rm -it ' "$TMP/as.139" >"$TMP/argv" || true
check "--init: the session podman run carries --init (D-103)" "$TMP/argv" eval \
  "(( \$(wc -l <'$TMP/argv') == 1 )) && grep -qE '^podman run --rm -it( [^ ]+)* --init( |$)' '$TMP/argv'"
check "--init: argv still ends in the image and /usr/local/bin/claude" "$TMP/argv" eval \
  "grep -qE ' sha256:feed /usr/local/bin/claude$' '$TMP/argv'"
# best-effort trap (Franks W8-2 finding 3): a failing restore_terminal must not skip cleanup or the
# end line. (a) stub: restore_terminal returns 1; (b) the real restore_terminal writing into /dev/full
# (every write fails with ENOSPC, standing in for a closed tab's EIO): cleanup still runs, exit code kept
: >"$TMP/as.rt"
ASLOG=$TMP/as.rt LK=$TMP/lk RC=139 ABORT=0 RT_FAIL=1 bash "$TMP/h.sh" >"$TMP/out.rt" 2>&1 </dev/null
rc=$?
check "best-effort: restore_terminal returns 1 -> cleanup still ran (rm -rf session dir, podman stop proxy)" "$TMP/as.rt" eval \
  "has '$TMP/as.rt' 'rm -rf -- /run/user/1001/claude-box-session.ABCDEFGH' && has '$TMP/as.rt' 'podman stop -t 2 claude-box-proxy'"
check "best-effort: restore_terminal returns 1 -> end line still printed, exit 139 kept" "$TMP/out.rt" eval \
  "(( rc == 139 )) && has '$TMP/out.rt' 'restore_terminal: stub fails' && [[ \$(lastline '$TMP/out.rt') == \"\$MSG139\" ]]"
: >"$TMP/as.full"
ASLOG=$TMP/as.full LK=$TMP/lk RC=139 ABORT=0 bash "$TMP/h.sh" >/dev/full 2>&1 </dev/null
rc=$?
check "best-effort: every tty write fails (stdout /dev/full) -> cleanup still ran, exit 139 kept" "$TMP/as.full" eval \
  "(( rc == 139 )) && has '$TMP/as.full' 'rm -rf -- /run/user/1001/claude-box-session.ABCDEFGH' && has '$TMP/as.full' 'podman stop -t 2 claude-box-proxy'"

# abort before the session: no end line, exit 1, cleanup still runs
run 5 1
check "abort before the session: exit 1, no 'Session ended' line, cleanup ran" "$TMP/out.5" eval \
  "(( rc == 1 )) && hasnt '$TMP/out.5' 'Session ended' && hasnt '$TMP/err.5' 'Session ended' && has '$TMP/as.5' 'claude-box-session.ABCDEFGH' && ! grep -q '^podman run' '$TMP/as.5'"

# ---- on a terminal (script(1) gives the harness a pty): the reset sequence is sent
if command -v script >/dev/null; then
  : >"$TMP/as.t"
  SHELL=$(type -P bash) ASLOG=$TMP/as.t LK=$TMP/lk RC=139 ABORT=0 script -qec "bash '$TMP/h.sh'" /dev/null >"$TMP/out.t" 2>&1 </dev/null
  check "tty: mode-reset sequence emitted (?1000l ?1002l ?1003l ?1006l ?1015l ?2004l ?1047l ?25h)" "$TMP/out.t" \
    grep -qF -- "$RESET" "$TMP/out.t"
  # order by byte offset (Franks W8-2 finding 7): the 139 line starts after the end of the sequence
  o_reset=$(grep -aboF -- "$RESET" "$TMP/out.t" | head -1 | cut -d: -f1)
  o_msg=$(grep -aboF -- "$MSG139" "$TMP/out.t" | head -1 | cut -d: -f1)
  echo "     | tty byte offsets: reset=${o_reset:-none} end-line=${o_msg:-none}"
  check "tty: the end line (139 hint) follows the reset (byte offset)" "$TMP/out.t" eval \
    "[[ -n '$o_reset' && -n '$o_msg' ]] && (( ${o_msg:-0} >= ${o_reset:-0} + \${#RESET} ))"
  # stdin and stderr a terminal, stdout a file (Franks W8-2 finding 6): the guard is on stdout
  # (-t 1), so no sequence goes into the file; a guard on -t 0 or -t 2 would send it
  : >"$TMP/as.ft"
  SHELL=$(type -P bash) ASLOG=$TMP/as.ft LK=$TMP/lk RC=139 ABORT=0 script -qec "bash '$TMP/h.sh' >'$TMP/out.ft'" /dev/null >"$TMP/pty.ft" 2>&1 </dev/null
  check "tty on stdin+stderr, stdout a file: no mode-reset sequence in the file" "$TMP/out.ft" eval \
    "[[ -s '$TMP/out.ft' ]] && ! grep -qF -- \"\$RESET\" '$TMP/out.ft'"
  check "tty on stdin+stderr, stdout a file: no mode-reset sequence on the terminal either" "$TMP/pty.ft" eval \
    "! grep -qF -- \"\$RESET\" '$TMP/pty.ft'"
  check "tty on stdin+stderr, stdout a file: the file ends with the 139 line" "$TMP/out.ft" eval \
    '[[ $(lastline "$TMP/out.ft") == "$MSG139" ]]'
  # negative control of the probe itself: the same harness into a file has no sequence (above) –
  # so the PASS here comes from the tty, not from a sequence printed unconditionally
else
  fail "tty: script(1) missing – terminal case not run" -
fi

echo "---- $npass PASS, $nfail FAIL"
(( nfail == 0 ))
