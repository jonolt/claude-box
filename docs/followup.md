# Follow-up work (branch `followup`)

Open work after the image-plugin merge (main a1616c2, 2026-12-20). Two topics:
**A** – an install path for people who clone this repo, **B** – the remaining image-plugin items.
Each item says what to do and how to check it on a real host. Nothing here is done yet.

---

## A. Install path for people who clone the repo

Today a new user has no clear way in: the README has no "Getting started", the only install steps
are a comment block at the top of `claude-box-setup`, and its "FIRST INSTALL" part assumes the
author's own setup (an existing copy elsewhere, `claude-box-review` taken from the sandbox folder).

**A1. `install.sh`** – run as `sudo ./install.sh` from the clone. It must:
- refuse unless run via sudo (`SUDO_USER` set, not root itself) from a git checkout with an empty
  `git status --porcelain`;
- refuse if the checkout lies under `/srv/claude-work` (the sandbox can write there – the A0 rule:
  root installs only reviewed code);
- install `claude-box-setup claude-box-start claude-box-review claude-box-team` to
  `/usr/local/bin` (mode 755) and verify each with `cmp` against `git show HEAD:<file>`;
- optionally install plugins: `--plugins hello,…` → `/etc/claude-box/plugins/<name>.plugin` (644),
  verified with `cmp`;
- then run `claude-box-setup` (or print the command with `--no-setup`).
The fresh clone is the trusted copy: the user reviewed it, it does not come from the sandbox.
Later updates still flow sandbox → `claude-box-review fetch/log/merge` → reviewed copy → install.
*Check:* fresh VM/user, `git clone`, review, `sudo ./install.sh`, first `claude-box-start`.

**A2. README "Getting started"** (near the top): requirements (rootless podman ≥ 4.3, sudo), where
to clone (outside `/srv/claude-work`, e.g. `/srv/claude-reviewed/<name>` with mode 0700), review,
`sudo ./install.sh`, first `claude-box-start`, the update loop via `claude-box-review`, how to send
`main` back into the sandbox (`claude-box-review send`).

**A3. Git identity is a setting, not hard-coded.** The base Containerfile in `claude-box-setup`
(around line 2142) sets `git config --system user.name "jonolt"` / `user.email
"claude@jonolt.eu"`, so every other user's box would commit under that name. Make it a setup
setting (e.g. `--git-identity "Name <email>"`, stored in `/etc/claude-box/`, default taken from
the installing user's `git config` or a neutral "claude-box <claude-box@localhost>"). Keep the
comment that this identity is cosmetic, not provenance.

**A4. Rewrite the "FIRST INSTALL" block** at the top of `claude-box-setup` to match A1/A2, and
remove project-specific names (`claude-sandbox`) from generic instructions.

**A5. Optional: `claude-box-review install`** – the same checks as A1 for updates after a merge
(clean tree, reviewed copy only, `cmp`), so the printed "After the merge" commands become one step.

---

## B. Image plugins – remaining items

Status after the merge: three-image build, allowlist, link/text/collision checks, cleanup and
the Ctrl-C path were host-tested (see README → Known gaps). These items are open, roughly by
priority. Severity is the team's 0–10 scale; none is ≥ 7.

**B1. A real toolchain plugin** (the main use case: nRF Connect SDK + ESP-IDF in one project).
Write two wrapper-style plugins (installers pointed at `/opt/<name>`, e.g. `IDF_TOOLS_PATH`;
downloads into a non-HOME temp dir such as `/tmp/dl`; wrappers in `/opt/<name>/bin` that set
their own env; `verify` runs each exposed tool once). Build both on one project line.
Watch for: harmless metadata naming `/tmp/h/` (pip `direct_url.json`, CMake caches) that the text
scan rejects; intentionally dangling links in SDK trees (the link scan has no exception list yet);
the time of the mounted-image checks on a multi-GB tree (`FACTS_TIMEOUT` 3600 s; 200k small files
took < 3 s). Decide the NCS and ESP-IDF versions to pin first.

**B2. Leftover build containers** (sev 3–4). The cleanup removes `Storage` working containers
named `claude-box-p-{sys,bod,new}-<hash>-working-container[-N]` and `<12hex>-working-container[-N]`
on the pinned Debian image. Not covered: leftovers named after intermediate layer images, built on
an older Debian pin, or from the Alpine proxy build. Idea: treat a `Storage` `<12hex>` container as
ours when its image sits on the pinned base (`base_ok`). *Host test:* kill the `podman build`
process itself (not only setup) mid-build, then run setup and check `podman ps -a --external`.

**B3. Orphaned build after setup is killed** (sev 4). Killing setup leaves its `podman build`
running to the end (observed). Decide: kill the build's process group on abort, or document.

**B4. Stale-image notice** (sev 3). It lists every untagged image, including images used by a
running container (e.g. a session's), and cannot see intermediate layers (no `-a`). Skip images in
use; consider `-a` for plugin layers only.

**B5. Runs without sudo's pty** (sev 3). Under sudo a Ctrl-C reaches the podman child at once
(measured). Without a pty (`ssh -T`, `systemd-run`) the diff/facts checks may run to their time
limit before the abort. Test and document; never exercised: a timed-out facts run, the
`--foreground` build kill.

**B6. Small items** (sev ≤ 3): a newline in a file name can add a fake line to `podman diff`
output (cannot hide a real one); exit code 124 from a plugin's own `timeout` is reported as a build
timeout; daemons that write to `/tmp` after the build cleanup; SIGPIPE in setup's main body (the
cleanup already ignores it); the `@env` and `@writes` deny lists stay deny lists by design.

**B7. T7b – sessions use plugin images.** `claude-box-start PROJECT` runs a project listed in
`/etc/claude-box/project-images` in exactly that image (by ID). Requirements already decided:
read `project-images` with the same root-only/no-symlink check as setup; fail hard when the ID is
missing (no silent fallback to the base image); **refuse** a plugin image whose `claude-box.pins`
label differs from the base image's; keep the `--team` mount check. Still to decide: whether all
projects keep sharing the `claude-box-home` volume.

---

### Notes for continuing elsewhere

- The detailed review record (decision log, agent outputs) is kept outside git in the working
  folder; this file carries everything needed to continue.
- Mock tests: `bash tests/plugin-mock.sh` (481 checks) and `bash tests/serial-mock.sh` (113) –
  both must stay green.
