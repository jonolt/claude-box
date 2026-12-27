# Host tests – claude-box
One section per test. **How to run, the rules and the overview table: README.md in this folder.** Every
`Run:` line below is run from your reviewed copy after the switch in README step 2; `$R` stands for
`/srv/claude-reviewed/claude-box`. Each run prints `results: <folder>` (a new `~/host-results/<Tn>-<date>.XXXXXX`)
and `HEAD: <hash>` (compare it with the hash from `claude-box-review log`); `result.txt` in it ends with one
RESULT line; the terminal then shows `folder sha256: …` and `when your tests are done: first Send (bash …/Send.sh),
then switch back: …` (order: run the tests, then Send, then switch back). Recorded results: RESULTS.md.

## T1 Setup record
- **Checks:** which host, kernel, shell, terminal and desktop the other results come from; claude's uid; the
  versions of the tools root runs (sha256sum, mv, install, mktemp, stat, chown, chmod, head, timeout, tee);
  `sudo -l` NOPASSWD/timestamp lines; the filesystems of /root and /etc/claude-box/plugins.
- **Needs:** date, uname, grep, id, sudo, findmnt; user claude.
- **Re-run when:** first run on a host; the host's OS, terminal or desktop changes
- **Run:** `bash $R/devtools/host-tests/t/T1.sh` (sudo may ask for your password once).
- **Expect:** kernel, `PRETTY_NAME=…`, the SHELL/TERM/LANG/SESSION line, Konsole and XTerm versions (or `not
  installed`), `claude uid: <n>`, `root PATH under sudo: …` (sudo's PATH: its secure_path, or yours if it has none),
  one `root <tool>:` line per tool (run with the fixed PATH of ht_sudo; the names are only looked up in sudo's PATH,
  never run from it), two findmnt tables (or `no /etc/claude-box/plugins`), `RESULT: PASS`. A `NOTE root <tool>:
  sudo's own PATH finds …` line means a bare-name `sudo <tool>` (as in start's printed lines) would run another
  file than /usr/bin's: send it (no FAIL).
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
  the remove commands. Interrupted (e.g. Ctrl-C at a prompt; `test part: no status`): the summary also prints the
  `created:` line of t2-run.txt with the folders that may be left (`sudo rm -rf -- <each>` after a look). Send.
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
  link's (claude-box-setup relies on it): the fd result must equal `stat` by path of the same file (/var/log,
  whatever its mode on this distribution, and a new root 0600 file).
- **Needs:** sudo, stat.
- **Re-run when:** coreutils (GNU or uutils) changes
- **Run:** `bash $R/devtools/host-tests/t/T4.sh`
- **Expect:** `var/log fd: <uid> <mode>   by path: <the same>` (Ubuntu: `0 775`; elsewhere often `0 755`), `root
  0600 file fd: 0 600   by path: 0 600`, the stat version, `INNER-END`, `removed (root): /root/ht-T4.…`, `RESULT:
  PASS`.
- **If not:** `FAIL var-log-fd` / `file-fd` = the fd result differs from the path's: this stat follows the link
  differently: send; do not change setup before the team has looked.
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
- **Checks:** (1) root's find/sort/sha256sum pipeline of setup's base-inputs hash gives the sandbox's hash (root
  makes the three test files itself in its own new `/root/ht-T6.XXXXXX` and hashes them there – it never reads by
  path in a folder you own);
  (2) podman sets a label from `--build-arg` and reads a missing label as empty.
- **Needs:** sudo; user claude; podman as claude with image localhost/claude-box:latest.
- **Re-run when:** coreutils or podman changes; setup changes `base_inputs_hash` or the `claude-box.base-inputs`
  label
- **Run:** `bash $R/devtools/host-tests/t/T6.sh`
- **Expect:** `created (root): /root/ht-T6.XXXXXX`, three lines `<hash>  ./s/z`, `./x`, `./y`, `removed (root): …`;
  `hash:` = `expected:` (c2628687…ba69); `label set: [xyz]`; `label absent: []` (`[<no value>]`: note it);
  `removed image tag: localhost/ht-t6:<run>`; claude's folder removed; `RESULT: PASS`.
