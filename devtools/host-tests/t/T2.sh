#!/usr/bin/env bash
# T2 Reinstall chain under sudo – the tools start's printed reinstall line runs under sudo.
# Run: bash <reviewed copy>/devtools/host-tests/t/T2.sh   (HOST-TESTS.md, T2)
# The test part runs under `script` (a new terminal, as for start's pasted line): this file calls
# itself with --inner there. Its full output is <results>/t2-run.txt; result.txt gets the summary.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
# lib.sh for both parts: the test part needs ht_sudo (every root command with setup's fixed PATH, HT-F6); it then
# defines its own fail() and never calls the frame functions
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

if [ "${1:-}" = --inner ]; then
  # ---- the test part (runs under script, in a new terminal; writes only $T2_OUT/inner-status.txt)
  O=${T2_OUT:-}
  case $O in
    "${HOME:?}"/host-results/T2-*) [ -d "$O" ] && [ ! -e "$O/inner-status.txt" ] || { echo "T2-INNER: refused (bad T2_OUT '$O')"; exit 1; } ;;
    *) echo "T2-INNER: refused (run T2.sh without --inner)"; exit 1 ;;
  esac
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }

  echo "=== prompt 1: sudo -v (a password prompt here, unless sudo has a cached timestamp for this new terminal)"
  sudo -v || fail sudo-v
  R=$(ht_sudo mktemp -d /root/ht-T2.XXXXXX) || R=
  S=$(ht_sudo mktemp -d /dev/shm/ht-T2.XXXXXX) || S=
  G=$(ht_sudo mktemp -d /var/tmp/ht-T2.XXXXXX) || G=
  echo "created: R=$R S=$S G=$G"
  if [ -z "$R" ] || [ -z "$S" ] || [ -z "$G" ]; then
    fail setup-folders
  else
    ht_sudo chmod 755 -- "${G:?}" || fail chmod-G
    h=$(printf 'hi\n' | sha256sum | cut -d' ' -f1)
    printf 'hi\n' | ht_sudo tee -- "${R:?}/src" >/dev/null || fail src

    echo "=== run 1 (no password prompt expected)"
    t=
    t=$(ht_sudo mktemp "${R:?}/t.XXXXXX") &&
      ht_sudo install -m 644 -- "${R:?}/src" "$t" &&
      echo "$h  $t" | ht_sudo sha256sum -c - &&
      ht_sudo mv -f -T -- "$t" "${R:?}/done" &&
      ht_sudo cat -- "${R:?}/done" &&
      ht_sudo stat -c 'mode %a' -- "${R:?}/done"
    r=$?; echo "run1 rc=$r"; [ "$r" = 0 ] || fail run1

    echo "=== run 2 (sudo -k right before the pipe: prompt 2, exactly ONE password prompt, must appear here)"
    t=
    t=$(ht_sudo mktemp "${R:?}/t.XXXXXX") &&
      ht_sudo install -m 644 -- "${R:?}/src" "$t" &&
      sudo -k
    if ht_sudo -n true 2>/dev/null; then echo "WARN: sudo needs no password – run 2 does NOT test a prompt"; fail run2-no-prompt; fi
    [ -n "$t" ] &&
      echo "$h  $t" | ht_sudo sha256sum -c - &&
      ht_sudo mv -f -T -- "$t" "${R:?}/done2" &&
      ht_sudo cat -- "${R:?}/done2"
    r=$?; echo "run2 rc=$r"; [ "$r" = 0 ] || fail run2

    echo "=== mv -T onto a directory and onto a symlink"
    ht_sudo mkdir -m 755 -- "${R:?}/d" && ht_sudo ln -s d "${R:?}/lnk" || fail make-d-lnk
    t=; t=$(ht_sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-dir-case
    [ -n "$t" ] && ht_sudo mv -f -T -- "$t" "${R:?}/d"
    r=$?; echo "mvT-onto-dir rc=$r (want non-zero)"; [ "$r" != 0 ] || fail mvT-onto-dir
    t=; t=$(ht_sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-lnk-case
    [ -n "$t" ] && ht_sudo mv -f -T -- "$t" "${R:?}/lnk"
    r=$?; echo "mvT-onto-symlink rc=$r"
    ht_sudo ls -ld -- "${R:?}/lnk"
    if [ "$r" = 0 ]; then
      { ht_sudo test -f "${R:?}/lnk" && ht_sudo test ! -L "${R:?}/lnk"; } || fail lnk-not-replaced
    fi
    dc=$(ht_sudo ls -A -- "${R:?}/d"); echo "d contents (want empty): [$dc]"
    [ -z "$dc" ] || fail d-not-empty

    echo "=== mv -T across filesystems (/root -> /dev/shm, tmpfs)"
    t=; t=$(ht_sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-cross-fs
    [ -n "$t" ] && ht_sudo mv -f -T -- "$t" "${S:?}/x"
    r=$?; echo "mvT-cross-fs rc=$r (want 0)"; [ "$r" = 0 ] || fail mvT-cross-fs
    ht_sudo ls -l -- "${S:?}/x"

    echo "=== folder-guard forms of the line, on a new folder inside G (stat runs as you, as in start)"
    ht_sudo mkdir -m 755 -- "${G:?}/g" &&
      [ -d "${G:?}/g" ] &&
      [ ! -L "${G:?}/g" ] &&
      [ "$(stat -c %u -- "${G:?}/g")" = 0 ] &&
      ht_sudo chmod 755 -- "${G:?}/g" &&
      ht_sudo chown -h root:root -- "${G:?}/g" &&
      echo "guard-forms ok" || fail guard-forms
  fi

  echo "=== cleanup (the three created folders, each with one guarded rm -rf, only if every step gave the expected result)"
  if [ "$bad" = 0 ]; then
    for p in "$R" "$S" "$G"; do
      case $p in
        /root/ht-T2.??????|/dev/shm/ht-T2.??????|/var/tmp/ht-T2.??????) ht_sudo rm -rf -- "${p:?}" || fail cleanup ;;
        *) echo "NOT REMOVED (unexpected path): '$p'"; fail cleanup ;;
      esac
    done
    for p in "$R" "$S" "$G"; do
      if ht_sudo test -e "$p" || ht_sudo test -L "$p"; then echo "LEFT: $p"; fail cleanup-left; fi
    done
    [ "$bad" = 0 ] && echo "cleanup ok"
  else
    echo "a step gave an unexpected result – NOTHING removed"
    for p in "$R" "$S" "$G"; do [ -n "$p" ] && echo "left for you: $p (remove: sudo /usr/bin/rm -rf -- '$p')"; done
  fi
  if [ "$bad" = 0 ]; then st=PASS; else st="FAIL (${failed# })"; fi
  echo "T2-INNER: $st"
  ( set -C; printf '%s\n' "$st" > "${O:?}/inner-status.txt" ) || echo "T2-INNER: could not write inner-status.txt"
  exit "$bad"
fi

# ---- the frame (runs in your terminal; lib.sh is sourced above)
need_cmd sudo script
script --version 2>&1 | grep -q util-linux || need_add 'script(util-linux)'
bash_path=$(command -v bash) || need_add bash
ht_tree
exec 7>&1                  # your terminal, for script below (before ht_begin sends output into result.txt)
ht_begin T2
echo "script: $(script --version 2>&1 | head -1)"
echo "=== the test runs under script now; its output follows (full log: $o/t2-run.txt)"
# script's own output goes straight to your terminal (fd 7), not into result.txt: t2-run.txt has it
T2_OUT=$o T2_SELF=$HT_SELF SHELL=$bash_path script -q -e -c 'bash "$T2_SELF" --inner' "${o:?}/t2-run.txt" >&7 2>&7 7>&-
rc=$?
exec 7>&-
echo "script rc=$rc"
st=$(cat -- "${o:?}/inner-status.txt" 2>/dev/null) || st=
echo "test part: ${st:-no status (interrupted, or script failed)}"
if [ -f "${o:?}/t2-run.txt" ]; then
  echo "--- FAIL/WARN/left-for-you lines of t2-run.txt:"
  grep -a -e '^FAIL ' -e '^WARN' -e '^left for you' -e '^NOT REMOVED' -e '^LEFT' -- "${o:?}/t2-run.txt" | tr -d '\r'
  # no inner status (interrupted, e.g. Ctrl-C at a prompt): the test part's cleanup did not run, so the root-owned
  # folders it made may still be there – name them (HT-F5 B10)
  if [ -z "$st" ]; then
    echo "--- created: line(s) of t2-run.txt (no inner status: these folders may be left; check, then sudo /usr/bin/rm -rf -- each):"
    grep -a -e '^created: ' -- "${o:?}/t2-run.txt" | tr -d '\r' || echo "(none: the test part ended before it made any)"
  fi
fi
[ "$st" = PASS ] || fail test-part
[ "$rc" = 0 ] || fail "script-rc-$rc"
ht_end
