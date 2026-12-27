# Host test results – last run per test and machine

One row per test × machine, the LAST run only. History: `git log -p RESULTS.md`. Rows are entered by Gibbs
from the raw folders you send (t/Send.sh). No raw result files, paths or uids are kept in git. Result updates
travel with regular branches.

- **scripts commit:** the HEAD in result.txt (the host-tests scripts that ran).
- **tested subject:** what the test checked – T7: the base-only rev whose suites ran; T8: the fixture set
  (lines/ sha256 as in T8.sh) and the start rev it mirrors; T11a: the installed setup/start (their sha256 as
  T11a prints them); T11b: the setup sha256 on its `setup: <path> sha256 <hash>` line (the file both root runs
  used); T11c: setup's own sha256 in the first line of its run log; all others: `host`.
- **folder sha256:** over every file in the results folder that Send sends, i.e. all but the `local-only/`
  subfolder (T7's listings of the user's home, /tmp, …, which stay on the host): `cd <folder> && find . -path
  ./local-only -prune -o -type f -exec sha256sum -- {} + | LC_ALL=C sort | sha256sum`. The value recorded is the one **Send prints** (`sent:` / `already in the
  inbox:`), which is also the inbox copy's; the script's own last line can be older (T9/T10 notes, T11c check
  folders are added later).
- **result:** from the RESULT line of result.txt; for T11c the row lists the result of EVERY `check-<n>`
  (`check-1: FAIL (list-logs); check-2: PASS`; an attempt without a full RESULT line at the end as `no result`,
  or, when it has a complete `FAIL <reason>` line with a result reason, with the script's words: `FAIL (<reason>;
  no RESULT line: cut off after it)` or `FAIL (<reason>; no complete RESULT line at the end: INVALID or cut off
  after it)`), and its result is the first one that is a result (PASS, a FAIL with a result reason, or such a
  cut-off FAIL: HOST-TESTS.md T11c); for T9 and T10
  (`RESULT: MANUAL (result in <notes file>)`) from the notes file (notes.txt, uxterm-check.txt), not result.txt.
- A FAIL row keeps a pointer `last PASS: <date>, <folder sha256>` when an earlier PASS exists.

| test | machine | date | scripts commit | tested subject | result | results folder | folder sha256 | ref |
|---|---|---|---|---|---|---|---|---|
| T1 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | host | recorded* | raw: team/host/2026-12-26-ubuntu-A-host-setup.txt | not recorded | D-183 |
| T2 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | host | pass* | raw: team/host/2026-12-26-ubuntu-A-rt12.txt | not recorded | D-183 |
| T3 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | host | recorded*: degraded, 409 units, only fluidsynth failed | raw: team/host/2026-12-26-ubuntu-A-units.txt | not recorded | D-183 |
| T4 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | host | pass* (0 775 / 0 600) | raw: team/host/2026-12-27-ubuntu-H1.txt | not recorded | D-200 |
| T5 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | host | recorded*: fd 9 NOT passed | raw: team/host/2026-12-27-ubuntu-H2.txt | not recorded | D-200 |
| T6 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | host | pass* (hash = box reference; label set; missing label = "") | raw: team/host/2026-12-27-ubuntu-H3.txt | not recorded | D-200 |
| T7 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block; suites at box/base-only 0797b11) | base-only 0797b11 (suites) | fail*: 6/7, setup-mock 211/5 (fixed on fb36913, not yet re-run on the host); last PASS: none recorded | raw: team/host/2026-12-27-ubuntu-H4.txt | not recorded | D-201 |
| T8 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | fixture set not recorded (old pasted block); start at base-only 0797b11 | pass*; fish rejects the `x=$(…)` lines (reinstall, move-aside) | raw: team/host/2026-12-27-ubuntu-H5.txt | not recorded | D-200 |

\* Old pasted blocks (before HT-1/HT-2): no results folder and no RESULT line; the result is the one recorded
at the time, unchanged.

Not yet run on any machine: T9 (D-161), T10 (D-127), T11a-c (need the install, D-197), Send. CachyOS: nothing
run yet (run after the merge, before installing there, D-184).
