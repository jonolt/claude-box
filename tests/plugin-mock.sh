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
#  exit-code mapping, on_exit order and keep set, unmapped-project cleanup and archive), and (grep
#  level) that step 7 wires it together and start ends its podman run in /usr/local/bin/claude. The
#  facts script runs under dash and bash when installed. NOT covered: anything podman does – build,
#  diff output format, image mount/unshare, verify run, tag/untag/rmi semantics, 'podman images'
#  output, df; and the order of the step-7 calls (grep only).
# =============================================================================
set -uo pipefail
shopt -s inherit_errexit

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
START=$HERE/../claude-box-start
SETUP=$HERE/../claude-box-setup
TMP=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$TMP"' EXIT
npass=0 nfail=0

pass() { echo "PASS $1"; npass=$((npass + 1)); }
fail() { echo "FAIL $1"; nfail=$((nfail + 1)); [[ -z ${2:-} ]] || sed 's/^/     | /' "$2" | cat -v; }
check() { local n=$1 f=$2; shift 2; if "$@"; then pass "$n"; else fail "$n" "${f#-}"; fi; }
has()   { grep -qF -- "$2" "$1"; }
# line FILE TEXT – number of the first line that is exactly TEXT (empty if none)
line()  { grep -nxF -- "$2" "$1" | head -1 | cut -d: -f1; }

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
             plugin_image_ref plugin_build_ref plugin_sys_ref plugin_bod_ref stale_plugin_ids claude_code_dir_ok)
: >"$TMP/setup.sh"
missing=()
for f in "${SETUP_FUNCS[@]}"; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f")
  cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in PLUGIN_NAME_RE PLUGIN_IMAGE_PREFIX WRITES_ROOT_RE WRITES_NEVER; do var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v"); done
# The base Containerfile: setup's heredoc written to $ctx/Containerfile that starts with
# 'ARG DEBIAN_REF' (the proxy's Containerfile is written the same way, from ALPINE_REF)
awk '/^cat > "\$ctx\/Containerfile" <<.EOF.$/ { on = 1; buf = ""; next }
     on && /^EOF$/ { if (buf ~ /^ARG DEBIAN_REF\n/) { printf "%s", buf; exit } on = 0; next }
     on { buf = buf $0 "\n" }' "$SETUP" >"$TMP/Containerfile.base"
