#!/usr/bin/env bash
# T7 All test suites of box/base-only on the host's bash. First: claude-box-review fetch claude-box box/base-only
# Run: bash <reviewed copy>/devtools/host-tests/t/T7.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

want=fb36913e80b89dc3e283d760459f11b7541b7e34
need_cmd tar tee find sort head tr wc
tee -p -a -- /dev/null </dev/null >/dev/null 2>&1 || need_add 'tee-p(tee -p as in claude-box-setup)'
ht_tree
me=$(id -u 2>/dev/null) || me=      # your uid: the suites run as you (owner check in /tmp /var/tmp /dev/shm)
[[ $me =~ ^[0-9]+$ ]] || need_add 'id-u(your-uid)'
if [ -n "$HT_TREE" ]; then
  rev=$(ht_git rev-parse --verify -q 'box/box/base-only^{commit}') || rev=
  [ "$rev" = "$want" ] || need_add "box/base-only-at-$want(found:${rev:-none};first:claude-box-review-fetch-claude-box-box/base-only)"
fi
ht_begin T7

echo "rev: $rev"
# The suites are box/base-only at $want, BEFORE its merge: T7 cannot require an ancestor of main. It runs code
# that you must have reviewed with claude-box-review log first (README, HOST-TESTS.md T7 Needs; HT-F5 B1).
echo "tested commit: $want (box/base-only; T7 runs its tests/*-mock.sh as you – review it first: claude-box-review log claude-box box/base-only)"
# The suites run in an extracted copy inside the scratch folder, each under env -i with its own HOME, XDG_CONFIG_HOME,
# XDG_CACHE_HOME, XDG_DATA_HOME, XDG_STATE_HOME, XDG_RUNTIME_DIR and TMPDIR there (plus a fixed PATH, LANG, TERM):
# their writes land in the scratch by design, and no credential of your session reaches them (below).
# Writes outside: a before/after listing of the real places – $HOME (depth 2, without this run's results
# folder), /tmp, /var/tmp, /dev/shm and $XDG_RUNTIME_DIR (depth 1, without this run's scratch); a file
# line has type, size, mtime, owner uid, name, a folder line type, -, mtime, owner uid, name. A
# "note: changed outside (likely desktop)" line (outside-notes.txt) is: a change under ~/.cache ~/.config
# ~/.local ~/.mozilla ~/.var ~/snap or in $XDG_RUNTIME_DIR; a change of the ~ depth-1 names ~/.*_history
# ~/.lesshst ~/.viminfo ~/.xsession-errors* ~/.Xauthority ~/.ICEauthority; only a changed mtime of a
# folder; in /tmp /var/tmp /dev/shm an entry owned by another uid than yours (the suites run as you); in /tmp
# and /dev/shm an entry of yours with a browser runtime name (browser(), below).
# Any other new, removed or changed entry = FAIL writes-outside. Not seen: changes deeper than the listed
# depth that add, remove or rename nothing at the listed depth (e.g. a file edited in place at ~/a/b/c).
HT_TMP=/tmp HT_SHM=/dev/shm
HT_TMPS="$HT_TMP /var/tmp $HT_SHM"
# place list: "<label> <depth> <path>"; a missing place is reported and not listed; tmpl = the labels of HT_TMPS
places=("home 2 ${HOME:?}") tmpl=' '
for p in $HT_TMPS; do l=$(printf '%s' "${p#/}" | tr / -); places+=("$l 1 $p"); tmpl="$tmpl$l "; done
[ -n "${XDG_RUNTIME_DIR:-}" ] && places+=("runtime 1 $XDG_RUNTIME_DIR")
# snap PHASE – for each place: <results>/local-only/PHASE-<label>.txt; find's stderr appended to
# <results>/local-only/find-errors.txt; a non-zero find status = FAIL find-<label>-PHASE. local-only/ (lib.sh
# HT_LOCAL) holds every name of your home, /tmp, … – it stays on the host: Send never copies it (HT-F5 B4); Send
# sends result.txt, the <suite>.out files, outside-changes.txt and outside-notes.txt.
snap() {
  local pl lab dep pth st
  for pl in "${places[@]}"; do
    lab=${pl%% *}; dep=${pl#* }; pth=${dep#* }; dep=${dep%% *}
    if [ ! -d "$pth" ] || [ -L "$pth" ]; then echo "not listed ($1): $pth (not a folder)"; continue; fi
    find "$pth" -mindepth 1 -maxdepth "$dep" \( -path "${o:?}" -o -path "${s:?}" \) -prune -o \
      \( -type d -printf 'd - %T@ %U %p\n' \) -o -printf '%y %s %T@ %U %p\n' 2>> "${L:?}/find-errors.txt" |
      LC_ALL=C sort > "${L:?}/$1-$lab.txt"
    st=${PIPESTATUS[0]}
    if [ "$st" != 0 ]; then
      echo "find status $st for $pth ($1; all find errors: $HT_LOCAL/find-errors.txt, its last lines:)"; tail -n 3 -- "${L:?}/find-errors.txt"
      fail "find-$lab-$1"
    fi
  done
}
# desk LABEL PATH – 0 if PATH is a likely desktop place
desk() {
  local r
  [ "$1" = runtime ] && return 0
  case $2 in
    "$HOME"/.cache|"$HOME"/.cache/*|"$HOME"/.config|"$HOME"/.config/*|"$HOME"/.local|"$HOME"/.local/*) return 0 ;;
    "$HOME"/.mozilla|"$HOME"/.mozilla/*|"$HOME"/.var|"$HOME"/.var/*|"$HOME"/snap|"$HOME"/snap/*) return 0 ;;
  esac
  # ~ depth 1 only (shell histories, less, vim, the X session)
  r=${2#"$HOME"/}
  if [ "$r" != "$2" ] && [[ $r != */* ]]; then
    case $r in .*_history|.lesshst|.viminfo|.xsession-errors*|.Xauthority|.ICEauthority) return 0 ;; esac
  fi
  return 1
}
# other LABEL BEFORE AFTER – 0 if LABEL is one of HT_TMPS and every owner uid in BEFORE/AFTER ("<ty> <sz> <mt> <uid>")
# is not yours: another user's program made it (the suites run as you)
other() {
  local v u n=0
  case $tmpl in *" $1 "*) ;; *) return 1 ;; esac
  for v in "$2" "$3"; do
    [ -n "$v" ] || continue
    u=${v##* }; n=$((n + 1))
    [ "$u" != "$me" ] || return 1
  done
  [ "$n" -gt 0 ]
}
# browser PATH – 0 if PATH (a depth-1 entry of /tmp or /dev/shm) has one of these browser runtime names
# (HOST-TESTS.md T7; HT-F3 E, Gibbs D-222: desktop paths are notes). [MEMORY], not checked on the hosts:
#   /dev/shm/org.mozilla.ipc.*          Firefox IPC shared memory
#   /dev/shm/.org.chromium.*            Chromium shared memory (.org.chromium.Chromium.XXXXXX)
#   /dev/shm/.com.google.Chrome.*       Google Chrome shared memory
#   /tmp/.org.chromium.*                Chromium singleton/socket folder
#   /tmp/.com.google.Chrome.*           Google Chrome singleton/socket folder
#   /tmp/mozilla_*                      Firefox temp folder (mozilla_<user>0)
#   /tmp/Temp-<uuid>                    Firefox content-sandbox temp folder (8-4-4-4-12 characters)
# No suite of fb36913 has such a name (git grep -i -E 'Temp-|mozilla|chromium|chrome' fb36913 -- tests: no match).
browser() {
  case $1 in
    "$HT_SHM"/org.mozilla.ipc.*|"$HT_SHM"/.org.chromium.*|"$HT_SHM"/.com.google.Chrome.*) ;;
    "$HT_TMP"/.org.chromium.*|"$HT_TMP"/.com.google.Chrome.*|"$HT_TMP"/mozilla_*) ;;
    "$HT_TMP"/Temp-????????-????-????-????-????????????) ;;
    *) return 1 ;;
  esac
  { [ "${1%/*}" = "$HT_TMP" ] || [ "${1%/*}" = "$HT_SHM" ]; }     # depth 1 only
}
# one LABEL PATH KIND BEFORE AFTER – classify one difference (note or change); sets nb=1 on a change
one() {
  if [ "$3" = changed ] && [ "${4%% *}" = d ] && [ "${5%% *}" = d ] && [ "${4##* }" = "${5##* }" ]; then
    echo "note: changed outside (likely desktop): folder mtime only: $2" >> "${o:?}/outside-notes.txt"
  elif desk "$1" "$2"; then
    echo "note: changed outside (likely desktop): $3: $2" >> "${o:?}/outside-notes.txt"
  elif other "$1" "$4" "$5"; then
    ou=${5:-$4}; echo "note: changed outside (owner uid ${ou##* }, not yours $me): $3: $2" >> "${o:?}/outside-notes.txt"
  elif browser "$2"; then
    echo "note: changed outside (browser runtime name): $3: $2" >> "${o:?}/outside-notes.txt"
  else
    echo "changed outside: $3: $2 (before: ${4:-none}; after: ${5:-none})" >> "${o:?}/outside-changes.txt"; nb=1
  fi
}
# compare LABEL – before vs after of one place; returns 1 if a line went into outside-changes.txt
compare() {
  local lab=$1 ty sz mt u p k nb=0
  local -A B=() A=()
  [ -f "${L:?}/before-$lab.txt" ] && [ -f "${L:?}/after-$lab.txt" ] || return 0
  while read -r ty sz mt u p; do B[$p]="$ty $sz $mt $u"; done < "${L:?}/before-$lab.txt"
  while read -r ty sz mt u p; do A[$p]="$ty $sz $mt $u"; done < "${L:?}/after-$lab.txt"
  for k in "${!B[@]}"; do
    if [ -z "${A[$k]+x}" ]; then one "$lab" "$k" removed "${B[$k]}" ''
    elif [ "${A[$k]}" != "${B[$k]}" ]; then one "$lab" "$k" changed "${B[$k]}" "${A[$k]}"; fi
  done
  for k in "${!A[@]}"; do [ -n "${B[$k]+x}" ] || one "$lab" "$k" new '' "${A[$k]}"; done
  return "$nb"
}
L=${o:?}/$HT_LOCAL
if ! mkdir -m 700 -- "$L"; then
  fail local-only-folder
