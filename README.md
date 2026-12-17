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
  separate directory the sandbox account cannot read or enter (`0700`).
- Work crosses the boundary as a **`git bundle`** (data-only — no config, no hooks), fetched
  into a quarantine with object-integrity checks, inspected (symlinks, submodules, binaries,
  and dangerous paths are flagged), and only merged after you approve the exact commit hash.
- **Never `git push` into the sandbox repo** — that runs `receive-pack` and hooks there.

## Workflow (human-gated)

1. Claude Code works inside the sandbox and proposes commits.
2. You hand the work out via `claude-box-review` (bundle → quarantine → review).
3. **You** review the full diff and run `sudo claude-box-setup` to install — never merge or
   install from inside the sandbox.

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
flash the chip behind a USB-UART bridge, but not reprogram the bridge. A native-USB port (the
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
kernel source). Expected, not yet tested: a USB-UART bridge (CP210x/CH340/FTDI) usually stays
connected when the chip behind it resets or is flashed.

Test the serial-port list and match logic without hardware or root: `bash tests/serial-mock.sh`
(mock sysfs, stubbed udev; real udev, `/dev` nodes and re-enumeration need the host test).

## Session file

Each session gets a generated `/etc/claude-code/CLAUDE.md` (Claude Code's managed memory,
read-only) that tells it the facts of this session: project and `/work`, `/inbox`, whether the
home was wiped, shared with a running session or kept (`--recover`), the passed-through USB
device and serial port, the image ID and the start time. Only values the start script has
validated or read from root-owned config go in – no device descriptor strings, nothing the
sandbox controls. The file lives in `claude`'s `/run/user` directory and is removed when the
session ends.

## Image plugins (per project, optional)

A project can get toolchains prebuilt into its own image. `/etc/claude-box/project-plugins` (root)
maps a project to plugins, one line each – `myproject: hello` – in build order. Each plugin is
one file `/etc/claude-box/plugins/<name>.plugin`: a header of `# @key: value` lines (`name`,
`version`, `depends`, `apt`, `env`, `path`, `git-safe`) that setup **parses but never runs**, and
a bash body with `build` (runs in the image build, writes only below `/opt/<name>`) and `verify`
(runs like a session: user `box`, read-only system, no network). `sudo claude-box-setup
[--plugins-only]` reads the mapping and the files once before it changes anything, builds one
image per project – the plugin layers before the Claude Code install, their env and PATH after
it – verifies every plugin in it, and only then records the image ID in
`/etc/claude-box/project-images`, with a build record in `/etc/claude-box/project-manifests/`.
Plugin builds use the host network (like `apt-get` in the base build); review every plugin file.

**Not used by sessions yet:** `claude-box-start` does not read `project-images` so far – every
session still runs the base image. Running a project in its plugin image is the next step (T7b);
see Known gaps for what has to be fixed with it.

## Known gaps

- CPU and persistent-disk quotas are not yet enforced.
- Egress is hostname-allowlisted at the proxy; network-layer (nftables) enforcement is planned.
- No runtime/adversarial integration test suite yet.
- Image plugins (T7b, before sessions use plugin images – review of 2026-12-17):
  - start runs `claude` by PATH, and a plugin `@path` comes first: run `/usr/local/bin/claude`
    and check `command -v claude` in step 7.
  - Plugin builds run as root before the Claude Code install and can leave files in
    `/etc/claude-code/` (only `managed-settings.json` is overwritten): clear it before the copy.
  - The tag is a hash of the plugin inputs only: two projects with the same plugin list share it,
    and `setup --update` can strand the first project's image (then `podman image prune` deletes
    it). Tag per project.
  - `box`'s GID 1000 is not pinned and only `hello.plugin` checks the UID: pin it in the base
    image and check `id -u`/`id -g` for every plugin image in step 7.
  - The plugin ENV deny list misses `BASH_ENV`, `ENV`, `NODE_OPTIONS`, `GIT_CONFIG_*`.

## Reviewing this repo

If you're reviewing the scripts, the highest-value things to scrutinize are: the project-path
boundary in `claude-box-start` (no symlink/parent-swap escape into another host dir), the
egress enforcement (allowlist is not an IP policy), and the A0 hand-off in `claude-box-review`
(no path by which sandbox-controlled git config or hooks can execute on the host).
