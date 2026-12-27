# Host tests – claude-box
Tracked copy of every host test used so far (from team/host/HOST-TESTS-2026-12-26/27.md, blocks unchanged except paths).
The sandbox can write this repository; run these only from your REVIEWED copy (/srv/claude-reviewed/claude-box), after
`claude-box-review log`, like any other script text.

## Rules for every test
- Run in **bash**, in a second terminal. Paste each block as ONE paste (each is a `{ … }` group, so pasted lines can never
  become a sudo password). Copy only the lines BETWEEN the ```bash and ``` markers.
- Nothing here installs anything unless the test says so (T11). Test items live in new `mktemp` folders, printed as
  `created: …`. A block removes its own items ONLY when every step gave the expected result; otherwise it removes
  nothing and prints `left for you: …` with the command (D-199). Interrupting a block removes nothing.
- Files in `lines/` (`*.parse-only`) are start's printed recovery lines with the host paths filled in: only ever PARSE them (`-n`); never run them.
- Results: copy the `~/<name>.txt` files to /srv/claude-work-inbox with `cp` + `setfacl -m u:claude:r` (open point 25).
- Commands run as user claude start with `cd /` (D-165).

## Last results
| test | date | host | result | ref |
|---|---|---|---|---|
| T1 | 2026-12-26 | Ubuntu 26.04.1, kernel 7.0.0-48, bash 5.3.9, Konsole 25.12.3, XTerm 407, Wayland | recorded | D-183 |
| T2 | 2026-12-26 | Ubuntu, sudo-rs 0.2.13; mv GNU 9.7, rest uutils 0.10.0 | pass: prompt inside the pipe ok, mv -T onto dir refused, onto symlink replaces, cross-fs ok | D-183 |
| T3 | 2026-12-26 | Ubuntu | degraded, 409 units, only fluidsynth failed | D-183 |
| T4 | 2026-12-27 | Ubuntu, uutils stat 0.10.0 | pass (0 775 / 0 600) | D-200 |
| T5 | 2026-12-27 | Ubuntu, sudo-rs 0.2.13 | fd 9 NOT passed | D-200 |
| T6 | 2026-12-27 | Ubuntu, podman 5.7.0 | pass (hash = box reference; label set; missing label = "") | D-200 |
| T7 | 2026-12-27 | Ubuntu, bash 5.3.9 | 6/7 suites pass; setup-mock 211/5 (harness host-dependence + Ctrl-C delivery; wait 127 marked INCOMPLETE) – test fix BO-14 pending | D-201 |
| T8 | 2026-12-27 | Ubuntu, dash, uutils head/timeout 0.10.0 | pass; fish rejects the x=$(…) lines | D-200 |
| T9 | – | – | not yet run | D-161 |
| T10 | – | – | not yet run | D-127 |
| T11 | – | – | not yet run (needs the install) | D-197 |
| CachyOS | – | – | none run yet (A4: test after merge, before installing there) | D-184 |

## T1 Setup record
When: any time.

```bash
{ date -Is; uname -sr; grep PRETTY_NAME /etc/os-release; echo "SHELL=$SHELL bash=$BASH_VERSION TERM=$TERM LANG=$LANG SESSION=$XDG_SESSION_TYPE"; konsole --version 2>/dev/null | tail -1; xterm -version 2>/dev/null; id -u claude; } 2>&1 | tee ~/host-setup.txt
```

## T2 Reinstall chain under sudo-rs + uutils (D-opus.12)
When: after a sudo, coreutils or distro change.

