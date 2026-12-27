# Host tests – claude-box
Every test that has to run on a real host (not in the sandbox), with what it needs, what to paste and what to expect.
The sandbox can write this repository: run these only from your REVIEWED copy (/srv/claude-reviewed/claude-box),
after `claude-box-review log`, like any other script text.

## How every test works (read once)
- **Shell:** paste into **bash**, in a second terminal (not inside the sandbox session). Copy only the lines BETWEEN
  the ```bash and ``` markers, as ONE paste. Each block is one `{ … }` group, so bash reads all of it before
  anything runs and no pasted line can become a sudo password.
- **Needs first:** each block first checks what it needs (tools, user claude, fetched branch, image). If something
  is missing it prints `RESULT: FAIL (needs: <what>)` and creates nothing.
- **Results (kept):** each run writes into a NEW folder `~/host-results/<test>-<YYYYmmdd-HHMMSS>.XXXXXX` (made with
  `mktemp -d`; the block prints `results: <folder>`). The main record is `<folder>/result.txt`. Nothing that existed
  before the run is written, truncated, moved or removed. Results folders are never removed by a block.
- **Scratch (removed only on PASS):** test items live in a separate new `mktemp` folder, printed as `created: …`.
  The block removes it with one `rm -rf`, after checking the folder's name has the exact mktemp form, and only when
  every step gave the expected result. Otherwise it removes nothing and prints `left for you: <folder> (remove: <exact
  command>)`. Interrupting a block (Ctrl-C, closing the terminal) removes nothing.
- **Result line:** every block ends with exactly one line, `RESULT: PASS` or `RESULT: FAIL (<step names>)`.
- **As user claude:** commands that run as claude start with `cd /` (claude cannot enter your home).
- **Fixtures:** files in `lines/` (`*.parse-only`) are start's printed recovery lines; only T8 PARSES them. Never run them.
- **Sending results to the sandbox:** see "Send results" at the end.

## Overview
| test | needs | re-run when |
|---|---|---|
| T1 setup record | host tools only (date, uname, id); user claude | the host's OS, terminal or desktop changes |
| T2 reinstall chain under sudo | sudo, `script` (util-linux), findmnt | sudo or coreutils change; start's printed reinstall line changes the tools it runs under sudo |
| T3 claude's user manager | user claude, systemctl | after podman/systemd trouble |
| T4 `stat -L` on a /proc fd as root | sudo, stat | coreutils change |
| T5 does sudo pass fd 9 | sudo, user claude | sudo change |
| T6 base-inputs hash and podman label | sudo, user claude, podman, image localhost/claude-box:latest | coreutils or podman change; claude-box-setup changes `base_inputs_hash` or the `claude-box.base-inputs` label |
| T7 all test suites on the host's bash | git, tar; fetched box/base-only at fb36913e80b89dc3e283d760459f11b7541b7e34 | before every merge of setup/start changes (update the expected values first) |
| T8 recovery lines: parse + copy pipe | sudo, git, tar, zsh, fish, timeout, head, mkfifo; fetched box/host-tests with the fixture hashes below | start's printed recovery lines change (regenerate the fixtures first); head/timeout/sudo change |
| T9 normal screen after a session (Konsole) | Konsole; installed claude-box-start; a project | start's terminal-restore code changes |
| T10 first session in UXTerm | UXTerm (xterm package); installed claude-box-start; a project | once per terminal type; start's terminal handling changes |
| T11 after installing a setup/start change | installed claude-box-setup/claude-box-start from the commit under test; user claude; T11b also an enabled USB (DFU) device and an enabled serial port | after each install |

## Last results
Recorded results, unchanged. **Note (HT-1, 2026-12-27):** all blocks were rewritten after these runs (results
folder per run, scratch removed only on PASS, a RESULT line, expected values checked in the block). The results
below come from the earlier blocks, which wrote fixed files such as `~/h4.txt`.

| test | date | host | result | ref |
|---|---|---|---|---|
| T1 | 2026-12-26 | Ubuntu 26.04.1, kernel 7.0.0-48, bash 5.3.9, Konsole 25.12.3, XTerm 407, Wayland | recorded | D-183 |
| T2 | 2026-12-26 | Ubuntu, sudo-rs 0.2.13; mv GNU 9.7, rest uutils 0.10.0 | pass: prompt inside the pipe ok, mv -T onto dir refused, onto symlink replaces, cross-fs ok | D-183 |
| T3 | 2026-12-26 | Ubuntu | degraded, 409 units, only fluidsynth failed | D-183 |
| T4 | 2026-12-27 | Ubuntu, uutils stat 0.10.0 | pass (0 775 / 0 600) | D-200 |
| T5 | 2026-12-27 | Ubuntu, sudo-rs 0.2.13 | fd 9 NOT passed | D-200 |
| T6 | 2026-12-27 | Ubuntu, podman 5.7.0 | pass (hash = box reference; label set; missing label = "") | D-200 |
| T7 | 2026-12-27 | Ubuntu, bash 5.3.9 | 6/7 suites pass; setup-mock 211/5 on box/base-only 0797b11 (fixed on fb36913, not yet re-run on the host) | D-201 |
| T8 | 2026-12-27 | Ubuntu, dash, uutils head/timeout 0.10.0 | pass; fish rejects the `x=$(…)` lines (reinstall, move-aside) | D-200 |
| T9 | – | – | not yet run | D-161 |
| T10 | – | – | not yet run | D-127 |
| T11 | – | – | not yet run (needs the install) | D-197 |
| CachyOS | – | – | none run yet (run after the merge, before installing there) | D-184 |

## T1 Setup record
- **Checks:** records which host, kernel, shell, terminal and desktop the other results come from, and claude's uid.
- **When:** first time on a host, and after an OS, terminal or desktop change.
- **Needs:** host tools only (date, uname, grep, id); user claude.
- **Paste:** the block below.
- **Expect:** a date, the kernel, `PRETTY_NAME=…`, a line with SHELL/bash/TERM/LANG/SESSION, the Konsole and XTerm
  versions (or `not installed`), `claude uid: <number>`, then `RESULT: PASS`.
- **If not:** `RESULT: FAIL (needs: user claude)` = claude-box-setup has not run on this host yet; run it first.
- **Leaves behind:** only the results folder.

