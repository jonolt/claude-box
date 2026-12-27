# devtools/host-tests – tests that must run on a real host

Checks of claude-box that need the host (root, podman as claude, real terminals). One script per test; run
them only from your REVIEWED copy, after `claude-box-review log`, like any other script you install.

| path | what |
|---|---|
| `t/<Tn>.sh`, `t/Send.sh` | one script per test; run with `bash` |
| `t/lib.sh` | shared frame (needs check, results folder, record, guarded cleanup, RESULT line); read it once |
| `lines/*.parse-only` | start's printed recovery lines; only T8 parses them; never run them (`lines/README.md`) |
| `HOST-TESTS.md` | per test: Checks / Needs / Re-run when / Run / Expect / If not / Leaves behind |
| `RESULTS.md` | results recorded so far |

## How to run
0. `git -C /srv/claude-reviewed/claude-box status --porcelain` must print nothing.
1. `claude-box-review fetch claude-box box/host-tests`, then `claude-box-review log claude-box box/host-tests`.
   Review it; note the full hash at its end. If `log` lists sensitive files at its very top (`.gitattributes`,
   `.lfsconfig`, hook folders …), do not switch to that commit – ask first. Why: a `.gitattributes` in the
   branch can start a filter defined in your own git config while git writes the files during the switch;
   the `-c` options in step 2 do not stop that (claude-box-review:74, :329-334).
2. `git -C /srv/claude-reviewed/claude-box -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch --detach <hash>`
3. `bash /srv/claude-reviewed/claude-box/devtools/host-tests/t/<Tn>.sh` – from any folder, always with `bash`.
   Do not switch the copy while a test runs.
4. Back: `git -C /srv/claude-reviewed/claude-box switch main` (`claude-box-review merge` refuses on a detached
   copy, claude-box-review:317-318).

**Short form (recommended):** put these two functions into your OWN `~/.bashrc` (never shipped or sourced from
the box). The caveats of step 1 apply unchanged:
```bash
cbr-test() { git -C /srv/claude-reviewed/claude-box -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch --detach "$1"; }
cbr-main() { git -C /srv/claude-reviewed/claude-box switch main; }
```
Then: `cbr-test <full hash from claude-box-review log>`, run the test, `cbr-main`. A planned
`claude-box-review switch` subcommand (HANDOFF open point 26) will replace them.

**Rules (all scripts, `t/lib.sh`):** needs are checked first; a missing one prints `RESULT: FAIL (needs: …)`
and creates nothing. The tree must be clean (`git status --porcelain` empty) and is checked again at the end;
a script never writes into it. Each run writes a NEW folder `~/host-results/<Tn>-<date>.XXXXXX`; `result.txt`
records date, the tree's HEAD, git status, detached or not, bash version, and ends with exactly one
`RESULT: PASS` or `RESULT: FAIL (<steps>)` line. Nothing that existed before is written to. Each folder a test
creates elsewhere is removed with one guarded `rm -rf` (T6 also removes its one per-run image tag), only when
every step passed; otherwise a
`left for you: <folder> (remove: <command>)` line names it. An interrupt removes nothing. Send results with
`t/Send.sh`.

## Overview
| test | needs | re-run when |
|---|---|---|
| T1 setup record | date, uname, grep, id, sudo, findmnt; user claude | first run on a host; the host's OS, terminal or desktop changes |
| T2 reinstall chain under sudo | sudo (your password), `script` (util-linux) | sudo, coreutils or the distribution changes; start's printed reinstall line changes which tools it runs under sudo |
| T3 claude's user manager | sudo; user claude | podman or systemd trouble on the host |
| T4 `stat -L` on a /proc fd as root | sudo, stat | coreutils (GNU or uutils) changes |
| T5 does sudo pass fd 9 | sudo; user claude | sudo changes |
| T6 base-inputs hash, podman label | sudo; user claude; podman as claude with image localhost/claude-box:latest | coreutils or podman changes; setup changes `base_inputs_hash` or the `claude-box.base-inputs` label |
| T7 all suites on the host's bash | git, tar, tee with `-p`; claude-box-review (box/base-only fetched at fb36913) | before every merge of setup/start changes (update the expected values first) |
| T8 recovery lines: parse + copy pipe | sudo, zsh, fish, timeout, head, mkfifo, sha256sum; the fixtures in lines/ | start's printed recovery lines change (regenerate the fixtures and hashes first); head, timeout or sudo changes |
| T9 normal screen after a session | Konsole; installed claude-box-start; a project | start's terminal-restore code changes; a start failed before the session came up |
| T10 first session in UXTerm | UXTerm; installed claude-box-start; a project | once per terminal type; start's terminal handling changes |
| T11a full setup run, labels | sudo; user claude; installed setup/start; podman as claude | right after installing a setup/start change |
| T11b serial revoke skips usb-dfu | T11a's needs; an enabled USB (DFU) device and serial port | after installing a setup change that touches steps 6b/6c |
| T11c terminal closed during a base build | sudo, ps; user claude; installed setup; podman as claude | after installing a setup change that touches the run log or the base build |
| Send results | writable /srv/claude-work-inbox; setfacl | after tests, to send their folders |

All scripts also need git and a clean reviewed copy (How to run).