- **If not:** another hash = the pipeline differs here (send before any setup run); label FAILs = podman
  differs. Nothing is removed; `left for you` lines give the commands.
- **Leaves behind:** the results folder; on FAIL also `/root/ht-T6.XXXXXX` (root's), `/tmp/ht-T6c.XXXXXX`
  (claude's) and the tag `localhost/ht-t6:<run>`. The tag carries the run's folder name, so removing it never
  touches an older image.

## T7 All test suites on the host's bash
- **Checks:** the seven mock suites of box/base-only fb36913 pass on the host's bash and tools with the
  sandbox's PASS counts, and bash reports a process substitution's exit status (`wait $!`).
- **Needs:** git, tar, tee with `-p`, find with `-printf`, sort, head, tr, wc; claude-box-review: first
  `claude-box-review fetch claude-box box/base-only` (it must be at fb36913e80b89dc3e283d760459f11b7541b7e34),
  then `claude-box-review log claude-box box/base-only` and review it: T7 runs that commit's `tests/*-mock.sh` as
  you, BEFORE its merge (so it cannot require an ancestor of main); it prints the tested commit
  (`tested commit: fb36913e…`). T7 runs no sudo: it only clears your sudo timestamp (`sudo -k`) right before the
  suites and checks that `sudo -n true` then fails.
- **Re-run when:** before every merge of setup/start changes (update the expected values first)
- **Run:** `bash $R/devtools/host-tests/t/T7.sh` (several minutes). Close other terminals and programs while T7
  runs; run no other test at the same time. Each suite runs in an extracted copy in
  `/tmp/ht-T7.XXXXXX` under `env -i` with only its own HOME, XDG_CONFIG_HOME, XDG_CACHE_HOME, XDG_DATA_HOME,
  XDG_STATE_HOME, XDG_RUNTIME_DIR and TMPDIR inside that folder, PATH=/usr/sbin:/usr/bin:/sbin:/bin (setup's own
  fixed PATH, no ~ entries), and your LANG and TERM; stdin is /dev/null. So its writes land there by design, and
  no SSH_AUTH_SOCK, DBUS_SESSION_BUS_ADDRESS, DISPLAY, WAYLAND_DISPLAY or GPG agent of your session reaches it
  (no `.gitconfig` is needed there: the suites passed that way in the sandbox).
- **Expect:** `rev: fb36913e…`, `tested commit: fb36913e…`, `listed before: …` per place, `sudo: timestamp cleared
  (sudo -k); sudo -n true fails` (or `sudo: not installed`), the `suite environment:` line, then per suite `rc=0 PASS=<n> (want <n>) FAIL=0`
  (esp-idf-plugin 96, exit 50, inbox 15, plugin 737, serial 118, setup 219, warn 62), `tee wait rc=0`, maybe
  `notes (no FAIL): …`, `writes outside checked: …`, `RESULT: PASS`, then `removed: /tmp/ht-T7.…`.
- **If not:** `FAIL (needs: box/base-only-at-…(found:…))` = not fetched, or the branch moved on (then the
  expected values must be updated first; ask the team). `FAIL sudo-without-password`: `sudo -n true` still works
  after `sudo -k` (a NOPASSWD rule) – the suites are not run; send. A suite FAIL: its output is `<results>/<suite>.out`;
  send. `tee wait rc=127` = bash cannot tell (setup then reports INCOMPLETE). `FAIL writes-outside`: the
  `changed outside: new|removed|changed: <path>` lines (all in `outside-changes.txt`) name what changed
  outside the desktop places during the run – a suite, or another program; send, the team decides which.
  `FAIL find-<place>-<before|after>`: find failed (its errors: `local-only/find-errors.txt`; e.g. a folder in ~ you
  cannot read, or a find without `-printf`). `FAIL listing-empty-…`: the ~ listing has no line.
- **What the writes-outside check covers, and what not:** a before/after listing (files: type, size, mtime,
  owner uid, name; folders: type, mtime, owner uid, name; `local-only/before-*.txt`, `local-only/after-*.txt` in
  the results folder: they name everything in your home to depth 2, so they stay on the host – Send never copies
  `local-only/`)
  of ~ (depth 2, without this results folder), /tmp, /var/tmp, /dev/shm and $XDG_RUNTIME_DIR (depth 1,
  without the scratch). Not seen: a change deeper than that depth that adds, removes or renames nothing at the
  listed depth – e.g. a file at ~/a/b/c edited in place. Desktop noise is noted, not failed (`note: changed
  outside …` lines in `outside-notes.txt`): changes under ~/.cache, ~/.config, ~/.local, ~/.mozilla, ~/.var,
  ~/snap or in $XDG_RUNTIME_DIR (/run/user/<uid>); changes of the ~ depth-1 names ~/.*_history (e.g.
  ~/.bash_history when another terminal closes), ~/.lesshst, ~/.viminfo, ~/.xsession-errors*, ~/.Xauthority,
  ~/.ICEauthority; a folder whose only change is its mtime; and in /tmp, /var/tmp, /dev/shm a new, removed or
  changed entry owned by another uid than yours (`note: changed outside (owner uid <n>, not yours <uid>)`:
  the suites run as you, so they cannot make it); and in /tmp and /dev/shm an entry of yours with one of these
  browser runtime names (`note: changed outside (browser runtime name)`; names from memory, not checked on the
  hosts): /dev/shm/org.mozilla.ipc.* (Firefox), /dev/shm/.org.chromium.* (Chromium), /dev/shm/.com.google.Chrome.*
  (Chrome), /tmp/.org.chromium.*, /tmp/.com.google.Chrome.*, /tmp/mozilla_* (Firefox), /tmp/Temp-<uuid> (Firefox
  sandbox, `Temp-` + 8-4-4-4-12 characters). So a suite writing to any of these is not caught either (no suite of
  fb36913 uses such a name). Anything else new, removed or changed – in /tmp, /var/tmp, /dev/shm anything else
  owned by you – = FAIL writes-outside (e.g. another program of yours that adds files in /tmp or /dev/shm during
  the run: close it).
- **Leaves behind:** the results folder (`result.txt`, one `<suite>.out` per suite, `outside-notes.txt` /
  `outside-changes.txt` if any – these are what Send sends –, and `local-only/` with the listings and
  `find-errors.txt`, which Send does not send; look into them on the host, or paste a part yourself if the team
  asks); on FAIL also `/tmp/ht-T7.XXXXXX`
  (an extracted copy of fb36913 and one HOME and TMPDIR per suite).

## T8 Printed recovery lines: parse only – never run – and the copy pipe
- **Checks:** (1) start's printed recovery lines (`lines/*.parse-only` of this tree) parse in bash and zsh, and
  fish rejects the two with `x=$(…)`; they are only parsed (`-n`). (2) The reinstall copy pipe copies a normal
  file and refuses an over-size file, a symlink to /dev/zero and a FIFO, on test files in a scratch folder
  (sources); the root-owned targets are made in root's own new `/root/ht-T8.XXXXXX` (root never writes by path
  into a folder you own).
- **Needs:** sudo, zsh, fish, timeout, head, mkfifo, sha256sum; the fixtures with the sha256 in T8.sh
  (lines/README.md).
- **Re-run when:** start's printed recovery lines change (regenerate the fixtures and hashes first); head,
  timeout or sudo changes
- **Run:** `bash $R/devtools/host-tests/t/T8.sh`
- **Expect:** `fixture hashes OK`; 9 parse lines `rc=<n> (want <n>)` (bash, zsh 0 on all; fish 127 on
  reinstall and move-aside, 0 on cleanup); root's head/timeout versions, `root sh: …`, `root dir: 0 <mode> root`
  and `root dir: owner uid 0, not writable for group or others` (the property start's reinstall line relies on;
  700 on Ubuntu, 750 is fine too);
  `created (root): /root/ht-T8.…`, `good: COPY OK`, `big`, `zero`, `fifo`: `not installed` (zero and fifo at 0 s);
  `removed (root): /root/ht-T8.…`; `RESULT: PASS`, `removed: /tmp/ht-T8.…`.
- **If not:** `FAIL (needs: zsh)` / `fish`: install the shell (a missing fish would look like its expected
  rc 127). `FAIL (needs: fixtures-…)`: this commit's fixtures differ from T8.sh. Other FAILs: send.
- **Leaves behind:** the results folder; on FAIL also `/tmp/ht-T8.XXXXXX` (yours) and `/root/ht-T8.XXXXXX` (root's,
  named in `left for you:` with its `sudo rm -rf` command).

## T9 Normal screen after a session (Konsole)
- **Checks:** after a session ends, the terminal shows again what was on screen before it, and is usable.
- **Needs:** Konsole; installed claude-box-start; a project.
- **Re-run when:** start's terminal-restore code changes; a start failed before the session came up
- **Run:** `bash $R/devtools/host-tests/t/T9.sh` (makes the results folder), then by hand: (1) in Konsole
  `echo BEFORE-SESSION; date`; (2) `claude-box-start <project>`; (3) `/exit`, note the "Session ended: exit …"
  line; (4) right away: File -> Save Output As… -> `<folder>/konsole-screen.txt`; (5) yes/no for each Expect
  item into `<folder>/notes.txt` (a new file). `<folder>` = the `results:` folder T9.sh printed. T9.sh ends
  with `RESULT: MANUAL (result in notes.txt)`: the result is your notes.txt, not result.txt. Send skips the
  folder (`manual files missing: <names>, skipped: …`) until both files it asks for, konsole-screen.txt and
  notes.txt, exist and are not empty.
- **Expect:** konsole-screen.txt has the BEFORE-SESSION output and the "Session ended" line; the prompt works,
  the mouse prints no escape garbage, the cursor is visible (all noted yes in notes.txt).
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
  Answers into `<folder>/uxterm-check.txt` (a new file). `<folder>` = the `results:` folder T10.sh printed;
  replace `<folder>` with it (pasted literally, the line fails and writes nothing). T10.sh ends with `RESULT:
  MANUAL (result in uxterm-check.txt)`: the result is your uxterm-check.txt, not result.txt. Send skips the
  folder (`manual files missing: <names>, skipped: …`) until both files it asks for, uxterm-check.txt and
  start-command.txt, exist and are not empty (if step 7 finds no line, write your start command into
  start-command.txt by hand).
- **Expect:** yes for 1-6 in uxterm-check.txt, start-command.txt written.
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
- **Run:** `bash $R/devtools/host-tests/t/T11a.sh`. It finds claude-box-setup AS ROOT (`sudo /bin/sh -c 'command -v
  claude-box-setup'`: sudo's PATH – its secure_path where set, else yours; a file in a folder you own is then refused
  by the step-0 rule below), takes its real path and
  applies setup's own step-0 rule to it (the file and every folder above it owned by root and not writable for
  group or others), hashes it as root, and runs exactly that real path with sudo (the first run after an install
  rebuilds the plugin images). Afterwards start each project once and `/exit`.
