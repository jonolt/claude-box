#!/usr/bin/env bash
# T11a Full setup run after an install, and the base-inputs labels of all images.
# Run: bash <reviewed copy>/devtools/host-tests/t/T11a.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo claude-box-start
u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
# the setup root runs: resolved AS ROOT, checked with setup's step-0 rule and hashed as root (lib.sh HT_SETUP_WALK;
# HT-F5 B2) – nothing from your PATH; root runs exactly that real path
sp= ssh= sw=
if [ -z "$need" ]; then
  sw=$(sudo /bin/sh -c "$HT_SETUP_WALK" sh 2>&1 </dev/null)
  case $sw in
    'ok '*) read -r _ _ sp ssh <<< "$sw" ;;
    *) need_add "root-only-claude-box-setup(${sw:-no-answer})" ;;
  esac
fi
ht_tree
ht_begin T11a

stp=$(command -v claude-box-start)
echo "setup (resolved as root, step-0 rule checked, hashed as root): ${sw#ok }"
echo "setup: $sp sha256 $ssh   (root runs this real path)"
sha256sum -- "${stp:?}"
sudo -- "${sp:?}"
r=$?; echo "setup rc=$r"; [ "$r" = 0 ] || fail setup
# How many images to expect (HT-F5 B8): the base image, plus plugin images only if a project is mapped to plugins.
# Setup and start know that from /etc/claude-box/project-plugins ("project: plugin …"; setup plugins_snapshot,
# fb36913 lines 658-686; start lines 226-245, read as you): its lines that are not empty and not '#' comments
# (setup's entries(), line 207). No file, or no such line: no plugin project, one image is enough.
pp=/etc/claude-box/project-plugins
if [ -e "$pp" ] || [ -L "$pp" ]; then
  if [ -f "$pp" ] && [ ! -L "$pp" ] && [ -r "$pp" ]; then
    mp=$(grep -c -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' -- "$pp"); [ -n "$mp" ] || mp=0
  else
    mp=; fail "project-plugins-unreadable($pp)"
  fi
else
  mp=0
fi
if [ "${mp:-0}" -gt 0 ]; then wi=2; else wi=1; fi
echo "mapped plugin projects: ${mp:-unknown} ($pp); images wanted: at least $wi"
# as claude: every claude-box image carries the same 64-hex base-inputs label
( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s -- "$wi" <<'CLAUDE'
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
cd / || ie 1
wi=$1
lb=0; first=; count=0
imgs=$(podman images --format '{{.Repository}}:{{.Tag}}') || { echo "FAIL podman-images"; ie 1; }
for i in $(printf '%s\n' "$imgs" | grep -E '^localhost/claude-box(:latest$|-p-[0-9a-f]+:)' | sort -u); do
  l=$(podman image inspect --format '{{index .Labels "claude-box.base-inputs"}}' "$i" 2>&1)
  echo "label $i: $l"
  count=$((count + 1))
  case $l in *[^0-9a-f]*|'') echo "FAIL label-form"; lb=1 ;; *) [ "${#l}" = 64 ] || { echo "FAIL label-form"; lb=1; } ;; esac
  [ -z "$first" ] && first=$l
  [ "$l" = "$first" ] || { echo "FAIL labels-differ"; lb=1; }
done
[ "$count" -ge "$wi" ] || { echo "FAIL fewer-than-$wi-images"; lb=1; }
[ "$lb" = 0 ] && echo "labels equal"
ie "$lb"
} </dev/null
CLAUDE
) 2>&1 | ht_inner; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "labels(see FAIL lines)"
ht_end
