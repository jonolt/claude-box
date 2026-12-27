#!/usr/bin/env bash
# T11a Full setup run after an install, and the base-inputs labels of all images.
# Run: bash <reviewed copy>/devtools/host-tests/t/T11a.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo claude-box-setup claude-box-start
u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
ht_tree
ht_begin T11a

# the setup that is hashed is the one sudo runs (its full path, not sudo's own PATH lookup)
sp=$(command -v claude-box-setup); stp=$(command -v claude-box-start)
sha256sum -- "${sp:?}" "${stp:?}"
sudo -- "${sp:?}"
r=$?; echo "setup rc=$r"; [ "$r" = 0 ] || fail setup
# as claude: every claude-box image carries the same 64-hex base-inputs label
( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s <<'CLAUDE'
cd / || exit 1
lb=0; first=; count=0
imgs=$(podman images --format '{{.Repository}}:{{.Tag}}') || { echo "FAIL podman-images"; exit 1; }
for i in $(printf '%s\n' "$imgs" | grep -E '^localhost/claude-box(:latest$|-p-[0-9a-f]+:)' | sort -u); do
  l=$(podman image inspect --format '{{index .Labels "claude-box.base-inputs"}}' "$i" 2>&1)
  echo "label $i: $l"
  count=$((count + 1))
  case $l in *[^0-9a-f]*|'') echo "FAIL label-form"; lb=1 ;; *) [ "${#l}" = 64 ] || { echo "FAIL label-form"; lb=1; } ;; esac
  [ -z "$first" ] && first=$l
  [ "$l" = "$first" ] || { echo "FAIL labels-differ"; lb=1; }
done
[ "$count" -ge 2 ] || { echo "FAIL fewer-than-2-images"; lb=1; }
[ "$lb" = 0 ] && echo "labels equal"
exit "$lb"
CLAUDE
) || fail "labels(see FAIL lines)"
ht_end