Rev. 4 (D-182): everything happens inside three NEW, empty test folders made with `mktemp -d` (random names, one in
/root, /dev/shm, /var/tmp) plus one new source file from `mktemp`. Nothing existing is touched or overwritten.
Cleanup removes exactly those four paths, by the stored names, after checking their form – no wildcards – and only when every step gave the expected result (D-199).
Recorded with `script` instead of `tee`, so the commands see a real terminal, as start's pasted line does.
1. Type `script -q ~/rt12.txt` (a new shell starts and is recorded).
2. Paste this block as one paste:
```bash
{ SRC= R= S= G=; bad=0; if SRC=$(mktemp) && R=$(sudo mktemp -d /root/rt12.XXXXXX) && S=$(sudo mktemp -d /dev/shm/rt12.XXXXXX) && G=$(sudo mktemp -d /var/tmp/rt12.XXXXXX) && sudo chmod 755 -- "$G"; then
  echo "created: SRC=$SRC R=$R S=$S G=$G"
  echo "user PATH: mv=$(command -v mv) install=$(command -v install) sha256sum=$(command -v sha256sum)"
  sudo sh -c 'for c in sha256sum mv install mktemp stat chown chmod; do echo "root $c: $(command -v $c) $($c --version 2>&1 | head -1)"; done'
  sudo -l 2>&1 | grep -i -e nopasswd -e timestamp || echo "sudo -l: no NOPASSWD/timestamp lines"
  echo hi > "$SRC"; h=$(sha256sum < "$SRC" | cut -d' ' -f1)
  echo "=== run 1 (no password prompt expected)"
  t=$(sudo mktemp "$R/t.XXXXXX") && sudo install -m 644 -- "$SRC" "$t" && echo "$h  $t" | sudo sha256sum -c - && sudo mv -f -T -- "$t" "$R/done" && sudo cat "$R/done" && sudo stat -c 'mode %a' "$R/done"; r=$?; echo "run1 rc=$r"; [ "$r" = 0 ] || bad=1
  echo "=== run 2 (sudo -k right before the pipe: ONE password prompt must appear here)"
  t=$(sudo mktemp "$R/t.XXXXXX") && sudo install -m 644 -- "$SRC" "$t" && sudo -k && { if sudo -n true 2>/dev/null; then echo "WARN: sudo needs no password – run 2 does NOT test a prompt"; fi; true; } && echo "$h  $t" | sudo sha256sum -c - && sudo mv -f -T -- "$t" "$R/done2" && sudo cat "$R/done2"; r=$?; echo "run2 rc=$r"; [ "$r" = 0 ] || bad=1
  echo "=== mv -T onto a directory and onto a symlink (start's protection, D-opus.6 d)"
  sudo mkdir -m 755 -- "$R/d" && sudo ln -s d "$R/lnk"
  t=$(sudo mktemp "$R/t.XXXXXX"); sudo mv -f -T -- "$t" "$R/d"; r=$?; echo "mvT-onto-dir rc=$r (want non-zero)"; [ "$r" != 0 ] || bad=1
  t=$(sudo mktemp "$R/t.XXXXXX"); sudo mv -f -T -- "$t" "$R/lnk"; echo "mvT-onto-symlink rc=$?"
  sudo ls -ld -- "$R/lnk"; echo "d contents (want empty): [$(sudo ls -A -- "$R/d")]"
  echo "=== mv -T across filesystems (/root -> /dev/shm, tmpfs)"
  t=$(sudo mktemp "$R/t.XXXXXX"); sudo mv -f -T -- "$t" "$S/x"; r=$?; echo "mvT-cross-fs rc=$r (want 0)"; [ "$r" = 0 ] || bad=1; sudo ls -l -- "$S/x"
  echo "=== folder-guard forms of the line, on a new folder inside G (stat runs as you, as in start)"
  sudo mkdir -m 755 -- "$G/g" && [ -d "$G/g" ] && [ ! -L "$G/g" ] && [ "$(stat -c %u -- "$G/g")" = 0 ] && sudo chmod 755 -- "$G/g" && sudo chown -h root:root -- "$G/g" && echo "guard-forms ok" || bad=1
  echo "=== filesystems"; findmnt -T /root; findmnt -T /etc/claude-box/plugins || echo "no /etc/claude-box/plugins"
  echo "=== cleanup (exactly the four created paths, only if every step above gave the expected result)"
  if [ "$bad" = 0 ]; then
  ok=1; for p in "$R" "$S" "$G"; do case $p in /root/rt12.??????|/dev/shm/rt12.??????|/var/tmp/rt12.??????) sudo rm -rf -- "$p" || ok=0 ;; *) echo "NOT REMOVED (unexpected path): '$p'"; ok=0 ;; esac; done
  case $SRC in /tmp/tmp.*) rm -f -- "$SRC" ;; *) echo "NOT REMOVED: '$SRC'"; ok=0 ;; esac
  for p in "$R" "$S" "$G" "$SRC"; do if sudo test -e "$p" || sudo test -L "$p"; then echo "LEFT: $p"; ok=0; fi; done
  [ "$ok" = 1 ] && echo "cleanup ok"
  else echo "a step gave an unexpected result – NOTHING removed; left for you: R=$R S=$S G=$G SRC=$SRC (remove yourself if wanted: sudo rm -rf -- $R $S $G; rm -f -- $SRC)"; fi
  else echo "SETUP FAILED – nothing else ran; created so far (remove exactly these): SRC=$SRC R=$R S=$S G=$G"; fi; }
```
3. Type `exit` (ends the recording).

