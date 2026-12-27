#!/usr/bin/env bash
# T4 `stat -L` on a /proc fd, as root. Run: bash <reviewed copy>/devtools/host-tests/t/T4.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
ht_tree
ht_begin T4

ht_sudo /bin/bash -s <<'ROOT' 2>&1 | ht_inner; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "root-part(see FAIL lines)"
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
rb=0
cd / || ie 1
d=$(mktemp -d /root/ht-T4.XXXXXX) || { echo "FAIL root-mktemp"; ie 1; }
echo "created (root): $d"
# What setup relies on: stat -L on the /proc fd gives the OPENED file's owner and mode – the same as stat by path –,
# not the fd link's own (lr-x------ / l-wx------). So the fd result is compared with stat by path, not with a
# distribution's mode (/var/log is root:syslog 775 on Ubuntu, root 755 elsewhere; HT-F5 B8).
vl=/var/log
exec 5<"$vl"
a=$(stat -L -c '%u %a' -- /proc/self/fd/5)
ap=$(stat -L -c '%u %a' -- "$vl")
echo "var/log fd: $a   by path: $ap"
exec 6>>"${d:?}/f"
chmod 600 -- "${d:?}/f"
b=$(stat -L -c '%u %a' -- /proc/self/fd/6)
bp=$(stat -c '%u %a' -- "${d:?}/f")
echo "root 0600 file fd: $b   by path: $bp"
exec 5<&- 6>&-
stat --version | head -1
{ [ -n "$a" ] && [ "$a" = "$ap" ]; } || { echo "FAIL var-log-fd"; rb=1; }
{ [ "$b" = "$bp" ] && [ "$b" = "0 600" ]; } || { echo "FAIL file-fd"; rb=1; }
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T4.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo /usr/bin/rm -rf -- '$d')"
fi
ie "$rb"
} </dev/null
ROOT
ht_end
