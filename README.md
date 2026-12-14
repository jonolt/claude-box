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
flash the chip behind a bridge, but not reprogram the bridge. The BadUSB caveat above applies to
the target chip if it has its own USB port. Your host user keeps access to the ports
(dialout/uucp group), e.g. to flash from the host.
Give each device's USB serial number (it may contain `:`, ESP32 native USB uses its MAC): common
bridge VID:PIDs (CP210x, CH340, FTDI) are shared by countless devices, and without it any of them
plugged in is handed to the box. Two entries that could match the same port are refused. Start
prints manufacturer/product/serial of every port it passes through.

`claude-box-start --list-serial` (read-only, no root, nothing started) lists every
`ttyUSB*`/`ttyACM*` with its VID:PID, serial number (sysfs and udev's `ID_SERIAL_SHORT`), node owner
and the enabled entry it matches, warns about boards that cannot be pinned (no serial number,
characters udev rewrites, multi-port adapters), and prints a ready `sudo claude-box-setup
--usb-serial …` line: the enabled entries plus the connected ports none of them matches.

**Re-enumeration:** the box gets each tty once, at start. When a board re-enumerates (unplugged,
native-USB reset, flashed from the host) the port is **lost until you restart the session** – even
if the board gets the same `ttyACMn`/`ttyUSBn` back. On removal the kernel (devtmpfs) sets the old
node to root:root, mode 000 before deleting it; the box keeps that dead node (it shows as
`c--------- nobody nogroup`). This also means the box can never open a different device that later
gets the same number (tested 2026-12-14: nRF reset → dead node; ESP32 on the old number →
Permission denied). A USB-UART bridge (CP210x/CH340/FTDI) stays connected when the chip behind it
resets or is flashed; a native-USB port (the chip's own ttyACM) is lost on every reset.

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

## Known gaps

- CPU and persistent-disk quotas are not yet enforced.
- Egress is hostname-allowlisted at the proxy; network-layer (nftables) enforcement is planned.
- No runtime/adversarial integration test suite yet.

## Reviewing this repo

If you're reviewing the scripts, the highest-value things to scrutinize are: the project-path
boundary in `claude-box-start` (no symlink/parent-swap escape into another host dir), the
egress enforcement (allowlist is not an IP policy), and the A0 hand-off in `claude-box-review`
(no path by which sandbox-controlled git config or hooks can execute on the host).
