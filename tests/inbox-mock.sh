#!/usr/bin/env bash
# =============================================================================
#  tests/inbox-mock.sh – checks which note claude-box-start prints, and whether it mounts /inbox,
#  for each state of the inbox folder (missing, unreadable or not searchable for '$U', visible to
#  only one of the two users, old name). No root, no network, no podman; writes only to a mktemp
#  directory that is removed at the end.
#  Run from anywhere:  bash tests/inbox-mock.sh      (exit 0 = all PASS)
#
#  The block under test is cut out of claude-box-start (from 'inbox_mount=()' to its 'fi', never
#  copied here), so the test always runs the code as committed. as_claude is stubbed. What it
#  does NOT cover: real sudo/ACLs on the host and the podman mount itself.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
TMP=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
# check NAME OUTFILE CMD... – PASS if CMD succeeds (OUTFILE is shown on FAIL, '-' for none)
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()    { grep -qF -- "$2" "$1"; }        # has FILE TEXT
# ---- inbox note: which note when /inbox is not mounted (the block from 'inbox_mount=()' to its 'fi').
# as_claude is stubbed: CL_SEES=1 – '$U' can reach the path (runs the test), 0 – '$U' cannot (fails)
# The notes go through warn (tests/warn-mock.sh): its counter and one-line definition come first.
{ grep -xF 'warnings=0' "$START"; grep -E '^warn\(\) \{.*\}$' "$START"
  awk '/^inbox_mount=\(\)$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$START"; } >"$TMP/inbox.sh"
inbox() {  # inbox DIR – runs the block with INBOX_ROOT=DIR/inbox; output in $TMP/inbox.out
  ( U=claude INBOX_ROOT=$1/inbox OLD_INBOX_ROOT=$1/old
    as_claude() { (( CL_SEES )) && "$@"; }
    source "$TMP/inbox.sh" ) >"$TMP/inbox.out" 2>&1
}
check "inbox: block extracted" - eval "[[ -s '$TMP/inbox.sh' ]] && grep -q 'cannot be reached by' '$TMP/inbox.sh'"
mkdir -p "$TMP/ib1"
CL_SEES=1 inbox "$TMP/ib1"
check "inbox: missing for both -> 'does not exist or cannot be reached'" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib1/inbox does not exist or cannot be reached by 'claude'"
mkdir -p "$TMP/ib2/inbox"
CL_SEES=1 inbox "$TMP/ib2"
check "inbox: a folder '\$U' can read is mounted" "$TMP/inbox.out" has "$TMP/inbox.out" "Inbox: $TMP/ib2/inbox (host)"
CL_SEES=0 inbox "$TMP/ib2"
check "inbox: exists for you, '\$U' cannot reach it -> 'not a folder ... can open'" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib2/inbox is not a folder 'claude' can open"
# exists only for '$U' (a parent you cannot search): as_claude answers -e from another tree
mkdir -p "$TMP/ib3"
inbox_hidden() { ( U=claude INBOX_ROOT=$TMP/ib3/inbox OLD_INBOX_ROOT=$TMP/ib3/old
    as_claude() { [[ $1 == test && $2 == -e ]] && return 0; return 1; }
    source "$TMP/inbox.sh" ) >"$TMP/inbox.out" 2>&1; }
inbox_hidden
check "inbox: exists only for '\$U' (you cannot search a parent) -> not reported as missing" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib3/inbox is not a folder 'claude' can open"

# '$U' sees a folder but cannot read it (test -d ok, test -r fails) -> not mounted, the 'not readable' note
inbox_noread() { ( U=claude INBOX_ROOT=$TMP/ib2/inbox OLD_INBOX_ROOT=$TMP/ib2/old
    as_claude() { [[ $1 == test && $2 == -d ]]; }
    source "$TMP/inbox.sh"; echo "mount=${#inbox_mount[@]}" ) >"$TMP/inbox.out" 2>&1; }
inbox_noread
check "inbox: '\$U' sees the folder but cannot read it -> 'not readable for', not mounted" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib2/inbox is not readable for' && has '$TMP/inbox.out' 'mount=0'"
# '$U' can list the folder but not search it (test -d and -r ok, -x fails) -> not mounted, the
# 'not a folder ... can open' note (G1-RT2 S-opus.4, the -x point)
inbox_nox() { ( U=claude INBOX_ROOT=$TMP/ib2/inbox OLD_INBOX_ROOT=$TMP/ib2/old
    as_claude() { [[ $1 == test && ( $2 == -d || $2 == -r ) ]]; }
    source "$TMP/inbox.sh"; echo "mount=${#inbox_mount[@]}" ) >"$TMP/inbox.out" 2>&1; }
inbox_nox
check "inbox: '\$U' can read but not search the folder (-x fails) -> 'not a folder ... can open', not mounted" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib2/inbox is not a folder' && has '$TMP/inbox.out' 'mount=0' && ! has '$TMP/inbox.out' 'Inbox: '"
# the old name: only the old folder exists -> the rename note
mkdir -p "$TMP/ib4/old"
CL_SEES=1 inbox "$TMP/ib4"
check "inbox: only the old folder exists -> the rename note" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib4/old is now called $TMP/ib4/inbox"
CL_SEES=0 inbox "$TMP/ib4"
check "inbox: only the old folder, '\$U' sees nothing -> the rename note" "$TMP/inbox.out" \
  has "$TMP/inbox.out" "$TMP/ib4/old is now called $TMP/ib4/inbox"
# old AND new exist, '$U' cannot open the new one: the new folder's problem, not a rename (setup
# refuses to rename onto an existing folder) – G1 S-opus.4
mkdir -p "$TMP/ib4/inbox"
CL_SEES=0 inbox "$TMP/ib4"
check "inbox: old and new folder, '\$U' cannot open the new one -> 'not a folder ... can open', no rename note" "$TMP/inbox.out" eval \
  "has '$TMP/inbox.out' '$TMP/ib4/inbox is not a folder' && ! has '$TMP/inbox.out' 'is now called'"
CL_SEES=1 inbox "$TMP/ib4"
check "inbox: old and new folder, '\$U' can read the new one -> mounted" "$TMP/inbox.out" has "$TMP/inbox.out" "Inbox: $TMP/ib4/inbox (host)"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
