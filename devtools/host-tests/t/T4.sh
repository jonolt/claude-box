#!/usr/bin/env bash
# T4 `stat -L` on a /proc fd, as root. Run: bash <reviewed copy>/devtools/host-tests/t/T4.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
ht_tree
ht_begin T4

sudo /bin/bash -s <<'ROOT' 2>&1 | ht_inner; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "root-part(see FAIL lines)"
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
rb=0
cd / || ie 1
d=$(mktemp -d /root/ht-T4.XXXXXX) || { echo "FAIL root-mktemp"; ie 1; }
echo "created (root): $d"
exec 5</var/log
a=$(stat -L -c '%u %a' -- /proc/self/fd/5)
echo "var/log fd: $a"
exec 6>>"${d:?}/f"
chmod 600 -- "${d:?}/f"
b=$(stat -L -c '%u %a' -- /proc/self/fd/6)
echo "root 0600 file fd: $b"
exec 5<&- 6>&-
stat --version | head -1
[ "$a" = "0 775" ] || { echo "FAIL var-log-fd"; rb=1; }
[ "$b" = "0 600" ] || { echo "FAIL file-fd"; rb=1; }
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T4.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo rm -rf -- '$d')"
fi
ie "$rb"
} </dev/null
ROOT
ht_end
