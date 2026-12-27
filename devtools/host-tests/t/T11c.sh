#!/usr/bin/env bash
# T11c Closing the terminal during a base build. Two parts (HOST-TESTS.md, T11c):
#   bash <reviewed copy>/devtools/host-tests/t/T11c.sh start           makes the results folder, records the existing run logs
#   (in a SECOND terminal: sudo claude-box-setup --base-only, close that window while it builds)
#   bash <reviewed copy>/devtools/host-tests/t/T11c.sh check <folder>  checks the log of THAT run and the images
# check may run again on the same folder only after an attempt that gave no result (no complete result FAIL line,
# whatever follows it, and no RESULT line that is a result: interrupted, INVALID, a harness FAIL, see check_harness):
# each attempt writes into its own NEW subfolder <folder>/check-<n> (mkdir, never overwritten); start's files are only read. After a PASS or a result FAIL check refuses.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
LOGD=/var/log/claude-box
# pq ARGS… – podman as claude (claude cannot enter your home: cd / first), stdin /dev/null
pq() { ( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman "$@" ) </dev/null; }
# podman_state DIR – what a cut-off build can leave besides :new names (HT-F5 B7): every container incl. buildah's
# working containers (podman ps -a --external, the form setup uses, fb36913 line 2018) and the dangling images,
# as claude, one "<ID> <name>" / "<ID>" line each, sorted, into DIR/ctrs.txt and DIR/dangling.txt
podman_state() {
  pq ps -a --external --no-trunc --format '{{.ID}} {{.Names}}' > "${1:?}/ctrs.txt.u" &&
    LC_ALL=C sort -u -- "${1:?}/ctrs.txt.u" > "${1:?}/ctrs.txt" &&
    pq images --filter dangling=true --no-trunc --format '{{.ID}}' > "${1:?}/dangling.txt.u" &&
    LC_ALL=C sort -u -- "${1:?}/dangling.txt.u" > "${1:?}/dangling.txt"
  local r=$?
  rm -f -- "${1:?}/ctrs.txt.u" "${1:?}/dangling.txt.u"
  return "$r"
}

# setup_procs – claude-box-setup processes still running: argv[0] basename bash, sh, sudo or claude-box-setup and
# an argv element with basename claude-box-setup (lib.sh ht_procs setup: /proc/<pid>/cmdline split on NUL, not
# ps text, so another process's argv with a newline in it cannot match; HT-F3 B)
setup_procs() { ht_procs setup; }
# procs_seen – needs: other users' processes are visible (root's sudo claude-box-setup), else hidepid hides them
procs_seen() {
  ht_procs_visible && return 0
  echo "cannot see other users' processes (/proc hidepid?) – cannot tell whether claude-box-setup is running"
  need_add "see-other-users-processes(/proc-hidepid?:cannot-tell-whether-claude-box-setup-is-running)"
}

