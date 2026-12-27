#!/usr/bin/env bash
# T8 Printed recovery lines: parse only – never run – and the copy pipe on test files.
# Run: bash <reviewed copy>/devtools/host-tests/t/T8.sh
# The fixtures are read from THIS tree (devtools/host-tests/lines/*.parse-only) and only parsed (-n).
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo zsh fish timeout head mkfifo sha256sum
ht_tree
L="${HT_DIR%/t}/lines"
# fixture hashes are a need: checked before anything is created
printf '%s\n' \
  "72d9795a670792d6dc43cffcd592b8b30ac2e6b078a7c181b3ca3993bca9cba3  ${L:?}/reinstall.parse-only" \
  "a0771920a04f17dbe8fcd318f58b021f0b15803fe59a3c90cd170d29a77a8bbd  ${L:?}/move-aside.parse-only" \
  "2a55627ace43ff1a06ea61b78835cf13ae027fdf4a72668331936acc0a3ab948  ${L:?}/cleanup.parse-only" |
  sha256sum -c --quiet - >/dev/null 2>&1 || need_add "fixtures-with-the-sha256-in-T8.sh($L)"
ht_begin T8
echo "fixture hashes OK ($L)"

echo "=== parse only (-n) – the fixtures are never run"
for t in reinstall:bash:0 reinstall:zsh:0 reinstall:fish:127 move-aside:bash:0 move-aside:zsh:0 move-aside:fish:127 cleanup:bash:0 cleanup:zsh:0 cleanup:fish:0; do
  f=${t%%:*}; rest=${t#*:}; sh=${rest%%:*}; w=${rest#*:}
  po=$(env -i PATH="$PATH" HOME=/nonexistent "$sh" -n "${L:?}/$f.parse-only" 2>&1)
  r=$?
  echo "$f $sh parse rc=$r (want $w) $(printf '%s' "$po" | head -c 300 | tr '\n' ' ')"
  [ "$r" = "$w" ] || fail "parse-$f-$sh"
done

echo "=== root's tools"
ht_sudo /bin/sh -c 'echo "root head: $(command -v head) $(head --version | head -1)"; echo "root timeout: $(command -v timeout) $(timeout --version | head -1)"; echo "root sh: $(readlink -f /bin/sh)"'
# what start's reinstall line relies on (claude-box-start fb36913 lines 363-364: "/root is root's alone, so nobody
# else can change or swap the copy"): /root owned by uid 0 and not writable for group or others – not a fixed mode
# (700 on Ubuntu, 750 elsewhere; HT-F5 B8)
RD=/root
rd=$(stat -c '%u %a %U' -- "$RD" 2>&1); echo "root dir: $rd"
ru=${rd%% *}; rm_=${rd#* }; rm_=${rm_%% *}
if [ "$ru" = 0 ] && [[ $rm_ =~ ^[0-7]{3,4}$ ]] && [ $(( 8#$rm_ & 8#022 )) = 0 ]; then
  echo "root dir: owner uid 0, not writable for group or others"
else
  fail root-dir
fi

echo "=== copy pipe on test files (sources in your scratch folder; targets are new files in root's own /root/ht-T8.XXXXXX)"
# root writes only inside its own new folder (as T2 does), never by path into a folder you own (HT-F5 B3)
R=$(ht_sudo mktemp -d /root/ht-T8.XXXXXX) || { R=; fail root-mktemp; }
[ -z "$R" ] || echo "created (root): $R"
if [ -n "$R" ] && ht_scratch; then
  s=$HT_SCRATCH
  P="${s:?}/plugins"
  mkdir -- "$P" || fail plugins-folder
  head -c 70000 /dev/urandom > "${P:?}/good.plugin" || fail make-good
  head -c 2200000 /dev/urandom > "${P:?}/big.plugin" || fail make-big
  ln -s /dev/zero "${P:?}/zero.plugin" || fail make-zero
  mkfifo "${P:?}/fifo.plugin" || fail make-fifo
  for t in good:"COPY OK" big:"not installed" zero:"not installed" fifo:"not installed"; do
    n=${t%%:*}; want=${t#*:}
    if [ -f "${P:?}/$n.plugin" ] && [ ! -L "${P:?}/$n.plugin" ]; then
      h=$(sha256sum < "${P:?}/$n.plugin" | cut -d' ' -f1)
    else
      h=$(printf x | sha256sum | cut -d' ' -f1)
    fi
    tt=$(ht_sudo mktemp "${R:?}/t.XXXXXX") || { fail "mktemp-$n"; continue; }
    SECONDS=0
    if [ -f "${P:?}/$n.plugin" ] && [ ! -L "${P:?}/$n.plugin" ] &&
       timeout 10 head -c 1048576 -- "${P:?}/$n.plugin" | ht_sudo /bin/sh -c 'cat >"$1" && chmod 644 "$1"' sh "$tt" &&
       echo "$h  $tt" | ht_sudo sha256sum -c - >/dev/null 2>&1; then
      res="COPY OK"
    else
      res="not installed"
    fi
    echo "$n: $res (${SECONDS}s)"
    [ "$res" = "$want" ] || fail "copy-$n"
  done
fi
# root's folder: one guarded rm -rf, only if every step passed (else it is named for you)
if [ -n "$R" ]; then
  if [ "$bad" = 0 ]; then
    case $R in
      /root/ht-T8.??????) ht_sudo rm -rf -- "${R:?}" && echo "removed (root): $R" || fail cleanup-root ;;
      *) echo "NOT REMOVED (unexpected path): '$R'"; fail cleanup-root ;;
    esac
  else
    echo "left for you: $R (remove: sudo /usr/bin/rm -rf -- '$R')"
  fi
fi
ht_end
