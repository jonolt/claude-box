#!/usr/bin/env bash
# =============================================================================
#  tests/review-mock.sh – checks the "After the merge" hints of 'claude-box-review log': which
#  install lines a change prints for the top-level host scripts (any claude-box-<a-z>, e.g. a new
#  claude-box-shell; names outside that pattern are only listed) and for
#  plugin files plugins/<name>.plugin (installed, changed, deleted), and that a plugin path whose
#  name setup would refuse (upper case, space, folder, too long, shell text, terminal escapes)
#  never reaches a pasteable command line – it is only listed, shell-quoted, as a '#' line.
#  (a) install_hints, cut out of claude-box-review by name (never copied here), on a scratch git
#      repo: one branch per case, exact expected output.
#  (b) the whole script, 'log --summary', on a copy whose REVIEWED_ROOT points into the temp folder
#      (the only change): the hints appear in the summary, and after sanitize no ESC/BEL byte from a
#      file name reaches the output.
#  (c) the plugin-name pattern equals setup's PLUGIN_NAME_RE.
#  No root, no network, no podman; writes only to a mktemp directory that is removed at the end
#  (and, for the rollback line run in a2, its own temp file /tmp/claude-box-rollback.XXXXXX, which
#  that line removes; the check asserts it is gone).
#  Run from anywhere:  bash tests/review-mock.sh      (exit 0 = all PASS)
#  (a2) the printed lines EXECUTED in a clone, with sudo and cmp stubbed (they only log): the merge
#      guard before/after the merge, the rollback line, and the deleted-plugin chain against a
#      scratch mapping (rm not reached while a non-comment line maps the name).
#  Also: no printed command names a relative source path or runs git without -C /<abs>; submodule
#  entries (160000), T type changes both ways, deleted symlinks, a UTF-8 caller locale, a mode-only
#  change (100644 -> 100755: installed like a content change; 'install -m' sets the mode, host only).
#  NOT covered: the real sudo install / claude-box-setup runs – host only.
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REVIEW=$HERE/../claude-box-review
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
# extract NAME – one function of claude-box-review, by name: a one-line 'name() { …; }' or from
# 'name() {' up to the first line that is only '}'
extract() {
  awk -v n="$1" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$REVIEW"
}

for f in abort gitn sanitize install_hints; do extract "$f"; done >"$TMP/fns.sh"
check "setup: abort, gitn, sanitize, install_hints cut out of claude-box-review" "$TMP/fns.sh" \
  eval "[[ \$(grep -c '^[a-z_]*() {' '$TMP/fns.sh') == 4 ]]"