[[ $(head -1 "$TMP/Containerfile.base") == 'ARG DEBIAN_REF' ]] || missing+=("setup:base Containerfile heredoc")
if (( ${#missing[@]} )); then
  echo "FAIL extract: not found: ${missing[*]}"; exit 1
fi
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
         PIP_INDEX_URL PIP_CONFIG_FILE NPM_CONFIG_REGISTRY UV_INDEX_URL UV_OFFLINE; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k rejected" "$TMP/env-$k" eval "[[ \$rc != 0 ]] && has '$TMP/env-$k' '@env may not set $k'"
done
for k in HELLO_GREETING ENVIRONMENT IDF_PATH ZEPHYR_BASE NCS_VERSION; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k accepted" "$TMP/env-$k" eval "[[ \$rc == 0 ]] && has '$TMP/env-$k' 'OK $k=x'"
done
# the shipped test plugin still parses (and declares no @writes)
hellotest() { T; parse_plugin "$HERE/../plugins/hello.plugin" hello && echo "OK ${P_ENV[*]} ${P_PATH[*]} W=${P_WRITES[*]}."; }
run "$TMP/hello" hellotest
check "env: plugins/hello.plugin parses" "$TMP/hello" eval \
  "[[ \$rc == 0 ]] && has '$TMP/hello' 'OK HELLO_GREETING=hello-from-the-hello-plugin /opt/hello/bin W=.'"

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
         /etc/pip.conf /etc/pip /etc/uv /etc/npmrc /etc/gitattributes /etc/environment.d /etc/ld.so.preload; do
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
  "[[ \$(tail -3 '$FIN') == \$(printf '%s\\n' 'ENV HELLO_GREETING=hello-from-the-hello-plugin' 'ENV TWO_X=1' 'ENV PATH=/opt/hello/bin:/opt/two/bin:\$PATH') ]]"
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
check "cf (base): box created with UID and GID 1000" "$TMP/Containerfile.base" eval \
  "[[ \$(grep -cxF -- '$USR' '$TMP/Containerfile.base') == 1 ]] && ! grep -qE '^RUN useradd -m -u 1000 box\$' '$TMP/Containerfile.base'"
check "cf (base): rm before the COPY there too" "$TMP/Containerfile.base" eval \
  "(( \$(line '$TMP/Containerfile.base' '$RM') + 1 == \$(line '$TMP/Containerfile.base' '$COPYMS') ))"
check "cf (base): sys + final (minus FROM and plugin lines) give back the base" - eval \
  "cat '$TMP/Containerfile.base' >'$TMP/b1'; { grep -v -e 'apt-get install -y --no-install-recommends jq' -e '^# plugin hello: @apt' '$SYS'; \
   tail -n +2 '$FIN' | grep -v -e '^# plugin safe.directory entries' -e '^# plugin runtime settings' -e '^ENV HELLO_GREETING' -e '^ENV TWO_X' -e '^ENV PATH=/opt' | grep -vxF -- \"\$GITL\"; } >'$TMP/b2'; cmp -s '$TMP/b1' '$TMP/b2'"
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
chmod 755 "$TMP/stub/podman"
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
printf '%s  https://example.com/a.tgz\n' "$(printf 'a%.0s' {1..64})" >"$G/opt/hello/.downloads"
printf 'Package: jq\nStatus: install ok installed\nVersion: 1.7.1-3\n\nPackage: gone\nStatus: deinstall ok config-files\nVersion: 1\n' >"$G/var/lib/dpkg/status"
BBIN=$(sha256sum <"$G/usr/local/bin/claude" | cut -d' ' -f1) MS=$(sha256sum <"$G/etc/claude-code/managed-settings.json" | cut -d' ' -f1)
# the script runs under every POSIX shell available here (setup runs it with the host's /bin/sh)
FSHELLS=()
for sh in dash bash; do if command -v "$sh" >/dev/null; then FSHELLS+=("$(command -v "$sh")"); fi; done
echo "facts script shells: ${FSHELLS[*]}"
FSH=${FSHELLS[0]}
# facts DIR - run the script on the mock image DIR (with $FSH), then image_facts_ok on its output
facts() {
  T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"
  FACT_CPATHS=(/opt /usr /usr/share /var/tmp)
  mapfile -t fa < <(image_facts_args "$(printf 'f%.0s' {1..64})" hello wr)
  local src=0; MOCK_M=$1 "$FSH" "$TMP/facts.sh" "${fa[@]}" >"$TMP/facts.out" || src=$?; echo "script rc $src"
  FACT_BBIN=$BBIN FACT_MS=$MS
  image_facts_ok hello wr <"$TMP/facts.out" && echo "IMAGE OK size=${FACT_SIZE[hello]} apt=${FACT_APT[*]} dl=${FACT_DL[hello]}"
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
# names with a newline or ESC: one line each, sanitised; a forged "bin …" line cannot appear
okvariant odd-names "touch \"opt/hello/bin/\$(printf 'a\\nb')\" \"opt/hello/bin/\$(printf 'x\\033y')\" \"opt/hello/bin/\$(printf 'z\\nbin 0000')\"" \
  "grep -qxF 'pe hello a?b' \"\$TMP/f-odd-names-\${FSH##*/}.out\" && grep -qxF 'pe hello z?bin 0000' \"\$TMP/f-odd-names-\${FSH##*/}.out\" \
   && ! grep -q \$'\\e' \"\$TMP/f-odd-names-\${FSH##*/}.out\" && [[ \$(grep -c '^bin ' \"\$TMP/f-odd-names-\${FSH##*/}.out\") == 1 ]]"
done
FSH=${FSHELLS[0]}
# image_facts_ok alone: incomplete or unexpected output
fok() { T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"; FACT_CPATHS=(/opt /usr /usr/share /var/tmp)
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
nocdir() { T; load hello "$HERE/../plugins/hello.plugin"; load wr "$TMP/wr.plugin"; FACT_CPATHS=(/opt /usr /usr/share /var/tmp)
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
stub() {
  T; : >"$TMP/aslog"; AS_RC=() AS_OUT=() AS_ERR=() AS_LAYERS=()
  as_claude() {
    local r a="$*"
    if [[ $a == "podman image inspect --format {{range .RootFS.Layers}}{{println .}}{{end}} "* ]]; then
      for r in "${AS_LAYERS[@]}"; do
        if [[ ${a##* } == "${r%%=*}" ]]; then printf '%s\n' ${r#*=}; return 0; fi
      done
      return 125
    fi
    printf '%s\n' "$*" >>"$TMP/aslog"
    for r in "${AS_OUT[@]}"; do if [[ "$*" == ${r%%=*} ]]; then printf '%b' "${r#*=}"; fi; done
    for r in "${AS_ERR[@]}"; do if [[ "$*" == ${r%%=*} ]]; then printf '%b' "${r#*=}" >&2; fi; done
    for r in "${AS_RC[@]}"; do
      if [[ "$*" == ${r%=*} ]]; then return "${r##*=}"; fi
    done
    return 0
  }
  U=claude BUILD_TIMEOUT=7200
}
pb() { stub; AS_RC=("*podman build*=$1"); podman_build "test image" -t x .; echo "BUILD OK"; }
run "$TMP/pb0" pb 0
check "build: rc 0 -> ok, argv has the time limit" "$TMP/pb0" eval \
  "[[ \$rc == 0 ]] && has '$TMP/pb0' 'BUILD OK' && grep -qxF 'timeout --foreground --kill-after=60 7200 podman build -t x .' '$TMP/aslog'"
run "$TMP/pb1" pb 1
check "build: rc 1 -> failed, exit code named" "$TMP/pb1" eval "[[ \$rc != 0 ]] && has '$TMP/pb1' 'failed (podman build exit code 1)'"
run "$TMP/pb124" pb 124
check "build: rc 124 -> time limit, hint podman ps --external" "$TMP/pb124" eval \
  "[[ \$rc != 0 ]] && has '$TMP/pb124' 'did not finish within 7200 s' && has '$TMP/pb124' 'sudo -u claude podman ps --external'"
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
  "[[ \$rc == 0 && \$(sed -n '/^--\$/,\$p' '$TMP/oe' | tail -n +2) == \$(printf '%s\n' 'podman untag N:p N:p' 'podman untag B:p B:p' 'podman untag S:p S:p' \"podman rmi $I5\" \"podman rmi $I7\") ]] \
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
  "! grep -q 'podman rmi' '$TMP/oe5' && has '$TMP/oe5' 'kept: a parent of a kept image (or its layers could not be read)'"
oe7() { stub; AS_LAYERS=("$IB=L0" "$I6=L0 L1 L2"); tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5")
        proj_image=([live]=$I6) base_id=$IB; on_exit; echo "--"; cat "$TMP/aslog"; }
run "$TMP/oe7" oe7
check "on_exit: a build ID whose own layers cannot be read -> not removed (fail closed)" "$TMP/oe7" eval \
  "! grep -q 'podman rmi' '$TMP/oe7' && has '$TMP/oe7' 'build image 555555555555 kept'"
oe6() { stub; AS_LAYERS=("${LAYERS[@]}"); AS_RC=("podman rmi $I5=1" "podman rmi $I7=1")
        AS_ERR=("podman rmi $I5=Error: image has dependent child images\n" "podman rmi $I7=Error: image is in use by a container\n")
        tmp="" ctx="" snap="" pwork=""; building_tags=() building_ids=("$I5" "$I7"); proj_image=() base_id=$IB; on_exit; }
run "$TMP/oe6" oe6
check "rmi: podman's error line shown; no 'later' hint for an image with children, one for an image in use" "$TMP/oe6" eval \
  "has '$TMP/oe6' 'podman: Error: image has dependent child images' && ! has '$TMP/oe6' 'later: sudo -u claude podman rmi $I5' \
   && has '$TMP/oe6' 'podman: Error: image is in use by a container' && has '$TMP/oe6' 'later: sudo -u claude podman rmi $I7'"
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

# ---- 9. step 7 wiring and start's command line (grep level: they need podman)
S7=$TMP/step7; sed -n '/^# STEP 7 – plugin images/,$p' "$SETUP" >"$S7"
lineof() { grep -nF -- "$2" "$1" | head -1 | cut -d: -f1; }
check "step7: three builds; bodies and final with --pull=never" "$S7" eval \
  "grep -qF -- '-f \"\$pbuild/Containerfile.sys\" -t \"\$psys\"' '$S7' \
   && grep -qF 'podman_build \"\$pbod\" --pull=never' '$S7' && grep -qF 'podman_build \"\$pnew\" --pull=never' '$S7'"
check "step7: every podman build goes through podman_build (timeout)" - eval \
  "! grep -qE 'as_claude podman build' '$SETUP' && grep -qF 'timeout --foreground --kill-after=60 \"\$BUILD_TIMEOUT\" podman build' '$SETUP'"
check "step7: podman diff (by ID, with a time limit) -> bodies_diff_ok before the final build" "$S7" eval \
  "l1=\$(lineof '$S7' 'as_claude timeout --kill-after=30 \"\$CHECK_TIMEOUT\" podman diff \"\$bod_id\" \"\$sys_id\"'); l2=\$(lineof '$S7' 'bodies_diff_ok \"\${plist[@]}\"'); \
   l3=\$(lineof '$S7' 'podman_build \"\$pnew\"'); [[ -n \$l1 && -n \$l2 && -n \$l3 ]] && (( l1 < l2 && l2 < l3 ))"
check "step7: mounted-image checks via podman unshare, validated by image_facts_ok" "$S7" eval \
  "grep -qF 'as_claude timeout --kill-after=30 \"\$CHECK_TIMEOUT\" podman unshare /bin/sh -c \"\$(image_facts_sh)\" _ \"\${fargs[@]}\"' '$S7' \
   && grep -qF 'image_facts_ok \"\${plist[@]}\"' '$S7' && grep -qF 'FACT_CPATHS=(\"\${BODIES_C_PATHS[@]}\")' '$S7'"
check "step7: in_image only for claude --version (no in_image_root left)" - eval \
  "! grep -q 'in_image_root' '$SETUP' && [[ \$(grep -c 'in_image \"\$iid\"' '$S7') == 1 ]] \
   && grep -qF 'pversion=\$(in_image \"\$iid\" /usr/local/bin/claude --version) || pversion=\"\"' '$S7'"
check "step7: verify runs /bin/bash by absolute path" "$S7" grep -qF '"$1" /bin/bash "/opt/$2/.plugin" verify' "$S7"
check "step7: base binary checked before the project loop" "$S7" eval \
  "l1=\$(lineof '$S7' 'bbin=\$(sed -n'); l2=\$(lineof '$S7' 'for proj in \"\${PROJECTS[@]}\"; do'); [[ -n \$l1 && -n \$l2 ]] && (( l1 < l2 ))"
check "step7: --plugins-only compares the base image's pins label" "$S7" eval \
  "grep -qF '{{index .Labels \"claude-box.pins\"}}' '$S7' && grep -qF 'run setup without --plugins-only' '$S7'"
check "step7: abort cleans up by ID (on_exit), success untags sys and bodies" - eval \
  "grep -qF 'trap on_exit EXIT' '$SETUP' && grep -qF 'building_tags=(\"\$pnew\" \"\$pbod\" \"\$psys\") building_ids=()' '$S7' \
   && grep -qF 'building_ids=(\"\$iid\" \"\$bod_id\" \"\$sys_id\")' '$S7' \
   && grep -qF 'as_claude podman untag \"\$psys\" \"\$psys\"' '$S7' && grep -qF 'building_tags=() building_ids=()' '$S7' \
   && ! grep -qE 'rmi (-f|--force)' '$SETUP' && [[ \$(grep -c 'as_claude podman rmi' '$SETUP') == 1 ]]"
check "step7: unmapped projects leave the download baseline" "$S7" eval \
  "grep -qF 'is no longer mapped' '$S7' && grep -qF 'records+=(\"\$PROJECT_MANIFESTS/\$p\")' '$S7' && ! grep -qF 'find \"\$PROJECT_MANIFESTS\"' '$S7'"
check "step7: a failed or killed facts run unmounts the image before the abort" "$S7" eval \
  "l1=\$(lineof '$S7' 'as_claude podman unshare podman image unmount \"\$iid\" >/dev/null 2>&1 || true'); \
   l2=\$(lineof '$S7' 'the checks on the mounted image \$pnew did not run or timed out'); l0=\$(lineof '$S7' 'facts=\$(as_claude timeout'); \
   [[ -n \$l0 && -n \$l1 && -n \$l2 ]] && (( l0 < l1 && l1 < l2 ))"
check "step7: the input hash is a checked function" "$S7" grep -qF 'phash=$(plugin_input_hash "$pbuild" "$pins_str") || abort' "$S7"
# box-entry: rm and find by absolute path, PATH untouched
awk '/^cat > "\$ctx\/box-entry" <<.EOF.$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' "$SETUP" >"$TMP/box-entry"
check "box-entry: rm/find by absolute path, PATH not changed, exec \"\$@\" kept" "$TMP/box-entry" eval \
  "[[ -s '$TMP/box-entry' ]] && ! grep -vE '^[[:space:]]*#' '$TMP/box-entry' | grep -qE '(^|[;&|] *|then |-exec )(rm|find) ' \
   && ! grep -q 'PATH=' '$TMP/box-entry' && grep -qx 'exec \"\$@\"' '$TMP/box-entry'"
# start: the last line of the podman run is the image by ID and claude by absolute path
awk '/^as_claude podman run --rm -it --pull=never/ { on = 1 } on { print } on && !/\\$/ { exit }' "$START" >"$TMP/run"
check "start: podman run ends in \"\$image_id\" /usr/local/bin/claude" "$TMP/run" eval \
  "[[ -s '$TMP/run' && \$(tail -1 '$TMP/run') == '  \"\$image_id\" /usr/local/bin/claude' ]]"
check "start: no session run of bare 'claude'" - eval "! grep -qE '\"\\\$image_id\" claude\$' '$START'"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
