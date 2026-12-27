# claude-box

A rootless-Podman security sandbox for running [Claude Code](https://claude.com/claude-code)
on your own machine with reduced blast radius: dropped Linux capabilities, a read-only
container root, no new privileges, a user namespace mapped to an unprivileged account, and
**allowlist-only** network egress through a filtering proxy.

> **Status:** This is a defense-in-depth harness, **not a security certification.** The
> scripts have been statically reviewed by three independent models (Gemini, ChatGPT, and
> Claude) and pass `bash -n` + `shellcheck`, but runtime/adversarial integration testing on a
> target host is still pending. Treat the isolation as *useful hardening*, not a proven
> escape-proof boundary. The scripts are commented in German.

## What's in here

| File | Role |
|---|---|
| `claude-box-setup` | **Root** installer. Creates the work/inbox/reviewed/teams directories with the right ownership and modes, builds the container image, writes the root-owned policy files, and (optionally) installs the USB-DFU udev rule. Run with `sudo`. |
| `claude-box-start` | **Unprivileged** launcher. Starts the hardened container for one project, brings up the filtering proxy, and enforces the locks. Run as your normal user. |
| `claude-box-review` | The git **hand-off / review** tool that moves work across the trust boundary (see *Threat model → A0* below) without ever letting the host git trust sandbox-controlled config or hooks. |
| `claude-box-team` | **Unprivileged** team builder. `claude-box-team build SPEC.md` turns one agent-team spec (a ```` ```team ```` block plus prose) into Claude Code agent files and the lead's preamble under `/srv/claude-work-teams/<team>-v<version>/`, with a `MANIFEST` of hashes; `list` verifies the built teams. Run as your normal user, never as root. |
| `plugins/` | **Image plugins**: one file per toolchain (`hello.plugin` is the test plugin). Installed by root into `/etc/claude-box/plugins/`, from the reviewed copy only. |
| `TRIED-AND-REMOVED.md` | Approaches that were tested and dropped, and why – check here before trying something again. |

## Isolation controls

- **Rootless Podman** — the container runs as an unprivileged user; no root daemon.
- `--cap-drop=ALL` — no Linux capabilities.
- `--security-opt=no-new-privileges` — no setuid privilege escalation inside.
- `--read-only` root filesystem — only explicit mounts are writable.
- `--userns=keep-id:uid=1000,gid=1000` — stable unprivileged mapping to the host account.
- **Resource limits** — memory and process caps (CPU/disk quotas are a known gap; see below).
- **Locking** — a global `--usb` lock, a per-project lock, a start lock, and a session lock,
  all closed before the container/proxy are handed control so they can't leak in.

## Network model (default-deny egress)

The container has no direct route to the Internet or the LAN. All egress goes through a
hostname-filtering proxy with an explicit allowlist; everything else is denied. A successful
Claude API self-test on start confirms the *allowed* path works — it does **not** prove that
all prohibited destinations are blocked. Network-layer (nftables) enforcement of
metadata/LAN/rebinding protection is the intended next step, so that a compromised proxy
still can't reach the host network.

## Filesystem model

- Only the **one selected project** is mounted into the container (at `/work`).
- A read-only `/inbox` carries images, files, and hand-off bundles *into* the sandbox.
- The sandbox account cannot create, rename, or replace sibling project entries.

## Threat model — A0: the host-git trust boundary

The central, non-obvious risk this project is built around:

> **Host git must never trust a repository the sandbox can write.** A `.git/config` or a hook
> under the sandbox's control can run arbitrary code **as your human user** the moment you run
> an ordinary `git` command in that directory (`core.fsmonitor`, `core.pager`, `core.sshCommand`,
> `diff.external`, `filter.*`, `textconv`, hooks, …). No container escape is required.

Mitigation, enforced by `claude-box-review`:

- The host **never** runs `git` inside the sandbox work tree. A **trusted** copy lives in a
  separate directory the sandbox account cannot read or enter (`0700`). Setup checks this (and
  your home, step 4) by really listing and entering the folder as `claude` (`ls`, so ACLs count),
  after a control on this host: a folder of `claude` must give access and a root-only one none,
  else setup aborts "the access probe is unreliable on this host" and prints the `ls`, `test` and
  `sudo` versions.
- Work crosses the boundary as a **`git bundle`** (data-only — no config, no hooks), fetched
  into a quarantine with object-integrity checks, inspected (symlinks, submodules, binaries,
  and dangerous paths are flagged), and only merged after you approve the exact commit hash.
- **Never `git push` into the sandbox repo** — that runs `receive-pack` and hooks there.

## Workflow (human-gated)

1. Claude Code works inside the sandbox and proposes commits.
2. You hand the work out via `claude-box-review` (bundle → quarantine → review).
3. **You** review the full diff and run `sudo claude-box-setup` to install — never merge or
   install from inside the sandbox.

**What to install after a merge.** The summary of `claude-box-review log PROJECT BRANCH` ends with
an *After the merge* block. Every command in it names its sources by absolute path in your
reviewed copy (`/srv/claude-reviewed/<project>/…`) and runs git as `git -C <that copy>`, so it
does the same from any directory you paste it in – never from a sandbox-writable cwd. Every
command line starts with a merge guard, `git -C <copy> merge-base --is-ancestor <commit> HEAD`:
pasted before the merge it does nothing but print `✗ not merged yet` (a guard per line, because
pasted lines run one by one). The lines use bash syntax (`{ …; }`, `! cmd`, `<(…)`, `$?`): paste
them into bash – the block says so right after the guard note; fish or `sh` would reject them, zsh is not
tested. What it prints: for a changed top-level host script
(any `claude-box-<a-z>`) `sudo install -m 755 <copy>/claude-box-… /usr/local/bin/` plus a `cmp`
line for each, and `sudo claude-box-setup` if setup changed; a script outside the known set
(`setup start review team shell`) gets its own install line after `# NEW host script – read it in
full before installing`. For a changed or new `plugins/<name>.plugin`:
`sudo install -o root -g root -m 644 <copy>/plugins/<name>.plugin /etc/claude-box/plugins/` (only
plugins a project uses), a `cmp` against the installed copy and `sudo claude-box-setup
--plugins-only` (or the one full setup run, if setup changed too); a new plugin (or a rename,
which shows as delete + add) gets a `#` hint to add its name to a project's line in
`/etc/claude-box/project-plugins`; a changed plugin gets a `#` rollback line that puts back the
pre-merge version and rebuilds: `git -C <copy> show <base>:plugins/<name>.plugin` into a temp file
`/tmp/claude-box-rollback.XXXXXX` (a fixed template in the sticky /tmp, never `$TMPDIR`), then `sudo install -o root -g root -m 644` of that file and setup, joined by `&&` – a failed
`git show` changes nothing and runs no setup (no `| sudo tee`, which would empty the installed file).
For a deleted plugin file: remove the plugin from its project's line in
`/etc/claude-box/project-plugins` first, then one command: setup, then a check that no
non-comment line still maps the name (`command grep`, no sudo – a failed sudo prompt can never
read as "not mapped", and an alias or shell function named grep is skipped; setup creates the file root-owned, mode 644), then
`sudo rm -- /etc/claude-box/plugins/<name>.plugin` – the file goes only if setup succeeded AND
the name is no longer mapped (otherwise `✗ still mapped … – unmap first`; an unreadable or
missing mapping file also keeps it: `✗ cannot read … – kept`, with the manual remedy: check as root
with the printed count `sudo grep -cE -- '…' /etc/claude-box/project-plugins` (0 = not mapped; a
number > 0 = mapped; nothing or an error = unknown: sudo or the file failed), then `sudo rm -- <file>` by hand; or, as start needs the mapping readable by you (setup creates it
644), `sudo chmod 644 /etc/claude-box/project-plugins`, then paste the line again). A deleted plugin or
script that was a symlink or submodule entry was never installable: only a `#` note. A changed
`claude-box-team` gets a note: teams built before keep the
old builder's files until `claude-box-team build <SPEC.md> --rebuild` (as you), and a change to the
MANIFEST format needs the matching `verify_team` change in `claude-box-start` (check both). File names come from the sandbox: a `plugins/….plugin` path whose name setup would refuse
(`[a-z0-9][a-z0-9-]{0,31}`), a top-level `claude-box-*` name outside `claude-box-[a-z]+`, a
symlink, a submodule entry and a deleted script are never put into a command – they are
listed as `#` lines, shell-quoted (at most 20, then `… and N more`). Valid names are capped the
same way per class (NEW host scripts, installed plugins, deleted plugins: at most 20 each); for the
rest nothing is installed or removed, one `# … and N more …` line gives a `git -C <copy> diff
--name-only …` command that lists ALL paths of that kind in the change – also the 20 shown, refused
names, symlinks and submodule entries (scripts: `--diff-filter=AMT`, so no deleted ones). For
deleted plugins that line also says: before any `rm` by hand, unmap the plugin first and check that
no project line still maps it, with a printed `n=<name>; command grep -Eq -- "…($n)…" …; echo $?` template
(put the name in for `<name>`; only 1 = not mapped – the setup line's check names only the 20 shown;
pasted unfilled, `n=<name>;` is a bash syntax error, so nothing runs and no false "1" is printed). Test: `bash tests/review-mock.sh`.

## Setup runs

- `sudo claude-box-setup` (no options) runs every step and builds the proxy, base and plugin
  images (from the podman cache); `--update` rebuilds them without cache, `--plugins-only` builds
  only the plugin images, `--base-only` only the proxy and base image (step 7 skipped; see "Image
  plugins").
- **Device-only run:** `--usb-dfu …` and/or `--usb-serial …` (also `off`) **alone** – no other
  option, any other option makes it a normal run – run the checks
  and steps 1–6c (user, folders, network settings, the udev rules) and then stop – no proxy, base
  or plugin image is built or changed, `/etc/claude-box/project-images` and the build records stay
  as they are; setup then prints
  `devices only – proxy, base and plugin images unchanged (base image built <time>; rebuild: sudo claude-box-setup)`,
  `Start with: claude-box-start` and, as every logged run, `log: <path>` as the last line. The
  build time (podman's `Created`, `unknown` if unreadable) shows a base image older than your last
  change to setup.
  It needs an installed, current box and aborts before changing anything otherwise, each with its
  own hint: user `claude` missing; claude's runtime dir `/run/user/<uid>` missing (linger) or
  `podman info` failing as claude (reported as such, not as a missing image); the base or proxy
  image missing (first install); the base image's `claude-box.pins` label differing from the
  script's pins (pins bumped, not rebuilt yet); its `claude-box.base-inputs` label differing from
  the hash of this script's base input files (Containerfile, `managed-settings.json`, `box-entry`
  changed without a pin bump, e.g. by a newer reviewed setup – as `--plugins-only` checks it). Then
  run plain `sudo claude-box-setup` first and the device command again. "Current" is checked only
  that far: the proxy image has neither label, so a proxy built from an older Alpine pin (or an
  older setup) is not detected, nor what the base build downloads (apt packages: `--update`) – a
  device-only run does not refresh them; plain `sudo claude-box-setup` does. Neither a plugin file, the mapping nor
  `project-images` is read in a device-only run. Combined with `--update`, `--plugins-only` or
  `--base-only`, the device options are applied (steps 6b/6c) and the images are built as that
  option says – e.g. `--base-only --usb-serial …` builds the proxy and base image, applies the
  serial list and skips step 7 (its report as in a plain `--base-only` run); it is not a device-only
  run, so the installed-box checks above do not apply to it. `--plugins-only` and `--base-only`
  still exclude each other, also with device options. There is no single run for "cached full
  build + device change": `--update` rebuilds without cache, `--plugins-only` skips the proxy and
  base images and `--base-only` skips the plugin images, so use two runs – plain
  `sudo claude-box-setup`, then the device command (or the other way round).
- **Revoke-only run:** a device-only run whose device arguments are **all** `off`
  (`--usb-dfu off`, `--usb-serial off`, or both) only removes an enablement and never waits for a
  rebuild. What it still needs, exactly: run as root via `sudo` from a root-only copy (step 0), the
  run log's checks (an unsafe log folder aborts, one that cannot be written does not – see Run log
  below – and `tee -p` must work), the setup lock (another setup run that is still
  running blocks it: "another claude-box-setup is running"), `udevadm`, and `/etc/claude-box` a
  root-owned folder nobody else can write (or absent). It does **not** need user `claude`, podman
  (nor its version), `newuidmap`, `visudo`, `loginctl`, set PINS, the folder checks of steps
  4c/4d/4e, or current images (`podman info`, images present, `pins` and `base-inputs` labels), and
  skips steps 1–6. It removes the udev rule and `/etc/claude-box/usb-*` file of each class given
  `off` (steps 6b/6c); the other class is not touched – its stored file is not read, so a broken
  `usb-dfu` does not block `--usb-serial off` and a broken `usb-serial` does not turn
  `--usb-dfu off` into an ABORT (6b/6c print `not changed`). It ends with
  `devices only, all 'off' – steps 1–6 skipped, images not checked or changed (rebuild: sudo claude-box-setup)`.
  A stale, older (e.g. built by main's setup, without labels) or broken image store does not block
  it. Any `VID:PID` argument keeps the full checks; when they abort for a stale base image, the
  hint names the route without a plugin rebuild: `sudo claude-box-setup --base-only --usb-… …`
  (the same device options).
  **Manual route**, when setup itself is blocked (one of the needs above fails, or another setup
  run is still going – it can take hours, and its lock stays until it ends; meanwhile start still
  passes the device): remove the rule and the stored file, then reload and re-apply the rules –
  `sudo rm -f /etc/udev/rules.d/71-claude-box-dfu.rules /etc/claude-box/usb-dfu` (USB/DFU) and/or
  `sudo rm -f /etc/udev/rules.d/72-claude-box-serial.rules /etc/claude-box/usb-serial` (serial),
  then `sudo udevadm control --reload` and `sudo udevadm trigger`. start reads the enablement from
  the stored file, so a new session gets no device of that class; a session already running keeps
  what it got at its start until it ends (re-plug the device to reset its node). The other setup
  run's lock stays until that run ends; it re-enables the device only if it has not reached step
  6b/6c yet and was started with that device's `VID:PID` option (its image builds come after 6c,
  so a run that has been building for a while is past them) – check the removal once it has ended.
  (The manual route is NOT host-measured.)
- **Run log:** every setup run (any options, also an abort or Ctrl-C; exceptions below) writes a copy of its terminal
  output to `/var/log/claude-box/setup-YYYYMMDD-HHMMSS.log` (the name in UTC, so names sort by time
  also across a DST change; folder `root:root 0750`, file `0600`:
  read it with `sudo less`). Line 1: start time (ISO 8601 with zone), setup's sha256 and path, the
  options; last line: end time, duration in seconds and `done` or `ABORT <exit code>` (130 =
  Ctrl-C). The terminal's last line names the file: `log: /var/log/claude-box/setup-….log` (also
  after an abort and in a device-only run). The installed setup has no VERSION file, so line 1
  names the script by sha256; to find its commit in your reviewed copy (absolute paths, so it does
  not matter which folder you run it in – never take the work folder's copy):
  `sha256sum /srv/claude-reviewed/<repo>/claude-box-setup` (the checked-out commit), or for older ones
  `git -C /srv/claude-reviewed/<repo> log --format=%h -- claude-box-setup | while read -r c; do git -C /srv/claude-reviewed/<repo> show "$c:claude-box-setup" | sha256sum | grep -q '^<sha256> ' && echo "$c"; done`. Step 7 prints `[HH:MM:SS]` lines per project when the
  sys, bodies and final builds, the image checks and the verify start, and when the image is
  recorded. The newest 20 logs are kept, older ones (only files named exactly like that) are
  deleted; aborted runs (also a mistyped option or `--show-updates`) count toward the 20, so a
  series of failed runs can push out the log of the last good one – copy a log you want to keep.
  Setup aborts before changing anything if `/var/log/claude-box` is a symlink, not a folder, not
  root's or writable by others, or if `/var/log` is not root's or is world-writable. A
  **group-writable** `/var/log` is allowed (Ubuntu's default is `root:syslog 0775`); a member of
  that group (the syslog daemon's) can rename `/var/log/claude-box` at any time. So setup checks
  the folder, then opens it **once** and checks the folder it holds (root's, writable by nobody
  else, still the one at that path); it prunes and creates the file only through that held folder,
  and writes the file only through its own descriptor (line 1, `tee`, the last line) – nothing is
  reopened by path, so a folder swapped during the run gets nothing. Accepted residual: that group
  can still rename the folder away (the logs then sit under another name, and the `log:` line names
  the old path) or move **another** folder that is root's and writable by root alone into its place
  before a run – setup then writes and prunes exactly-named `setup-….log` files there.
  If the log cannot be created or written – `/var/log` full, out of inodes or read-only, or the
  folder missing and not creatable – setup warns (`! Warning: run log: …`) and runs on **without**
  a log, so e.g. `--usb-dfu off` still works; the terminal's last line is then
  `run not logged: <reason>` (a file whose first line could not be written is removed again). The
  terminal's last line reads `log: <path> – INCOMPLETE: <why>` if `tee` reported a failed write
  during the run (its exit status is not 0 – e.g. the disk ran full; the log keeps that gap even if
  space came back before the end; or only the terminal copy failed, e.g. the terminal went away –
  tee's status cannot tell which, so the reason reads `tee reported a write error (log or
  terminal)`), if `tee` is still running 5 s after setup's end (a leftover
  child holds its pipe; later output may be missing), if `tee`'s status cannot be read
  (`tee status unknown` – a gap cannot be ruled out), or if the log's last line could not be
  written. The `tee` reasons are written into the log's own last line too
  (`… end, <n> s, done – INCOMPLETE: <why>`). A Ctrl-C does not stop `tee` (it ignores INT, TERM and HUP, set by a fresh bash right before `tee` starts: bash 5.3.9 left SIGINT not ignored in the old form, measured on Ubuntu, D-250); a `tee` that died anyway is restarted for the `✗ interrupted` line, the cleanup and the last line, which then reads `INCOMPLETE: the log tee ended before setup …`. An unsafe
  folder state (above) still aborts.
  Not logged (no file, no `log:` line): a run stopped by the very first checks (script placement,
  not run via sudo), and a run stopped while the log is being set up – an unsafe log folder (above),
  no working `tee -p`, setup's own file not readable for the hash – or one run unlogged as above. Setup's
  stdout and stderr both reach the terminal through `tee` (same text; `2>` of the caller no longer
  separates them), so programs started by setup see a pipe, not a terminal. If setup's output is
  piped into a reader that quits early (`| head`), setup and the log carry on to the end; a hangup
  aborts setup (130) as before.

## USB-DFU passthrough (optional, off by default)

An optional mode passes a single USB device through for firmware (DFU) work. It is **disabled
by default** and gated by a root-owned policy. **Residual risk:** USB firmware can re-enumerate
a device as a keyboard/storage/network interface (BadUSB); VID:PID alone is not a safety
guarantee. Mitigating that is a host-side decision (e.g. USBGuard, a disposable host) and is
out of scope for these unprivileged scripts.

## Serial-port passthrough (optional, off by default)

`sudo claude-box-setup --usb-serial VID:PID[:SERIAL]` enables a USB serial port (`/dev/ttyUSB*` or
`/dev/ttyACM*`, a dev board's USB-UART bridge or its native USB port); `claude-box-start --serial`
then passes exactly that tty into the box (combinable with `--usb`). Repeat the option to enable
up to four boards, e.g. two that talk to each other – the given list replaces the old one as a
whole, and `--serial` passes one tty per enabled board that is plugged in (missing ones are
skipped with a notice):

    sudo claude-box-setup --usb-serial 2886:8045:3712289D886D0781 --usb-serial 303a:1001:58:E6:C5:19:A1:F8

The box gets serial data and DTR/RTS only – not the raw USB device – so it can read logs and
flash the chip behind a USB-UART bridge, but not reprogram the bridge (measured: flash and log
capture from a box session through a CP2102N bridge, D-50, D-68; `idf monitor` without a terminal
never exits and by default resets the chip – use `timeout N idf -p PORT monitor --no-reset
</dev/null`, D-50, D-68). A native-USB port (the
chip's own `ttyACM`) is different: a reset re-enumerated an nRF board and the port was lost (see
below); expected also for flashing or bootloader entry from inside the box – restart the session,
or flash from the host. ESP32 USB-Serial-JTAG is not tested. The BadUSB caveat above applies to the target chip if it has its own USB port. Your host
user keeps access to the ports (dialout/uucp group), e.g. to flash from the host. Do not enable
the same board for `--usb-dfu` and `--usb-serial`.
Give each device's USB serial number (it may contain `:`, ESP32 native USB uses its MAC): common
bridge VID:PIDs (CP210x, CH340, FTDI) are shared by countless devices, and without it any of them
plugged in is handed to the box. Two entries that could match the same port are refused, so two
identical boards without a serial number (or with identical serial numbers) cannot both be
enabled – that is unsupported; use boards or adapters with unique serial numbers. Start prints
manufacturer/product/serial of every port it passes through.

`claude-box-start --list-serial` (read-only, no root, nothing started) lists every
`ttyUSB*`/`ttyACM*` with its VID:PID, serial number (sysfs and udev's `ID_SERIAL_SHORT`), node owner
and the enabled entry it matches, and warns about boards that cannot be pinned (no serial number,
characters udev rewrites, multi-port adapters). Adding a board is **opt-in**: it prints a
*base command* that holds only the valid enabled entries (`Base command (keeps the enabled list):
sudo claude-box-setup --usb-serial …`, or just `sudo claude-box-setup` with none), and below it one
*candidate* row per connected port that no entry matches – tty, USB port path (e.g. `1-3` or
`1-3.2`), manufacturer/product and its own `--usb-serial VID:PID:SERIAL` token. Append only the
tokens of **your** boards to the base command; the list you give replaces the enabled one as a
whole (hence the base command), at most four entries in total. A port is a candidate only if it
can be pinned to its serial number and the pinned entry cannot match another connected device: no
other device has the same VID:PID and serial number, and (udev asked) none with the same VID:PID
has a udev `ID_SERIAL_SHORT` equal to that serial number, or an unknown one while it has a serial
number. Two boards of one type with different serial numbers are both candidates. A bare VID:PID
is never a candidate. Nothing tells an unrelated adapter of the same type (Zigbee stick, UPS cable,
3D printer) from your board: if unsure, unplug one board and run `--list-serial` again – the port
path shows the physical USB port; not a board that a running `--serial` session or a host program
is using (it loses its port). The base command and the replaces-the-list note are printed whenever
the enabled list is valid or absent, also when there is nothing to add (`Nothing to add: …`) – for
enabling a device from the notes by hand. With an invalid or untrusted enabled list it prints
neither a base command nor candidates.

When a new `--usb-serial` list replaces a stored one, setup prints before writing which stored
entries are `removed:`, which are `kept:` and which are `added:` (notice only; the change is made).

If a `--serial` session is running, `sudo claude-box-setup --usb-serial …` warns that the change
reaches it only after a restart. It looks for the session's lock only in the default runtime
directory `/run/user/<uid>`: a session started with a different `XDG_RUNTIME_DIR` is not seen, and
then there is no warning.

**Re-enumeration:** the box gets each tty once, at start. Observed 2026-12-14 with an nRF
native-USB board after a reset (and after unplug/replug): the box kept a dead node (`c---------
nobody nogroup`, Permission denied) – also when the board, or another device, later got the same
`ttyACMn` number. So when a board re-enumerates the port is **lost until you restart the
session**. Expected, not tested: the same for flashing or bootloader entry of a native-USB port
from inside the box. ESP32 USB-Serial-JTAG (303a:1001) is not tested. The mechanism is probably devtmpfs resetting the removed node (not verified against
kernel source). Measured on one bridge only: a CP2102N (10c4:ea60, ESP32-S3 DevKitC-1) stayed usable in the same
session while the chip behind it was flashed and hard-reset from the box – `idf -p … flash` rc 0 in
8–9 s, later reads on the same `/dev/ttyUSB0` worked (per decision log D-50, D-59, D-68); no re-enumeration was
logged in those runs. CH340 and FTDI: expected, not tested.

Test the serial-port list and match logic without hardware or root: `bash tests/serial-mock.sh`
(mock sysfs, stubbed udev; real udev, `/dev` nodes and re-enumeration need the host test).
Test the notes start prints when `/inbox` is not mounted: `bash tests/inbox-mock.sh` (stubbed
`as_claude`; real ACLs need the host). Start probes the inbox by listing it as `claude`
(`ls -A <inbox>/.`, which needs read and search), not with `test -r`/`-x`: coreutils' `test`
reported an ACL-only folder as unreadable although `claude` could list it.

**Files you move into the inbox may be unreadable in the box.** Setup's default ACL on the inbox
only covers files *created* there. A file moved in (`mv`, or a browser saving to another folder
first and moving it) keeps its own mode and gets no ACL entry for `claude` – e.g. a `640` zip shows
in `/inbox` but cannot be read. A plain `cp` (not `cp -a`/`-p`) creates a new file that gets the
default ACL, but the ACL mask is limited by the source's group bits: it works only if the group can
read the source (e.g. `640`). Measured on Ubuntu (GNU cp 9.7, 2026-12-25, D-110): a copied `600` file
showed `user:claude:r-x #effective:---` (unreadable), a copied `640` file `#effective:r--` (readable).
Otherwise, or for anything moved in, grant read afterwards: `setfacl -m u:claude:r <file>`
(directories: `setfacl -R -m u:claude:rX <dir>`); `setfacl -m` recalculates the mask.

**Warnings pause the start.** If start printed any warning (a line beginning with `! ` – the
`/inbox` and proxy notes, `--recover`, `--team` without a project, the `--usb`/`--serial`
passthrough notices, `--serial: … is not connected – skipped`), it says how many and waits for
Enter before Claude starts and clears the screen. Input typed before the prompt (e.g. Enter pressed
during the self-test) is discarded first. Only an empty line (plain Enter) continues; any other
reply, Ctrl-C or end of input aborts without starting the container. The device, project-folder
and team re-checks run after that pause, right before `podman run`; the network self-test, the
proxy-match note and the `/inbox` decision run before it. A start holds the start lock from its
first-session (home wipe) decision until right before `podman run`, so a second start meanwhile –
e.g. while the first sits at this prompt – prints `Waiting: another claude-box start is in progress …`
and waits (Ctrl-C gives up). A session that ends meanwhile waits at most 5 s for that lock, then
leaves the shared proxy running for the waiting start (`Proxy left running – …`). The project,
`--usb` and `--serial` locks are taken before that and held through the pause as well, so a second
start of the same project or with the same device option aborts at once (its text names this case:
`… or another start … is still running – e.g. waiting at its warning prompt`). Only `warn` lines
count: messages that podman, sudo or another program print themselves are not counted and do not
pause the start. There is no option to skip the pause, and input that is not a terminal is treated the same way: a
wrapper or script whose start prints a warning aborts at end of input (e.g. `< /dev/null`) or when
lines keep arriving (`input keeps arriving`), and an empty line that arrives after the 0.5 s drain
confirms – check such wrappers after an upgrade. Test: `bash tests/warn-mock.sh`.

## Session file

Each session gets a generated `/etc/claude-code/CLAUDE.md` (Claude Code's managed memory,
read-only) that tells it the facts of this session: project and `/work`, `/inbox`, whether the
home was wiped, shared with a running session or kept (`--recover`), the passed-through USB
device and serial port, the image ID and the start time. Only values the start script has
validated or read from root-owned config go in – no device descriptor strings, nothing the
sandbox controls. The file lives in `claude`'s `/run/user` directory and is removed when the
session ends.

The box runs in the host's time zone (`podman run --tz=local`; the image itself is UTC), so
times in logs, file listings and commits match the host clock. The plugin verify run uses the
same option.

## Image plugins (per project, optional)

A project can get toolchains prebuilt into its own image (e.g. nRF Connect SDK and ESP-IDF side
by side). `/etc/claude-box/project-plugins` (root) maps a project to plugins, one line each –
`myproject: hello` – in build order. Each plugin is one file `/etc/claude-box/plugins/<name>.plugin`:
a header of `# @key: value` lines (`name`, `version`, `depends`, `apt`, `env`, `path`, `git-safe`,
`writes`) that setup **parses but never runs**, and a bash body with `build` (runs in the image
build as root; writes below `/opt/<name>` and adds only the entries its `@writes` declares) and `verify`
(runs like a session: user `box`, read-only system, no network), and optionally `smoke` (run by
you in a session; setup never calls it – see *Smoke tests* below).

**Installing a plugin file:** as root, from your reviewed copy only – run it in that copy's folder
under `/srv/claude-reviewed/<repo>` (only you, no claude; setup step 4d), never in the work folder
`/srv/claude-work/<project>`, which the sandbox can write – with mode 644:
`sudo install -m 644 plugins/<name>.plugin /etc/claude-box/plugins/` (owned by root, readable by
everyone, writable by root alone; run by root, this is the same as the
`sudo install -o root -g root -m 644 …` in `docs/plugin-workflow.md`). This first-install line
stays plain (G6 F.9): you run it in the reviewed folder you just checked, which only you write, and
`claude-box-review` reports committed symlinks (mode 120000); the hardened form below is for
start's printed reinstall line, which may be pasted later and in a folder you did not just check. **Reinstalling** a file a project's image was built from (it was
removed by mistake – `claude-box-start` aborts and prints this line with the values filled in):
in the same reviewed folder, your shell reads the file once and root writes it into a root-only
temp file (root never opens your path; G6 Bishop B.1), checks the
sha256 recorded in `/etc/claude-box/project-manifests/<project>` (`plugin: <name> <version> sha256 <hex>`)
on **that copy**, and only then moves it into place –
`t=$(sudo mktemp /root/claude-box-reinstall.XXXXXX) && { [ -f plugins/<name>.plugin ] && [ ! -L plugins/<name>.plugin ] && timeout 10 head -c 1048576 -- plugins/<name>.plugin | sudo sh -c 'cat >"$1" && chmod 644 "$1"' sh "$t" && echo "<hex>  $t" | sudo sha256sum -c - && sudo mv -f -T -- "$t" /etc/claude-box/plugins/<name>.plugin || { sudo rm -f -- "$t"; false; }; }`.
(This pipe form is NOT host-measured yet – H5: sudo-rs, bash and zsh.) It fails ("not installed")
when your reviewed copy has moved past the version the image was built from (G6 D-opus.5): find
the commit whose file has the recorded sha256 –
`git log --format=%h -- plugins/<name>.plugin | while read -r c; do git show "$c:plugins/<name>.plugin" | sha256sum | grep -q '^<hex> ' && echo "$c"; done`
– and run the line from a checkout of it in a fresh folder of your own (in the reviewed folder:
`wt=$(mktemp -d) && git worktree add "$wt/old" <commit> && cd "$wt/old"`; afterwards
`git worktree remove "$wt/old"`; not a fixed path such as `/tmp/old`, which another local user
could create first – G6 D-opus.4; NOT host-measured). Only a regular file that is
not a symlink is read, at most 1 MiB (plugin files are KB-sized;
a larger one is cut and then fails the sha256), within 10 s: a `plugins/<name>.plugin` that is a
symlink to `/dev/zero` or a FIFO fails at once instead of filling `/` as root or hanging (G5-RT2
D-opus.10). The 10 s count for your `head`, which runs while `sudo sh -c 'cat …'` starts: if sudo
asks for your password there (cached credentials expired between the `sudo mktemp` and the pipe)
and you take longer than 10 s, a file larger than the pipe buffer is cut and the line ends in
"not installed" without naming the cause – run it again (G6 R-opus.4, Bishop N.2; NOT
host-measured, the pipe buffer size is from memory). `head` opens the path with your own rights:
in a folder someone else can write, a swapped-in symlink to a serial port you may open (e.g. via
the dialout group) could toggle its DTR (from memory, NOT host-measured) – one more reason to run
the line only in your reviewed folder (G6
Bishop N.1). If the line is interrupted (Ctrl-C at a sudo prompt), a root-only copy may be left
in `/root`: `sudo sh -c 'ls -l /root/claude-box-reinstall.*'`, remove with
`sudo sh -c 'rm -f /root/claude-box-reinstall.*'` (start prints this too; the quotes let root's
shell expand the `*` – yours cannot list `/root`, so a bare `sudo rm -f /root/…*` removes nothing;
this explanation is NOT host-measured – `/root`'s mode and the bare form's result in bash and zsh
were not recorded, H5, G6 R-opus.3).
Start's move-aside lines (a plugin file, its folder or a build record that is a symlink or not
root's) print `moved to: <folder>`; to find such folders later:
`sudo sh -c 'ls -la /root/claude-box-aside.*'` (nothing is deleted there automatically). Start's abort texts mark their printed lines with
`paste into bash (or zsh) – not fish or sh` (D-opus.11; `claude-box-review` prints no such note).
Measured on Ubuntu (D-183) on the 41e3811-era lines: fish 4.2.1 refuses the `x=$(…)` lines; zsh
5.9 and bash 5.3.9 parse them (only a toy line was run in zsh) – the full lines were not run in zsh
or bash there, and `sh` was not tested. The current lines (the pipe form of the reinstall line, the
move-aside lines with `&& echo "moved to: $d"`) were not re-parsed (NOT host-measured, H5; G6
R-opus.2).
Checking the source first and then installing it by path would read it twice – a writer of the
folder could swap it in between (G5 D-opus.6); checking the copy root installs makes a swap fail
the check or come too late. The line start prints first creates a missing folder (`sudo mkdir -m 755`) and checks and fixes
the folder (as the guarded mode fix below), so the reinstalled file does not fail again on the
folder. If the record has no sha256 for it, there is nothing to check against: install a reviewed
version, then `sudo claude-box-setup --plugins-only`. The folder `/etc/claude-box/plugins` is
root's, mode 755, as setup creates it (step 6). A missing folder is not recreated by a setup run
while a project is mapped – setup reads the plugin files before step 1 and stops – so create it
first: `sudo mkdir -m 755 /etc/claude-box/plugins`. Setup refuses a plugin file that is a symlink, not owned by root or
writable by group or others; `claude-box-start` checks the same as you, so it must also be readable
by you – a file installed with mode 600, which setup (root) accepts, blocks the project's sessions
until you fix the mode. Inspect first (`ls -ld -- /etc/claude-box/plugins /etc/claude-box/plugins/<name>.plugin`):
a symlink or a file or folder not owned by root – remove it and reinstall as above (chown and chmod
follow symlinks; a removed folder means reinstalling each plugin file in it); otherwise use the
guarded command `claude-box-start` prints in its abort (it checks and fixes the folder first, then
the file). Start checks what setup checks (`root_policy`: owner root, writable by nobody else, no
symlink), plus readable by you – modes 644/755 are what the install commands and setup use, not a
requirement in themselves. The build record `project-manifests/<project>` gets the same guarded
fix in its abort.

**Plugin builds are trusted.** A plugin's `build` runs as root in the build container with the
host network (like `apt-get` in the base build), and its `@apt` packages are installed like the
base image's. Review a plugin file and what it downloads as you would review root code, and
install it only from your reviewed copy.

**Base only, or plugins only.** `sudo claude-box-setup --plugins-only` builds only the plugin
images (step 7); the proxy and base image stay as they are (it aborts if the base image was built
with other pins or other input files than the script's – its `claude-box.base-inputs` label, see
T7b). `sudo claude-box-setup --base-only` is the mirror: steps 1–6 and
the proxy and base image, **without step 7** – no plugin image is built, verified or removed,
`project-images` and `project-manifests/` stay as they are, and `project-plugins` and the plugin
files are not even read (a broken plugin does not block a base rebuild; start and the next run
without `--base-only` check them as usual). The two options exclude each other (setup aborts before
it changes anything). Consequence of `--base-only` with a **pin bump** (Debian base, Claude Code,
installer) or a **changed base file** (the base Containerfile, `managed-settings.json`, `box-entry`):
every plugin image still carries the old `claude-box.pins` or `claude-box.base-inputs` label, and
start **refuses** it (T7b, below) until `sudo claude-box-setup --plugins-only` rebuilds it. Step 7
therefore compares each `project-images` entry's two labels with the live base image's labels – what
start compares (pins first); a base label other than this run's is a loud warning – and lists the
projects with old pins or base inputs and that fix, or says `none`
(the lists are `project-images` entries: start also needs a project's line in `project-plugins`;
if that file is missing while plugin images exist, setup does not create the
empty template – in no mode – but says to put it back). The labels stay with the images, so this
holds across runs: a later cached `--base-only` run lists those projects again. What the labels do not see is what a build downloads – packages
(the `--update` refresh) and the Claude installer's payload. So setup still compares the base
image's ID before and after the go-live: with equal labels and an unchanged ID the projects are
named with `✓` (start runs them; packages are not compared – after a `--base-only --update` run,
`sudo claude-box-setup --plugins-only`); with a changed (the `--update` refresh, a rebuild without
cache) or unreadable ID they are listed with `!` – start runs them with the packages of their own
last build until `sudo claude-box-setup --plugins-only` rebuilds them.

`sudo claude-box-setup [--plugins-only]` (not `--base-only`) reads the mapping and the files once
before it changes anything, then builds three images per project:

1. **sys** – the base image's lines up to the Claude Code install, plus one `apt-get install`
   layer per plugin with `@apt`;
2. **bodies** – on top of sys, each plugin's file and its `build` run (`/tmp` and `/var/tmp`
   are emptied after each);
3. **final** – on top of bodies, the Claude Code install, the plugins' `safe.directory` entries
   (emitted just before the fixed rules), the fixed rules (as in the base image), and the plugins'
   `ENV` and `PATH` as the very last lines – no build step runs with a plugin's environment or
   PATH. The `@path` folders are **appended** to the system PATH (`ENV PATH=$PATH:<paths>`, in
   line order): a system program always wins over a plugin's name.

Between 2 and 3, `podman diff BODIES SYS` of the two image IDs (what bodies has relative to sys;
podman, not the image's programs) must show only allowed changes:

- anything at or below `/opt/<name>` of a plugin on the project's line;
- **new** paths at a path a plugin declares with `# @writes: …` (single spaces). A declared path
  is exactly one entry directly in `/etc`, `/usr/share`, `/var/lib` or `/opt` – e.g.
  `/usr/share/hello` – never another plugin's `/opt/<name>` on the same line, and never on, below
  or above a protected path (`/etc/claude-code`, `/etc/claude-box`, `/etc/passwd`, `/etc/sudoers`,
  `/etc/ld.so.*`, `/etc/netrc*`, `/etc/ssl`, `/etc/alternatives`, `/etc/python3*`, `/etc/apt`,
  `/usr/local`, `/usr/lib*`, `/usr/share/perl*`, `/usr/share/git-core`, `/var/lib/dpkg`, …).
  Only additions count: changing or deleting an existing file there (`C`/`D`) stops the build;
- `C` on `/tmp`, `/var/tmp`, and `C` on a folder above an allowed path – only when the same diff
  has an allowed change below that folder.

Anything else stops the build with the offending diff lines listed (sanitised: non-printable
characters as `?`, at most 40 lines). A new
folder shows up as its top folder only, which is why a declared path is the top entry a plugin
creates. Declared paths a build actually used are printed and recorded (`writes: <path> (declared
by <plugin>)` – the diff covers all bodies together, so a change is attributed to the plugin that
declared the path, not to the one that wrote it). Libraries,
environment and configuration a toolchain needs go into its wrapper scripts in `/opt/<name>/bin`,
not into the system.

The final image is then checked with host tools on the mounted image (every scan's status is
checked; a failed scan stops the build): the Claude binary has the base build's bytes,
`/etc/claude-code` and `/etc/claude-box` are exactly what the Containerfile creates, every changed
folder outside `/opt/<name>` is still a real folder owned by root with mode 755 (`/tmp`, `/var/tmp`:
1777), each `/opt/<name>/.plugin` is the reviewed plugin file (its sha256), no setuid/setgid file
below `/opt` or a `@writes` path, no symlink below `/opt` or a `@writes` path resolves (inside the
image) into `/tmp`, `/var/tmp`, `/home`, `/root`, `/work`, `/run`, `/dev/shm`, `/proc` or `/sys` or
dangles (targets that exist only at run time are fine – exactly `/dev/null`, `/dev/zero`,
`/dev/full`, `/dev/random`, `/dev/urandom`, `/dev/tty`, `/dev/std{in,out,err}`, `/dev/fd/<digits>`,
`/proc/self/fd/<digits>` and `/proc/self/exe` as absolute targets; anything else, e.g.
`/proc/self/root/…` or a path with `..`, is resolved like any target), no
text file there names the discarded build HOME `/tmp/h/` (binary files and the `.plugin` files are
not scanned), every `@path` folder exists, user and
group `box` are 1000, no name in a plugin's `@path` folder is also in `/usr/bin`, `/usr/sbin` or
`/usr/local/bin` (or in `/bin`, `/sbin`, `/usr/local/sbin` when those are real folders, not
symlinks) – with `@path` appended it would be a dead wrapper that never runs –, and no name is in
the `@path` folders of two plugins on the line. **Wrapper rule:** a plugin exposes only its own names
in `@path` (small wrapper scripts in `/opt/<name>/bin`, e.g. `west-ncs`, `idf`) – never `git`,
`python3`, `cmake` or `claude`, and never a name another plugin exposes. A name the system does not
have yet (e.g. `cmake` without the `cmake` package) is not caught by the system check – it is still
against the rule. Then the image's `claude --version` (time-limited; a run that fails is reported with podman
run's exit code and podman's message, a different version as such) and every plugin's `verify`
run, and only then is the image ID
recorded in `/etc/claude-box/project-images`, with a build record in
`/etc/claude-box/project-manifests/` (incl. the IDs of its sys and bodies images). When a project
is no longer mapped – checked only after every mapped project was built and verified – its image
name is removed, its image and its sys/bodies images are removed unless still used, and its record
is archived to `/etc/claude-box/project-manifests/.unmapped/<project>.<UTC time>` (out of the
download baseline). If the tag cannot be removed or podman refuses to remove the image, the
record stays (the image ID is printed) and the next run tries again. A missing
`/etc/claude-box/project-plugins` unmaps nothing (step 7 says `no mapping file`, then a notice);
to unmap every project, leave it empty. A full or `--plugins-only` run checks
`/etc/claude-box/project-images` (root's, not a symlink) before step 1, together with the mapping:
a bad one aborts before anything changes (`--base-only` only reports it, in step 7).
Setup writes the empty template of that file only on a first install: while `project-images` or
`project-manifests/` exists, no run (full, `--plugins-only` or `--base-only`) creates it, so a
missing file keeps unmapping nothing until you put it back from your reviewed copy – or create
it on purpose (an empty file with the line `# unmap-all` unmaps every project in the next run).
An **existing** `project-plugins` that maps no project while `project-images` still has entries
(emptied or truncated by mistake) makes a full or `--plugins-only` run abort before step 1 –
restore the file from your reviewed copy, or, to unmap every project on purpose, add the line
`# unmap-all` to it (a comment, so start ignores it; it may stay – it only allows an empty mapping).
When a project's image is replaced, the previous image and its sys/bodies images go the same way.
If podman refuses because a container uses the image (also a stopped or leftover build container),
setup names the container and prints `sudo -u claude podman ps -a --external --filter id=<ctr>` and
`sudo -u claude podman rm <ctr>` – run the latter only if it is not a running session.
Base builds (full and `--base-only` runs): before the proxy build, setup needs at least 2 GB free in
claude's podman storage (the floor of step 7's per-project check) and aborts with a hint otherwise;
a failing `podman info` in step 6 aborts with its own hint. If a proxy or base build aborts, the
`:new` names are untagged and leftover build containers on the pinned Debian base are removed (as
after a plugin build); `--base-only`'s step 7 removes such leftovers too (no image is removed).
The proxy or base image that was already built in that run is **not** removed: once `:new` is
untagged it stays as an untagged (`<none>`) image and holds disk space until you remove it (G6
S-sonnet.7, not automated – a cached rebuild can give `:new` the ID of the image in use, which must
not be removed by ID): list with `sudo -u claude podman images --filter dangling=true` (filter from
memory, NOT host-measured) and remove
one with `sudo -u claude podman rmi <ID>` (without `--force`; podman refuses an image in use). An
existing but empty, truncated or unreadable `/etc/claude-box/build-manifest` aborts as "cannot
read" (restore it, or move it aside on purpose to start a new trust-on-first-use record).
The sys/bodies images are removed only when the record names them: a record written by an older
setup has no `bodies:`/`sys:` lines – then setup prints "parents of <id> unknown" and leaves them
(find them with `sudo -u claude podman images -a`). A low-disk abort also lists the images of
projects no longer mapped (they are removed only at the end of a successful run).

The diff and the mounted-image checks have time limits (`CHECK_TIMEOUT`, 900 s, and
`FACTS_TIMEOUT`, 3600 s) that stop their whole process group. Under sudo a Ctrl-C reaches the
running podman command at once; it fails and setup aborts with its cleanup (measured 2026-12-20).
The INT/TERM/HUP trap covers runs without sudo's pty: there a Ctrl-C during these two checks may
not reach them, and setup aborts (exit 130, with its cleanup) when they end – at most the time
limit later. A second Ctrl-C during the cleanup is ignored. Leftover build containers of an aborted
build (buildah "…-working-container" in state `Storage`, only `podman ps -a --external` shows
them; they hold their image) are removed with `podman rm --force` at the start of every step-7 run
and in the cleanup – only working containers of plugin builds, or `<12hex>-working-container` on
the pinned Debian base image (setup's sys and base builds), never a podman container. A buildah
container you create yourself as `claude` from a plugin build tag or from that base image is
treated as such a leftover and removed. Untagged images in no project's entry are listed on every
run (with the `podman rmi` command), not removed.

**Writing a toolchain plugin** (e.g. NCS, ESP-IDF):

- `HOME=/tmp/h` is **discarded** after the build (`/tmp` and `/var/tmp` are emptied). Point every
  installer at `/opt/<name>` inside the build body – e.g. `IDF_TOOLS_PATH`, `UV_PYTHON_INSTALL_DIR`,
  `CARGO_HOME` – or links into the home resolve into `/tmp` and the image checks stop the build.
- Download into a temp folder that is not the HOME (e.g. `/tmp/dl`), not into `/tmp/h`: installers
  record where a file came from (pip's `direct_url.json` names `file:///tmp/h/x.whl`), and any text
  file naming `/tmp/h/` below `/opt/<name>` or a `@writes` path stops the build.
- `@depends` only orders the builds: a later plugin's build does not get an earlier plugin's
  `@path` or `@env` (those are the image's last lines). Call its tools by absolute path
  (`/opt/<other>/bin/…`).
- Wrappers in `/opt/<name>/bin` set their own environment (the `@env` deny list keeps loader,
  interpreter, git, TLS and package-manager variables out of the image's env).
- If the build body runs the system's python, set `PYTHONDONTWRITEBYTECODE=1` in it: a
  `__pycache__` under `/usr/lib` is a change outside the allowlist and stops the build.
- `verify` must run each exposed tool once (it runs like a session: user `box`, read-only system,
  no network).

The diff check is based on podman's diff of the layers (paths and change kinds), not on a content
hash: it **catches accidental and undeclared writes**; it is **not a malware scan**. Because the
diff is podman's (paths and change kinds), an edit that keeps a file's size and modification time
may not show up – the check catches accidents, not concealment. What a
plugin puts below `/opt/<name>` (or at a declared `@writes` path) is not inspected, and `@apt`
packages are trusted like the base image's.

**Smoke tests (optional `smoke` subcommand).** A plugin may add a `smoke` subcommand: repeatable
checks of the toolchain *in a real session* (with `--serial` devices if needed), beyond what
`verify` covers. Setup never calls it. You run it, inside a session of a project that uses the
image:

    bash /opt/<name>/.plugin smoke [ARGS…]

This is the reviewed, hash-checked file in the image, so the test always matches the image. The
rules:

- It runs as `box` in the session. The system is read-only, and the network is the session's
  (unlike `verify`, which has none).
- It writes only below `/work/<name>-smoke*` (for example a work folder `/work/<name>-smoke`,
  removed at the end, and a log `/work/<name>-smoke.log`). If a tool writes caches, point
  `HOME`/`TMPDIR` into that folder.
- It prints one line per test, starting with `PASS` or `FAIL`. `MEAS` (measured, not judged) and
  `SKIP` (not run, with the reason) are allowed for tests that cannot be judged here; they never
  count as passed. The last line starts with `SUMMARY: <n> passed, <m> failed` (a plugin may
  add to it: esp-idf appends ` (details: <its log>)`).
- Exit status: 0 if no test failed, 1 if any `FAIL`, 2 if the test could not run (bad arguments,
  `/work` not writable). Status 2 always comes with a message on stderr.
- Every check asserts the **exact** expected outcome: the exact exit status and the tool's own
  message text (or exact output). "Anything but success" is not enough. Add a positive control
  where a check could pass on silence. Exception: where the message text varies by implementation
  (GNU vs uutils coreutils, e.g. `touch` on a read-only path), assert a non-zero status plus the
  postcondition instead (no file created) – as `hello`'s check 5 does.
- Two stages. While the checks are being developed, the draft lives outside the image: copy it
  from your reviewed copy to `/srv/claude-work-inbox/smoke/<plugin>.sh` and run
  `bash /inbox/smoke/<plugin>.sh` in the session (read-only there; no rebuild per change). Once it
  is stable, it moves into the plugin as `smoke` (reviewed, gated, rebuilt) and the inbox draft is
  removed.
- **No smoke test (decided):** a plugin without `smoke` exits with status 2 and prints nothing,
  through the dispatcher's `*) exit 2`, the same as for any unknown subcommand. A tool that runs
  every plugin's smoke treats "status 2 and no output" as "no smoke test" and anything else that
  is not 0 as a failure. A `smoke` implementation therefore never exits 2 without a message.

`plugins/hello.plugin` has a minimal `smoke` (7 checks; `tests/plugin-mock.sh` runs it against a
fake tree). `plugins/esp-idf.plugin` has a full one: builds, a mirror check, the tty guards and
serial tests with `PORT`/`--flash`. The workflow and the pitfalls seen are in
`docs/plugin-workflow.md`. Changing a plugin file changes its sha256: a host with that plugin
mapped must reinstall it and run `sudo claude-box-setup --plugins-only` before its projects start
again (this applies to hello v2 and v3 too; v3's smoke works in its own `mktemp -d` folder
`/work/hello-smoke.XXXXXX` and never touches an existing `/work/hello-smoke`).

**Sessions in the plugin image (T7b):** `claude-box-start PROJECT` runs a project listed in
`project-images` in exactly that image, by ID:

- when a project is given, each of `project-images` and `project-plugins` that exists must be
  readable by you and changeable by root alone (`root_policy`, as in setup) – else start aborts.
  Setup (root) does not repair the mode: make it a regular root file, e.g.
  `sudo chown root:root /etc/claude-box/project-plugins && sudo chmod 644 /etc/claude-box/project-plugins`;
- every non-comment line of `project-plugins` must be in setup's grammar (`project: plugin …`,
  no leading blanks, single spaces, valid names, one line per project) – else start aborts. Setup
  checks more (each plugin file, a plugin twice on a line, dependency order), so a line start
  accepts can still make setup abort; two `project-images` entries for the project abort too;
- a project **mapped** in `project-plugins` but without a verified entry in `project-images` (not
  built yet, or no build of it has passed yet – a failed **re**build keeps the entry of the last
  verified image, which start then uses only under the conditions below: the same mapping line,
  the same plugin files (sha256) and the base image's `pins` and `base-inputs` labels) does **not** start – no silent fallback to the base image. Build it
  (`sudo claude-box-setup --plugins-only`) or remove its line to use the base image;
- a project with an entry in `project-images` but no line in `project-plugins` (unmapped by hand,
  setup not re-run) does not start either – run `sudo claude-box-setup --plugins-only`, which drops
  the entry once every mapped project builds (setup stops at the first one that fails – fix it or
  remove its line first). If `project-plugins` is missing altogether, start says so first: a
  missing file unmaps nothing (setup does not recreate it while plugin images exist, and a setup
  run would not drop the entry) – put it back from your reviewed copy. An empty file with the line `# unmap-all` unmaps every
  project, and setup then removes all plugin images not in use (mapping them again means full
  rebuilds);
- the project's build record `project-manifests/<p>` (written by setup with the entry) must have a
  valid first `image:` line (as setup reads it), name the same image and list exactly the plugins
  of its mapping line now, in order – else start aborts (the line changed, e.g. a plugin removed,
  and no setup run has rebuilt the project since);
- each of those plugin files `/etc/claude-box/plugins/<n>.plugin` must still exist, pass
  `root_policy` (owner root, mode 644 as installed, readable by you; its folder root's, mode 755)
  and have the sha256 in the record – else start aborts, and the old image is not used. The abort
  names the causes – unreadable, removed or changed – and the fix for each: if setup is running
  right now, wait for it to end and retry; a wrong mode: the guarded `chown -h`/`chmod` line it
  prints (folder `755` first, then the file `644`); a new version installed on purpose: `sudo claude-box-setup
  --plugins-only`; a plugin removed on purpose: delete it from the project's line in
  `/etc/claude-box/project-plugins` (the whole line if it was the only plugin – the project then
  uses the base image), then `sudo claude-box-setup --plugins-only`; removed by mistake: reinstall
  the same version from your reviewed copy;
- the recorded ID must still exist (`podman image inspect` returns exactly that ID), else abort;
- a plugin image whose `claude-box.pins` label differs from the base image's (not rebuilt since a
  pin bump, e.g. after `--base-only`, which lists these projects) is **refused** – run `sudo claude-box-setup --plugins-only` (if a setup run stopped at
  another mapped project, this one was not rebuilt: fix or unmap that one first);
- then the same for the `claude-box.base-inputs` label: setup sets it on the base image and on
  every plugin image to the sha256 of the base build's input files that a plugin image takes too
  (the base Containerfile – the plugin images' Containerfiles are cut from it –, `managed-settings.json`
  and `box-entry`; not the pins, which have their own label). A plugin image with another value –
  the base changed without a pin bump, e.g. after `--base-only` – is **refused** with the same fix.
  So is one **without** the label (built by a setup older than it): fail closed. After installing
  this version, the first full `sudo claude-box-setup` rebuilds every plugin project anyway (its
  Containerfile changed); only a `--base-only` run (or none) leaves them refused until
  `sudo claude-box-setup --plugins-only`. A base image without the label is refused too (fix: a full
  `sudo claude-box-setup`), and `--plugins-only` aborts on one;
- a project in neither file, and a session without a project, run the base image;
- start prints `Image: <id> (plugin image of project <p>, verified by setup)`, and the session
  facts name it.

Open: all projects, plugin or not, share the one `claude-box-home` volume. It is wiped only by the
first session of a batch and never with `--recover`, so overlapping plugin and base sessions share
one live home. Whether plugin projects get their own home – and re-gating M2 (plugin trust) with
that decision – is not decided yet.

## Session end and crashes

When the session ends, start resets the terminal (mouse tracking, bracketed paste, alternate
screen, hidden cursor – a crashed TUI leaves them on, so mouse moves print as `35;52;64M…`),
restores the tab title, cleans up, and prints one last line with the container's exit code:
`Session ended: exit N`. Start itself exits with that code. Known codes:

- `exit 139` (SIGSEGV – Claude Code crashed). Before closing the tab, scroll up and save the
  terminal output (the scrollback): the crash text is only there. Restart with
  `claude-box-start --recover [PROJECT]`, which keeps the home volume and its transcripts instead
  of wiping it. Then check the host: `journalctl -k -b 0 | grep -iE 'segfault|traps|oom'` (kernel
  side) and `journalctl _UID=$(id -u claude) PODMAN_EXIT_CODE=139` (which sessions died, when).
  After a reboot use `-b -1` (the boot before); reading `claude`'s entries may need `sudo`.
- `exit 137` (SIGKILL – the 4g memory limit, or the container was killed).
- `exit 143` (SIGTERM – the container was stopped, e.g. `podman stop`). Measured with `--init` and a
  stand-in process (`sleep`, D-110), not with Claude Code: if Claude Code handles SIGTERM itself, a
  stopped session may end with another code (e.g. 0 or 1) and this hint does not show.
- `exit 125` (podman itself failed, not Claude Code – see podman's message above the line). That
  podman uses 125 for its own errors is from memory, not host-measured (G6 Todd T.6).
- `exit 126` / `exit 127` (the container could not start `claude` – check the image).
- `exit 0`: normal end.

Open check (D-112 measured the reset in Konsole on the normal screen only): if a session ends
while the terminal is on the alternate screen (a TUI that crashes mid-render), the reset (`?1047l`)
leaves the cursor where it was on the alternate screen, and the end line may land mid-screen over
earlier output. Whether Claude Code uses the alternate screen is not known yet. To see what your
terminal does, run this once and note where `X` lands (right below `40` is good):

```bash
seq 40; printf '\033[?1049h\033[5;1Hfoo'; printf '\033[?1047l'; echo X
```

The session container runs with `podman run --init`: podman's `catatonit` is PID 1 and reaps
orphaned child processes. Without it PID 1 was `claude` itself, which does not reap them: 492 of
the 512-process limit were counted in one session (2026-12-25); forks fail at the limit – a suspected
cause of the 139 crashes. With `--init` a process killed by SIGSEGV still ends with 139, also with
`--read-only` (measured on Ubuntu, podman 5.7.0, D-110).

## Firmware sessions with the esp-idf image

`plugins/esp-idf.plugin` (ESP-IDF v6.1.1 for the ESP32-S3, offline) is built for a project by
mapping it (`<project>: esp-idf`) and running `sudo claude-box-setup --plugins-only`; the
project's sessions then run in that image (host build 5, image 2472002cf181, D-67). The plugin
header is the full reference; the facts a firmware session needs:

- **Tools:** the plugin's own commands are `idf` (idf.py with the IDF environment) and
  `idf-esptool` (`/opt/esp-idf/bin`); its `@apt` packages (cmake, ninja-build, ccache, picocom,
  sox, clang-format, python3, …) are on the system PATH as usual.
- **Smoke:** `bash /opt/esp-idf/.plugin smoke` – offline builds, the mirror check, the tty guards
  (13 passed per decision log D-59). `bash /opt/esp-idf/.plugin smoke PORT --flash` in a session
  started with `--serial` adds flashing and serial reads (19 passed, 0 failed on a DevKitC-1 via
  CP2102N, `/dev/ttyUSB0`, per decision log D-68; no run log of these is in the repo). Output and log stay below `/work/esp-idf-smoke*`.
- **Serial log:** `timeout 30 idf -p /dev/ttyUSB0 monitor --no-reset </dev/null` – without a
  terminal `idf monitor` never exits, and without `--no-reset` it resets the chip (D-50, D-68).
  One program per port at a time.
- **No menuconfig without a terminal:** `idf menuconfig` blocked until killed (rc 124, D-42) and is
  now refused with rc 2 and a hint (D-45, D-46). Put options in `sdkconfig.defaults` and run
  `idf reconfigure` (measured for the flash size, D-59, D-68 smoke 8a).
- **Components only from the mirror:** the box has no network; registry components come only from
  the image's mirror, which holds exactly five pinned components (usb_device_uac 1.3.2, tinyusb
  0.19.0~3, cmake_utilities 1.4.1, esp_tinyusb 3.0.1, mdns 1.16.1; D-67). Any other component
  fails with `Component "<ns>/<name>" not found` – that is the mirror, not the proxy (D-44 to D-46).
  A new dependency or a moved version needs a plugin pin and an image rebuild.
- **BUILD-INFO:** `/opt/esp-idf/BUILD-INFO` lists the IDF tag and commit, target, build date, the
  resolved `dependencies.lock` files and the mirror's files – check it after every rebuild.

## Tests

Seven mock suites run without root, podman, network or hardware (each writes only to a mktemp
folder it removes; exit 0 = all PASS). They cut the code under test out of the scripts by name, so
they test the committed code; what each does NOT cover is in its header. Run all after a change:

- `bash tests/plugin-mock.sh` – image plugins (T7a: parsing, rendered Containerfiles, image checks)
  and plugin-image sessions (T7b: `project-images`/mapping/build-record checks, setup/start parity,
  the printed remedy lines run for real), `--base-only` runs; the longest suite.
- `bash tests/serial-mock.sh` – serial-port list and match logic (mock sysfs, stubbed udev).
- `bash tests/inbox-mock.sh` – the notes start prints when `/inbox` is not mounted.
- `bash tests/warn-mock.sh` – warnings, the pause before Claude starts, the start-lock handling.
- `bash tests/setup-mock.sh` – setup's run control: device-only run and the run log.
- `bash tests/esp-idf-plugin-mock.sh` – the podman-free parts of `plugins/esp-idf.plugin`
  (header, `idf` wrapper guard, pin list, mirror check, `smoke` judging on fakes).
- `bash tests/exit-mock.sh` – how start ends a session: exit code kept and named in the
  `Session ended: exit N` line, cleanup on a non-zero exit, terminal reset, `--init`.

Host-only behaviour (podman, real ACLs, sudo, udev, `/dev` nodes) is not covered by any of them.

## Going back to main

This branch (base-only) adds state that main's scripts handle as follows – read in the box against
main 8345406 (`git diff 76dbdac 8345406` changes only `claude-box-start`: exit-code hints, its
EXIT trap, the terminal reset and `--init` – none of the points below); not host-tested. If main's `claude-box-setup` or `claude-box-start`
change after 8345406, re-check each point against them before going back:

- **Labels:** main's start checks only the `claude-box.pins` label. The `claude-box.base-inputs`
  label is ignored, so a plugin image built here on other base files (Containerfile, managed
  settings, `box-entry`) runs under main without a word while its pins equal the base image's.
- **Missing `project-plugins`:** main's step 6 writes the empty template whenever the file is
  missing (no check for `project-images` / `project-manifests/`). Its first run took the mapping
  snapshot before that, so it only prints a notice and unmaps nothing; the **run after it** sees
  the empty template and unmaps every project (and removes their plugin images). Main has no
  `# unmap-all` guard: an empty mapping always unmaps everything there.
- **Device options:** main has no device-only or revoke-only run – `--usb-dfu …`/`--usb-serial …`
  run all of main's steps and builds. `/etc/claude-box/usb-*` and the udev rules are the same files.
- **Run logs:** main writes none; `/var/log/claude-box/` stays (remove it with
  `sudo rm -r /var/log/claude-box` if you like). `build-manifest`, `project-images` and
  `project-manifests/` keep their format.

What to do: first make sure `/etc/claude-box/project-plugins` exists and holds your mapping (put
it back from your reviewed copy if needed – before main's first run). Then install main's scripts
from the reviewed copy (FIRST INSTALL in setup's header) and run plain `sudo claude-box-setup`:
it rebuilds the proxy and base image and, in step 7, every mapped project's plugin image on main's
base. Start a session only after that run ended; check its step-7 lines for every project.

## Known gaps

- CPU and persistent-disk quotas are not yet enforced.
- Egress is hostname-allowlisted at the proxy; network-layer (nftables) enforcement is planned.
- No runtime/adversarial integration test suite yet.
- Image plugins (T7a): host-tested 2026-12-19/20: 612649b and 3acd83e (three-image build, appended
  PATH, all image checks without false abort on hello, allowlist/link/text/collision aborts, cached
  re-run, `--update` with parent removal, rmi refusal of an image in use, plain-timeout group kill,
  unmap/archive, a real Ctrl-C (child gets it at once), a 200k-file plugin (checks < 3 s)); NOT
  exercised: a timed-out facts run, the `--foreground` build kill. A real toolchain plugin
  (`esp-idf`: ESP-IDF v6.1.1, its tools, a component mirror, verify) was built on the host five
  times; builds 2–5 passed every image check and were recorded (D-39, D-41, D-67).
  T7b: sessions in a plugin image ran on the host (D-42, D-59, D-68); never logged: start's
  `Image: … (plugin image of project …)` line and the inspect by 64-hex ID of a real plugin image.
  The podman-free parts are covered by `tests/plugin-mock.sh`. Open: the disk-space floor is a
  heuristic; the mounted-image checks ran on the multi-GB esp-idf tree (builds 2–5) without a
  `FACTS_TIMEOUT` abort, but their duration was not logged (D-41, D-67); Ctrl-C during a verify run; whether projects share `claude-box-home`;
  start-side checks of T7b on a host; podman's tag move and `untag` without names are unmeasured.
- T7b freshness: start compares two labels of a plugin image with the base image's –
  `claude-box.pins` (the pins) and `claude-box.base-inputs` (the base build's input files: the base
  Containerfile, `managed-settings.json`, `box-entry`) – so a base change without a pin bump is
  refused across runs too. NOT covered: what the builds download – packages (the `--update`
  refresh; a plugin image's packages come from its own sys build) and the Claude installer's
  payload (its bytes are checked against the base build's) –, file modes in the build context, and
  anything outside it (podman's own version, the build flags). Under `--base-only`, setup flags
  equal-label projects with `!` only when that run changed the base image's ID (`--update`, a
  rebuild without cache); a later cached run names them `✓` again. If an earlier `--base-only
  --update` run refreshed the base's packages: `sudo claude-box-setup --plugins-only`. The label
  hash is computed by setup from the files it writes; it is not measured on a host yet.
  A project whose rebuild failed keeps running its last verified image only while both labels
  still match and its mapping line and plugin files are unchanged (a plugin file with another
  sha256 than at that build – e.g. the new version whose rebuild failed – stops it, see "T7b
  plugin changes"); a package refresh of `--update` is not detected for it.
- T7b after a pin bump: one failing plugin project aborts step 7, so projects after it keep their
  old-pin images, which start refuses; `--plugins-only` hits the same failure first. Remedy: fix or
  unmap the failing project, then run setup again.
- T7b race: a setup run during a start can remove the checked plugin image before `podman run`
  (podman refuses to remove an image in use, so not during the self-test or the session); start
  then fails closed. Removed before the self-test, start shows only
  `self-test could not be run (exit code …)` – the self-test hides podman's output, so this looks
  like a network fault (with `--team`, removed before its label check: `--team: cannot read the
  labels` with podman's message); removed after the self-test, the session's `podman run` fails
  with podman's error. Setup writes the build record just before
  `project-images`, so a start in between sees the new record with the old entry and aborts
  (`names image …, project-images …`): retry when setup has ended.
- T7b plugin changes: start compares each plugin file with its sha256 in the build record (a
  deleted, edited or no longer root-only file stops the old image), but only when it starts – a
  session already running keeps its image.
- T7b interrupted setup: a setup run stopped between writing a project's build record and
  `project-images` leaves that project unable to start until setup rebuilds it; that rerun does
  not know the old image's parents (bodies, sys) – remove them by hand (`sudo -u claude podman images -a`).
- T7b label rendering: inspected by name, base image, Podman 5.7.0 (2026-12-22): a missing label
  reads as empty and `.Labels` equals `.Config.Labels`. Not checked: inspect by 64-hex ID (what
  start does), a plugin image, and the `claude-box.base-inputs` label (a build-arg `LABEL` at the
  end of the Containerfile – that podman sets it from `--build-arg BASE_INPUTS` is unmeasured; setup
  reads it back from each new image and aborts if it is not this run's). Start also treats
  `<no value>` as missing, in case another podman version renders a missing label so.


## Reviewing this repo

If you're reviewing the scripts, the highest-value things to scrutinize are: the project-path
boundary in `claude-box-start` (no symlink/parent-swap escape into another host dir), the
egress enforcement (allowlist is not an IP policy), and the A0 hand-off in `claude-box-review`
(no path by which sandbox-controlled git config or hooks can execute on the host).
