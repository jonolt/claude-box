#!/usr/bin/env bash
# =============================================================================
#  tests/plugin-mock.sh – checks the podman-free parts of the image plugins (claude-box-setup
#  step 7, T7a) and start's session command line. No root, no network, no podman; writes only
#  to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/plugin-mock.sh      (exit 0 = all PASS)
#
#  Like tests/serial-mock.sh, the functions under test are cut out of the scripts by name (never
#  copied here), so the test runs the code as committed. Covered: the @env deny list and @writes
#  validation (via parse_plugin), the three rendered plugin Containerfiles (sys/bodies/final: apt
#  only in sys, bodies only COPY + build RUN, no RUN after a plugin ENV line, rm -rf
#  /etc/claude-code before the managed-settings COPY, absolute rm/chmod/mkdir, CMD by absolute
#  path), the input hash, the image names, the bodies allowlist (bodies_diff_ok on given 'podman
#  diff' lines), the mounted-image checks (image_facts_sh run against a mock image tree with a
#  stubbed 'podman image mount' – one test-only rewrite: its PATH line – and image_facts_ok), the
#  stale-image filter, both config readers with a last line without newline, the cleanup
#  orchestration with a stub as_claude that logs argv and returns scripted exit codes (podman_build
#  exit-code mapping, on_exit order, keep set and time limits, on_exit with a dead stdout/stderr,
#  unmapped-project cleanup and archive, unmapping only after the loop, the go-live order and the
#  removal of a previous image's parents), the facts checks added in GF-1 (symlinks below /opt
#  resolved inside the mock image, /opt/<n>/.plugin hashes, C-folder owner/mode via a stat stub that
#  maps the test user to 0:0, @path name collisions, dead wrappers), GF-2 (run-time-only link targets,
#  links and /tmp/h/ text below @writes, missing @path, old records without parents, parents' rmi
#  refused, 'image not known' = gone), start's choice of a project's image (T7b: project_image_entry
#  with a root_policy stub, plugin_image_use with a stub as_claude answering 'podman image inspect'), and (grep
#  level) that step 7 wires it together and start ends its podman run in /usr/local/bin/claude, and
#  --base-only (BO-1: setup's option block, snapshot block and step 7 cut out by marker lines and run
#  with stubs – parsing, the --plugins-only conflict, no snapshot, no plugin podman call, files
#  unchanged, the stale-pins notice). The
#  facts script runs under dash and bash when installed. NOT covered: anything podman does – build,
#  diff output format, image mount/unshare, verify run, tag/untag/rmi semantics, 'podman images'
#  output, df; and the order of the step-7 calls (grep only).
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)") && [[ -d $TMP && $TMP == /?* ]] || { echo "FAIL: cannot create a temp folder (mktemp -d)"; exit 1; }
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()   { grep -qF -- "$2" "$1"; }
# line FILE TEXT – number of the first line that is exactly TEXT (empty if none)
line()  { grep -nxF -- "$2" "$1" | head -1 | cut -d: -f1; }
# lineof FILE TEXT – number of the first line that contains TEXT (empty if none)
lineof() { grep -nF -- "$2" "$1" | head -1 | cut -d: -f1; }

# extract FILE NAME – the same extractor as tests/serial-mock.sh
extract() {
  awk -v n="$2" '
    !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; *}$/) exit; next }
    on { print; if ($0 == "}") exit }' "$1"
}
var() { grep -E "^$2=" "$1"; }
run() {
  local f=$1; shift
  ( set -e; "$@" ) >"$f" 2>&1
  rc=$?
}

# ---- the code under test
SETUP_FUNCS=(abort env_key_denied plugin_path_ok writes_path_ok parse_plugin plugins_snapshot
             render_plugin_containerfiles plugin_input_hash list_capped podman_err_line bodies_diff_ok
             image_facts_sh image_facts_ok image_facts_args read_project_images
             podman_build image_layers parent_of_kept rmi_unless_kept on_exit manifest_image cleanup_unmapped
             plugin_image_ref plugin_build_ref plugin_sys_ref plugin_bod_ref stale_plugin_ids claude_code_dir_ok
             cleanup_podman manifest_parents unmap_projects plugin_go_live write_project_images in_image
             parents_unknown rmi_refused_hint on_signal stale_build_containers
             stale_debian_id ours_stale_ctr stale_images_notice inspect_id image_pins
             empty_mapping_check   # BO-12 item 5: called in the snapshot block
             store_avail   # BO-12 item 7: step 7's df reader
             step_ts)   # BO-9: SDL's step-7 time-stamp lines (f1ae31e) – step 7 harnesses run them
: >"$TMP/setup.sh"
missing=()
for f in "${SETUP_FUNCS[@]}"; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f")
  cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in PLUGIN_NAME_RE PLUGIN_IMAGE_PREFIX WRITES_ROOT_RE WRITES_NEVER WRITES_NEVER_GLOB \
         CLEANUP_TIMEOUT BUILD_KILL_AFTER CHECK_KILL_AFTER CLAUDE_VERSION_TIMEOUT FACTS_TIMEOUT STALE_CTR_RE STALE_BASE_CTR_RE STALE_DEB_ID \
         SPACE_MIN; do
  var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v")
done
# The base Containerfile: setup's heredoc written to $ctx/Containerfile that starts with
# 'ARG DEBIAN_REF' (the proxy's Containerfile is written the same way, from ALPINE_REF)
awk '/^cat > "\$ctx\/Containerfile" <<.EOF.$/ { on = 1; buf = ""; next }
     on && /^EOF$/ { if (buf ~ /^ARG DEBIAN_REF\n/) { printf "%s", buf; exit } on = 0; next }
     on { buf = buf $0 "\n" }' "$SETUP" >"$TMP/Containerfile.base"
[[ $(head -1 "$TMP/Containerfile.base") == 'ARG DEBIAN_REF' ]] || missing+=("setup:base Containerfile heredoc")
if (( ${#missing[@]} )); then
  echo "FAIL extract: not found: ${missing[*]}"; exit 1
fi
# BO-7 (base-inputs label): extracted the same way; if missing (an older setup), one FAIL and a stub
# that fails, so every other case still runs
for f in base_inputs_hash image_base_inputs; do
  extract "$SETUP" "$f" >"$TMP/fn"
  if [[ -s $TMP/fn ]]; then cat "$TMP/fn" >>"$TMP/setup.sh"
  else echo "FAIL extract (BO-7): setup:$f not found"; nfail=$((nfail + 1)); echo "$f() { return 1; }" >>"$TMP/setup.sh"; fi
done
T() { declare -gA PL_VERSION=() PL_DEPENDS=() PL_APT=() PL_ENV=() PL_PATH=() PL_GIT=() PL_WRITES=() PL_SHA=()
      declare -gA FACT_SIZE=() FACT_DL=() PROJ_PLUGINS=() proj_image=(); declare -ga FACT_APT=() FACT_CPATHS=() PROJECTS=()
      PLUGIN_DIR=$TMP/plugins; source "$TMP/setup.sh"; }
# load NAME FILE – parse a plugin file into the PL_* arrays (as plugins_snapshot does)
load() {
  parse_plugin "$2" "$1"
  PL_VERSION[$1]=$P_VERSION PL_APT[$1]=${P_APT[*]} PL_ENV[$1]=${P_ENV[*]} PL_PATH[$1]=${P_PATH[*]}
  PL_GIT[$1]=${P_GIT[*]} PL_WRITES[$1]=${P_WRITES[*]} PL_DEPENDS[$1]=${P_DEPENDS[*]} PL_SHA[$1]=0000
}

# mkplugin NAME HEADERLINE… – a plugin file with the given extra header lines
mkplugin() {
  local n=$1; shift
  { echo '#!/bin/bash'; echo "# @name: $n"; echo '# @version: 1'
    for l in "$@"; do echo "$l"; done
    echo '# ---- body ----'; echo 'exit 0'; } >"$TMP/$n.plugin"
}

# ---- 1. @env deny list (parse_plugin -> env_key_denied)
envtest() { T; parse_plugin "$TMP/e.plugin" e && echo "OK ${P_ENV[*]}"; }
for k in BASH_ENV ENV NODE_OPTIONS GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 \
         GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_CONFIG_PARAMETERS \
         PATH HOME LD_PRELOAD HTTPS_PROXY NO_PROXY ANTHROPIC_API_KEY CLAUDE_CONFIG_DIR BOX_WIPE \
         GIT_AUTHOR_NAME GIT_SSH_COMMAND NODE_PATH NODE_EXTRA_CA_CERTS PYTHONPATH PYTHONSTARTUP PERL5LIB \
         PERL5OPT RUBYOPT JAVA_TOOL_OPTIONS _JAVA_OPTIONS SSL_CERT_FILE CURL_CA_BUNDLE REQUESTS_CA_BUNDLE \
         XDG_CONFIG_HOME TMPDIR LD_LIBRARY_PATH GCONV_PATH LOCPATH NLSPATH GLIBC_TUNABLES MALLOC_ARENA_MAX \
         OPENSSL_CONF OPENSSL_MODULES BUN_OPTIONS SHELLOPTS BASHOPTS EDITOR VISUAL PAGER MANPAGER \
         PIP_INDEX_URL PIP_CONFIG_FILE NPM_CONFIG_REGISTRY UV_INDEX_URL UV_OFFLINE \
         SSH_ASKPASS BROWSER LESSOPEN LESSCLOSE JDK_JAVA_OPTIONS PROMPT_COMMAND CDPATH HOSTALIASES \
         RES_OPTIONS LOCALDOMAIN TERMINFO TERMINFO_DIRS INPUTRC ZDOTDIR PS4 GLOBIGNORE BASH_XTRACEFD TZDIR \
         MAKEFLAGS GNUPGHOME GOFLAGS CARGO_HOME CARGO_BUILD_RUSTC_WRAPPER RUSTC_WRAPPER LUA_PATH LUA_INIT \
         DEBUGINFOD_URLS WGETRC GEM_HOME GEM_PATH SSLKEYLOGFILE; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k rejected" "$TMP/env-$k" eval "[[ \$rc != 0 ]] && has '$TMP/env-$k' '@env may not set $k'"
done
for k in HELLO_GREETING ENVIRONMENT IDF_PATH ZEPHYR_BASE NCS_VERSION IDF_TOOLS_PATH GOROOT; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k accepted" "$TMP/env-$k" eval "[[ \$rc == 0 ]] && has '$TMP/env-$k' 'OK $k=x'"
done
# the shipped test plugin still parses (and declares no @writes)
hellotest() { T; parse_plugin "$HERE/../plugins/hello.plugin" hello && echo "OK ${P_ENV[*]} ${P_PATH[*]} W=${P_WRITES[*]}."; }
run "$TMP/hello" hellotest
check "env: plugins/hello.plugin parses" "$TMP/hello" eval \
  "[[ \$rc == 0 ]] && has '$TMP/hello' 'OK HELLO_GREETING=hello-from-the-hello-plugin /opt/hello/bin W=.'"
hellover() { T; parse_plugin "$HERE/../plugins/hello.plugin" hello && echo "VERSION $P_VERSION"; }
run "$TMP/hellov" hellover
check "env: hello.plugin v3 (smoke in a mktemp folder) still parses, version 3" "$TMP/hellov" eval "[[ \$rc == 0 ]] && grep -qx 'VERSION 3' '$TMP/hellov'"
# hello's smoke (README "Smoke tests"): build, sm_res, sm_expect and smoke cut out of the plugin by
# name and run against a fake tree – the real build() writes $P/bin/hello, $P/.plugin is the real
# file (check 7 runs its dispatcher), /work is a scratch folder. Stubs (the box has none of these as
# in the image): jq, id -u (1000 = box), and touch (the mock tree is writable, the image's /opt is
# not – the stub fails with GNU's EROFS text; TOUCH=uutils: another text, TOUCH=ok: it creates the
# file and succeeds, TOUCH=rc1made: it creates the file but exits 1). Check 5 decides on the status
# and the file only (G5 Franks@opus.8), never on the text.
HS=$TMP/hsmoke; mkdir -p "$HS/opt/hello" "$HS/work" "$HS/stub"
for f in build sm_res sm_expect smoke; do extract "$HERE/../plugins/hello.plugin" "$f"; done >"$HS/fns.sh"
cp "$HERE/../plugins/hello.plugin" "$HS/opt/hello/.plugin"
printf '#!/bin/sh\n[ "$1 $2" = "-n 1 + 1" ] && echo 2\n' >"$HS/stub/jq"
printf '#!/bin/sh\n[ "$1" = -u ] && echo 1000\n' >"$HS/stub/id"
cat >"$HS/stub/touch" <<'EOS'
#!/bin/sh
case ${TOUCH:-} in
  uutils)  echo "touch: cannot touch '$1': Read-only file system (os error 30)" >&2; exit 1 ;;
  ok)      : >"$1"; exit 0 ;;
  rc1made) : >"$1"; exit 1 ;;
esac
echo "touch: cannot touch '$1': Read-only file system" >&2; exit 1
EOS
chmod 755 "$HS/stub/"*
hsmoke() {  # hsmoke GREETING ROOT [ARG…] – runs smoke; output in $HS/out, rc in hrc
  local g=$1 r=$2; shift 2
  ( set -euo pipefail; P=$HS/opt/hello SMOKE_ROOT=$r; source "$HS/fns.sh"; build
    export HELLO_GREETING=$g PATH=$HS/stub:$P/bin:$PATH; smoke "$@" ) >"$HS/out" 2>&1; hrc=$?
}
hsmoke hello-from-the-hello-plugin "$HS/work"
check "hello smoke: 7 PASS, SUMMARY 7/0, rc 0, nothing left below /work" "$HS/out" eval \
  '(( hrc == 0 )) && [[ $(grep -c "^PASS " "$HS/out") == 7 && $(grep -c "^FAIL " "$HS/out") == 0 \
      && $(tail -1 "$HS/out") == "SUMMARY: 7 passed, 0 failed" && -z $(ls -A "$HS/work") ]] \
   && grep -qxF "PASS 7 unknown subcommand: rc 2, no output (the no-smoke convention) – rc=2" "$HS/out"'
TOUCH=uutils hsmoke hello-from-the-hello-plugin "$HS/work"
check "hello smoke 5: another touch error text (uutils-like), rc 1, no file -> PASS 5" "$HS/out" eval \
  '(( hrc == 0 )) && grep -qxF "PASS 5 /opt/hello read-only – rc=1" "$HS/out"'
TOUCH=ok hsmoke hello-from-the-hello-plugin "$HS/work"
check "hello smoke 5: touch succeeds and creates the file -> FAIL 5 (rc 0, created), rc 1" "$HS/out" eval \
  '(( hrc == 1 )) && grep -qF "FAIL 5 /opt/hello read-only – rc=0 (expected non-zero), $HS/opt/hello/x created (expected absent)" "$HS/out"'
rm -f -- "$HS/opt/hello/x"
TOUCH=rc1made hsmoke hello-from-the-hello-plugin "$HS/work"
check "hello smoke 5: touch exits 1 but the file exists -> FAIL 5" "$HS/out" eval \
  '(( hrc == 1 )) && grep -qF "FAIL 5 /opt/hello read-only – rc=1 (expected non-zero), $HS/opt/hello/x created (expected absent)" "$HS/out"'
rm -f -- "$HS/opt/hello/x"
hsmoke wrong-greeting "$HS/work"
check "hello smoke: a wrong greeting -> FAIL 1 naming both outputs, SUMMARY 6/1, rc 1" "$HS/out" eval \
  '(( hrc == 1 )) && grep -qF "FAIL 1 hello greets (@path, @env) – rc=0 (expected 0), output '"'"'wrong-greeting'"'"'" "$HS/out" \
   && [[ $(tail -1 "$HS/out") == "SUMMARY: 6 passed, 1 failed" && -z $(ls -A "$HS/work") ]]'
hsmoke hello-from-the-hello-plugin "$HS/work" extra
check "hello smoke: an argument -> rc 2 with a message, no result lines" "$HS/out" eval \
  '(( hrc == 2 )) && grep -qxF "smoke: no arguments expected, got: extra" "$HS/out" && ! grep -q "^PASS\|^SUMMARY" "$HS/out"'
# an existing hello-smoke folder of yours is neither used nor removed (G5 triage :10)
mkdir -p "$HS/work/hello-smoke"; echo mine >"$HS/work/hello-smoke/keep"
hsmoke hello-from-the-hello-plugin "$HS/work"
check "hello smoke: an existing /work/hello-smoke is untouched (own mktemp folder, removed again)" "$HS/out" eval \
  '(( hrc == 0 )) && [[ $(cat "$HS/work/hello-smoke/keep") == mine && $(ls -A "$HS/work") == hello-smoke ]] && grep -qF "PASS 6 writes below $HS/work/hello-smoke." "$HS/out"'
rm -rf -- "$HS/work/hello-smoke"
mkdir -p "$HS/ro"; chmod 555 "$HS/ro"
hsmoke hello-from-the-hello-plugin "$HS/ro"
check "hello smoke: /work not writable -> rc 2 with a message" "$HS/out" eval \
  '(( hrc == 2 )) && grep -qxF "smoke: $HS/ro is not writable" "$HS/out"'
chmod 755 "$HS/ro"

# ---- 1b. @writes validation (parse_plugin -> writes_path_ok; plugins_snapshot for /opt/<plugin>)
wtest() { T; parse_plugin "$TMP/w.plugin" w && echo "OK ${P_WRITES[*]}."; }
mkplugin w '# @writes: /usr/share/foo /etc/foo.conf' '# @writes: /var/lib/foo /opt/vendor-x'
run "$TMP/w-ok" wtest
check "writes: valid paths accepted (two lines)" "$TMP/w-ok" eval \
  "[[ \$rc == 0 ]] && has '$TMP/w-ok' 'OK /usr/share/foo /etc/foo.conf /var/lib/foo /opt/vendor-x.'"
i=0
L64=$(printf 'a%.0s' {1..64}) L65=$(printf 'a%.0s' {1..65})
# the shape rule (exactly one entry directly in /etc, /usr/share, /var/lib, /opt) and the NEVER list
for w in /etc/passwd /etc/ld.so.preload /etc/claude-box/team/x /etc/claude-code /home/box/.bashrc /root/x \
         /usr/local/bin/x /etc/sudoers.d/x /etc/apt/sources.list.d/x /opt /proc/x \
         / /etc /usr /usr/local /home relative /a/../b /a/./b /a/.. /a//b /a/ '/a b' '/a/$x' '/a/*' \
         /etc/a/b /usr/share/a/b /var/lib/a/b /opt/a/b /usr/lib/x /var/x /usr/x /srv/x /etc/.x /etc/-x /etc/. /etc/.. \
         /etc/ /usr/share /var/lib "/etc/$L65" \
         /etc/ld.so.conf /etc/ld.so.conf.d /etc/ld.so.cache /etc/ssl /etc/ca-certificates /etc/alternatives /etc/xdg \
         /etc/ssh /etc/python3 /etc/python3.11 /usr/share/git-core /usr/share/ca-certificates /var/lib/dpkg /var/lib/apt \
         /etc/profile.d /etc/gitconfig /etc/environment /etc/security /etc/pam.d /etc/sudoers /etc/shadow /etc/group \
         /etc/pip.conf /etc/pip /etc/uv /etc/npmrc /etc/gitattributes /etc/environment.d /etc/ld.so.preload \
         /etc/ld.so.nohwcap /etc/ld.so.foo /etc/netrc /etc/netrc.d /etc/zshenv /etc/zsh /etc/curlrc /etc/wgetrc \
         /etc/perl /usr/share/perl /usr/share/perl5 /etc/gnutls /etc/krb5.conf /etc/inputrc; do
  i=$((i + 1))
  mkplugin w "# @writes: $w"
  run "$TMP/w-bad$i" wtest
  check "writes: '$w' rejected" "$TMP/w-bad$i" eval "[[ \$rc != 0 ]] && grep -qE '@writes|single spaces|@key' '$TMP/w-bad$i'"
done
mkplugin w "# @writes: /etc/$L64"
run "$TMP/w-64" wtest
check "writes: a 64-character name accepted" "$TMP/w-64" eval "[[ \$rc == 0 ]]"
# every WRITES_NEVER entry (and below it) is refused by writes_path_ok itself (second layer)
neverall() { T; local nv bad=0; for nv in "${WRITES_NEVER[@]}"; do
  if writes_path_ok "$nv" || writes_path_ok "$nv/x"; then echo "ACCEPTED $nv"; bad=1; fi; done
  for nv in /bin /sbin /usr/bin /usr/sbin /lib /lib32 /lib64 /libx32 /usr/lib /usr/lib32 /usr/lib64 /usr/libx32 \
            /usr/libexec /usr/local /usr/share/git-core /usr/share/ca-certificates /etc/ld.so.conf /etc/ld.so.conf.d \
            /etc/ld.so.cache /etc/ssl /etc/ca-certificates /etc/alternatives /etc/xdg /etc/ssh /var/lib/dpkg /var/lib/apt \
            /etc/pip.conf /etc/pip /etc/uv /etc/npmrc /etc/gitattributes /etc/environment.d /etc/ld.so.preload /etc/profile.d; do
    [[ " ${WRITES_NEVER[*]} " == *" $nv "* ]] || { echo "NOT IN LIST $nv"; bad=1; }; done
  [[ " ${WRITES_NEVER[*]} " != *" /opt "* ]] || { echo "/opt still in list"; bad=1; }
  return $bad; }
run "$TMP/w-never" neverall
check "writes: every NEVER entry refused; the review's entries are all in the list" "$TMP/w-never" eval "[[ \$rc == 0 ]]"
# /opt/<x> may not be the folder of a plugin on the same line
snapw() {
  T; root_policy() { return 0; }
  CONF=$TMP/confw PROJECT_PLUGINS=$TMP/confw/project-plugins PLUGIN_DIR=$TMP/confw/plugins
  mkdir -p "$PLUGIN_DIR" "$TMP/snapwd$1"; cp "$HERE/../plugins/hello.plugin" "$PLUGIN_DIR/"
  { echo '#!/bin/bash'; echo '# @name: vend'; echo '# @version: 1'; echo "# @writes: /opt/$2"; echo '# ---- body ----'; } >"$PLUGIN_DIR/vend.plugin"
  printf 'p1: vend hello\n' >"$PROJECT_PLUGINS"
  plugins_snapshot "$TMP/snapwd$1"; echo "SNAP OK"
}
run "$TMP/snapw1" snapw 1 hello
check "writes: /opt/<plugin on the line> rejected" "$TMP/snapw1" eval "[[ \$rc != 0 ]] && has '$TMP/snapw1' 'the folder of plugin'"
run "$TMP/snapw2" snapw 2 vendor-sdk
check "writes: /opt/<other name> accepted" "$TMP/snapw2" eval "[[ \$rc == 0 ]] && has '$TMP/snapw2' 'SNAP OK'"

# ---- 2. the three rendered plugin Containerfiles
mkplugin two '# @env: TWO_X=1' '# @path: /opt/two/bin' '# @git-safe: /opt/two/repo/*'
render() {
  T; load hello "$HERE/../plugins/hello.plugin"; load two "$TMP/two.plugin"
  mkdir -p "$TMP/r"
  render_plugin_containerfiles "$TMP/Containerfile.base" "$TMP/r" SYSREF BODREF hello two
}
run "$TMP/render" render
SYS=$TMP/r/Containerfile.sys BOD=$TMP/r/Containerfile.bodies FIN=$TMP/r/Containerfile.final
check "cf: renders three files" "$TMP/render" eval "[[ \$rc == 0 && -s '$SYS' && -s '$BOD' && -s '$FIN' ]]"
# sys: the base up to the anchor + apt, nothing of the bodies
check "cf sys: starts like the base, ends before the Claude install" "$SYS" eval \
  "[[ \$(head -1 '$SYS') == 'ARG DEBIAN_REF' ]] && ! grep -q '^# Install Claude Code\\.' '$SYS' && ! grep -q 'ARG CLAUDE_VERSION' '$SYS'"
check "cf sys: has hello's apt line (jq), only one apt layer" "$SYS" eval \
  "grep -qE '^RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends jq && ' '$SYS' \
   && [[ \$(grep -c 'DEBIAN_FRONTEND=noninteractive' '$SYS') == 1 ]]"
check "cf sys: nothing of the bodies" "$SYS" eval "! grep -qE 'COPY plugins/|/\\.plugin|/opt/' '$SYS'"
# bodies: FROM sys + COPY/RUN per plugin, in line order, nothing else
check "cf bodies: FROM the sys image" "$BOD" eval "[[ \$(head -1 '$BOD') == 'FROM SYSREF' ]]"
check "cf bodies: only FROM, COPY, RUN and comments" "$BOD" eval "! grep -vE '^(FROM |COPY |RUN |#)' '$BOD'"
check "cf bodies: COPY + build RUN for hello, then two" "$BOD" eval \
  "[[ \$(grep -E '^(COPY|RUN) ' '$BOD' | sed 's/ .*//' | tr '\\n' ' ') == 'COPY RUN COPY RUN ' ]] \
   && (( \$(line '$BOD' 'COPY plugins/hello.plugin /opt/hello/.plugin') < \$(line '$BOD' 'COPY plugins/two.plugin /opt/two/.plugin') ))"
check "cf bodies: build run by absolute paths, cleans /tmp and /var/tmp incl. dotfiles" "$BOD" has "$BOD" \
  'RUN /bin/mkdir -p /tmp/h && HOME=/tmp/h /bin/bash /opt/hello/.plugin build && /usr/bin/find /tmp /var/tmp -mindepth 1 -delete && /bin/chmod -R a-w /opt/hello'
# final: FROM bodies + the base from the anchor; plugin ENV/PATH last
RM='RUN /bin/rm -rf /etc/claude-code'
COPYMS='COPY managed-settings.json /etc/claude-code/managed-settings.json'
MKD='RUN /bin/mkdir -p /etc/claude-code/.claude/agents /etc/claude-code/managed-settings.d /etc/claude-box/team'
USR='RUN groupadd -g 1000 box && useradd -m -u 1000 -g 1000 box'
GITL="RUN /usr/bin/git config --system --add safe.directory '/opt/two/repo/*' && true"
check "cf final: FROM the bodies image, anchor once" "$FIN" eval \
  "[[ \$(head -1 '$FIN') == 'FROM BODREF' && \$(grep -c '^# Install Claude Code\\. ' '$FIN') == 1 \
     && \$(grep -c '^# Fixed rules that settings in the home cannot weaken' '$FIN') == 1 ]]"
check "cf final: nothing of sys or bodies" "$FIN" eval "! grep -qE 'COPY plugins/|apt-get|groupadd' '$FIN'"
l_env1=$(grep -nE '^ENV (HELLO_GREETING|TWO_X|PATH)=' "$FIN" | head -1 | cut -d: -f1)
check "cf final: no RUN after the first plugin ENV line" "$FIN" eval \
  "[[ -n '$l_env1' ]] && ! tail -n +$l_env1 '$FIN' | grep -q '^RUN'"
check "cf final: plugin ENV lines are the last lines (PATH last)" "$FIN" eval \
  "[[ \$(tail -3 '$FIN') == \$(printf '%s\\n' 'ENV HELLO_GREETING=hello-from-the-hello-plugin' 'ENV TWO_X=1' 'ENV PATH=\$PATH:/opt/hello/bin:/opt/two/bin') ]]"
check "cf final (U2): the plugins' @path is APPENDED to the system PATH, line order kept" "$FIN" eval \
  "[[ \$(grep -c '^ENV PATH=' '$FIN') == 1 ]] && grep -qxF 'ENV PATH=\$PATH:/opt/hello/bin:/opt/two/bin' '$FIN'"

check "cf final: no ENV line between the Claude install and the plugin ENV lines but the base's" "$FIN" eval \
  "[[ \$(grep -c '^ENV ' '$FIN') == 4 ]]"
check "cf final: safe.directory by /usr/bin/git, before the rm and before USER box" "$FIN" eval \
  "l=\$(line '$FIN' \"\$GITL\"); [[ -n \$l ]] && (( l < \$(line '$FIN' '$RM') && l < \$(line '$FIN' 'USER box') ))"
l_rm=$(line "$FIN" "$RM") l_copy=$(line "$FIN" "$COPYMS") l_mkd=$(line "$FIN" "$MKD")
check "cf final: rm -rf /etc/claude-code exactly once" "$FIN" eval "[[ \$(grep -cxF -- '$RM' '$FIN') == 1 ]]"
check "cf final: rm directly before the managed-settings COPY, mkdir after it" "$FIN" eval \
  "[[ -n '$l_rm' && -n '$l_copy' && -n '$l_mkd' ]] && (( l_rm + 1 == l_copy && l_copy < l_mkd ))"
check "cf final: nothing writes /etc/claude-code before the rm" "$FIN" eval \
  "[[ -n '$l_rm' ]] && ! head -n $((l_rm - 1)) '$FIN' | grep -v '^#' | grep -q /etc/claude-code"
check "cf final: chmod and mkdir by absolute path" "$FIN" eval \
  "has '$FIN' '/bin/chmod 644 /etc/claude-code/CLAUDE.md' && ! grep -qE '(^RUN|&&) (chmod|mkdir) ' '$FIN'"
check "cf final: CMD by absolute path" "$FIN" eval "has '$FIN' 'CMD [\"/usr/local/bin/claude\"]' && ! has '$FIN' 'CMD [\"claude\"]'"
check "cf final: pins label at the end of the base part" "$FIN" eval "grep -q '^LABEL claude-box.pins=' '$FIN'"
check "cf final (BO-7 item 2): the base-inputs label (ARG BASE_INPUTS) is in the final image, after the pins label, not in sys" "$FIN" eval \
  "l1=\$(lineof '$FIN' 'LABEL claude-box.pins='); l2=\$(line '$FIN' 'ARG BASE_INPUTS'); l3=\$(line '$FIN' 'LABEL claude-box.base-inputs=\"\${BASE_INPUTS}\"'); \
   [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l2 && l2 + 1 == l3 )) && ! grep -qF 'BASE_INPUTS' '$SYS' \
   && (( \$(line '$TMP/Containerfile.base' 'ARG BASE_INPUTS') > \$(grep -n '^RUN ' '$TMP/Containerfile.base' | tail -1 | cut -d: -f1) ))"
check "cf (base): box created with UID and GID 1000" "$TMP/Containerfile.base" eval \
  "[[ \$(grep -cxF -- '$USR' '$TMP/Containerfile.base') == 1 ]] && ! grep -qE '^RUN useradd -m -u 1000 box\$' '$TMP/Containerfile.base'"
check "cf (base): rm before the COPY there too" "$TMP/Containerfile.base" eval \
  "(( \$(line '$TMP/Containerfile.base' '$RM') + 1 == \$(line '$TMP/Containerfile.base' '$COPYMS') ))"
check "cf (base): sys + final (minus FROM and plugin lines) give back the base" - eval \
  "cat '$TMP/Containerfile.base' >'$TMP/b1'; { grep -v -e 'apt-get install -y --no-install-recommends jq' -e '^# plugin hello: @apt' '$SYS'; \
   tail -n +2 '$FIN' | grep -v -e '^# plugin safe.directory entries' -e '^# plugin runtime settings' -e '^ENV HELLO_GREETING' -e '^ENV TWO_X' -e '^ENV PATH=\$PATH:/opt' | grep -vxF -- \"\$GITL\"; } >'$TMP/b2'; cmp -s '$TMP/b1' '$TMP/b2'"
