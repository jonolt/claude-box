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
3. `bash /srv/claude-reviewed/claude-box/devtools/host-tests/t/<Tn>.sh` – from any folder, always with `bash`,
   as yourself (not with sudo). Compare the `HEAD:` line it prints first with the hash you noted in step 1.
   Do not switch the copy while a test runs (a switch is detected: `FAIL tree-switched`). Run all the tests
   you want this way (T11c: start AND check before any switch).
4. Send the results (`bash /srv/claude-reviewed/claude-box/devtools/host-tests/t/Send.sh`) – BEFORE step 5: until
   box/host-tests is merged, main has no `devtools/host-tests`, so after the switch back Send.sh is not there.
   After the merge Send also exists on main, but then it is main's Send (its result.txt records main's HEAD) –
   that is fine.
5. Back: `git -C /srv/claude-reviewed/claude-box -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch main`
   (`claude-box-review merge` refuses on a detached copy, claude-box-review:317-318). Every script reminds you
   in its last line (`when your tests are done: first Send (bash …/Send.sh), then switch back: …`; Send itself:
   `when every folder is sent: switch back: …`); only T11c start (when it passed) and a T11c check refused before it
   ran (needs; not after an earlier result) say instead `do NOT switch the reviewed copy until 'check' has run`.

**Short form (recommended):** put these two functions into your OWN `~/.bashrc` (never shipped or sourced from
the box). The caveats of step 1 apply unchanged:
```bash
cbr-test() { git -C /srv/claude-reviewed/claude-box -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch --detach "$1"; }
cbr-main() { git -C /srv/claude-reviewed/claude-box -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null switch main; }
```
Then: `cbr-test <full hash from claude-box-review log>`, run the tests, then Send, then `cbr-main`. A planned
`claude-box-review switch` subcommand (HANDOFF open point 26) will replace them.

**Rules (all scripts, `t/lib.sh`):** needs are checked first; a missing one prints `RESULT: FAIL (needs: …)`
and creates nothing. Context needs: run as yourself (not root), from the reviewed copy
`/srv/claude-reviewed/claude-box` (real path), with a detached HEAD (step 2; not for Send) and a clean tree (`git status
--porcelain` empty). At the end the tree's status, its HEAD and the sha256 of the script and lib.sh are checked
again (`FAIL tree-changed` / `tree-switched`); a script never writes into the tree. Each run writes a NEW folder
`~/host-results/<Tn>-<date>.XXXXXX`; `result.txt` starts with the folder and the HEAD, records the script and
lib.sh sha256, date, tree, detached, git status, bash version, and ends with exactly one `RESULT: PASS` or
`RESULT: FAIL (<steps>)` line. Files that name what is in your home (T7's listings) go into its `local-only/`
subfolder: Send never copies it, and the folder sha256 skips it. Nothing that existed before is written to. Each folder a test creates elsewhere
is removed with one guarded `rm -rf` (T6 also removes its one per-run image tag), only when every step passed
and result.txt was read back complete; otherwise a `left for you: <folder> (remove: <command>)` line names it.
If tee failed or result.txt does not end with the printed RESULT line (full disk), the terminal shows
`RESULT FILE INCOMPLETE – result.txt is not valid evidence` and the exit status is 1; result.txt then gets a
last line `INVALID: <reason>` (also when the scratch cleanup fails after the RESULT line), so Send skips it. After the RESULT line the
terminal (only) shows `removed: …`, `folder sha256: …` and the switch-back line. An interrupt
removes nothing. A part a script runs as root or as claude from a here-doc (`bash -s <<'ROOT'`, T3-T6, T11a, T11b)
is one `{ …; } </dev/null` group (no child can read the rest of the script from stdin) whose last output line is
`INNER-END`; without that line the frame prints `FAIL inner-cut-short`, whatever the part's exit status. Every
command a script runs through sudo (as root or `-u claude`) goes through lib.sh `ht_sudo`: sudo runs `/bin/sh`, which
sets setup's fixed `PATH=/usr/sbin:/usr/bin:/sbin:/bin` before it looks up the tool, so no tool name (nor any name
inside a root or claude here-doc) is found through your PATH – which sudo keeps on a host without `secure_path`
(Arch/CachyOS). Only the claude-box-setup lookup itself uses sudo's PATH (T11a, T11b; then checked with setup's
step-0 rule). Root never reads by path inside a folder you own. The `sudo …` commands printed for you use absolute
tool paths (`/usr/bin/rm`, `/usr/bin/cp`, …). Send
results with `t/Send.sh`. For a dry run outside the host only: `HT_TREE_OK=<path>`
accepts that one tree; result.txt then says `tree override` and the result does not count.

## Overview
| test | needs | re-run when |
|---|---|---|
| T1 setup record | date, uname, grep, id, sudo, findmnt; user claude | first run on a host; the host's OS, terminal or desktop changes |
| T2 reinstall chain under sudo | sudo (your password), `script` (util-linux) | sudo, coreutils or the distribution changes; start's printed reinstall line changes which tools it runs under sudo |
| T3 claude's user manager | sudo; user claude | podman or systemd trouble on the host |
| T4 `stat -L` on a /proc fd as root | sudo, stat | coreutils (GNU or uutils) changes |
| T5 does sudo pass fd 9 | sudo; user claude | sudo changes |
| T6 base-inputs hash, podman label | sudo; user claude; podman as claude with image localhost/claude-box:latest | coreutils or podman changes; setup changes `base_inputs_hash` or the `claude-box.base-inputs` label |
| T7 all suites on the host's bash | git, tar, tee with `-p`, find with `-printf`, sort, head, tr, wc; claude-box-review (box/base-only fetched at fb36913 and reviewed with `claude-box-review log` first: T7 runs its suites as you, without sudo, under `env -i`) | before every merge of setup/start changes (update the expected values first) |
| T8 recovery lines: parse + copy pipe | sudo, zsh, fish, timeout, head, mkfifo, sha256sum; the fixtures in lines/ | start's printed recovery lines change (regenerate the fixtures and hashes first); head, timeout or sudo changes |
| T9 normal screen after a session | Konsole; installed claude-box-start; a project | start's terminal-restore code changes; a start failed before the session came up |
| T10 first session in UXTerm | UXTerm; installed claude-box-start; a project | once per terminal type; start's terminal handling changes |
| T11a full setup run, labels | sudo; user claude; installed setup/start; podman as claude | right after installing a setup/start change |
| T11b serial revoke skips usb-dfu | T11a's needs; flock, timeout; an enabled USB (DFU) device and serial port (with its udev rule); no running --serial/--usb session | after installing a setup change that touches steps 6b/6c |
| T11c terminal closed during a base build | sudo; user claude; other users' processes visible (no /proc hidepid); installed setup; podman as claude | after installing a setup change that touches the run log or the base build |
| Send results | writable /srv/claude-work-inbox; setfacl | after tests, to send their folders |

All scripts also need git, sha256sum and the context above (How to run, Rules).
