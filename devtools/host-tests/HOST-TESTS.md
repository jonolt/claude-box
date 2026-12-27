# Host tests – claude-box
One section per test. **How to run, the rules and the overview table: README.md in this folder.** Every
`Run:` line below is run from your reviewed copy after the switch in README step 2; `$R` stands for
`/srv/claude-reviewed/claude-box`. Each run prints `results: <folder>` (a new `~/host-results/<Tn>-<date>.XXXXXX`);
`result.txt` in it ends with one RESULT line. Recorded results: RESULTS.md.

## T1 Setup record
- **Checks:** which host, kernel, shell, terminal and desktop the other results come from; claude's uid; the
  versions of the tools root runs (sha256sum, mv, install, mktemp, stat, chown, chmod, head, timeout, tee);
  `sudo -l` NOPASSWD/timestamp lines; the filesystems of /root and /etc/claude-box/plugins.
- **Needs:** date, uname, grep, id, sudo, findmnt; user claude.
- **Re-run when:** first run on a host; the host's OS, terminal or desktop changes
- **Run:** `bash $R/devtools/host-tests/t/T1.sh` (sudo may ask for your password once).
- **Expect:** kernel, `PRETTY_NAME=…`, the SHELL/TERM/LANG/SESSION line, Konsole and XTerm versions (or `not
  installed`), `claude uid: <n>`, one `root <tool>:` line per tool, two findmnt tables (or `no
  /etc/claude-box/plugins`), `RESULT: PASS`.
- **If not:** `FAIL (needs: user-claude)` = claude-box-setup has not run on this host yet. Other FAILs: send.
- **Leaves behind:** only the results folder.

## T2 Reinstall chain under sudo (sudo-rs, uutils)
- **Checks:** the tools start's printed reinstall line runs under sudo, in a new terminal (`script`):
  - a password prompt inside a pipe works; `sha256sum -c -` checks the copy;
  - `mv -f -T` refuses to replace a directory, replaces a symlink itself (not its target), works across
    filesystems;
  - the folder-guard commands (`stat -c %u`, `chmod`, `chown -h`) work.
- **Needs:** sudo (your password), `script` from util-linux.
- **Re-run when:** sudo, coreutils or the distribution changes; start's printed reinstall line changes which
  tools it runs under sudo
- **Run:** `bash $R/devtools/host-tests/t/T2.sh`
- **Expect:** prompt 1 at `sudo -v` (skipped if sudo has a cached timestamp for the new terminal), then
  exactly ONE prompt, in run 2. `created:` with three folders (/root, /dev/shm, /var/tmp); run 1 and run 2 each
  `…: OK`, `hi`, `runN rc=0`; `mvT-onto-dir rc=<non-zero>`; `d contents (want empty): []`;
  `mvT-onto-symlink rc=0` with `lnk` a regular file (or a non-zero rc); `mvT-cross-fs rc=0`; `guard-forms ok`;
  `cleanup ok`; `T2-INNER: PASS`; `RESULT: PASS`.
- **If not:** `WARN: sudo needs no password` = a NOPASSWD rule or a timestamp `sudo -k` does not clear; run 2
  then tests no prompt (`FAIL run2-no-prompt`). Any FAIL: the three folders stay, `left for you:` lines give
  the remove commands. Send.
- **Leaves behind:** the results folder (`result.txt` = summary, `t2-run.txt` = full output of the test part,
  `inner-status.txt`); on FAIL or interrupt also the three test folders.

## T3 claude's user manager and unit count
- **Checks:** claude's systemd user manager is reachable from your session (podman as claude depends on it).
- **Needs:** sudo; user claude.
- **Re-run when:** podman or systemd trouble on the host
- **Run:** `bash $R/devtools/host-tests/t/T3.sh`
- **Expect:** `claude uid=<n>`, `state: running` (or `degraded` with a few failed units listed), `units: <a few
  hundred>`, `RESULT: PASS`.
- **If not:** `FAIL manager-state` or `FAIL unit-count` = not reachable: check `loginctl show-user claude -p
  Linger`, re-run `sudo claude-box-setup`. Send.
- **Leaves behind:** only the results folder.

## T4 `stat -L` on a /proc fd, as root
- **Checks:** root's `stat -L -c '%u %a'` on `/proc/self/fd/N` reports the opened file's owner and mode, not the
  link's (claude-box-setup relies on it).
- **Needs:** sudo, stat.
- **Re-run when:** coreutils (GNU or uutils) changes
- **Run:** `bash $R/devtools/host-tests/t/T4.sh`
- **Expect:** `var/log fd: 0 775`, `root 0600 file fd: 0 600`, the stat version, `removed (root): /root/ht-T4.…`,
  `RESULT: PASS`.