# ---- scratch repo: main with the four scripts and two plugins, one branch per case
R=$TMP/srv/reviewed/proj
mkdir -p "$R" "$TMP/home"
export HOME=$TMP/home GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# No auto-maintenance (WP-24c, D-122): commit, fetch and merge start a detached 'git maintenance
# run --auto'; in the box its process is orphaned to a PID 1 that does not reap, and stays a zombie
# (+33 per run measured). The env form is needed: GIT_CONFIG_GLOBAL=/dev/null and
# GIT_CONFIG_NOSYSTEM=1 above hide ~/.gitconfig and /etc/gitconfig from every git here, so a
# maintenance.auto=false there never takes effect. Env config also reaches gitn in claude-box-review.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false
g() { git -C "$R" -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
g init -q
check "setup: auto-maintenance off for every git here (GIT_CONFIG_COUNT env; config --get prints false)" - \
  eval "[[ \$(git -C '$R' config --get maintenance.auto) == false ]]"
mkdir -p "$R/plugins"
for f in claude-box-setup claude-box-start claude-box-review claude-box-team README.md \
         plugins/hello.plugin plugins/esp-idf.plugin; do echo "v1 $f" >"$R/$f"; done
g add -A && g commit -qm base
# case NAME CMD – branch NAME from main, CMD run in the repo, all of it committed
case_branch() {
  g checkout -q -b "$1" main
  (cd "$R" && eval "$2") && g add -A && g commit -qm "$1"
  g checkout -q main
}
ESC=$'\e' BEL=$'\a' NL=$'\n'
case_branch readme      'echo v2 >>README.md'
case_branch team        'echo v2 >>claude-box-team'
case_branch scripts     'echo v2 >>claude-box-start; echo v2 >>claude-box-review; mkdir -p tools; echo x >tools/claude-box-team'
case_branch plugins     'echo v2 >>plugins/esp-idf.plugin; echo new >plugins/new-one.plugin'
case_branch gone        'git rm -q plugins/hello.plugin'
case_branch gone2       'git rm -q plugins/hello.plugin plugins/esp-idf.plugin'
case_branch rename      'git mv plugins/hello.plugin plugins/hello2.plugin'
case_branch setup-plug  'echo v2 >>claude-box-setup; echo v2 >>plugins/hello.plugin'
case_branch setup-gone  'echo v2 >>claude-box-setup; git rm -q plugins/esp-idf.plugin'
case_branch setup-only  'echo v2 >>claude-box-setup'
# (G5 RT2 Franks@sonnet item 9) a mode-only change (100644 -> 100755, content unchanged) of a plugin and a script
case_branch mode        'chmod +x plugins/hello.plugin claude-box-start'
case_branch del-script  'git rm -q claude-box-start'
case_branch shell       'echo new >claude-box-shell'
case_branch newtool     'echo new >claude-box-newtool; echo new >claude-box-aaa; echo v2 >>claude-box-start'
case_branch odd-script  "echo x >claude-box-Shell; echo x >claude-box-shell.bak; echo x >claude-box-x1; echo x >claude-box-
                         echo x >'claude-box-\$(id)'; echo x >\"claude-box-e${ESC}[2J\"; mkdir -p claude-box-dir; echo x >claude-box-dir/claude-box-sub
                         echo x >claude-box-review.orig; echo v2 >>claude-box-start"
case_branch many25      'for i in $(seq -w 1 25); do echo x >plugins/X$i.plugin; done'
case_branch many20      'for i in $(seq -w 1 20); do echo x >plugins/X$i.plugin; done'
# valid names per class (G5 Franks@sonnet fix list): 25 / 20 new plugins and NEW host scripts (valid25
# also deletes claude-box-start: the script list's --diff-filter=AMT leaves it out); 25 deleted
# plugins plus one deleted symlink plugin (gl) against a base 'gbase' that has them
case_branch valid25     'for i in $(seq -w 1 25); do echo x >plugins/v$i.plugin; done; for c in {a..y}; do echo x >claude-box-x$c; done; git rm -q claude-box-start'
case_branch valid20     'for i in $(seq -w 1 20); do echo x >plugins/v$i.plugin; done; for c in {a..t}; do echo x >claude-box-x$c; done'
case_branch gbase       'for i in $(seq -w 1 25); do echo x >plugins/g$i.plugin; done; ln -s /etc/shadow plugins/gl.plugin'
g checkout -q -b gone25 gbase && g rm -q 'plugins/g*.plugin' && g commit -qm gone25 && g checkout -q main
case_branch link        'ln -s /etc/shadow plugins/ln.plugin; rm claude-box-team; ln -s /bin/sh claude-box-team'
case_branch odd         "echo x >plugins/Bad.plugin; echo x >'plugins/a b.plugin'; mkdir -p plugins/sub; echo x >plugins/sub/y.plugin
                         echo x >\"plugins/x${ESC}]0;pwn${BEL}.plugin\"; echo x >'plugins/\$(touch PWNED).plugin'
                         echo x >\"plugins/n${NL}sudo rm -rf x.plugin\"; echo x >plugins/$(printf 'a%.0s' {1..33}).plugin
                         echo x >plugins/$(printf 'b%.0s' {1..32}).plugin; echo x >plugins/-x.plugin; echo x >plugins/hello.plugin.bak"
# (G5 Franks@opus.7, Franks@sonnet.9) submodule entries (gitlinks, mode 160000) as a plugin and as a
# script – set in the index only (no add -A: there is no folder in the work tree)
g checkout -q -b submod main \
  && g update-index --add --cacheinfo "160000,$(printf '1%.0s' {1..40}),plugins/sm.plugin" \
  && g update-index --add --cacheinfo "160000,$(printf '2%.0s' {1..40}),claude-box-sm" \
  && g commit -qm submod && g checkout -q main
# T type changes: regular -> symlink here; symlink -> regular and a deleted symlink against base 'lbase'
case_branch t-tolink    'rm plugins/hello.plugin; ln -s esp-idf.plugin plugins/hello.plugin'
case_branch lbase       'ln -s /etc/shadow plugins/lk.plugin; ln -s /etc/shadow plugins/lk2.plugin; ln -s /bin/sh claude-box-lnk'
g checkout -q -b t-back lbase && rm "$R/plugins/lk.plugin" && echo real >"$R/plugins/lk.plugin" \
  && g add -A && g commit -qm t-back && g checkout -q main
g checkout -q -b gone-link lbase && g rm -q plugins/lk2.plugin claude-box-lnk && g commit -qm gone-link && g checkout -q main
# a non-ASCII name: refused and %q-escaped also when the CALLER runs a UTF-8 locale
case_branch utf8        "echo x >plugins/$'\303\251'.plugin; echo x >claude-box-$'\303\251'; echo x >plugins/ok.plugin"

# hints BRANCH – install_hints on BASIS=main...BRANCH, output as 'log' shows it (sanitized)
hints() {
  ( set -euo pipefail; source "$TMP/fns.sh"
    BASIS=${HBASIS:-main} branch=$1 repo=${HREPO:-/srv/claude-reviewed/proj} workdir=$TMP/w
    mkdir -p "$workdir"; cd "$R"
    install_hints "$(git rev-parse "$1")" ) 2>&1 | ( source "$TMP/fns.sh"; sanitize )
}
# expect NAME BRANCH – compare with the lines on stdin
# In the expected text, <G> stands for the exact merge guard of BRANCH's commit and <c> for its
# short hash, <B>/<b> for main's hash (they differ per run): the guard is pinned here, once, word for word.
guard() {
  printf "{ git -C %s merge-base --is-ancestor %s HEAD || ! echo '✗ not merged yet – run the merge command first' >&2; } && " \
    "${2:-/srv/claude-reviewed/proj}" "$(git -C "$R" rev-parse "$1")"
}
expect() {
  local h G out
  cat >"$TMP/$2.want"
  h=$(git -C "$R" rev-parse "$2"); G=$(guard "$2")
  hints "$2" >"$TMP/$2.raw"
  local b; b=$(git -C "$R" rev-parse main)
  out=$(<"$TMP/$2.raw"); out=${out//"$G"/<G>}; out=${out//"${h:0:12}"/<c>}; out=${out//"$b"/<B>}; out=${out//"${b:0:12}"/<b>}
  printf '%s\n' "$out" >"$TMP/$2.out"
  if cmp -s "$TMP/$2.out" "$TMP/$2.want"; then pass "a: $1"; else
    fail "a: $1"; diff "$TMP/$2.want" "$TMP/$2.out" | sed 's/^/     | /' | cat -v; fi
}

expect "README only: nothing to install" readme <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  nothing to install – no host script or plugin file changed
EOF
expect "claude-box-team: installed like the other scripts, plus the team rebuild note, no setup run" team <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-team /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-team) /usr/local/bin/claude-box-team
  # claude-box-team changed: teams built before keep the old builder's files (a build with the
  #   same spec is 'up to date'). To regenerate a team you use, as you (not root):
  #   claude-box-team build <SPEC.md> --rebuild        (then: claude-box-team list)
  #   A change to the MANIFEST format also needs the matching verify_team change in claude-box-start
  #   (its own copy of verify_team) – check both in this review.
EOF
expect "start + review: both installed; a claude-box-team below a folder does not count" scripts <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-review /srv/claude-reviewed/proj/claude-box-start /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-review) /usr/local/bin/claude-box-review
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-start) /usr/local/bin/claude-box-start
EOF
expect "changed + new plugin: one install line (root, 644), a cmp each, a map hint for the new one, --plugins-only, a rollback line for the changed one only" plugins <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/esp-idf.plugin /srv/claude-reviewed/proj/plugins/new-one.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/esp-idf.plugin) /etc/claude-box/plugins/esp-idf.plugin
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/new-one.plugin) /etc/claude-box/plugins/new-one.plugin
  # new plugin 'new-one': no project gets it until it is mapped – as root, add 'new-one' to a project's
  #   line in /etc/claude-box/project-plugins ('project: … new-one'; if it replaces a plugin deleted
  #   below, in that plugin's place) before the setup run below
  <G>sudo claude-box-setup --plugins-only        # plugin files changed: rebuilds the plugin images
  # rollback 'esp-idf' if that rebuild fails (the version before this merge, <b>):
  #   t=$(mktemp /tmp/claude-box-rollback.XXXXXX) && git -C /srv/claude-reviewed/proj show <B>:plugins/esp-idf.plugin >"$t" && sudo install -o root -g root -m 644 "$t" /etc/claude-box/plugins/esp-idf.plugin && sudo claude-box-setup --plugins-only; rm -f -- "$t"
EOF
expect "mode-only change 100644 -> 100755 of a plugin and a script: installed like a content change (install -m sets the mode)" mode <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-start /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-start) /usr/local/bin/claude-box-start
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/hello.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/hello.plugin) /etc/claude-box/plugins/hello.plugin
  <G>sudo claude-box-setup --plugins-only        # plugin files changed: rebuilds the plugin images
  # rollback 'hello' if that rebuild fails (the version before this merge, <b>):
  #   t=$(mktemp /tmp/claude-box-rollback.XXXXXX) && git -C /srv/claude-reviewed/proj show <B>:plugins/hello.plugin >"$t" && sudo install -o root -g root -m 644 "$t" /etc/claude-box/plugins/hello.plugin && sudo claude-box-setup --plugins-only; rm -f -- "$t"
