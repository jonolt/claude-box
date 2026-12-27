#!/usr/bin/env bash
# T5 Does sudo pass an open fd 9 to a child? Run: bash <reviewed copy>/devtools/host-tests/t/T5.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
id -u claude >/dev/null 2>&1 || need_add user-claude
ht_tree
ht_begin T5

ht_sudo /bin/bash -s <<'ROOT' 2>&1 | ht_inner; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "root-part(see FAIL lines)"
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
rb=0
cd / || ie 1
d=$(mktemp -d /root/ht-T5.XXXXXX) || { echo "FAIL root-mktemp"; ie 1; }
echo "created (root): $d"
exec 9>>"${d:?}/lock"
# root's own sudo (the one under test), run under ht_sudo's fixed PATH: sudo, and ls under it, come from root-owned folders
fds=$(sudo -u claude ls -l /proc/self/fd 2>&1); r=$?
exec 9>&-
printf '%s\n' "$fds"
[ "$r" = 0 ] || { echo "FAIL ls-as-claude"; rb=1; }
if printf '%s\n' "$fds" | grep -q ' 9 -> '; then echo "fd 9 passed: yes"; echo "FAIL fd9-passed"; rb=1; else echo "fd 9 passed: no"; fi
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T5.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo /usr/bin/rm -rf -- '$d')"
fi
ie "$rb"
} </dev/null
ROOT
ht_end
