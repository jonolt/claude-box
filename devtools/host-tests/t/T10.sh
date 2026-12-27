#!/usr/bin/env bash
# T10 is done by hand (HOST-TESTS.md, T10). This script only makes the results folder, records the
# tree and prints the folder: save the test's files into it.
# Run: bash <reviewed copy>/devtools/host-tests/t/T10.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

ht_tree
ht_begin T10
echo "save this test's files into: $o"
ht_end