EOF
expect "deleted plugin: unmap first, --plugins-only, then the mapping check, then rm (no install line)" gone <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugins/hello.plugin is deleted by this change. If a project uses it: first, as root, remove 'hello'
  #   from its line in /etc/claude-box/project-plugins (the whole line if it was the only plugin – the
  #   project then uses the base image); the setup run below rebuilds, and only if it succeeds AND no
  #   project line still maps 'hello' the installed file is removed (one command, joined by &&):
  <G>sudo claude-box-setup --plugins-only && { command grep -Eq -- '^[^#]*[[:space:]:](hello)([[:space:]]|$)' /etc/claude-box/project-plugins; case $? in 1) ;; 0) ! echo '✗ still mapped in /etc/claude-box/project-plugins: hello – unmap first, then paste this line again' >&2 ;; *) ! echo '✗ cannot read /etc/claude-box/project-plugins (missing or unreadable) – kept: hello; check as root that no project line maps them: sudo grep -cE -- '\''^[^#]*[[:space:]:](hello)([[:space:]]|$)'\'' /etc/claude-box/project-plugins (0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed)) – then remove by hand: sudo rm -- /etc/claude-box/plugins/hello.plugin; or, as start needs the mapping readable by you (setup creates it 644): sudo chmod 644 /etc/claude-box/project-plugins, then paste this line again' >&2 ;; esac; } && sudo rm -- /etc/claude-box/plugins/hello.plugin        # plugin files changed: rebuilds the plugin images
EOF
expect "setup + plugin: plugin installed BEFORE the one full setup run (no extra --plugins-only), a rollback line" setup-plug <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-setup /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-setup) /usr/local/bin/claude-box-setup
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/hello.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/hello.plugin) /etc/claude-box/plugins/hello.plugin
  <G>sudo claude-box-setup        # setup changed: rebuilds the image and the plugin images
  # rollback 'hello' if that rebuild fails (the version before this merge, <b>):
  #   t=$(mktemp /tmp/claude-box-rollback.XXXXXX) && git -C /srv/claude-reviewed/proj show <B>:plugins/hello.plugin >"$t" && sudo install -o root -g root -m 644 "$t" /etc/claude-box/plugins/hello.plugin && sudo claude-box-setup --plugins-only; rm -f -- "$t"
EOF
expect "setup + deleted plugin: the full setup run, then rm" setup-gone <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-setup /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-setup) /usr/local/bin/claude-box-setup
  # plugins/esp-idf.plugin is deleted by this change. If a project uses it: first, as root, remove 'esp-idf'
  #   from its line in /etc/claude-box/project-plugins (the whole line if it was the only plugin – the
  #   project then uses the base image); the setup run below rebuilds, and only if it succeeds AND no
  #   project line still maps 'esp-idf' the installed file is removed (one command, joined by &&):
  <G>sudo claude-box-setup && { command grep -Eq -- '^[^#]*[[:space:]:](esp-idf)([[:space:]]|$)' /etc/claude-box/project-plugins; case $? in 1) ;; 0) ! echo '✗ still mapped in /etc/claude-box/project-plugins: esp-idf – unmap first, then paste this line again' >&2 ;; *) ! echo '✗ cannot read /etc/claude-box/project-plugins (missing or unreadable) – kept: esp-idf; check as root that no project line maps them: sudo grep -cE -- '\''^[^#]*[[:space:]:](esp-idf)([[:space:]]|$)'\'' /etc/claude-box/project-plugins (0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed)) – then remove by hand: sudo rm -- /etc/claude-box/plugins/esp-idf.plugin; or, as start needs the mapping readable by you (setup creates it 644): sudo chmod 644 /etc/claude-box/project-plugins, then paste this line again' >&2 ;; esac; } && sudo rm -- /etc/claude-box/plugins/esp-idf.plugin        # setup changed: rebuilds the image and the plugin images
EOF
expect "two deleted plugins: one setup && rm command naming both files" gone2 <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugins/esp-idf.plugin is deleted by this change. If a project uses it: first, as root, remove 'esp-idf'
  #   from its line in /etc/claude-box/project-plugins (the whole line if it was the only plugin – the
  #   project then uses the base image); the setup run below rebuilds, and only if it succeeds AND no
  #   project line still maps 'esp-idf' the installed file is removed (one command, joined by &&):
  # plugins/hello.plugin is deleted by this change. If a project uses it: first, as root, remove 'hello'
  #   from its line in /etc/claude-box/project-plugins (the whole line if it was the only plugin – the
  #   project then uses the base image); the setup run below rebuilds, and only if it succeeds AND no
  #   project line still maps 'hello' the installed file is removed (one command, joined by &&):
  <G>sudo claude-box-setup --plugins-only && { command grep -Eq -- '^[^#]*[[:space:]:](esp-idf|hello)([[:space:]]|$)' /etc/claude-box/project-plugins; case $? in 1) ;; 0) ! echo '✗ still mapped in /etc/claude-box/project-plugins: esp-idf hello – unmap first, then paste this line again' >&2 ;; *) ! echo '✗ cannot read /etc/claude-box/project-plugins (missing or unreadable) – kept: esp-idf hello; check as root that no project line maps them: sudo grep -cE -- '\''^[^#]*[[:space:]:](esp-idf|hello)([[:space:]]|$)'\'' /etc/claude-box/project-plugins (0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed)) – then remove by hand: sudo rm -- /etc/claude-box/plugins/esp-idf.plugin /etc/claude-box/plugins/hello.plugin; or, as start needs the mapping readable by you (setup creates it 644): sudo chmod 644 /etc/claude-box/project-plugins, then paste this line again' >&2 ;; esac; } && sudo rm -- /etc/claude-box/plugins/esp-idf.plugin /etc/claude-box/plugins/hello.plugin        # plugin files changed: rebuilds the plugin images
EOF
expect "rename (delete + add, no rename detection): the new name gets a map hint, the old one the guarded rm" rename <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/hello2.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/hello2.plugin) /etc/claude-box/plugins/hello2.plugin
  # new plugin 'hello2': no project gets it until it is mapped – as root, add 'hello2' to a project's
  #   line in /etc/claude-box/project-plugins ('project: … hello2'; if it replaces a plugin deleted
  #   below, in that plugin's place) before the setup run below
  # plugins/hello.plugin is deleted by this change. If a project uses it: first, as root, remove 'hello'
  #   from its line in /etc/claude-box/project-plugins (the whole line if it was the only plugin – the
  #   project then uses the base image); the setup run below rebuilds, and only if it succeeds AND no
  #   project line still maps 'hello' the installed file is removed (one command, joined by &&):
  <G>sudo claude-box-setup --plugins-only && { command grep -Eq -- '^[^#]*[[:space:]:](hello)([[:space:]]|$)' /etc/claude-box/project-plugins; case $? in 1) ;; 0) ! echo '✗ still mapped in /etc/claude-box/project-plugins: hello – unmap first, then paste this line again' >&2 ;; *) ! echo '✗ cannot read /etc/claude-box/project-plugins (missing or unreadable) – kept: hello; check as root that no project line maps them: sudo grep -cE -- '\''^[^#]*[[:space:]:](hello)([[:space:]]|$)'\'' /etc/claude-box/project-plugins (0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed)) – then remove by hand: sudo rm -- /etc/claude-box/plugins/hello.plugin; or, as start needs the mapping readable by you (setup creates it 644): sudo chmod 644 /etc/claude-box/project-plugins, then paste this line again' >&2 ;; esac; } && sudo rm -- /etc/claude-box/plugins/hello.plugin        # plugin files changed: rebuilds the plugin images
EOF

expect "setup only: unchanged from before (install, cmp, setup)" setup-only <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-setup /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-setup) /usr/local/bin/claude-box-setup
  <G>sudo claude-box-setup        # setup changed: rebuilds the image
EOF
expect "deleted script: a note, no install line for a missing file" del-script <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # claude-box-start is deleted by this change – /usr/local/bin/claude-box-start stays installed; remove it by hand if that is intended
EOF
expect "claude-box-shell (in the known set): installed like the others, no NEW warning" shell <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-shell /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-shell) /usr/local/bin/claude-box-shell
EOF
expect "a top-level script outside the known set (setup start review team shell): NEW warning, own install line each" newtool <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-start /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-start) /usr/local/bin/claude-box-start
  # NEW host script – read it in full before installing: claude-box-aaa
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-aaa /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-aaa) /usr/local/bin/claude-box-aaa
  # NEW host script – read it in full before installing: claude-box-newtool
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-newtool /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-newtool) /usr/local/bin/claude-box-newtool
EOF