Expected: `created:` with four new paths; run 1 and run 2 each `…: OK`, `hi` (run 1 also `mode 644`), `runN rc=0`;
exactly one password prompt in run 2 and no WARN line (a WARN line = run 2 is void); `mvT-onto-dir` non-zero and
`d contents` empty; `mvT-onto-symlink` rc=0 with lnk now a regular file (or non-zero) – never a file inside d;
`mvT-cross-fs rc=0`; `guard-forms ok`; `cleanup ok`.
**If you interrupt it or a step fails:** nothing is removed. The `created:` line names the four paths; remove them yourself if you want (`sudo rm -rf -- <R> <S> <G>; rm -f -- <SRC>`).

## T3 claude's user manager and unit count (D-162)
When: after host trouble with podman/systemd.

```bash
{ u=$(id -u claude); echo "claude uid=$u"; ( cd / && e="env XDG_RUNTIME_DIR=/run/user/$u DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$u/bus"
  sudo -u claude $e systemctl --user is-system-running 2>&1
  echo "units: $(sudo -u claude $e systemctl --user list-units --all --no-legend 2>/dev/null | wc -l)"
  sudo -u claude $e systemctl --user list-units --all --failed --no-legend 2>&1 | head -30 ); } 2>&1 | tee ~/units.txt
```
Expected: `running` (or `degraded` with a few failed units listed), units a few hundred. An error line or
`units: 0` = the manager is not reachable – not a pass.

## T4 `stat -L` on a /proc fd under root's stat (G6 H1)
When: after a coreutils change.

```bash
{ sudo bash -c 'd=$(mktemp -d /root/h1.XXXXXX) || exit 1; echo "created: $d"; exec 5</var/log; a=$(stat -L -c "%u %a" -- /proc/self/fd/5); echo "var/log fd: $a"; exec 6>>"$d/f"; chmod 600 "$d/f"; b=$(stat -L -c "%u %a" -- /proc/self/fd/6); echo "root 0600 file fd: $b"; exec 5<&- 6>&-; stat --version | head -1; if [ "$a" = "0 775" ] && [ "$b" = "0 600" ]; then case $d in /root/h1.??????) rm -rf -- "$d" && echo "cleanup ok";; esac; else echo "unexpected result – NOTHING removed; left for you: $d (remove: sudo rm -rf -- $d)"; fi'; } 2>&1 | tee ~/h1.txt
```
Expected: `var/log fd: 0 775`, `root 0600 file fd: 0 600`, the stat version line, `cleanup ok`.

## T5 does sudo pass fd 9 to a child? (G6 H2)
When: after a sudo change.

```bash
{ sudo bash -c 'f=$(mktemp /run/h2.XXXXXX) || exit 1; echo "created: $f"; exec 9>>"$f"; if sudo -u claude ls -l /proc/self/fd 2>&1; then exec 9>&-; case $f in /run/h2.??????) rm -f -- "$f" && echo "cleanup ok";; esac; else exec 9>&-; echo "ls failed – NOTHING removed; left for you: $f (remove: sudo rm -f -- $f)"; fi'; } 2>&1 | tee ~/h2.txt
```
Read: if a line for fd `9` appears, sudo-rs passes it through (the fix is then needed, and it is in).

## T6 base-inputs hash pipeline and podman label (G6 H3)
When: after a coreutils or podman change.

