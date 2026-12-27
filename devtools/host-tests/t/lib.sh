# shellcheck shell=bash
# lib.sh – the shared frame of the host tests in this folder (HOST-TESTS.md, "Rules").
# Sourced by every test script from the script's OWN folder, never from the current directory:
#   . "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
# Sourcing it creates nothing and runs no sudo; every sudo call stays visible in the test script (as ht_sudo or sudo).
#
#   needs    need_cmd / need_add collect what is missing; ht_tree checks the context: not root,
#            the tree is the reviewed copy /srv/claude-reviewed/claude-box (real path), its HEAD is
#            detached (not for Send: HT_ANY_HEAD=1), `git status --porcelain` is empty. ht_begin then prints
#            "RESULT: FAIL (needs: …)" and exits 1 – before anything is created.
#   results  ht_begin makes a NEW folder ~/host-results/<test>-<YYYYmmdd-HHMMSS>.XXXXXX (mktemp -d)
#            and copies everything the script prints into <folder>/result.txt (tee -a).
#   record   result.txt starts with: the folder, HEAD (compare it with the hash from
#            claude-box-review log), script and lib.sh sha256, date, tree, detached, git status
#            (empty), bash version.
#   scratch  ht_scratch makes the ONE user scratch folder /tmp/ht-<test>.XXXXXX. ht_end removes it
#            with one rm -rf, only if its name has exactly that mktemp form, bad=0 and result.txt
#            was read back complete; otherwise it prints "left for you: <folder> (remove: <command>)".
#            An interrupt removes nothing.
#   tree     ht_end checks the tree's git status again (ignored files included), its HEAD and the
#            sha256 of the script and lib.sh: any change = FAIL tree-changed / tree-switched.
#   result   ht_end prints exactly one line "RESULT: PASS", "RESULT: FAIL (<steps>)" or, with
#            HT_MANUAL=<file> (T9, T10), "RESULT: MANUAL (result in <file>)" (the last line
#            of result.txt), then checks tee's status and reads result.txt back (incomplete, or the
#            scratch cleanup fails: a last line "INVALID: <reason>" is appended); on the terminal
#            only, after it: "removed: <scratch>", "folder sha256: …" and the switch-back line (ht_back).
#            Exit 0 or 1.
#   paths    every path built from a variable is written "${VAR:?}/…", so an empty variable stops
#            the command instead of acting on "/…".
#   dry run  HT_TREE_OK=<path> accepts that one other tree instead of the reviewed copy; it is recorded
#            in result.txt as an override (such a result is not valid for RESULTS.md).
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }

HT_WANT_TREE=/srv/claude-reviewed/claude-box
HT_SELF=$(readlink -f -- "$0")
HT_DIR=$(dirname -- "$HT_SELF")
# the last line of a run: the order is run the tests, then Send, then switch back. Send BEFORE the switch back:
# until box/host-tests is merged, main has no devtools/host-tests, so Send.sh is not there after the switch.
# HT_NO_BACK=1 (a needs-FAIL of T11c check) prints HT_NOBACK instead; HT_NO_BACK=start (T11c start) prints
# HT_NOBACK only when start passed, else "run start again" and HT_BACK (no check can follow a failed start).
HT_SWITCH="switch back: cbr-main (or: git -C $HT_WANT_TREE -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch main)"
HT_BACK="when your tests are done: first Send (bash $HT_DIR/Send.sh), then $HT_SWITCH"
HT_NOBACK="do NOT switch the reviewed copy until 'check' has run"
HT_LIB=$(readlink -f -- "${BASH_SOURCE[0]}")
ht_sha() { sha256sum < "${1:?}" 2>/dev/null | cut -c1-64; }
HT_SHA=$(ht_sha "$HT_SELF") HT_LIBSHA=$(ht_sha "$HT_LIB")
need='' bad=0 failed='' o='' HT_NAME='' HT_TREE='' HT_REAL='' HT_OVERRIDE='' HT_HEAD='' HT_DETACHED=''
HT_ST0='' HT_SCRATCH='' HT_TEE='' HT_RF=''

fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
# ht_back – the last line: HT_NOBACK with HT_NO_BACK=1, or with HT_NO_BACK=start while start has not failed;
# Send (HT_ANY_HEAD=1): "when every folder is sent: switch back"; nothing to switch back on a branch (only Send runs there)
ht_back() {
  if [ "${HT_NO_BACK:-}" = start ] && { [ "$bad" != 0 ] || [ -n "$need" ]; }; then
    echo "start FAILed: no check can follow it; fix the cause, then run start again (it makes a new folder)"
    echo "$HT_BACK"
  elif [ -n "${HT_NO_BACK:-}" ]; then echo "$HT_NOBACK"
  elif [ "$HT_DETACHED" = no ]; then echo "the reviewed copy is on a branch (not detached): nothing to switch back"
  elif [ -n "${HT_ANY_HEAD:-}" ]; then echo "when every folder is sent: $HT_SWITCH"
  else echo "$HT_BACK"; fi
}
need_add() { need="$need $1"; }
need_cmd() { local c; for c in "$@"; do command -v -- "$c" >/dev/null 2>&1 || need_add "$c"; done; }

# processes (Send --interrupted, T11c): read from $HT_PROC/<pid>/cmdline split on NUL – never ps text (an argv
# element may hold a newline), never pgrep on a pattern that matches itself. HT_PROC is /proc on the host
# (a dry run's copy points it at a stub folder to show the hidepid case).
HT_PROC=/proc
# ht_procs_visible – 0 if other users' processes can be seen: $HT_PROC/1/cmdline (root's init) is readable and
# not empty. With hidepid=1 another user's cmdline is unreadable, with hidepid=2 /proc/<pid> is not there.
# ASSUMPTION: PID 1 is root's init (true on a host; not inside a container)
ht_procs_visible() {
  local a=()
  { mapfile -d '' -t a < "$HT_PROC/1/cmdline"; } 2>/dev/null || return 1
  [ "${#a[@]}" -gt 0 ]
}
# ht_base_is NAME ARG – 0 if ARG is NAME or ends in /NAME and holds no blank or newline (a shell's -c script
# text or an argument that only mentions NAME does not count).
# ASSUMPTION: the paths of T11b.sh and claude-box-setup hold no blank (/srv/claude-reviewed/…, /usr/local/bin/…)
ht_base_is() { [[ $2 != *[[:space:]]* ]] && [ "${2##*/}" = "$1" ]; }
# ht_procs MODE [PATH…] – one line "<pid> <argv joined by blanks, a newline in it shown as \n>" per matching
# process; this process and its ancestors are never listed. MODE:
#   t11b PATH…  "a T11b run may still be going": argv[0] basename bash or sh and an argv element with basename
#               T11b.sh (so also `bash T11b.sh` from t/; less/vim/tail on the file do not count); or an argv
#               element that is one of PATH or below it (PATH/…: the results folder, root's backup folder – root's
#               `sudo bash -s -- <folder> …`); or an argv element with basename claude-box-setup
#   setup       "claude-box-setup is running": argv[0] basename bash, sh, sudo or claude-box-setup and an argv
#               element with basename claude-box-setup
ht_procs() {
  local mode=$1 f p a=() x z q hit skip=' ' s=$BASHPID k v
  shift
  # this process and its ancestors (a command substitution's subshell has its parent's command line)
  while [ -n "$s" ] && [ "$s" != 0 ]; do
    case $skip in *" $s "*) break ;; esac
    skip="$skip$s "; q=
    { while read -r k v; do [ "$k" = PPid: ] && { q=$v; break; }; done < "$HT_PROC/$s/status"; } 2>/dev/null
    s=$q
  done
  skip="$skip$$ "
  for f in "$HT_PROC"/[0-9]*/cmdline; do
    p=${f%/cmdline}; p=${p##*/}
    case $skip in *" $p "*) continue ;; esac
    a=()
    { mapfile -d '' -t a < "$f"; } 2>/dev/null || continue
    [ "${#a[@]}" -gt 0 ] || continue
    hit= z=${a[0]##*/}
    case $mode in
      t11b)
        for x in "${a[@]}"; do
          if { [ "$z" = bash ] || [ "$z" = sh ]; } && ht_base_is T11b.sh "$x"; then hit=1; break; fi
          if ht_base_is claude-box-setup "$x"; then hit=1; break; fi
          for q in "$@"; do
            [ -n "$q" ] || continue
            case $x in "$q"|"$q"/*) hit=1; break 2 ;; esac
          done
        done ;;
      setup)
        case $z in
          bash|sh|sudo|claude-box-setup)
            for x in "${a[@]}"; do if ht_base_is claude-box-setup "$x"; then hit=1; break; fi; done ;;
        esac ;;
      *) return 2 ;;
    esac
    [ -n "$hit" ] || continue
    x="${a[*]}"; printf '%s %s\n' "$p" "${x//$'\n'/\\n}"
  done
  return 0
}

# ht_sudo [-n] [-u USER] TOOL [ARG…] – sudo with setup's own fixed PATH (HT-F6 item 1). Every command a test runs
# through sudo goes through here: sudo runs the absolute /bin/sh, which sets PATH=/usr/sbin:/usr/bin:/sbin:/bin
# (claude-box-setup fb36913 line 114) and only then looks TOOL up and execs it (`exec` skips builtins and functions, so
# TOOL is always the program). So TOOL, and every name a root `bash -s` / `sh -c` script or a `-u claude` command
# runs, is found in root-owned folders only – never through your PATH, which sudo keeps where it has no secure_path
# (setup lines 110-113: Arch/CachyOS). sudo's own options (-n, -u USER) come first; stdin, stdout and stderr pass through.
# ASSUMPTION: /bin/sh exists and is a POSIX sh (Ubuntu: dash, Arch/CachyOS: bash; both merged-/usr) – as T11a/T11b
# already rely on for HT_SETUP_WALK. Exceptions, each named where it is: the walk itself (it must look claude-box-setup
# up with sudo's PATH, then sets the fixed PATH before its first tool), `sudo -- <absolute setup path>` (setup sets
# the same PATH itself), and sudo -v/-k/-l (they run no command).
ht_sudo() {
  local so=()
  while [ $# -gt 0 ]; do
    case $1 in
      -n) so+=(-n); shift ;;
      -u) so+=(-u "${2:?}"); shift 2 ;;
      *) break ;;
    esac
  done
  [ $# -gt 0 ] || { echo "ht_sudo: no command" >&2; return 2; }
  # shellcheck disable=SC2016  # "$@" is expanded by root's sh
  sudo "${so[@]}" -- /bin/sh -c 'PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH; exec "$@"' sh "$@"
}

# HT_SETUP_WALK – the sh script T11a and T11b run AS ROOT (`sudo /bin/sh -c "$HT_SETUP_WALK" sh`; HT-F5 B2) to find
# the claude-box-setup that root runs: resolved with root's PATH under sudo (`command -v`; sudo's secure_path where
# it is set), never yours; then realpath, and setup's own step-0 rule (claude-box-setup fb36913 lines 1479-1496):
# the file and every folder above it up to / owned by uid 0 and not writable for group or others
# (find -perm /022); hashed as root. The walk's own tools run with setup's fixed PATH (line 114). Prints one line
# "ok <command -v path> <real path> <sha256>", or "refused <reason>" and exits 1. Lib.sh itself runs no sudo.
# With an argument (`sh -c "$HT_SETUP_WALK" sh <command -v path>`: T11b's root parts re-check, they run under ht_sudo's
# fixed PATH, HT-F6) that path is checked instead of a new lookup, so the same setup gives the same line.
# ASSUMPTION: the path holds no blank (as ht_base_is); a blank is refused.
HT_SETUP_WALK='if [ -n "${1:-}" ]; then c=$1; else c=$(command -v claude-box-setup) || { echo "refused not-in-roots-PATH"; exit 1; }; fi
PATH=/usr/sbin:/usr/bin:/sbin:/bin
case $c in /*) ;; *) echo "refused not-a-full-path($c)"; exit 1 ;; esac
case $c in *[[:space:]]*) echo "refused blank-in-path"; exit 1 ;; esac
r=$(realpath -- "$c") && [ -n "$r" ] || { echo "refused realpath($c)"; exit 1; }
case $r in *[[:space:]]*) echo "refused blank-in-path"; exit 1 ;; esac
[ -f "$r" ] || { echo "refused not-a-file($r)"; exit 1; }
p=$r
while :; do
  u=$(stat -c %u -- "$p") && [ "$u" = 0 ] && [ -z "$(find "$p" -maxdepth 0 -perm /022)" ] ||
    { echo "refused not-root-only($p:owner-${u:-?}-or-group/other-writable)"; exit 1; }
  [ "$p" = / ] && break
  p=$(dirname -- "$p")
done
h=$(sha256sum < "$r" | cut -c1-64)
[ "${#h}" = 64 ] || { echo "refused sha256($r)"; exit 1; }
echo "ok $c $r $h"'

# ht_inner [FD] – the frame side of a `bash -s <<'X'` script (T3-T6, T11a, T11b; HT-F5 B9). The inner script is
# one { …; } </dev/null group – bash reads the whole group before it runs a line, and every child gets stdin
# /dev/null, so no child can read (swallow) the rest of the script – and its last line is "INNER-END" (ie N:
# echo INNER-END; exit N). ht_inner passes every line through and returns 0 only if the last one was INNER-END.
# With FD: a line "RESTORE.txt+ <text>" is also appended (<text>) to that open fd (T11b's RESTORE.txt).
ht_inner() {
  local l last=
  while IFS= read -r l || [ -n "$l" ]; do
    printf '%s\n' "$l"
    case $l in 'RESTORE.txt+ '*) [ -z "${1:-}" ] || printf '%s\n' "${l#RESTORE.txt+ }" >&"$1" ;; esac
    last=$l
  done
  [ "$last" = INNER-END ]
}
# ht_inner_end RC SEEN LABEL – after `… | ht_inner`: RC the inner script's status, SEEN ht_inner's; no INNER-END
# line = FAIL inner-cut-short (the script did not run to its end, whatever its status), a non-zero RC = FAIL LABEL
ht_inner_end() {
  if [ "$2" != 0 ]; then
    echo "no INNER-END line at the end: the inner script did not run to its end (cut short, e.g. a child read its stdin)"
    fail inner-cut-short
  fi
  [ "$1" = 0 ] || fail "$3"
}

# git without your global/system config, hooks, fsmonitor or attributes file, and without
# optional index writes (claude-box-review's gitn, plus --no-optional-locks)
ht_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git --no-pager --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false \
        -c core.attributesFile=/dev/null -c color.ui=never -C "${HT_TREE:?}" "$@"
}
ht_status_all() { ht_git status --porcelain --untracked-files=all --ignored; }

# ht_tree – needs: not root; the tree this script runs from is the reviewed copy (real path), a git
# work tree with a detached HEAD and an empty git status
ht_tree() {
  local u st b
  need_cmd sha256sum readlink id
  u=$(id -u 2>/dev/null) || u=
  if [ "${EUID:-}" = 0 ] || [ "$u" = 0 ] || [ -z "$u" ]; then need_add "not-root(run-as-yourself,-without-sudo)"; fi
  [ -n "$HT_SHA" ] && [ -n "$HT_LIBSHA" ] || need_add "script-sha256"
  command -v git >/dev/null 2>&1 || { need_add git; return 0; }
  HT_TREE=$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$HT_DIR" rev-parse --show-toplevel 2>/dev/null) \
    || { HT_TREE=''; need_add "git-tree(run-from-the-reviewed-copy-$HT_WANT_TREE)"; return 0; }
  HT_REAL=$(readlink -f -- "$HT_TREE") || HT_REAL=''
  if [ -n "${HT_TREE_OK:-}" ]; then
    if [ -n "$HT_REAL" ] && [ "$HT_REAL" = "$(readlink -f -- "$HT_TREE_OK" 2>/dev/null)" ]; then HT_OVERRIDE=$HT_TREE_OK
    else need_add "tree-override-does-not-match(HT_TREE_OK=$HT_TREE_OK,tree-is-$HT_REAL)"; fi
  elif [ "$HT_REAL" != "$HT_WANT_TREE" ]; then
    need_add "reviewed-copy(tree-is-$HT_REAL,run-from-$HT_WANT_TREE)"
  fi
  HT_HEAD=$(ht_git rev-parse --verify -q 'HEAD^{commit}') || { HT_HEAD=''; need_add git-HEAD; return 0; }
  if b=$(ht_git symbolic-ref -q --short HEAD); then
    HT_DETACHED=no
    # HT_ANY_HEAD=1: Send runs no test code from the tree (it also runs on main after the merge)
    [ -n "${HT_ANY_HEAD:-}" ] || need_add "detached-HEAD(on-branch-$b,first:cbr-test-<hash-from-claude-box-review-log>)"
  else
    HT_DETACHED=yes
  fi
  st=$(ht_git status --porcelain) || { need_add git-status; return 0; }
  [ -z "$st" ] || need_add "clean-tree(git-status-not-empty-in-$HT_TREE)"
  HT_ST0=$(ht_status_all) || need_add git-status
}

# ht_needs – stop with "RESULT: FAIL (needs: …)" if anything is missing (before anything is created)
ht_needs() {
  if [ -n "$need" ]; then
    echo "RESULT: FAIL (needs:$need)"
    if [ "$HT_DETACHED" = yes ] && { [ "$HT_REAL" = "$HT_WANT_TREE" ] || [ -n "$HT_OVERRIDE" ]; }; then ht_back; fi
    exit 1
  fi
}

# ht_begin NAME [FOLDER] – stop on needs; else make the results folder (or, with FOLDER, use that
# existing one, made or checked by the caller) and start the record. HT_RESULT_FILE overrides result.txt.
ht_begin() {
  HT_NAME=${1:?}
  ht_needs
  if [ -n "${2:-}" ]; then
    o=$2
  elif ! o=$(mkdir -p -- "${HOME:?}/host-results" &&
             mktemp -d "${HOME:?}/host-results/$HT_NAME-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
    echo "RESULT: FAIL (results-folder)"; exit 1
  fi
  HT_RF="${o:?}/${HT_RESULT_FILE:-result.txt}"
  if [ -e "$HT_RF" ] || [ -L "$HT_RF" ]; then echo "RESULT: FAIL (results-file-exists: $HT_RF)"; exit 1; fi
  exec > >(exec tee -a -- "$HT_RF") 2>&1
  HT_TEE=$!
  echo "results: $o"
  echo "HEAD: $HT_HEAD   (compare it with the full hash at the end of claude-box-review log)"
  echo "test: $HT_NAME  script: $HT_SELF"
  echo "script sha256: $HT_SHA  lib.sh sha256: $HT_LIBSHA"
  echo "date: $(date -Is)"
  echo "tree: $HT_TREE (real path $HT_REAL)"
  [ -z "$HT_OVERRIDE" ] || echo "tree override: HT_TREE_OK=$HT_OVERRIDE – NOT the reviewed copy (dry run only; not valid for RESULTS.md)"
  echo "HEAD detached: $HT_DETACHED"
  echo "git status --porcelain: (empty)"
  echo "bash: $BASH_VERSION"
}

# ht_folder_sha DIR – sha256 of the sorted sha256sum lines of every file below DIR except DIR/local-only/ (RESULTS.md
# "folder sha256": over what Send sends; HT-F5 B4); the same as:
#   cd DIR && find . -path ./local-only -prune -o -type f -exec sha256sum -- {} + | LC_ALL=C sort | sha256sum
# HT_LOCAL: a results folder's subfolder that stays on the host – Send never copies it (T7's listings of your home)
HT_LOCAL=local-only
ht_folder_sha() {
  local l
  l=$(set -o pipefail; cd -- "${1:?}" && find . -path "./$HT_LOCAL" -prune -o -type f -exec sha256sum -- {} + | LC_ALL=C sort) ||
    { echo "unknown (a file could not be read)"; return 1; }
  printf '%s\n' "$l" | sha256sum | cut -c1-64
}

# ht_scratch – the one user scratch folder /tmp/ht-<test>.XXXXXX, in HT_SCRATCH (empty on failure)
ht_scratch() {
  HT_SCRATCH=$(mktemp -d "/tmp/ht-$HT_NAME.XXXXXX") || { HT_SCRATCH=''; fail scratch-mktemp; return 1; }
  echo "created: $HT_SCRATCH"
}

# ht_end – tree and switch checks, the one RESULT line (last line of result.txt), then on the
# terminal only: tee's status and the read-back of result.txt, the guarded scratch cleanup (only when
# bad=0 and the read-back is complete), the folder sha256 and the switch-back line; exit 0 or 1
ht_end() {
  local st1 h1 s1 l1 line rm_s='' t='' ts last tnote='' inv=''
  if st1=$(ht_status_all); then
    if [ "$st1" != "$HT_ST0" ]; then
      echo "git status of $HT_TREE changed during the run:"; printf '%s\n' "$st1" | head -20
      fail tree-changed
    fi
  else
    fail git-status-end
  fi
  h1=$(ht_git rev-parse --verify -q 'HEAD^{commit}') || h1=''
  s1=$(ht_sha "$HT_SELF"); l1=$(ht_sha "$HT_LIB")
  if [ "$h1" != "$HT_HEAD" ] || [ "$s1" != "$HT_SHA" ] || [ "$l1" != "$HT_LIBSHA" ]; then
    echo "the copy was switched or the script changed during the run: HEAD $HT_HEAD -> ${h1:-?};"
    echo "  script sha256 $HT_SHA -> ${s1:-?}; lib.sh sha256 $HT_LIBSHA -> ${l1:-?}"
    fail tree-switched
  fi
  if [ -n "$HT_SCRATCH" ]; then
    if [ "$bad" = 0 ]; then
      case $HT_SCRATCH in
        "/tmp/ht-$HT_NAME".??????) rm_s=$HT_SCRATCH
          echo "scratch $HT_SCRATCH: removed after result.txt is read back complete (the terminal then shows 'removed: …')" ;;
        *) echo "NOT REMOVED (unexpected path): '$HT_SCRATCH'"; fail cleanup ;;
      esac
    fi
    [ -n "$rm_s" ] || echo "left for you: $HT_SCRATCH (remove: rm -rf -- '$HT_SCRATCH')"
  fi
  ht_back
  # HT_MANUAL=<notes file> (T9, T10): the script only made the folder; the result is in that file
  if [ "$bad" != 0 ]; then line="RESULT: FAIL (${failed# })"
  elif [ -n "${HT_MANUAL:-}" ]; then line="RESULT: MANUAL (result in $HT_MANUAL)"
  else line="RESULT: PASS"; fi
  echo "$line"
  # the terminal (tee's own stdout), opened only now so that no test child inherits it; if that cannot be
  # opened: tee's stderr, which is this script's original stderr (the script's own stderr is the pipe into
  # tee and must be closed below, or tee never ends); only if both fail: /dev/null (result.txt still gets
  # the INVALID line below)
  { exec {t}>>"/proc/$HT_TEE/fd/1"; } 2>/dev/null || { exec {t}>>"/proc/$HT_TEE/fd/2"; } 2>/dev/null ||
    { exec {t}>/dev/null; } 2>/dev/null
  exec >&- 2>&-              # tee then ends; wait until it has written everything
  wait "$HT_TEE" 2>/dev/null; ts=$?
  last=$(tail -n 1 -- "$HT_RF" 2>/dev/null) || last=''
  {
    case $ts in 0) ;; 127) tnote="tee status unknown (wait returned 127)" ;; *) tnote="tee exited with status $ts" ;; esac
    if [ "$last" = "$line" ] && { [ "$ts" = 0 ] || [ "$ts" = 127 ]; }; then
      [ -z "$tnote" ] || echo "note: $tnote; result.txt read back: its last line is the RESULT line"
      if [ -n "$rm_s" ]; then
        if rm -rf -- "${rm_s:?}"; then echo "removed: $rm_s"
        else echo "FAIL cleanup of $rm_s after the RESULT line – the '$line' in result.txt is not valid"; bad=1
             echo "left for you: what is left of $rm_s (remove: rm -rf -- '$rm_s')"
             inv="cleanup of $rm_s failed after the RESULT line"; fi
      fi
    else
      echo "RESULT FILE INCOMPLETE – result.txt is not valid evidence (${tnote:-tee status 0}; its last line: '$last')"
      echo "  (a full disk or quota, or a write error; free space, then run the test again)"
      [ -z "$rm_s" ] || echo "left for you: $rm_s (remove: rm -rf -- '$rm_s')"
      bad=1; inv="result file incomplete (${tnote:-tee status 0}; last line was: $last)"
    fi
    # an invalid run must not end with a RESULT line: Send then skips it ("not valid, skipped")
    if [ -n "$inv" ]; then
      if printf 'INVALID: %s\n' "$inv" >> "$HT_RF"; then echo "result.txt now ends with: INVALID: $inv"
      else echo "could not append the INVALID line to $HT_RF either: do not send this folder"; fi
    fi
    echo "folder sha256: $(ht_folder_sha "$o") ($o)"
    ht_back
  } >&"$t" 2>&1
  exec {t}>&-
  [ "$bad" = 0 ] && exit 0
  exit 1
}
