# Developing an image plugin – workflow

This note was written after the first real toolchain plugin, `plugins/esp-idf.plugin`, was
developed and gated (team decision log D-35 to D-69). It does not replace the plugin contract in
README.md ("Image plugins", "Smoke tests", "Writing a toolchain plugin"). It describes the order of
the work and what went wrong the first time. D-numbers refer to the team's decision log.
References name functions and README sections, not line numbers, except in
`plugins/esp-idf.plugin` (v9).

## 0. Roles and where things run

- In the box (sandbox): you write the plugin, run the mock tests and run the reviews. The box has
  no podman and no root. It cannot build an image.
- On the host (you only): fetch the branch into the reviewed copy, install the plugin file, run
  the image build, then run smoke tests in a session.
- Branches reach the host only through `claude-box-review`. They are never pushed (D-69).

## 1. Start from the template

Copy `plugins/hello.plugin` to `plugins/<name>.plugin`. Then:

- Header (setup's `parse_plugin`): line 1 must be exactly `#!/bin/bash`. The header ends at the
  exact line `# ---- body ----`. Every line in between has the form `# @key: value`, with no
  comments, blank lines or trailing spaces. `@name` must equal the file name; `@name` and
  `@version` are required; an unknown key stops setup.
- Body: `build` runs as root in the image build with `HOME=/tmp/h`, and that home is discarded
  afterwards (comment in `hello.plugin`; README "Writing a toolchain plugin"). `verify` runs like a
  session: user `box`, `--read-only`, `--network none`, tmpfs `/work` and home (setup's
  `plugin_verify`).
- Dispatcher: copy hello's `case` block. An unknown subcommand must stay `*) exit 2`, silent
  (hello.plugin; esp-idf.plugin:890-894) – that is also how "no smoke test" is recognised (README
  "Smoke tests").
- Bump `@version` with every change. esp-idf went from v1 to v9 over the run (D-37 to D-65).

## 2. In-box mock tests (before any host build)

Model the tests on `tests/plugin-mock.sh` and `tests/esp-idf-plugin-mock.sh`:

- Cut the functions under test out of the committed files by name. Never copy them into the test
  (header of esp-idf-plugin-mock.sh).
- Run setup's own `parse_plugin` on the new header (esp-idf-plugin-mock.sh does it for esp-idf,
  plugin-mock.sh for hello).
- Put fakes on PATH for the toolchain (a fake `idf`, `idf-esptool`, `python3`, …) and run whole
  functions against them. For esp-idf this included a full `smoke` run, judged line by line; for
  hello, plugin-mock.sh runs its `smoke` against a fake tree.
- Use no root and no network, and write only to a `mktemp -d` directory.
- Run every suite before each hand-off and record the counts in the decision log. esp-idf-plugin-mock
  grew from 70 to 96 checks between D-55 and D-65.
- The mocks do NOT cover `build`/`verify` against the real tool, the real tool's behaviour, or real
  devices. Only the host build and a host smoke run cover those.

## 3. Host build loop (fixed commands)