- **If not:** other values = this stat follows the link differently: send; do not change setup before the
  team has looked.
- **Leaves behind:** the results folder; on FAIL also `/root/ht-T4.XXXXXX` (named in `left for you:`).

## T5 Does sudo pass an open fd 9 to a child?
- **Checks:** whether `sudo -u claude` hands the caller's open fd 9 to the command (setup closes it for
  children anyway, `9>&-`; this records whether that is needed).
- **Needs:** sudo; user claude.
- **Re-run when:** sudo changes
- **Run:** `bash $R/devtools/host-tests/t/T5.sh`
- **Expect:** the `ls -l /proc/self/fd` listing (fds 0-3 only), `fd 9 passed: no`, `removed (root): …`,
  `RESULT: PASS`.
- **If not:** `FAIL fd9-passed`: not a claude-box defect (setup closes fd 9); send. `FAIL ls-as-claude` = sudo
  -u claude failed.
- **Leaves behind:** the results folder; on FAIL also `/root/ht-T5.XXXXXX`.

## T6 Base-inputs hash pipeline and podman label
- **Checks:** (1) root's find/sort/sha256sum pipeline of setup's base-inputs hash gives the sandbox's hash;
  (2) podman sets a label from `--build-arg` and reads a missing label as empty.
- **Needs:** sudo; user claude; podman as claude with image localhost/claude-box:latest.
- **Re-run when:** coreutils or podman changes; setup changes `base_inputs_hash` or the `claude-box.base-inputs`
  label
- **Run:** `bash $R/devtools/host-tests/t/T6.sh`
- **Expect:** three lines `<hash>  ./s/z`, `./x`, `./y`; `hash:` = `expected:` (c2628687…ba69); `label set:
  [xyz]`; `label absent: []` (`[<no value>]`: note it); `removed image tag: localhost/ht-t6:<run>`; both scratch
  folders removed; `RESULT: PASS`.
- **If not:** another hash = the pipeline differs here (send before any setup run); label FAILs = podman
  differs. Nothing is removed; `left for you` lines give the commands.
