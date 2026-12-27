#!/usr/bin/env bash
# T3 claude's user manager and unit count. Run: bash <reviewed copy>/devtools/host-tests/t/T3.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
u=$(id -u claude 2>/dev/null) || need_add user-claude
ht_tree
ht_begin T3

echo "claude uid=$u"
# as claude (claude cannot enter your home: cd / first)
( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s <<'CLAUDE'
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
cd / || ie 1
rb=0
st=$(systemctl --user is-system-running 2>&1); echo "state: $st"
n=$(systemctl --user list-units --all --no-legend 2>/dev/null | wc -l); echo "units: $n"
systemctl --user list-units --all --failed --no-legend 2>&1 | head -30
case $st in running|degraded) ;; *) echo "FAIL manager-state"; rb=1 ;; esac
[ "$n" -gt 0 ] || { echo "FAIL unit-count"; rb=1; }
ie "$rb"
} </dev/null
CLAUDE
) 2>&1 | ht_inner; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "claude-part(see FAIL lines)"
ht_end