# FAIL reasons of check, for a re-check (HT-F2 B). Harness (no result yet; check may run again):
#   list-logs read-log podman-query podman-no-images tree-changed tree-switched git-status-end, and needs.
# Result (the outcome of the cut-off run; check refuses a new attempt, run start again for a new run):
#   setup-still-running-after-300s no-new-run-log more-than-one-new-run-log first-line-not-this-run
#   abort-<rc>-hangup-not-seen run-not-cut-off-ended-done last-line-not-an-end-line new-images-left
#   no-build-start-before-interrupt new-containers-left new-dangling-images-left (HT-F5 B7),
#   and ANY other reason not in the harness list (unknown = result).
check_harness=' list-logs read-log podman-query podman-no-images tree-changed tree-switched git-status-end '
# earlier_result FOLDER – prints "check-<n> FAILed (<reasons>…)" / "check-<n> PASSed" for the first earlier attempt
# with a result, or "check-<n> unreadable" for the first result.txt that cannot be read (check refuses). First,
# for every check-<k> and whatever follows (INVALID, a torn or no RESULT line; D-234): a complete line
# "FAIL <reason>" with a result reason is the result of that attempt (read skips an unfinished last line; fail()
# is the only writer of such lines, lib.sh). Only then the RESULT line: result.txt ends with a full
# RESULT line that is a result (PASS, or FAIL with a result reason). Else nothing: no result FAIL line and no such
# RESULT line (cut off, INVALID, a malformed last line, or a FAIL with only harness/needs reasons).
earlier_result() {
  local k=1 rf last r x res rs l
  while [ "$k" -le 99 ]; do
    rf=${1:?}/check-$k/result.txt
    if [ -f "$rf" ] && [ ! -L "$rf" ]; then
      # an attempt that cannot be read may hold a result: refuse (HT-F4 B, Franks NEW-F3.3)
      [ -r "$rf" ] && true 2>/dev/null < "$rf" || { echo "check-$k unreadable"; return 0; }
      # the "FAIL <reason>" lines of fail(), unconditionally first (HT-F4 A, Franks NEW-F3.1, D-F1.new4)
      res=
      { while IFS= read -r l; do
          [[ $l =~ ^FAIL\ ([^[:space:]]+)$ ]] || continue
          x=${BASH_REMATCH[1]}
          case $check_harness in *" $x "*) ;; *) res="$res $x" ;; esac
        done; } < "$rf" 2>/dev/null
      # ends with a newline (no wc: $(…) strips one newline, so an empty last byte = a newline; HT-F3 A)
      last=
      if [ -s "$rf" ] && [ -z "$(tail -c 1 -- "$rf")" ]; then last=$(tail -n 1 -- "$rf"); fi
      if [ -n "$res" ]; then
        if [[ $last =~ ^RESULT:\ FAIL\ \((.*)\)$ ]] && [[ ${BASH_REMATCH[1]} != needs:* ]]; then
          echo "check-$k FAILed (${BASH_REMATCH[1]})"
        elif ! grep -q '^RESULT:' -- "$rf" 2>/dev/null; then
          echo "check-$k FAILed (${res# }; no RESULT line: cut off after it)"
        else
          echo "check-$k FAILed (${res# }; no complete RESULT line at the end: INVALID or cut off after it)"
        fi
        return 0
      fi
      if [ "$last" = "RESULT: PASS" ]; then echo "check-$k PASSed"; return 0; fi
      if [[ $last =~ ^RESULT:\ FAIL\ \((.*)\)$ ]]; then
        r=${BASH_REMATCH[1]}; res=
        case $r in needs:*) r= ;; esac
        read -r -a rs <<< "$r"
        for x in "${rs[@]}"; do case $check_harness in *" $x "*) ;; *) res=1 ;; esac; done
        [ -z "$res" ] || { echo "check-$k FAILed ($r)"; return 0; }
      fi
    fi
    k=$((k + 1))
  done
}

case ${1:-} in
start)
  HT_NO_BACK=start  # a passed start's last line: do NOT switch the reviewed copy until 'check' has run;
                    # a failed start (needs or RESULT: FAIL): 'run start again' and the normal switch-back line
  need_cmd sudo sort
  procs_seen
  u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
  if [ -z "$need" ]; then pq --version >/dev/null 2>&1 || need_add podman-as-claude; fi
  ht_tree
  HT_RESULT_FILE=start.txt ht_begin T11c
  p=$(setup_procs); [ -z "$p" ] || { echo "$p"; fail setup-already-running; }
  # the run logs that exist now (names only); 'check' looks for the one new name
  ht_sudo /bin/sh -c 'cd "$1" && for f in setup-*.log; do [ ! -f "$f" ] || echo "$f"; done' sh "$LOGD" > "${o:?}/logs-before.txt" || fail list-logs
  echo "run logs before: $(wc -l < "${o:?}/logs-before.txt")"
  # the containers and dangling images that exist now (as claude); check lists the new ones (HT-F5 B7)
  mkdir -- "${o:?}/podman-before" && podman_state "${o:?}/podman-before" || fail podman-query
  echo "podman before: $(grep -c "" "${o:?}/podman-before/ctrs.txt" 2>/dev/null) containers (ps -a --external), $(grep -c "" "${o:?}/podman-before/dangling.txt" 2>/dev/null) dangling images"
  echo "next: in a SECOND terminal run 'sudo claude-box-setup --base-only'; once the 'image … built' lines start, close that window;"
  echo "then here: bash $HT_SELF check $o"
  ht_end
  ;;