- **Expect:** `setup (resolved as root, …): <command -v path> <real path> <sha256>`, `setup: <real path> sha256 …`,
  the sha256 of claude-box-start, `setup rc=0`, `mapped plugin projects: <n> (/etc/claude-box/project-plugins);
  images wanted: at least <1, or 2 if n > 0>`, one `label <image>: <64 hex>` line per claude-box image, `labels
  equal`, `INNER-END`, `RESULT: PASS`; every project starts.
- **If not:** `FAIL (needs: root-only-claude-box-setup(refused …))` = root's claude-box-setup is not where only root
  can change it (or root finds none): nothing ran; install it as README says (e.g. /usr/local/bin root:root 755).
  Other FAILs: send; nothing is removed.
- **Leaves behind:** the results folder; setup's own run log in /var/log/claude-box/.

### T11b Revoking the serial port does not read the USB (DFU) file
- **Checks:** `sudo claude-box-setup --usb-serial off` removes the serial enablement and does not read
  /etc/claude-box/usb-dfu even when it is broken: setup prints `6b ✓ USB: not changed (this run only removes the
  serial enablement; /etc/claude-box/usb-dfu not read)` and `6c ✓ serial: no enablement (rule and
  /etc/claude-box/usb-serial removed)` (setup fb36913 lines 2567, 2840), rc 0. Then the serial port(s) are
  re-enabled, and usb-serial, the serial udev rule and usb-dfu (which the re-enable rewrites, setup 6b) must
  equal their backups.
