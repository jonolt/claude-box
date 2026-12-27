#!/usr/bin/env bash
# T1 Setup record – host, kernel, shell, terminal, desktop, claude's uid, and the tools root runs
# (moved here from T2). Run: bash <reviewed copy>/devtools/host-tests/t/T1.sh   (HOST-TESTS.md, T1)
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd date uname grep id sudo findmnt
id -u claude >/dev/null 2>&1 || need_add user-claude
ht_tree
ht_begin T1

uname -sr || fail uname
grep PRETTY_NAME /etc/os-release || fail os-release
echo "SHELL=${SHELL:-} TERM=${TERM:-} LANG=${LANG:-} SESSION=${XDG_SESSION_TYPE:-}"
if command -v konsole >/dev/null; then echo "konsole: $(konsole --version 2>/dev/null | tail -1)"; else echo "konsole: not installed"; fi
if command -v xterm >/dev/null; then echo "xterm: $(xterm -version 2>/dev/null)"; else echo "xterm: not installed"; fi
cu=$(id -u claude) || fail claude-uid
echo "claude uid: $cu"

echo "=== tools (yours, then root's: sudo asks for your password here if it has no cached timestamp)"
echo "user PATH: mv=$(command -v mv) install=$(command -v install) sha256sum=$(command -v sha256sum)"
# As root (HT-F6): sudo runs the absolute /bin/sh; the names are only LOOKED UP with sudo's own PATH (`command -v`, a
# builtin: nothing is run from it), then the fixed PATH of ht_sudo/setup is set before the first tool runs. A name that
# sudo's PATH finds elsewhere gets a NOTE: a bare-name `sudo <tool>` (as in start's printed lines) would run that file.
# shellcheck disable=SC2016  # expanded by root's sh
sudo -- /bin/sh -c 'sp=$PATH; PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH
echo "root PATH under sudo: $sp"
echo "root runs the tools below with PATH=$PATH (ht_sudo)"
for c in sha256sum mv install mktemp stat chown chmod head timeout tee cat; do
  a=$(PATH=$sp; command -v "$c"); b=$(command -v "$c")
  echo "root $c: ${b:-not found} $("$c" --version 2>&1 | head -1)"
  [ "$a" = "$b" ] || echo "NOTE root $c: sudo'"'"'s own PATH finds ${a:-nothing} (a bare-name sudo $c would run that)"
done' sh || fail root-tools
sudo -l 2>&1 | grep -i -e nopasswd -e timestamp || echo "sudo -l: no NOPASSWD/timestamp lines"

echo "=== filesystems"
findmnt -T /root || fail findmnt-root
findmnt -T /etc/claude-box/plugins || echo "no /etc/claude-box/plugins"

ht_end
