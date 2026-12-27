#!/usr/bin/env bash
# T7 All test suites of box/base-only on the host's bash. First: claude-box-review fetch claude-box box/base-only
# Run: bash <reviewed copy>/devtools/host-tests/t/T7.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

want=fb36913e80b89dc3e283d760459f11b7541b7e34
need_cmd tar tee find diff sort head
tee -p -a -- /dev/null </dev/null >/dev/null 2>&1 || need_add 'tee-p(tee -p as in claude-box-setup)'
ht_tree
if [ -n "$HT_TREE" ]; then
  rev=$(ht_git rev-parse --verify -q 'box/box/base-only^{commit}') || rev=
  [ "$rev" = "$want" ] || need_add "box/base-only-at-$want(found:${rev:-none};first:claude-box-review-fetch-claude-box-box/base-only)"
fi
ht_begin T7

echo "rev: $rev"
# The suites run in an extracted copy inside the scratch folder, each with its own TMPDIR there.
# Writes outside: a before/after listing (type, size, mtime, name) of $HOME (depth 2, without this
# run's results folder) and of /tmp (depth 1, without this run's scratch); any difference = FAIL
# writes-outside. Deeper changes show only through a changed mtime of their depth-2 (depth-1) folder.
# snap NAME – the two listings into <results>/NAME-home.txt and NAME-tmp.txt
snap() {
  find "${HOME:?}" -mindepth 1 -maxdepth 2 -path "${o:?}" -prune -o -printf '%y %s %T@ %p\n' 2>/dev/null |
    LC_ALL=C sort > "${o:?}/$1-home.txt"
  find "${td:?}" -mindepth 1 -maxdepth 1 -path "${s:?}" -prune -o -printf '%y %s %T@ %p\n' 2>/dev/null |
    LC_ALL=C sort > "${o:?}/$1-tmp.txt"
}
if ht_scratch; then
  s=$HT_SCRATCH; td=$(dirname -- "$s")
  snap before
  echo "listed before: $(wc -l < "${o:?}/before-home.txt") entries in $HOME (depth 2), $(wc -l < "${o:?}/before-tmp.txt") in $td (depth 1)"
  mkdir -- "${s:?}/tree" || fail tree-folder
  ht_git archive "$want" | tar -x -C "${s:?}/tree"
  ps="${PIPESTATUS[0]} ${PIPESTATUS[1]}"; echo "archive|tar status: $ps"
  [ "$ps" = "0 0" ] || fail archive
  for t in esp-idf-plugin:96 exit:50 inbox:15 plugin:737 serial:118 setup:219 warn:62; do
    n=${t%%:*}; wp=${t#*:}
    mkdir -- "${s:?}/tmp-$n" || fail "tmp-$n"
    ( cd "${s:?}/tree" && TMPDIR="${s:?}/tmp-$n" bash "tests/$n-mock.sh" > "${o:?}/$n.out" 2>&1 )
    r=$?
    np=$(grep -c '^PASS' "${o:?}/$n.out"); nf=$(grep -c '^FAIL' "${o:?}/$n.out")
    echo "$n rc=$r PASS=$np (want $wp) FAIL=$nf"
    grep '^FAIL' "${o:?}/$n.out" | head -5
    { [ "$r" = 0 ] && [ "$nf" = 0 ] && [ "$np" = "$wp" ]; } || fail "$n"
  done
  tr=$(bash -c 'exec > >(tee -p -a "$1"); : < <(true); : < <(true); echo x; exec >&2; sleep 0.3; wait $!; echo $?' _ "${s:?}/tee.out" 2>&1 | tail -1)
  echo "tee wait rc=$tr"; [ "$tr" = 0 ] || fail tee-wait
  snap after; wo=
  for w in home tmp; do
    if ! diff -- "${o:?}/before-$w.txt" "${o:?}/after-$w.txt" > /dev/null; then
      echo "changed outside ($w; < before, > after; full listings in the results folder):"
      diff -- "${o:?}/before-$w.txt" "${o:?}/after-$w.txt" | grep '^[<>]' | head -20
      wo="$wo $w"
    fi
  done
  [ -z "$wo" ] || fail writes-outside
  echo "writes outside checked: \$HOME depth 2, $td depth 1"
fi
ht_end