```bash
{
need=
id -u claude >/dev/null 2>&1 || need="$need user-claude"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T1-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
  echo "results: $o"
  date -Is || fail date
  uname -sr || fail uname
  grep PRETTY_NAME /etc/os-release || fail os-release
  echo "SHELL=$SHELL bash=$BASH_VERSION TERM=$TERM LANG=$LANG SESSION=$XDG_SESSION_TYPE"
  if command -v konsole >/dev/null; then echo "konsole: $(konsole --version 2>/dev/null | tail -1)"; else echo "konsole: not installed"; fi
  if command -v xterm >/dev/null; then echo "xterm: $(xterm -version 2>/dev/null)"; else echo "xterm: not installed"; fi
  cu=$(id -u claude) || fail claude-uid
  echo "claude uid: $cu"
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T2 Reinstall chain under sudo (sudo-rs, uutils)
- **Checks:** that the tools start's printed reinstall line runs under sudo behave as the line assumes: a sudo
  password prompt inside a pipe works, `sha256sum -c -` checks the copy, `mv -f -T` refuses to replace a directory,
  replaces a symlink itself (never writes into its target), works across filesystems, and the folder-guard
  commands (`stat -c %u`, `chmod`, `chown -h`) work.
- **When:** after a sudo, coreutils or distribution change.
- **Needs:** sudo (your password), `script` from util-linux (options `-q -e -c`), findmnt. The host's `script`
  version is not recorded yet; the block prints it.
- **Re-run when:** claude-box-start's printed reinstall line changes which tools it runs under sudo (mktemp,
  sha256sum -c, mv -f -T, chmod, chown -h).
- **Paste:** the block below. It writes the test into the results folder as `t2.sh` and runs it with
  `bash` under `script` (a real terminal, as for start's pasted line), recording into `result.txt`. You type your
  password once, in run 2.
- **Expect:** `created:` with three folders (in /root, /dev/shm, /var/tmp); run 1 and run 2 each `…: OK`, `hi`, `runN
  rc=0` (run 1 also `mode 644`); exactly ONE password prompt, in run 2; `mvT-onto-dir rc=<non-zero>`; `d contents
  (want empty): []`; `mvT-onto-symlink rc=0` with `lnk` now a regular file (or a non-zero rc); `mvT-cross-fs rc=0`;
  `guard-forms ok`; `cleanup ok`; `RESULT: PASS`.
- **If not:** a `WARN: sudo needs no password` line means sudo has a NOPASSWD rule or a timestamp that `sudo -k`
  does not clear: run 2 tests no prompt and the result is `FAIL (run2-no-prompt)`; note it. Any other FAIL: the
  folders stay; the `left for you:` line gives the exact remove command. Send the results folder.
- **Leaves behind:** the results folder (`result.txt`, `t2.sh`). On FAIL or interrupt also the three test folders.

```bash
{
need=
command -v sudo >/dev/null || need="$need sudo"
command -v findmnt >/dev/null || need="$need findmnt"
script --version 2>&1 | grep -q util-linux || need="$need script(util-linux)"
bash_path=$(command -v bash) || need="$need bash"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T2-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
echo "results: $o"
echo "script: $(script --version 2>&1 | head -1)"
cat > "${o:?}/t2.sh" <<'EOF'
bad=0; failed=
fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
R=$(sudo mktemp -d /root/ht-T2.XXXXXX) || R=
S=$(sudo mktemp -d /dev/shm/ht-T2.XXXXXX) || S=
G=$(sudo mktemp -d /var/tmp/ht-T2.XXXXXX) || G=
echo "created: R=$R S=$S G=$G"
if [ -z "$R" ] || [ -z "$S" ] || [ -z "$G" ]; then
  fail setup-folders
else
  sudo chmod 755 -- "${G:?}" || fail chmod-G
  echo "user PATH: mv=$(command -v mv) install=$(command -v install) sha256sum=$(command -v sha256sum)"
  sudo sh -c 'for c in sha256sum mv install mktemp stat chown chmod; do echo "root $c: $(command -v $c) $($c --version 2>&1 | head -1)"; done'
  sudo -l 2>&1 | grep -i -e nopasswd -e timestamp || echo "sudo -l: no NOPASSWD/timestamp lines"
  h=$(printf 'hi\n' | sha256sum | cut -d' ' -f1)
  printf 'hi\n' | sudo tee -- "${R:?}/src" >/dev/null || fail src

  echo "=== run 1 (no password prompt expected)"
  t=
  t=$(sudo mktemp "${R:?}/t.XXXXXX") &&
    sudo install -m 644 -- "${R:?}/src" "$t" &&
    echo "$h  $t" | sudo sha256sum -c - &&
    sudo mv -f -T -- "$t" "${R:?}/done" &&
    sudo cat -- "${R:?}/done" &&
    sudo stat -c 'mode %a' -- "${R:?}/done"
  r=$?; echo "run1 rc=$r"; [ "$r" = 0 ] || fail run1

  echo "=== run 2 (sudo -k right before the pipe: ONE password prompt must appear here)"
  t=
  t=$(sudo mktemp "${R:?}/t.XXXXXX") &&
    sudo install -m 644 -- "${R:?}/src" "$t" &&
    sudo -k
  if sudo -n true 2>/dev/null; then echo "WARN: sudo needs no password – run 2 does NOT test a prompt"; fail run2-no-prompt; fi
  [ -n "$t" ] &&
    echo "$h  $t" | sudo sha256sum -c - &&
    sudo mv -f -T -- "$t" "${R:?}/done2" &&
    sudo cat -- "${R:?}/done2"
  r=$?; echo "run2 rc=$r"; [ "$r" = 0 ] || fail run2

  echo "=== mv -T onto a directory and onto a symlink"
  sudo mkdir -m 755 -- "${R:?}/d" && sudo ln -s d "${R:?}/lnk" || fail make-d-lnk
  t=; t=$(sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-dir-case
  sudo mv -f -T -- "$t" "${R:?}/d"
  r=$?; echo "mvT-onto-dir rc=$r (want non-zero)"; [ "$r" != 0 ] || fail mvT-onto-dir
  t=; t=$(sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-lnk-case
  sudo mv -f -T -- "$t" "${R:?}/lnk"
  r=$?; echo "mvT-onto-symlink rc=$r"
  sudo ls -ld -- "${R:?}/lnk"
  if [ "$r" = 0 ]; then
    { sudo test -f "${R:?}/lnk" && sudo test ! -L "${R:?}/lnk"; } || fail lnk-not-replaced
  fi
  dc=$(sudo ls -A -- "${R:?}/d"); echo "d contents (want empty): [$dc]"
  [ -z "$dc" ] || fail d-not-empty

  echo "=== mv -T across filesystems (/root -> /dev/shm, tmpfs)"
  t=; t=$(sudo mktemp "${R:?}/t.XXXXXX") || fail mktemp-cross-fs
  sudo mv -f -T -- "$t" "${S:?}/x"
  r=$?; echo "mvT-cross-fs rc=$r (want 0)"; [ "$r" = 0 ] || fail mvT-cross-fs
  sudo ls -l -- "${S:?}/x"

  echo "=== folder-guard forms of the line, on a new folder inside G (stat runs as you, as in start)"
  sudo mkdir -m 755 -- "${G:?}/g" &&
    [ -d "${G:?}/g" ] &&
    [ ! -L "${G:?}/g" ] &&
    [ "$(stat -c %u -- "${G:?}/g")" = 0 ] &&
    sudo chmod 755 -- "${G:?}/g" &&
    sudo chown -h root:root -- "${G:?}/g" &&
    echo "guard-forms ok" || fail guard-forms

  echo "=== filesystems"
  findmnt -T /root
  findmnt -T /etc/claude-box/plugins || echo "no /etc/claude-box/plugins"
fi

echo "=== cleanup (only the three created folders, only if every step gave the expected result)"
if [ "$bad" = 0 ]; then
  for p in "$R" "$S" "$G"; do
    case $p in
      /root/ht-T2.??????|/dev/shm/ht-T2.??????|/var/tmp/ht-T2.??????) sudo rm -rf -- "${p:?}" || fail cleanup ;;
      *) echo "NOT REMOVED (unexpected path): '$p'"; bad=1; failed="$failed cleanup" ;;
    esac
  done
  for p in "$R" "$S" "$G"; do
    if sudo test -e "$p" || sudo test -L "$p"; then echo "LEFT: $p"; fail cleanup-left; fi
  done
  [ "$bad" = 0 ] && echo "cleanup ok"
else
  echo "a step gave an unexpected result – NOTHING removed"
  for p in "$R" "$S" "$G"; do [ -n "$p" ] && echo "left for you: $p (remove: sudo rm -rf -- '$p')"; done
fi
if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
exit 0
EOF
T2_SCRIPT="${o:?}/t2.sh" SHELL="$bash_path" script -q -e -c 'bash "$T2_SCRIPT"' "${o:?}/result.txt" ||
  echo "RESULT: FAIL (script rc=$? – interrupted or script failed; nothing removed)"
fi
}
```

## T3 claude's user manager and unit count
- **Checks:** that claude's systemd user manager is reachable from your session (podman as claude depends on it).
- **When:** after host trouble with podman or systemd.
- **Needs:** sudo, user claude (with its user manager running, which claude-box-setup enables).
- **Paste:** the block below.
- **Expect:** `claude uid=<n>`, `state: running` (or `degraded` with a few failed units listed), `units: <a few
  hundred>`, `RESULT: PASS`.
- **If not:** `FAIL (manager-state)` with an error text, or `FAIL (unit-count)` with `units: 0` = the manager is not
  reachable: check `loginctl show-user claude -p Linger` and re-run `sudo claude-box-setup`. Send the results folder.
- **Leaves behind:** only the results folder.

```bash
{
need=
u=$(id -u claude 2>/dev/null) || need="$need user-claude"
command -v sudo >/dev/null || need="$need sudo"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T3-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  echo "results: $o"
  echo "claude uid=$u"
  ( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s <<'EOF'
cd / || exit 1
rb=0
st=$(systemctl --user is-system-running 2>&1); echo "state: $st"
n=$(systemctl --user list-units --all --no-legend 2>/dev/null | wc -l); echo "units: $n"
systemctl --user list-units --all --failed --no-legend 2>&1 | head -30
case $st in running|degraded) ;; *) echo "FAIL manager-state"; rb=1 ;; esac
[ "$n" -gt 0 ] || { echo "FAIL unit-count"; rb=1; }
exit "$rb"
EOF
  ) || { bad=1; failed="$failed claude-part(see FAIL lines)"; }
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T4 `stat -L` on a /proc fd, as root
- **Checks:** that root's `stat -L -c '%u %a'` on `/proc/self/fd/N` reports the opened file's owner and mode (not
  the link's). claude-box-setup relies on this to check files it holds open.
- **When:** after a coreutils change (GNU or uutils).
- **Needs:** sudo, stat.
- **Paste:** the block below.
- **Expect:** `var/log fd: 0 775`, `root 0600 file fd: 0 600`, the stat version line, `removed (root): /root/ht-T4.…`,
  `RESULT: PASS`.
- **If not:** other values = this stat follows the link differently: send the results folder; do not change setup
  before the team has looked. The root folder stays; the `left for you:` line gives the remove command.
- **Leaves behind:** the results folder; on FAIL also `/root/ht-T4.XXXXXX`.

```bash
{
need=
command -v sudo >/dev/null || need="$need sudo"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T4-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  echo "results: $o"
  sudo bash -s <<'EOF' || { bad=1; failed="$failed root-part(see FAIL lines)"; }
rb=0
d=$(mktemp -d /root/ht-T4.XXXXXX) || { echo "FAIL root-mktemp"; exit 1; }
echo "created (root): $d"
exec 5</var/log
a=$(stat -L -c '%u %a' -- /proc/self/fd/5)
echo "var/log fd: $a"
exec 6>>"${d:?}/f"
chmod 600 -- "${d:?}/f"
b=$(stat -L -c '%u %a' -- /proc/self/fd/6)
echo "root 0600 file fd: $b"
exec 5<&- 6>&-
stat --version | head -1
[ "$a" = "0 775" ] || { echo "FAIL var-log-fd"; rb=1; }
[ "$b" = "0 600" ] || { echo "FAIL file-fd"; rb=1; }
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T4.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo rm -rf -- '$d')"
fi
exit "$rb"
EOF
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T5 Does sudo pass an open fd 9 to a child?
- **Checks:** whether `sudo -u claude` hands an open file descriptor 9 of the caller to the command. claude-box-setup
  holds its lock on fd 9 and closes it for children anyway (`9>&-`); this records whether that is needed.
- **When:** after a sudo change.
- **Needs:** sudo, user claude.
- **Paste:** the block below.
- **Expect:** the `ls -l /proc/self/fd` listing (fds 0-3 only), `fd 9 passed: no`, `removed (root): …`, `RESULT: PASS`.
- **If not:** `fd 9 passed: yes` gives `RESULT: FAIL (fd9-passed)`: not a claude-box defect (setup closes fd 9), but
  record it and send the results folder. `FAIL (ls-as-claude)` = sudo -u claude failed; check user claude.
- **Leaves behind:** the results folder; on FAIL also `/root/ht-T5.XXXXXX`.

```bash
{
need=
command -v sudo >/dev/null || need="$need sudo"
id -u claude >/dev/null 2>&1 || need="$need user-claude"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T5-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  echo "results: $o"
  sudo bash -s <<'EOF' || { bad=1; failed="$failed root-part(see FAIL lines)"; }
rb=0
cd / || exit 1
d=$(mktemp -d /root/ht-T5.XXXXXX) || { echo "FAIL root-mktemp"; exit 1; }
echo "created (root): $d"
exec 9>>"${d:?}/lock"
fds=$(sudo -u claude ls -l /proc/self/fd 2>&1); r=$?
exec 9>&-
printf '%s\n' "$fds"
[ "$r" = 0 ] || { echo "FAIL ls-as-claude"; rb=1; }
if printf '%s\n' "$fds" | grep -q ' 9 -> '; then echo "fd 9 passed: yes"; echo "FAIL fd9-passed"; rb=1; else echo "fd 9 passed: no"; fi
if [ "$rb" = 0 ]; then
  case $d in
    /root/ht-T5.??????) rm -rf -- "${d:?}" && echo "removed (root): $d" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$d'"; rb=1 ;;
  esac
else
  echo "left for you: $d (remove: sudo rm -rf -- '$d')"
fi
exit "$rb"
EOF
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T6 Base-inputs hash pipeline and podman label
- **Checks:** (1) the pipeline claude-box-setup uses for its base-inputs hash (root's find/sort/sha256sum over a
  folder) gives the same hash on this host as in the sandbox; (2) podman sets a label from `--build-arg` and reads a
  missing label as empty.
- **When:** after a coreutils or podman change.
- **Needs:** sudo, user claude, podman, image `localhost/claude-box:latest` (built by claude-box-setup).
- **Re-run when:** claude-box-setup changes `base_inputs_hash` (the find/sort/sha256sum pipeline and its
  `claude-box base inputs v1` header) or how it sets/reads the `claude-box.base-inputs` label.
- **Paste:** the block below.
- **Expect:** three lines `<hash>  ./s/z`, `./x`, `./y`; `hash:` equal to `expected:`
  (c2628687644602bd1ddbf11cb68fd971a347af389048a5914f60c2228934ba69); `label set: [xyz]`; `label absent: []` (if it
  says `[<no value>]`, note it); `removed image tag: localhost/ht-t6:<run>`; both scratch folders removed; `RESULT: PASS`.
- **If not:** a different hash = the pipeline differs on this host (send the results folder before any setup run);
  label FAILs = podman differs. Nothing is removed; the `left for you:` lines give the exact commands.
- **Leaves behind:** the results folder; on FAIL also `/tmp/ht-T6.XXXXXX` (yours), `/tmp/ht-T6c.XXXXXX` (claude's)
  and the image tag `localhost/ht-t6:<run>`. The tag is new for every run (`--no-cache`), so removing it never
  touches an older image.

```bash
{
need=
u=$(id -u claude 2>/dev/null) || need="$need user-claude"
command -v sudo >/dev/null || need="$need sudo"
if [ -z "$need" ]; then
  ( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman image exists localhost/claude-box:latest ) ||
    need="$need podman-as-claude+image-localhost/claude-box:latest"
fi
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T6-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
  echo "results: $o"
  run=${o##*/}
  exp=c2628687644602bd1ddbf11cb68fd971a347af389048a5914f60c2228934ba69
  s=$(mktemp -d /tmp/ht-T6.XXXXXX) || s=
  if [ -z "$s" ]; then
    fail scratch-mktemp
  else
    echo "created: $s"
    mkdir -- "${s:?}/h" "${s:?}/h/s" || fail hash-folders
    printf a > "${s:?}/h/x" || fail hash-files
    printf b > "${s:?}/h/y" || fail hash-files
    printf c > "${s:?}/h/s/z" || fail hash-files
    sums=$(sudo sh -c 'cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum --' sh "${s:?}/h") || fail hash-sums
    printf '%s\n' "$sums"
    got=$(printf 'claude-box base inputs v1\n%s\n' "$sums" | sha256sum | cut -d' ' -f1)
    echo "hash:     $got"
    echo "expected: $exp"
    [ "$got" = "$exp" ] || fail hash
  fi
  out=$( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s -- "$run" "$bad" "$u" <<'EOF'
cd / || exit 1
run=$1; before=$2; u=$3; cb=0
c=$(mktemp -d /tmp/ht-T6c.XXXXXX) || { echo "FAIL claude-mktemp"; exit 1; }
echo "created (claude): $c"
printf '%s\n' 'FROM localhost/claude-box:latest' 'ARG BI' 'LABEL t.bi="${BI}"' > "${c:?}/Containerfile"
tag="localhost/ht-t6:${run:?}"
podman build -q --no-cache --build-arg BI=xyz -t "$tag" "${c:?}" || { echo "FAIL podman-build"; cb=1; }
l1=$(podman image inspect --format '{{index .Labels "t.bi"}}' "$tag" 2>&1)
l2=$(podman image inspect --format '{{index .Labels "t.none"}}' "$tag" 2>&1)
echo "label set: [$l1]"
echo "label absent: [$l2]"
[ "$l1" = xyz ] || { echo "FAIL label-set"; cb=1; }
[ -z "$l2" ] || { echo "FAIL label-absent"; cb=1; }
if [ "$cb" = 0 ] && [ "$before" = 0 ]; then
  podman rmi -- "$tag" >/dev/null && echo "removed image tag: $tag" || { echo "FAIL image-remove"; cb=1; }
  case $c in
    /tmp/ht-T6c.??????) rm -rf -- "${c:?}" && echo "removed (claude): $c" || { echo "FAIL claude-cleanup"; cb=1; } ;;
    *) echo "NOT REMOVED: '$c'"; cb=1 ;;
  esac
else
  echo "left for you (claude): image tag $tag, folder $c"
  echo "  remove: cd / && sudo -u claude env XDG_RUNTIME_DIR=/run/user/$u podman rmi -- '$tag'"
  echo "  remove: cd / && sudo -u claude rm -rf -- '$c'"
fi
exit "$cb"
EOF
  ); r=$?
  printf '%s\n' "$out"
  [ "$r" = 0 ] || fail "claude-part($(printf '%s\n' "$out" | sed -n 's/^FAIL //p' | tr '\n' ' '))"
  if [ "$bad" = 0 ]; then
    case $s in
      /tmp/ht-T6.??????) rm -rf -- "${s:?}" && echo "removed: $s" || fail cleanup ;;
      *) echo "NOT REMOVED: '$s'"; bad=1; failed="$failed cleanup" ;;
    esac
  elif [ -n "$s" ]; then
    echo "left for you: $s (remove: rm -rf -- '$s')"
  fi
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T7 All test suites on the host's bash
- **Checks:** that the seven mock suites of box/base-only pass on the host's bash and tools, with the same PASS
  counts as in the sandbox, and that bash can report a process substitution's exit status (`wait $!`).
- **When:** before every merge of setup/start changes.
- **Needs:** git, tar; branch box/base-only fetched into /srv/claude-reviewed/claude-box at commit
  fb36913e80b89dc3e283d760459f11b7541b7e34 (step 1).
- **Paste:** step 1, then step 2.
- **Expect:** step 1 `RESULT: PASS`. Step 2: `rev: fb36913e80b89dc3e283d760459f11b7541b7e34`, the bash version, and
  for each suite `rc=0 PASS=<n> (want <n>) FAIL=0` with esp-idf-plugin 96, exit 50, inbox 15, plugin 737, serial 118,
  setup 219, warn 62; `tee wait rc=0`; `removed: /tmp/ht-T7.…`; `RESULT: PASS`.
- **If not:** `FAIL (needs: …box/base-only…)` = step 1 not run or the branch moved on: fetch again; if the branch
  has a newer commit, this test's expected values must be updated first (ask the team). A suite FAIL: its full
  output is `<results>/<suite>.out`; send the results folder. `tee wait rc=127` = bash cannot tell (setup then
  reports INCOMPLETE). The scratch tree stays (`left for you:`).
- **Leaves behind:** the results folder (`result.txt` and one `<suite>.out` per suite); on FAIL also
  `/tmp/ht-T7.XXXXXX` (the extracted tree and the suites' temp folders, TMPDIR is set inside it).

Step 1 – fetch only (no merge):
```bash
{
if claude-box-review fetch claude-box box/base-only; then echo "RESULT: PASS"; else echo "RESULT: FAIL (fetch)"; fi
}
```
Step 2:
```bash
{
R=/srv/claude-reviewed/claude-box
want=fb36913e80b89dc3e283d760459f11b7541b7e34
need=
command -v git >/dev/null || need="$need git"
command -v tar >/dev/null || need="$need tar"
[ -z "$need" ] && rev=$(git -C "$R" rev-parse --verify -q 'box/box/base-only^{commit}')
[ -z "$need" ] && [ "$rev" != "$want" ] && need="$need box/base-only-at-$want(found:${rev:-none})"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T7-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
  echo "results: $o"
  echo "rev: $rev"
  bash --version | head -1
  s=$(mktemp -d /tmp/ht-T7.XXXXXX) || s=
  if [ -z "$s" ]; then
    fail scratch-mktemp
  else
    echo "created: $s"
    mkdir -- "${s:?}/tree" || fail tree-folder
    git -C "$R" archive "$want" | tar -x -C "${s:?}/tree"
    ps="${PIPESTATUS[0]} ${PIPESTATUS[1]}"; echo "archive|tar status: $ps"
    [ "$ps" = "0 0" ] || fail archive
    for t in esp-idf-plugin:96 exit:50 inbox:15 plugin:737 serial:118 setup:219 warn:62; do
      n=${t%%:*}; wp=${t#*:}
      mkdir -- "${s:?}/tmp-$n" || fail "tmp-$n"
      ( cd "${s:?}/tree" && TMPDIR="${s:?}/tmp-$n" bash "tests/$n-mock.sh" > "${o:?}/$n.out" 2>&1 )
      r=$?
      np=$(grep -c '^PASS' "${o:?}/$n.out"); nf=$(grep -c '^FAIL' "${o:?}/$n.out")
      echo "$n rc=$r PASS=$np (want $wp) FAIL=$nf"
      grep '^FAIL' "${o:?}/$n.out" | head -5
      { [ "$r" = 0 ] && [ "$nf" = 0 ] && [ "$np" = "$wp" ]; } || fail "$n"
    done
    tr=$(bash -c 'exec > >(tee -p -a "$1"); : < <(true); : < <(true); echo x; exec >&2; sleep 0.3; wait $!; echo $?' _ "${s:?}/tee.out" 2>&1 | tail -1)
    echo "tee wait rc=$tr"; [ "$tr" = 0 ] || fail tee-wait
  fi
  if [ "$bad" = 0 ]; then
    case $s in
      /tmp/ht-T7.??????) rm -rf -- "${s:?}" && echo "removed: $s" || fail cleanup ;;
      *) echo "NOT REMOVED: '$s'"; bad=1; failed="$failed cleanup" ;;
    esac
  elif [ -n "$s" ]; then
    echo "left for you: $s (remove: rm -rf -- '$s')"
  fi
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## T8 Printed recovery lines: parse only – never run – and the copy pipe in a sandbox folder
- **Checks:** (1) start's printed recovery lines (the fixtures in `lines/*.parse-only`) parse in bash and zsh, and
  fish rejects the two with `x=$(…)` as expected; the fixtures are only PARSED (`-n`), never run. (2) The reinstall
  copy pipe (`[ -f ] && [ ! -L ] && timeout 10 head -c 1048576 | sudo sh -c 'cat >…' && sha256sum -c`) copies a
  normal file and refuses an over-size file, a symlink to /dev/zero and a FIFO, on test files in a scratch folder.
- **When:** after a change to start's printed lines, or to head, timeout or sudo.
- **Needs:** sudo, git, tar, zsh, fish, timeout, head, mkfifo; branch box/host-tests fetched into
  /srv/claude-reviewed/claude-box (step 1) with fixtures of these sha256: reinstall 72d9795a670792d6dc43cffcd592b8b30ac2e6b078a7c181b3ca3993bca9cba3,
  move-aside a0771920a04f17dbe8fcd318f58b021f0b15803fe59a3c90cd170d29a77a8bbd, cleanup 2a55627ace43ff1a06ea61b78835cf13ae027fdf4a72668331936acc0a3ab948.
- **Re-run when:** claude-box-start changes its printed reinstall, move-aside or cleanup lines (regenerate the
  fixtures and the hashes here first).
- **Paste:** step 1, then step 2. The fixtures are taken with `git archive` from the fetched branch into the scratch
  folder; the block never enters the reviewed working tree.
- **Expect:** `fixtures from box/box/host-tests at <commit>`; `fixture hashes OK`; 9 parse lines, each `rc=<n> (want
  <n>)`: bash and zsh rc 0 on all three, fish rc 127 on reinstall and move-aside and rc 0 on cleanup; root's head and
  timeout versions, `root sh: …`, `root dir: 700 root`; `good: COPY OK`, `big: not installed`, `zero: not installed`,
  `fifo: not installed` (zero and fifo at 0 s); `removed: /tmp/ht-T8.…`; `RESULT: PASS`.
- **If not:** `FAIL (needs: zsh)` or `fish` = install the shell (a missing fish would otherwise look like fish's
  expected rc 127). A fixture-hash FAIL = the fetched branch has other fixtures: fetch again. Any other FAIL: send the
  results folder; the scratch folder stays (`left for you:`).
- **Leaves behind:** the results folder; on FAIL also `/tmp/ht-T8.XXXXXX` (with root-owned copies inside, which
  `rm -rf` as you can remove because the folder is yours).

Step 1 – fetch only (no merge):
```bash
{
if claude-box-review fetch claude-box box/host-tests; then echo "RESULT: PASS"; else echo "RESULT: FAIL (fetch)"; fi
}
```
Step 2:
```bash
{
R=/srv/claude-reviewed/claude-box
need=
for c in sudo git tar zsh fish timeout head mkfifo; do
  command -v "$c" >/dev/null || need="$need $c"
done
[ -z "$need" ] && { rev=$(git -C "$R" rev-parse --verify -q 'box/box/host-tests^{commit}') || need="$need fetched-box/host-tests"; }
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T8-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
  echo "results: $o"
  echo "fixtures from box/box/host-tests at $rev"
  s=$(mktemp -d /tmp/ht-T8.XXXXXX) || s=
  if [ -z "$s" ]; then
    fail scratch-mktemp
  else
    echo "created: $s"
    mkdir -- "${s:?}/fx" || fail fx-folder
    git -C "$R" archive "$rev" devtools/host-tests/lines | tar -x -C "${s:?}/fx"
    ps="${PIPESTATUS[0]} ${PIPESTATUS[1]}"; echo "archive|tar status: $ps"
    [ "$ps" = "0 0" ] || fail archive
    L="${s:?}/fx/devtools/host-tests/lines"
    printf '%s\n' \
      "72d9795a670792d6dc43cffcd592b8b30ac2e6b078a7c181b3ca3993bca9cba3  ${L:?}/reinstall.parse-only" \
      "a0771920a04f17dbe8fcd318f58b021f0b15803fe59a3c90cd170d29a77a8bbd  ${L:?}/move-aside.parse-only" \
      "2a55627ace43ff1a06ea61b78835cf13ae027fdf4a72668331936acc0a3ab948  ${L:?}/cleanup.parse-only" |
      sha256sum -c --quiet - && echo "fixture hashes OK" || fail fixture-hashes

    echo "=== parse only (-n) – the fixtures are never run"
    for t in reinstall:bash:0 reinstall:zsh:0 reinstall:fish:127 move-aside:bash:0 move-aside:zsh:0 move-aside:fish:127 cleanup:bash:0 cleanup:zsh:0 cleanup:fish:0; do
      f=${t%%:*}; rest=${t#*:}; sh=${rest%%:*}; w=${rest#*:}
      env -i PATH="$PATH" HOME=/nonexistent "$sh" -n "${L:?}/$f.parse-only" > "${s:?}/parse.out" 2>&1
      r=$?
      echo "$f $sh parse rc=$r (want $w) $(head -c 300 "${s:?}/parse.out" | tr '\n' ' ')"
      [ "$r" = "$w" ] || fail "parse-$f-$sh"
    done

    echo "=== root's tools"
    sudo sh -c 'echo "root head: $(command -v head) $(head --version | head -1)"; echo "root timeout: $(command -v timeout) $(timeout --version | head -1)"; echo "root sh: $(readlink -f /bin/sh)"'
    rd=$(stat -c '%a %U' /root 2>&1); echo "root dir: $rd"
    [ "$rd" = "700 root" ] || fail root-dir

    echo "=== copy pipe on test files (targets are new root-owned files inside the scratch folder)"
    P="${s:?}/plugins"
    mkdir -- "$P" || fail plugins-folder
    head -c 70000 /dev/urandom > "${P:?}/good.plugin" || fail make-good
    head -c 2200000 /dev/urandom > "${P:?}/big.plugin" || fail make-big
    ln -s /dev/zero "${P:?}/zero.plugin" || fail make-zero
    mkfifo "${P:?}/fifo.plugin" || fail make-fifo
    for t in good:"COPY OK" big:"not installed" zero:"not installed" fifo:"not installed"; do
      n=${t%%:*}; want=${t#*:}
      if [ -f "${P:?}/$n.plugin" ] && [ ! -L "${P:?}/$n.plugin" ]; then
        h=$(sha256sum < "${P:?}/$n.plugin" | cut -d' ' -f1)
      else
        h=$(printf x | sha256sum | cut -d' ' -f1)
      fi
      tt=$(sudo mktemp "${s:?}/t.XXXXXX") || { fail "mktemp-$n"; continue; }
      SECONDS=0
      if [ -f "${P:?}/$n.plugin" ] && [ ! -L "${P:?}/$n.plugin" ] &&
         timeout 10 head -c 1048576 -- "${P:?}/$n.plugin" | sudo sh -c 'cat >"$1" && chmod 644 "$1"' sh "$tt" &&
         echo "$h  $tt" | sudo sha256sum -c - >/dev/null 2>&1; then
        res="COPY OK"
      else
        res="not installed"
      fi
      echo "$n: $res (${SECONDS}s)"
      [ "$res" = "$want" ] || fail "copy-$n"
    done
  fi
  if [ "$bad" = 0 ]; then
    case $s in
      /tmp/ht-T8.??????) rm -rf -- "${s:?}" && echo "removed: $s" || fail cleanup ;;
      *) echo "NOT REMOVED: '$s'"; bad=1; failed="$failed cleanup" ;;
    esac
  elif [ -n "$s" ]; then
    echo "left for you: $s (remove: rm -rf -- '$s')"
  fi
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## Results folder for the manual tests (T9, T10, T11c)
Tests done by hand in a terminal or GUI start with a small block that only makes the new results folder, prints it
and keeps its path in `$o` in that shell; save the test's files into that folder. Each of T9, T10 and T11c has
its own copy of the block (the test name is fixed in it).

## T9 Normal screen after a session (Konsole)
- **Checks:** that after a session ends, the terminal shows again what was on the screen before the session (start
  uses the alternate screen and must restore the normal one), and the terminal is usable.
- **When:** after a change to start's terminal handling; or after a start that failed before the session came up.
- **Needs:** Konsole; installed claude-box-start; a project you can start.
- **Paste:** the block below first (it makes the results folder); the test itself is done by hand.
- **Steps:** (1) In Konsole run a command with visible output (e.g. `echo BEFORE-SESSION; date`). (2) Start a session
  (`claude-box-start <project>`). (3) In the session type `/exit`; note the last line ("Session ended: exit …").
  (4) **Right away**, before typing anything: Konsole File -> Save Output As… -> `<results folder>/konsole-screen.txt`.
  (5) Write yes/no for the checks below into `<results folder>/notes.txt` (a new file, with any editor).
- **Expect:** `konsole-screen.txt` contains the BEFORE-SESSION output from step 1 and the "Session ended" line; the
  prompt is usable, the mouse does not print escape garbage, the cursor is visible.
- **If not:** note which check failed in notes.txt and send the results folder; `reset` restores the terminal.
- **Leaves behind:** only the results folder.

```bash
{
if o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T9-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  echo "results: $o"; echo "RESULT: PASS"
else
  bad=1; echo "RESULT: FAIL (results-folder)"
fi
}
```

## T10 First session in UXTerm
- **Checks:** that a session works in UXTerm: typing, resizing, Ctrl-C, the session's sandbox, and the restore of
  the normal screen at the end.
- **When:** once per terminal type, and after a change to start's terminal handling.
- **Needs:** UXTerm (xterm package); installed claude-box-start; a project you can start.
- **Paste:** in the new UXTerm, first the block below (it makes the results folder). The rest is typed by hand.
- **Steps:** open UXTerm with more scrollback (`uxterm -sl 100000`). Right away, and again after step 5, run
  `tput smcup; echo ALT-X; sleep 2; tput rmcup`. Start a session with your usual command (`claude-box-start
  <project>` with the options you normally use). Then check and note yes/no:
  1. Typing works (umlauts too: ä ö ü ß), Backspace, arrow keys, history.
  2. Resize the window while Claude Code shows something: the layout reflows, no garbage.
  3. Ctrl-C once during a running answer: it interrupts, the session stays.
  4. Ask Claude to run `cat /proc/1/comm` (expect `podman-init`) and to list and read a file in `/inbox`.
  5. `/exit`: the line "Session ended: exit 0"; then the shell's earlier output is back; the mouse wheel scrolls,
     clicks print nothing, the cursor is visible, `reset` is not needed.
  6. The `tput smcup …` line: ALT-X vanishes after 2 s and the earlier text comes back, both times (this separates
     UXTerm's own alternate-screen handling from start's restore).
  7. Record the start command you used:
     `history | grep claude-box-start | tail -2 | (set -C; cat > "${o:?}/start-command.txt")`
  Write the answers into `<results folder>/uxterm-check.txt` (a new file, with any editor).
- **Expect:** yes for 1-6, and start-command.txt written.
- **If not:** note what failed and send the results folder.
- **Leaves behind:** only the results folder.

```bash
{
if o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T10-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  echo "results: $o"; echo "RESULT: PASS"
else
  bad=1; echo "RESULT: FAIL (results-folder)"
fi
}
```

## T11 After installing a setup/start change
Three parts. **Needs (all parts):** claude-box-setup and claude-box-start installed from the commit under test
(T11a records their sha256 so the team can match them to the commit), user claude, sudo.

### T11a Full setup run and the base-inputs labels
- **Checks:** a full setup run after the install, and that the base image and each plugin image carry the same
  `claude-box.base-inputs` label (a 64-hex hash).
- **When:** right after installing a setup/start change.
- **Needs:** see T11; podman as claude.
- **Paste:** the block below; it runs `sudo claude-box-setup` (the first run after an install rebuilds the plugin
  images; watch for "7 ! upgrade window" lines). Afterwards start each of your projects once with
  `claude-box-start <project>` and `/exit`.
- **Expect:** the sha256 of both installed scripts, `setup rc=0`, one `label <image>: <64 hex>` line for
  `localhost/claude-box:latest` and one per plugin image, `labels equal`, `RESULT: PASS`; both projects start.
- **If not:** send the results folder; nothing is removed by this block.
- **Leaves behind:** the results folder; setup's own run log under /var/log/claude-box/.

```bash
{
need=
u=$(id -u claude 2>/dev/null) || need="$need user-claude"
command -v sudo >/dev/null || need="$need sudo"
command -v claude-box-setup >/dev/null || need="$need installed-claude-box-setup"
command -v claude-box-start >/dev/null || need="$need installed-claude-box-start"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T11a-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  fail() { bad=1; failed="$failed $1"; echo "FAIL $1"; }
  echo "results: $o"
  sha256sum -- "$(command -v claude-box-setup)" "$(command -v claude-box-start)"
  sudo claude-box-setup
  r=$?; echo "setup rc=$r"; [ "$r" = 0 ] || fail setup
  ( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" bash -s <<'EOF'
cd / || exit 1
lb=0; first=; count=0
for i in $(podman images --format '{{.Repository}}:{{.Tag}}' | grep -E '^localhost/claude-box(:latest$|-p-[0-9a-f]+:)' | sort -u); do
  l=$(podman image inspect --format '{{index .Labels "claude-box.base-inputs"}}' "$i" 2>&1)
  echo "label $i: $l"
  count=$((count + 1))
  case $l in *[^0-9a-f]*|'') echo "FAIL label-form"; lb=1 ;; *) [ "${#l}" = 64 ] || { echo "FAIL label-form"; lb=1; } ;; esac
  [ -z "$first" ] && first=$l
  [ "$l" = "$first" ] || { echo "FAIL labels-differ"; lb=1; }
done
[ "$count" -ge 2 ] || { echo "FAIL fewer-than-2-images"; lb=1; }
[ "$lb" = 0 ] && echo "labels equal"
exit "$lb"
EOF
  ) || fail "labels(see FAIL lines)"
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

### T11b Revoking the serial port does not read the USB (DFU) file
- **Checks:** `sudo claude-box-setup --usb-serial off` removes the serial enablement and does not read
  /etc/claude-box/usb-dfu, even when that file is broken: setup prints `6b ✓ USB: not changed (this run only removes
  the serial enablement; /etc/claude-box/usb-dfu not read)` and `6c ✓ serial: no enablement (rule and
  /etc/claude-box/usb-serial removed)`, rc 0.
- **When:** after installing a setup change that touches steps 6b/6c.
- **Needs:** see T11; an enabled USB (DFU) device (`/etc/claude-box/usb-dfu` exists, set with `sudo claude-box-setup
  --usb-dfu VID:PID`) and an enabled serial port (`/etc/claude-box/usb-serial` exists).
- **Paste:** the block below. As root it (1) copies /etc/claude-box/usb-dfu into a new folder `/root/ht-T11.XXXXXX`
  and checks the copy's sha256; (2) prints the exact restore command BEFORE changing anything; (3) overwrites
  /etc/claude-box/usb-dfu with an invalid line; (4) runs `claude-box-setup --usb-serial off`; (5) restores the file
  from the copy and checks its sha256 equals the backup's; (6) removes the backup folder only if the hash matches and
  every step was as expected.
- **Expect:** `backup sha256: …`, `RESTORE COMMAND: …`, the serial entries that were enabled, setup's 6b and 6c lines
  above, `setup rc=0`, `restored sha256: …` equal to the backup, `removed (root): /root/ht-T11.…`, `RESULT: PASS`.
  Then re-enable your serial port with the printed `re-enable serial:` command.
- **If not:** if the block stops before `restored`, run the printed RESTORE COMMAND, then check with `sudo sha256sum
  /etc/claude-box/usb-dfu` against the printed backup sha256. The backup folder is kept whenever the hash differs or a
  step failed, and named in a `left for you:` line.
- **Leaves behind:** the results folder; serial enablement removed (by design – re-enable it); on FAIL also the
  backup folder `/root/ht-T11.XXXXXX`.

```bash
{
need=
command -v sudo >/dev/null || need="$need sudo"
command -v claude-box-setup >/dev/null || need="$need installed-claude-box-setup"
if [ -z "$need" ]; then
  sudo sh -c 'test -f /etc/claude-box/usb-dfu && test ! -L /etc/claude-box/usb-dfu' || need="$need /etc/claude-box/usb-dfu(enable-a-USB-device-first)"
  sudo sh -c 'test -f /etc/claude-box/usb-serial' || need="$need /etc/claude-box/usb-serial(enable-a-serial-port-first)"
fi
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
elif ! o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T11b-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  bad=1; echo "RESULT: FAIL (results-folder)"
else
  {
  bad=0; failed=
  echo "results: $o"
  sudo bash -s <<'EOF' || { bad=1; failed="$failed root-part(see FAIL lines)"; }
f=/etc/claude-box/usb-dfu
rb=0
B=$(mktemp -d /root/ht-T11.XXXXXX) || { echo "FAIL backup-folder (nothing changed)"; exit 1; }
echo "created (root): $B"
cp -p -- "$f" "${B:?}/usb-dfu" || { echo "FAIL backup-copy (nothing changed; left for you: $B)"; exit 1; }
hf=$(sha256sum < "$f" | cut -d' ' -f1)
hb=$(sha256sum < "${B:?}/usb-dfu" | cut -d' ' -f1)
echo "backup sha256: $hb"
[ -n "$hb" ] && [ "$hf" = "$hb" ] || { echo "FAIL backup-hash (nothing changed; left for you: $B)"; exit 1; }
echo "RESTORE COMMAND (run it if this block stops before 'restored'): sudo cp -p -- '$B/usb-dfu' '$f'"
echo "serial entries enabled before the test:"
grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' /etc/claude-box/usb-serial
re="sudo claude-box-setup"
for e in $(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' /etc/claude-box/usb-serial | tr -d '[:blank:]\r'); do re="$re --usb-serial '$e'"; done
echo "re-enable serial (after the test): $re"
printf 'broken-by-T11b\n' > "$f" || { echo "FAIL break"; rb=1; }
if [ "$rb" = 0 ]; then
  claude-box-setup --usb-serial off < /dev/null 2>&1 | tee -- "${B:?}/setup.out"
  r=${PIPESTATUS[0]}
  echo "setup rc=$r"
  [ "$r" = 0 ] || { echo "FAIL setup-rc"; rb=1; }
  grep -qF "6b ✓ USB: not changed" "${B:?}/setup.out" || { echo "FAIL 6b-not-changed-line"; rb=1; }
  grep -qF "6c ✓ serial: no enablement (rule and /etc/claude-box/usb-serial removed)" "${B:?}/setup.out" || { echo "FAIL 6c-removed-line"; rb=1; }
  [ ! -e /etc/claude-box/usb-serial ] || { echo "FAIL usb-serial-still-there"; rb=1; }
fi
cp -p -- "${B:?}/usb-dfu" "$f" || { echo "FAIL restore"; rb=1; }
hr=$(sha256sum < "$f" | cut -d' ' -f1)
echo "restored sha256: $hr"
if [ "$hr" = "$hb" ] && [ "$rb" = 0 ]; then
  case $B in
    /root/ht-T11.??????) rm -rf -- "${B:?}" && echo "removed (root): $B" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$B'"; rb=1 ;;
  esac
else
  [ "$hr" = "$hb" ] || { echo "FAIL restored-hash"; rb=1; }
  echo "left for you: $B (backup of $f; restore: sudo cp -p -- '$B/usb-dfu' '$f'; remove when done: sudo rm -rf -- '$B')"
fi
exit "$rb"
EOF
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

### T11c Closing the terminal during a base build
- **Checks:** that a setup run cut off by a closed terminal (hangup) ends its run log with an end line and leaves no
  `:new` build images.
- **When:** after installing a setup change that touches the run log or the base build.
- **Needs:** see T11; podman as claude.
- **Steps:** (1) Paste the first block below (it makes the results folder). (2) In a second terminal run
  `sudo claude-box-setup --base-only`; while it builds (after the "image … built" lines start), close that terminal
  window. (3) Back in the first terminal, paste the second block below.
- **Expect:** the newest log name and its last 3 lines, the last one an end line with a result (TODO: confirm the
  exact wording against claude-box-setup's run-log code before relying on it); `new images: none`; `RESULT: PASS`.
- **If not:** `FAIL (new-images-left)` lists them: send the results folder; do not remove them by hand before the team
  has looked.
- **Leaves behind:** only the results folder (and setup's run log).

```bash
{
if o=$(mkdir -p -- "${HOME:?}/host-results" && mktemp -d "${HOME:?}/host-results/T11c-$(date +%Y%m%d-%H%M%S).XXXXXX"); then
  echo "results: $o"; echo "RESULT: PASS"
else
  bad=1; echo "RESULT: FAIL (results-folder)"
fi
}
```
```bash
{
need=
u=$(id -u claude 2>/dev/null) || need="$need user-claude"
command -v sudo >/dev/null || need="$need sudo"
case ${o:-} in
  "${HOME:?}"/host-results/T11c-*) [ -d "$o" ] || need="$need results-folder(T11c)" ;;
  *) need="$need results-folder(paste-the-first-T11c-block)" ;;