```bash
{ d=$(mktemp -d) || exit 1; echo "created: $d"; exp=c2628687644602bd1ddbf11cb68fd971a347af389048a5914f60c2228934ba69
  got=$( cd "$d" && printf a > x && printf b > y && mkdir s && printf c > s/z && sums=$(sudo sh -c 'cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum --' sh "$d") && echo "$sums" >&2 && printf 'claude-box base inputs v1\n%s\n' "$sums" | sha256sum | cut -d' ' -f1 )
  echo "hash:     $got"; echo "expected: $exp"
  if [ "$got" = "$exp" ]; then rm -rf -- "$d" && echo "hash folder removed"; else echo "unexpected hash – NOTHING removed; left for you: $d (remove: rm -rf -- $d)"; fi
  cd / && sudo -u claude env XDG_RUNTIME_DIR=/run/user/1003 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1003/bus bash -c 'c=$(mktemp -d) || exit 1; echo "created: $c"; printf "FROM localhost/claude-box:latest\nARG BI\nLABEL t.bi=\"\${BI}\"\n" > "$c/Containerfile"; id=$(podman build -q --build-arg BI=xyz "$c" 2>&1 | tail -1); echo "built: $id"; l1=$(podman image inspect --format "{{index .Labels \"t.bi\"}}" "$id"); l2=$(podman image inspect --format "{{index .Labels \"t.none\"}}" "$id"); echo "label set: [$l1]"; echo "label absent: [$l2]"; if [ "$l1" = xyz ] && [ -z "$l2" ]; then podman rmi "$id" >/dev/null && echo "image removed"; rm -rf -- "$c" && echo "build folder removed"; else echo "unexpected result – NOTHING removed; left for you: image $id, folder $c (remove: podman rmi $id; rm -rf -- $c, both as claude)"; fi'; cd ~; } 2>&1 | tee ~/h3.txt
```
Expected: three lines `<hash>  ./s/z`, `./x`, `./y`, then a final hash equal to the `expected:` line; `label set: [xyz]`;
`label absent: []` (empty – if it says `[<no value>]`, note it); `image removed`.

## T7 all test suites on the host's bash (G6 H4)
When: before every merge of setup/start changes.

First fetch the branch into your reviewed copy (only fetch, no merge):
```bash
claude-box-review fetch claude-box box/base-only
```
Then:
```bash
{ R=/srv/claude-reviewed/claude-box; git -C "$R" rev-parse box/box/base-only; w=$(mktemp -d) || exit 1; echo "created: $w"; git -C "$R" archive box/box/base-only | tar -x -C "$w"; bash --version | head -1; bad=0; for s in esp-idf-plugin exit inbox plugin serial setup warn; do ( cd "$w" && bash "tests/$s-mock.sh" >"$w/$s.out" 2>&1 ); r=$?; nf=$(grep -c '^FAIL' "$w/$s.out"); echo "$s rc=$r PASS=$(grep -c '^PASS' "$w/$s.out") FAIL=$nf"; grep '^FAIL' "$w/$s.out" | head -5; { [ "$r" = 0 ] && [ "$nf" = 0 ]; } || bad=1; done
  f=$(mktemp); echo "created: $f"; tr=$(bash -c 'exec > >(tee -p -a "$1"); : < <(true); : < <(true); echo x; exec >&2; sleep 0.3; wait $!; echo $?' _ "$f" 2>&1 | tail -1); echo "tee wait rc=$tr"; [ "$tr" = 0 ] || bad=1
  if [ "$bad" = 0 ]; then rm -rf -- "$w"; rm -f -- "$f"; echo "cleanup ok"; else echo "unexpected result – NOTHING removed; left for you: $w (suite outputs *.out) and $f (remove: rm -rf -- $w; rm -f -- $f)"; fi; } 2>&1 | tee ~/h4.txt
```
Expected: rev-parse `0797b117…`; every suite `rc=0 … FAIL=0` (box: esp-idf 96, exit 50, inbox 15, plugin 737, serial 118,
setup 216, warn 61); `tee wait rc=0` (127 would mean bash cannot tell – setup now reports that as INCOMPLETE).

## T8 printed recovery lines: parse in 3 shells, copy pipe sandboxed (G6 H5; replaces the older A1)
When: after a change to start's printed lines.