- **Leaves behind:** the results folder; on FAIL also `/tmp/ht-T6.XXXXXX` (yours), `/tmp/ht-T6c.XXXXXX`
  (claude's) and the tag `localhost/ht-t6:<run>`. The tag carries the run's folder name, so removing it never
  touches an older image.

## T7 All test suites on the host's bash
- **Checks:** the seven mock suites of box/base-only fb36913 pass on the host's bash and tools with the
  sandbox's PASS counts, and bash reports a process substitution's exit status (`wait $!`).
- **Needs:** git, tar, tee with `-p`; claude-box-review: first `claude-box-review fetch claude-box
  box/base-only` (it must be at fb36913e80b89dc3e283d760459f11b7541b7e34).
- **Re-run when:** before every merge of setup/start changes (update the expected values first)
- **Run:** `bash $R/devtools/host-tests/t/T7.sh` (several minutes).
- **Expect:** `rev: fb36913e…`, then per suite `rc=0 PASS=<n> (want <n>) FAIL=0` (esp-idf-plugin 96, exit 50,
  inbox 15, plugin 737, serial 118, setup 219, warn 62), `tee wait rc=0`, `removed: /tmp/ht-T7.…`,
  `RESULT: PASS`.
- **If not:** `FAIL (needs: box/base-only-at-…(found:…))` = not fetched, or the branch moved on (then the
  expected values must be updated first; ask the team). A suite FAIL: its output is `<results>/<suite>.out`;
  send. `tee wait rc=127` = bash cannot tell (setup then reports INCOMPLETE).
- **Leaves behind:** the results folder (`result.txt`, one `<suite>.out` per suite); on FAIL also
  `/tmp/ht-T7.XXXXXX` (an extracted copy of fb36913 and one TMPDIR per suite). The suites run in that copy
  with their TMPDIR inside it; NOT verified: that they write nothing outside their TMPDIR and copy (BO-14
  measured only that each TMPDIR is empty afterwards).

## T8 Printed recovery lines: parse only – never run – and the copy pipe
- **Checks:** (1) start's printed recovery lines (`lines/*.parse-only` of this tree) parse in bash and zsh, and
  fish rejects the two with `x=$(…)`; they are only parsed (`-n`). (2) The reinstall copy pipe copies a normal
  file and refuses an over-size file, a symlink to /dev/zero and a FIFO, on test files in a scratch folder.
- **Needs:** sudo, zsh, fish, timeout, head, mkfifo, sha256sum; the fixtures with the sha256 in T8.sh
  (lines/README.md).
- **Re-run when:** start's printed recovery lines change (regenerate the fixtures and hashes first); head,
  timeout or sudo changes
- **Run:** `bash $R/devtools/host-tests/t/T8.sh`
- **Expect:** `fixture hashes OK`; 9 parse lines `rc=<n> (want <n>)` (bash, zsh 0 on all; fish 127 on
  reinstall and move-aside, 0 on cleanup); root's head/timeout versions, `root sh: …`, `root dir: 700 root`;
  `good: COPY OK`, `big`, `zero`, `fifo`: `not installed` (zero and fifo at 0 s); `removed: /tmp/ht-T8.…`;
  `RESULT: PASS`.
- **If not:** `FAIL (needs: zsh)` / `fish`: install the shell (a missing fish would look like its expected
  rc 127). `FAIL (needs: fixtures-…)`: this commit's fixtures differ from T8.sh. Other FAILs: send.
- **Leaves behind:** the results folder; on FAIL also `/tmp/ht-T8.XXXXXX` (root-owned files inside; `rm -rf`
  as you removes them, the folder is yours).

## T9 Normal screen after a session (Konsole)
- **Checks:** after a session ends, the terminal shows again what was on screen before it, and is usable.
- **Needs:** Konsole; installed claude-box-start; a project.
- **Re-run when:** start's terminal-restore code changes; a start failed before the session came up
- **Run:** `bash $R/devtools/host-tests/t/T9.sh` (makes the results folder), then by hand: (1) in Konsole
  `echo BEFORE-SESSION; date`; (2) `claude-box-start <project>`; (3) `/exit`, note the "Session ended: exit …"
  line; (4) right away: File -> Save Output As… -> `<folder>/konsole-screen.txt`; (5) yes/no for each Expect
  item into `<folder>/notes.txt` (a new file).
- **Expect:** konsole-screen.txt has the BEFORE-SESSION output and the "Session ended" line; the prompt works,
  the mouse prints no escape garbage, the cursor is visible.
- **If not:** note what failed; `reset` restores the terminal. Send.
- **Leaves behind:** only the results folder.

## T10 First session in UXTerm
- **Checks:** a session works in UXTerm: typing, resizing, Ctrl-C, the sandbox, the restore at the end.
- **Needs:** UXTerm (xterm package); installed claude-box-start; a project.
- **Re-run when:** once per terminal type; start's terminal handling changes
- **Run:** in `uxterm -sl 100000`: `bash $R/devtools/host-tests/t/T10.sh`; then `tput smcup; echo ALT-X; sleep 2;
  tput rmcup`; start a session with your usual command; check and note yes/no:
  1. typing (ä ö ü ß), Backspace, arrows, history;
  2. resize while Claude Code shows something: it reflows, no garbage;
  3. Ctrl-C once during an answer: it interrupts, the session stays;
  4. ask Claude to run `cat /proc/1/comm` (expect `podman-init`) and to read a file in `/inbox`;
  5. `/exit`: "Session ended: exit 0", the earlier output is back, wheel scrolls, clicks print nothing, cursor
     visible, no `reset` needed;
  6. the `tput smcup …` line again: ALT-X vanishes after 2 s and the earlier text returns (both times);
  7. `history | grep claude-box-start | tail -2 | (set -C; cat > "<folder>/start-command.txt")`.
  Answers into `<folder>/uxterm-check.txt` (a new file).
- **Expect:** yes for 1-6, start-command.txt written.
- **If not:** note what failed. Send.
- **Leaves behind:** only the results folder.

## T11 After installing a setup/start change
All parts need claude-box-setup and claude-box-start installed from the commit under test (T11a records
their sha256), user claude, sudo.

### T11a Full setup run and the base-inputs labels
- **Checks:** a full setup run after the install; the base image and each plugin image carry the same
  `claude-box.base-inputs` label (64 hex).
- **Needs:** sudo; user claude; installed setup/start; podman as claude.
- **Re-run when:** right after installing a setup/start change
- **Run:** `bash $R/devtools/host-tests/t/T11a.sh` (runs `sudo claude-box-setup`; the first run after an install
  rebuilds the plugin images). Afterwards start each project once and `/exit`.
- **Expect:** the sha256 of both installed scripts, `setup rc=0`, one `label <image>: <64 hex>` line per
  claude-box image (at least 2), `labels equal`, `RESULT: PASS`; every project starts.
- **If not:** send; nothing is removed.
- **Leaves behind:** the results folder; setup's own run log in /var/log/claude-box/.

### T11b Revoking the serial port does not read the USB (DFU) file
- **Checks:** `sudo claude-box-setup --usb-serial off` removes the serial enablement and does not read
  /etc/claude-box/usb-dfu even when it is broken: setup prints `6b ✓ USB: not changed (this run only removes the
  serial enablement; /etc/claude-box/usb-dfu not read)` and `6c ✓ serial: no enablement (rule and
  /etc/claude-box/usb-serial removed)` (setup fb36913 lines 2567, 2840), rc 0.
- **Needs:** T11a's needs; an enabled USB (DFU) device (`/etc/claude-box/usb-dfu`) and serial port
  (`/etc/claude-box/usb-serial`, every entry in setup's `VID:PID[:SERIAL]` form).
- **Re-run when:** after installing a setup change that touches steps 6b/6c
- **Run:** `bash $R/devtools/host-tests/t/T11b.sh`. As root it checks each serial entry against setup's format
  (refuses otherwise, nothing changed), backs up usb-dfu into a new `/root/ht-T11.XXXXXX` and checks the hash,
  writes the restore command into `<folder>/RESTORE.txt`, breaks usb-dfu, runs `--usb-serial off`, restores and
  compares the hash. A hangup (closed terminal), Ctrl-C or TERM restores at once and notes it in RESTORE.txt.
- **Expect:** the serial entries, `backup sha256: …`, `RESTORE COMMAND …`, `re-enable serial (after the test):
  sudo claude-box-setup --usb-serial …`, setup's 6b and 6c lines, `setup rc=0`, `restored sha256:` = backup,
  `removed (root): /root/ht-T11.…`, `RESULT: PASS`. Then run the printed re-enable command.
- **If not:** RESTORE.txt says what happened; if its last line is not "restored …", run its `restore:` command
  and compare the sha256. The backup folder is kept on any FAIL or signal (`left for you:`).
- **Leaves behind:** the results folder (with RESTORE.txt); serial enablement removed (by design – re-enable
  it); on FAIL or signal also `/root/ht-T11.XXXXXX`.

### T11c Closing the terminal during a base build
- **Checks:** a setup run cut off by a closed terminal ends its run log with setup's end line (`<time>
  claude-box-setup end, <n> s, ABORT <rc>`, optionally `– INCOMPLETE: …`; setup fb36913 lines 1457-1459;
  a hangup exits 130, lines 105-106) and leaves no `:new`/`-new-` build images.
- **Needs:** sudo, ps; user claude; installed setup; podman as claude.
- **Re-run when:** after installing a setup change that touches the run log or the base build
- **Run:** (1) `bash $R/devtools/host-tests/t/T11c.sh start` (records the existing run logs, prints the folder);
  (2) in a SECOND terminal `sudo claude-box-setup --base-only`; once the "image … built" lines start, close
  that window; (3) back in the first: `bash $R/devtools/host-tests/t/T11c.sh check <folder>`. Check waits until
  no claude-box-setup process is left (at most 300 s).
- **Expect:** `new run logs: 1 setup-….log`, its first line with `options: --base-only`, `end line: ABORT 130`
  (possibly `(with INCOMPLETE)`), `new images: none`, `RESULT: PASS`.
- **If not:** `FAIL no-new-run-log` / `more-than-one-new-run-log`, `last-line-not-an-end-line`,
  `run-not-cut-off-ended-done` (the window was closed too late), `setup-still-running-after-300s`,
  `podman-query`, `new-images-left` (do not remove them by hand before the team has looked). Send.
- **Leaves behind:** only the results folder (`start.txt`, `logs-before.txt`, `result.txt`) and setup's run log.

## Send results
- **Checks:** nothing; copies each folder under ~/host-results into /srv/claude-work-inbox under its own name,
  readable for claude. Never overwrites or removes anything in the inbox.
- **Needs:** /srv/claude-work-inbox writable by you; setfacl.
- **Re-run when:** after tests, to send their folders
- **Run:** `bash $R/devtools/host-tests/t/Send.sh`. Each new folder is copied into `.partial-<name>`, given
  `setfacl -R -m u:claude:rX`, compared (file list and sizes) and only then renamed to `<name>`.
- **Expect:** `sent: …` per new folder, `already in the inbox: …` for folders sent before (same files and
  sizes), `RESULT: PASS`.
- **If not:** `FAIL partial copy in the inbox` (an earlier send was cut off) or `FAIL in the inbox but different`:
  the printed lines say what to check and remove yourself; then run Send again.
- **Leaves behind:** the copies in the inbox and this run's own results folder (sent by the next Send).