esac
[ -e "${o:-/}/result.txt" ] && need="$need new-results-folder(result.txt-exists-paste-the-first-block-again)"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
else
  {
  bad=0; failed=
  echo "results: $o"
  sudo sh -c 'f=$(ls -1t /var/log/claude-box/setup-*.log | head -1) && echo "log: $f" && tail -n 3 -- "$f"' || { bad=1; failed="$failed log"; }
  nw=$( cd / && sudo -u claude env XDG_RUNTIME_DIR="/run/user/$u" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$u/bus" podman images --format '{{.Repository}}:{{.Tag}}' | grep -e ':new$' -e '-new-' )
  echo "new images: ${nw:-none}"
  [ -z "$nw" ] || { bad=1; failed="$failed new-images-left"; }
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
  } 2>&1 | tee -- "${o:?}/result.txt"
fi
}
```

## Send results
- **Checks:** nothing; copies your results folders into the sandbox's inbox so the team can read them.
- **When:** after one or more tests.
- **Needs:** /srv/claude-work-inbox writable by you; setfacl.
- **Paste:** the block below. It copies EACH folder under ~/host-results into /srv/claude-work-inbox under the same
  unique name and grants claude read access (`setfacl -R -m u:claude:rX`). A name that already exists in the inbox
  is refused (`already in the inbox, not copied:`) and nothing is copied for it; nothing in the inbox is overwritten.
- **Expect:** one `sent: …` line per new folder, `already in the inbox …` for those sent before, `RESULT: PASS`.
- **If not:** a `FAIL send` line names the folder and the inbox path as it was left.
- **Leaves behind:** the copies in the inbox (your results folders stay as they are).

```bash
{
in=/srv/claude-work-inbox
need=
{ [ -d "$in" ] && [ -w "$in" ]; } || need="$need writable-$in"
command -v setfacl >/dev/null || need="$need setfacl"
if [ -n "$need" ]; then
  bad=1; echo "RESULT: FAIL (needs:$need)"
else
  bad=0; failed=
  for src in "${HOME:?}"/host-results/T*-*.??????; do
    { [ -d "$src" ] && [ ! -L "$src" ]; } || continue
    n=${src##*/}
    dst="$in/$n"
    if [ -e "$dst" ] || [ -L "$dst" ]; then echo "already in the inbox, not copied: $n"; continue; fi
    if mkdir -- "$dst" && cp -R -- "$src/." "$dst/" && setfacl -R -m u:claude:rX -- "$dst"; then
      echo "sent: $dst"
    else
      echo "FAIL send $n (left as it is: '$dst')"; bad=1; failed="$failed $n"
    fi
  done
  if [ "$bad" = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${failed# })"; fi
fi
}
```
