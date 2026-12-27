#!/usr/bin/env bash
# T11c Closing the terminal during a base build. Two parts (HOST-TESTS.md, T11c):
#   bash <reviewed copy>/devtools/host-tests/t/T11c.sh start           makes the results folder, records the existing run logs
#   (in a SECOND terminal: sudo claude-box-setup --base-only, close that window while it builds)
#   bash <reviewed copy>/devtools/host-tests/t/T11c.sh check <folder>  checks the log of THAT run and the images
# check may run again on the same folder (after an interrupt or a FAIL): each attempt writes into its own NEW
# subfolder <folder>/check-<n> (mkdir, never overwritten); start's files are only read.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
LOGD=/var/log/claude-box

# setup_procs – claude-box-setup processes still running (argv[0..2] named claude-box-setup)
setup_procs() {
  ps -eo pid=,args= | awk '{ for (i = 2; i <= 4 && i <= NF; i++) { n = $i; sub(/.*\//, "", n); if (n == "claude-box-setup") { print; next } } }'
}

case ${1:-} in
start)
  HT_NO_BACK=start  # a passed start's last line: do NOT switch the reviewed copy until 'check' has run;
                    # a failed start (needs or RESULT: FAIL): 'run start again' and the normal switch-back line
  need_cmd sudo ps awk
  ht_tree
  HT_RESULT_FILE=start.txt ht_begin T11c
  p=$(setup_procs); [ -z "$p" ] || { echo "$p"; fail setup-already-running; }
  # the run logs that exist now (names only); 'check' looks for the one new name
  sudo sh -c 'cd "$1" && for f in setup-*.log; do [ ! -f "$f" ] || echo "$f"; done' sh "$LOGD" > "${o:?}/logs-before.txt" || fail list-logs
  echo "run logs before: $(wc -l < "${o:?}/logs-before.txt")"
  echo "next: in a SECOND terminal run 'sudo claude-box-setup --base-only'; once the 'image … built' lines start, close that window;"
  echo "then here: bash $HT_SELF check $o"
  ht_end
  ;;
check)
  O=${2:-}
  need_cmd sudo ps awk
  u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
  case $O in
    "${HOME:?}"/host-results/T11c-*.??????) { [ -d "$O" ] && [ ! -L "$O" ] && [ -f "$O/logs-before.txt" ]; } || need_add "results-folder-of-T11c-start($O)" ;;
    *) need_add "results-folder-of-T11c-start(give-the-folder-printed-by-start)" ;;
  esac
  [ -f "$O/start.txt" ] && tail -n 1 -- "$O/start.txt" | grep -q '^RESULT: PASS$' || need_add "start-passed(start.txt-of-$O-must-end-with-RESULT:-PASS)"
  if [ -z "$need" ]; then
    ( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman --version ) >/dev/null 2>&1 ||
      need_add podman-as-claude
  fi
  ht_tree
  # start and check must run the same commit and the same T11c.sh (start.txt lines 2 and 4)
  if [ -z "$need" ]; then
    h0=$(sed -n 's/^HEAD: \([0-9a-f]\{40,64\}\) .*/\1/p' "$O/start.txt" 2>/dev/null | head -1)
    s0=$(sed -n 's/^script sha256: \([0-9a-f]\{64\}\) .*/\1/p' "$O/start.txt" 2>/dev/null | head -1)
    [ -n "$h0" ] && [ "$h0" = "$HT_HEAD" ] || need_add "same-HEAD-as-start(start:${h0:-none},now:$HT_HEAD;switch-back-to-the-start-commit-or-run-start-again)"
    [ -n "$s0" ] && [ "$s0" = "$HT_SHA" ] || need_add "same-T11c.sh-as-start(start:${s0:-none},now:$HT_SHA)"
  fi
  HT_NO_BACK=1 ht_needs     # a needs-FAIL here: check has not run yet, do not switch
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
  now=$(sudo sh -c 'cd "$1" && for f in setup-*.log; do [ ! -f "$f" ] || echo "$f"; done' sh "$LOGD") || { now=; fail list-logs; }
  new=$(printf '%s\n' "$now" | grep -vxF -f "${O:?}/logs-before.txt" | grep -E '^setup-[0-9]{8}-[0-9]{6}\.log$')
  nn=$(printf '%s' "$new" | grep -c .)
  echo "new run logs: $nn ${new//$'\n'/ }"
  if [ "$nn" = 1 ]; then
    lg=$(sudo cat -- "$LOGD/$new") || { lg=; fail read-log; }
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
    dt='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:[0-9]{2}|Z)'
    endre="^$dt claude-box-setup end, [0-9]+ s, "
    [[ $first =~ ^$dt\ claude-box-setup\ start,\ sha256\ [0-9a-f]{64}\ \(.*\),\ options:.*--base-only ]] || fail first-line-not-this-run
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
  imgs=$( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman images --format '{{.Repository}}:{{.Tag}}' ) ||
    { imgs=; fail podman-query; }
  if [ -n "$imgs" ]; then
    nw=$(printf '%s\n' "$imgs" | grep -e ':new$' -e '-new-')
    echo "new images: ${nw:-none}"
    [ -z "$nw" ] || fail new-images-left
  else
    echo "new images: unknown (podman listed no images, or could not be queried)"
    fail podman-no-images
  fi
  ht_end
  ;;
*)
  echo "usage: bash $0 start | bash $0 check <results folder printed by start>"
  echo "RESULT: FAIL (usage)"; exit 1 ;;
esac
