# shellcheck shell=bash
# lib.sh – the shared frame of the host tests in this folder (HOST-TESTS.md, "Rules").
# Sourced by every test script from the script's OWN folder, never from the current directory:
#   . "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
# Sourcing it creates nothing and runs no sudo; every sudo call stays visible in the test script.
#
#   needs    need_cmd / need_add collect what is missing; ht_tree checks the tree the script runs
#            from (a git work tree, `git status --porcelain` empty). ht_begin then prints
#            "RESULT: FAIL (needs: …)" and exits 1 – before anything is created.
#   results  ht_begin makes a NEW folder ~/host-results/<test>-<YYYYmmdd-HHMMSS>.XXXXXX (mktemp -d)
#            and copies everything the script prints into <folder>/result.txt (tee -a).
#   record   result.txt starts with: script and its sha256, date, tree, HEAD, detached or branch,
#            git status (empty), bash version.
#   scratch  ht_scratch makes the ONE user scratch folder /tmp/ht-<test>.XXXXXX. ht_end removes it
#            with one rm -rf, only if its name has exactly that mktemp form and bad=0; otherwise it
#            prints "left for you: <folder> (remove: <command>)". An interrupt removes nothing.
#   tree     ht_end checks the tree's git status again (ignored files included): any change = FAIL.
#   result   ht_end prints exactly one line "RESULT: PASS" or "RESULT: FAIL (<steps>)" and exits
#            0 or 1.
#   paths    every path built from a variable is written "${VAR:?}/…", so an empty variable stops
#            the command instead of acting on "/…".
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }

HT_SELF=$(readlink -f -- "$0")
HT_DIR=$(dirname -- "$HT_SELF")
need='' bad=0 failed='' o='' HT_NAME='' HT_TREE='' HT_HEAD='' HT_ST0='' HT_SCRATCH='' HT_TEE=''

fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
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

# ht_tree – needs: the tree this script runs from is a git work tree with an empty git status
ht_tree() {
  command -v git >/dev/null 2>&1 || { need_add git; return 0; }
  HT_TREE=$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$HT_DIR" rev-parse --show-toplevel 2>/dev/null) \
    || { HT_TREE=''; need_add "git-tree(run-from-the-reviewed-copy)"; return 0; }
  HT_HEAD=$(ht_git rev-parse --verify -q 'HEAD^{commit}') || { need_add git-HEAD; return 0; }
  local st
  st=$(ht_git status --porcelain) || { need_add git-status; return 0; }
  [ -z "$st" ] || need_add "clean-tree(git-status-not-empty-in-$HT_TREE)"
  HT_ST0=$(ht_status_all) || need_add git-status
}

# ht_begin NAME [FOLDER] – stop on needs; else make the results folder (or, with FOLDER, use that
# existing one, checked by the caller) and start the record. HT_RESULT_FILE overrides result.txt.
ht_begin() {
  HT_NAME=${1:?}
  if [ -n "$need" ]; then echo "RESULT: FAIL (needs:$need)"; exit 1; fi
  if [ -n "${2:-}" ]; then
    o=$2
  elif ! o=$(mkdir -p -- "${HOME:?}/host-results" &&
             mktemp -d "${HOME:?}/host-results/$HT_NAME-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
    echo "RESULT: FAIL (results-folder)"; exit 1
  fi
  local rf="${o:?}/${HT_RESULT_FILE:-result.txt}"
  if [ -e "$rf" ] || [ -L "$rf" ]; then echo "RESULT: FAIL (results-file-exists: $rf)"; exit 1; fi
  exec > >(exec tee -a -- "$rf") 2>&1
  HT_TEE=$!
  echo "results: $o"
  echo "test: $HT_NAME  script: $HT_SELF  sha256: $(sha256sum < "$HT_SELF" | cut -c1-64)"
  echo "date: $(date -Is)"
  echo "tree: $HT_TREE  HEAD: $HT_HEAD"
  local b
  if b=$(ht_git symbolic-ref -q --short HEAD); then echo "HEAD detached: no (branch $b)"; else echo "HEAD detached: yes"; fi
  echo "git status --porcelain: (empty)"
  echo "bash: $BASH_VERSION"
}

# ht_scratch – the one user scratch folder /tmp/ht-<test>.XXXXXX, in HT_SCRATCH (empty on failure)
ht_scratch() {
  HT_SCRATCH=$(mktemp -d "/tmp/ht-$HT_NAME.XXXXXX") || { HT_SCRATCH=''; fail scratch-mktemp; return 1; }
  echo "created: $HT_SCRATCH"
}

# ht_end – tree check, guarded scratch cleanup (only when bad=0), the one RESULT line, exit
ht_end() {
  local st1
  if st1=$(ht_status_all); then
    if [ "$st1" != "$HT_ST0" ]; then
      echo "git status of $HT_TREE changed during the run:"; printf '%s\n' "$st1" | head -20
      fail tree-changed
    fi
  else
    fail git-status-end
  fi
  if [ -n "$HT_SCRATCH" ]; then
    if [ "$bad" = 0 ]; then
      case $HT_SCRATCH in
        "/tmp/ht-$HT_NAME".??????) rm -rf -- "${HT_SCRATCH:?}" && echo "removed: $HT_SCRATCH" || fail cleanup ;;
        *) echo "NOT REMOVED (unexpected path): '$HT_SCRATCH'"; fail cleanup ;;
      esac
    else
      echo "left for you: $HT_SCRATCH (remove: rm -rf -- '$HT_SCRATCH')"
    fi
  fi
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  exec >&- 2>&-              # tee then ends; wait until it has written everything
  wait "$HT_TEE" 2>/dev/null
  [ "$bad" = 0 ] && exit 0
  exit 1
}