elif ht_scratch; then
  echo "listings (stay on the host, Send does not copy them): $L"
  s=$HT_SCRATCH; snap before
  for pl in "${places[@]}"; do
    lab=${pl%% *}; [ -f "${L:?}/before-$lab.txt" ] && echo "listed before: $(wc -l < "${L:?}/before-$lab.txt") entries in ${pl#* * }"
  done
  [ -s "${L:?}/before-home.txt" ] || fail listing-empty-before
  mkdir -- "${s:?}/tree" || fail tree-folder
  ht_git archive "$want" | tar -x -C "${s:?}/tree"
  ps="${PIPESTATUS[0]} ${PIPESTATUS[1]}"; echo "archive|tar status: $ps"
  [ "$ps" = "0 0" ] || fail archive
  # No live credentials for the suites (HT-F5 B1). T7 runs nothing as root: it only clears your sudo timestamp
  # (sudo -k) and checks that sudo -n then fails – if it still works (a NOPASSWD rule), the suites are not run.
  sk=0
  if command -v sudo >/dev/null 2>&1; then
    sudo -k </dev/null >/dev/null 2>&1
    # `true` with ht_sudo's fixed PATH (HT-F6): with a NOPASSWD rule it runs as root, so never a `true` from your PATH
    if ht_sudo -n true </dev/null >/dev/null 2>&1; then
      echo "sudo -n true still works after sudo -k (a NOPASSWD rule?): the suites are NOT run"; fail sudo-without-password; sk=1
    else
      echo "sudo: timestamp cleared (sudo -k); sudo -n true fails"
    fi
  else
    echo "sudo: not installed (no timestamp to clear)"
  fi
  # Each suite: env -i – only HOME, XDG_CONFIG_HOME, XDG_CACHE_HOME, XDG_DATA_HOME, XDG_STATE_HOME, XDG_RUNTIME_DIR
  # and TMPDIR (all in the scratch), PATH (setup's own fixed PATH, claude-box-setup fb36913 line 114: no ~ entries),
  # LANG and TERM (yours, if set); stdin /dev/null. So no SSH_AUTH_SOCK, DBUS_SESSION_BUS_ADDRESS, DISPLAY,
  # WAYLAND_DISPLAY, GPG agent or other variable of your session reaches a suite.
  SUITE_PATH=/usr/sbin:/usr/bin:/sbin:/bin
  ev=(); [ -z "${LANG:-}" ] || ev+=("LANG=$LANG"); [ -z "${TERM:-}" ] || ev+=("TERM=$TERM")
  echo "suite environment: env -i HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR TMPDIR (scratch) PATH=$SUITE_PATH${ev[*]:+ ${ev[*]%%=*}}"
  for t in esp-idf-plugin:96 exit:50 inbox:15 plugin:737 serial:118 setup:219 warn:62; do
    [ "$sk" = 0 ] || break
    n=${t%%:*}; wp=${t#*:}; h=${s:?}/home-$n
    mkdir -- "${s:?}/tmp-$n" "$h" "$h/.config" "$h/.cache" "$h/.local" "$h/.local/share" "$h/.local/state" || fail "tmp-$n"
    mkdir -m 700 -- "${s:?}/run-$n" || fail "run-$n"
    ( cd "${s:?}/tree" && env -i HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_CACHE_HOME="$h/.cache" \
        XDG_DATA_HOME="$h/.local/share" XDG_STATE_HOME="$h/.local/state" XDG_RUNTIME_DIR="${s:?}/run-$n" \
        TMPDIR="${s:?}/tmp-$n" PATH="$SUITE_PATH" "${ev[@]}" bash "tests/$n-mock.sh" </dev/null > "${o:?}/$n.out" 2>&1 )
    r=$?
    np=$(grep -c '^PASS' "${o:?}/$n.out"); nf=$(grep -c '^FAIL' "${o:?}/$n.out")
    echo "$n rc=$r PASS=$np (want $wp) FAIL=$nf"
    grep '^FAIL' "${o:?}/$n.out" | head -5
    { [ "$r" = 0 ] && [ "$nf" = 0 ] && [ "$np" = "$wp" ]; } || fail "$n"
  done
  tr=$(bash -c 'exec > >(tee -p -a "$1"); : < <(true); : < <(true); echo x; exec >&2; sleep 0.3; wait $!; echo $?' _ "${s:?}/tee.out" 2>&1 | tail -1)
  echo "tee wait rc=$tr"; [ "$tr" = 0 ] || fail tee-wait
  snap after
  [ -s "${L:?}/after-home.txt" ] || fail listing-empty-after
  wo=
  for pl in "${places[@]}"; do compare "${pl%% *}" || wo="$wo ${pl%% *}"; done
  if [ -s "${o:?}/outside-notes.txt" ]; then
    echo "notes (no FAIL): $(wc -l < "${o:?}/outside-notes.txt") lines in outside-notes.txt, the first 5:"
    LC_ALL=C sort -- "${o:?}/outside-notes.txt" | head -5
  fi
  if [ -n "$wo" ]; then
    echo "changed outside (in:$wo; all lines in outside-changes.txt, full listings $HT_LOCAL/before-*.txt / after-*.txt):"
    LC_ALL=C sort -- "${o:?}/outside-changes.txt" | head -20
    fail writes-outside
  fi
  echo "writes outside checked: \$HOME depth 2; $HT_TMPS${XDG_RUNTIME_DIR:+ $XDG_RUNTIME_DIR} depth 1"
fi
ht_end
