#!/usr/bin/env bash
# Send results – copies each folder under ~/host-results into the sandbox's inbox under the same
# name, readable for claude. Never overwrites or removes anything in the inbox.
# Run: bash <reviewed copy>/devtools/host-tests/t/Send.sh
# Each folder is copied into <inbox>/.partial-<name> (a new folder) and renamed to <name> only when
# the copy, setfacl and a file-list/size comparison succeeded.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
in=/srv/claude-work-inbox

need_cmd setfacl find stat sort mv cp
{ [ -d "$in" ] && [ ! -L "$in" ] && [ -w "$in" ]; } || need_add "writable-$in"
ht_tree
ht_begin Send

# listing DIR – type, size (files only) and relative name of everything below DIR, sorted
listing() {
  ( cd -- "${1:?}" && find . -mindepth 1 -exec stat -c '%F|%s|%n' -- {} + ) |
    sed 's/^directory|[0-9]*|/directory||/' | LC_ALL=C sort
}

for src in "${HOME:?}"/host-results/T*-*.?????? "${HOME:?}"/host-results/Send-*.??????; do
  { [ -d "$src" ] && [ ! -L "$src" ]; } || continue
  n=${src##*/}
  [ "${src:?}" = "${o:?}" ] && continue            # this run's own folder is still being written
  dst="$in/$n"; part="$in/.partial-$n"
  if [ -e "$part" ] || [ -L "$part" ]; then
    echo "FAIL partial copy in the inbox: $part"
    echo "  an earlier send of $n was cut off. Check it, remove it yourself (rm -rf -- '$part'), then run Send again"
    fail "partial-$n"; continue
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if [ -d "$dst" ] && [ ! -L "$dst" ] && [ "$(listing "$src")" = "$(listing "$dst")" ]; then
      echo "already in the inbox: $n"
    else
      echo "FAIL in the inbox but different from $src: $dst (file list or sizes differ)"
      echo "  compare: diff -r -- '$src' '$dst'; if the inbox copy is incomplete, remove it yourself (rm -rf -- '$dst') and run Send again"
      fail "differs-$n"
    fi
    continue
  fi
  if mkdir -- "$part" && cp -R -- "$src/." "$part/" && setfacl -R -m u:claude:rX -- "$part" &&
     [ "$(listing "$src")" = "$(listing "$part")" ]; then
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      echo "FAIL $dst appeared during the copy; the copy stays as $part"; fail "race-$n"
    # ASSUMPTION: the host's mv (GNU 9.7 on the Ubuntu host) honours -n with -T; checked after the rename anyway
    elif mv -n -T -- "$part" "$dst" && [ ! -e "$part" ] && [ -d "$dst" ]; then
      echo "sent: $dst"
    else
      echo "FAIL rename $part -> $dst (left as it is)"; fail "rename-$n"
    fi
  else
    echo "FAIL send $n: copy, setfacl or comparison failed – left as it is: '$part'"
    echo "  remove it yourself (rm -rf -- '$part') after checking, then run Send again"
    fail "copy-$n"
  fi
done
ht_end