```bash
{ cd /srv/claude-reviewed/claude-box/devtools/host-tests/lines || exit 1; p=$(mktemp); for f in reinstall.parse-only move-aside.parse-only cleanup.parse-only; do for sh in bash zsh fish; do env -i PATH="$PATH" HOME=/nonexistent $sh -n "$f" >"$p" 2>&1; echo "$f $sh parse rc=$? $(head -c 300 "$p" | tr '\n' ' ')"; done; done; rm -f -- "$p"; cd ~
  sudo sh -c 'echo "root head: $(command -v head) $(head --version | head -1)"; echo "root timeout: $(command -v timeout) $(timeout --version | head -1)"; echo "root sh: $(readlink -f /bin/sh)"'; stat -c 'root dir: %a %U' /root 2>&1
  D=$(mktemp -d) || exit 1; echo "created: $D"; bad=0; left=; mkdir "$D/plugins"; head -c 70000 /dev/urandom > "$D/plugins/good.plugin"; head -c 2200000 /dev/urandom > "$D/plugins/big.plugin"; ln -s /dev/zero "$D/plugins/zero.plugin"; mkfifo "$D/plugins/fifo.plugin"; cd "$D"
  for n in good big zero fifo; do if [ -f "plugins/$n.plugin" ] && [ ! -L "plugins/$n.plugin" ]; then s=$(sha256sum < "plugins/$n.plugin" | cut -d' ' -f1); else s=$(printf x | sha256sum | cut -d' ' -f1); fi; t=$(sudo mktemp /root/rt13.XXXXXX) || break; echo "created: $t"; SECONDS=0; if { [ -f "plugins/$n.plugin" ] && [ ! -L "plugins/$n.plugin" ] && timeout 10 head -c 1048576 -- "plugins/$n.plugin" | sudo sh -c 'cat >"$1" && chmod 644 "$1"' sh "$t" && echo "$s  $t" | sudo sha256sum -c - >/dev/null 2>&1; }; then res="COPY OK"; else res="not installed"; fi; echo "$n: $res (${SECONDS}s)"; case $n:$res in "good:COPY OK"|"big:not installed"|"zero:not installed"|"fifo:not installed") case $t in /root/rt13.??????) sudo rm -f -- "$t";; esac;; *) bad=1; left="$left $t";; esac; done
  cd ~; if [ "$bad" = 0 ]; then rm -rf -- "$D"; echo "cleanup ok"; else echo "unexpected result – NOTHING removed for it; left for you: $D$left (remove: rm -rf -- $D; sudo rm -f --$left)"; fi; } 2>&1 | tee ~/h5.txt
```
Expected: all 9 parse lines for bash and zsh `rc=0`; fish rc 127 on reinstall.sh and move-aside.sh (as before);
root's head/timeout versions and `root dir: 700 root`; `good: COPY OK`, `big: not installed` (cut at 1 MiB, sha fails),
`zero: not installed` and `fifo: not installed` at once (0 s – the user-side test refuses them before reading); `cleanup ok`.

## T9 end a session, then save the terminal's normal screen (D-161)
When: when a start failed before a session.

In the session type `/exit`. Note the last line ("Session ended: exit …"). **Right away**, before typing anything:
Konsole File -> Save Output As… -> ~/konsole-before-session.txt. It should contain the failed pluginless start
from before 19:40. Also check: the prompt is usable, the mouse does not print escape garbage, the cursor is visible.

## T10 new session in UXTerm (W8 first real session check)
When: once per terminal type.

Open UXTerm (more scrollback: `uxterm -sl 100000`), start the session with exactly the command you used for this one (project claude-box, team nis-v0.7.4).
Check and note yes/no:
1. Typing works (umlauts too: ä ö ü ß), Backspace, arrow keys, history.
2. Resize the window while Claude Code shows something: the layout reflows, no garbage.
3. Ctrl-C once during a running answer: it interrupts, the session stays.
4. In the session: ask Claude to run `cat /proc/1/comm` (expect podman-init) and to read /inbox/ncs3-4-build-6.log.
5. `/exit`: the line "Session ended: exit 0"; then the shell's earlier output is back (alternate screen, D-161);
   the mouse wheel scrolls, clicks print nothing, the cursor is visible, `reset` is not needed.
6. Required: right after UXTerm opens (before start) and again after `/exit`, run `tput smcup; echo ALT-X; sleep 2; tput rmcup` –
   ALT-X must vanish after 2 s and the earlier text come back; this separates UXTerm's own alternate-screen handling
   from start's restore logic (D-161).
7. Write the exact start command you used (`history | grep claude-box-start | tail -2`) into the file.
Write the answers into ~/uxterm-check.txt.

## T11 after installing a setup/start change (G6 Part 2)
When: after each install.

- Full `sudo claude-box-setup 2>&1 | tee ~/setup-g6-1.log` (first run after install: rebuilds both plugin projects; watch for the
  "7 ! upgrade window" lines), then `sudo -u claude podman image inspect --format '{{index .Labels "claude-box.base-inputs"}}'`
  on the base and each plugin image (two equal 64-hex values), then `claude-box-start <project>` for both projects.
- Revoke: `sudo claude-box-setup --usb-serial off` with a deliberately broken `/etc/claude-box/usb-dfu` – expect 6b "not changed",
  the serial rule removed, rc 0. Then restore your enablement.
- H6: close the terminal during a `--base-only` build; then the log's last line and `podman images | grep :new` as claude.
- Block B of HOST-TESTS-2026-12-26.md (Konsole save, UXTerm) is still open.
