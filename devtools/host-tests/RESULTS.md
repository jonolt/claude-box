# Host test results – last run per test and machine

One row per test × machine, the LAST run only. History: `git log -p RESULTS.md`. Rows are entered by Gibbs
from the raw files you send (t/Send.sh) and can be checked against the sha256 of their `result.txt`. No raw
result files, paths or uids are kept in git. Result updates travel with regular branches.

| test | machine | date | scripts commit | result | results folder | sha256 of result.txt | ref |
|---|---|---|---|---|---|---|---|
| T1 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | recorded* | raw: team/host/2026-12-26-ubuntu-A-host-setup.txt | not recorded | D-183 |
| T2 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | pass* | raw: team/host/2026-12-26-ubuntu-A-rt12.txt | not recorded | D-183 |
| T3 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-26 | not recorded (old pasted block) | recorded*: degraded, 409 units, only fluidsynth failed | raw: team/host/2026-12-26-ubuntu-A-units.txt | not recorded | D-183 |
| T4 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | pass* (0 775 / 0 600) | raw: team/host/2026-12-27-ubuntu-H1.txt | not recorded | D-200 |
| T5 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | recorded*: fd 9 NOT passed | raw: team/host/2026-12-27-ubuntu-H2.txt | not recorded | D-200 |
| T6 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | pass* (hash = box reference; label set; missing label = "") | raw: team/host/2026-12-27-ubuntu-H3.txt | not recorded | D-200 |
| T7 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block; suites at box/base-only 0797b11) | fail*: 6/7, setup-mock 211/5 (fixed on fb36913, not yet re-run on the host) | raw: team/host/2026-12-27-ubuntu-H4.txt | not recorded | D-201 |
| T8 | ubuntu-laptop (Ubuntu 26.04.1) | 2026-12-27 | not recorded (old pasted block) | pass*; fish rejects the `x=$(…)` lines (reinstall, move-aside) | raw: team/host/2026-12-27-ubuntu-H5.txt | not recorded | D-200 |

\* Old pasted blocks (before HT-1/HT-2): no results folder and no RESULT line; the result is the one recorded
at the time, unchanged.

Not yet run on any machine: T9 (D-161), T10 (D-127), T11a-c (need the install, D-197), Send. CachyOS: nothing
run yet (run after the merge, before installing there, D-184).
