#!/usr/bin/env bash
# =============================================================================
#  tests/plugin-mock.sh – checks the podman-free parts of the image plugins (claude-box-setup
#  step 7, T7a) and start's session command line. No root, no network, no podman; writes only
#  to a mktemp directory that is removed at the end.
#  Run from anywhere:  bash tests/plugin-mock.sh      (exit 0 = all PASS)
#
#  Like tests/serial-mock.sh, the functions under test are cut out of the scripts by name (never
#  copied here), so the test runs the code as committed. Covered: the @env deny list (via
#  parse_plugin), the rendered plugin Containerfile (rm -rf /etc/claude-code before the
#  managed-settings COPY, plugin layers before it, groupadd/useradd with 1000, CMD by absolute
#  path), the per-project image names, the stale-image filter for the cleanup hints, the
#  /etc/claude-code check, and (grep level) that start ends its podman run in
#  /usr/local/bin/claude and step 7 runs its checks. NOT covered: anything podman does –
#  build, verify run, tag/untag/rmi, 'podman images' output format, in_image results, df.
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
SETUP_FUNCS=(abort env_key_denied plugin_path_ok parse_plugin render_plugin_containerfile
             plugin_image_ref plugin_build_ref stale_plugin_ids claude_code_dir_ok)
: >"$TMP/setup.sh"
missing=()
for f in "${SETUP_FUNCS[@]}"; do
  extract "$SETUP" "$f" >"$TMP/fn" && [[ -s $TMP/fn ]] || missing+=("setup:$f")
  cat "$TMP/fn" >>"$TMP/setup.sh"
done
for v in PLUGIN_NAME_RE PLUGIN_IMAGE_PREFIX; do var "$SETUP" "$v" >>"$TMP/setup.sh" || missing+=("setup:$v"); done
# The base Containerfile: setup's heredoc written to $ctx/Containerfile that starts with
# 'ARG DEBIAN_REF' (the proxy's Containerfile is written the same way, from ALPINE_REF)
awk '/^cat > "\$ctx\/Containerfile" <<.EOF.$/ { on = 1; buf = ""; next }
     on && /^EOF$/ { if (buf ~ /^ARG DEBIAN_REF\n/) { printf "%s", buf; exit } on = 0; next }
     on { buf = buf $0 "\n" }' "$SETUP" >"$TMP/Containerfile.base"