expect "top-level claude-box-* names outside claude-box-[a-z]+: listed quoted, never installed; folders ignored" odd-script <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  <G>sudo install -m 755 /srv/claude-reviewed/proj/claude-box-start /usr/local/bin/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:claude-box-start) /usr/local/bin/claude-box-start
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-\$\(id\)
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-Shell
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: $'claude-box-e\E[2J'
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-review.orig
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-shell.bak
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: claude-box-x1
EOF
expect "symlink plugin / symlinked script: notes only, never installed" link <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # claude-box-team is a symlink in this change – not installable, see the warning below
  # plugins/ln.plugin is a symlink in this change – not installable, see the warning below
EOF

# ---- review-mock gaps (G5 Franks@opus.7, Franks@sonnet.9)
expect "submodule entries (160000) as a plugin and as a script: notes only, never installed" submod <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # claude-box-sm is a submodule entry in this change – not installable, see the warning below
  # plugins/sm.plugin is a submodule entry in this change – not installable, see the warning below
EOF
expect "T type change regular -> symlink: a note, no install, no rm, no rollback" t-tolink <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugins/hello.plugin is a symlink in this change – not installable, see the warning below
EOF
HBASIS=lbase expect "T type change symlink -> regular: installed as a NEW plugin (map hint), no rollback line" t-back <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/lk.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/lk.plugin) /etc/claude-box/plugins/lk.plugin
  # new plugin 'lk': no project gets it until it is mapped – as root, add 'lk' to a project's
  #   line in /etc/claude-box/project-plugins ('project: … lk'; if it replaces a plugin deleted
  #   below, in that plugin's place) before the setup run below
  <G>sudo claude-box-setup --plugins-only        # plugin files changed: rebuilds the plugin images
EOF
HBASIS=lbase expect "deleted symlink plugin and script: never installable, so notes and NO rm / setup line" gone-link <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # claude-box-lnk (deleted) was no regular file before this change – never installable, nothing to remove
  # plugins/lk2.plugin (deleted) was no regular file before this change – never installable, nothing to remove
EOF
utf8_want() { cat <<'EOF'
After the merge (from /srv/claude-reviewed/proj):
  # each command line checks first that <c> is merged (pasted before the merge: only a ✗ line)
  # paste into bash (bash syntax – not for fish or sh; zsh not tested)
  # plugin files: install only those a project uses (/etc/claude-box/project-plugins)
  <G>sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/ok.plugin /etc/claude-box/plugins/
  <G>cmp <(git -C /srv/claude-reviewed/proj show HEAD:plugins/ok.plugin) /etc/claude-box/plugins/ok.plugin
  # new plugin 'ok': no project gets it until it is mapped – as root, add 'ok' to a project's
  #   line in /etc/claude-box/project-plugins ('project: … ok'; if it replaces a plugin deleted
  #   below, in that plugin's place) before the setup run below
  <G>sudo claude-box-setup --plugins-only        # plugin files changed: rebuilds the plugin images
  # unexpected top-level file (host scripts: claude-box-<a-z>) – not installed: $'claude-box-\303\251'
  # not a plugin file setup accepts (name: a-z 0-9 -, at most 32, no folder) – not installed: $'plugins/\303\251.plugin'
EOF
}
# the caller's UTF-8 locale must not reach install_hints (its 'local LC_ALL=C'): non-ASCII names are
# refused and %q gives \ooo escapes, not the raw bytes. A box without a UTF-8 locale FAILs the first check.
u8=$(locale -a 2>/dev/null | grep -iEm1 '^(C|en_US)\.utf-?8$' || true)
check "a: UTF-8: a UTF-8 locale is available for the next check ($u8)" - eval "[[ -n '$u8' ]]"
# (want text from a file, not a pipe: expect must run in THIS shell, or its pass/fail count is lost)
utf8_want >"$TMP/utf8.in"
LC_ALL=$u8 expect "UTF-8 caller locale ($u8): non-ASCII names refused and \\ooo-quoted as under C" utf8 <"$TMP/utf8.in"
LC_ALL=C expect "C caller locale: the same output" utf8 <"$TMP/utf8.in"

# odd names: only the valid 32-char name is installed; every other one is a quoted '#' line
hints odd >"$TMP/odd.out"
b32=$(printf 'b%.0s' {1..32})
# hasline FILE LINE – FILE has exactly this line
hasline() { grep -qxF -- "$2" "$1"; }
Godd=$(guard odd)
odd_installed() {
  [[ $(grep -c 'sudo install' "$TMP/odd.out") == 1 ]] \
    && hasline "$TMP/odd.out" "  ${Godd}sudo install -o root -g root -m 644 /srv/claude-reviewed/proj/plugins/$b32.plugin /etc/claude-box/plugins/"
}
check "a: odd: the valid 32-char name is installed (and nothing else is)" "$TMP/odd.out" odd_installed
check "a: odd: no line outside '#' lines names a plugin file other than the valid one" "$TMP/odd.out" \
  eval "! grep -v '^  #' '$TMP/odd.out' | sed 's|plugins/$b32\\.plugin||g; s|/etc/claude-box/plugins/||g' | grep -q 'plugins/'"
check "a: odd: 8 refused names listed (upper case, space, folder, escape, \$(…), newline, 33 chars, leading -)" "$TMP/odd.out" \
  eval "[[ \$(grep -c '^  # not a plugin file setup accepts' '$TMP/odd.out') == 8 ]]"
check "a: odd: names are %q-quoted (\$'…' for the escape and the newline, \\\\ before \$( and space)" "$TMP/odd.out" \
  eval "grep -qF \"\\\$'plugins/x\\E]0;pwn\\a.plugin'\" '$TMP/odd.out' \
     && grep -qF \"\\\$'plugins/n\\nsudo rm -rf x.plugin'\" '$TMP/odd.out' \
     && grep -qF 'plugins/\\\$\\(touch\\ PWNED\\).plugin' '$TMP/odd.out' \
     && grep -qF 'plugins/a\\ b.plugin' '$TMP/odd.out'"
check "a: odd: no raw ESC/BEL byte and no line starting with 'sudo rm' from a name" "$TMP/odd.out" \
  eval "! grep -q \$'[\\e\\a]' '$TMP/odd.out' && ! grep -q '^sudo rm' '$TMP/odd.out'"
check "a: odd: plugins/hello.plugin.bak is not a plugin file (not listed at all)" "$TMP/odd.out" \
  eval "! grep -qF 'hello.plugin.bak' '$TMP/odd.out'"
check "a: odd: no file was created by a name (no PWNED)" - eval "[[ ! -e '$R/PWNED' && ! -e '$TMP/PWNED' ]]"

# notes cap (G5 Franks@sonnet.8): 20 notes, then one "… and N more" line
hints many25 >"$TMP/many25.out"; hints many20 >"$TMP/many20.out"
check "a: 25 refused names: the first 20 listed, then '… and 5 more not shown'" "$TMP/many25.out" \
  eval "[[ \$(grep -c '^  # not a plugin file' '$TMP/many25.out') == 20 ]] && grep -qF 'not installed: plugins/X20.plugin' '$TMP/many25.out' \
        && ! grep -qF 'X21' '$TMP/many25.out' && [[ \$(tail -n 1 '$TMP/many25.out') == '  # … and 5 more not shown (see the overall change)' ]]"