- **Needs:** T11a's needs; flock, timeout, sync; an enabled USB (DFU) device (`/etc/claude-box/usb-dfu`) and serial
  port (`/etc/claude-box/usb-serial`, every entry in setup's `VID:PID[:SERIAL]` form, and its rule
  `/etc/udev/rules.d/72-claude-box-serial.rules`); no running `claude-box-start --serial` or `--usb` session:
  start's lock `/run/user/<your uid>/claude-box.serial.lock` or `claude-box.usb.lock` held (setup's own probe,
  session_lock_held) = `needs: no-claude-box-session(…)` (end the session first; setup itself only warns).
- **Re-run when:** after installing a setup change that touches steps 6b/6c
- **Run:** `bash $R/devtools/host-tests/t/T11b.sh`. It resolves claude-box-setup like T11a (as root, real path,
  setup's step-0 rule, hashed as root; refused: `needs: root-only-claude-box-setup(…)`), records `setup: <real
  path> sha256 <hash>` and uses that path for every root run (root first re-runs the walk on the same looked-up
  path – not a new lookup: its parts run with ht_sudo's fixed PATH – and re-checks the sha256: `FAIL setup-walk-as-root` / `FAIL setup-sha256-as-root`, nothing changed). Root part 1
  (nothing broken): checks each serial entry against setup's format (refuses otherwise), backs up usb-dfu,
  usb-serial and the serial rule into a new `/root/ht-T11.XXXXXX` and checks the hashes, writes root's own
  RESTORE.txt there (the restore commands) and `sync`s, then runs the re-enable command once as a dry check:
  it must end with rc 0 and leave all three files equal to their backups (else `FAIL re-enable-dry-check` or
  `FAIL dry-check-<file>-differs`, nothing broken, backup kept). Root prints each RESTORE.txt line as `RESTORE.txt+
  …`; T11b – as you – writes them into `<folder>/RESTORE.txt` (a new file, opened once) and syncs it before part 2
  (root never writes into a folder you own). Root part 2: breaks usb-dfu, runs
  `--usb-serial off`, restores usb-dfu and compares the hash, re-enables the serial port(s) (`<that path>
  --usb-serial <each entry>`) and compares usb-serial, the rule and usb-dfu with the backups. A hangup (closed
  terminal), Ctrl-C or TERM restores usb-dfu at once and notes it in root's RESTORE.txt (and in yours while T11b
  still runs).
- **Expect:** `setup: /…/claude-box-setup sha256 …`, the serial entries, `backup sha256: …`, `serial backup sha256:
  …`, `serial rule backup sha256: …`, `synced: …`, `RESTORE COMMAND …`, `RESTORE SERIAL FILE: …`, `RESTORE SERIAL
  RULE: …`, `dry check rc=0`, `dry check: rc 0, … equal to their backups`, `INNER-END`, `RESTORE.txt: … synced …`, setup's 6b
  and 6c lines, `setup rc=0`, `restored sha256:` = backup, `re-enable rc=0`, `serial file equal to the backup`,
  `serial rule equal to the backup`, `usb-dfu equal to the backup`, `RESTORE.txt+ restored at the end …`,
  `removed (root): /root/ht-T11.…`, `INNER-END`, `RESULT: PASS`.
- **If not:** RESTORE.txt says what happened; if its last line is not "restored …", run its `restore:` command
  and compare the sha256; if serial is not re-enabled, run the re-enable command (or its `restore serial file:`
  and `restore serial rule:` commands). `FAIL serial-differs` / `serial-rule-differs` / `dfu-differs`: the file
  the re-enable wrote differs from yours (the diff is printed; e.g. comments you added by hand, or an older
  setup's header) – the backup is kept; restore with the printed command or keep setup's file. `FAIL
  re-enable-dry-check`: setup's device-only checks refuse (e.g. the base image predates the installed setup:
  run `sudo claude-box-setup` first) – nothing was broken. The backup folder is kept on any FAIL or signal
  (`left for you:`). After a closed terminal the signal line is in root's copy (`sudo cat --
  /root/ht-T11.…/RESTORE.txt`, named in your RESTORE.txt). A run cut off by a signal has RESTORE.txt but no
  RESULT line, so plain Send skips it; send it on its own with `bash $R/devtools/host-tests/t/Send.sh
  --interrupted <folder>` (it arrives as `<name>.interrupted`) once that run has ended: Send refuses while a T11b
  run may still be going (see Send, Expect), and prints RESTORE.txt's `signal …` line (or `no signal recorded
  here (the copy in the backup folder has it, if any: …)`). If the listed process is an editor or viewer
  (`less`, `vim`, `tail` …) on claude-box-setup or on a file in that folder, close it and run Send again (Send
  says so).
- **Leaves behind:** the results folder (with RESTORE.txt); serial enablement as before (re-enabled by the
  test); on FAIL or signal also `/root/ht-T11.XXXXXX`.

### T11c Closing the terminal during a base build
- **Checks:** a setup run cut off by a closed terminal ends its run log with setup's end line (`<time>
  claude-box-setup end, <n> s, ABORT <rc>`, optionally `– INCOMPLETE: …`; setup fb36913 lines 1457-1459;
  a hangup exits 130, lines 105-106) after the build had started (setup's line `  ✓ image
  localhost/claude-box-proxy:new built (base …)`, line 2923, comes before the interrupt; setup prints no line of
  its own when the base build starts, line 2934), and leaves no `:new`/`-new-` build images and no new container
  (`podman ps -a --external`, incl. buildah's working containers) or dangling image (as claude, compared with
  the lists start recorded).
- **Needs:** sudo; user claude; installed setup; podman as claude (start and check); other users' processes visible (/proc
  without hidepid: else `cannot see other users' processes (/proc hidepid?) – cannot tell whether
  claude-box-setup is running`, `needs: see-other-users-processes(…)`). "claude-box-setup is running" = a
  process (read from /proc/<pid>/cmdline, split on NUL) whose argv[0] is bash, sh, sudo or claude-box-setup and
  that has an argument whose basename is claude-box-setup.
- **Re-run when:** after installing a setup change that touches the run log or the base build
- **Run:** (1) `bash $R/devtools/host-tests/t/T11c.sh start` (records the existing run logs, prints the folder);
  (2) in a SECOND terminal `sudo claude-box-setup --base-only`; once the "image … built" lines start, close
  that window; (3) back in the first: `bash $R/devtools/host-tests/t/T11c.sh check <folder>`. Check waits until
  no claude-box-setup process is left (at most 300 s). Do not switch the reviewed copy between start and check
  (a passed start's last line says so: `do NOT switch the reviewed copy until 'check' has run`; a failed start
  says `start FAILed: no check can follow it; … run start again` and the normal switch-back line): check refuses (`needs:
  same-HEAD-as-start`, `same-T11c.sh-as-start`) when HEAD or T11c.sh differ from start.txt. Running check again
  on the same folder is fine only after an attempt that gave no result: Ctrl-C or a closed terminal, or
  `INVALID: …`, each only if the attempt holds no complete `FAIL <reason>` line with a result reason; or a FAIL
  whose reasons are all harness reasons (`list-logs`, `read-log`, `podman-query`, `podman-no-images`,
  `tree-changed`, `tree-switched`, `git-status-end`; needs). Each attempt writes into its own
  new subfolder `<folder>/check-1`, `check-2`, …; start's files are only read. After a `RESULT: PASS` or a FAIL
  with any other reason (a result of the cut-off run: `setup-still-running-after-300s`, `no-new-run-log`,
  `more-than-one-new-run-log`, `first-line-not-this-run`, `abort-<rc>-hangup-not-seen`,
  `run-not-cut-off-ended-done`, `last-line-not-an-end-line`, `new-images-left`, `no-build-start-before-interrupt`,
  `new-containers-left`, `new-dangling-images-left`, or a reason not listed here)
  check refuses: `check-<n> FAILed (<reason>): that is the result of this run; run start again for a new run`
  (`needs: no-earlier-result(…)`), so a re-check cannot turn a real FAIL into a PASS. The same holds for any
  attempt that had printed a complete `FAIL <reason>` line with a result reason, whatever follows it (D-234):
  cut off before its RESULT line (e.g. `FAIL setup-still-running-after-300s`, then Ctrl-C): `check-<n> FAILed
  (<reason>; no RESULT line: cut off after it)`; a RESULT line cut off or followed by `INVALID: …`:
  `check-<n> FAILed (<reason>; no complete RESULT line at the end: INVALID or cut off after it)`. A
  `check-<n>/result.txt` that cannot be read refuses too (`check-<n> unreadable: … cannot be read`, `needs:
  readable-earlier-attempt(…)`): make it readable, then check again.
- **Expect:** start: `podman before: <n> containers (ps -a --external), <n> dangling images`. Check: `new run logs: 1
  setup-….log`, its first line with `options: --base-only`, `build start: line <n> ('✓ image
  localhost/claude-box-proxy:new built', before line <m> …)`, `end line: ABORT 130`
  – most likely `(with INCOMPLETE …)`: after a hangup tee's copy to the closed terminal fails, so setup adds
  `– INCOMPLETE: tee exited with status …` (setup lines 1431-1434, 1454) –, `ended by a signal: yes`,
  `new images: none`, `new containers: none`, `new dangling images: none`, `RESULT: PASS`. PASS needs ABORT 130,
  or another ABORT rc together with a `✗ interrupted` line in the log (setup's hangup handler, lines 105-106), and
  the build-start line before the first `✗ interrupted` line (without one: before the end line).
- **If not:** `FAIL no-new-run-log` / `more-than-one-new-run-log`, `last-line-not-an-end-line` (the lines after
  the last end line are printed), `run-not-cut-off-ended-done` (the window was closed too late),
  `abort-<rc>-hangup-not-seen` (the end line is there, but the run was not shown to be ended by the hangup: it
  may have aborted by itself before the window was closed), `setup-still-running-after-300s`, `podman-query`,
  `new-images-left`, `new-containers-left`, `new-dangling-images-left` (the lists are printed; do not remove them
  by hand before the team has looked), `no-build-start-before-interrupt` (the window was closed before the base
  build: during steps 1–6 or the proxy build, or Ctrl-C early – run start again and close it later). Send. A harness FAIL (`list-logs`,
  `read-log`, `podman-query`, `podman-no-images`, `tree-…`, `git-status-end`): fix it, run check again.
- **Leaves behind:** only the results folder (`start.txt`, `logs-before.txt`, `podman-before/ctrs.txt` and
  `dangling.txt`, one `check-<n>/` per check attempt with `result.txt`, `ctrs.txt`, `dangling.txt`) and setup's
  run log. Send sends the folder once the newest `check-<n>/result.txt` ends with
  its RESULT line; a later check attempt makes the inbox copy differ (Send then prints its two choices). The
  RESULTS.md row lists the result of every `check-<n>`.

## Send results
- **Checks:** nothing; copies each folder under ~/host-results into /srv/claude-work-inbox under its own name,
  readable for claude. Never overwrites or removes anything in the inbox.
- **Needs:** /srv/claude-work-inbox writable by you; setfacl. Run it BEFORE the switch back (`cbr-main`): until
  box/host-tests is merged, main has no `devtools/host-tests`, so Send.sh is not there after the switch. Send
  needs no detached HEAD: after the merge it also runs on main, but then it is main's Send (its result.txt
  records main's HEAD) – that is fine.
- **Re-run when:** after tests, to send their folders
- **Run:** `bash $R/devtools/host-tests/t/Send.sh` – after the tests are finished. T9/T10 folders (`RESULT:
  MANUAL (result in <notes file>)`) are sent only once every file their Run steps ask you to save exists, is a
  plain file and is not empty – T9: konsole-screen.txt, notes.txt; T10: uxterm-check.txt, start-command.txt –
  else `manual files missing: <names>, skipped: <name>`. Folders without a `result.txt` ending in a RESULT line are skipped (`not finished,
  skipped: <name>`; e.g. T11c between start and check – for T11c the newest `check-<n>/result.txt` counts); a `result.txt` ending in `INVALID: …` (the run itself
  found its record incomplete), or whose last line starts `RESULT:` but is not one of the full forms `RESULT:
  PASS`, `RESULT: FAIL (…)`, `RESULT: MANUAL (result in <file>)` or has no newline at its end (e.g. a truncated
  `RESULT: FAI` on a full disk), gives `not valid, skipped: <name>`; so does a T11c start.txt ending in
  `INVALID: …`. A folder's `local-only/` subfolder (T7's listings of your home, /tmp, …) is never copied; the
  file list and the folder sha256 skip it too. Each new folder is copied into
  `.partial-<name>`, given `setfacl -R -m u:claude:rX`, compared (file list, sizes, and the folder sha256 of the
  copy against the source's) and only then renamed to `<name>`.
- **Expect:** `sent: … (folder sha256: …)` per new folder, `already in the inbox: … (folder sha256: …, the same
  for the inbox copy)` for folders sent before (same files, sizes and content), `RESULT: PASS`.
  `Send.sh --interrupted <folder>` sends exactly one folder: a T11b folder with RESTORE.txt and no RESULT line
  (a run cut off by a signal; a trailing `/` on `<folder>` is fine), as `<name>.interrupted`, with the same .partial / compare / refuse rules; any
  other folder is refused (`needs: interrupted-…`), and so is any folder while a T11b run may still be going
  (`needs: no-T11b-run-going(…)`, the processes are listed): a process (read from /proc/<pid>/cmdline, split
  on NUL) that is bash or sh with an argument whose basename is `T11b.sh` (also `bash T11b.sh` from t/; `less`,
  `vim` or `tail` on the file do not count), or that has this folder or the backup folder named in RESTORE.txt
  (`/root/ht-T11.…`) as an argument (root's `sudo bash -s -- <folder> …`), or that has an argument whose
  basename is `claude-box-setup` (any setup run: wait until it has ended). An editor or viewer counts too, so
  Send then adds: `if one of these is an editor or viewer (less, vim, tail …) on claude-box-setup or on a file in
  this folder, close it and run Send again`. If other users' processes cannot be
  seen (/proc mounted with hidepid) it refuses too: `cannot see other users' processes (/proc hidepid?) –
  cannot tell whether T11b has ended` (`needs: see-other-users-processes(…)`). It prints RESTORE.txt's
  `signal …` line, or `no signal recorded – make sure the T11b run has ended`.
- **If not:** `FAIL partial copy in the inbox` (an earlier send was cut off) or `FAIL in the inbox but different`
  (an earlier send, not this run, left a different copy – file list, sizes or content): the lines say what is wrong, then give two numbered
  choices – (1) recommended, keeps it: `mv -n -T -- '<folder>' '<folder>.aside-<date>'`; (2) removes it: `rm -rf
  -- '<folder>'`. Send runs neither; do one, then run Send again. `FAIL mkdir`: the `.partial-<name>` appeared
  meanwhile (nothing changed).
- **Leaves behind:** the copies in the inbox and this run's own results folder (sent by the next Send).
