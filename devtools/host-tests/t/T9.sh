#!/usr/bin/env bash
# T9 is done by hand (HOST-TESTS.md, T9). This script only makes the results folder, records the
# tree and prints the folder: save the test's files into it.
# Run: bash <reviewed copy>/devtools/host-tests/t/T9.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

HT_MANUAL=notes.txt       # RESULT: MANUAL (result in notes.txt) – Send sends the folder only once that file is written
ht_tree
ht_begin T9
echo "save this test's files into: $o"
echo "the result of T9 is your notes.txt in that folder (Send skips the folder until konsole-screen.txt and notes.txt exist and are not empty)"
ht_end