check "a: exactly 20 refused names: all 20 listed, no 'more' line" "$TMP/many20.out" \
  eval "[[ \$(grep -c '^  # not a plugin file' '$TMP/many20.out') == 20 ]] && ! grep -q 'more not shown' '$TMP/many20.out'"

# cap per class for VALID names (G5 Franks@sonnet fix list): 20 printed, then one '#' line with the
# count and a git command that lists the full change – that command, run in the repo, gives all 25
HREPO=$R hints valid25 >"$TMP/valid25.out"; HREPO=$R hints valid20 >"$TMP/valid20.out"
HREPO=$R HBASIS=gbase hints gone25 >"$TMP/gone25.out"
# listed FILE WHAT – run the 'list …: git -C …' command of FILE's "… and N more WHAT" line (on that
# line or a '#' line after it); prints its line count
listed() {
  local c; c=$(awk -v w="more $2 not shown" 'index($0, w) { on = 1 } on && /: git -C / { sub(/.*: git -C /, "git -C "); print; exit }' "$1")
  [[ -n $c ]] && eval "$c" | wc -l
}
v25_ok() {
  local f=$TMP/valid25.out
  [[ $(grep -c "cmp <(git -C $R show HEAD:plugins/v" "$f") == 20 ]] \
    && [[ $(grep 'sudo install -o root' "$f" | grep -o 'plugins/v[0-9]*\.plugin' | wc -l) == 20 ]] \
    && [[ $(grep -c "^  # new plugin 'v" "$f") == 20 ]] && ! grep -q 'v2[1-5]' "$f" \
    && grep -qF "  # … and 5 more plugin files not shown (not installed) – list (ALL not deleted plugins/*.plugin paths of the change: also the 20 above, paths in subfolders, refused names, symlinks and submodule entries): git -C $R diff --name-only --no-renames " "$f" \
    && [[ $(listed "$f" 'plugin files') == 25 ]]
}
check "a: 25 valid new plugins: 20 installed / cmp / map hints, then '… and 5 more plugin files' with a list command (lists 25)" \
  "$TMP/valid25.out" v25_ok
v25s_ok() {
  local f=$TMP/valid25.out
  [[ $(grep -c '^  # NEW host script' "$f") == 20 && $(grep -c 'sudo install -m 755' "$f") == 20 ]] \
    && ! grep -qE 'claude-box-x[u-y]' "$f" \
    && grep -qF '  # … and 5 more NEW host scripts not shown (not installed) – list (ALL added/changed/type-changed claude-box-* paths of the change: also the 20 above, the known scripts, paths below claude-box-* folders, refused names, symlinks and submodule entries): ' "$f" \
    && grep -qF " --diff-filter=AMT -- 'claude-box-*'" "$f" && grep -qF '# claude-box-start is deleted by this change' "$f" \
    && [[ $(listed "$f" 'NEW host scripts') == 25 ]]
}
check "a: 25 valid NEW host scripts: 20 shown with install + cmp, then '… and 5 more NEW host scripts' (list gives 25)" \
  "$TMP/valid25.out" v25s_ok
g25_ok() {
  local f=$TMP/gone25.out
  [[ $(grep -c '^  # plugins/g[0-9]*\.plugin is deleted by this change' "$f") == 20 ]] \
    && [[ $(grep '&& sudo rm --' "$f" | sed 's/.*&& sudo rm --//' | grep -o '/etc/claude-box/plugins/g[0-9]*\.plugin' | wc -l) == 20 ]] \
    && ! grep -q 'g2[1-5]' "$f" \
    && ! grep 'sudo rm --' "$f" | grep -q 'gl\.plugin' \
    && grep -qxF '  # plugins/gl.plugin (deleted) was no regular file before this change – never installable, nothing to remove' "$f" \
    && [[ $(grep -A7 -xF '  # … and 5 more deleted plugin files not shown (not removed below). Before any rm of one of them by' "$f") == "$g25_more" ]] \
    && [[ $(listed "$f" 'deleted plugin files') == 26 ]]
}
g25_more="  # … and 5 more deleted plugin files not shown (not removed below). Before any rm of one of them by
  #   hand: first, as root, unmap it as above, then check that no project line still maps it – with its
  #   name in place of <name> (only rc 1 = not mapped):
  #   n=<name>; command grep -Eq -- \"^[^#]*[[:space:]:](\$n)([[:space:]]|\\\$)\" /etc/claude-box/project-plugins; echo \$?
  #   (1 = not mapped; 0 = mapped; 2 = cannot read)
  #   Not every listed path was installable: the list holds
  #   ALL deleted plugins/*.plugin paths of the change – also the 20 above, paths in subfolders, refused
  #   names, and deleted symlinks and submodule entries (never installable, nothing to remove) – list: git -C $R diff --name-only --no-renames $(g rev-parse gbase)...$(g rev-parse gone25) --diff-filter=D -- 'plugins/*.plugin'"
check "a: 25 deleted regular plugins + 1 deleted symlink: 20 hints and 20 files in the rm, the symlink only noted, then the '… and 5 more' text (unmap first, check, ALL deleted paths) and a list that gives all 26" \
  "$TMP/gone25.out" g25_ok
# (G5 RT3 Franks@opus.1, @sonnet.1) the '<name>' template of the "more" block, with a HIDDEN name
# (g21) put in and run (real 'command grep'; $MAP in place of /etc/claude-box/project-plugins):
# rc 0 while 'proj: g21' maps it, rc 1 for a mapping that names only g2 and g210, rc 2 without a file.
# (G5 RT4 Franks@sonnet.2) the WHOLE pasted line (only the leading '  #   ' removed, its own
# '; echo $?' kept) runs: what it prints on stdout is the rc, and the legend is not on that line
g25_tmpl_rc() {
  local c; c=$(grep -F 'n=<name>;' "$TMP/gone25.out" | sed -e 's/^  #   //' \
               -e 's/n=<name>;/n=g21;/' -e "s|/etc/claude-box/project-plugins|$1|")
  [[ -n $c && $c == *'; echo $?' ]] || { echo none; return; }
  bash -c "$c" 2>/dev/null
}
printf 'proj: g21\n' >"$TMP/map-g21"; printf 'proj: g2 g210\n# p: g21\n' >"$TMP/map-g21no"
check "a: 25 deleted plugins: the '<name>' check with hidden g21 put in gives rc 0 for 'proj: g21', 1 for 'proj: g2 g210', 2 for no file" - \
  eval "[[ \$(g25_tmpl_rc '$TMP/map-g21') == 0 && \$(g25_tmpl_rc '$TMP/map-g21no') == 1 && \$(g25_tmpl_rc '$TMP/map-none') == 2 ]]"
# (G5 RT4 Franks@sonnet.1, @opus.1) the template pasted UNFILLED (n=<name> left in), against a
# mapping that does NOT map anything ('proj: g2 g210', so a run grep would say 1): it must fail
# loudly – no "1" (nor anything else) on stdout, bash exit != 0 (a syntax error: nothing runs)
g25_tmpl_unfilled() {
  local c rc; c=$(grep -F 'n=<name>;' "$TMP/gone25.out" | sed -e 's/^  #   //' \
                  -e "s|/etc/claude-box/project-plugins|$TMP/map-g21no|")
  [[ $c == 'n=<name>; '* ]] || return 1
  local out; out=$(cd "$TMP" && bash -c "$c" 2>/dev/null); rc=$?
  [[ -z $out && $rc != 0 && ! -e $TMP/name ]]
}
check "a: 25 deleted plugins: the '<name>' template pasted unfilled prints no '1' (no output at all), bash exits != 0" - g25_tmpl_unfilled
check "a: exactly 20 valid new plugins and NEW scripts: all 20 shown, no 'more' line" "$TMP/valid20.out" \
  eval "[[ \$(grep -c \"cmp <(git -C $R show HEAD:plugins/v\" '$TMP/valid20.out') == 20 && \$(grep -c '^  # NEW host script' '$TMP/valid20.out') == 20 ]] \
        && ! grep -q 'not shown' '$TMP/valid20.out'"