check)
  O=${2:-}
  need_cmd sudo sort comm
  procs_seen
  u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
  case $O in
    "${HOME:?}"/host-results/T11c-*.??????) { [ -d "$O" ] && [ ! -L "$O" ] && [ -f "$O/logs-before.txt" ] &&
                                             [ -f "$O/podman-before/ctrs.txt" ] && [ -f "$O/podman-before/dangling.txt" ]; } ||
                                           need_add "results-folder-of-T11c-start($O;with-podman-before/:-a-start-of-this-T11c.sh)" ;;
    *) need_add "results-folder-of-T11c-start(give-the-folder-printed-by-start)" ;;
  esac
  [ -f "$O/start.txt" ] && tail -n 1 -- "$O/start.txt" | grep -q '^RESULT: PASS$' || need_add "start-passed(start.txt-of-$O-must-end-with-RESULT:-PASS)"
  if [ -z "$need" ]; then pq --version >/dev/null 2>&1 || need_add podman-as-claude; fi
  ht_tree
  # start and check must run the same commit and the same T11c.sh (start.txt lines 2 and 4)
  if [ -z "$need" ]; then
    h0=$(sed -n 's/^HEAD: \([0-9a-f]\{40,64\}\) .*/\1/p' "$O/start.txt" 2>/dev/null | head -1)
    s0=$(sed -n 's/^script sha256: \([0-9a-f]\{64\}\) .*/\1/p' "$O/start.txt" 2>/dev/null | head -1)
    [ -n "$h0" ] && [ "$h0" = "$HT_HEAD" ] || need_add "same-HEAD-as-start(start:${h0:-none},now:$HT_HEAD;switch-back-to-the-start-commit-or-run-start-again)"
    [ -n "$s0" ] && [ "$s0" = "$HT_SHA" ] || need_add "same-T11c.sh-as-start(start:${s0:-none},now:$HT_SHA)"
  fi
  # an earlier attempt with a result: that is the result of this run (a re-check must not replace it)
  er=
  if [ -z "$need" ]; then
    er=$(earlier_result "$O")
    case $er in
      '') ;;
      *' unreadable')
        echo "$er: $O/${er%% *}/result.txt cannot be read – it may hold the result of this run; make it readable, then check again"
        need_add "readable-earlier-attempt(${er%% *}/result.txt)" ;;
      *)
        echo "$er: that is the result of this run; run start again for a new run"
        need_add "no-earlier-result(${er%% *}-has-the-result-of-this-run:-run-start-again)" ;;
    esac
  fi
  if [ -n "$er" ] && [[ $er != *' unreadable' ]]; then ht_needs     # the run is over: the normal switch-back line
  else HT_NO_BACK=1 ht_needs; fi    # a needs-FAIL here: check has not run yet, do not switch
  # this attempt's own new subfolder check-<n> (the first free n; mkdir fails on an existing name)
  C=; k=1
  while [ "$k" -le 99 ]; do
    if [ ! -e "$O/check-$k" ] && [ ! -L "$O/check-$k" ] && mkdir -- "${O:?}/check-$k" 2>/dev/null; then C=$O/check-$k; break; fi
    k=$((k + 1))
  done
  [ -n "$C" ] || { echo "RESULT: FAIL (check-folder: no new $O/check-<n> could be made, n 1..99)"; exit 1; }
  ht_begin T11c "$C"
  echo "start folder: $O (start.txt, logs-before.txt: read only); this attempt: $C"

  echo "=== waiting until no claude-box-setup process is left (at most 300 s)"
  i=0
  while p=$(setup_procs); [ -n "$p" ] && [ "$i" -lt 150 ]; do sleep 2; i=$((i + 1)); done
  if [ -n "$p" ]; then echo "$p"; fail setup-still-running-after-300s; else echo "no claude-box-setup process left (waited $((i * 2)) s)"; fi

  echo "=== the run log of THIS run (the one new name since 'start')"
  # a harness failure (list-logs, read-log) skips the log checks, so it is not followed by a result FAIL
  if ! now=$(ht_sudo /bin/sh -c 'cd "$1" && for f in setup-*.log; do [ ! -f "$f" ] || echo "$f"; done' sh "$LOGD"); then
    now=; nn=x; fail list-logs; echo "run logs: could not be listed (log checks skipped)"
  else
    new=$(printf '%s\n' "$now" | grep -vxF -f "${O:?}/logs-before.txt" | grep -E '^setup-[0-9]{8}-[0-9]{6}\.log$')
    nn=$(printf '%s' "$new" | grep -c .)
    echo "new run logs: $nn ${new//$'\n'/ }"
  fi
  if [ "$nn" = x ]; then
    :
  elif [ "$nn" = 1 ] && ! lg=$(ht_sudo cat -- "$LOGD/$new"); then
    lg=; fail read-log; echo "log: $LOGD/$new could not be read (log checks skipped)"
  elif [ "$nn" = 1 ]; then
    first=$(printf '%s\n' "$lg" | head -1); last=$(printf '%s\n' "$lg" | tail -1)
    echo "log: $LOGD/$new"
    echo "first line: $first"
    printf '%s\n' "$lg" | tail -n 4 | sed 's/^/  | /'
    # claude-box-setup fb36913: line 1 is printf '%s claude-box-setup start, sha256 %s (%s), options:%s\n' (line 1404),
    # the last line printf '%s claude-box-setup end, %s s, %s\n' with 'done' or 'ABORT <rc>' and an optional
    # ' – INCOMPLETE: <why>' (lines 1457-1459); a hangup runs on_signal: echo "✗ interrupted" >&2, exit 130
    # (lines 105-106; its stderr reaches the log through tee, line 1414).
    # ASSUMPTION: the host's date -Iseconds prints 2026-12-27T10:00:00+01:00 like GNU date (uutils not checked).
    # PASS (D-217): ABORT 130, or another ABORT rc with a '✗ interrupted' line in the log; 'done' or any other
    # end is FAIL. After a hangup the INCOMPLETE suffix is the likely case (tee's copy to the closed terminal fails).
    # AND (HT-F5 B7) the build had started: setup's proxy line '  ✓ image localhost/claude-box-proxy:new built (base …)'
    # (fb36913 line 2923, PROXY_IMAGE line 121; the base image's podman build follows it, line 2934) comes before
    # the first '✗ interrupted' line (or, without one, before the end line). Setup prints no line of its own
    # when the base build starts. ASSUMPTION: a close after that line falls into the base build (seconds later).
    dt='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:[0-9]{2}|Z)'
    endre="^$dt claude-box-setup end, [0-9]+ s, "
    [[ $first =~ ^$dt\ claude-box-setup\ start,\ sha256\ [0-9a-f]{64}\ \(.*\),\ options:.*--base-only ]] || fail first-line-not-this-run
    bl=$(printf '%s\n' "$lg" | grep -n -m 1 -F '  ✓ image localhost/claude-box-proxy:new built (base ' | cut -d: -f1)
    il=$(printf '%s\n' "$lg" | grep -n -m 1 -x '✗ interrupted' | cut -d: -f1)
    [ -n "$il" ] || il=$(printf '%s\n' "$lg" | grep -c '')   # the end line's number (no wc: HT-F3 A)
    if [ -n "$bl" ] && [ "$bl" -lt "$il" ]; then
      echo "build start: line $bl ('✓ image localhost/claude-box-proxy:new built', before line $il: the interrupt or the end)"
    else
      echo "build start: no '  ✓ image localhost/claude-box-proxy:new built' line before line $il (the interrupt or the end):"
      echo "  the run was cut off before the base build (steps 1-6, or the proxy build): close the window later next time"
      fail no-build-start-before-interrupt
    fi
    if [[ $last =~ ^$dt\ claude-box-setup\ end,\ [0-9]+\ s,\ ABORT\ ([0-9]+)( –\ INCOMPLETE:\ .*)?$ ]]; then
      rc=${BASH_REMATCH[2]}
      echo "end line: ABORT $rc${BASH_REMATCH[3]:+ (with INCOMPLETE – the likely case after a hangup)}"
      if [ "$rc" = 130 ]; then
        echo "ended by a signal: yes (ABORT 130, on_signal)"
      elif printf '%s\n' "$lg" | grep -qx '✗ interrupted'; then
        echo "ended by a signal: yes (ABORT $rc, and the log has a '✗ interrupted' line)"
      else
        echo "ended by a signal: not seen (ABORT $rc, no '✗ interrupted' line in the log)"
        echo "  If not: the end line is there, but the run was not shown to be ended by the hangup"
        echo "  (it may have aborted by itself, e.g. a network error, before the window was closed); send"
        fail "abort-$rc-hangup-not-seen"
      fi
    elif [[ $last =~ ^$dt\ claude-box-setup\ end,\ [0-9]+\ s,\ done ]]; then
      fail run-not-cut-off-ended-done
    else
      ln=$(printf '%s\n' "$lg" | grep -nE "$endre" | tail -1 | cut -d: -f1)
      if [ -n "$ln" ]; then
        echo "the last end line is line $ln; the lines after it:"
        printf '%s\n' "$lg" | tail -n +"$((ln + 1))" | head -20 | sed 's/^/  > /'
      else
        echo "no end line in the log"
      fi
      fail last-line-not-an-end-line
    fi
  elif [ "$nn" = 0 ]; then
    fail no-new-run-log
  else
    fail more-than-one-new-run-log
  fi

  echo "=== build images left over (:new, -new-)"
  imgs=$( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman images --format '{{.Repository}}:{{.Tag}}' ) ||
    { imgs=; fail podman-query; }
  if [ -n "$imgs" ]; then
    nw=$(printf '%s\n' "$imgs" | grep -e ':new$' -e '-new-')
    echo "new images: ${nw:-none}"
    [ -z "$nw" ] || fail new-images-left
  else
    echo "new images: unknown (podman listed no images, or could not be queried)"
    fail podman-no-images
  fi
  echo "=== containers (ps -a --external) and dangling images new since start (as claude)"
  if podman_state "${C:?}"; then
    nc=$(LC_ALL=C comm -13 -- "${O:?}/podman-before/ctrs.txt" "${C:?}/ctrs.txt")
    nd=$(LC_ALL=C comm -13 -- "${O:?}/podman-before/dangling.txt" "${C:?}/dangling.txt")
    echo "new containers: ${nc:-none}"; echo "new dangling images: ${nd:-none}"
    [ -z "$nc" ] || fail new-containers-left
    [ -z "$nd" ] || fail new-dangling-images-left
  else
    echo "containers / dangling images: could not be queried"; fail podman-query
  fi
  ht_end
  ;;
*)
  echo "usage: bash $0 start | bash $0 check <results folder printed by start>"
  echo "RESULT: FAIL (usage)"; exit 1 ;;
esac