Each iteration uses the same commands so that each log can be compared with the last. Run them in
the reviewed copy `/srv/claude-reviewed/<repo>` only, never in the work folder (README "Installing a
plugin file").

1. In the box: commit, build the bundle (`git bundle create /work/review.bundle main..<branch>`,
   header of `claude-box-review`), and log the plugin's sha256 at that commit. Each esp-idf
   iteration logged one (D-40, D-45, D-55, D-61, D-63, D-65).
2. On the host: `claude-box-review fetch <project> <branch>`, then
   `claude-box-review log <project> <branch>`. The fetched state is `box/<branch>` in the reviewed
   copy (for a box branch named `box/foo` that is `box/box/foo`).
3. Take the plugin file from the not-yet-merged branch – **decided (D-76)**: in the reviewed copy,
   check out the fetched state (a detached HEAD, nothing is merged):
   `git checkout box/<branch>` (D-34 did it so: `box/box/warn-pause`). Check the file against the
   sha256 logged in step 1 before installing:
   `echo "<sha256>  plugins/<name>.plugin" | sha256sum -c -`
4. Install: `sudo install -o root -g root -m 644 plugins/<name>.plugin /etc/claude-box/plugins/`.
   The file must end up root-owned, writable by root alone and readable by you, otherwise
   `claude-box-start` aborts (README "Installing a plugin file"). Afterwards go back:
   `git checkout main` – `claude-box-review merge` needs the base branch checked out and clean.
5. Map the project: add one line `<project>: <name>` to `/etc/claude-box/project-plugins`
   (root-owned, mode 644). Line order is build order.
6. Build: `sudo claude-box-setup --plugins-only`, and save the full output as
   `/srv/claude-work-inbox/<name>-build[-N].log` so that the box can read it as
   `/inbox/<name>-build[-N].log`. The esp-idf logs are `/inbox/esp-idf-build{,-2,-3,-4,-5}.log`;
   they were captured with `| tee`. Setup also writes its own run log
   `/var/log/claude-box/setup-YYYYMMDD-HHMMSS.log` (UTC name; root-only, mode 600; README "Run log") – copy it to
   the inbox explicitly (`sudo cat … > /srv/claude-work-inbox/…`).
7. Success means the lines `✓ verify <name>` and `7 ✓ project '<p>': image <id> … verified`
   (D-41, D-67). A failure fails closed: the image is not used (D-39).
8. In the box: read the log, fix, go back to 1.

The esp-idf loop took five host builds: build 1 failed at the mirror sync (D-39); build 2 passed
(D-41); build 3 was the eafa6e9 image (D-45 to D-47); build 4 passed (D-58); build 5 passed (D-67).

## 4. Smoke draft in the inbox (stage 1)

During development, the smoke checks live outside the plugin, so that changing a check needs no
image rebuild:

- Write the draft as a file in the branch. Earlier drafts were team/gate3/smoke.sh (D-46) and
  team/gate4/esp-idf-serial.sh (D-50).
- You copy it from the reviewed copy to `/srv/claude-work-inbox/smoke/<plugin>.sh`.
- Run it inside a session of the project as `bash /inbox/smoke/<plugin>.sh`. `/inbox` is read-only
  in the box.
- Run it in a terminal shell in the session container, not through Claude's `!`, when the test
  needs a tty or when Claude should not read the output. `!` gives no tty (D-46). The shell today
  is `sudo -u claude env XDG_RUNTIME_DIR=/run/user/<uid> podman ps`, then
  `podman exec -it -w /work <container> bash` (`claude-box-shell` is planned, not built).
- A port test needs a session started with `--serial`. A session without it sees no port (D-66).

## 5. `smoke` subcommand in the plugin (stage 2)

Once the draft is stable, move it into the plugin as `smoke` and remove the inbox draft (README
"Smoke tests"). It then runs as `bash /opt/<name>/.plugin smoke`. That file is the reviewed,
hash-checked copy inside the image (setup's image checks compare its sha256), so the test always
matches the image. esp-idf did this in v6 (D-51, D-55); hello has a minimal one (smoke since v2, now v3).

## 6. Gate level (your call)

- The first esp-idf run used a reduced gate, which you accepted: "i tink for the first run a
  reduced gate is acceptable" (D-35, D-36).
- For the merge you required the full gate: "a merge without full gate without a good reason is
  not good too" (D-43).
- Full gate G4 then took D-47, D-48, the fixes, the re-tests by the agents who raised the findings
  (D-63, D-64), and the close-out on a host smoke run (D-68).
- Plan one host build plus smoke per fix round. Findings close only on the measured smoke lines
  (D-64, D-68).

## 7. Merge

You sign off and run `claude-box-review merge <project> <branch> <hash>`, then
`claude-box-review send <project>`. The box fast-forwards from
`/inbox/bundles/<project>/main.bundle` (D-69). Check afterwards that the installed plugin's sha256
equals the one at HEAD (D-69). On main, `claude-box-review log` does not yet list
`plugins/*.plugin` in its install summary (branch box/review-install adds it, not merged yet):
install the plugin by hand as in steps 3-4.

## Pitfalls seen in the esp-idf run

- **The /opt tree is read-only at run time.** Setup runs `chmod -R a-w /opt/<name>` after `build`
  (the bodies `RUN` line). A plain `cp -r` of a shipped project keeps the modes, so a build in the
  copy cannot write. This was a confirmed defect in G3 (D-36). Fix: `cp -r --no-preserve=mode`
  (esp-idf.plugin:453; D-37, D-41).
- **`compote registry sync` needs `--recursive`.** Without it, sync reads only the manifest at the
  project root. Build 1 printed "Found 0 component version(s)" and exited 2 (D-39), confirmed from
  the 3.1.3 source (D-40). Run it on a sources-only copy so that `build/` and
  `managed_components/` manifests are not read (esp-idf.plugin:388).
- **Error text that looks like the proxy.** With the default registry, a missing component failed
  with "no internet" (D-44). Pointing `IDF_COMPONENT_REGISTRY_URL` at a dead local port gives
  `Component "<ns>/<name>" not found` (D-44 to D-46; esp-idf.plugin:189). Even then, the
  session's Claude misread "not found" as proxy blocking (D-46). Say in the header, and in the
  firmware project's notes, where components come from.
- **Tools that need a tty.** `idf menuconfig` without a tty drew its screen and blocked until
  killed, rc 124 (D-42). It is now refused with rc 2 and a hint (D-45, D-46). `idf monitor`
  without a tty never exits, and by default resets the chip (D-50). The recipe is
  `timeout N … monitor --no-reset </dev/null`, with a stderr hint (D-55, D-68).
- **Floating versions.** Range dependencies resolved anew on every rebuild (G4 M1, D-48). You
  chose exact pins (D-51). Transitive ranges could still float (D-64), so the strict mirror makes
  build and verify fail on any version that is not exactly a pin (D-65). Build 5 held exactly the
  five pins (D-67). A pin now moves only by a reviewed edit plus a rebuild.
- **Image name vs image ID in `podman ps`.** Two projects built from the same plugin file shared
  one image ID, ee6a82a950a9, and `podman ps` showed the *other* project's tag for the running
  session. This led to a wrong "session ended" claim (D-57, logged as a MISS in D-71). Identify
  images and containers by ID.
- **Build times.** A full esp-idf build plus verify through setup took about 12 minutes (build 2,
  D-41). verify alone took about 6 minutes (D-58). A re-run with an unchanged plugin file is
  cached: only verify and the image checks run again (D-57). A faster loop is planned.
- **Every `.plugin` change means a rebuild.** The file's sha256 is part of the bodies layer and is
  checked in the final image; `claude-box-start` refuses a project whose installed file differs
  from the build record (README "Sessions in the plugin image"). A comment-only fix also costs a
  rebuild, so batch small fixes (D-68 fix list).
- **Do not explain a FAIL away; measure it.** A smoke FAIL (9c) was accepted as a "test-order
  artifact" without a re-run. A re-run proved that wrong (D-59, D-60, MISS in D-71). A later
  hypothesis about it was also refuted by a measurement with a positive control (D-66, D-68).
  Smoke checks must assert the exact outcome and have a positive control. G4 found checks that
  could not fail: menuconfig tested in an empty folder, 9e passing on silence, 8a without a
  before-state (D-48, D-64).