# no plugin -> no runtime block
render0() { T; mkdir -p "$TMP/r0"; render_plugin_containerfiles "$TMP/Containerfile.base" "$TMP/r0" S B; }
run "$TMP/render0" render0
check "cf: without plugins, final ends with the base's last line" "$TMP/r0/Containerfile.final" eval \
  "[[ \$rc == 0 && \$(tail -1 '$TMP/r0/Containerfile.final') == \$(tail -1 '$TMP/Containerfile.base') ]]"

# ---- 2b. input hash
hashes() {
  T; mkdir -p "$TMP/h/plugins"; echo a >"$TMP/h/Containerfile.sys"; echo b >"$TMP/h/plugins/x.plugin"
  echo "H1=$(plugin_input_hash "$TMP/h" pins)"
  echo "H2=$(plugin_input_hash "$TMP/h" pins)"
  echo "H3=$(plugin_input_hash "$TMP/h" pins2)"
  echo c >"$TMP/h/plugins/x.plugin"; echo "H4=$(plugin_input_hash "$TMP/h" pins)"
  plugin_input_hash "$TMP/nonexistent" pins && echo "NOFAIL" || echo "MISSINGFAILS"
}
run "$TMP/hash" hashes
v() { sed -n "s/^$1=//p" "$TMP/hash"; }
check "hash: 16 hex, stable" "$TMP/hash" eval "[[ \$(v H1) =~ ^[0-9a-f]{16}\$ && \$(v H1) == \$(v H2) ]]"
check "hash: pins and file content change it" "$TMP/hash" eval "[[ \$(v H1) != \$(v H3) && \$(v H1) != \$(v H4) ]]"
check "hash: a missing folder fails" "$TMP/hash" has "$TMP/hash" MISSINGFAILS
# BO-7 item 2: base_inputs_hash over the base build context (Containerfile, managed-settings.json, box-entry)
bihashes() {
  T; mkdir -p "$TMP/bi"; cp -- "$TMP/Containerfile.base" "$TMP/bi/Containerfile"; echo '{}' >"$TMP/bi/managed-settings.json"
  echo 'exec "$@"' >"$TMP/bi/box-entry"
  echo "B1=$(base_inputs_hash "$TMP/bi")"; echo "B2=$(base_inputs_hash "$TMP/bi")"
  for f in Containerfile managed-settings.json box-entry; do
    cp -- "$TMP/bi/$f" "$TMP/bi.$f"; echo '# changed' >>"$TMP/bi/$f"; echo "C_$f=$(base_inputs_hash "$TMP/bi")"; mv -f -- "$TMP/bi.$f" "$TMP/bi/$f"
  done
  echo "B3=$(base_inputs_hash "$TMP/bi")"
  base_inputs_hash "$TMP/nonexistent" && echo "NOFAIL" || echo "MISSINGFAILS"
  mkdir -p "$TMP/bi-empty"; base_inputs_hash "$TMP/bi-empty" && echo "NOFAIL-EMPTY" || echo "EMPTYFAILS"
}
run "$TMP/bihash" bihashes
bv() { sed -n "s/^$1=//p" "$TMP/bihash"; }
check "BO-7 item 2: base_inputs_hash – 64 hex, stable, same again after the files are restored" "$TMP/bihash" eval \
  "[[ \$(bv B1) =~ ^[0-9a-f]{64}\$ && \$(bv B1) == \$(bv B2) && \$(bv B1) == \$(bv B3) ]]"
check "BO-7 item 2: base_inputs_hash – a change of the Containerfile, managed-settings.json or box-entry changes it" "$TMP/bihash" eval \
  "b=\$(bv B1); c1=\$(bv C_Containerfile) c2=\$(bv C_managed-settings.json) c3=\$(bv C_box-entry); \
   [[ \$c1 =~ ^[0-9a-f]{64}\$ && \$c2 =~ ^[0-9a-f]{64}\$ && \$c3 =~ ^[0-9a-f]{64}\$ && \$c1 != \$b && \$c2 != \$b && \$c3 != \$b && \$c1 != \$c2 && \$c2 != \$c3 ]]"
check "BO-7 item 2: base_inputs_hash – a missing or empty folder fails" "$TMP/bihash" eval \
  "has '$TMP/bihash' MISSINGFAILS && has '$TMP/bihash' EMPTYFAILS"

# ---- 3. image names: per project
names() {
  T
  echo "A=$(plugin_image_ref 0123456789abcdef proj-a)"
  echo "B=$(plugin_image_ref 0123456789abcdef proj-b)"
  echo "NA=$(plugin_build_ref 0123456789abcdef proj-a)"
  echo "SA=$(plugin_sys_ref 0123456789abcdef proj-a)"
  echo "BA=$(plugin_bod_ref 0123456789abcdef proj-a)"
}
run "$TMP/names" names
check "tag: includes the project" "$TMP/names" has "$TMP/names" 'A=localhost/claude-box-p-0123456789abcdef:proj-a'
check "tag: same plugins, two projects -> different names" "$TMP/names" eval \
  "[[ \$(sed -n 's/^A=//p' '$TMP/names') != \$(sed -n 's/^B=//p' '$TMP/names') ]]"
check "tag: build names are in their own repositories" "$TMP/names" eval \
  "has '$TMP/names' 'NA=localhost/claude-box-p-new-0123456789abcdef:proj-a' && has '$TMP/names' 'SA=localhost/claude-box-p-sys-0123456789abcdef:proj-a' \
   && has '$TMP/names' 'BA=localhost/claude-box-p-bod-0123456789abcdef:proj-a'"
# the longest project name setup accepts (64) stays within the 128-char tag limit (A6)
check "tag: project names are limited to 64 chars in setup" - grep -qF '${#BASH_REMATCH[1]} -le 64' "$SETUP"
check "tag: step 7 names the images by hash and project" - eval \
  "grep -qF 'ptag=\$(plugin_image_ref \"\$phash\" \"\$proj\") pnew=\$(plugin_build_ref \"\$phash\" \"\$proj\")' '$SETUP' \
   && grep -qF 'psys=\$(plugin_sys_ref \"\$phash\" \"\$proj\") pbod=\$(plugin_bod_ref \"\$phash\" \"\$proj\")' '$SETUP'"
check "tag: no fixed ':new' tag on the plugin name any more" - eval "! grep -qF 'ptag:new' '$SETUP'"
check "tag: hash comment no longer claims 'everything the image is built from'" - \
  eval "! grep -qF 'everything the image is built from' '$SETUP'"

# ---- 4. the bodies allowlist (bodies_diff_ok on 'podman diff BODIES SYS' lines)
mkplugin wr '# @writes: /etc/wr.conf /usr/share/wr'
bdiff() {  # bdiff LINE... - runs bodies_diff_ok hello wr on these lines
  T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"
  bodies_diff_ok hello wr < <(printf '%s\n' "$@") && echo "ALLOWED ${BODIES_WRITES_USED[*]}. C=${BODIES_C_PATHS[*]}."
}
run "$TMP/bd-ok" bdiff 'C /opt' 'A /opt/hello' 'C /opt/wr' 'A /opt/wr/bin/x' 'D /opt/hello/old' 'C /tmp' 'C /var/tmp' 'C /var' \
  'C /etc' 'A /etc/wr.conf' 'C /usr' 'C /usr/share' 'A /usr/share/wr' 'C /'
check "diff: /opt/<n>, C ancestors with an allowed child, C /tmp /var/tmp, new @writes -> allowed" "$TMP/bd-ok" eval \
  "[[ \$rc == 0 ]] && has '$TMP/bd-ok' 'ALLOWED wr /etc/wr.conf wr /usr/share/wr. C=/tmp /var/tmp /opt /var /etc /usr /usr/share /.'"
run "$TMP/bd-ok2" bdiff 'A /usr/share/wr/sub/x' 'C /usr/share' 'C /usr'
check "diff: A below a declared path + its ancestors -> allowed" "$TMP/bd-ok2" eval "[[ \$rc == 0 ]] && has '$TMP/bd-ok2' 'ALLOWED wr /usr/share/wr.'"
# printf without a trailing newline: the last line counts
nonl() { T; load hello "$HERE/../plugins/hello.plugin"; printf 'A /opt/hello\nA /etc/ld.so.preload' | bodies_diff_ok hello; }
run "$TMP/bd-nonl" nonl
check "diff: a last line without newline is checked too" "$TMP/bd-nonl" eval "[[ \$rc != 0 ]] && has '$TMP/bd-nonl' 'A /etc/ld.so.preload'"
i=0
for l in 'A /etc/ld.so.preload' 'C /etc/gitconfig' 'A /home/box/.bashrc' 'D /usr/bin/find' 'A /opt/other/x' \
         'A /etc/claude-box/team/x' 'A /etc/claude-code/managed-mcp.json' 'C /usr/local/bin' 'A /tmp/x' 'A /tmp/.hidden' \
         'A /etc' 'A /opt' 'D /opt' 'A /etc/ld.so.conf.d' 'A /usr/share/wrong' 'C /usr/share/wr2' \
         'C /etc' 'C /usr/share' 'C /var' 'C /etc/passwd' 'C /etc/wr.conf' 'D /etc/wr.conf' 'C /usr/share/wr' \
         'D /usr/share/wr' 'C /usr/share/wr/x' 'D /usr/share/wr/x' 'A /tmp' 'D /tmp' 'D /var/tmp' \
         'X /opt/hello' 'A opt/hello' 'A ' 'A' '' 'A /opt/hello/../../etc/passwd' 'A /opt//hello' 'A /opt/hello/' 'C  /opt' \
         $'A /etc/x\e[31m'; do
  i=$((i + 1))
  run "$TMP/bd-bad$i" bdiff 'A /opt/hello' "$l"
  check "diff: ${l@Q} rejected and listed" "$TMP/bd-bad$i" eval \
    "[[ \$rc != 0 ]] && ! has '$TMP/bd-bad$i' ALLOWED && [[ \$(wc -l < '$TMP/bd-bad$i') == 1 ]] && ! grep -q \$'\\e' '$TMP/bd-bad$i'"
done
# "C" on an ancestor needs an ALLOWED line below it: a rejected child does not count
run "$TMP/bd-anc" bdiff 'C /etc' 'C /etc/wr.conf'
check "diff: C /etc whose only child is rejected -> both rejected" "$TMP/bd-anc" eval \
  "[[ \$rc != 0 && \$(cat '$TMP/bd-anc') == \$(printf '%s\n' 'C /etc/wr.conf' 'C /etc') ]]"
many() { T; load hello "$HERE/../plugins/hello.plugin"; for i in $(seq 1 45); do echo "A /etc/x$i"; done | bodies_diff_ok hello; }
run "$TMP/bd-many" many
check "diff: offenders capped at 40 lines + '... 5 more'" "$TMP/bd-many" eval \
  "[[ \$rc != 0 && \$(wc -l < '$TMP/bd-many') == 41 ]] && has '$TMP/bd-many' '... 5 more'"

# ---- 5. checks on the mounted image: image_facts_sh on a mock tree, image_facts_ok
# The only test rewrite: the script's PATH line gets the stub folder in front (podman image mount)
mkdir -p "$TMP/stub"
cat >"$TMP/stub/podman" <<'EOF'
#!/bin/sh
case "$1 $2" in "image mount") echo "$MOCK_M" ;; "image unmount") exit 0 ;; *) exit 9 ;; esac
EOF
# stat: inside 'podman unshare' the image's files are owned by 0:0; the mock tree is the test user's,
# so for the owner check ('%a %u %g') the test user's IDs read as 0 – everything else is the real stat
cat >"$TMP/stub/stat" <<'EOF'
#!/bin/sh
if [ "$#" = 3 ] && [ "$1" = -c ] && [ "$2" = '%a %u %g' ]; then
  out=$("$MOCK_STAT" -c '%a %u %g' "$3") || exit 1
  set -- $out
  u=$2 g=$3
  if [ "$u" = "$MOCK_UID" ]; then u=0; fi
  if [ "$g" = "$MOCK_GID" ]; then g=0; fi
  echo "$1 $u $g"
else
  exec "$MOCK_STAT" "$@"
fi
EOF
chmod 755 "$TMP/stub/podman" "$TMP/stub/stat"
export MOCK_STAT MOCK_UID MOCK_GID
MOCK_STAT=$(command -v stat) MOCK_UID=$(id -u) MOCK_GID=$(id -g)
( T; image_facts_sh ) | sed "s|^PATH=/usr/sbin:/usr/bin:/sbin:/bin\$|PATH=$TMP/stub:/usr/sbin:/usr/bin:/sbin:/bin|" >"$TMP/facts.sh"
grep -qxF "PATH=$TMP/stub:/usr/sbin:/usr/bin:/sbin:/bin" "$TMP/facts.sh" || { echo "FAIL extract: image_facts_sh PATH rewrite did not apply"; exit 1; }
# the mock final image (plugins hello and wr; wr adds /usr/share/wr)
G=$TMP/img-good
mkdir -p "$G"/usr/bin "$G"/usr/sbin "$G"/usr/local/bin "$G"/etc/claude-code/.claude/agents "$G"/etc/claude-code/managed-settings.d \
         "$G"/etc/claude-box/team "$G"/opt/hello/bin "$G"/opt/wr "$G"/var/lib/dpkg "$G"/var/tmp "$G"/usr/share/wr/doc
