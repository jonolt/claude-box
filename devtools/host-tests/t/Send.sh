#!/usr/bin/env bash
# Send results – copies each folder under ~/host-results into the sandbox's inbox under the same
# name, readable for claude. Never overwrites or removes anything in the inbox.
# Run: bash <reviewed copy>/devtools/host-tests/t/Send.sh
# Each folder is copied into <inbox>/.partial-<name> (a new folder) and renamed to <name> only when
# the copy, setfacl, a file-list/size comparison and the folder sha256 comparison (content) succeeded.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
in=/srv/claude-work-inbox

need_cmd setfacl find stat sort mv cp tail grep sed date
{ [ -d "$in" ] && [ ! -L "$in" ] && [ -w "$in" ]; } || need_add "writable-$in"
HT_ANY_HEAD=1      # Send runs no test code from the tree: it also runs after the switch back (on main)
ht_tree
ht_begin Send

# listing DIR – type, size (files only) and relative name of everything below DIR, sorted
listing() {
  ( cd -- "${1:?}" && find . -mindepth 1 -exec stat -c '%F|%s|%n' -- {} + ) |
    sed 's/^directory|[0-9]*|/directory||/' | LC_ALL=C sort
}

# remedies ITEM – for an inbox folder this run did NOT create: both choices, numbered; Send runs neither
remedies() {
  local a
  a="$1.aside-$(date +%Y%m%d-%H%M%S)"
  echo "  choose one yourself (Send runs neither), then run Send again:"
  if [ -e "$a" ] || [ -L "$a" ]; then
    echo "  (1) recommended, keeps it: move it aside – NOT possible under '$a' (that name exists); pick another new name:"
    echo "      mv -n -T -- '$1' '$1.aside-<new name>'"
  else
    echo "  (1) recommended, keeps it: move it aside: mv -n -T -- '$1' '$a'"
  fi
  echo "  (2) removes it: rm -rf -- '$1'"
}

for src in "${HOME:?}"/host-results/T*-*.?????? "${HOME:?}"/host-results/Send-*.??????; do
  { [ -d "$src" ] && [ ! -L "$src" ]; } || continue
  n=${src##*/}
  [ "${src:?}" = "${o:?}" ] && continue            # this run's own folder is still being written
  # only finished runs: result.txt whose last line is the RESULT line (T11c between start and check,
  # a test still running, … are skipped)
  if [ -f "$src/result.txt" ] && tail -n 1 -- "$src/result.txt" | grep -q '^INVALID: '; then
    echo "not valid, skipped: $n ($(tail -n 1 -- "$src/result.txt"))"; continue
  fi
  if ! { [ -f "$src/result.txt" ] && tail -n 1 -- "$src/result.txt" | grep -q '^RESULT: '; }; then
    echo "not finished, skipped: $n (no result.txt whose last line is the RESULT line)"; continue
  fi
  # T9/T10: "RESULT: MANUAL (result in <notes file>)" – sent only once that notes file exists and is not empty
  mf=$(tail -n 1 -- "$src/result.txt" | sed -n 's/^RESULT: MANUAL (result in \([A-Za-z0-9._-]*\))$/\1/p')
  if tail -n 1 -- "$src/result.txt" | grep -q '^RESULT: MANUAL'; then
    if [ -z "$mf" ]; then echo "not valid, skipped: $n (a MANUAL RESULT line without a notes file name)"; continue; fi
    if ! { [ -f "$src/$mf" ] && [ ! -L "$src/$mf" ] && [ -s "$src/$mf" ]; }; then
      echo "manual notes missing, skipped: $n ($mf is missing or empty; write it, then run Send again)"; continue
    fi
  fi
  if ! fs=$(ht_folder_sha "$src"); then
    echo "FAIL read $n: a file in $src could not be read (nothing sent)"; fail "read-$n"; continue
  fi
  dst="$in/$n"; part="$in/.partial-$n"
  if [ -e "$part" ] || [ -L "$part" ]; then
    echo "FAIL partial copy in the inbox: $part"
    echo "  an earlier send of $n was cut off (not this run); its copy there may be incomplete."
    remedies "$part"
    fail "partial-$n"; continue
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if [ -d "$dst" ] && [ ! -L "$dst" ] && [ "$(listing "$src")" = "$(listing "$dst")" ] &&
       [ "$(ht_folder_sha "$dst")" = "$fs" ]; then
      echo "already in the inbox: $n (folder sha256: $fs, the same for the inbox copy)"
    else
      echo "FAIL in the inbox but different from $src: $dst (file list, sizes or content (folder sha256) differ)"
      echo "  an earlier send (not this run) left a different copy there: incomplete, or the folder changed"
      echo "  after it was sent (e.g. notes added later). Compare first: diff -r -- '$src' '$dst'"
      remedies "$dst"
      fail "differs-$n"
    fi
    continue
  fi
  if ! mkdir -- "$part"; then
    echo "FAIL mkdir $part (not created by this run; nothing changed)"; fail "mkdir-$n"; continue
  fi
  if cp -R -- "$src/." "$part/" && setfacl -R -m u:claude:rX -- "$part" &&
     [ "$(listing "$src")" = "$(listing "$part")" ] && [ "$(ht_folder_sha "$part")" = "$fs" ]; then
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      echo "FAIL $dst appeared during the copy; the copy stays as $part"; fail "race-$n"
    # ASSUMPTION: the host's mv (GNU 9.7 on the Ubuntu host) honours -n with -T; checked after the rename anyway
    elif mv -n -T -- "$part" "$dst" && [ ! -e "$part" ] && [ -d "$dst" ]; then
      echo "sent: $dst (folder sha256: $fs)"
    else
      echo "FAIL rename $part -> $dst (left as it is)"; fail "rename-$n"
    fi
  else
    echo "FAIL send $n: copy, setfacl or comparison (file list, sizes, folder sha256) failed – left as it is: '$part' (this run created it)"
    echo "  remove it after checking (rm -rf -- '$part'), then run Send again"
    fail "copy-$n"
  fi
done
ht_end
