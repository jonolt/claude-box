#!/usr/bin/env bash
# T6 Base-inputs hash pipeline and podman label. Run: bash <reviewed copy>/devtools/host-tests/t/T6.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
if [ -z "$need" ]; then
  ( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman image exists localhost/claude-box:latest ) ||
    need_add podman-as-claude+image-localhost/claude-box:latest
fi
ht_tree
ht_begin T6

run=${o##*/}
exp=c2628687644602bd1ddbf11cb68fd971a347af389048a5914f60c2228934ba69
# root's part (HT-F6 item 2): root makes the test files ITSELF in its own new /root/ht-T6.XXXXXX and hashes them there with
# setup's pipeline. Root never reads by path inside a folder you own: a symlink swapped in there would make root hash,
# and print the hash of, a root-only file. The contents (a, b, c) are fixed, so the hash is the same as before.
hout=$(ht_sudo /bin/bash -s <<'ROOT' 2>&1
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
rb=0
cd / || ie 1
d=$(mktemp -d /root/ht-T6.XXXXXX) || { echo "FAIL root-mktemp"; ie 1; }
echo "created (root): $d"
{ mkdir -- "${d:?}/h" "${d:?}/h/s" && printf a > "${d:?}/h/x" && printf b > "${d:?}/h/y" && printf c > "${d:?}/h/s/z"; } ||
  { echo "FAIL hash-files"; rb=1; }
if [ "$rb" = 0 ]; then
  ( cd -- "${d:?}/h" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum -- ) || { echo "FAIL hash-sums"; rb=1; }
fi
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T6.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL root-cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo /usr/bin/rm -rf -- '$d')"
fi
ie "$rb"
} </dev/null
ROOT
); hr=$?
printf '%s\n' "$hout" | ht_inner; ht_inner_end "$hr" "${PIPESTATUS[1]}" "root-hash-part(see FAIL lines)"
sums=$(printf '%s\n' "$hout" | grep -E '^[0-9a-f]{64}  \./')
got=$(printf 'claude-box base inputs v1\n%s\n' "$sums" | sha256sum | cut -d' ' -f1)
echo "hash:     $got"
echo "expected: $exp"
[ "$got" = "$exp" ] || fail hash

# as claude: build a tiny image with a per-run tag, read its labels, remove only that tag
out=$( cd / && ht_sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s -- "$run" "$bad" "$u" <<'CLAUDE'
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
ie() { echo INNER-END; exit "$1"; }
cd / || ie 1
run=$1; before=$2; u=$3; cb=0
c=$(mktemp -d /tmp/ht-T6c.XXXXXX) || { echo "FAIL claude-mktemp"; ie 1; }
echo "created (claude): $c"
printf '%s\n' 'FROM localhost/claude-box:latest' 'ARG BI' 'LABEL t.bi="${BI}"' > "${c:?}/Containerfile"
tag="localhost/ht-t6:${run:?}"
podman build -q --no-cache --build-arg BI=xyz -t "$tag" "${c:?}" || { echo "FAIL podman-build"; cb=1; }
l1=$(podman image inspect --format '{{index .Labels "t.bi"}}' "$tag" 2>&1)
l2=$(podman image inspect --format '{{index .Labels "t.none"}}' "$tag" 2>&1)
echo "label set: [$l1]"
echo "label absent: [$l2]"
[ "$l1" = xyz ] || { echo "FAIL label-set"; cb=1; }
[ -z "$l2" ] || { echo "FAIL label-absent"; cb=1; }
if [ "$cb" = 0 ] && [ "$before" = 0 ]; then
  podman rmi -- "$tag" >/dev/null && echo "removed image tag: $tag" || { echo "FAIL image-remove"; cb=1; }
  case $c in
    /tmp/ht-T6c.??????) rm -rf -- "${c:?}" && echo "removed (claude): $c" || { echo "FAIL claude-cleanup"; cb=1; } ;;
    *) echo "NOT REMOVED: '$c'"; cb=1 ;;
  esac
else
  echo "left for you (claude): image tag $tag, folder $c"
  echo "  remove: cd / && sudo -u claude /usr/bin/env XDG_RUNTIME_DIR=/run/user/$u /usr/bin/podman rmi -- '$tag'"
  echo "  remove: cd / && sudo -u claude /usr/bin/rm -rf -- '$c'"
fi
ie "$cb"
} </dev/null
CLAUDE
); r=$?
printf '%s\n' "$out" | ht_inner; ht_inner_end "$r" "${PIPESTATUS[1]}" "claude-part($(printf '%s\n' "$out" | sed -n 's/^FAIL //p' | tr '\n' ' '))"
ht_end