ln -s usr/bin "$G/bin"; ln -s usr/sbin "$G/sbin"
for p in git ls python3 sh; do echo x >"$G/usr/bin/$p"; done
echo bin >"$G/usr/local/bin/claude"; echo entry >"$G/usr/local/bin/box-entry"
echo '{}' >"$G/etc/claude-code/managed-settings.json"; : >"$G/etc/claude-code/CLAUDE.md"
printf 'root:x:0:0:root:/root:/bin/bash\nbox:x:1000:1000::/home/box:/bin/sh\n' >"$G/etc/passwd"
printf 'root:x:0:\nbox:x:1000:\n' >"$G/etc/group"
echo hi >"$G/opt/hello/bin/hello"; echo plugin >"$G/opt/hello/.plugin"; echo plugin >"$G/opt/wr/.plugin"
echo doc >"$G/usr/share/wr/doc/x"
# the accepted C folders as in a real image: root's (the stat stub), 755 – /var/tmp 1777
chmod 755 "$G" "$G/opt" "$G/usr" "$G/usr/share"; chmod 1777 "$G/var/tmp"
# legitimate links: relative within /opt, absolute into /usr/bin, through the /bin -> usr/bin link
ln -s bin/hello "$G/opt/hello/hello-link"; ln -s /usr/bin/git "$G/opt/hello/git-abs"; ln -s /bin/sh "$G/opt/hello/sh-via-bin"
ln -s ../../usr/bin/ls "$G/opt/hello/ls-rel"
PSHA=$(printf 'plugin\n' | sha256sum | cut -d' ' -f1)
printf '%s  https://example.com/a.tgz\n' "$(printf 'a%.0s' {1..64})" >"$G/opt/hello/.downloads"
printf 'Package: jq\nStatus: install ok installed\nVersion: 1.7.1-3\n\nPackage: gone\nStatus: deinstall ok config-files\nVersion: 1\n' >"$G/var/lib/dpkg/status"
BBIN=$(sha256sum <"$G/usr/local/bin/claude" | cut -d' ' -f1) MS=$(sha256sum <"$G/etc/claude-code/managed-settings.json" | cut -d' ' -f1)
# the script runs under every POSIX shell available here (setup runs it with the host's /bin/sh)
FSHELLS=()
for sh in dash bash; do if command -v "$sh" >/dev/null; then FSHELLS+=("$(command -v "$sh")"); fi; done
echo "facts script shells: ${FSHELLS[*]}"
FSH=${FSHELLS[0]}
# facts DIR - run the script on the mock image DIR (with $FSH), then image_facts_ok on its output
# (plugins hello wr, plus those in $FEXTRA: "name=pluginfile …")
mkplugin wp '# @path: /opt/wp/bin'
FEXTRA=""
facts() {
  local -a pl=(hello wr); local x
  T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"
  for x in $FEXTRA; do load "${x%%=*}" "${x#*=}"; pl+=("${x%%=*}"); done
  for x in "${pl[@]}"; do PL_SHA[$x]=$PSHA; done
  FACT_CPATHS=(/opt /usr /usr/share /var/tmp)
  mapfile -t fa < <(image_facts_args "$(printf 'f%.0s' {1..64})" "${pl[@]}")
  local src=0; MOCK_M=$1 "$FSH" "$TMP/facts.sh" "${fa[@]}" >"$TMP/facts.out" || src=$?; echo "script rc $src"
  FACT_BBIN=$BBIN FACT_MS=$MS
  image_facts_ok "${pl[@]}" <"$TMP/facts.out" && echo "IMAGE OK size=${FACT_SIZE[hello]} apt=${FACT_APT[*]} dl=${FACT_DL[hello]}"
}
# variant NAME CMD MSG - a copy of the good image changed by CMD (run in the copy), expected to fail
# with MSG in the output; okvariant NAME CMD CHECK - expected to pass, and CHECK (on facts.out) holds
variant() {
  local n=$1-${FSH##*/} cmd=$2 msg=$3
  rm -rf "$TMP/img-$n"; cp -a "$G" "$TMP/img-$n"
  ( cd "$TMP/img-$n" && eval "$cmd" )
  run "$TMP/f-$n" facts "$TMP/img-$n"
  check "facts ($FSH): $1 -> rejected" "$TMP/f-$n" eval "[[ \$rc != 0 ]] && ! has '$TMP/f-$n' 'IMAGE OK' && has '$TMP/f-$n' \"\$msg\""
  chmod -R u+rwX "$TMP/img-$n" 2>/dev/null || true
}
okvariant() {
  local n=$1-${FSH##*/} cmd=$2 chk=$3
  rm -rf "$TMP/img-$n"; cp -a "$G" "$TMP/img-$n"
  ( cd "$TMP/img-$n" && eval "$cmd" )
  run "$TMP/f-$n" facts "$TMP/img-$n"; cp "$TMP/facts.out" "$TMP/f-$n.out"
  check "facts ($FSH): $1 -> passes" "$TMP/f-$n" eval "[[ \$rc == 0 ]] && has '$TMP/f-$n' 'IMAGE OK' && $chk"
}
for FSH in "${FSHELLS[@]}"; do
run "$TMP/f-good" facts "$G"
check "facts ($FSH): the good mock image passes, size/apt/downloads read" "$TMP/f-good" eval \
  "[[ \$rc == 0 ]] && grep -qE '^IMAGE OK size=[0-9.,]+[KMGTP]? apt=jq 1.7.1-3 dl=a{64} https://example.com/a.tgz' '$TMP/f-good'"
variant shadow-git      'echo x > opt/hello/bin/git'                         "shadow: hello: 'git'"
variant shadow-claude   'echo x > opt/hello/bin/claude'                      "shadow: hello: 'claude'"
variant path-symlink    'rm -r opt/hello/bin && ln -s /usr/bin opt/hello/bin' '@path /opt/hello/bin of hello is a link'
variant suid            'echo x > opt/hello/bin/su2 && chmod 4755 opt/hello/bin/su2' 'setuid/setgid file: /opt/hello/bin/su2'
variant sgid            'echo x > opt/hello/s && chmod 2755 opt/hello/s'     'setuid/setgid file: /opt/hello/s'
variant suid-writes     'echo x > usr/share/wr/doc/s && chmod 4755 usr/share/wr/doc/s' 'setuid/setgid file: /usr/share/wr/doc/s'
variant writes-link     'rm -r usr/share/wr && ln -s /etc usr/share/wr'      '@writes /usr/share/wr of wr has a symlink'
variant cpath-link      'mv usr/share usr/share2 && ln -s share2 usr/share'  'changed path /usr/share is not a real folder'
variant cpath-file      'rm -r var/tmp && echo x > var/tmp'                  'changed path /var/tmp is not a real folder'
variant scan-fails      'chmod 000 usr/sbin'                                 'a scan failed on the mounted image: sys'
variant claude-bytes    'echo other > usr/local/bin/claude'                  "is not the base build's"
variant claude-link     'rm usr/local/bin/claude && ln -s /bin/true usr/local/bin/claude' 'missing or not a real folder/file: /usr/local/bin/claude'
variant ms-link         'rm etc/claude-code/managed-settings.json && ln -s /etc/hostname etc/claude-code/managed-settings.json' '/etc/claude-code is not exactly'
variant ms-content      'echo "{\"x\":1}" > etc/claude-code/managed-settings.json' 'managed-settings.json differs'
variant cc-extra        'echo x > etc/claude-code/.claude/agents/evil.md'    '/etc/claude-code is not exactly'
variant cc-mcp          'echo x > etc/claude-code/managed-mcp.json'          '/etc/claude-code is not exactly'
variant claude-md       'echo x > etc/claude-code/CLAUDE.md'                 'CLAUDE.md is not empty'
variant team-file       'echo x > etc/claude-box/team/a'                     '/etc/claude-box is not just'
variant etc-link        'mv etc etc2 && ln -s etc2 etc'                      'missing or not a real folder/file: /etc/claude-code'
variant passwd-uid      'sed -i "s/^box:x:1000:1000/box:x:1001:1000/" etc/passwd' "/etc/passwd: the box line"
variant passwd-twice    'echo "box:x:1000:1000::/:/bin/sh" >> etc/passwd'    "/etc/passwd: the box line"
variant group-gid       'sed -i "s/^box:x:1000/box:x:1002/" etc/group'       "/etc/group: the box line"
variant dl-bad          'echo "nohash http://x" >> opt/hello/.downloads'     "not '<sha256>  <url>'"
variant dl-link         'rm opt/hello/.downloads && ln -s /etc/hostname opt/hello/.downloads' '.downloads is link'
variant apt-missing     'printf "Package: jq\nStatus: deinstall ok config-files\nVersion: 1\n" > var/lib/dpkg/status' '@apt package jq of hello is not installed'
variant opt-link        'mv opt opt2 && ln -s opt2 opt'                       'missing or not a real folder/file: /opt'
# FB: symlinks below /opt, resolved inside the image
OUTMSG='resolves into /tmp, /var/tmp, /home, /root, /work, /run, /dev/shm, /proc or /sys'
variant link-tmp        'ln -s /tmp/h/.espressif/tools opt/hello/idf-tools'   "$OUTMSG: /opt/hello/idf-tools -> /tmp/h/.espressif/tools"
variant link-home       'ln -s /home/box/.local/bin/west opt/hello/bin/west-x' "$OUTMSG: /opt/hello/bin/west-x -> /home/box/.local/bin/west"
variant link-rel-home   'ln -s ../../../../../home/box opt/hello/up'          "$OUTMSG: /opt/hello/up -> ../../../../../home/box"
variant link-via-link   'ln -s /work opt/hello/w && ln -s w/x opt/hello/wx'   "$OUTMSG: /opt/hello/wx -> w/x"
variant link-dotdot     'ln -s /usr/../var/tmp/x opt/hello/vt'                "$OUTMSG: /opt/hello/vt -> /usr/../var/tmp/x"
variant link-dangling   'ln -s ../nothere opt/hello/bin/gone'                 'symlink dangles (its target is not in the image): /opt/hello/bin/gone -> ../nothere'
variant link-dangl-abs  'ln -s /usr/bin/nothere opt/hello/na'                 'dangles (its target is not in the image): /opt/hello/na -> /usr/bin/nothere'
variant link-notdir     'ln -s /usr/bin/git/x opt/hello/nd'                   'dangles (its target is not in the image): /opt/hello/nd -> /usr/bin/git/x'
variant link-loop       'ln -s l2 opt/hello/l1 && ln -s l1 opt/hello/l2'      'symlink takes more than 40 hops: /opt/hello/l1 -> l2'
variant link-host-only  'ln -s /etc/hostname opt/hello/hn'                    'dangles (its target is not in the image): /opt/hello/hn -> /etc/hostname'
variant link-nl-target  "ln -s \"\$(printf '/tmp/a\\nb')\" \"opt/hello/\$(printf 'n\\nl')\""  "$OUTMSG: /opt/hello/n?l -> /tmp/a?b"
# FG: each /opt/<name>/.plugin is the reviewed file
variant plugin-changed  'echo other > opt/wr/.plugin'                         '/opt/wr/.plugin is not the reviewed plugin file'
variant plugin-missing  'rm opt/hello/.plugin'                                '/opt/hello/.plugin is not the reviewed plugin file (sha256 none'
# FH: the accepted C folders keep owner and mode
variant cdir-mode       'chmod 777 usr'                                       "changed folder /usr has mode/owner/group '777 0 0', must be '755 0 0'"
variant cdir-sticky     'chmod 0755 var/tmp'                                  "changed folder /var/tmp has mode/owner/group '755 0 0', must be '1777 0 0'"
# U2: a name also in the system is a dead wrapper (the system's comes first)
variant shadow-dead     'echo x > opt/hello/bin/ls'                           "@path comes after the system PATH, so hello's 'ls' would never run"
# U1: two plugins expose the same name – also one the system does not have
FEXTRA="wp=$TMP/wp.plugin"
variant collision       'mkdir -p opt/wp/bin && echo plugin > opt/wp/.plugin && echo x > opt/hello/bin/cmake && echo x > opt/wp/bin/cmake' \
                        "name collision: 'cmake' is in the @path of both hello and wp"
okvariant no-collision  'mkdir -p opt/wp/bin && echo plugin > opt/wp/.plugin && echo x > opt/wp/bin/cmake' \
                        "grep -qxF 'pe wp cmake' \"\$TMP/f-no-collision-\${FSH##*/}.out\""
FEXTRA=""
okvariant links-ok      ':' \
  "grep -qxF 'psha hello $PSHA' \"\$TMP/f-links-ok-\${FSH##*/}.out\" && grep -qxF 'cdir /var/tmp dir 1777 0 0' \"\$TMP/f-links-ok-\${FSH##*/}.out\" \
   && grep -qxF 'cdir /usr dir 755 0 0' \"\$TMP/f-links-ok-\${FSH##*/}.out\" && ! grep -q '^lnk ' \"\$TMP/f-links-ok-\${FSH##*/}.out\""
okvariant link-odd-name "ln -s /usr/bin/git \"opt/hello/\$(printf 'a\\nb')\"" \
  "! grep -q '^lnk ' \"\$TMP/f-link-odd-name-\${FSH##*/}.out\""
# GF-2 item 2: run-time-only targets are fine, directly or after a hop; /run, /dev/shm stay forbidden
okvariant link-runtime  'for t in /dev/null /dev/zero /dev/full /dev/random /dev/urandom /dev/tty /dev/stdin /dev/stdout /dev/stderr /dev/fd/3 /proc/self/exe /proc/self/fd/1; do ln -s "$t" "opt/hello/rt-${t//\//_}"; done; ln -s rt-_dev_null opt/hello/hop-null' \
  "! grep -q '^lnk ' \"\$TMP/f-link-runtime-\${FSH##*/}.out\""
# GF-3 item 2: only the exact run-time strings; '.'/'..' or other /proc/self paths are resolved normally
variant link-pself-root 'ln -s /proc/self/root/tmp/h/x opt/hello/pr'          "$OUTMSG: /opt/hello/pr -> /proc/self/root/tmp/h/x"
variant link-pself-up   'ln -s /proc/self/../../tmp/h/x opt/hello/pu'         "$OUTMSG: /opt/hello/pu -> /proc/self/../../tmp/h/x"
variant link-pself-cwd  'ln -s /proc/self/cwd opt/hello/pc'                   "$OUTMSG: /opt/hello/pc -> /proc/self/cwd"
variant link-devfd-up   'ln -s /dev/fd/../../tmp/x opt/hello/fu'              'symlink dangles (its target is not in the image): /opt/hello/fu -> /dev/fd/../../tmp/x'
variant link-devfd-name 'ln -s /dev/fd/1x opt/hello/fx'                       'symlink dangles (its target is not in the image): /opt/hello/fx -> /dev/fd/1x'
variant link-pself-fdx  'ln -s /proc/self/fd/ opt/hello/pf'                   "$OUTMSG: /opt/hello/pf -> /proc/self/fd/"
variant link-devshm     'ln -s /dev/shm/x opt/hello/shm'                      "$OUTMSG: /opt/hello/shm -> /dev/shm/x"
variant link-run        'ln -s /run/user/1000/x opt/hello/run'                "$OUTMSG: /opt/hello/run -> /run/user/1000/x"
variant link-proc-other 'ln -s /proc/1/root opt/hello/p1'                     "$OUTMSG: /opt/hello/p1 -> /proc/1/root"
variant link-dev-other  'ln -s /dev/sda opt/hello/sda'                        'symlink dangles (its target is not in the image): /opt/hello/sda -> /dev/sda'
# GF-2 item 3: the same link scan below every @writes path
variant link-writes     'ln -s /home/box/a usr/share/wr/a'                    "$OUTMSG: /usr/share/wr/a -> /home/box/a"
variant link-writes-dgl 'ln -s nothere usr/share/wr/doc/b'                    'symlink dangles (its target is not in the image): /usr/share/wr/doc/b -> nothere'
# GF-2 item 4: a @path folder missing in the final image
variant path-missing    'rm -r opt/hello/bin'                                 '@path /opt/hello/bin of hello is missing in the final image'
# GF-2 item 5: text files naming the discarded build HOME, below /opt and @writes
variant home-text-opt   'printf "#!/bin/sh\nexec /tmp/h/.espressif/tools/x \"\$@\"\n" > opt/hello/bin/idf-x' \
                        'files name the discarded build HOME /tmp/h/'
variant home-text-wr    'echo "home = /tmp/h/.local/py" > usr/share/wr/doc/pyvenv.cfg' '  /usr/share/wr/doc/pyvenv.cfg'
okvariant home-binary   'printf "\000\001/tmp/h/x\000" > opt/hello/blob; echo "/tmp/hx and /tmp/h only" > opt/hello/note' \
  "! grep -q '^home ' \"\$TMP/f-home-binary-\${FSH##*/}.out\""

# names with a newline or ESC: one line each, sanitised; a forged "bin …" line cannot appear
okvariant odd-names "touch \"opt/hello/bin/\$(printf 'a\\nb')\" \"opt/hello/bin/\$(printf 'x\\033y')\" \"opt/hello/bin/\$(printf 'z\\nbin 0000')\"" \
  "grep -qxF 'pe hello a?b' \"\$TMP/f-odd-names-\${FSH##*/}.out\" && grep -qxF 'pe hello z?bin 0000' \"\$TMP/f-odd-names-\${FSH##*/}.out\" \
   && ! grep -q \$'\\e' \"\$TMP/f-odd-names-\${FSH##*/}.out\" && [[ \$(grep -c '^bin ' \"\$TMP/f-odd-names-\${FSH##*/}.out\") == 1 ]]"
done
FSH=${FSHELLS[0]}
# image_facts_ok alone: incomplete or unexpected output
fok() { T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"; FACT_CPATHS=(/opt /usr /usr/share /var/tmp); PL_SHA[hello]=$PSHA PL_SHA[wr]=$PSHA
        FACT_BBIN=$BBIN FACT_MS=$MS; printf '%s\n' "$@" | image_facts_ok hello wr; }
run "$TMP/f-good-again" facts "$G"; cp "$TMP/facts.out" "$TMP/facts.good"
mapfile -t GOODLINES <"$TMP/facts.good"
run "$TMP/fok-good" fok "${GOODLINES[@]}"
check "facts: the good output passes image_facts_ok alone" "$TMP/fok-good" eval "[[ \$rc == 0 ]]"
run "$TMP/fok-noend" fok "${GOODLINES[@]:0:${#GOODLINES[@]}-1}"
check "facts: output without 'end' -> rejected" "$TMP/fok-noend" eval "[[ \$rc != 0 ]] && has '$TMP/fok-noend' 'incomplete output'"
run "$TMP/fok-unk" fok 'weird line' "${GOODLINES[@]}"
check "facts: unknown line -> rejected" "$TMP/fok-unk" eval "[[ \$rc != 0 ]] && has '$TMP/fok-unk' 'unexpected line'"
run "$TMP/fok-after" fok "${GOODLINES[@]}" 'bin x'
check "facts: anything after 'end' -> rejected" "$TMP/fok-after" eval "[[ \$rc != 0 ]] && has '$TMP/fok-after' \"output after 'end'\""
run "$TMP/fok-2bin" fok "bin $BBIN" "${GOODLINES[@]}"
check "facts: two Claude binary lines -> rejected" "$TMP/fok-2bin" eval "[[ \$rc != 0 ]] && has '$TMP/fok-2bin' '2 Claude binary lines'"
run "$TMP/fok-scan" fok 'scanfail cc' "${GOODLINES[@]}"
check "facts: a scanfail line -> rejected" "$TMP/fok-scan" eval "[[ \$rc != 0 ]] && has '$TMP/fok-scan' 'a scan failed'"
nocdir() { T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"; FACT_CPATHS=(/opt /usr /usr/share /var/tmp); PL_SHA[hello]=$PSHA PL_SHA[wr]=$PSHA
           FACT_BBIN=$BBIN FACT_MS=$MS; grep -v -e '^cdir /usr/share ' -e '^wdir wr ' "$TMP/facts.good" | image_facts_ok hello wr; }
run "$TMP/fok-nocdir" nocdir
check "facts: a missing cdir/wdir result -> rejected" "$TMP/fok-nocdir" eval \
  "[[ \$rc != 0 ]] && has '$TMP/fok-nocdir' 'no result for the changed path /usr/share' && has '$TMP/fok-nocdir' 'no result for @writes /usr/share/wr of wr'"
# arguments: validated names and paths only
fargs() { T; load hello "$HERE/../plugins/hello.plugin"; PL_PATH[hello]='/opt/hello/../x'; image_facts_args "$(printf 'f%.0s' {1..64})" hello; }
run "$TMP/fargs" fargs
check "facts: invalid @path never reaches the script" "$TMP/fargs" eval "[[ \$rc != 0 ]] && ! has '$TMP/fargs' 'P=hello'"
fargs2() { T; load hello "$HERE/../plugins/hello.plugin"; FACT_CPATHS=('/etc/a b'); image_facts_args "$(printf 'f%.0s' {1..64})" hello; }
run "$TMP/fargs2" fargs2
check "facts: an odd changed path never reaches the script" "$TMP/fargs2" eval "[[ \$rc != 0 ]] && ! has '$TMP/fargs2' 'C='"
fargs3() { T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"; FACT_CPATHS=(/ /usr); image_facts_args "$(printf 'f%.0s' {1..64})" hello wr; }
run "$TMP/fargs3" fargs3
check "facts: tokens for C, P, W, A, N" "$TMP/fargs3" eval \
  "[[ \$rc == 0 && \$(tail -n +2 '$TMP/fargs3' | tr '\\n' ' ') == 'C=/ C=/usr P=hello=/opt/hello/bin A=jq N=hello W=wr=/etc/wr.conf W=wr=/usr/share/wr N=wr ' ]]"

# ---- 6. the two config readers: a last line without newline counts
snapt() {
  T; root_policy() { return 0; }
  CONF=$TMP/conf PROJECT_PLUGINS=$TMP/conf/project-plugins PLUGIN_DIR=$TMP/conf/plugins
  mkdir -p "$PLUGIN_DIR" "$TMP/snap"; cp "$HERE/../plugins/hello.plugin" "$PLUGIN_DIR/"
  printf '# comment\np1: hello' >"$PROJECT_PLUGINS"
  plugins_snapshot "$TMP/snap"; echo "PROJECTS=${PROJECTS[*]} P1=${PROJ_PLUGINS[p1]-}"
}
run "$TMP/snapt" snapt
check "reader: project-plugins last line without newline is read" "$TMP/snapt" eval "[[ \$rc == 0 ]] && has '$TMP/snapt' 'PROJECTS=p1 P1=hello'"
rpi() {
  T; root_policy() { return 0; }; declare -gA proj_image=()
  PROJECT_IMAGES=$TMP/pi
  I1=$(printf '1%.0s' {1..64}); I2=$(printf '2%.0s' {1..64})
  printf '# x\na: %s\nb: %s' "$I1" "$I2" >"$PROJECT_IMAGES"
  read_project_images; echo "A=${proj_image[a]-} B=${proj_image[b]-}"
}
run "$TMP/rpi" rpi
check "reader: project-images last line without newline is read" "$TMP/rpi" eval \
  "[[ \$rc == 0 ]] && has '$TMP/rpi' \"A=\$(printf '1%.0s' {1..64}) B=\$(printf '2%.0s' {1..64})\""

# ---- 7. cleanup hints: stale_plugin_ids, never a bare prune; podman's own error line
I1=$(printf '1%.0s' {1..64}) I2=$(printf '2%.0s' {1..64}) I3=$(printf '3%.0s' {1..64})
I4=$(printf '4%.0s' {1..64}) IB=$(printf 'b%.0s' {1..64}) IX=$(printf 'e%.0s' {1..64})
stale() {
  T
  printf '%s\n' "sha256:$I1 localhost/claude-box-p-0123456789abcdef" \
                "$I2 localhost/claude-box-p-0123456789abcdef" \
                "$I3 <none>" "$I3 <none>" "$I4 localhost/claude-box-p-new-fedcba9876543210" \
                "$IB <none>" "$IX localhost/claude-box" "zz localhost/claude-box-p-x" \
    | stale_plugin_ids "$IB" "$I1" ""
}
run "$TMP/stale" stale
check "stale: referenced (I1) and base (IB) excluded, others once each" "$TMP/stale" eval \
  "[[ \$rc == 0 && \$(cat '$TMP/stale') == \$(printf '%s\n' $I2 $I3 $I4) ]]"
check "stale: no 'podman image prune' hint left in setup" - eval "! grep -q 'image prune' '$SETUP'"
check "stale: disk hint uses stale_plugin_ids with the mapped IDs" - \
  grep -qF '| stale_plugin_ids "$base_id" "${proj_image[@]}")' "$SETUP"
perr() { T; podman_err_line $'WARN[0000] cgroup\nError: image used by abc: image is in use by a container\e[1m\nmore'; }
run "$TMP/perr" perr
check "rmi: podman's own error line, sanitised" "$TMP/perr" eval \
  "[[ \$(cat '$TMP/perr') == 'Error: image used by abc: image is in use by a container?[1m' ]]"

# ---- 8. /etc/claude-code check (typed listing)
ccd() { T; printf '%s\n' "$@" | claude_code_dir_ok; }
GOOD=('d /etc/claude-code' 'f /etc/claude-code/managed-settings.json' 'f /etc/claude-code/CLAUDE.md'
      'd /etc/claude-code/.claude' 'd /etc/claude-code/.claude/agents' 'd /etc/claude-code/managed-settings.d')
run "$TMP/ccd1" ccd "${GOOD[@]}"
check "ccd: exactly the expected tree -> ok" "$TMP/ccd1" eval "[[ \$rc == 0 ]]"
run "$TMP/ccd2" ccd "${GOOD[@]}" 'f /etc/claude-code/managed-mcp.json'
check "ccd: extra managed-mcp.json -> rejected" "$TMP/ccd2" eval "[[ \$rc != 0 ]]"
run "$TMP/ccd3" ccd "${GOOD[@]}" 'f /etc/claude-code/.claude/agents/evil.md'
check "ccd: extra agent file -> rejected" "$TMP/ccd3" eval "[[ \$rc != 0 ]]"
run "$TMP/ccd4" ccd "${GOOD[@]:1}"
check "ccd: missing entry -> rejected" "$TMP/ccd4" eval "[[ \$rc != 0 ]]"
run "$TMP/ccd5" ccd 'd /etc/claude-code' 'f /etc/claude-code/managed-settings.json' 'f /etc/claude-code/CLAUDE.md' \
  'f /etc/claude-code/.claude' 'd /etc/claude-code/.claude/agents' 'd /etc/claude-code/managed-settings.d'
check "ccd: a folder replaced by a file -> rejected" "$TMP/ccd5" eval "[[ \$rc != 0 ]]"

# ---- 8b. orchestration with a stub as_claude (logs its argv, returns scripted exit codes)
# AS_RC: "<glob over the argv>=<rc>" entries, the first match wins; default 0.
# AS_OUT / AS_ERR: "<glob>=<text>" – printf %b of the text to stdout / stderr when the glob matches.
# AS_LAYERS: "<ID>=<layer> <layer>…" – what 'podman image inspect' prints as the ID's RootFS layers
# (an ID without an entry: inspect fails).
# A leading 'timeout [--foreground] --kill-after=N N' is logged as is to aslog.raw and stripped for
# the matching and for aslog (the tests on the time limits read aslog.raw).
stub() {
  T; : >"$TMP/aslog"; : >"$TMP/aslog.raw"; AS_RC=() AS_OUT=() AS_ERR=() AS_LAYERS=()
  as_claude() {
    local r a="$*"
    printf '%s\n' "$a" >>"$TMP/aslog.raw"
    if [[ $1 == timeout ]]; then
      shift
      if [[ $1 == --foreground ]]; then shift; fi
      if [[ $1 == --kill-after=* ]]; then shift; fi
      shift
      a="$*"
    fi
    if [[ $a == "podman image inspect --format {{range .RootFS.Layers}}{{println .}}{{end}} "* ]]; then
      for r in "${AS_LAYERS[@]}"; do
        if [[ ${a##* } == "${r%%=*}" ]]; then printf '%s\n' ${r#*=}; return 0; fi
      done
      return 125
    fi
    # 'image inspect --format {{.Id}}' (rmi_unless_kept's "already gone" probe) only in aslog.raw
    if [[ $a != "podman image inspect --format {{.Id}} "* ]]; then printf '%s\n' "$a" >>"$TMP/aslog"; fi
    for r in "${AS_OUT[@]}"; do if [[ "$a" == ${r%%=*} ]]; then printf '%b' "${r#*=}"; fi; done
    for r in "${AS_ERR[@]}"; do if [[ "$a" == ${r%%=*} ]]; then printf '%b' "${r#*=}" >&2; fi; done
    for r in "${AS_RC[@]}"; do
      if [[ "$a" == ${r%=*} ]]; then return "${r##*=}"; fi
    done
    return 0
  }
  U=claude BUILD_TIMEOUT=7200
}
pb() { stub; AS_RC=("*podman build*=$1"); podman_build "test image" -t x .; echo "BUILD OK"; }
run "$TMP/pb0" pb 0
check "build: rc 0 -> ok, argv has the time limit" "$TMP/pb0" eval \
  "[[ \$rc == 0 ]] && has '$TMP/pb0' 'BUILD OK' && grep -qxF 'timeout --foreground --kill-after=60 7200 podman build -t x .' '$TMP/aslog.raw'"
run "$TMP/pb1" pb 1
check "build: rc 1 -> failed, exit code named" "$TMP/pb1" eval "[[ \$rc != 0 ]] && has '$TMP/pb1' 'failed (podman build exit code 1)'"
run "$TMP/pb124" pb 124
check "build: rc 124 -> time limit, hint podman ps --external and rm -f" "$TMP/pb124" eval \
  "[[ \$rc != 0 ]] && has '$TMP/pb124' 'did not finish within 7200 s' && has '$TMP/pb124' 'sudo -u claude podman ps --external' \
   && has '$TMP/pb124' 'sudo -u claude podman rm -f <id>'"
run "$TMP/pb137" pb 137
check "build: rc 137 -> killed (timeout or out of memory)" "$TMP/pb137" eval \
  "[[ \$rc != 0 ]] && has '$TMP/pb137' 'was killed (SIGKILL: the time limit' && has '$TMP/pb137' 'out of memory' && has '$TMP/pb137' 'podman ps --external'"
I5=$(printf '5%.0s' {1..64}) I6=$(printf '6%.0s' {1..64}) I7=$(printf '7%.0s' {1..64}) I8=$(printf '8%.0s' {1..64})
# layers: base IB = L0; live image I6 = L0 L1 L2; I8 = L0 L1 (its parent); I5, I7 unrelated
LAYERS=("$IB=L0" "$I6=L0 L1 L2" "$I8=L0 L1" "$I5=L0 L1 L5" "$I7=L0 L7")
# on_exit: untag every build name first, then rmi the build IDs child-first, skipping kept IDs
# (here the bodies ID equals a live project's image - a cached rebuild) and the base
oe() {
  stub; AS_RC=("podman rmi $I7=1"); AS_LAYERS=("${LAYERS[@]}")
  tmp="" ctx="" snap="" pwork=""
  building_tags=(N:p B:p S:p) building_ids=("$I5" "$I6" "$I7")
  proj_image=([live]=$I6) base_id=$IB
  on_exit; echo "--"; cat "$TMP/aslog"
}
run "$TMP/oe" oe
check "on_exit: untag names, then rmi IDs child-first; kept ID skipped; podman's refusal reported" "$TMP/oe" eval \
  "[[ \$rc == 0 && \$(sed -n '/^--\$/,\$p' '$TMP/oe' | tail -n +2) == \$(printf '%s\n' 'podman ps -a --external --no-trunc --format {{.ID}} {{.ImageID}} {{.Names}} {{.Status}}' 'podman untag N:p N:p' 'podman untag B:p B:p' 'podman untag S:p S:p' \"podman rmi $I5\" \"podman rmi $I7\") ]] \
   && has '$TMP/oe' 'build image 777777777777 not removed' && has '$TMP/oe' 'later: sudo -u claude podman rmi $I7'"
oe2() { stub; AS_LAYERS=("${LAYERS[@]}"); tmp="" ctx="" snap="" pwork=""; building_tags=(N:p) building_ids=("$I5" "$IB"); proj_image=() base_id=$IB
        on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe2" oe2
check "on_exit: the base image ID is never removed" "$TMP/oe2" eval "! grep -q 'podman rmi $IB' '$TMP/oe2' && grep -q 'podman rmi $I5' '$TMP/oe2'"
oe3() { stub; tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5"); proj_image=() base_id=""
        on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe3" oe3
check "on_exit: unknown base ID -> nothing removed" "$TMP/oe3" eval "! grep -q 'podman rmi' '$TMP/oe3' && has '$TMP/oe3' 'base image ID is unknown'"
# NF-2: a parent of a kept image (layer prefix) is never removed; unreadable layers -> kept too
oe4() { stub; AS_LAYERS=("${LAYERS[@]}"); tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I8" "$I5")
        proj_image=([live]=$I6) base_id=$IB; on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe4" oe4
check "on_exit: a layer-prefix parent of a kept image is skipped, an unrelated ID removed" "$TMP/oe4" eval \
  "! grep -q 'podman rmi $I8' '$TMP/oe4' && grep -qxF 'podman rmi $I5' '$TMP/oe4' && has '$TMP/oe4' 'build image 888888888888 kept: a parent of a kept image'"
oe5() { stub; AS_LAYERS=("$IB=L0" "$I5=L0 L5"); tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5")
        proj_image=([live]=$I6) base_id=$IB; on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe5" oe5
check "on_exit: a kept image whose layers cannot be read -> nothing removed (fail closed)" "$TMP/oe5" eval \
  "! grep -q 'podman rmi' '$TMP/oe5' && has '$TMP/oe5' \"kept: its layers or a kept image's could not be read\""
oe7() { stub; AS_LAYERS=("$IB=L0" "$I6=L0 L1 L2"); tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5")
        proj_image=([live]=$I6) base_id=$IB; on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe7" oe7
check "on_exit: a build ID whose own layers cannot be read -> not removed (fail closed)" "$TMP/oe7" eval \
  "! grep -q 'podman rmi' '$TMP/oe7' && has '$TMP/oe7' 'build image 555555555555 kept'"
# FC: on_exit runs to the end with stdout AND stderr into a pipe nobody reads (SIGPIPE ignored,
# no errexit): every rmi is still tried; a facts run in progress is unmounted first; time limits
oeclosed() { stub; AS_LAYERS=("${LAYERS[@]}"); AS_RC=("podman rmi $I5=1")
             tmp="" ctx="" snap="" pwork=""; building_tags=(N:p B:p) building_ids=("$I5" "$I7" "$I9"); proj_image=() base_id=$IB
             facts_iid=$I5; set -e; ( sleep 0.3; on_exit; echo "after" >>"$TMP/aslog" ) 2>&1 | :; echo "--"; cat "$TMP/aslog"; echo "--"
             cp "$TMP/aslog.raw" "$TMP/oeclosed.raw"; }
I9=$(printf '9%.0s' {1..64})
LAYERS+=("$I9=L0 L7 L9")
run "$TMP/oeclosed" oeclosed
check "on_exit (FC): closed stdout/stderr – unmount first, all untags and rmi still run" "$TMP/oeclosed" eval \
  "[[ \$(awk '/^--\$/ { n++; next } n == 1' '$TMP/oeclosed') == \$(printf '%s\n' \"podman unshare podman image unmount $I5\" 'podman ps -a --external --no-trunc --format {{.ID}} {{.ImageID}} {{.Names}} {{.Status}}' 'podman untag N:p N:p' 'podman untag B:p B:p' \"podman rmi $I5\" \"podman rmi $I7\" \"podman rmi $I9\" after) ]]"
check "on_exit (FC): every podman call of the cleanup (unmount, untag, inspect, rmi) has the time limit" "$TMP/oeclosed.raw" eval \
  "[[ -s '$TMP/oeclosed.raw' ]] && ! grep -v '^timeout --kill-after=30 120 podman ' '$TMP/oeclosed.raw' && grep -q ' podman image inspect ' '$TMP/oeclosed.raw'"
check "on_exit (FC): set +e and trap '' PIPE first, messages to stderr" - eval \
  "extract '$SETUP' on_exit | sed -n 3p | grep -qF \"  set +e; trap '' PIPE INT HUP\" && extract '$SETUP' on_exit | grep -qF 'rmi_unless_kept \"\$t\" \"build image\" >&2 || true'"
# GF-3 item 1: Ctrl-C while setup waits for a child that ignores it and exits 0 (bash's cooperative
# exit would carry on): on_signal aborts with 130 once the child ended, on_exit runs; a second
# Ctrl-C during on_exit does not cut it short.
sigt() {
  stub; AS_LAYERS=("${LAYERS[@]}"); tmp="" ctx="" snap="" pwork=""; building_tags=(N:p) building_ids=("$I5" "$I7"); proj_image=() base_id=$IB facts_iid=""
  AS_OUT=("podman rmi $I5=")
  as_claude_orig=$(declare -f as_claude)
  eval "${as_claude_orig/as_claude/as_claude_real}"
  as_claude() { if [[ "$*" == *"podman rmi $I5" ]]; then kill -INT "$BASHPID"; fi; as_claude_real "$@"; }
  trap on_exit EXIT; trap on_signal INT TERM HUP
  bash -c 'trap "" INT; kill -INT "$1"; sleep 0.3; exit 0' _ "$BASHPID"
  echo "CONTINUED"
}
run "$TMP/sig" sigt
check "Ctrl-C (GF-3): child ignores it and exits 0 -> setup still aborts with 130, no CONTINUED, on_exit ran fully" "$TMP/sig" eval \
  "[[ \$rc == 130 ]] && has '$TMP/sig' '✗ interrupted' && ! has '$TMP/sig' CONTINUED \
   && grep -qxF 'podman untag N:p N:p' '$TMP/aslog' && grep -qxF 'podman rmi $I5' '$TMP/aslog' && grep -qxF 'podman rmi $I7' '$TMP/aslog'"
check "Ctrl-C (GF-3): the trap is set right after 'set -euo pipefail', before any other command" - eval \
  "l1=\$(grep -nx 'set -euo pipefail   # abort immediately on any error instead of carrying on' '$SETUP' | cut -d: -f1); \
   l2=\$(grep -nx 'trap on_signal INT TERM HUP' '$SETUP' | cut -d: -f1); \
   [[ -n \$l1 && -n \$l2 ]] && (( l2 > l1 && l2 - l1 < 12 )) && ! sed -n \"\$((l1 + 1)),\$((l2 - 1))p\" '$SETUP' | grep -v '^#' | grep -qv '^on_signal() {'"
# FD: EQUAL layer lists are not a parent (only a strict prefix is)
oeeq() { stub; AS_LAYERS=("${LAYERS[@]}" "$I4=L0 L1 L2"); tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I4")
         proj_image=([live]=$I6) base_id=$IB; on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oeeq" oeeq
check "parent_of_kept (FD): an image with the same layers as a kept one is removed, not kept as a parent" "$TMP/oeeq" eval \
  "grep -qxF 'podman rmi $I4' '$TMP/oeeq' && ! has '$TMP/oeeq' 'kept: a parent'"
oe6() { stub; AS_LAYERS=("${LAYERS[@]}"); AS_RC=("podman rmi $I5=1" "podman rmi $I7=1")
        AS_ERR=("podman rmi $I5=Error: image has dependent child images\n" "podman rmi $I7=Error: image is in use by a container\n")
        tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5" "$I7"); proj_image=() base_id=$IB; on_exit; }
run "$TMP/oe6" oe6
check "rmi: podman's error line shown; no hint for an image with children; a container hint for one in use" "$TMP/oe6" eval \
  "has '$TMP/oe6' 'podman: Error: image has dependent child images' && ! has '$TMP/oe6' 'later: sudo -u claude podman rmi $I5' \
   && has '$TMP/oe6' 'podman: Error: image is in use by a container' && ! has '$TMP/oe6' 'later: sudo -u claude podman rmi $I7' \
   && has '$TMP/oe6' 'held by a container: sudo -u claude podman ps -a --external --filter ancestor=$I7'"
# GF-3 item 4: podman's real wording (HOST-EVIDENCE-2) names the container -> its ID and the commands
CTR=$(printf 'c%.0s' {1..64})
rhint() { stub; rmi_refused_hint "$I7" "Error: image used by $CTR: image is in use by a container: consider listing external containers and force-removing image"
          echo "--"; rmi_refused_hint "$I5" "Error: something else"; }
run "$TMP/rhint" rhint
check "rmi (GF-3): refused by a container -> container ID, ps --external and rm commands, no bare 'later' hint" "$TMP/rhint" eval \
  "[[ \$rc == 0 ]] && has '$TMP/rhint' 'held by container cccccccccccc: sudo -u claude podman ps -a --external --filter id=$CTR' \
   && has '$TMP/rhint' 'only if it is not a running session: sudo -u claude podman rm $CTR && sudo -u claude podman rmi $I7' \
   && ! has '$TMP/rhint' 'later: sudo -u claude podman rmi $I7' && has '$TMP/rhint' 'later: sudo -u claude podman rmi $I5'"
# GF-4 item 2 / GF-4b item 3: the hint uses the cleanup's own rule (ours_stale_ctr)
PSF='{{.ID}} {{.ImageID}} {{.Names}} {{.Status}}'
DEBREF=docker.io/library/debian@sha256:$(printf 'd%.0s' {1..64}) DEBID=$(printf 'e%.0s' {1..64}) OTHERID=$(printf 'f%.0s' {1..64})
rhintx() { stub; DEBIAN_REF=$DEBREF; AS_OUT=("podman ps -a --external --no-trunc --filter id?${CTR:0:12} --format *=$1\n" "podman image inspect --format {{.Id}} $DEBREF=$DEBID\n")
           rmi_refused_hint "$I7" "Error: image used by ${CTR:0:12}: image is in use by a container"; }
run "$TMP/rhint2" rhintx "$CTR $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Storage"
check "rmi (GF-4): held by a leftover build container (Storage) -> 'rm --force' hint" "$TMP/rhint2" eval \
  "[[ \$rc == 0 ]] && has '$TMP/rhint2' 'held by a leftover build container cccccccccccc (claude-box-p-sys-14aac56ebea3dd09-working-container, Storage)' \
   && has '$TMP/rhint2' 'sudo -u claude podman rm --force cccccccccccc && sudo -u claude podman rmi $I7' && ! has '$TMP/rhint2' 'only if it is not a running session'"
run "$TMP/rhint3" rhintx "$CTR $I7 box-session-1 Up 3 minutes"
check "rmi (GF-4): held by a running podman container -> no --force, the careful hint" "$TMP/rhint3" eval \
  "[[ \$rc == 0 ]] && ! has '$TMP/rhint3' 'rm --force' && has '$TMP/rhint3' 'only if it is not a running session: sudo -u claude podman rm cccccccccccc'"
run "$TMP/rhint4" rhintx "$CTR $I7 my-own-working-container Storage"
check "rmi (GF-4b): a Storage container setup would not remove -> careful hint, no --force" "$TMP/rhint4" eval \
  "[[ \$rc == 0 ]] && ! has '$TMP/rhint4' 'rm --force' && has '$TMP/rhint4' 'only if it is not a running session'"
run "$TMP/rhint5" rhintx "$CTR $DEBID 14aac56ebea3-working-container-2 Storage"
check "rmi (GF-4b): a numbered base-image working container -> 'rm --force' hint" "$TMP/rhint5" eval \
  "[[ \$rc == 0 ]] && has '$TMP/rhint5' 'held by a leftover build container' && has '$TMP/rhint5' 'rm --force'"
run "$TMP/rhint6" rhintx "$CTR $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Storagex"
check "rmi (GF-4b): status must be exactly 'Storage'" "$TMP/rhint6" eval "[[ \$rc == 0 ]] && ! has '$TMP/rhint6' 'rm --force'"
# GF-4 item 1 / GF-4b 1, 4: stale_build_containers – only containers ours_stale_ctr accepts, odd lines skipped
C1=$(printf '1%.0s' {1..64}) C2=$(printf '2%.0s' {1..64}) C3=$(printf '3%.0s' {1..64}) C4=$(printf '4%.0s' {1..64}) C5=$(printf '5%.0s' {1..64})
C6=$(printf '6%.0s' {1..64}) C7=$(printf '7%.0s' {1..64}) C8=$(printf '8%.0s' {1..64}) C9=$(printf '9%.0s' {1..64})
SBC_LINES=$(printf '%s\n' \
    "$C1 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Storage" \
    "sha256:$C2 sha256:$I7 localhost/claude-box-p-bod-0123456789abcdef-working-container Storage" \
    "$C3 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Up 2 minutes" \
    "$C4 $DEBID debian-working-container Storage" \
    "$C5 $I7 claude-box-p-new-0123456789abcdef-working-container Exited (0) 1 hour ago" \
    "zzzz $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Storage" \
    "$C1 $I7 claude-box-p-sys-14aac56ebea3dd0-working-container Storage" \
    "$C1 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container-x Storage" \
    "$C6 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container-3 Storage" \
    "$C7 $DEBID 14aac56ebea3-working-container Storage" \
    "$C8 $OTHERID 14aac56ebea3-working-container-1 Storage" \
    "$C9 $DEBID 14aac56ebea3-working-container Created" \
    "$C1 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container StorageX" \
    "" \
    "$C4 $I7 x;rm -rf / Storage")
sbc() {
  stub; DEBIAN_REF=$DEBREF
  AS_OUT=("podman ps -a --external --no-trunc --format $PSF=$SBC_LINES\n")
  if [[ ${1-} != nodeb ]]; then AS_OUT+=("podman image inspect --format {{.Id}} $DEBREF=$DEBID\n"); else AS_RC=("podman image inspect --format {{.Id}} $DEBREF=125"); fi
  AS_RC+=("podman rm --force $C2=1")
  stale_build_containers; echo "--"; cat "$TMP/aslog"
}
run "$TMP/sbc" sbc
check "stale (GF-4/4b): plugin-build and base-image Storage working containers (also numbered) removed, nothing else" "$TMP/sbc" eval \
  "[[ \$rc == 0 && \$(grep '^podman rm' '$TMP/sbc') == \$(printf '%s\n' \"podman rm --force $C1\" \"podman rm --force $C2\" \"podman rm --force $C6\" \"podman rm --force $C7\") ]] \
   && has '$TMP/sbc' 'leftover build container 111111111111 (claude-box-p-sys-14aac56ebea3dd09-working-container) removed' \
   && has '$TMP/sbc' 'leftover build container 222222222222 (localhost/claude-box-p-bod-0123456789abcdef-working-container) not removed – later: sudo -u claude podman rm --force $C2'"
run "$TMP/sbc-nodeb" sbc nodeb
check "stale (GF-4b): base image ID unreadable -> the <12hex> class is skipped, plugin-build ones still go" "$TMP/sbc-nodeb" eval \
  "[[ \$rc == 0 && \$(grep '^podman rm' '$TMP/sbc-nodeb') == \$(printf '%s\n' \"podman rm --force $C1\" \"podman rm --force $C2\" \"podman rm --force $C6\") ]]"
sbcfail() { stub; AS_RC=("podman ps *=125"); stale_build_containers; echo "--"; cat "$TMP/aslog"; }
run "$TMP/sbcfail" sbcfail
check "stale (GF-4): podman ps fails -> nothing removed, said so" "$TMP/sbcfail" eval \
  "[[ \$rc == 0 ]] && ! grep -q '^podman rm' '$TMP/sbcfail' && has '$TMP/sbcfail' 'could not list build containers'"
oesbc() { stub; AS_LAYERS=("${LAYERS[@]}"); tmp="" ctx="" snap="" pwork=""; building_tags=(N:p) building_ids=("$I5"); proj_image=() base_id=$IB facts_iid=""
          AS_OUT=("podman ps -a --external --no-trunc --format $PSF=$C1 $I7 claude-box-p-sys-14aac56ebea3dd09-working-container Storage\n")
          on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oesbc" oesbc
check "on_exit (GF-4): during a plugin build, leftover build containers go before the untag and rmi" "$TMP/oesbc" eval \
  "[[ \$(awk '/^--\$/ { n++; next } n == 1' '$TMP/oesbc') == \$(printf '%s\n' \"podman ps -a --external --no-trunc --format $PSF\" \"podman rm --force $C1\" 'podman untag N:p N:p' \"podman rmi $I5\") ]]"
oenob() { stub; tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=(); proj_image=() base_id=$IB facts_iid=""; on_exit; cat "$TMP/aslog"; }
run "$TMP/oenob" oenob
check "on_exit (GF-4): no plugin build in progress -> no podman ps at all" "$TMP/oenob" eval "! grep -q 'podman ps' '$TMP/oenob'"
# GF-4b item 2: every step-7 run (mapped projects or not), before the project loop and unmap_projects
sed -n '/^# STEP 7 – plugin images/,$p' "$SETUP" >"$TMP/s7-gf4"
check "step7 (GF-4b): stale containers and the stale-image notice run on every step-7 run, outside the 'projects mapped' block" "$TMP/s7-gf4" eval \
  "l0=\$(grep -nx 'stale_build_containers' '$TMP/s7-gf4' | head -1 | cut -d: -f1); l0b=\$(grep -nx 'stale_images_notice' '$TMP/s7-gf4' | head -1 | cut -d: -f1); \
   l1=\$(grep -nF 'if (( \${#PROJECTS[@]} )); then' '$TMP/s7-gf4' | head -1 | cut -d: -f1); \
   l3=\$(grep -nF 'for proj in \"\${PROJECTS[@]}\"; do' '$TMP/s7-gf4' | head -1 | cut -d: -f1); l4=\$(grep -nx 'unmap_projects' '$TMP/s7-gf4' | cut -d: -f1); \
   [[ -n \$l0 && -n \$l0b && -n \$l1 && -n \$l3 && -n \$l4 ]] && (( l0 < l0b && l0b < l1 && l1 < l3 && l3 < l4 )) \
   && [[ \$(grep -cx '  stale_build_containers' '$TMP/s7-gf4') == 1 ]] && extract '$SETUP' base_only_step7 | grep -qx '  stale_build_containers'"
# GF-4b item 5: the stale-image notice (count, capped IDs, rmi command; nothing removed)
sin() { stub; base_id=$IB proj_image=([live]=$I6)
        AS_OUT=("podman images --no-trunc --format {{.ID}} {{.Repository}}=$(printf '%s\n' "sha256:$I5 localhost/claude-box-p-sys-0123456789abcdef" "$I6 localhost/claude-box-p-0123456789abcdef" "$IB localhost/claude-box" "$I7 <none>")\n")
        stale_images_notice; echo "--"; cat "$TMP/aslog"; }
run "$TMP/sin" sin
check "stale images (GF-4b): notice with count, the IDs and the rmi command; kept and base not listed; no rmi" "$TMP/sin" eval \
  "[[ \$rc == 0 ]] && has '$TMP/sin' '7 · notice: 2 image(s) in no project' && grep -qx \"    $I5\" '$TMP/sin' && grep -qx \"    $I7\" '$TMP/sin' \
   && ! grep -q \"    $I6\" '$TMP/sin' && has '$TMP/sin' 'remove one with: sudo -u claude podman rmi <ID>' && ! grep -q '^podman rmi' '$TMP/sin'"
sin0() { stub; base_id=$IB proj_image=([live]=$I6); AS_OUT=("podman images --no-trunc --format {{.ID}} {{.Repository}}=$I6 localhost/claude-box-p-0123456789abcdef\n")
         stale_images_notice; echo "END"; }
run "$TMP/sin0" sin0
check "stale images (GF-4b): nothing stale -> no notice" "$TMP/sin0" eval "[[ \$rc == 0 && \$(cat '$TMP/sin0') == END ]]"
# unmapped projects: untag by ID and name, rmi unless kept, record archived (not deleted)
um() {
  stub; PROJECT_MANIFESTS=$TMP/pm; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\n' "$I5" >"$PROJECT_MANIFESTS/gone"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:shared)\n' "$I6" >"$PROJECT_MANIFESTS/shared"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:other)\n' "$I7" >"$PROJECT_MANIFESTS/badtag"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:kept)\n' "$I6" >"$PROJECT_MANIFESTS/kept"
  PROJ_PLUGINS=([kept]=hello) proj_image=([kept]=$I6) base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS" "$PROJECT_MANIFESTS/.unmapped"
}
run "$TMP/um" um
check "unmapped: gone untagged + removed, shared ID kept, odd tag left alone, records archived" "$TMP/um" eval \
  "[[ \$rc == 0 ]] && grep -qxF 'podman untag $I5 localhost/claude-box-p-0123456789abcdef:gone' '$TMP/um' \
   && grep -qxF 'podman rmi $I5' '$TMP/um' && grep -qxF 'podman untag $I6 localhost/claude-box-p-0123456789abcdef:shared' '$TMP/um' \
   && ! grep -q 'podman rmi $I6' '$TMP/um' && ! grep -q '$I7' '$TMP/um' \
   && grep -qE '^gone\\.[0-9]{8}T[0-9]{6}Z\$' '$TMP/um' && grep -qE '^shared\\.[0-9]{8}T' '$TMP/um' && grep -qE '^badtag\\.[0-9]{8}T' '$TMP/um' \
   && grep -qx kept '$TMP/um' && ! grep -qx gone '$TMP/um' && has '$TMP/um' 'record archived to'"
# FD: the unmapped project's bodies and sys images (from its record) go too, child first
um2() {
  stub; PROJECT_MANIFESTS=$TMP/pm2; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\nbodies: %s\nsys: %s\n' "$I5" "$I7" "$I9" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um2" um2
check "unmapped (FD): final, then its bodies, then its sys image removed; record archived" "$TMP/um2" eval \
  "[[ \$rc == 0 && \$(grep '^podman rmi' '$TMP/um2') == \$(printf '%s\n' \"podman rmi $I5\" \"podman rmi $I7\" \"podman rmi $I9\") ]] \
   && ! grep -qx gone '$TMP/um2'"
# FE: the untag fails and the tag is still on the image -> nothing removed, record kept
um3() {
  stub; PROJECT_MANIFESTS=$TMP/pm3; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\n' "$I5" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  AS_RC=("podman untag *=1"); AS_OUT=("podman image inspect --format {{.Id}} localhost/claude-box-p-0123456789abcdef:gone=$I5\n")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um3" um3
check "unmapped (FE): a failed untag keeps the record, nothing removed, no 'removed' message" "$TMP/um3" eval \
  "[[ \$rc == 0 ]] && grep -qx gone '$TMP/um3' && ! grep -q 'podman rmi' '$TMP/um3' && ! has '$TMP/um3' 'tag removed' \
   && has '$TMP/um3' 'could not be removed – record kept' && has '$TMP/um3' 'image $I5'"
# … the tag is gone already (an earlier run) -> the rmi is tried again
um4() {
  stub; PROJECT_MANIFESTS=$TMP/pm4; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\n' "$I5" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  AS_RC=("podman untag *=1" "podman image inspect --format {{.Id}} *=125")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um4" um4
check "unmapped (FE): tag already gone -> rmi tried, record archived" "$TMP/um4" eval \
  "[[ \$rc == 0 ]] && grep -qxF 'podman rmi $I5' '$TMP/um4' && ! grep -qx gone '$TMP/um4' && has '$TMP/um4' 'record archived'"
# FE: podman refuses the rmi -> record kept, image ID printed
um5() {
  stub; PROJECT_MANIFESTS=$TMP/pm5; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\nbodies: %s\nsys: %s\n' "$I5" "$I7" "$I9" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  AS_RC=("podman rmi $I5=1"); AS_ERR=("podman rmi $I5=Error: image is in use by a container\n")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um5" um5
check "unmapped (FE): a refused rmi keeps the record and prints the ID; parents not tried" "$TMP/um5" eval \
  "[[ \$rc == 0 ]] && grep -qx gone '$TMP/um5' && has '$TMP/um5' 'image $I5 is still there – record kept' \
   && ! grep -q 'podman rmi $I7' '$TMP/um5' && ! has '$TMP/um5' 'record archived'"
# FE: unmapping happens only in unmap_projects; a missing mapping file unmaps nothing
unm() {
  stub; PROJECT_MANIFESTS=$TMP/pm6; PROJECT_IMAGES=$TMP/pi6 PROJECT_PLUGINS=$TMP/nonexistent CONF=$TMP; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\n' "$I5" >"$PROJECT_MANIFESTS/gone"
  printf 'gone: %s\n' "$I5" >"$PROJECT_IMAGES"
  PROJ_PLUGINS=() PROJECTS=() proj_image=([gone]=$I5) base_id=$IB tmp=""; AS_LAYERS=("${LAYERS[@]}"); MAPPING_PRESENT=$1
  unmap_projects; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"; echo "--"; cat "$PROJECT_IMAGES"
}
run "$TMP/unm0" unm 0
check "unmap (FE): no mapping file -> notice, nothing untagged/removed, records and project-images kept" "$TMP/unm0" eval \
  "[[ \$rc == 0 ]] && has '$TMP/unm0' 'does not exist – not created, plugin images exist' \
   && has '$TMP/unm0' 'no project is unmapped (images and records kept)' && ! grep -q '^podman' '$TMP/unm0' \
   && grep -qx gone '$TMP/unm0' && grep -qx 'gone: $I5' '$TMP/unm0'"
run "$TMP/unm1" unm 1
check "unmap (FE): an existing (empty) mapping -> unmapped: entry dropped, image removed, record archived" "$TMP/unm1" eval \
  "[[ \$rc == 0 ]] && grep -qxF 'podman rmi $I5' '$TMP/unm1' && ! grep -qx gone '$TMP/unm1' && ! grep -q '^gone: ' '$TMP/unm1'"
# BO-5 item 3: a dangling project-images symlink counts as present – in unmap_projects (the notice)
# and in read_project_images (root_policy, cut out of setup, refuses it: abort)
unmd() {
  stub; PROJECT_MANIFESTS=$TMP/pm-none PROJECT_IMAGES=$TMP/pi-dangling PROJECT_PLUGINS=$TMP/nonexistent CONF=$TMP
  rm -f -- "$PROJECT_IMAGES"; ln -s -- "$TMP/pi-target-none" "$PROJECT_IMAGES"
  PROJ_PLUGINS=() PROJECTS=() proj_image=() base_id=$IB tmp=""; AS_LAYERS=("${LAYERS[@]}"); MAPPING_PRESENT=0
  unmap_projects; echo "--"; cat "$TMP/aslog"
}
run "$TMP/unmd" unmd
check "unmap (BO-5 item 3): no mapping file, project-images a dangling symlink -> the notice, nothing removed" "$TMP/unmd" eval \
  "[[ \$rc == 0 ]] && has '$TMP/unmd' 'does not exist – not created, plugin images exist' && ! grep -q '^podman' '$TMP/unmd' \
   && [[ -L '$TMP/pi-dangling' && ! -e '$TMP/pi-target-none' ]]"
extract "$SETUP" root_policy >"$TMP/root_policy.sh"
rpid() {
  T; source "$TMP/root_policy.sh"; PROJECT_IMAGES=$TMP/pi-dangling2; rm -f -- "$PROJECT_IMAGES"
  ln -s -- "$TMP/pi-target-none2" "$PROJECT_IMAGES"; proj_image=()
  read_project_images; echo "READ-DONE ${#proj_image[@]}"
}
run "$TMP/rpid" rpid
check "read_project_images (BO-5 item 3): a dangling project-images symlink -> abort (root_policy), not 'no file'" "$TMP/rpid" eval \
  "[[ \$rc != 0 ]] && has '$TMP/rpid' 'is not a root-owned file nobody else can write (or a symlink)' && ! grep -q '^READ-DONE' '$TMP/rpid'"
S7A=$(sed -n '/^# STEP 7 – plugin images/,$p' "$SETUP")
check "unmap (FE): called once, after the project loop; not before it" - eval \
  "l1=\$(grep -nx '  plugin_go_live' <<< \"\$S7A\" | cut -d: -f1); l2=\$(grep -nx 'unmap_projects' <<< \"\$S7A\" | cut -d: -f1); \
   l3=\$(grep -nx 'done' <<< \"\$S7A\" | tail -1 | cut -d: -f1); \
   [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l3 && l3 < l2 )) && [[ \$(grep -cx '  *cleanup_unmapped' <<< \"\$S7A\") == 1 ]] \
   && [[ \$(grep -c 'unset \"proj_image' <<< \"\$S7A\") == 1 ]]"
# FD/FJ: go-live – keep set first, build names forgotten only after project-images; old image + parents go
golive() {
  stub; CONF=$TMP/glconf-${1:-ok}; PROJECT_IMAGES=$CONF/project-images; mkdir -p "$CONF"
  proj=p1 PROJECTS=(p1) PROJ_PLUGINS=([p1]=hello) iid=$I6 ptag=T:p1 pnew=N:p1 pbod=B:p1 psys=S:p1 mf=$CONF/p1
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:p1)\nbodies: %s\nsys: %s\n' "$I5" "$I7" "$I9" >"$mf"
  if [[ ${1-} == old ]]; then printf 'image: %s (localhost/claude-box-p-0123456789abcdef:p1)\n' "$I5" >"$mf"; fi
  rec="image: $I6 (T:p1)"$'\n'"bodies: $I8"$'\n'"sys: $IB"$'\n'
  proj_image=([p1]=$I5) base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  building_tags=(N:p1 B:p1 S:p1) building_ids=("$I6" "$I8" "$IB"); tmp="" ctx="" snap="" pwork=""
  if [[ ${1-} == fail ]]; then write_project_images() { return 1; }; fi
  trap on_exit EXIT
  plugin_go_live; echo "--"; cat "$TMP/aslog"; echo "--"; cat "$mf"; echo "--"; cat "$PROJECT_IMAGES"
}
run "$TMP/gl" golive
check "go-live (FD): tag, untag build names, record + project-images, then old final, its bodies, its sys removed" "$TMP/gl" eval \
  "[[ \$rc == 0 && \$(awk '/^--\$/ { n++; next } n == 1' '$TMP/gl') == \$(printf '%s\n' 'podman tag $I6 T:p1' 'podman untag N:p1 N:p1' 'podman untag B:p1 B:p1' 'podman untag S:p1 S:p1' \
      'podman untag $I5 localhost/claude-box-p-0123456789abcdef:p1' \"podman rmi $I5\" \"podman rmi $I7\" \"podman rmi $I9\") ]] \
   && grep -qx 'p1: $I6' '$TMP/gl' && grep -qx 'bodies: $I8' '$TMP/gl'"
run "$TMP/gl-fail" golive fail
check "go-live (FJ): project-images write fails -> on_exit never removes the new image or its parents" "$TMP/gl-fail" eval \
  "[[ \$rc != 0 ]] && ! grep -q 'podman rmi $I6' '$TMP/aslog' && ! grep -q 'podman rmi $I8' '$TMP/aslog' && ! grep -q 'podman rmi $I5' '$TMP/aslog' \
   && grep -qxF 'podman untag N:p1 N:p1' '$TMP/aslog' && [[ \$(grep -c 'podman untag N:p1 N:p1' '$TMP/aslog') == 2 ]]"
check "go-live (FD): the record has the sys and bodies IDs" - eval \
  "grep -qxF 'bodies: \$bod_id' '$SETUP' && grep -qxF 'sys: \$sys_id' '$SETUP'"
mpar() { T; printf 'image: x\nbodies: %s\nsys: %s\n' "$I7" "$I9" >"$TMP/mp1"; printf 'image: x\n' >"$TMP/mp2"
         manifest_parents "$TMP/mp1"; manifest_parents "$TMP/mp2" || echo "OLD RECORD FAILS"; }
run "$TMP/mpar" mpar
check "manifest_parents: reads bodies and sys; an old record without them fails" "$TMP/mpar" eval \
  "[[ \$(head -1 '$TMP/mpar') == '$I7 $I9' ]] && has '$TMP/mpar' 'OLD RECORD FAILS'"
# FK: in_image's optional time limit
ini() { stub; in_image --timeout 60 IMG /usr/local/bin/claude --version; in_image IMG ep a; cat "$TMP/aslog"; }
run "$TMP/ini" ini
check "in_image (FK): --timeout goes to podman run; without it none" "$TMP/ini" eval \
  "grep -qxF 'podman run --rm --pull=never --network none --timeout 60 --entrypoint /usr/local/bin/claude IMG --version' '$TMP/ini' \
   && grep -qxF 'podman run --rm --pull=never --network none --entrypoint ep IMG a' '$TMP/ini'"
# GF-2 item 1: --foreground only for podman_build; diff and facts run with a plain timeout
check "GF-2: --foreground only in podman_build, not on the diff or the facts run" - eval \
  "[[ \$(grep -c 'timeout --foreground' '$SETUP') == 1 ]] && grep -qF 'as_claude timeout --foreground --kill-after=\"\$BUILD_KILL_AFTER\"' '$SETUP' \
   && grep -qF 'under sudo (use_pty) a Ctrl-C reaches the running podman command at once' '$SETUP' \
   && grep -qF 'The INT/TERM/HUP trap covers runs without sudo' '$HERE/../README.md'"
# GF-2 item 6: an old record without bodies:/sys: -> notice, no parent rmi
run "$TMP/gl-old" golive old
check "go-live (GF-2): record from an older setup -> 'parents unknown' notice, only the old final removed" "$TMP/gl-old" eval \
  "[[ \$rc == 0 ]] && has '$TMP/gl-old' 'parents of 555555555555 unknown (record from an older setup) – see: sudo -u claude podman images -a' \
   && grep -qxF 'podman rmi $I5' '$TMP/gl-old' && [[ \$(grep -c '^podman rmi' '$TMP/gl-old') == 1 ]]"
um7() {
  stub; PROJECT_MANIFESTS=$TMP/pm7; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\n' "$I5" >"$PROJECT_MANIFESTS/gone"
  printf 'garbage\n' >"$PROJECT_MANIFESTS/badrec"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um7" um7
check "unmapped (GF-2): old record -> notice; a record without an image line says so, not 'tag removed'" "$TMP/um7" eval \
  "[[ \$rc == 0 ]] && has '$TMP/um7' 'parents of 555555555555 unknown' && ! grep -qx gone '$TMP/um7' \
   && grep -q \"project 'badrec' is no longer mapped: its record has no valid image line – nothing untagged or removed\" '$TMP/um7' \
   && ! grep -q \"'badrec'.*tag removed\" '$TMP/um7'"
# GF-2 item 7: a refused bodies/sys rmi keeps the record too
um8() {
  stub; PROJECT_MANIFESTS=$TMP/pm8; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\nbodies: %s\nsys: %s\n' "$I5" "$I7" "$I9" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  AS_RC=("podman rmi $I9=1"); AS_ERR=("podman rmi $I9=Error: image is in use by a container\n")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um8" um8
check "unmapped (GF-2): sys rmi refused -> record kept, the held parent ID printed" "$TMP/um8" eval \
  "[[ \$rc == 0 ]] && grep -qx gone '$TMP/um8' && has '$TMP/um8' 'but not its parent image(s) $I9' && ! has '$TMP/um8' 'record archived'"
# … and an ID podman no longer knows (a retry after the final went) counts as gone, no rmi
um9() {
  stub; PROJECT_MANIFESTS=$TMP/pm9; mkdir -p "$PROJECT_MANIFESTS"
  printf 'image: %s (localhost/claude-box-p-0123456789abcdef:gone)\nbodies: %s\nsys: %s\n' "$I5" "$I7" "$I9" >"$PROJECT_MANIFESTS/gone"
  PROJ_PLUGINS=() proj_image=() base_id=$IB; AS_LAYERS=("${LAYERS[@]}")
  AS_RC=("podman untag *=1" "podman image inspect --format {{.Id}} $I5=125" "podman image inspect --format {{.Id}} $I7=125" "podman image inspect --format {{.Id}} *:gone=125")
  AS_ERR=("podman image inspect --format {{.Id}} $I5=Error: $I5: image not known\n" "podman image inspect --format {{.Id}} $I7=Error: image not known\n")
  cleanup_unmapped; echo "--"; cat "$TMP/aslog"; echo "--"; ls -A "$PROJECT_MANIFESTS"
}
run "$TMP/um9" um9
check "rmi (GF-2): 'image not known' -> already removed, no rmi; the rest removed, record archived" "$TMP/um9" eval \
  "[[ \$rc == 0 ]] && ! grep -qxF 'podman rmi $I5' '$TMP/um9' && ! grep -qxF 'podman rmi $I7' '$TMP/um9' && grep -qxF 'podman rmi $I9' '$TMP/um9' \
   && has '$TMP/um9' '555555555555 already removed' && ! grep -qx gone '$TMP/um9' && has '$TMP/um9' 'record archived'"
# GF-2 item 8: the low-disk hint lists images of projects no longer mapped
check "GF-2: low-disk abort also lists unmapped projects' images with an rmi hint" - eval \
  "grep -qF \"no longer mapped – removed after a successful run; remove now with: sudo -u \\\$U podman rmi \\\${proj_image[\\\$p]})\" '$SETUP' \
   && grep -qF '\"\${gone_proj[@]}\" \\' '$SETUP'"



# ---- 9. step 7 wiring and start's command line (grep level: they need podman)
# BO-9: pins_str is set once, before the device-only check (SDL ba9ea48), no longer inside step 7 –
# the slice gets setup's own pins_str line (exactly one) in front, so the harnesses below that set
# DEBIAN_REF/CLAUDE_VERSION/INSTALL_SH_* run step 7 with the pins as setup computes them.
S7=$TMP/step7
[[ $(grep -c '^pins_str=' "$SETUP") == 1 ]] || { echo "FAIL extract (BO-9): setup's pins_str line not found exactly once"; exit 1; }
{ grep '^pins_str=' "$SETUP"; sed -n '/^# STEP 7 – plugin images/,$p' "$SETUP"; } >"$S7"
check "step7: three builds; bodies and final with --pull=never" "$S7" eval \
  "grep -qF -- '-f \"\$pbuild/Containerfile.sys\" -t \"\$psys\"' '$S7' \
   && grep -qF 'podman_build \"\$pbod\" --pull=never' '$S7' && grep -qF 'podman_build \"\$pnew\" --pull=never' '$S7'"
check "step7: every podman build goes through podman_build (timeout)" - eval \
  "! grep -qE 'as_claude podman build' '$SETUP' && grep -qF 'timeout --foreground --kill-after=\"\$BUILD_KILL_AFTER\" \"\$BUILD_TIMEOUT\" podman build' '$SETUP'"
check "step7: podman diff (by ID, with a time limit) -> bodies_diff_ok before the final build" "$S7" eval \
  "l1=\$(lineof '$S7' 'as_claude timeout --kill-after=\"\$CHECK_KILL_AFTER\" \"\$CHECK_TIMEOUT\" podman diff \"\$bod_id\" \"\$sys_id\"'); l2=\$(lineof '$S7' 'bodies_diff_ok \"\${plist[@]}\"'); \
   l3=\$(lineof '$S7' 'podman_build \"\$pnew\"'); [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l2 && l2 < l3 ))"
check "step7: mounted-image checks via podman unshare, validated by image_facts_ok" "$S7" eval \
  "grep -qF 'as_claude timeout --kill-after=\"\$CHECK_KILL_AFTER\" \"\$FACTS_TIMEOUT\" podman unshare /bin/sh -c \"\$(image_facts_sh)\" _ \"\${fargs[@]}\"' '$S7' \
   && grep -qF 'image_facts_ok \"\${plist[@]}\"' '$S7' && grep -qF 'FACT_CPATHS=(\"\${BODIES_C_PATHS[@]}\")' '$S7'"
check "step7: in_image only for claude --version (no in_image_root left)" - eval \
  "! grep -q 'in_image_root' '$SETUP' && [[ \$(grep -c 'in_image .*\"\$iid\"' '$S7') == 1 ]] \
   && grep -qF 'pversion=\$(in_image --timeout \"\$CLAUDE_VERSION_TIMEOUT\" \"\$iid\" /usr/local/bin/claude --version 2>\"\$pwork/version.err\") || prc=\$?' '$S7'"
# BO-7 item 3 (D-150): the version check of a plugin image, cut out of step 7 as committed (from its
# comment to the verify loop) and run with a stub as_claude: a failing podman run is reported with
# its exit code and podman's message, not as "has Claude Code ''"
awk '/^  # The first command run in the image/ { on = 1 } on && /^  for n in "\$\{plist\[@\]\}"; do$/ { exit } on { print }' "$SETUP" >"$TMP/pver.sh"
check "BO-7 item 3: the version-check block cut out" "$TMP/pver.sh" eval "grep -qF 'in_image --timeout' '$TMP/pver.sh' && grep -qF 'the pin is' '$TMP/pver.sh'"
PVID=$(printf 'a%.0s' {1..64})
pver() {  # pver RC OUT ERR – podman run's exit code, stdout, stderr; output in $TMP/pver.out
  rm -rf -- "$TMP/pvw"; mkdir -p "$TMP/pvw"
  ( T; set -e; PV_RC=$1 PV_OUT=$2 PV_ERR=$3
    pwork=$TMP/pvw iid=$PVID pnew=localhost/claude-box-p-0123456789abcdef-new:alpha CLAUDE_VERSION=2.1.400 CLAUDE_VERSION_TIMEOUT=60
    proj=alpha; step_ts() { :; }   # BO-9: the block starts with SDL's step_ts line (run log time stamp)
    as_claude() { printf '%s\n' "$*" >"$TMP/pvw/argv"; [[ -z $PV_OUT ]] || printf '%s\n' "$PV_OUT"; [[ -z $PV_ERR ]] || printf '%s\n' "$PV_ERR" >&2; return "$PV_RC"; }
    source "$TMP/pver.sh"; echo "VERSION-OK $pversion" ) >"$TMP/pver.out" 2>&1
  rc=$?
}
pver 125 "" $'time="x" level=warning msg="y"\nError: crun: cannot exec: permission denied'
check "BO-7 item 3: podman run fails (125) -> its exit code and podman's message, not \"has Claude Code ''\"" "$TMP/pver.out" eval \
  "(( rc == 1 )) && has '$TMP/pver.out' \"'claude --version' in the new image failed (exit code 125 of podman run) – not used\" \
   && has '$TMP/pver.out' \"podman's message: Error: crun: cannot exec: permission denied\" && ! has '$TMP/pver.out' 'has Claude Code' \
   && ! grep -q '^VERSION-OK' '$TMP/pver.out'"
pver 1 "" ""
check "BO-7 item 3: the command fails without a message -> exit code, '(no message)'" "$TMP/pver.out" eval \
  "(( rc == 1 )) && has '$TMP/pver.out' '(exit code 1 of podman run)' && has '$TMP/pver.out' \"podman's message: (no message)\" && ! has '$TMP/pver.out' 'has Claude Code'"
pver 0 "2.1.399 (Claude Code)" ""
check "BO-7 item 3 control: a run that works with another version -> the version message" "$TMP/pver.out" eval \
  "(( rc == 1 )) && has '$TMP/pver.out' \"has Claude Code '2.1.399 (Claude Code)', the pin is 2.1.400 – not used\" && ! has '$TMP/pver.out' 'failed (exit code'"
pver 0 "2.1.400 (Claude Code)" "a warning on stderr"
check "BO-7 item 3 control: the pinned version -> passes (stderr alone is no failure); argv unchanged" "$TMP/pver.out" eval \
  "(( rc == 0 )) && grep -qx 'VERSION-OK 2.1.400 (Claude Code)' '$TMP/pver.out' \
   && [[ \$(cat '$TMP/pvw/argv') == 'podman run --rm --pull=never --network none --timeout 60 --entrypoint /usr/local/bin/claude $PVID --version' ]]"
check "step7 (FK): claude --version runs only after the mounted-image checks passed" "$S7" eval \
  "l1=\$(lineof '$S7' 'if ! image_facts_ok \"\${plist[@]}\"'); l2=\$(lineof '$S7' 'pversion=\$(in_image --timeout'); \
   l3=\$(lineof '$S7' 'plugin_verify \"\$iid\" \"\$n\"'); [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l2 && l2 < l3 ))"
check "step7 (FK): a failed facts run lists its output line by line (capped)" "$S7" eval \
  "grep -qF 'mapfile -t flines <<< \"\${facts:-(no output)}\"' '$S7' && grep -qF 'mapfile -t off < <(list_capped \"\${flines[@]}\")' '$S7'"
check "setup (FK): an unreadable build-manifest aborts, a missing one is a first build" - eval \
  "extract '$SETUP' last_build_bin | grep -qxF '  [[ -e \$f || -L \$f ]] || return 0' && grep -qxF 'last_build_bin' '$SETUP' \
   && grep -qF 'cannot read the last build record' '$SETUP' && ! grep -qF 'build-manifest\" 2>/dev/null || true)' '$SETUP'"
# BO-12 item 7 (G6 S-opus.3): an existing but empty, truncated or unreadable record is "cannot read"
extract "$SETUP" last_build_bin >"$TMP/lbb.sh"
lbb() {  # lbb OUT KIND – KIND: none|empty|trunc|dir|good|otherver|unreadable
  local f=$TMP/lbb/build-manifest
  rm -rf "$TMP/lbb"; mkdir -p "$TMP/lbb"
  case $2 in
    empty) : >"$f" ;;
    trunc) printf '# claude-box build record – written by claude-box-setup on every build; do not edit\nbuilt: x\n' >"$f" ;;
    dir) mkdir "$f" ;;
    good) printf 'x\nclaude binary: 2.1.332 sha256 %s\n' "$(printf 'e%.0s' {1..64})" >"$f" ;;
    otherver) printf 'x\nclaude binary: 2.1.300 sha256 %s\n' "$(printf 'e%.0s' {1..64})" >"$f" ;;
    unreadable) printf 'x\nclaude binary: 2.1.332 sha256 %s\n' "$(printf 'e%.0s' {1..64})" >"$f"; ln -s nowhere "$TMP/lbb/x"; rm -f "$f"; ln -s "$TMP/lbb/x" "$f" ;;
  esac
  ( set -euo pipefail; abort() { echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
    source "$TMP/lbb.sh"; CONF=$TMP/lbb CLAUDE_VERSION=2.1.332
    last_build_bin; echo "old_bin=$old_bin" ) >"$1" 2>&1
  rc=$?
}
for k in empty trunc dir unreadable; do
  lbb "$TMP/lbb-$k.out" "$k"
  check "build record (BO-12 item 7, S-opus.3): an existing $k record -> 'cannot read' abort with the restore / mv-aside remedy" "$TMP/lbb-$k.out" eval \
    "(( rc == 1 )) && has '$TMP/lbb-$k.out' 'cannot read the last build record' && has '$TMP/lbb-$k.out' 'restore it (backup)' && has '$TMP/lbb-$k.out' 'build-manifest.old'"
done
lbb "$TMP/lbb-none.out" none
check "build record (BO-12 item 7) control: no record -> first build, old_bin empty" "$TMP/lbb-none.out" eval "(( rc == 0 )) && grep -qx 'old_bin=' '$TMP/lbb-none.out'"
lbb "$TMP/lbb-good.out" good
check "build record (BO-12 item 7) control: a record for this version -> its sha256" "$TMP/lbb-good.out" eval "(( rc == 0 )) && grep -qx \"old_bin=\$(printf 'e%.0s' {1..64})\" '$TMP/lbb-good.out'"
lbb "$TMP/lbb-ov.out" otherver
check "build record (BO-12 item 7) control: a complete record of another version (pin bump) -> old_bin empty, no abort" "$TMP/lbb-ov.out" eval "(( rc == 0 )) && grep -qx 'old_bin=' '$TMP/lbb-ov.out'"
check "step7: verify runs /bin/bash by absolute path" "$S7" grep -qF '"$1" /bin/bash "/opt/$2/.plugin" verify' "$S7"
check "step7: base binary checked before the project loop" "$S7" eval \
  "l1=\$(lineof '$S7' 'bbin=\$(sed -n'); l2=\$(lineof '$S7' 'for proj in \"\${PROJECTS[@]}\"; do'); [[ -n \$l1 && -n \$l2 ]] && (( l1 < l2 ))"
check "step7: --plugins-only compares the base image's pins label (BO-9: through image_pins, defined before the device-only check)" "$S7" eval \
  "grep -qF 'bpins=\$(image_pins \"\$IMAGE\")' '$S7' && grep -qF 'run setup without --plugins-only' '$S7' \
   && grep -qF '{{index .Labels \"claude-box.pins\"}}' <(extract '$SETUP' image_pins)"
# BO-7 item 2: the base-inputs label – computed once from the base context (every mode), passed to the
# base build and to every plugin final build, read back from both before they go live; --plugins-only
# compares it with the live base image's label
bi_wiring() {
  local l0 l1 l2 l3 l4
  l0=$(lineof "$SETUP" 'base_inputs=$(base_inputs_hash "$ctx") || abort')
  l1=$(lineof "$SETUP" 'if (( ! plugins_only )); then   # (not indented: unchanged base build)')
  l2=$(lineof "$SETUP" '--build-arg INSTALL_SH_SHA256="$INSTALL_SH_SHA256" --build-arg BASE_INPUTS="$base_inputs" -t "$IMAGE:new" "$ctx"')
  l3=$(lineof "$SETUP" 'nbi=$(image_base_inputs "$IMAGE:new") || nbi=""')
  l4=$(lineof "$SETUP" 'as_claude podman tag "$IMAGE:new" "$IMAGE"')
  [[ -n $l0 && -n $l1 && -n $l2 && -n $l3 && -n $l4 ]] && (( l0 < l1 && l1 < l2 && l2 < l3 && l3 < l4 )) \
    && [[ $(grep -c -- '--build-arg BASE_INPUTS="$base_inputs"' "$SETUP") == 2 ]] \
    && grep -qF -- '--build-arg BASE_INPUTS="$base_inputs" \' "$S7" \
    && (( $(lineof "$S7" 'nbi=$(image_base_inputs "$iid") || nbi=""') < $(lineof "$S7" 'facts_iid=$iid') )) \
    && grep -qF 'bbi=$(image_base_inputs "$IMAGE") || bbi=""' "$S7" && grep -qF '[[ $bbi == "$base_inputs" ]] \' "$S7" \
    && grep -qF 'was built from other input files than this script' "$S7" \
    && [[ $(grep -c '{{index .Labels "claude-box.base-inputs"}}' "$SETUP") == 1 ]]
}
check "step7 (BO-7 item 2): base-inputs label computed once, built into the base and every plugin final image, read back, compared by --plugins-only" - bi_wiring
check "step7: abort cleans up by ID (on_exit), success untags sys and bodies" - eval \
  "grep -qF 'exit_hooks+=(on_exit)' '$SETUP' && grep -qxF '  trap on_exit_all EXIT' '$SETUP' && grep -qF 'building_tags=(\"\$pnew\" \"\$pbod\" \"\$psys\") building_ids=()' '$S7' \
   && grep -qF 'building_ids=(\"\$iid\" \"\$bod_id\" \"\$sys_id\")' '$S7' \
   && grep -qF 'as_claude podman untag \"\$psys\" \"\$psys\"' '$S7' && grep -qF 'building_tags=() building_ids=()' '$S7' \
   && ! grep -qE 'rmi (-f|--force)' '$SETUP' && [[ \$(grep -c 'podman rmi \"' '$SETUP') == 1 ]] \
   && grep -qF 'err=\$(cleanup_podman rmi \"\$id\" 2>&1 >/dev/null)' '$SETUP'"
check "step7: unmapped projects leave the download baseline" "$S7" eval \
  "grep -qF 'is no longer mapped' '$S7' && grep -qF 'records+=(\"\$PROJECT_MANIFESTS/\$p\")' '$S7' && ! grep -qF 'find \"\$PROJECT_MANIFESTS\"' '$S7'"
check "step7: a failed or killed facts run unmounts the image before the abort" "$S7" eval \
  "l1=\$(lineof '$S7' 'cleanup_podman unshare podman image unmount \"\$iid\" >/dev/null 2>&1 || true'); \
   l2=\$(lineof '$S7' 'the checks on the mounted image \$pnew were interrupted, failed or timed out'); l0=\$(lineof '$S7' 'facts=\$(as_claude timeout'); \
   [[ -n \$l0 && -n \$l1 && -n \$l2 ]] && (( l0 < l1 && l1 < l2 ))"
check "step7: the input hash is a checked function" "$S7" grep -qF 'phash=$(plugin_input_hash "$pbuild" "$pins_str") || abort' "$S7"
# box-entry: rm and find by absolute path, PATH untouched
awk '/^cat > "\$ctx\/box-entry" <<.EOF.$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' "$SETUP" >"$TMP/box-entry"
check "box-entry: rm/find by absolute path, PATH not changed, exec \"\$@\" kept" "$TMP/box-entry" eval \
  "[[ -s '$TMP/box-entry' ]] && ! grep -vE '^[[:space:]]*#' '$TMP/box-entry' | grep -qE '(^|[;&|] *|then |-exec )(rm|find) ' \
   && ! grep -q 'PATH=' '$TMP/box-entry' && grep -qx 'exec \"\$@\"' '$TMP/box-entry'"
# start: the last line of the podman run is the image by ID and claude by absolute path (then only
# the exit-code capture, W8: '&& session_rc=0 || session_rc=$?')
awk '/^as_claude podman run --rm -it / { on = 1 } on { print } on && !/\\$/ { exit }' "$START" >"$TMP/run"
want_run_end='  "$image_id" /usr/local/bin/claude && session_rc=0 || session_rc=$?'
check "start: podman run ends in \"\$image_id\" /usr/local/bin/claude" "$TMP/run" eval \
  '[[ -s $TMP/run && $(tail -1 "$TMP/run") == "$want_run_end" ]]'
check "start: no session run of bare 'claude'" - eval "! grep -qE '\"\\\$image_id\" claude( |\$)' '$START'"

# ---- 10. T7b: start picks the project's verified plugin image (project_image_entry, plugin_image_use)
# root_policy is stubbed (the test cannot create root-owned files): RP_BAD names the one path that fails it
extract "$START" project_image_entry >"$TMP/pie.sh"
[[ -s $TMP/pie.sh ]] || { echo "FAIL extract: not found: start:project_image_entry"; exit 1; }
PIE=$TMP/pie; mkdir -p "$PIE"
ID1=$(printf 'a%.0s' {1..64}) ID2=$(printf 'b%.0s' {1..64})
pie() {  # pie PROJECT – runs project_image_entry in a subshell; prints "id=<proj_iid>" or the abort text, sets rc
  local out
  out=$( PROJECT_IMAGES=$PIE/images PROJECT_PLUGINS=$PIE/plugins PROJECT_MANIFESTS=$PIE/man PLUGIN_DIR=$PIE/pd
         eval "$(var "$START" PLUGIN_IMAGE_PREFIX)"; eval "$(var "$START" WORK_ROOT)"; eval "$(var "$START" REVIEWED_ROOT)"
         abort() { echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
         root_policy() { [[ $2 != "${RP_BAD-}" ]] && { [[ $1 == f && -f $2 ]] || [[ $1 == d && -d $2 ]]; }; }
         source "$TMP/pie.sh"; project_image_entry "$1"; echo "id=$proj_iid" ) 2>&1
  rc=$?; printf '%s\n' "$out" >"$PIE/out"
}
# psha NAME – sha256 of the plugin file $PIE/pd/NAME.plugin, created (one line) if missing
psha() {
  mkdir -p "$PIE/pd"; [[ -e $PIE/pd/$1.plugin ]] || printf '# @name %s\n' "$1" >"$PIE/pd/$1.plugin"
  sha256sum < "$PIE/pd/$1.plugin" | cut -d' ' -f1
}
# rec PROJECT ID PLUGIN … – a build record as setup's step 7 writes it (header, image line, the
# plugin lines in build order with each plugin file's sha256, other lines between them)
rec() {
  local p=$1 i=$2 n; shift 2; mkdir -p "$PIE/man"
  { echo "# claude-box plugin image record – written by claude-box-setup; do not edit"
    echo "built: 2026-12-22T00:00:00Z"; echo "project: $p"
    echo "image: $i (localhost/claude-box-p-0123456789ab:$p)"
    echo "pins: debian@sha256:x claude 2.1.332"; echo "bodies: $ID1"; echo "sys: $ID2"
    for n in "$@"; do echo "plugin: $n 1.0 sha256 $(psha "$n")"; echo "size: $n 42"; echo "download: $n 1.0 $ID2  https://x/$n"; done
  } >"$PIE/man/$p"
}
# aborted PIECE – rc 1, the abort text has PIECE, and no ID was set
aborted() { (( rc == 1 )) && grep -qF -- "$1" "$PIE/out" && ! grep -q '^id=' "$PIE/out"; }
rm -f "$PIE/images" "$PIE/plugins"; RP_BAD=""
pie snapdevice
check "T7b: no files, project -> base image" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
pie ""
check "T7b: no project -> base image" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
printf '# Generated\nother: %s\nsnapdevice: %s' "$ID1" "$ID2" >"$PIE/images"   # last line without newline
printf 'other: hello\nsnapdevice: esp-idf\n' >"$PIE/plugins"
rec other "$ID1" hello; rec snapdevice "$ID2" esp-idf
pie snapdevice
check "T7b: mapped project gets its ID (last line without newline)" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID2' '$PIE/out'"
pie other
check "T7b: the other project gets its own ID" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
pie unmapped
check "T7b: a project in neither file -> base image" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
pie snap
check "T7b: no prefix match (snap vs snapdevice)" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
pie 'snapdevic.'
check "T7b: the name is not a regex (snapdevic. does not match snapdevice)" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
printf 'other: %s\n' "$ID1" >"$PIE/images"
pie snapdevice
check "T7b: mapped but no verified image -> abort, no fallback" "$PIE/out" aborted 'is mapped to plugins'
printf '# snapdevice: esp-idf\n\n   \n\t# x\nother: hello\n' >"$PIE/plugins"
pie snapdevice
check "T7b: comment and blank lines in the mapping do not map" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
printf 'snapdevice: %s\nsnapdevice: %s\n' "$ID1" "$ID2" >"$PIE/images"; printf 'snapdevice: esp-idf\n' >"$PIE/plugins"
pie snapdevice
check "T7b: two entries for the project in project-images -> abort (setup would keep the last)" "$PIE/out" aborted 'has two entries'
printf 'snapdevice: %s\nother: %s\nother: %s\n' "$ID1" "$ID1" "$ID2" >"$PIE/images"
rec snapdevice "$ID1" esp-idf
pie snapdevice
check "T7b: two entries of ANOTHER project do not block this one" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
printf 'snapdevice: %s \nsnapdevice: %s\n' "$ID1" "${ID2:0:63}" >"$PIE/images"
pie snapdevice
check "T7b: malformed entries (trailing space, short ID) are not used -> abort" "$PIE/out" aborted 'no verified image'
# the mapping: every non-comment line must be setup's exact form (re_map), one line per project
rm -f "$PIE/images"
n=0
for l in '  snapdevice: esp-idf' $'\tsnapdevice: esp-idf' 'snapdevice : esp-idf' 'snapdevice:  esp-idf' 'snapdevice: esp-idf ' \
         $'snapdevice:\tesp-idf' $'snapdevice: esp-idf\r' 'snapdevice:' 'snap..device: esp-idf' 'snapdevice: Esp-idf' \
         "$(printf 'p%.0s' {1..65}): hello"; do
  n=$((n + 1)); printf 'other: hello\n%s\n' "$l" >"$PIE/plugins"
  pie snapdevice
  check "T7b: malformed mapping line $n (${l@Q}) -> abort" "$PIE/out" aborted 'plugins line 2 is malformed'
done
printf '%s: hello\n' "$(printf 'p%.0s' {1..64})" >"$PIE/plugins"
pie snapdevice
check "T7b: a 64-character project name is valid" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=' '$PIE/out'"
printf 'snapdevice: esp-idf\nother: hello\nsnapdevice: hello\n' >"$PIE/plugins"
pie snapdevice
check "T7b: a project with two mapping lines -> abort" "$PIE/out" aborted 'line 3 is malformed'
printf 'other: hello\nother: esp-idf\n' >"$PIE/plugins"
pie snapdevice
check "T7b: a duplicate line of ANOTHER project aborts too (setup rejects the file)" "$PIE/out" aborted 'line 2 is malformed'
printf 'snapdevice:\tesp-idf\n' >"$PIE/plugins"; printf 'snapdevice: %s\n' "$ID1" >"$PIE/images"
pie snapdevice
check "T7b: a tab after the colon aborts even with an image entry" "$PIE/out" aborted 'line 1 is malformed'
# an entry without a mapping line (unmapped by hand, setup not re-run)
printf 'other: hello\n' >"$PIE/plugins"
pie snapdevice
check "T7b: entry present, mapping line removed -> abort" "$PIE/out" aborted 'but no line in'
rm -f "$PIE/plugins"
pie snapdevice
check "T7b: entry present, project-plugins missing -> abort" "$PIE/out" aborted 'does not exist'
check "T7b (BO-7 item 1, BO-6 F.3): project-plugins missing -> leads with the missing file, put it back; no --plugins-only advice" "$PIE/out" eval \
  "aborted \"has a verified image in $PIE/images, but $PIE/plugins does not exist\" && [[ \$(head -1 '$PIE/out') == *'does not exist' ]] \
   && has '$PIE/out' 'put it back from your reviewed' && has '$PIE/out' 'unmaps nothing' && has '$PIE/out' 'unmap-all' && has '$PIE/out' 'unmaps every project' \
   && ! has '$PIE/out' 'plugins-only' && ! has '$PIE/out' 'it drops the entry' && ! has '$PIE/out' 'but no line in'"
# root_policy: each existing file is checked, whatever the other holds
printf 'snapdevice: %s\n' "$ID2" >"$PIE/images"; printf 'snapdevice: esp-idf\n' >"$PIE/plugins"; RP_BAD=$PIE/images
pie snapdevice
check "T7b: project-images failing root_policy -> abort" "$PIE/out" aborted 'images is not readable by you, or not a root-owned file'
RP_BAD=$PIE/plugins
pie snapdevice
check "T7b: entry present, project-plugins failing root_policy -> abort" "$PIE/out" aborted 'plugins is not readable by you, or not a root-owned file'
rm -f "$PIE/images"
pie snapdevice
check "T7b: project-plugins failing root_policy (no images file) -> abort" "$PIE/out" aborted 'plugins is not readable by you, or not a root-owned file'
RP_BAD=""
# the build record (project-manifests/<p>): its image must be the entry's ID, its plugin lines the
# mapping line now, in order – else abort (G1 S-opus.2: a changed line used to run the old image)
printf 'snapdevice: %s\n' "$ID1" >"$PIE/images"; printf 'snapdevice: esp-idf hello\n' >"$PIE/plugins"
rec snapdevice "$ID1" esp-idf hello
pie snapdevice
check "T7b: record matches the entry and the mapping line (two plugins) -> its ID" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
printf 'snapdevice: esp-idf\n' >"$PIE/plugins"
pie snapdevice
check "T7b: a plugin removed from the line since the build -> abort" "$PIE/out" aborted 'the mapping changed since its plugin image'
printf 'snapdevice: esp-idf nosuchplugin\n' >"$PIE/plugins"; rec snapdevice "$ID1" esp-idf
pie snapdevice
check "T7b: a plugin added to the line (setup aborted before go-live) -> abort" "$PIE/out" aborted 'the mapping changed since its plugin image'
printf 'snapdevice: hello esp-idf\n' >"$PIE/plugins"; rec snapdevice "$ID1" esp-idf hello
pie snapdevice
check "T7b: the plugin order changed (= build order) -> abort" "$PIE/out" aborted 'the mapping changed since its plugin image'
printf 'snapdevice: esp-idf\n' >"$PIE/plugins"; rec snapdevice "$ID1" esp-idf-x
pie snapdevice
check "T7b: a record plugin whose name only starts like the line's -> abort" "$PIE/out" aborted 'the mapping changed since its plugin image'
rec snapdevice "$ID1"
pie snapdevice
check "T7b: a record without plugin lines -> abort" "$PIE/out" aborted 'the mapping changed since its plugin image'
rec snapdevice "$ID2" esp-idf
pie snapdevice
check "T7b: the record names another image than the entry -> abort" "$PIE/out" aborted "names image ${ID2:0:12}"
{ echo "image: $ID1 (localhost/claude-box-p-0123456789ab:snapdevice)"; echo "image: $ID2 (x:y)"; echo "plugin: esp-idf 1 sha256 $(psha esp-idf)"; } >"$PIE/man/snapdevice"
pie snapdevice
check "T7b: the first image line of the record counts (as setup's manifest_image, grep -m1)" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
rm -f "$PIE/man/snapdevice"
pie snapdevice
check "T7b: entry present, build record missing -> abort" "$PIE/out" aborted 'its build record'
rec snapdevice "$ID1" esp-idf; RP_BAD=$PIE/man/snapdevice
pie snapdevice
check "T7b: build record failing root_policy -> abort" "$PIE/out" aborted 'its build record'
RP_BAD=$PIE/man
pie snapdevice
check "T7b: project-manifests folder failing root_policy -> abort" "$PIE/out" aborted 'its build record'
RP_BAD=""
pie snapdevice
check "T7b: control: the same record passes once root_policy does" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
# the plugin files (G1-RT2 S-opus.1): each must still exist, pass root_policy and have the record's
# sha256 – a file root deleted or edited stops the old image
# pf_abort NAME – the abort names the causes and every remedy as setup requires it (the mode fix
# incl. the folder, 755 as setup's 'install -d -m 755', inspected first and guarded against a planted
# symlink/hardlink, folder fixed before the file is checked; wait for a running setup; unmapping a
# removed plugin in the mapping file). The reinstall line: pf_reinst (a recorded sha256) or
# pf_nosha (none) – one of the two always follows.
pf_abort() {
  aborted "plugin file $1 is unreadable, removed or changed since its image was built" \
    && grep -qF "Unreadable / wrong mode – inspect first: ls -ld -- $PIE/pd $PIE/pd/$1.plugin" "$PIE/out" \
    && grep -qF "if either is a symlink or not root's: move it aside – nothing is deleted (the folder: every plugin file in it then needs" "$PIE/out" \
    && grep -qF "reinstalling): d=\$(sudo mktemp -d /root/claude-box-aside.XXXXXX) && sudo mv -- <it> \"\$d/\" && echo \"moved to: \$d\"   then reinstall" "$PIE/out" \
    && ! grep -qF "rm -r" "$PIE/out" \
    && grep -qF "[ -d $PIE/pd ] && [ ! -L $PIE/pd ] && [ \"\$(stat -c %u -- $PIE/pd)\" = 0 ] && sudo chmod 755 $PIE/pd && sudo chown -h root:root $PIE/pd && [ -f $PIE/pd/$1.plugin ] && [ ! -L $PIE/pd/$1.plugin ] && [ \"\$(stat -c %u:%h -- $PIE/pd/$1.plugin)\" = 0:1 ] && sudo chown -h root:root $PIE/pd/$1.plugin && sudo chmod 644 $PIE/pd/$1.plugin || echo 'not (fully) changed – the current state:'; ls -ld -- $PIE/pd $PIE/pd/$1.plugin" "$PIE/out" \
    && ! grep -qF "see ls -ld above" "$PIE/out" \
    && ! grep -qF "sudo chown root:root $PIE/pd $PIE/pd/$1.plugin" "$PIE/out" \
    && grep -qF "If claude-box-setup is running right now" "$PIE/out" \
    && [[ $(grep -cxF "    paste into bash (or zsh) – not fish or sh" "$PIE/out") == 1 ]] \
    && (( $(grep -nxF "    paste into bash (or zsh) – not fish or sh" "$PIE/out" | cut -d: -f1) < $(grep -nF 'd=$(sudo mktemp -d' "$PIE/out" | head -1 | cut -d: -f1) )) \
    && grep -qF "wait for it to end, then retry" "$PIE/out" \
    && grep -qF "Removed on purpose: delete '$1' from the line 'snapdevice: …' in $PIE/plugins" "$PIE/out" \
    && grep -qF "owner root, writable by nobody else, readable by you (installed with mode 644);" "$PIE/out" \
    && grep -qF "(setup creates it with mode 755)" "$PIE/out" && ! grep -qF "Needed, as setup installs them" "$PIE/out" \
    && ! grep -qF ": sudo install -m 644 plugins/$1.plugin" "$PIE/out"
}
# pf_reinst NAME – the reinstall line names the reviewed copy (never the work folder) and checks the
# recorded sha256 (the record's, for NAME) before install; the install part is setup's documented one
pf_reinst() {
  local sha; sha=$(grep -m1 "^plugin: $1 " "$PIE/man/snapdevice" | sed -n 's/.* sha256 \([0-9a-f]\{64\}\)$/\1/p')
  pf_abort "$1" && [[ -n $sha ]] \
    && grep -qF "from your REVIEWED copy – in its folder /srv/claude-reviewed/<repo>" "$PIE/out" \
    && grep -qF "never in /srv/claude-work/…, which the sandbox can write" "$PIE/out" \
    && grep -qxF "    { [ -e $PIE/pd ] || [ -L $PIE/pd ] || sudo mkdir -m 755 -- $PIE/pd; } && [ -d $PIE/pd ] && [ ! -L $PIE/pd ] && [ \"\$(stat -c %u -- $PIE/pd)\" = 0 ] && sudo chmod 755 $PIE/pd && sudo chown -h root:root $PIE/pd && t=\$(sudo mktemp /root/claude-box-reinstall.XXXXXX) && { [ -f plugins/$1.plugin ] && [ ! -L plugins/$1.plugin ] && timeout 10 head -c 1048576 -- plugins/$1.plugin | sudo sh -c 'cat >\"\$1\" && chmod 644 \"\$1\"' sh \"\$t\" && echo \"$sha  \$t\" | sudo sha256sum -c - && sudo mv -f -T -- \"\$t\" $PIE/pd/$1.plugin || { sudo rm -f -- \"\$t\"; false; }; } || echo 'not installed – the current state:'; ls -ld -- $PIE/pd $PIE/pd/$1.plugin" "$PIE/out" \
    && grep -qF "YOUR shell reads the file and root writes it into a root-only temp file in" "$PIE/out" \
    && grep -qF "/root (root never opens your path), and moves that copy into" "$PIE/out" \
    && grep -qF "the folder only if ITS sha256 matches (else removes it); then it lists the current state:" "$PIE/out" \
    && [[ $(grep -cF "| sudo sh -c 'cat >" "$PIE/out") == 1 ]] && ! grep -qF "sudo sh -c '[ -f" "$PIE/out" && ! grep -qF 'sudo install' "$PIE/out" \
    && grep -qF "(the source must be a regular file, no symlink; at most 1 MiB of it is copied)" "$PIE/out" \
    && grep -qxF "    interrupted (Ctrl-C at a prompt)? a root-only copy may be left: sudo sh -c 'ls -l /root/claude-box-reinstall.*'   remove: sudo sh -c 'rm -f /root/claude-box-reinstall.*'" "$PIE/out" \
    && grep -qxF "    'not installed' because your reviewed copy has moved past this version? find the commit whose file has this sha256 and run the line from a checkout of it: README, 'Installing a plugin file' (G6 D-opus.5)" "$PIE/out" \
    && grep -qF "**Installing a plugin file:**" "$HERE/../README.md" && grep -qF 'git log --format=%h -- plugins/<name>.plugin' "$HERE/../README.md" \
    && grep -qF 'wt=$(mktemp -d) && git worktree add "$wt/old" <commit>' "$HERE/../README.md" && ! grep -qF 'git worktree add /tmp/old' "$HERE/../README.md"
}
# pf_nosha NAME – no recorded sha256: no install line at all (it could not check), the record is
# called unusable, a reviewed version and --plugins-only are named
pf_nosha() {
  pf_abort "$1" \
    && grep -qF "Removed by mistake: the record has no usable sha256 for '$1'" "$PIE/out" \
    && grep -qF "install a reviewed version (from /srv/claude-reviewed/<repo>, never /srv/claude-work/…;" "$PIE/out" \
    && grep -qF "a missing folder first: sudo mkdir -m 755 -- $PIE/pd), then: sudo claude-box-setup --plugins-only" "$PIE/out" \
    && ! grep -qF 'sudo install' "$PIE/out" && ! grep -qF 'sha256sum -c' "$PIE/out"
}
check "T7b: the plugin-file abort's install command is setup's documented one" "$SETUP" \
  grep -qF '#    sudo install -m 644 plugins/<name>.plugin /etc/claude-box/plugins/' "$SETUP"
# setup's project-plugins template (written once, on first install): the install hint is absolute and
# names the reviewed copy (D-24/D-34: was relative 'plugins/<name>.plugin'); rendered for real
awk '/^  cat > "\$PROJECT_PLUGINS" <<EOF$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' "$SETUP" >"$TMP/tmpl.raw"
tmpl=$( eval "$(var "$SETUP" REVIEWED_ROOT)"; eval "$(var "$SETUP" WORK_ROOT)"; CONF=/etc/claude-box; eval "$(var "$SETUP" PLUGIN_DIR)"
        eval "cat <<EOF
$(cat "$TMP/tmpl.raw")
EOF" )
check "T7b: project-plugins template: absolute install line from the reviewed copy, no other expansion" - eval \
  '[[ -s $TMP/tmpl.raw && $(grep -o "[\$][A-Z_]*" "$TMP/tmpl.raw" | sort -u | tr "\n" " ") == "\$PLUGIN_DIR \$REVIEWED_ROOT \$WORK_ROOT " ]] \
     && ! grep -qF "\`" "$TMP/tmpl.raw" \
     && grep -qxF "#   sudo install -m 644 /srv/claude-reviewed/claude-box/plugins/<name>.plugin /etc/claude-box/plugins/" <<<"$tmpl" \
     && grep -qF "(never from /srv/claude-work/…, which the sandbox can write)" <<<"$tmpl"'
check "T7b: setup's missing-plugin-folder abort names the mkdir and reinstall remedy" "$SETUP" \
  grep -qF '"missing: sudo mkdir -m 755 -- $PLUGIN_DIR   then install the plugin files from your reviewed copy"' "$SETUP"
check "T7b: start's REVIEWED_ROOT and WORK_ROOT are setup's" - eval \
  '[[ $(var "$START" REVIEWED_ROOT | cut -d" " -f1) == $(var "$SETUP" REVIEWED_ROOT | cut -d" " -f1) \
      && $(var "$START" WORK_ROOT | cut -d" " -f1) == $(var "$SETUP" WORK_ROOT | cut -d" " -f1) ]]'
check "T7b: the plugin-file abort's folder mode is the one setup creates" "$SETUP" \
  grep -qF 'install -d -m 755 -o root -g root "$PLUGIN_DIR"' "$SETUP"
check "T7b: the plugin-file abort's mapping file is setup's" "$SETUP" \
  grep -qF 'PROJECT_PLUGINS=$CONF/project-plugins' "$SETUP"
check "T7b: the old plugin-file headline is gone" "$START" eval "! grep -qF 'changed or removed since the image was built' '$START'"
rec snapdevice "$ID1" esp-idf; rm -f "$PIE/pd/esp-idf.plugin"
pie snapdevice
check "T7b: a plugin file deleted since the build -> abort" "$PIE/out" pf_reinst esp-idf
rec snapdevice "$ID1" esp-idf; echo '# edited' >>"$PIE/pd/esp-idf.plugin"
pie snapdevice
check "T7b: a plugin file edited since the build -> abort" "$PIE/out" pf_reinst esp-idf
RL=$(grep -m1 -F 'sha256sum -c -' "$PIE/out" | sed 's/^    //')   # the printed reinstall line, run below
CLL=$(grep -m1 -F 'a root-only copy may be left: ' "$PIE/out")   # the printed cleanup line, run below (BO-10 F.1)
rm -f "$PIE/pd/esp-idf.plugin"; rec snapdevice "$ID1" esp-idf; RP_BAD=$PIE/pd/esp-idf.plugin
pie snapdevice
check "T7b: a plugin file failing root_policy -> abort" "$PIE/out" pf_reinst esp-idf
RP_BAD=$PIE/pd
pie snapdevice
check "T7b: the plugin folder failing root_policy -> abort" "$PIE/out" pf_reinst esp-idf
RP_BAD=""
pie snapdevice
check "T7b: control: unchanged plugin file, root_policy passes -> its ID" "$PIE/out" eval "(( rc == 0 )) && grep -qx 'id=$ID1' '$PIE/out'"
printf 'snapdevice: esp-idf hello\n' >"$PIE/plugins"; rec snapdevice "$ID1" esp-idf hello; echo '# edited' >>"$PIE/pd/hello.plugin"
pie snapdevice
check "T7b: the second plugin's file edited -> abort naming it" "$PIE/out" eval "pf_reinst hello && ! grep -qF 'plugin file esp-idf' '$PIE/out'"
rm -f "$PIE/pd/hello.plugin"; printf 'snapdevice: esp-idf\n' >"$PIE/plugins"; rec snapdevice "$ID1" esp-idf
sed -i 's/^\(plugin: esp-idf 1.0\) sha256 .*/\1/' "$PIE/man/snapdevice"; rec_nosha=$(grep -c '^plugin: esp-idf 1.0$' "$PIE/man/snapdevice")
pie snapdevice
check "T7b: a record plugin line without sha256 -> abort" "$PIE/out" eval "(( rec_nosha == 1 )) && pf_nosha esp-idf && grep -qF 'record truncated or edited' '$PIE/out'"
# the printed mode fix, run for real (as you, in a scratch folder): sudo runs the command directly,
# except chown (needs root; its -h is checked above), and root's uid 0 in the guard is your uid – a
# planted symlink or hardlink, or a symlinked folder, must leave the target untouched
GL=$(grep -m1 -F '[ -d ' "$PIE/out" | sed 's/^    //')
gfix() {  # gfix DIR FILE – runs the printed line with $PIE/pd -> DIR, $PIE/pd/esp-idf.plugin -> FILE
  local l=${GL//"$PIE/pd/esp-idf.plugin"/$2}; l=${l//"$PIE/pd"/$1}
  l=${l//'" = 0 ]'/'" = '"$EUID"' ]'}; l=${l//'" = 0:1 ]'/'" = '"$EUID"':1 ]'}
  ( sudo() { [[ $1 == chown ]] || "$@"; }; eval "$l" ) 2>&1
}
G=$TMP/guard; mkdir -p "$G/ok" "$G/ext" "$G/hl"
: >"$G/ok/esp-idf.plugin"; chmod 600 "$G/ok/esp-idf.plugin"; chmod 777 "$G/ok"
o=$(gfix "$G/ok" "$G/ok/esp-idf.plugin")
check "T7b: printed mode fix: plain folder 777 + file 600 -> 755 and 644, no 'not changed'" - eval \
  '[[ -n $GL && $(stat -c %a "$G/ok") == 755 && $(stat -c %a "$G/ok/esp-idf.plugin") == 644 && $o != *"not (fully) changed"* \
      && $(grep -c -e " $G/ok\$" -e " $G/ok/esp-idf.plugin\$" <<<"$o") == 2 && $o == *"-rw-r--r--"* ]]'
: >"$G/ext/target"; chmod 600 "$G/ext/target"; mkdir -p "$G/sl"; ln -s "$G/ext/target" "$G/sl/esp-idf.plugin"
o=$(gfix "$G/sl" "$G/sl/esp-idf.plugin")
check "T7b: printed mode fix: the plugin file a symlink -> its target untouched, 'not changed'" - eval \
  '[[ $(stat -c %a "$G/ext/target") == 600 && $o == *"not (fully) changed – the current state:"* ]]'
check "T7b: printed mode fix: after a stop the current state is listed (the symlink itself, after the echo)" - eval \
  '[[ $(grep -n -F "not (fully) changed" <<<"$o" | cut -d: -f1) -lt $(grep -n -F " $G/sl/esp-idf.plugin -> $G/ext/target" <<<"$o" | cut -d: -f1) ]]'
ln "$G/ext/target" "$G/hl/esp-idf.plugin"
o=$(gfix "$G/hl" "$G/hl/esp-idf.plugin")
check "T7b: printed mode fix: the plugin file a hardlink (2 links) -> untouched, 'not changed'" - eval \
  '[[ $(stat -c %a "$G/ext/target") == 600 && $o == *"not (fully) changed"* ]]'
mkdir -p "$G/realdir"; chmod 700 "$G/realdir"; ln -s "$G/realdir" "$G/dirlink"
o=$(gfix "$G/dirlink" "$G/dirlink/esp-idf.plugin")
check "T7b: printed mode fix: the plugin folder a symlink -> its target untouched, 'not changed'" - eval \
  '[[ $(stat -c %a "$G/realdir") == 700 && $o == *"not (fully) changed"* ]]'
# the printed reinstall line, run for real (as you): in a scratch "reviewed copy" folder, sudo runs the
# command directly, $PIE/pd -> a scratch plugin folder, /root/claude-box-reinstall -> $R/root/… (TEST
# ONLY: the temp file's folder; RROOT=missing: none, so mktemp fails); it installs only if the sha256
# OF THE COPY matches. SWAP=sh|sha256sum (BO-9: root's copy is 'sudo sh -c …', was 'sudo install'): the stub swaps the reviewed file for a bad one right before
# the 'install' (the source copy) or the 'sha256sum' (after the copy) – a writer of the cwd (D-opus.6).
# BO-12 item 4 (G6 Bishop B.1): your shell reads the source and pipes it to root's 'sh -c cat', so the
# swap "before the copy" is now at 'sudo mktemp' (the last sudo before your read; at 'sh' the read
# already runs in parallel).
# CALLS: every sudo'd program name, in order.
rinst() {  # rinst REVIEWED PDIR – runs the printed line in REVIEWED with $PIE/pd -> PDIR; sets ro (output), rrc
  local l=${RL//"$PIE/pd"/"$2"}; l=${l//'" = 0 ]'/'" = '"$EUID"' ]'}
  l=${l//\/root\/claude-box-reinstall/"$R/root/claude-box-reinstall"}
  rm -rf -- "$R/root"; [[ ${RROOT:-} == missing ]] || mkdir -m 700 -- "$R/root"; : >"$R/calls"; : >"$R/args"
  # D10=1 (BO-9, D-opus.10 cases): every sudo'd program under 'timeout 20', files capped at 8 MiB
  # (ulimit -f: the old line's endless copy from /dev/zero dies there instead of filling the disk),
  # and the size of every file root removes is logged to $R/rmsizes before the rm
  : >"$R/rmsizes"
  ro=$( cd "$1" && { [[ -z ${D10:-} ]] || ulimit -f 8192; } \
        && sudo() { echo "$1" >>"$R/calls"; echo "$*" >>"$R/args"
                    if [[ ${SWAP:-} == "$1" ]]; then cp -- "$R/bad.plugin" plugins/esp-idf.plugin; fi
                    if [[ $1 == rm ]]; then stat -c %s -- "${@: -1}" >>"$R/rmsizes" 2>/dev/null || true; fi
                    [[ $1 == chown ]] || ${D10:+timeout 20} "$@"; } && eval "$l" 2>&1 ); rrc=$?
}
R=$TMP/reinst; mkdir -p "$R/rev/plugins" "$R/pd1" "$R/pd2" "$R/pd3" "$R/ext"
printf '# @name %s\nbuild: evil\n' esp-idf >"$R/bad.plugin"
printf '# @name %s\n' esp-idf >"$R/rev/plugins/esp-idf.plugin"; chmod 600 "$R/rev/plugins/esp-idf.plugin"
rinst "$R/rev" "$R/pd1"
check "T7b: printed reinstall: the reviewed file matches the record -> installed, mode 644, same bytes" - eval \
  '[[ $RL == *"head -c 1048576 -- plugins/esp-idf.plugin | sudo sh -c "* ]] && (( rrc == 0 )) && [[ -z $(ls -A "$R/root") ]] && [[ -f $R/pd1/esp-idf.plugin && ! -L $R/pd1/esp-idf.plugin \
      && $(stat -c %a "$R/pd1/esp-idf.plugin") == 644 ]] && cmp -s "$R/rev/plugins/esp-idf.plugin" "$R/pd1/esp-idf.plugin"'
check "T7b (BO-12 item 4, G6 Bishop B.1): printed reinstall: no root command gets the source path – root only writes its temp copy" "$R/args" eval \
  '[[ -s $R/args ]] && ! grep -qF plugins/ "$R/args" && grep -qx "sh -c cat >\"\$1\" && chmod 644 \"\$1\" sh $R/root/claude-box-reinstall.*" "$R/args"'
sed -i '1s/^#/!/' "$R/rev/plugins/esp-idf.plugin"   # one byte edited, same length
rinst "$R/rev" "$R/pd2"
check "T7b: printed reinstall: a one-byte-edited reviewed file -> non-zero exit, nothing installed, temp copy removed" - eval \
  '(( rrc != 0 )) && [[ -z $(ls -A "$R/pd2") && -z $(ls -A "$R/root") && $ro == *FAILED* && $ro == *"not installed – the current state:"* ]]'
sed -i '1s/^!/#/' "$R/rev/plugins/esp-idf.plugin"
# D-opus.6: the reviewed file swapped for a bad one between check and install (Gibbs check: 13/50 bad
# installs with the old check-the-source line) – here deterministic, right before root's copy, and
# right after it: the installed file is never the bad one
cp -- "$R/rev/plugins/esp-idf.plugin" "$R/good.plugin"; mkdir -p "$R/pd7" "$R/pd8"
SWAP=mktemp rinst "$R/rev" "$R/pd7"; cp -- "$R/good.plugin" "$R/rev/plugins/esp-idf.plugin"
check "T7b: printed reinstall: source swapped right before root's copy -> nothing installed, temp copy removed (D-opus.6)" - eval \
  '(( rrc != 0 )) && [[ -z $(ls -A "$R/pd7") && -z $(ls -A "$R/root") && $ro == *"not installed – the current state:"* ]] && grep -qx mktemp "$R/calls"'
SWAP=sha256sum rinst "$R/rev" "$R/pd8"; cp -- "$R/good.plugin" "$R/rev/plugins/esp-idf.plugin"
check "T7b: printed reinstall: source swapped after root's copy -> the checked copy installed (644, the good bytes), temp gone (D-opus.6)" - eval \
  '(( rrc == 0 )) && [[ $(stat -c %a "$R/pd8/esp-idf.plugin") == 644 && -z $(ls -A "$R/root") ]] && cmp -s "$R/good.plugin" "$R/pd8/esp-idf.plugin" \
      && grep -qx sha256sum "$R/calls"'
mkdir -p "$R/pd9"; RROOT=missing rinst "$R/rev" "$R/pd9"
check "T7b: printed reinstall: the root temp file cannot be created -> nothing copied or installed" - eval \
  '(( rrc != 0 )) && [[ -z $(ls -A "$R/pd9") && $ro == *"not installed – the current state:"* ]] && ! grep -qxE "sh|install|sha256sum|mv" "$R/calls"'
mkdir -p "$R/pd10/esp-idf.plugin" "$R/extdir" "$R/pd11"; ln -s "$R/extdir" "$R/pd11/esp-idf.plugin"
rinst "$R/rev" "$R/pd10"; o10=$ro   # (the line's rc is the final ls's: 0 here, the folder exists)
rinst "$R/rev" "$R/pd11"
check "T7b: printed reinstall: a folder at the file's name -> nothing moved into it, not installed, temp copy removed (mv -T)" - eval \
  '[[ -z $(ls -A "$R/pd10/esp-idf.plugin") && -z $(ls -A "$R/root") && $o10 == *"not installed – the current state:"* ]]'
check "T7b: printed reinstall: a symlink to a folder at the file's name -> the symlink replaced, nothing moved into its target (mv -T)" - eval \
  '(( rrc == 0 )) && [[ -z $(ls -A "$R/extdir") && -f $R/pd11/esp-idf.plugin && ! -L $R/pd11/esp-idf.plugin && -z $(ls -A "$R/root") ]] \
      && cmp -s "$R/good.plugin" "$R/pd11/esp-idf.plugin"'

printf 'outside\n' >"$R/ext/target"; chmod 600 "$R/ext/target"; ln -s "$R/ext/target" "$R/pd3/esp-idf.plugin"
rinst "$R/rev" "$R/pd3"
check "T7b: printed reinstall: the target a symlink to an outside file -> outside file unchanged, symlink replaced" - eval \
  '(( rrc == 0 )) && [[ $(cat "$R/ext/target") == outside && $(stat -c %a "$R/ext/target") == 600 \
      && -f $R/pd3/esp-idf.plugin && ! -L $R/pd3/esp-idf.plugin && $(stat -c %a "$R/pd3/esp-idf.plugin") == 644 ]] \
      && cmp -s "$R/rev/plugins/esp-idf.plugin" "$R/pd3/esp-idf.plugin"'
# G5-RT2 D-opus.10 (BO-9): the source a symlink to /dev/zero, a FIFO, a symlink to a good file, or
# larger than the 1 MiB cap: root copies nothing (or at most 1 MiB), the line fails fast, nothing
# is installed, no temp copy is left. (The old 'sudo install' line copied /dev/zero without end –
# here it dies at the 8 MiB ulimit, a removed temp copy > 1 MiB – and hung on a FIFO until the
# 20 s stub timeout: both FAIL below.)
d10() {  # d10 KIND PDIR – the reviewed source replaced by KIND; sets ro, rrc, rt (seconds), big (largest removed temp copy)
  rm -f -- "$R/rev/plugins/esp-idf.plugin"
  case $1 in
    zero) ln -s /dev/zero "$R/rev/plugins/esp-idf.plugin" ;;
    fifo) mkfifo "$R/rev/plugins/esp-idf.plugin" ;;
    goodlink) ln -s "$R/good.plugin" "$R/rev/plugins/esp-idf.plugin" ;;
    huge) { cat "$R/good.plugin"; head -c 2097152 /dev/zero; } >"$R/rev/plugins/esp-idf.plugin" ;;
    none) cp -- "$R/good.plugin" "$R/rev/plugins/esp-idf.plugin" ;;
  esac
  mkdir -p "$2"; local t0=$SECONDS
  D10=1 rinst "$R/rev" "$2"; rt=$((SECONDS - t0))
  big=$(sort -n "$R/rmsizes" | tail -1); big=${big:-0}
  rm -f -- "$R/rev/plugins/esp-idf.plugin"; cp -- "$R/good.plugin" "$R/rev/plugins/esp-idf.plugin"
}
for k in zero fifo goodlink huge; do
  d10 "$k" "$R/pd-d10-$k"
  check "T7b (D-opus.10): printed reinstall: source $k -> fails fast (<10 s), nothing installed, no temp copy left, at most 1 MiB copied" - eval \
    '(( rrc != 124 && rt < 10 && big <= 1048576 )) && [[ -z $(ls -A "$R/pd-d10-'"$k"'") && -z $(ls -A "$R/root") && $ro == *"not installed – the current state:"* ]]'
done
d10 none "$R/pd-d10-ctl"
check "T7b (D-opus.10) control: the same harness with the good regular file -> installed (644, same bytes)" - eval \
  '(( rrc == 0 )) && [[ $(stat -c %a "$R/pd-d10-ctl/esp-idf.plugin") == 644 && -z $(ls -A "$R/root") ]] && cmp -s "$R/good.plugin" "$R/pd-d10-ctl/esp-idf.plugin"'
# BO-10 F.1: the printed cleanup line, run for real (as you, in a fresh bash as pasted). /root ->
# $CR (TEST ONLY), mode 000 while YOUR shell runs (you cannot list /root) and 700 only while the
# 'sudo' stub runs its command (root can). A glob your shell expands finds nothing there, so the
# old 'sudo ls -l /root/…*' / 'sudo rm -f /root/…*' got the literal name: ls "No such file", rm -f
# removed nothing. The printed form must let ROOT expand it ('sudo sh -c …'). The second check runs
# the old form in the same harness: it must remove nothing (the harness can tell them apart).
CR=$TMP/croot/root; mkdir -p "$CR"
crun() {  # crun CMD – runs CMD (/root -> $CR) in a fresh bash with $CR unreadable; sets co, crc, cleft (files left)
  local l=${1//\/root\/claude-box-reinstall/"$CR/claude-box-reinstall"}
  chmod 700 "$CR"; rm -f -- "$CR"/*; : >"$CR/claude-box-reinstall.Ab12Cd"; chmod 600 "$CR/claude-box-reinstall.Ab12Cd"; chmod 000 "$CR"
  co=$( CR=$CR bash --norc --noprofile -c 'sudo() { chmod 700 "$CR"; "$@"; local r=$?; chmod 000 "$CR"; return $r; }; eval "$1"' _ "$l" 2>&1 ); crc=$?
  chmod 700 "$CR"; cleft=$(ls -A "$CR" | wc -l)
}
cl_ls=${CLL#*a root-only copy may be left: }; cl_ls=${cl_ls%%   remove: *}; cl_rm=${CLL##*   remove: }
( chmod 000 "$CR"; ls -- "$CR" >/dev/null 2>&1 ); cr_unreadable=$?; chmod 700 "$CR"
crun "$cl_ls"; cls_o=$co cls_rc=$crc
crun "$cl_rm"
check "T7b (BO-10 F.1): printed cleanup line, /root unreadable to you: its ls lists the root-only copy, its rm removes it" - eval \
  '(( cr_unreadable != 0 && cls_rc == 0 && crc == 0 && cleft == 0 )) && [[ $cls_o == *"$CR/claude-box-reinstall.Ab12Cd"* && $cl_ls == "sudo "* && $cl_rm == "sudo "* ]]'
crun 'sudo rm -f /root/claude-box-reinstall.*'; old_left=$cleft
crun 'sudo ls -l /root/claude-box-reinstall.*'
check "T7b (BO-10 F.1) harness: the old form (glob expanded by your shell) lists and removes nothing here" - eval \
  '(( old_left == 1 && crc != 0 )) && [[ $co != *"claude-box-reinstall.Ab12Cd"* ]]'
# the folder first (G2 Franks.1/D-sonnet.1 – no loop through root_policy; S-sonnet.3 – a missing folder)
rinst "$R/rev" "$R/pd4"
check "T7b: printed reinstall: the plugin folder missing -> created 755, file installed 644" - eval \
  '(( rrc == 0 )) && [[ -d $R/pd4 && $(stat -c %a "$R/pd4") == 755 && $(stat -c %a "$R/pd4/esp-idf.plugin") == 644 ]] \
      && cmp -s "$R/rev/plugins/esp-idf.plugin" "$R/pd4/esp-idf.plugin"'
mkdir -p "$R/pd5"; chmod 777 "$R/pd5"
rinst "$R/rev" "$R/pd5"
check "T7b: printed reinstall: the plugin folder 777 -> fixed to 755 before the install" - eval \
  '(( rrc == 0 )) && [[ $(stat -c %a "$R/pd5") == 755 && $(stat -c %a "$R/pd5/esp-idf.plugin") == 644 ]]'
mkdir -p "$R/realpd"; chmod 700 "$R/realpd"; ln -s "$R/realpd" "$R/pd6"
rinst "$R/rev" "$R/pd6"
check "T7b: printed reinstall: the plugin folder a symlink -> nothing installed, target untouched, state listed" - eval \
  '[[ -z $(ls -A "$R/realpd") && $(stat -c %a "$R/realpd") == 700 && $ro == *"not installed – the current state:"* \
      && $ro != *OK* ]]'
# the record's image line as setup's manifest_image reads it (G1-RT2 Bishop 2, S-opus.3, D-opus.3):
# the FIRST 'image: ' line, strict form, tag "$PLUGIN_IMAGE_PREFIX-*:<project>" – plus parity with setup
GOOD="image: $ID1 (localhost/claude-box-p-0123456789ab:snapdevice)"
imgrec() { { printf '%s' "$1"; echo "plugin: esp-idf 1.0 sha256 $(psha esp-idf)"; } >"$PIE/man/snapdevice"; }
noimg() { aborted 'has no valid image line (truncated or edited?)' && grep -qF 'rebuild: sudo claude-box-setup --plugins-only' "$PIE/out" && ! grep -qF 'names image' "$PIE/out"; }
imgrec $'image: deadbeef (x:y)\n'"$GOOD"$'\n'
pie snapdevice
check "T7b: record: a malformed first image line, a valid one after it -> abort" "$PIE/out" noimg
imgrec "image: $ID1 (localhost/other-0123:snapdevice)"$'\n'
pie snapdevice
check "T7b: record: image tag without the plugin prefix -> abort" "$PIE/out" noimg
imgrec "image: $ID1 (localhost/claude-box-p-0123456789ab:other)"$'\n'
pie snapdevice
check "T7b: record: image tag of another project -> abort" "$PIE/out" noimg
: >"$PIE/man/snapdevice"
pie snapdevice
check "T7b: record: empty -> abort" "$PIE/out" noimg
imgrec "$GOOD"$'\r\n'
pie snapdevice
check "T7b: record: CRLF image line -> abort" "$PIE/out" noimg
# parity: start accepts the image line exactly when setup's manifest_image does (same ID)
ncase=0 nbad=0
for c in "$GOOD"$'\n' $'image: deadbeef (x:y)\n'"$GOOD"$'\n' "$GOOD"$'\n'$'image: deadbeef (x:y)\n' \
         "image: $ID1 (localhost/other-0123:snapdevice)"$'\n' "image: $ID1 (localhost/claude-box-p-0123456789ab:other)"$'\n' \
         "$GOOD"$'\r\n' "$GOOD "$'\n' " $GOOD"$'\n' "$GOOD" '' "image:$ID1 (localhost/claude-box-p-01:snapdevice)"$'\n' \
         "image: ${ID1:0:63} (localhost/claude-box-p-01:snapdevice)"$'\n' "image: $ID1 (localhost/claude-box-p-:snapdevice)"$'\n'; do
  ncase=$((ncase + 1)); imgrec "$c"
  m=$( T; manifest_image "$PIE/man/snapdevice" snapdevice ) && ms=ok || ms=no
  pie snapdevice
  if (( rc == 0 )) && grep -qx "id=$ID1" "$PIE/out"; then ss=ok; elif noimg; then ss=no; else ss=other; fi
  [[ $ms == "$ss" && ( $ms == no || ${m%% *} == "$ID1" ) ]] || { nbad=$((nbad + 1)); echo "     parity case $ncase (${c@Q}): setup $ms, start $ss"; }
done
check "T7b: record image line: start accepts exactly what setup's manifest_image accepts ($ncase cases)" - eval "(( ncase == 13 && nbad == 0 ))"
# NUL bytes (R4-NUL, D-14): bash's read drops them, so start once took 'image: …\0' as valid while
# setup's grep saw a binary file. Now both refuse a record with a NUL anywhere (no valid image line).
# The cases are written with printf (a bash string cannot hold NUL); each is checked to hold one.
ncase=0 nbad=0
for c in "$GOOD\\0\\n" "image: $ID1 (localhost/claude-box-p-0123456789ab:snap\\0device)\\n" "\\0$GOOD\\n" "$GOOD\\n#\\0\\n"; do
  ncase=$((ncase + 1))
  { printf "$c"; echo "plugin: esp-idf 1.0 sha256 $(psha esp-idf)"; } >"$PIE/man/snapdevice"
  [[ $(LC_ALL=C tr -cd '\000' <"$PIE/man/snapdevice" | wc -c) -ge 1 ]] || { nbad=$((nbad + 1)); echo "     NUL case $ncase: no NUL written"; }
  m=$( T; manifest_image "$PIE/man/snapdevice" snapdevice ) && ms=ok || ms=no
  pie snapdevice
  if (( rc == 0 )) && grep -qx "id=$ID1" "$PIE/out"; then ss=ok; elif noimg; then ss=no; else ss=other; fi
  [[ $ms == no && $ss == no ]] || { nbad=$((nbad + 1)); echo "     NUL case $ncase (${c@Q}): setup $ms, start $ss"; }
done
check "T7b: record with a NUL byte: setup's manifest_image and start both refuse it ($ncase cases)" - eval "(( ncase == 4 && nbad == 0 ))"
img_re() { grep -oE '=~ \^image:(\\ |[^ ])*' "$1" | sort -u; }
extract "$SETUP" manifest_image >"$TMP/g_mi"; extract "$START" project_image_entry >"$TMP/g_start"
r1=$(img_re "$TMP/g_start") r2=$(img_re "$TMP/g_mi")
check "T7b: start's record image regex and tag rule are setup's manifest_image's" - eval \
  '[[ -n $r1 && $r1 == "$r2" ]] && grep -qF "== \"\$PLUGIN_IMAGE_PREFIX\"-*\":\$proj\"" "$TMP/g_start" && grep -qF "== \"\$PLUGIN_IMAGE_PREFIX\"-*\":\$2\"" "$TMP/g_mi"'
check "T7b: start's PLUGIN_IMAGE_PREFIX and PLUGIN_DIR are setup's" - eval \
  '[[ $(var "$START" PLUGIN_IMAGE_PREFIX | cut -d" " -f1) == $(var "$SETUP" PLUGIN_IMAGE_PREFIX | cut -d" " -f1) ]] \
   && grep -q "^PLUGIN_DIR=\$CONF/plugins " "$START" && grep -q "^PLUGIN_DIR=\$CONF/plugins " "$SETUP"'
# texts (G1-RT2 Bishop 1, S-opus.2, D-opus.1)
rec snapdevice "$ID2" esp-idf
pie snapdevice
check "T7b: record/entry mismatch names a setup run in progress and the retry" "$PIE/out" eval \
  "aborted 'names image ${ID2:0:12}' && grep -qF 'a setup run in progress, or one that stopped in between?' '$PIE/out' \
   && grep -qF 'if setup is running, retry when it ends; else' '$PIE/out'"
rec snapdevice "$ID1" esp-idf; RP_BAD=$PIE/man/snapdevice
pie snapdevice
check "T7b: record root_policy abort names the guarded mode fix (inspect first, folder first, chown -h)" "$PIE/out" eval \
  "aborted 'its build record' && grep -qF 'inspect first: ls -ld -- $PIE/man $PIE/man/snapdevice' '$PIE/out' \
   && grep -qxF \"    [ -d $PIE/man ] && [ ! -L $PIE/man ] && [ \\\"\\\$(stat -c %u -- $PIE/man)\\\" = 0 ] && sudo chmod 755 $PIE/man && sudo chown -h root:root $PIE/man && [ -f $PIE/man/snapdevice ] && [ ! -L $PIE/man/snapdevice ] && [ \\\"\\\$(stat -c %u:%h -- $PIE/man/snapdevice)\\\" = 0:1 ] && sudo chown -h root:root $PIE/man/snapdevice && sudo chmod 644 $PIE/man/snapdevice || echo 'not (fully) changed – the current state:'; ls -ld -- $PIE/man $PIE/man/snapdevice\" '$PIE/out' \
   && ! grep -qF 'sudo chown root:root $PIE/man' '$PIE/out'"
check "T7b: record abort: a symlinked or foreign record/folder is moved aside (mktemp -d in /root), never 'rm -r' (G5 Franks@sonnet.5)" "$PIE/out" eval \
  "grep -qF \"if either is a symlink or not root's: move it aside – nothing is deleted, the folder keeps every other project's record:\" '$PIE/out' \
   && grep -qF '  d=\$(sudo mktemp -d /root/claude-box-aside.XXXXXX) && sudo mv -- <it> \"\$d/\" && echo \"moved to: \$d\"   then: sudo claude-box-setup --plugins-only' '$PIE/out' && ! grep -qF 'rm -r' '$PIE/out'"
check "T7b (D-opus.11): record abort: one 'paste into bash' note, before the first printed line" "$PIE/out" eval \
  "[[ \$(grep -cxF '    paste into bash (or zsh) – not fish or sh' '$PIE/out') == 1 ]] \
   && (( \$(grep -nxF '    paste into bash (or zsh) – not fish or sh' '$PIE/out' | cut -d: -f1) < \$(grep -nF 'd=\$(sudo mktemp -d' '$PIE/out' | head -1 | cut -d: -f1) ))"
# the printed move-aside, run for real (as you; G5 Franks@opus.3/@sonnet.2): /root/claude-box-aside ->
# $TMP/aside/… (TEST ONLY), <it> -> a scratch file; sudo runs the program and logs its name. A failing
# mktemp must stop the line before mv (the old "$(mktemp …)/" form became 'mv <it> /'); both aborts
# print the same command
AS=$(grep -oF 'd=$(sudo mktemp -d /root/claude-box-aside.XXXXXX) && sudo mv -- <it> "$d/" && echo "moved to: $d"' "$PIE/out" | head -1)
aside() {  # aside – runs $AS on $TMP/aside/it (MKFAIL=1: the stubbed 'sudo mktemp' fails); sets ao (output), arc
  local l=${AS//\/root\/claude-box-aside/"$TMP/aside/root/claude-box-aside"}; l=${l//"<it>"/"$TMP/aside/it"}
  rm -rf -- "$TMP/aside"; mkdir -p "$TMP/aside/root"; : >"$TMP/aside/it"; : >"$TMP/aside.calls"
  ao=$( sudo() { echo "$1" >>"$TMP/aside.calls"
                 if [[ $1 == mktemp && -n ${MKFAIL:-} ]]; then echo "mktemp: stub failure" >&2; return 1; fi; "$@"; }
        eval "$l" 2>&1 ); arc=$?
}
aside
check "T7b: printed move-aside: mktemp works -> <it> moved into the new /root folder, nothing else" - eval \
  '[[ -n $AS ]] && (( arc == 0 )) && [[ ! -e $TMP/aside/it && $(ls "$TMP"/aside/root/claude-box-aside.*/) == it ]] && [[ $(tr "\n" " " <"$TMP/aside.calls") == "mktemp mv " ]] \
      && [[ $ao == "moved to: $TMP/aside/root/claude-box-aside."* ]]'
MKFAIL=1 aside
check "T7b: printed move-aside: mktemp fails -> mv not called, <it> stays (G5 Franks@opus.3/@sonnet.2)" - eval \
  '(( arc != 0 )) && [[ -e $TMP/aside/it && $(tr "\n" " " <"$TMP/aside.calls") == "mktemp " ]]'
check "T7b: both move-aside hints in start print the same guarded command, no '\$(sudo mktemp' inside a mv target" - eval \
  '[[ $(grep -cF "d=\\\$(sudo mktemp -d /root/claude-box-aside.XXXXXX) && sudo mv -- <it> \\\"\\\$d/\\\"" "$START") == 2 ]] && ! grep -qF "<it> \\\"\\\$(sudo mktemp" "$START"'
ML=$(grep -m1 -F "[ -d $PIE/man ]" "$PIE/out" | sed 's/^    //')
mfix() {  # mfix DIR FILE – runs the printed record fix with $PIE/man -> DIR, $PIE/man/snapdevice -> FILE
  local l=${ML//"$PIE/man/snapdevice"/$2}; l=${l//"$PIE/man"/$1}
  l=${l//'" = 0 ]'/'" = '"$EUID"' ]'}; l=${l//'" = 0:1 ]'/'" = '"$EUID"':1 ]'}
  ( sudo() { [[ $1 == chown ]] || "$@"; }; eval "$l" ) 2>&1
}
M=$TMP/mguard; mkdir -p "$M/ok" "$M/sl" "$M/ext"; : >"$M/ok/snapdevice"; chmod 600 "$M/ok/snapdevice"; chmod 777 "$M/ok"
o=$(mfix "$M/ok" "$M/ok/snapdevice")
check "T7b: printed record fix: folder 777 + record 600 -> 755 and 644" - eval \
  '[[ -n $ML && $(stat -c %a "$M/ok") == 755 && $(stat -c %a "$M/ok/snapdevice") == 644 && $o != *"not (fully) changed"* ]]'
: >"$M/ext/target"; chmod 600 "$M/ext/target"; ln -s "$M/ext/target" "$M/sl/snapdevice"
o=$(mfix "$M/sl" "$M/sl/snapdevice")
check "T7b: printed record fix: the record a planted symlink -> its target untouched, 'not changed'" - eval \
  '[[ $(stat -c %a "$M/ext/target") == 600 && $o == *"not (fully) changed – the current state:"* ]]'
RP_BAD=""
check "T7b: setup's download-conflict text warns that the project will not start until rebuilt" - \
  grep -qF "(until that run has rebuilt the record's project, it does not start – start needs its record)" "$SETUP"
# the remedy texts (G1 D-opus.2/.5, S-opus.6): a mode fix for a root_policy failure; '--plugins-only
# drops the entry' only once every mapped project builds; an empty file removes every plugin image
RP_BAD=$PIE/plugins
pie snapdevice
check "T7b: project-plugins root_policy abort names the mode fix" "$PIE/out" eval \
  "aborted 'plugins is not readable by you' && grep -qF 'sudo chmod 644 $PIE/plugins' '$PIE/out'"
RP_BAD=$PIE/images
pie snapdevice
check "T7b: project-images root_policy abort names the mode fix" "$PIE/out" eval \
  "aborted 'images is not readable by you' && grep -qF 'sudo chmod 644 $PIE/images' '$PIE/out'"
RP_BAD=""; printf 'other: hello\n' >"$PIE/plugins"
pie snapdevice
check "T7b: entry without a line: the hint is conditional and warns about the empty file" "$PIE/out" eval \
  "aborted 'but no line in' && grep -qF 'once every mapped project builds' '$PIE/out' \
   && grep -qF 'without this project' '$PIE/out' && grep -qF 'removes all plugin images not in use' '$PIE/out' \
   && ! grep -qF 'leave it as an empty file' '$PIE/out'"
rm -f "$PIE/images"; rm -rf "$PIE/man"
# start's real root_policy with stat and find stubbed to "root-owned, 0644": only the -L test decides
extract "$START" root_policy >"$TMP/rp.sh"
[[ -s $TMP/rp.sh ]] || { echo "FAIL extract: not found: start:root_policy"; exit 1; }
rp_ok() { ( stat() { echo 0; }; find() { :; }; source "$TMP/rp.sh"; root_policy f "$1" ); }
printf 'x\n' >"$PIE/target"; ln -sf "$PIE/target" "$PIE/link"
rp_ok "$PIE/target" && rp=0 || rp=1
check "T7b: root_policy stub control: a 'root-owned' regular file passes" - eval "(( rp == 0 ))"
rp_ok "$PIE/link" && rp=0 || rp=1
check "T7b: start's root_policy refuses a symlink to a file that passes" - eval "(( rp == 1 ))"
rm -f "$PIE/link" "$PIE/target"
# plugin_image_use: the podman side, with a stub as_claude that answers 'podman image inspect'
# from INS_<what> (unset = the inspect fails); image_id may change only on success
extract "$START" plugin_image_use >"$TMP/piu.sh"
[[ -s $TMP/piu.sh ]] || { echo "FAIL extract: not found: start:plugin_image_use"; exit 1; }
BID=$(printf 'c%.0s' {1..64})
PINS='debian@sha256:x 2.1.332 https://claude.ai/install.sh abc'
piu() {  # piu INS_x=VALUE … – runs plugin_image_use snapdevice with proj_iid=$ID1, image_id=$BID; prints the result, sets rc
  local out
  out=$( unset INS_BPINS INS_ID INS_PPINS INS_BBI INS_PBI; for a in "$@"; do declare "$a"; done
         IMAGE=localhost/claude-box PROJECT_IMAGES=/etc/claude-box/project-images PROJECT_PLUGINS=/etc/claude-box/project-plugins
         abort() { echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
         as_claude() {  # as_claude podman image inspect -f FORMAT REF
           [[ "$1 $2 $3 $4" == 'podman image inspect -f' && $# == 6 ]] || { echo "unexpected: $*"; return 99; }
           case "$5|$6" in
             '{{index .Labels "claude-box.pins"}}|'"$BID") [[ -v INS_BPINS ]] && echo "$INS_BPINS" ;;
             '{{.Id}}|'"$ID1")                             [[ -v INS_ID ]] && echo "$INS_ID" ;;
             '{{index .Labels "claude-box.pins"}}|'"$ID1") [[ -v INS_PPINS ]] && echo "$INS_PPINS" ;;
             '{{index .Labels "claude-box.base-inputs"}}|'"$BID") [[ -v INS_BBI ]] && echo "$INS_BBI" ;;   # BO-7 item 2
             '{{index .Labels "claude-box.base-inputs"}}|'"$ID1") [[ -v INS_PBI ]] && echo "$INS_PBI" ;;
             *) echo "unexpected: $*"; return 99 ;;
           esac
         }
         source "$TMP/piu.sh"; image_id=$BID image_name=base proj_iid=$ID1
         plugin_image_use snapdevice; echo "id=$image_id name=$image_name" ) 2>&1
  rc=$?; printf '%s\n' "$out" >"$PIE/out"
}
BI=$(printf '9%.0s' {1..64})
piu "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=$PINS" "INS_BBI=$BI" "INS_PBI=$BI"
check "T7b: plugin image checks pass -> image_id is the plugin image" "$PIE/out" eval \
  "(( rc == 0 )) && grep -qx 'id=$ID1 name=plugin image of project snapdevice' '$PIE/out'"
piu_case() {  # piu_case NAME PIECE INS_x=VALUE … – one failing case: abort with PIECE, image_id never printed
  local name=$1 piece=$2; shift 2
  piu "$@"
  check "T7b: $name -> abort, no fallback" "$PIE/out" aborted "$piece"
}
piu_case "plugin image missing (inspect fails)" 'is missing or unreadable' "INS_BPINS=$PINS" "INS_PPINS=$PINS"
piu_case "inspect returns another ID" 'with another ID' "INS_BPINS=$PINS" "INS_ID=$ID2" "INS_PPINS=$PINS"
piu_case "pins differ" 'other pins than the base image' "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=$PINS-old"
piu_case "plugin image without pins label" 'other pins than the base image' "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS="
piu_case "base image pins empty" 'has no claude-box.pins label' "INS_BPINS=" "INS_ID=$ID1" "INS_PPINS="
piu_case "base image inspect fails" 'has no claude-box.pins label' "INS_ID=$ID1" "INS_PPINS=$PINS"
piu_case "base and plugin label render as '<no value>'" 'has no claude-box.pins label' "INS_BPINS=<no value>" "INS_ID=$ID1" "INS_PPINS=<no value>"
piu_case "plugin label renders as '<no value>'" 'other pins than the base image' "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=<no value>"
piu_case "plugin image's label inspect fails" 'cannot read the labels of its plugin image' "INS_BPINS=$PINS" "INS_ID=$ID1"
# BO-7 item 2: the base-inputs label, after the pins (a pins mismatch is reported as such first)
P4=("INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=$PINS")
piu_case "base-inputs label of the plugin image differs (base changed without a pin bump)" 'other base files than the base image' \
  "${P4[@]}" "INS_BBI=$BI" "INS_PBI=${BI:0:63}0"
piu_case "plugin image without a base-inputs label (built before it: fail closed)" 'other base files than the base image' "${P4[@]}" "INS_BBI=$BI" "INS_PBI="
piu_case "plugin base-inputs label renders as '<no value>'" 'other base files than the base image' "${P4[@]}" "INS_BBI=$BI" "INS_PBI=<no value>"
piu_case "base image without a base-inputs label" 'has no claude-box.base-inputs label' "${P4[@]}" "INS_BBI=" "INS_PBI="
piu_case "base and plugin base-inputs render as '<no value>'" 'has no claude-box.base-inputs label' "${P4[@]}" "INS_BBI=<no value>" "INS_PBI=<no value>"
piu_case "base image's base-inputs inspect fails" 'has no claude-box.base-inputs label' "${P4[@]}" "INS_PBI=$BI"
piu_case "plugin image's base-inputs inspect fails" 'cannot read the labels of its plugin image' "${P4[@]}" "INS_BBI=$BI"
piu "${P4[@]}" "INS_BBI=$BI" "INS_PBI="
check "T7b (BO-7 item 2): other base inputs -> the fix is --plugins-only, names --base-only and an image older than the label" "$PIE/out" eval \
  "aborted 'other base files' && grep -qxF '    nothing started – rebuild it: sudo claude-box-setup --plugins-only' '$PIE/out' \
   && has '$PIE/out' 'e.g. after --base-only' && has '$PIE/out' 'has no claude-box.base-inputs label)' && grep -qxF \"    base:  '$BI'\" '$PIE/out'"
piu "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=$PINS-old" "INS_BBI=$BI" "INS_PBI="
check "T7b (BO-7 item 2): pins and base inputs both differ -> the pins abort (checked first)" "$PIE/out" eval \
  "aborted 'other pins than the base image' && ! has '$PIE/out' 'base files'"
piu "${P4[@]}" "INS_BBI=" "INS_PBI="
check "T7b (BO-7 item 2): base image without the label -> the fix is a full setup run" "$PIE/out" eval \
  "aborted 'has no claude-box.base-inputs label' && has '$PIE/out' 'rebuild it: sudo claude-box-setup' && ! has '$PIE/out' 'plugins-only'"
# BO-12 item 2 (G6 D-opus.2, D-sonnet.1, D-sonnet.5): every label refusal says "if setup is running,
# wait" and names the version skew (install this version's setup first)
for lc in "base pins|INS_BPINS=|INS_ID=$ID1|INS_PPINS=" "plugin pins|INS_BPINS=$PINS|INS_ID=$ID1|INS_PPINS=$PINS-old" \
          "base base-inputs|INS_BPINS=$PINS|INS_ID=$ID1|INS_PPINS=$PINS|INS_BBI=" \
          "plugin base-inputs|INS_BPINS=$PINS|INS_ID=$ID1|INS_PPINS=$PINS|INS_BBI=$BI|INS_PBI="; do
  IFS='|' read -r -a la <<<"$lc"
  piu "${la[@]:1}"
  check "T7b (BO-12 item 2): label refusal (${la[0]}) -> 'if setup is running, wait' and the version-skew hint" "$PIE/out" eval \
    "(( rc == 1 )) && grep -qxF '    If claude-box-setup is running right now (e.g. after you installed a new version): wait for it to end, then retry.' '$PIE/out' \
     && grep -qxF \"    claude-box-start and claude-box-setup from different versions? install this version's claude-box-setup first, then run it\" '$PIE/out'"
done
piu "INS_BPINS=$PINS" "INS_ID=$ID2" "INS_PPINS=$PINS"
check "T7b: another ID: the text does not claim a podman message" "$PIE/out" eval "aborted 'with another ID' && ! grep -qF 'message above' '$PIE/out'"
piu "INS_BPINS=$PINS" "INS_ID=$ID1" "INS_PPINS=$PINS-old"
check "T7b: other pins: the text names a setup run that stopped at another project" "$PIE/out" eval \
  "aborted 'other pins' && grep -qF 'stopped at another mapped project' '$PIE/out'"
# the --team check (start's block, with a stub as_claude): podman's error is not hidden, an inspect
# failure is not called 'older than --team', a plugin image is rebuilt by --plugins-only
awk '/^if \[\[ -n \$team \]\]; then$/ { on = 1; b = "" } on { b = b $0 "\n" }
     on && /^fi$/ { on = 0; if (b ~ /team-mounts/) { printf "%s", b; exit } }' "$START" >"$TMP/team.sh"
team_run() {  # team_run proj_iid [LABEL] – LABEL unset: the inspect fails (with a message on stderr)
  local out
  out=$( exec 2>&1; team=t image_id=$ID1 image_name=x proj_iid=$1
         abort() { echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
         setup_missing() { abort "$1 – first: sudo claude-box-setup"; }
         if (( $# > 1 )); then TL=$2; as_claude() { echo "$TL"; }
         else as_claude() { echo "Error: podman-says-no" >&2; return 125; }; fi
         source "$TMP/team.sh"; echo "team-ok" ) 2>&1
  rc=$?; printf '%s\n' "$out" >"$PIE/out"
}
check "T7b: --team block extracted" - eval "[[ -s '$TMP/team.sh' ]] && grep -qF 'team-mounts' '$TMP/team.sh'"
team_run "$ID1" 1
check "T7b: --team, label 1 -> passes" "$PIE/out" eval "(( rc == 0 )) && grep -qx team-ok '$PIE/out'"
team_run "$ID1"
check "T7b: --team, inspect fails -> abort with podman's message, not 'older than --team'" "$PIE/out" eval \
  "(( rc == 1 )) && grep -qF 'podman-says-no' '$PIE/out' && grep -qF 'cannot read the labels' '$PIE/out' && ! grep -qF 'older than' '$PIE/out'"
team_run "$ID1" ""
check "T7b: --team, plugin image without the label -> rebuild with --plugins-only" "$PIE/out" eval \
  "(( rc == 1 )) && grep -qF 'older than --team' '$PIE/out' && grep -qF 'sudo claude-box-setup --plugins-only' '$PIE/out'"
team_run "" ""
check "T7b: --team, base image without the label -> setup" "$PIE/out" eval \
  "(( rc == 1 )) && grep -qF 'older than --team' '$PIE/out' && grep -qF 'first: sudo claude-box-setup' '$PIE/out' && ! grep -qF 'plugins-only' '$PIE/out'"
# wiring (grep level: podman)
check "T7b: start runs plugin_image_use only for a project with an image entry" - eval \
  "grep -qF 'project_image_entry \"\$project\"' '$START' && grep -qxF 'if [[ -n \$proj_iid ]]; then' '$START' \
   && grep -qxF '  plugin_image_use \"\$project\"' '$START' \
   && (( \$(lineof '$START' 'project_image_entry \"\$project\"') + 2 == \$(lineof '$START' '  plugin_image_use \"\$project\"') ))"
check "T7b: the plugin image is chosen before the team check and the self-test" - eval \
  "l1=\$(lineof '$START' 'project_image_entry \"\$project\"'); l2=\$(lineof '$START' '--team: image'); \
   l3=\$(lineof '$START' '--entrypoint /bin/sh \"\$image_id\"'); [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l2 && l2 < l3 ))"
check "T7b: --team names the image actually checked" - grep -qF '"--team: image ${image_id:0:12} ($image_name) is older' "$START"
rm_start=$(grep -m1 "^ *local re_map='" "$START" | sed 's/^ *//'); rm_setup=$(grep -m1 "^ *local re_map='" "$SETUP" | sed 's/^ *//')
check "T7b: start's mapping grammar is setup's re_map" - eval '[[ -n $rm_start && $rm_start == "$rm_setup" ]]'
# … and the rest of the line grammar, the comment skip and the project-images entry regex (G1 S-opus.5)
extract "$START" project_image_entry >"$TMP/g_start"; extract "$SETUP" plugins_snapshot >"$TMP/g_setup"
extract "$SETUP" read_project_images >"$TMP/g_rpi"
gram() { grep -oE '\$\{#BASH_REMATCH\[1\]\} -le [0-9]+|\$\{BASH_REMATCH\[1\]\} != [^ ]+' "$1" | sort -u | tr '\n' ' '; }
skip() { sed -n 's/.*\[\[ \$line =~ \([^ ]*\) \]\] && continue.*/\1/p' "$1" | sort -u; }
entry() { sed -n 's/.*\$line =~ \(\^([^ ]*\\ [^ ]*\) .*/\1/p' "$1" | sort -u; }
g1=$(gram "$TMP/g_start") g2=$(gram "$TMP/g_setup")
check "T7b: start's name rules (length, '..') are setup's" - eval '[[ $g1 == *"-le 64"* && $g1 == *"!= *..*"* && $g1 == "$g2" ]]'
k1=$(skip "$TMP/g_start") k2=$(skip "$TMP/g_setup")
check "T7b: start's comment/blank skip is setup's" - eval '[[ -n $k1 && $k1 == "$k2" ]]'
e1=$(entry "$TMP/g_start") e2=$(entry "$TMP/g_rpi")
check "T7b: start's project-images entry regex is setup's read_project_images" - eval '[[ -n $e1 && $e1 == "$e2" ]]'
rec_wiring() {
  grep -q '^PROJECT_MANIFESTS=$CONF/project-manifests' "$START" && grep -q '^PROJECT_MANIFESTS=$CONF/project-manifests' "$SETUP" \
    && grep -qxF 'image: $iid ($ptag)' "$SETUP" && grep -qF 'rec+="plugin: $n ${PL_VERSION[$n]} sha256' "$SETUP" \
    && grep -qF "l=\$(grep -m1 '^image: '" "$SETUP"
}
check "T7b: start reads the build record setup writes (path, image and plugin lines)" - rec_wiring
check "T7b: setup's verify abort does not promise the old image unconditionally" - eval \
  "grep -qF 'only while its' '$SETUP' && grep -qF 'remove its line in \$PROJECT_PLUGINS, then run setup again' '$SETUP'"
# the full F.7 wording, pinned (G6 F.7-new.1, BO-13): both labels, the mapping line and the plugin files
check "T7b (BO-13, G6 F.7-new.1): setup's verify abort names both labels, the mapping line and the plugin files" - eval \
  "grep -qF \"pins and base-inputs labels equal the base image's, its mapping line is unchanged and each of its plugin files is still\" '$SETUP' \
   && grep -qF \"the one it was built from (same sha256, root's, readable) – else start refuses it\" '$SETUP'"
check "T7b: the pins-label comment in setup's Containerfile names --plugins-only" - \
  grep -qF '# refuses to run it (rebuild it: sudo claude-box-setup --plugins-only).' "$SETUP"
check "T7b: setup and start read the same files" - eval \
  "grep -qx 'PROJECT_IMAGES=\$CONF/project-images.*' '$START' && grep -q '^PROJECT_IMAGES=\$CONF/project-images' '$SETUP' \
   && grep -q '^PROJECT_PLUGINS=\$CONF/project-plugins' '$START' && grep -q '^PROJECT_PLUGINS=\$CONF/project-plugins' '$SETUP'"

# ---- 11. --base-only (BO-1): option parsing, no plugin snapshot, step 7 skipped + stale-pins notice.
# The pieces run as committed, cut out of setup by marker lines: the option block (from
# 'build_flags=()' to the --show-updates dispatch), the snapshot block (from 'snap=$(mktemp -d)' to
# the STEP 1 comment) and step 7 (from its header to the end), with stubs for root and podman.
BO=$TMP/bo; mkdir -p "$BO" "$BO/tmpd"
# the blocks' mktemp (snap, pwork) go below $TMP, removed with it
awk '/^build_flags=\(\)$/ { on = 1 } /^if \(\( show_updates \)\); then show_updates; exit 0; fi$/ { exit } on { print }' \
  "$SETUP" >"$BO/opts.sh"
awk '/^snap=\$\(mktemp -d\)$/ { on = 1 } /^# STEP 1 – dedicated user/ { exit } on { print }' "$SETUP" >"$BO/snap.sh"
cp -- "$S7" "$BO/step7.sh"
for f in opts snap step7; do
  check "base-only: setup block '$f' cut out" - test -s "$BO/$f.sh"
done
# opts ARG… – the option block with these arguments; prints the resulting flags or the abort text
opts() {
  ( abort() { echo "$1"; shift; for z in "$@"; do echo "    $z"; done; exit 1; }
    source "$BO/opts.sh" "$@"
    echo "plugins_only=$plugins_only base_only=$base_only flags=${build_flags[*]}" ) >"$BO/out" 2>&1
  rc=$?
}
opts --base-only
check "base-only: --base-only parsed" "$BO/out" eval "(( rc == 0 )) && grep -qx 'plugins_only=0 base_only=1 flags=' '$BO/out'"
opts --update --base-only
check "base-only: --update --base-only parsed" "$BO/out" eval "(( rc == 0 )) && grep -qx 'plugins_only=0 base_only=1 flags=--no-cache' '$BO/out'"
opts --plugins-only
check "base-only: --plugins-only alone unchanged" "$BO/out" eval "(( rc == 0 )) && grep -qx 'plugins_only=1 base_only=0 flags=' '$BO/out'"
for order in "--base-only --plugins-only" "--plugins-only --update --base-only"; do
  read -ra oa <<< "$order"
  opts "${oa[@]}"
  check "base-only: '$order' aborts (exclude each other)" "$BO/out" eval \
    "(( rc == 1 )) && grep -qF -- '--plugins-only and --base-only exclude each other (nothing changed)' '$BO/out' && ! grep -q '^plugins_only=' '$BO/out'"
done
opts --bogus
check "base-only: unknown option lists --base-only" "$BO/out" eval \
  "(( rc == 1 )) && grep -qF \"Unknown option '--bogus'\" '$BO/out' && grep -qF '[--plugins-only | --base-only]' '$BO/out'"
# "no change": the combination check is in the option block, before the first write (the lock),
# the EXIT trap and step 1
bo_order() {
  local l0 l1 l2 l3
  l0=$(grep -nF -- '--plugins-only and --base-only exclude each other' "$SETUP" | head -1 | cut -d: -f1)
  l1=$(grep -n '^exec 9> /run/claude-box-setup.lock$' "$SETUP" | cut -d: -f1)
  # BO-9: since SDL's run log (f1ae31e) the one EXIT trap is on_exit_all (set by log_start, which
  # runs before the options so a bad option is logged); the cleanup hook on_exit is registered here
  l2=$(grep -n '^exit_hooks+=(on_exit) ' "$SETUP" | cut -d: -f1)
  l3=$(grep -n '^# STEP 1 – dedicated user' "$SETUP" | cut -d: -f1)
  [[ -n $l0 && -n $l1 && -n $l2 && -n $l3 ]] && (( l0 < l1 && l1 < l2 && l2 < l3 )) && grep -qF -- 'exclude each other' "$BO/opts.sh"
}
check "base-only: the combination aborts before the lock, the EXIT trap and step 1" - bo_order
check "base-only: header usage and Options comment name --base-only" - eval \
  "grep -qF '#    sudo claude-box-setup --base-only ' '$SETUP' && grep -qE '^#   --base-only +build the proxy and base image, skip step 7' '$SETUP'"

# snapshot block: --base-only does not read project-plugins (a broken line); without it, it aborts
sn() {  # sn BASE_ONLY [DEVICES_ONLY]
  ( T; root_policy() { return 0; }; export TMPDIR=$BO/tmpd
    CONF=$BO; PROJECT_PLUGINS=$BO/pp-broken; PLUGIN_DIR=$BO/no-plugins; base_only=$1 devices_only=${2:-0}
    printf 'snapdevice:  two-spaces\n' >"$PROJECT_PLUGINS"
    source "$BO/snap.sh"; echo "SNAP-DONE projects=${#PROJECTS[@]}"; rm -rf -- "$snap" ) >"$BO/out" 2>&1
  rc=$?
}
sn 1
check "base-only: a broken project-plugins line does not block --base-only (not read)" "$BO/out" eval \
  "(( rc == 0 )) && grep -qx 'SNAP-DONE projects=0' '$BO/out' && has '$BO/out' 'and the plugin files not read (step 7 is skipped)'"
sn 0 1
check "BO-9: a broken project-plugins line does not block a device-only run either (not read, nothing printed)" "$BO/out" eval \
  "(( rc == 0 )) && [[ \$(cat '$BO/out') == 'SNAP-DONE projects=0' ]]"
sn 0
check "base-only control: without --base-only the same line aborts before step 1" "$BO/out" eval \
  "(( rc == 1 )) && has '$BO/out' \"not 'project: plugin …'\" && ! grep -q '^SNAP-DONE' '$BO/out'"
# BO-7 item 1 (BO-6 F.1): a project-images that step 7 would refuse aborts in preflight (the
# snapshot block, before step 1), not after the base build; --base-only only reports it in step 7
sni() {  # sni BASE_ONLY dangling|bad|regular [DEVICES_ONLY] – the snapshot block, no mapping file
  rm -rf -- "$BO/sni"; mkdir -p "$BO/sni"
  case $2 in
    dangling) ln -s -- "$BO/sni/nonexistent" "$BO/sni/project-images" ;;
    bad|regular) printf 'alpha: %s\n' "$(printf '1%.0s' {1..64})" >"$BO/sni/project-images" ;;
  esac
  ( T; export TMPDIR=$BO/tmpd; kind=$2
    CONF=$BO/sni PROJECT_PLUGINS=$BO/sni/project-plugins PROJECT_IMAGES=$BO/sni/project-images PLUGIN_DIR=$BO/sni/plugins base_only=$1
    devices_only=${3:-0}
    # as setup's: no symlink, a regular file; 'bad' = the file is not root's
    root_policy() { [[ ! -L $2 ]] && { [[ $1 == f && -f $2 ]] || [[ $1 == d && -d $2 ]]; } && [[ $kind != bad || $2 != "$PROJECT_IMAGES" ]]; }
    source "$BO/snap.sh"; echo "SNAP-DONE"; rm -rf -- "$snap" ) >"$BO/out" 2>&1
  rc=$?
}
for k in dangling bad; do
  sni 0 "$k"
  check "BO-7 item 1 (BO-6 F.1): full run, project-images $k -> abort in preflight (before step 1), nothing changed" "$BO/out" eval \
    "(( rc == 1 )) && has '$BO/out' 'project-images is not a root-owned file nobody else can write (or a symlink) – nothing changed' \
     && ! grep -q '^SNAP-DONE' '$BO/out'"
done
sni 0 regular
check "BO-7 item 1 control: full run, a good project-images passes preflight" "$BO/out" eval "(( rc == 0 )) && grep -qx SNAP-DONE '$BO/out'"
sni 0 dangling 1
check "BO-9: a device-only run does not check project-images in preflight (it has no step 7)" "$BO/out" eval \
  "(( rc == 0 )) && grep -qx SNAP-DONE '$BO/out' && ! has '$BO/out' 'project-images is not'"
sni 1 dangling
check "BO-7 item 1: --base-only does not check project-images in preflight (step 7 reports it)" "$BO/out" eval \
  "(( rc == 0 )) && grep -qx SNAP-DONE '$BO/out' && ! has '$BO/out' 'project-images is not'"
check "BO-7 item 1: the preflight check is in the snapshot block, after plugins_snapshot" "$BO/snap.sh" eval \
  "l1=\$(lineof '$BO/snap.sh' '  plugins_snapshot \"\$snap\"'); l2=\$(lineof '$BO/snap.sh' '    root_policy f \"\$PROJECT_IMAGES\" \\'); \
   [[ -n \$l1 && -n \$l2 ]] && (( l1 < l2 ))"

# BO-3 F.3: step 6's project-plugins template – under --base-only not created when plugin images
# exist (project-images or project-manifests/); otherwise as before (cut out of setup as committed)
awk '/^# Image plugins \(step 7\): the folder for the plugin files/ { on = 1 } /^# STEP 6b/ || /^fi   # revoke_only/ { exit } on { print }' \
  "$SETUP" >"$BO/tpl.sh"
check "base-only: setup block 'tpl' (project-plugins template) cut out" - eval "test -s '$BO/tpl.sh' && grep -qF 'cat > \"\$PROJECT_PLUGINS\"' '$BO/tpl.sh'"
tpl() {  # tpl BASE_ONLY images|manifests|none|mapping – prints 'created' / 'absent' / 'kept'
  rm -rf -- "$BO/tc"; mkdir -p "$BO/tc"
  case $2 in
    images) printf 'alpha: %s\n' "$(printf '1%.0s' {1..64})" >"$BO/tc/project-images" ;;
    manifests) mkdir "$BO/tc/project-manifests" ;;
    mapping) printf 'alpha: hello\n' >"$BO/tc/project-plugins"; printf 'alpha: %s\n' "$(printf '1%.0s' {1..64})" >"$BO/tc/project-images" ;;
    dangling) ln -s -- "$BO/tc/pp-target" "$BO/tc/project-plugins" ;;   # BO-5 item 3, no plugin images
  esac
  ( set -e; install() { :; }; chown() { :; }
    PLUGIN_DIR=$BO/tc/plugins PROJECT_PLUGINS=$BO/tc/project-plugins PROJECT_IMAGES=$BO/tc/project-images
    PROJECT_MANIFESTS=$BO/tc/project-manifests base_only=$1
    REVIEWED_ROOT=/srv/claude-reviewed WORK_ROOT=/srv/claude-work   # BO-9: SDL's unquoted template expands them
    source "$BO/tpl.sh"
    if [[ -e $BO/tc/pp-target ]]; then echo through   # written through a dangling symlink
    elif [[ -L $PROJECT_PLUGINS && ! -e $PROJECT_PLUGINS ]]; then echo dangling
    elif [[ ! -e $PROJECT_PLUGINS ]]; then echo absent
    elif grep -qx 'alpha: hello' "$PROJECT_PLUGINS"; then echo kept
    elif grep -qF '# Image plugins per project (claude-box-setup step 7)' "$PROJECT_PLUGINS"; then echo created
    else echo other; fi ) 2>&1
}
check "base-only (F.3): project-images present, project-plugins missing -> no template" - eval "[[ \$(tpl 1 images) == absent ]]"
check "base-only (F.3): project-manifests/ present, project-plugins missing -> no template" - eval "[[ \$(tpl 1 manifests) == absent ]]"
check "base-only (F.3) control: no plugin images -> the template is created as before" - eval "[[ \$(tpl 1 none) == created ]]"
check "full run (BO-5 item 2): project-images present, project-plugins missing -> no template (every mode)" - eval "[[ \$(tpl 0 images) == absent ]]"
check "full run (BO-5 item 2): project-manifests/ present, project-plugins missing -> no template (every mode)" - eval "[[ \$(tpl 0 manifests) == absent ]]"
check "full run (BO-5 item 2) control: first install (no project-images, no project-manifests/) -> the template is created" - eval "[[ \$(tpl 0 none) == created ]]"
check "BO-5 item 3: a dangling project-plugins symlink counts as present – no template written through it (both modes)" - eval \
  "[[ \$(tpl 1 dangling) == dangling && \$(tpl 0 dangling) == dangling ]]"
check "base-only (F.3) control: an existing project-plugins is kept (both modes)" - eval "[[ \$(tpl 1 mapping) == kept && \$(tpl 0 mapping) == kept ]]"

# step 7: a stub as_claude answers the pins label per image ID from BOP_<12-hex prefix> (unset =
# inspect fails) and logs every call; root_policy, install, getent and df are stubbed.
# BOID1/BOID2 = images of the mapped projects alpha and beta.
BOID1=$(printf '1%.0s' {1..64}) BOID2=$(printf '2%.0s' {1..64})
BOIDB=$(printf 'b%.0s' {1..64}) BOIDC=$(printf 'c%.0s' {1..64})   # base image ID before / after (BO-3)
BO_NEW='docker.io/library/debian@sha256:new 2.1.400 https://claude.ai/install.sh 0123'
BO_OLD='docker.io/library/debian@sha256:old 2.1.332 https://claude.ai/install.sh 0123'
# BO-7 item 2: the base-inputs labels – BO_BASE_BI for the base image, BOB_<12-hex prefix> per plugin
# image, else BOB_DEFAULT (both default to this run's base_inputs, BO_BI; __unset__ = inspect fails)
BO_BI=$(printf '7%.0s' {1..64}) BO_BI_OLD=$(printf '6%.0s' {1..64})
s7() {  # s7 BASE_ONLY [RP_FAIL] [VAR=VALUE…] – runs step 7; out in $BO/out, trace in $BO/trace
  local bo=$1; shift
  rm -rf -- "$BO/conf"; mkdir -p "$BO/conf/project-manifests" "$BO/ctx"
  printf '# Generated by claude-box-setup\nalpha: %s\nbeta: %s\n' "$BOID1" "$BOID2" >"$BO/conf/project-images"
  printf 'image: %s (x)\n' "$BOID1" >"$BO/conf/project-manifests/alpha"
  printf 'image: %s (x)\n' "$BOID2" >"$BO/conf/project-manifests/beta"
  printf 'alpha: hello\nbeta: hello\n' >"$BO/conf/project-plugins"
  [[ " $* " != *" BO_RM_PP=1 "* ]] || rm -f -- "$BO/conf/project-plugins"   # BO-3 F.3
  [[ " $* " != *" BO_DANGLE_PP=1 "* ]] || { rm -f -- "$BO/conf/project-plugins"; ln -s -- "$BO/pp-target" "$BO/conf/project-plugins"; }   # BO-5 item 3
  printf 'claude binary: 2.1.400 sha256 %s\n' "$(printf 'f%.0s' {1..64})" >"$BO/conf/build-manifest"
  cp -- "$TMP/Containerfile.base" "$BO/ctx/Containerfile"; echo '{}' >"$BO/ctx/managed-settings.json"
  ( cd "$BO/conf" && find . -type f -exec sha256sum {} + | LC_ALL=C sort ) >"$BO/conf.before"
  : >"$BO/trace"
  ( T; set -e; export TMPDIR=$BO/tmpd
    CONF=$BO/conf PROJECT_IMAGES=$BO/conf/project-images PROJECT_MANIFESTS=$BO/conf/project-manifests
    PROJECT_PLUGINS=$BO/conf/project-plugins IMAGE=localhost/claude-box U=claude
    DEBIAN_REF=${BO_NEW%% *} CLAUDE_VERSION=2.1.400 INSTALL_SH_URL=https://claude.ai/install.sh INSTALL_SH_SHA256=0123
    CLEANUP_TIMEOUT=30 CHECK_KILL_AFTER=5 BUILD_TIMEOUT=7200 BUILD_KILL_AFTER=60 build_flags=() tmp="" pwork=""
    ctx=$BO/ctx snap=$BO/snapdir; mkdir -p "$snap/plugins"; cp -- "$HERE/../plugins/hello.plugin" "$snap/plugins/"
    base_only=$bo plugins_only=0 RP_FAIL="" BO_BASE_ID=$BOIDB base_prev_id=$BOIDB BO_IMAGES="" BO_BASE_PINS=$BO_NEW
    base_inputs=$BO_BI BO_BASE_BI=$BO_BI BOB_DEFAULT=$BO_BI
    for a in "$@"; do declare "$a"; done
    [[ $BO_BASE_PINS != __unset__ ]] || unset BO_BASE_PINS
    [[ $BO_BASE_BI != __unset__ ]] || unset BO_BASE_BI
    [[ $BOB_DEFAULT != __unset__ ]] || unset BOB_DEFAULT
    PROJECTS=(alpha beta); PROJ_PLUGINS=([alpha]=hello [beta]=hello)
    load hello "$snap/plugins/hello.plugin"
    root_policy() { [[ -z $RP_FAIL ]]; }
    install() { :; }; getent() { echo "claude:x:1000:1000::$BO/home:/bin/sh"; }
    df() { printf 'Avail\n999999999999\n'; }
    as_claude() {
      local v
      printf '%s\n' "$*" >>"$BO/trace"
      if [[ "$1 $2 $3 $4" == 'podman image inspect --format' && $5 == '{{index .Labels "claude-box.pins"}}' ]]; then
        if [[ $6 == "$IMAGE" ]]; then [[ -v BO_BASE_PINS ]] || return 125; printf '%s\n' "$BO_BASE_PINS"; return 0; fi   # BO-3 F.5
        v=BOP_${6:0:12}; [[ -v $v ]] || return 125; printf '%s\n' "${!v}"; return 0
      fi
      if [[ "$1 $2 $3 $4" == 'podman image inspect --format' && $5 == '{{index .Labels "claude-box.base-inputs"}}' ]]; then
        if [[ $6 == "$IMAGE" ]]; then [[ -v BO_BASE_BI ]] || return 125; printf '%s\n' "$BO_BASE_BI"; return 0; fi
        v=BOB_${6:0:12}; if [[ -v $v ]]; then printf '%s\n' "${!v}"; return 0; fi
        [[ -v BOB_DEFAULT ]] || return 125; printf '%s\n' "$BOB_DEFAULT"; return 0
      fi
      # the base image's ID after the go-live: BO_BASE_ID (unset = inspect fails)
      if [[ "$1 $2 $3 $4 $5 $6" == "podman image inspect --format {{.Id}} $IMAGE" ]]; then
        [[ -v BO_BASE_ID ]] || return 125; printf '%s\n' "$BO_BASE_ID"; return 0
      fi
      # stale_images_notice's listing (BO-3): BO_IMAGES ('ID repository' lines, printf %b)
      if [[ "$*" == *" podman images --no-trunc --format {{.ID}} {{.Repository}}" ]]; then printf '%b' "${BO_IMAGES-}"; fi
      return 0
    }
    source "$BO/step7.sh" ) >"$BO/out" 2>&1
  rc=$?
  ( cd "$BO/conf" && find . -type f -exec sha256sum {} + | LC_ALL=C sort ) >"$BO/conf.after"
}
# only read-only podman calls: the pins label of the plugin images, the base image's ID (BO-3) – no
# build, tag, untag, rmi, diff, run, mount; BO-12 item 7 (G6 S-sonnet.3): plus stale_build_containers'
# 'ps -a --external' (it removes only leftover build containers; the stub lists none)
only_pins_inspects() {
  ! grep -vxF -e "podman image inspect --format {{index .Labels \"claude-box.pins\"}} $BOID1" \
              -e "podman image inspect --format {{index .Labels \"claude-box.pins\"}} $BOID2" \
              -e "podman image inspect --format {{index .Labels \"claude-box.pins\"}} localhost/claude-box" \
              -e "podman image inspect --format {{index .Labels \"claude-box.base-inputs\"}} $BOID1" \
              -e "podman image inspect --format {{index .Labels \"claude-box.base-inputs\"}} $BOID2" \
              -e "podman image inspect --format {{index .Labels \"claude-box.base-inputs\"}} localhost/claude-box" \
              -e "podman image inspect --format {{.Id}} localhost/claude-box" \
              -e "timeout --kill-after=5 30 podman images --no-trunc --format {{.ID}} {{.Repository}}" \
              -e "timeout --kill-after=5 30 podman ps -a --external --no-trunc --format {{.ID}} {{.ImageID}} {{.Names}} {{.Status}}" "$BO/trace" | grep -q .
}
npins() { grep -cE "^podman image inspect --format \{\{index .Labels \"claude-box.pins\"\}\} ($BOID1|$BOID2)\$" "$BO/trace"; }   # plugin images only
unchanged() { cmp -s "$BO/conf.before" "$BO/conf.after" && [[ -s $BO/conf.before ]]; }
s7 1 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7, pins changed: skipped line, exit 0, ends with the start hint" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' '7 · --base-only: step 7 skipped – no plugin image built, verified or removed;' \
   && [[ \$(tail -1 '$BO/out') == 'Start with: claude-box-start' ]]"
check "base-only step 7, pins changed: no plugin build/verify/remove call in the trace" "$BO/trace" eval \
  "only_pins_inspects && [[ \$(npins) == 2 ]]"
check "base-only step 7, pins changed: project-images, project-manifests, project-plugins unchanged" "$BO/conf.after" unchanged
check "base-only step 7, pins changed: the old-pins project listed with the fix, the other usable" "$BO/out" eval \
  "has '$BO/out' 'plugin images with old pins or base inputs (1)' && grep -qxF \"    alpha (${BOID1:0:12}, pins: $BO_OLD)\" '$BO/out' \
   && grep -qxF '    fix: sudo claude-box-setup --plugins-only' '$BO/out' && has '$BO/out' 'pins and base inputs equal for: beta – start runs these plugin images' \
   && ! grep -qF \"    beta (\" '$BO/out'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7, pins unchanged: 'none' with old pins, both named usable, no fix line" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' '7 · plugin images with old pins or base inputs: none' && has '$BO/out' 'pins and base inputs equal for: alpha beta – start runs these plugin images' \
   && ! has '$BO/out' 'fix: sudo' && only_pins_inspects && unchanged"
# BO-7 item 2 (closes the cross-run residual of BO-4 F.1): run A is a --base-only run that changes the
# base's input files (its label: BO_BI, the plugin images still carry BO_BI_OLD) – they are listed with
# the fix; run B is fully cached (ID unchanged) – the labels are kept with the images, so they are
# listed again, no '✓' (at 1d2d6d6 run B printed the '✓')
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_ID=$BOIDC BOB_DEFAULT=$BO_BI_OLD
cp -- "$BO/out" "$BO/out-runA"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" base_prev_id=$BOIDC BO_BASE_ID=$BOIDC BOB_DEFAULT=$BO_BI_OLD
bi_listed() {  # bi_listed OUT – both projects listed with their old base inputs and the fix, no '✓'
  has "$1" '7 ! plugin images with old pins or base inputs (2)' \
    && grep -qxF "    alpha (${BOID1:0:12}, base inputs: $BO_BI_OLD)" "$1" && grep -qxF "    beta (${BOID2:0:12}, base inputs: $BO_BI_OLD)" "$1" \
    && grep -qxF "    the base image's base inputs: $BO_BI" "$1" && grep -qxF '    fix: sudo claude-box-setup --plugins-only' "$1" \
    && ! has "$1" '7 ✓' && ! has "$1" 'base inputs equal for'
}
check "base-only step 7 (BO-7 item 2): run A changed the base inputs -> both listed with the fix" "$BO/out-runA" bi_listed "$BO/out-runA"
check "base-only step 7 (BO-7 item 2): run B cached (ID unchanged) -> still listed, no '✓' (cross-run, BO-4 F.1)" "$BO/out" eval \
  "(( rc == 0 )) && bi_listed '$BO/out' && only_pins_inspects && unchanged"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" base_prev_id=$BOIDC BO_BASE_ID=$BOIDC "BOB_${BOID1:0:12}="
check "base-only step 7 (BO-7 item 2): a plugin image without the label (built before it) -> listed (fail closed, as start)" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'plugin images with old pins or base inputs (1)' \
   && grep -qxF \"    alpha (${BOID1:0:12}, base inputs: none – built before this label)\" '$BO/out' && has '$BO/out' 'pins and base inputs equal for: beta'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" "BOB_${BOID1:0:12}=<no value>" BOB_DEFAULT=__unset__
check "base-only step 7 (BO-7 item 2): '<no value>' and an unreadable base-inputs label count as missing" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'plugin images with old pins or base inputs (2)' && [[ \$(grep -c 'base inputs: none – built before this label' '$BO/out') == 2 ]]"
s7 1 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW" BOB_DEFAULT=$BO_BI_OLD
check "base-only step 7 (BO-7 item 2): pins and base inputs both old -> named by the pins (as start checks them first)" "$BO/out" eval \
  "(( rc == 0 )) && grep -qxF \"    alpha (${BOID1:0:12}, pins: $BO_OLD)\" '$BO/out' && grep -qxF \"    beta (${BOID2:0:12}, base inputs: $BO_BI_OLD)\" '$BO/out'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_BI=$BO_BI_OLD "BOB_${BOID1:0:12}=$BO_BI_OLD"
check "base-only step 7 (BO-7 item 2): base label != this run's base_inputs -> WARNING; lists follow the base label (as start)" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"7 ! WARNING: the base image localhost/claude-box carries the base-inputs label '$BO_BI_OLD', not this run's\" \
   && grep -qxF \"    beta (${BOID2:0:12}, base inputs: $BO_BI)\" '$BO/out' && has '$BO/out' 'pins and base inputs equal for: alpha'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_BI=__unset__
check "base-only step 7 (BO-7 item 2): base-inputs label of the base unreadable -> WARNING, every project listed" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"carries the base-inputs label '', not this run's\" && has '$BO/out' 'no readable label: start refuses every project' \
   && has '$BO/out' 'plugin images with old pins or base inputs (2)' && grep -qxF \"    the base image's base inputs: (none readable)\" '$BO/out'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7 (BO-7 item 2): labels equal, base ID unchanged -> '✓' names what is not compared (packages)" "$BO/out" eval \
  "(( rc == 0 )) && grep -qxF '7 ✓ pins and base inputs equal for: alpha beta – start runs these plugin images; they have this base'\\''s' '$BO/out' \
   && has '$BO/out' 'Not compared: packages' && has '$BO/out' 'after a --base-only --update run: sudo claude-box-setup --plugins-only' \
   && ! has '$BO/out' 'as far as this run can tell' && ! has '$BO/out' 'WARNING'"
check "README (BO-7 item 4): --base-only – two labels, pins first, across runs; the ID comparison only for packages" - eval \
  "grep -qF 'therefore compares each \`project-images\` entry'\''s two labels with the live base image'\''s labels – what' '$HERE/../README.md' \
   && grep -qF 'empty template – in no mode – but says to put it back). The labels stay with the images, so this' '$HERE/../README.md' \
   && grep -qF 'holds across runs: a later cached \`--base-only\` run lists those projects again.' '$HERE/../README.md' \
   && grep -qF '(the \`--update\` refresh) and the Claude installer'\''s payload. So setup still compares the base' '$HERE/../README.md' \
   && ! grep -qF 'as far as this run can tell' '$HERE/../README.md'"
check "README (BO-7 item 4): T7b – the base-inputs label, refused without it (fail closed), the fix, what a first full run does" - eval \
  "grep -qF -- '- then the same for the \`claude-box.base-inputs\` label: setup sets it on the base image and on' '$HERE/../README.md' \
   && grep -qF 'So is one **without** the label (built by a setup older than it): fail closed.' '$HERE/../README.md' \
   && grep -qF 'this version, the first full \`sudo claude-box-setup\` rebuilds every plugin project anyway' '$HERE/../README.md' \
   && grep -qF 'with other pins or other input files than the script'\''s' '$HERE/../README.md'"
check "README (BO-7 item 4): T7b freshness names what the labels do NOT cover" - eval \
  "grep -qF 'refused across runs too. NOT covered: what the builds download – packages (the \`--update\`' '$HERE/../README.md' \
   && grep -qF 'that podman sets it from \`--build-arg BASE_INPUTS\` is unmeasured' '$HERE/../README.md'"
check "README (BO-7 item 4): items 1 and 3 – project-images before step 1, 'no mapping file', start's missing-file text, the version-run failure" - eval \
  "grep -qF 'step 7 says \`no mapping file\`, then a notice' '$HERE/../README.md' \
   && grep -qF 'a bad one aborts before anything changes (\`--base-only\` only reports it, in step 7).' '$HERE/../README.md' \
   && grep -qF 'If \`project-plugins\` is missing altogether, start says so first' '$HERE/../README.md' \
   && grep -qF 'a run that fails is reported with podman' '$HERE/../README.md'"
# BO-3 F.1, kept by BO-7 item 2 for what the labels do not see (packages: --update, a rebuild without
# cache): labels equal but the base image's ID changed in this run (or cannot be read) -> '!' + rebuild
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_ID=$BOIDC
check "base-only step 7, labels equal, base ID changed: '7 !' with the rebuild, no '✓'" "$BO/out" eval \
  "(( rc == 0 )) && grep -qxF \"7 ! pins and base inputs equal for: alpha beta, but this run changed the base image (${BOIDB:0:12} → ${BOIDC:0:12}):\" '$BO/out' \
   && grep -qxF \"    runs them with the packages of their own last build; to refresh them: sudo claude-box-setup --plugins-only\" '$BO/out' \
   && has '$BO/out' 'same input files, other layers (the --update package refresh' && ! has '$BO/out' '7 ✓' \
   && only_pins_inspects && unchanged"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" base_prev_id=
check "base-only step 7, labels equal, base ID before unknown: '7 !' (cannot be read), no '✓'" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"7 ! pins and base inputs equal for: alpha beta, but the base image's ID before or after this run cannot be read (before: none, after: ${BOIDB:0:12}):\" \
   && has '$BO/out' 'to refresh them: sudo claude-box-setup --plugins-only' && ! has '$BO/out' '7 ✓' && unchanged"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" base_prev_id=$BOIDC BO_BASE_ID=
check "base-only step 7, labels equal, base ID after empty: '7 !', no '✓'" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"(before: ${BOIDC:0:12}, after: none):\" && ! has '$BO/out' '7 ✓' && unchanged"
s7 1 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_ID=$BOIDC
check "base-only step 7, base ID changed + one old pin: old-pins list and '!' for the other" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'plugin images with old pins or base inputs (1)' && has '$BO/out' '7 ! pins and base inputs equal for: beta, but this run changed the base image' \
   && ! has '$BO/out' '7 ✓'"
check "base-only: the base image's ID is read before the go-live (outside step 7), compared after it" - eval \
  "l0=\$(grep -nxF 'base_prev_id=\$(inspect_id \"\$IMAGE\" 2>/dev/null) || base_prev_id=\"\"' '$SETUP' | cut -d: -f1); \
   l1=\$(grep -nxF 'as_claude podman tag \"\$IMAGE:new\" \"\$IMAGE\"' '$SETUP' | cut -d: -f1); \
   l2=\$(grep -n '^# STEP 7 – plugin images' '$SETUP' | cut -d: -f1); \
   [[ -n \$l0 && -n \$l1 && -n \$l2 ]] && (( l0 < l1 && l1 < l2 )) && grep -qF '[[ -n \$base_id && \$base_id == \"\$prev\" ]]' '$S7'"
# BO-3 F.5: the plugin images are compared with the live base image's label (what start compares);
# a base label other than pins_str is a loud warning
s7 1 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW" "BO_BASE_PINS=$BO_OLD"
check "base-only step 7 (F.5): base label != pins_str -> WARNING; lists follow the base label (as start)" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"7 ! WARNING: the base image localhost/claude-box carries the pins label '$BO_OLD', not this run's pins\" \
   && has '$BO/out' 'plugin images with old pins or base inputs (1)' && grep -qxF \"    beta (${BOID2:0:12}, pins: $BO_NEW)\" '$BO/out' \
   && grep -qxF \"    the base image's pins: $BO_OLD\" '$BO/out' && has '$BO/out' 'pins and base inputs equal for: alpha – start runs these plugin images'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_BASE_PINS=__unset__
check "base-only step 7 (F.5): base label unreadable -> WARNING, every project listed (start refuses all)" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"carries the pins label '', not this run's pins\" \
   && has '$BO/out' 'no readable label: start refuses every project' && has '$BO/out' 'plugin images with old pins or base inputs (2)' \
   && grep -qxF \"    the base image's pins: (none readable)\" '$BO/out' && ! has '$BO/out' 'base inputs equal for'"
s7 1 "BOP_${BOID1:0:12}=<no value>" "BOP_${BOID2:0:12}=$BO_NEW" "BO_BASE_PINS=<no value>"
check "base-only step 7 (F.5): base label '<no value>' counts as missing – no match with a '<no value>' plugin" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'no readable label: start refuses every project' && has '$BO/out' 'plugin images with old pins or base inputs (2)'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7 (F.5) control: base label == pins_str -> no WARNING" "$BO/out" eval \
  "(( rc == 0 )) && ! has '$BO/out' 'WARNING' && has '$BO/out' 'pins and base inputs equal for: alpha beta'"

# BO-3 F.4: the lists are entries of project-images; start also needs the mapping line
s7 1 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7 (F.4): the lists are named as project-images entries, start also needs the mapping line" "$BO/out" eval \
  "(( rc == 0 )) && [[ \$(grep -cxF \"    (these are entries of $BO/conf/project-images; start also needs a project's mapping line in $BO/conf/project-plugins)\" '$BO/out') == 1 ]]"

# BO-3 F.3: step 7 under --base-only names a missing project-plugins once (plugin images exist)
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_RM_PP=1
check "base-only step 7 (F.3): project-plugins missing, plugin images exist -> one notice: put it back" "$BO/out" eval \
  "(( rc == 0 )) && [[ \$(grep -c 'project-plugins does not exist' '$BO/out') == 1 ]] \
   && has '$BO/out' 'Put it back from your reviewed copy' && has '$BO/out' 'no project is unmapped' \
   && has '$BO/out' 'or create it on purpose: an EMPTY file with the line' && has '$BO/out' 'unmap-all' && ! has '$BO/out' 'writes the empty template' \
   && [[ ! -e '$BO/conf/project-plugins' ]] && only_pins_inspects"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7 (F.3) control: project-plugins present -> no such notice" "$BO/out" eval \
  "(( rc == 0 )) && ! has '$BO/out' 'does not exist'"
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" BO_DANGLE_PP=1
check "base-only step 7 (BO-5 item 3): a dangling project-plugins symlink counts as present -> no 'does not exist' notice" "$BO/out" eval \
  "(( rc == 0 )) && ! has '$BO/out' 'does not exist' && [[ -L '$BO/conf/project-plugins' && ! -e '$BO/pp-target' ]]"

# BO-3 F.2: the read-only stale_images_notice runs under --base-only (the base image and the
# project-images entries are kept out of it); stale_build_containers (podman ps, rm) does not
BOIDD=$(printf 'd%.0s' {1..64}) BOIDE=$(printf 'e%.0s' {1..64})
s7 1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW" \
  "BO_IMAGES=$BOID1 localhost/claude-box-p-aa:alpha\nsha256:$BOIDB localhost/claude-box\n$BOIDD <none>\nsha256:$BOIDE localhost/claude-box-p-aa:gone\n$BOID2 localhost/claude-box-p-bb:beta\n"
check "base-only step 7 (F.2): stale images listed – not the base image, not the project-images entries" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' \"7 · notice: 2 image(s) in no project's entry\" && grep -qxF \"    $BOIDD\" '$BO/out' \
   && grep -qxF \"    $BOIDE\" '$BO/out' && ! grep -qxF \"    $BOIDB\" '$BO/out' && ! grep -qxF \"    $BOID1\" '$BO/out' \
   && has '$BO/out' 'remove one with: sudo -u claude podman rmi <ID>' && [[ \$(tail -1 '$BO/out') == 'Start with: claude-box-start' ]]"
check "base-only step 7 (F.2; BO-12 item 7): no image removed – no rm/rmi/untag; leftover build containers looked up (ps -a --external)" "$BO/trace" eval \
  "only_pins_inspects && grep -qF ' podman images --no-trunc ' '$BO/trace' && grep -qF ' podman ps -a --external ' '$BO/trace' && ! grep -qE ' podman (rm|rmi|untag) ' '$BO/trace' && unchanged"
s7 1 "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7: an image whose label cannot be read counts as old pins" "$BO/out" eval \
  "(( rc == 0 )) && grep -qxF \"    alpha (${BOID1:0:12}, no pins label readable – image missing?)\" '$BO/out' \
   && has '$BO/out' 'plugin images with old pins or base inputs (1)' && only_pins_inspects && unchanged"
s7 1 "BOP_${BOID1:0:12}=" "BOP_${BOID2:0:12}=<no value>"
check "base-only step 7: an empty or '<no value>' label counts as old pins (as in start)" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'plugin images with old pins or base inputs (2)' && ! has '$BO/out' 'base inputs equal for' && unchanged"
s7 1 RP_FAIL=1 "BOP_${BOID1:0:12}=$BO_NEW" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only step 7: a project-images failing root_policy is reported, not read, no abort" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'is not a root-owned file nobody else can write – not read, pins not compared' \
   && only_pins_inspects && [[ \$(npins) == 0 ]] && ! grep -qF ' podman images ' '$BO/trace' && unchanged"
s7nf() {  # step 7 without a project-images file
  s7 1 "BOP_${BOID1:0:12}=$BO_NEW"   # (fills conf; then rerun with the file removed)
  rm -f -- "$BO/conf/project-images"
  ( cd "$BO/conf" && find . -type f -exec sha256sum {} + | LC_ALL=C sort ) >"$BO/conf.before"
  : >"$BO/trace"
  ( T; set -e; export TMPDIR=$BO/tmpd
    CONF=$BO/conf PROJECT_IMAGES=$BO/conf/project-images PROJECT_MANIFESTS=$BO/conf/project-manifests
    DEBIAN_REF=x CLAUDE_VERSION=1 INSTALL_SH_URL=u INSTALL_SH_SHA256=s base_only=1 plugins_only=0
    IMAGE=localhost/claude-box U=claude CLEANUP_TIMEOUT=30 CHECK_KILL_AFTER=5 PROJECT_PLUGINS=$BO/conf/project-plugins
    root_policy() { return 0; }
    as_claude() {
      printf '%s\n' "$*" >>"$BO/trace"
      if [[ "$*" == *" podman images --no-trunc --format {{.ID}} {{.Repository}}" ]]; then printf '%s localhost/claude-box-p-x:old\n' "$BOID1"; fi
      return 0
    }
    source "$BO/step7.sh" ) >"$BO/out" 2>&1
  rc=$?
  ( cd "$BO/conf" && find . -type f -exec sha256sum {} + | LC_ALL=C sort ) >"$BO/conf.after"
}
s7nf
check "base-only step 7: no project-images -> 'none', only read-only podman calls, nothing written" "$BO/out" eval \
  "(( rc == 0 )) && has '$BO/out' 'plugin images with old pins or base inputs: none (no ' && [[ ! -e '$BO/conf/project-images' ]] \
   && only_pins_inspects && [[ \$(npins) == 0 ]] && unchanged"
check "base-only step 7 (BO-3 F.2): no project-images -> stale_images_notice still runs" "$BO/out" eval \
  "has '$BO/out' \"7 · notice: 1 image(s) in no project's entry\" && grep -qxF \"    $BOID1\" '$BO/out' && ! has '$BO/out' 'these are entries of'"
# control: the same harness without --base-only runs step 7 (podman calls beyond the pins label)
s7 0 "BOP_${BOID1:0:12}=$BO_OLD" "BOP_${BOID2:0:12}=$BO_NEW"
check "base-only control: without --base-only the harness reaches step 7's podman calls (incl. a build)" "$BO/trace" eval \
  "! has '$BO/out' 'step 7 skipped' && grep -qF 'podman ps -a --external' '$BO/trace' && grep -qF ' podman build ' '$BO/trace' && ! only_pins_inspects"
# BO-5 item 2 (BO-4 F.2): full runs with project-images present and project-plugins missing. Per
# run, as committed: the snapshot block, step 6's template block, step 7 – in one config folder
# kept between the runs. Run 1 must not create the empty template, so run 2 unmaps nothing either
# (at e4ae457 run 1 wrote it and run 2 unmapped every project: untag/rmi, record archived).
fr_init() {  # fr_init images|none – a config folder with a plugin project (or a first install)
  rm -rf -- "$BO/fr"; mkdir -p "$BO/fr"
  if [[ $1 == images ]]; then
    mkdir -p "$BO/fr/project-manifests"
    printf '# Generated by claude-box-setup\nalpha: %s\n' "$BOID1" >"$BO/fr/project-images"
    printf 'image: %s (localhost/claude-box-p-0123456789abcdef:alpha)\n' "$BOID1" >"$BO/fr/project-manifests/alpha"
  fi
}
fr() {  # fr N – full run N on $BO/fr; output $BO/fr-out.N, podman trace $BO/fr-trace.N
  local n=$1
  : >"$BO/fr-trace.$n"
  ( T; set -e; export TMPDIR=$BO/tmpd
    CONF=$BO/fr PROJECT_IMAGES=$BO/fr/project-images PROJECT_MANIFESTS=$BO/fr/project-manifests
    PROJECT_PLUGINS=$BO/fr/project-plugins PLUGIN_DIR=$BO/fr/plugins IMAGE=localhost/claude-box U=claude
    DEBIAN_REF=${BO_NEW%% *} CLAUDE_VERSION=2.1.400 INSTALL_SH_URL=https://claude.ai/install.sh INSTALL_SH_SHA256=0123
    CLEANUP_TIMEOUT=30 CHECK_KILL_AFTER=5 BUILD_TIMEOUT=7200 BUILD_KILL_AFTER=60 build_flags=() tmp="" pwork=""
    ctx=$BO/ctx base_only=0 plugins_only=0 devices_only=0 base_prev_id=$BOIDB
    REVIEWED_ROOT=/srv/claude-reviewed WORK_ROOT=/srv/claude-work   # BO-9: SDL's unquoted template expands them
    root_policy() { return 0; }; install() { :; }; chown() { :; }
    getent() { echo "claude:x:1000:1000::$BO/home:/bin/sh"; }; df() { printf 'Avail\n999999999999\n'; }
    as_claude() {
      printf '%s\n' "$*" >>"$BO/fr-trace.$n"
      if [[ "$1 $2 $3 $4 $5 $6" == "podman image inspect --format {{.Id}} $IMAGE" ]]; then printf '%s\n' "$BOIDB"; fi
      return 0
    }
    source "$BO/snap.sh"; rm -rf -- "$snap"
    source "$BO/tpl.sh"
    echo "MAPPING_PRESENT=$MAPPING_PRESENT"
    source "$BO/step7.sh" ) >"$BO/fr-out.$n" 2>&1
  rc=$?
}
unmapped_calls() { grep -qE '^podman (untag|rmi)( |$)' "$1" || grep -qE ' podman (untag|rmi) ' "$1"; }
fr_init images
fr 1; rc1=$rc; fr 2; rc2=$rc
check "full run (BO-5 item 2): project-images present, project-plugins missing -> run 1 creates no template" "$BO/fr-out.1" eval \
  "(( rc1 == 0 )) && [[ ! -e '$BO/fr/project-plugins' && ! -L '$BO/fr/project-plugins' ]] && grep -qx 'MAPPING_PRESENT=0' '$BO/fr-out.1'"
check "full run (BO-5 item 2): ... then a second run -> no unmap: no untag/rmi in its trace, entry and record kept" "$BO/fr-trace.2" eval \
  "(( rc2 == 0 )) && grep -qx 'MAPPING_PRESENT=0' '$BO/fr-out.2' && ! unmapped_calls '$BO/fr-trace.2' && ! unmapped_calls '$BO/fr-trace.1' \
   && ! has '$BO/fr-out.2' 'is no longer mapped' && grep -qx \"alpha: $BOID1\" '$BO/fr/project-images' && [[ -f '$BO/fr/project-manifests/alpha' ]] \
   && [[ \$(tail -1 '$BO/fr-out.2') == 'Start with: claude-box-start' ]]"
fr_notice() {  # fr_notice OUT – exactly one notice: missing, not created, nothing unmapped, put back / on purpose
  [[ $(grep -c 'project-plugins does not exist' "$1") == 1 ]] && has "$1" 'does not exist – not created, plugin images exist' \
    && has "$1" 'no project is unmapped (images and records kept)' && has "$1" 'Put it back from your' \
    && has "$1" 'or create it on purpose: an EMPTY file with the line' && has "$1" 'unmap-all' && ! has "$1" 'writes the empty template'
}
check "full run (BO-5 item 2): one notice per run – missing, not created, nothing unmapped, put it back or create it on purpose" "$BO/fr-out.2" eval \
  "fr_notice '$BO/fr-out.1' && fr_notice '$BO/fr-out.2'"
fr_nomap() {  # fr_nomap OUT – the '·' line instead of the '✓', before the notice
  grep -qxF '7 · plugins: no mapping file (see the notice below)' "$1" && ! has "$1" '7 ✓ plugins: no project mapped' \
    && (( $(lineof "$1" '7 · plugins: no mapping file') < $(lineof "$1" 'project-plugins does not exist') ))
}
check "BO-7 item 1 (BO-6 F.2): no mapping file, plugin images exist -> '7 · … no mapping file (see the notice below)', no '✓', notice after it" "$BO/fr-out.1" eval \
  "fr_nomap '$BO/fr-out.1' && fr_nomap '$BO/fr-out.2'"
fr_init none
fr 1
check "full run (BO-5 item 2) control: first install -> the template is written as before, no notice" "$BO/fr-out.1" eval \
  "(( rc == 0 )) && grep -qF '# Image plugins per project (claude-box-setup step 7)' '$BO/fr/project-plugins' && ! has '$BO/fr-out.1' 'does not exist'"
check "BO-7 item 1 (BO-6 F.2) control: first install (template written this run) keeps '7 ✓ plugins: no project mapped'" "$BO/fr-out.1" eval \
  "grep -qF '7 ✓ plugins: no project mapped (map one in $BO/fr/project-plugins)' '$BO/fr-out.1' && ! has '$BO/fr-out.1' 'no mapping file'"
check "base-only: --plugins-only and --base-only share one pins reader (image_pins); --base-only compares with the base label and pins_str" "$S7" eval \
  "[[ \$(grep -c '{{index .Labels \"claude-box.pins\"}}' '$SETUP') == 1 ]] && grep -qF 'bpins=\$(image_pins \"\$IMAGE\") || bpins=\"\"' '$S7' \
   && grep -qF 'ppins=\$(image_pins \"\${proj_image[\$p]}\") || ppins=\"\"' '$S7' && grep -qF 'elif [[ -z \$bpins || \$ppins != \"\$bpins\" ]]; then' '$S7' \
   && grep -qF 'pbi=\$(image_base_inputs \"\${proj_image[\$p]}\") || pbi=\"\"' '$S7' && grep -qF 'elif [[ -z \$bbi || \$pbi != \"\$bbi\" ]]; then' '$S7' \
   && grep -qF '    bpins=\$(image_pins \"\$IMAGE\") || bpins=\"\"' '$S7' && grep -qF '    if [[ \$bpins != \"\$pins_str\" ]]; then' '$S7' \
   && grep -qF '[[ \$bpins == \"\$pins_str\" ]]' '$S7'"
check "base-only: README documents --base-only and the stale-pins fix" - eval \
  "grep -qF 'sudo claude-box-setup --base-only' '$HERE/../README.md' && grep -qF 'until \`sudo claude-box-setup --plugins-only\` rebuilds it' '$HERE/../README.md'"
check "base-only: README – compared with the base image's label (F.5), lists are project-images entries (F.4), no template (F.3)" - eval \
  "grep -qF 'two labels with the live base image'\''s labels – what' '$HERE/../README.md' \
   && grep -qF 'the lists are \`project-images\` entries' '$HERE/../README.md' && grep -qF 'does not create' '$HERE/../README.md'"
check "README (BO-5 item 2): the empty template only on a first install, in no mode while plugin images exist" - eval \
  "grep -qF 'Setup writes the empty template of that file only on a first install' '$HERE/../README.md' \
   && grep -qF 'empty template – in no mode – but says to put it back' '$HERE/../README.md' \
   && grep -qF '(setup does not recreate it' '$HERE/../README.md'"
check "base-only: README – equal labels with a changed base ID are flagged; T7b freshness names --base-only" - eval \
  "grep -qF 'image'\''s ID before and after the go-live' '$HERE/../README.md' \
   && grep -qF 'equal-label projects with \`!\` only when that run changed the base image'\''s ID' '$HERE/../README.md'"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
