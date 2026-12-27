#!/usr/bin/env bash
# T6 Base-inputs hash pipeline and podman label. Run: bash <reviewed copy>/devtools/host-tests/t/T6.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
u=$(id -u claude 2>/dev/null) || { u=; need_add user-claude; }
if [ -z "$need" ]; then
  ( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman image exists localhost/claude-box:latest ) ||
    need_add podman-as-claude+image-localhost/claude-box:latest
fi
ht_tree
ht_begin T6

run=${o##*/}
exp=c2628687644602bd1ddbf11cb68fd971a347af389048a5914f60c2228934ba69
if ht_scratch; then
  s=$HT_SCRATCH
  mkdir -- "${s:?}/h" "${s:?}/h/s" || fail hash-folders
  printf a > "${s:?}/h/x" || fail hash-files
  printf b > "${s:?}/h/y" || fail hash-files
  printf c > "${s:?}/h/s/z" || fail hash-files
  sums=$(sudo sh -c 'cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum --' sh "${s:?}/h") || fail hash-sums
  printf '%s\n' "$sums"
  got=$(printf 'claude-box base inputs v1\n%s\n' "$sums" | sha256sum | cut -d' ' -f1)
  echo "hash:     $got"
  echo "expected: $exp"
  [ "$got" = "$exp" ] || fail hash
fi

# as claude: build a tiny image with a per-run tag, read its labels, remove only that tag
out=$( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s -- "$run" "$bad" "$u" <<'CLAUDE'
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
  echo "  remove: cd / && sudo -u claude env XDG_RUNTIME_DIR=/run/user/$u podman rmi -- '$tag'"
  echo "  remove: cd / && sudo -u claude rm -rf -- '$c'"
fi
ie "$cb"
} </dev/null
CLAUDE
); r=$?
printf '%s\n' "$out" | ht_inner; ht_inner_end "$r" "${PIPESTATUS[1]}" "claude-part($(printf '%s\n' "$out" | sed -n 's/^FAIL //p' | tr '\n' ' '))"
ht_end