[[ $(head -1 "$TMP/Containerfile.base") == 'ARG DEBIAN_REF' ]] || missing+=("setup:base Containerfile heredoc")
if (( ${#missing[@]} )); then
  echo "FAIL extract: not found: ${missing[*]}"; exit 1
fi
T() { declare -gA PL_VERSION=() PL_DEPENDS=() PL_APT=() PL_ENV=() PL_PATH=() PL_GIT=() PL_SHA=()
      PLUGIN_DIR=$TMP/plugins; source "$TMP/setup.sh"; }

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
         PATH HOME LD_PRELOAD HTTPS_PROXY NO_PROXY ANTHROPIC_API_KEY CLAUDE_CONFIG_DIR BOX_WIPE; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k rejected" "$TMP/env-$k" eval "[[ \$rc != 0 ]] && has '$TMP/env-$k' '@env may not set $k'"
done
for k in HELLO_GREETING GIT_AUTHOR_NAME NODE_PATH ENVIRONMENT UV_OFFLINE; do
  mkplugin e "# @env: $k=x"
  run "$TMP/env-$k" envtest
  check "env: $k accepted" "$TMP/env-$k" eval "[[ \$rc == 0 ]] && has '$TMP/env-$k' 'OK $k=x'"
done
# the shipped test plugin still parses
hellotest() { T; parse_plugin "$HERE/../plugins/hello.plugin" hello && echo "OK ${P_ENV[*]} ${P_PATH[*]}"; }
run "$TMP/hello" hellotest
check "env: plugins/hello.plugin parses" "$TMP/hello" eval \
  "[[ \$rc == 0 ]] && has '$TMP/hello' 'OK HELLO_GREETING=hello-from-the-hello-plugin /opt/hello/bin'"

# ---- 2. the rendered plugin Containerfile
render() {
  T; parse_plugin "$HERE/../plugins/hello.plugin" hello
  PL_VERSION[hello]=$P_VERSION PL_APT[hello]=${P_APT[*]} PL_ENV[hello]=${P_ENV[*]}
  PL_PATH[hello]=${P_PATH[*]} PL_GIT[hello]=${P_GIT[*]} PL_SHA[hello]=0000
  render_plugin_containerfile "$TMP/Containerfile.base" hello
}
run "$TMP/cf" render
RM='RUN /bin/rm -rf /etc/claude-code'
COPYMS='COPY managed-settings.json /etc/claude-code/managed-settings.json'
MKD='RUN mkdir -p /etc/claude-code/.claude/agents /etc/claude-code/managed-settings.d /etc/claude-box/team'
USR='RUN groupadd -g 1000 box && useradd -m -u 1000 -g 1000 box'
l_rm=$(line "$TMP/cf" "$RM") l_copy=$(line "$TMP/cf" "$COPYMS") l_mkd=$(line "$TMP/cf" "$MKD")
l_layer=$(line "$TMP/cf" 'COPY plugins/hello.plugin /opt/hello/.plugin')
l_env=$(line "$TMP/cf" 'ENV PATH=/opt/hello/bin:$PATH')
check "cf: renders" "$TMP/cf" eval "[[ \$rc == 0 ]]"
check "cf: rm -rf /etc/claude-code exactly once" "$TMP/cf" eval "[[ \$(grep -cxF -- '$RM' '$TMP/cf') == 1 ]]"
check "cf: rm directly before the managed-settings COPY" "$TMP/cf" eval \
  "[[ -n '$l_rm' && -n '$l_copy' ]] && (( l_rm + 1 == l_copy ))"
check "cf: plugin layer and plugin PATH before the rm, mkdir after the COPY" "$TMP/cf" eval \
  "[[ -n '$l_layer' && -n '$l_env' && -n '$l_mkd' ]] && (( l_layer < l_rm && l_env < l_rm && l_copy < l_mkd ))"
check "cf: nothing writes /etc/claude-code before the rm" "$TMP/cf" eval \
  "[[ -n '$l_rm' ]] && ! head -n $((l_rm - 1)) '$TMP/cf' | grep -v '^#' | grep -q /etc/claude-code"
check "cf: box created with UID and GID 1000" "$TMP/cf" eval \
  "[[ \$(grep -cxF -- '$USR' '$TMP/cf') == 1 ]] && ! grep -qE '^RUN useradd -m -u 1000 box\$' '$TMP/cf'"
check "cf: CMD by absolute path" "$TMP/cf" eval "has '$TMP/cf' 'CMD [\"/usr/local/bin/claude\"]' && ! has '$TMP/cf' 'CMD [\"claude\"]'"
check "cf (base): rm before the COPY there too" "$TMP/Containerfile.base" eval \
  "(( \$(line '$TMP/Containerfile.base' '$RM') + 1 == \$(line '$TMP/Containerfile.base' '$COPYMS') ))"

# ---- 3. image names: per project
names() {
  T
  echo "A=$(plugin_image_ref 0123456789abcdef proj-a)"
  echo "B=$(plugin_image_ref 0123456789abcdef proj-b)"
  echo "NA=$(plugin_build_ref 0123456789abcdef proj-a)"
}
run "$TMP/names" names
check "tag: includes the project" "$TMP/names" has "$TMP/names" 'A=localhost/claude-box-p-0123456789abcdef:proj-a'
check "tag: same plugins, two projects -> different names" "$TMP/names" eval \
  "[[ \$(sed -n 's/^A=//p' '$TMP/names') != \$(sed -n 's/^B=//p' '$TMP/names') ]]"
check "tag: build name is in its own repository" "$TMP/names" has "$TMP/names" 'NA=localhost/claude-box-p-new-0123456789abcdef:proj-a'
# the longest project name setup accepts (64) stays within the 128-char tag limit (A6)
check "tag: project names are limited to 64 chars in setup" - grep -qF '${#BASH_REMATCH[1]} -le 64' "$SETUP"
check "tag: step 7 names the image by hash and project" - \
  grep -qF 'ptag=$(plugin_image_ref "$phash" "$proj") pnew=$(plugin_build_ref "$phash" "$proj")' "$SETUP"
check "tag: no fixed ':new' tag on the plugin name any more" - eval "! grep -qF 'ptag:new' '$SETUP'"
check "tag: hash comment no longer claims 'everything the image is built from'" - \
  eval "! grep -qF 'everything the image is built from' '$SETUP'"

# ---- 4. cleanup hints: stale_plugin_ids, never a bare prune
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

# ---- 5. /etc/claude-code check
ccd() { T; printf '%s\n' "$@" | claude_code_dir_ok; }
GOOD=(/etc/claude-code /etc/claude-code/managed-settings.json /etc/claude-code/CLAUDE.md
      /etc/claude-code/.claude /etc/claude-code/.claude/agents /etc/claude-code/managed-settings.d)
run "$TMP/ccd1" ccd "${GOOD[@]}"
check "ccd: exactly the expected tree -> ok" "$TMP/ccd1" eval "[[ \$rc == 0 ]]"
run "$TMP/ccd2" ccd "${GOOD[@]}" /etc/claude-code/managed-mcp.json
check "ccd: extra managed-mcp.json -> rejected" "$TMP/ccd2" eval "[[ \$rc != 0 ]]"
run "$TMP/ccd3" ccd "${GOOD[@]}" /etc/claude-code/.claude/agents/evil.md
check "ccd: extra agent file -> rejected" "$TMP/ccd3" eval "[[ \$rc != 0 ]]"
run "$TMP/ccd4" ccd "${GOOD[@]:1}"
check "ccd: missing entry -> rejected" "$TMP/ccd4" eval "[[ \$rc != 0 ]]"

# ---- 6. step 7 checks and start's command line (grep level: they need podman)
check "step7: command -v claude check" - grep -qF "pcmd=\$(in_image \"\$iid\" /bin/sh -c 'command -v claude')" "$SETUP"
check "step7: command -v result must be /usr/local/bin/claude" - grep -qF '[[ $pcmd == /usr/local/bin/claude ]]' "$SETUP"
check "step7: id -u / id -g checked for 1000" - eval \
  "grep -qF 'puid=\$(in_image \"\$iid\" /usr/bin/id -u)' '$SETUP' && grep -qF 'pgid=\$(in_image \"\$iid\" /usr/bin/id -g)' '$SETUP' \
   && grep -qF '[[ \$puid == 1000 && \$pgid == 1000 ]]' '$SETUP'"
check "step7: /etc/claude-code checked" - grep -qF 'claude_code_dir_ok <<< "$pcc"' "$SETUP"
# start: the last line of the podman run is the image by ID and claude by absolute path
awk '/^as_claude podman run --rm -it --pull=never/ { on = 1 } on { print } on && !/\\$/ { exit }' "$START" >"$TMP/run"
check "start: podman run ends in \"\$image_id\" /usr/local/bin/claude" "$TMP/run" eval \
  "[[ -s '$TMP/run' && \$(tail -1 '$TMP/run') == '  \"\$image_id\" /usr/local/bin/claude' ]]"
check "start: no session run of bare 'claude'" - eval "! grep -qE '\"\\\$image_id\" claude\$' '$START'"

echo
echo "bash $BASH_VERSION – $npass passed, $nfail failed"
(( nfail == 0 ))
