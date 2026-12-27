#!/usr/bin/env bash
# T5 Does sudo pass an open fd 9 to a child? Run: bash <reviewed copy>/devtools/host-tests/t/T5.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
id -u claude >/dev/null 2>&1 || need_add user-claude
ht_tree
ht_begin T5

sudo bash -s <<'ROOT' || fail "root-part(see FAIL lines)"
rb=0
cd / || exit 1
d=$(mktemp -d /root/ht-T5.XXXXXX) || { echo "FAIL root-mktemp"; exit 1; }
echo "created (root): $d"
exec 9>>"${d:?}/lock"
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
  echo "left for you: $d (remove: sudo rm -rf -- '$d')"
fi
exit "$rb"
ROOT
ht_end
