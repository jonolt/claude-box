# shellcheck shell=bash
# lib.sh – the shared frame of the host tests in this folder (HOST-TESTS.md, "Rules").
# Sourced by every test script from the script's OWN folder, never from the current directory:
#   . "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
# Sourcing it creates nothing and runs no sudo; every sudo call stays visible in the test script.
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

# ht_folder_sha DIR – sha256 of the sorted sha256sum lines of every file below DIR (RESULTS.md
# "folder sha256"); the same as: cd DIR && find . -type f -exec sha256sum -- {} + | LC_ALL=C sort | sha256sum
ht_folder_sha() {
  local l
  l=$(set -o pipefail; cd -- "${1:?}" && find . -type f -exec sha256sum -- {} + | LC_ALL=C sort) ||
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