# (G5 D-opus.9) every block with command lines says once, right after the guard note, to paste it into bash
bash_note_ok() {
  local f
  for f in "$TMP"/*.raw; do
    grep -q '^  [^#]' "$f" && ! grep -q '^  nothing to install' "$f" || continue
    [[ $(grep -cxF '  # paste into bash (bash syntax – not for fish or sh; zsh not tested)' "$f") == 1 ]] \
      && grep -A1 '^  # each command line checks first' "$f" | tail -n 1 | grep -qF '# paste into bash' || { echo "$f"; return 1; }
  done
}
check "a: D-opus.9: every block with command lines has the one 'paste into bash' line after the guard note" - bash_note_ok

# D-opus.1: no printed command may depend on the cwd it is pasted in. relpaths FILE prints every
# non-'#' line that names a source by a relative path (a word starting with claude-box- or plugins/,
# optionally after ./, that is not the command right after 'sudo') or runs git without -C /<abs>.
relpaths() {
  grep -v '^  #' "$1" | grep -v '^After the merge' | awk '{
    bad = 0
    for (i = 1; i <= NF; i++) {
      w = $i; sub(/^<\(/, "", w)
      if (w ~ /^(\.\/)?(claude-box-|plugins\/)/ && $(i-1) != "sudo") bad = 1
      if (w == "git" && !($(i+1) == "-C" && $(i+2) ~ /^\//)) bad = 1
    }
    if (bad) print
  }'
}
for f in "$TMP"/*.raw "$TMP/odd.out"; do
  relpaths "$f" >"$f.rel"
  check "a: D-opus.1: no relative source path / git without -C in $(basename -- "${f%.*}")" "$f.rel" \
    eval "[[ ! -s '$f.rel' ]]"
done

# a repo path with a space, '%' and a backslash: %q gives '/x\ y/p%s\\nq'; that must reach every
# line unchanged (a printf FORMAT would turn '\\n' into '\n' or a newline)
HREPO='/x y/p%s\nq' hints scripts >"$TMP/qrepo.txt"
Qr='/x\ y/p%s\\nq'
Gq=$(guard scripts "$Qr")
qrepo_ok() {
  hasline "$TMP/qrepo.txt" "  ${Gq}sudo install -m 755 $Qr/claude-box-review $Qr/claude-box-start /usr/local/bin/" \
    && hasline "$TMP/qrepo.txt" "  ${Gq}cmp <(git -C $Qr show HEAD:claude-box-start) /usr/local/bin/claude-box-start"
}
HREPO='/x y/p%s\nq' hints plugins >"$TMP/qrepo-pl.txt"
Gqp=$(guard plugins "$Qr")
check "a: D-opus.1: repo path with a backslash, %q-quoted unchanged in the plugin install line" "$TMP/qrepo-pl.txt" \
  hasline "$TMP/qrepo-pl.txt" "  ${Gqp}sudo install -o root -g root -m 644 $Qr/plugins/esp-idf.plugin $Qr/plugins/new-one.plugin /etc/claude-box/plugins/"
check "a: D-opus.1: the repo path is %q-quoted in sources, git -C and the guard (space, %, backslash)" "$TMP/qrepo.txt" qrepo_ok

# ---- (a2) EXECUTE the printed lines (sudo and cmp stubbed: they only log their arguments) in a
# clone R2 of the scratch repo whose path the hints name – before and after merging the branch
R2=$TMP/srv/reviewed2/proj
git clone -q "$R" "$R2" && git -C "$R2" checkout -q main
git -C "$R2" fetch -q origin setup-plug:setup-plug
# run_hints FILE – every non-'#' command line of FILE, in a bash whose sudo/cmp only log; stdout+stderr
# go to FILE.run, the stub calls to FILE.log. (Pasted lines: one failed line does not stop the next.)
run_hints() {
  grep -v '^  #' "$1" | grep '^  ' | sed 's/^  //' >"$1.sh"
  : >"$1.log"
  # The mapping check reads the scratch mapping $MAP in place of /etc/claude-box/project-plugins:
  # as 'command grep' (logged 'command grep map'; a function named 'command' stands in for the
  # builtin here), as a bare grep (logged 'grep map'; the form before G5 RT2 Franks@opus.3) or as
  # 'sudo grep' (the form before G5 D-opus.7). A set SUDO_GREP_RC makes 'sudo grep' fail with that
  # status WITHOUT running grep: a failed or cancelled password prompt (sudo exits 1). A set
  # GREP_FN_RC makes the bare grep a user's shell function that returns that status (logged 'grep fn').
  LOG=$1.log MAP=${MAP:-$TMP/no-map} SUDO_GREP_RC=${SUDO_GREP_RC-} GREP_FN_RC=${GREP_FN_RC-} bash -c '
    mapgrep() {
      local a=() x; for x; do a+=("${x/#\/etc\/claude-box\/project-plugins/$MAP}"); done
      builtin command grep "${a[@]}"
    }
    command() {
      if [[ $1 == grep && " $* " == *" /etc/claude-box/project-plugins "* ]]; then
        echo "command grep map" >>"$LOG"; shift; mapgrep "$@"; return
      fi
      builtin command "$@"
    }
    grep() {
      [[ " $* " == *" /etc/claude-box/project-plugins "* ]] || { builtin command grep "$@"; return; }
      [[ -z $GREP_FN_RC ]] || { echo "grep fn" >>"$LOG"; return "$GREP_FN_RC"; }
      echo "grep map" >>"$LOG"; mapgrep "$@"
    }
    sudo() {
      if [[ $1 == grep ]]; then
        echo "sudo grep" >>"$LOG"; shift
        [[ -z $SUDO_GREP_RC ]] || return "$SUDO_GREP_RC"
        mapgrep "$@"; return
      fi
      echo "sudo $*" >>"$LOG"
    }
    cmp() { echo "cmp $2" >>"$LOG"; }
    while IFS= read -r line; do eval "$line"; done <"$1"' _ "$1.sh" >"$1.run" 2>&1
}
HREPO=$R2 hints setup-plug >"$TMP/x-sp.txt"
run_hints "$TMP/x-sp.txt"
check "a2: merge guard: pasted BEFORE the merge, no line runs sudo or cmp" "$TMP/x-sp.txt.log" \
  eval "[[ ! -s '$TMP/x-sp.txt.log' ]]"
check "a2: merge guard: ... and every command line printed the ✗ not-merged line (5 lines)" "$TMP/x-sp.txt.run" \
  eval "[[ \$(grep -c '^✗ not merged yet – run the merge command first\$' '$TMP/x-sp.txt.run') == 5 ]]"
git -C "$R2" -c user.name=t -c user.email=t@t merge -q --no-ff --no-edit setup-plug
run_hints "$TMP/x-sp.txt"
cat >"$TMP/x-sp.want" <<EOF
sudo install -m 755 $R2/claude-box-setup /usr/local/bin/
cmp /usr/local/bin/claude-box-setup
sudo install -o root -g root -m 644 $R2/plugins/hello.plugin /etc/claude-box/plugins/
cmp /etc/claude-box/plugins/hello.plugin
sudo claude-box-setup
EOF
check "a2: merge guard: after the merge every line runs, absolute sources from the reviewed copy" "$TMP/x-sp.txt.log" \
  cmp -s "$TMP/x-sp.txt.log" "$TMP/x-sp.want"
check "a2: ... and no ✗ line" "$TMP/x-sp.txt.run" eval "! grep -q '✗' '$TMP/x-sp.txt.run'"
# the '#' rollback line (the line after "# rollback 'hello' …"), uncommented and EXECUTED after the
# merge. sudo is stubbed: it logs, and 'sudo install … SRC DST' / 'sudo tee DST' write into the
# scratch target $TGT (stands for /etc/claude-box/plugins/hello.plugin, pre-filled with the
# "installed" new version). run_rb NAME [git-fails]: with git-fails, git is a function that prints a
# fatal error and exits 128 (as from a root shell: "dubious ownership"; or BASIS lost the file).
sed -n "/^  # rollback 'hello' /{n;s/^  #   //p;}" "$TMP/x-sp.txt" >"$TMP/x-rb.sh"
run_rb() {
  local n=$1
  printf 'INSTALLED v2\n' >"$TMP/x-rb-$n.tgt"; : >"$TMP/x-rb-$n.log"
  LOG=$TMP/x-rb-$n.log TGT=$TMP/x-rb-$n.tgt FAILGIT=${2:-} TMPDIR=$TMP/rbtmp-$n bash -c '
    mkdir -p "$TMPDIR"
    [[ -z $FAILGIT ]] || git() { echo "fatal: detected dubious ownership" >&2; return 128; }
    sudo() {
      echo "sudo $*" >>"$LOG"
      case $1 in
        install) cat -- "${@: -2:1}" >"$TGT" ;;
        tee)     cat >"$TGT" ;;
      esac
    }
    shopt -s nullglob; before=(/tmp/claude-box-rollback.*)
    source "$1"
    [[ -z $(ls -A "$TMPDIR") ]] || echo "temp file left: $(ls -A "$TMPDIR")"
    after=(/tmp/claude-box-rollback.*)
    [[ ${#after[@]} -le ${#before[@]} ]] || echo "temp file left in /tmp: ${after[*]}"' _ "$TMP/x-rb.sh" >"$TMP/x-rb-$n.run" 2>&1
}
run_rb ok
rollback_ok() {
  [[ $(wc -l <"$TMP/x-rb.sh") == 1 && $(<"$TMP/x-rb-ok.tgt") == 'v1 plugins/hello.plugin' ]] \
    && [[ $(<"$TMP/x-rb-ok.log") =~ ^'sudo install -o root -g root -m 644 '(/tmp/claude-box-rollback\.[A-Za-z0-9]{6})' /etc/claude-box/plugins/hello.plugin'$'\n''sudo claude-box-setup --plugins-only'$ ]] \
    && [[ ! -e ${BASH_REMATCH[1]} ]] && ! grep -q 'temp file left' "$TMP/x-rb-ok.run"
}
check "a2: rollback line (uncommented, run after the merge) writes the pre-merge plugin file, then --plugins-only" "$TMP/x-rb-ok.log" rollback_ok
# (G5 RT2 Franks@opus.2) the temp file comes from /tmp/claude-box-rollback.XXXXXX, never from
# $TMPDIR: run_rb points TMPDIR to a scratch folder, which must stay empty; the temp file is gone after
check "a2: rollback temp file: /tmp/claude-box-rollback.XXXXXX (removed after), nothing created in \$TMPDIR" "$TMP/x-rb-ok.log" \
  eval "grep -qE '^sudo install .* /tmp/claude-box-rollback\.[A-Za-z0-9]{6} ' '$TMP/x-rb-ok.log' && [[ -d '$TMP/rbtmp-ok' && -z \$(ls -A '$TMP/rbtmp-ok') ]] \
        && [[ ! -e \$(grep -oE '/tmp/claude-box-rollback\.[A-Za-z0-9]{6}' '$TMP/x-rb-ok.log') ]]"
# (G5 D-opus.8) git show FAILS: the installed plugin stays as it was (no truncation), no install,
# no setup run, and the temp file is gone
run_rb gitfail fail
rollback_gitfail_ok() {
  [[ $(<"$TMP/x-rb-gitfail.tgt") == 'INSTALLED v2' && ! -s "$TMP/x-rb-gitfail.log" ]] \
    && grep -qF 'fatal: detected dubious ownership' "$TMP/x-rb-gitfail.run" && ! grep -q 'temp file left' "$TMP/x-rb-gitfail.run"
}
check "a2: rollback line with a failing git show: installed plugin unchanged, no sudo call (no setup), temp file removed" \
  "$TMP/x-rb-gitfail.run" rollback_gitfail_ok

# deleted plugin (G5 D-opus.2): the printed chain EXECUTED after the merge against a scratch
# mapping $MAP (the stub's grep reads it in place of /etc/claude-box/project-plugins): the rm is
# reached only if no non-comment line maps the name
R3=$TMP/srv/reviewed3/proj
git clone -q "$R" "$R3" && git -C "$R3" checkout -q main && git -C "$R3" fetch -q origin gone:gone
HREPO=$R3 hints gone >"$TMP/x-gone.txt"
git -C "$R3" -c user.name=t -c user.email=t@t merge -q --no-ff --no-edit gone
# map_case NAME WANT MAPPING-TEXT|-  ('-': no mapping file at all; '!': a mapping that maps hello,
# mode 000 = unreadable). WANT: yes = rm reached; no = 'still mapped – unmap first', rm not reached;
# keep = 'cannot read … – kept', rm not reached. Every case: the check never runs under sudo.
map_case() {
  local n=$1 want=$2
  if [[ $3 == - ]]; then MAP=$TMP/map-absent; rm -f -- "$MAP"
  elif [[ $3 == ! ]]; then MAP=$TMP/map-$n; printf 'proj: hello\n' >"$MAP"; chmod 000 "$MAP"
  else MAP=$TMP/map-$n; printf '%s\n' "$3" >"$MAP"; fi
  cp "$TMP/x-gone.txt" "$TMP/x-gone-$n.txt"
  MAP=$MAP run_hints "$TMP/x-gone-$n.txt"
  local log=$TMP/x-gone-$n.txt.log run=$TMP/x-gone-$n.txt.run
  cat "$run" >>"$log"
  case $want in
    no) check "a2: deleted plugin, mapping $n: setup runs, rm NOT reached, 'still mapped – unmap first' printed" "$log" \
      eval "grep -qxF 'sudo claude-box-setup --plugins-only' '$log' && ! grep -q '^sudo rm' '$log' \
            && grep -qF '✗ still mapped in /etc/claude-box/project-plugins: hello – unmap first' '$run'" ;;
    keep) check "a2: deleted plugin, mapping $n: setup runs, rm NOT reached, 'cannot read … – kept: hello' with the manual remedy (root count, sudo rm by hand, or chmod 644 as start needs it readable)" "$log" \
      eval "grep -qxF 'sudo claude-box-setup --plugins-only' '$log' && ! grep -q '^sudo rm' '$log' \
            && grep -qxF \"✗ cannot read /etc/claude-box/project-plugins (missing or unreadable) – kept: hello; check as root that no project line maps them: sudo grep -cE -- '^[^#]*[[:space:]:](hello)([[:space:]]|\\\$)' /etc/claude-box/project-plugins (0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed)) – then remove by hand: sudo rm -- /etc/claude-box/plugins/hello.plugin; or, as start needs the mapping readable by you (setup creates it 644): sudo chmod 644 /etc/claude-box/project-plugins, then paste this line again\" '$run'" ;;
    yes) check "a2: deleted plugin, mapping $n: setup runs, then the rm of the installed file" "$log" \
      eval "grep -qxF 'sudo claude-box-setup --plugins-only' '$log' \
            && grep -qxF 'sudo rm -- /etc/claude-box/plugins/hello.plugin' '$log' && ! grep -qF '✗' '$run'" ;;
  esac
  check "a2: deleted plugin, mapping $n: the mapping check is 'command grep' (no alias or function), never under sudo" "$log" \
    eval "grep -qxF 'command grep map' '$log' && ! grep -qxE 'grep (map|fn)|sudo grep' '$log'"
  [[ $3 != ! ]] || chmod 600 "$MAP"
}
map_case only    no  'proj: hello'
map_case last    no  'other: esp-idf'$'\n''proj: esp-idf hello'
map_case middle  no  'proj: esp-idf hello foo'
map_case crlf    no  'proj: hello'$'\r'
map_case absent  keep -
map_case unreadable keep !
map_case unmapped yes '# Image plugins per project'$'\n''# myproject: hello'$'\n''  # proj: hello'$'\n''proj: hello-x xhello'$'\n''hello: esp-idf'
map_case empty   yes ''
# (G5 D-opus.7) sudo's own failure (rc 1: password prompt failed or cancelled) for a 'sudo grep' while
# the name IS mapped: the rm must not be reached. Moot with the plain grep (no sudo is asked) – shown here.
SUDO_GREP_RC=1 map_case sudofail no 'proj: hello'
# (G5 RT2 Franks@opus.3) a shell function named grep that returns 1 ("no match") while the name IS
# mapped: 'command grep' skips it, so the rm must not be reached
GREP_FN_RC=1 map_case grepfn no 'proj: hello'
# (G5 RT3 Franks@opus.2; RT4 Franks@opus.2, @sonnet.3) the root check of the 'kept' text is a COUNT,
# run as printed (with its 'sudo') against a scratch mapping: sudo is a stub that runs the command
# (ok) or, like a failed or cancelled password prompt, prints its error on stderr and exits 1 without
# running grep (fail). It prints 1 while hello is mapped, 0 when not, and NOTHING on stdout under fail
keep_count() {
  local c; c=$(grep -o "sudo grep -cE -- .* /etc/claude-box/project-plugins (0 = not mapped" "$TMP/x-gone-absent.txt.run" \
               | sed -e 's/ (0 = not mapped$//' -e "s|/etc/claude-box/project-plugins|$1|")
  [[ -n $c ]] || { echo none; return; }
  SUDO_MODE=$2 bash -c '
    sudo() {
      if [[ $SUDO_MODE == fail ]]; then echo "sudo: a password is required" >&2; return 1; fi
      "$@"
    }
    eval "$1"' _ "$c" 2>/dev/null
}
printf 'other: esp-idf\nproj: esp-idf hello\n' >"$TMP/map-kl"; printf '# proj: hello\nproj: hello-x\n' >"$TMP/map-kl0"
check "a2: 'kept' text: its root check (a count, run with a sudo stub) prints 1 while mapped, 0 when not, nothing on stdout when sudo fails" - \
  eval "[[ \$(keep_count '$TMP/map-kl' ok) == 1 && \$(keep_count '$TMP/map-kl0' ok) == 0 && -z \$(keep_count '$TMP/map-kl' fail) && -z \$(keep_count '$TMP/map-kl0' fail) ]] \
        && grep -qF '(0 = not mapped; a number > 0 = mapped; nothing or an error = unknown (sudo or the file failed))' '$TMP/x-gone-absent.txt.run'"

# ---- (b) the whole script, 'log --summary', on a copy with REVIEWED_ROOT in the temp folder
sed 's|^REVIEWED_ROOT=/srv/claude-reviewed |REVIEWED_ROOT='"$TMP"'/srv/reviewed |' "$REVIEW" >"$TMP/cbr"
check "b: the copy differs from claude-box-review only in the REVIEWED_ROOT line" - \
  eval "[[ \$(diff '$REVIEW' '$TMP/cbr' | grep -c '^[<>]') == 2 ]]"
for b in odd plugins team; do g update-ref "refs/remotes/box/$b" "refs/heads/$b"; done
bash "$TMP/cbr" log --summary proj odd >"$TMP/b-odd.out" 2>&1; rc=$?
check "b: log --summary on the odd branch runs (rc 0)" "$TMP/b-odd.out" eval "[[ $rc == 0 ]]"
b_odd_ok() {
  hasline "$TMP/b-odd.out" "After the merge (from $TMP/srv/reviewed/proj):" \
    && hasline "$TMP/b-odd.out" "  $(guard odd "$TMP/srv/reviewed/proj")sudo install -o root -g root -m 644 $TMP/srv/reviewed/proj/plugins/$b32.plugin /etc/claude-box/plugins/"
}
check "b: summary has the After-the-merge block with the valid plugin's install line" "$TMP/b-odd.out" b_odd_ok
check "b: no ESC or BEL byte anywhere in the output (sanitize + %q)" "$TMP/b-odd.out" \
  eval "! grep -q \$'[\\e\\a]' '$TMP/b-odd.out'"
check "b: the summary runs through to its END line and merge command" "$TMP/b-odd.out" \
  eval "grep -qF '===== END (summary only)' '$TMP/b-odd.out' && grep -q ' merge proj odd [0-9a-f]\\{40\\}\$' '$TMP/b-odd.out'"
bash "$TMP/cbr" log --summary proj plugins >"$TMP/b-pl.out" 2>&1; rc=$?
check "b: plugins branch: --plugins-only line in the summary, before the merge command" "$TMP/b-pl.out" \
  eval "[[ $rc == 0 ]] && grep -n -- '--plugins-only' '$TMP/b-pl.out' | head -1 | cut -d: -f1 | \
        { read -r a; z=\$(grep -n ' merge proj plugins [0-9a-f]' '$TMP/b-pl.out' | cut -d: -f1); (( a > 0 && a < z )); }"
bash "$TMP/cbr" log proj team </dev/null >"$TMP/b-team.out" 2>&1; rc=$?
check "b: full log (not a tty, no pager) of the team branch shows the team hint" "$TMP/b-team.out" \
  eval "[[ $rc == 0 ]] && grep -qF 'claude-box-team build <SPEC.md> --rebuild' '$TMP/b-team.out' \
     && grep -qF '===== OVERALL CHANGE' '$TMP/b-team.out'"

# ---- (c) the pattern is setup's
re_setup=$(sed -n "s/^PLUGIN_NAME_RE='\^\(.*\)\\$'\$/\1/p" "$SETUP")
re_review=$(sed -n "s/^  local plugin_re='\^plugins\/(\(.*\))\\\\\\.plugin\\$'.*/\1/p" "$REVIEW")
check "c: install_hints' plugin name pattern = setup's PLUGIN_NAME_RE ($re_setup)" - \
  eval "[[ -n '$re_setup' && '$re_setup' == '$re_review' ]]"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
