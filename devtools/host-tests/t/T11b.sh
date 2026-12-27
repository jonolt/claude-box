#!/usr/bin/env bash
# T11b Revoking the serial port does not read the USB (DFU) file – it breaks /etc/claude-box/usb-dfu
# on purpose (backup first, restore at the end or on hangup/Ctrl-C/TERM), and re-enables the serial
# port(s) afterwards (usb-serial backed up too and compared with the regenerated file).
# Run: bash <reviewed copy>/devtools/host-tests/t/T11b.sh
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo
# the setup both root runs use: resolved AS ROOT as T11a does it, checked with setup's step-0 rule and hashed as
# root (lib.sh HT_SETUP_WALK; HT-F5 B2) – nothing from your PATH; root re-runs the walk before it uses the path
sp= ssh= sw=
if [ -z "$need" ]; then
  sw=$(sudo /bin/sh -c "$HT_SETUP_WALK" sh 2>&1 </dev/null)
  case $sw in
    'ok '*) read -r _ _ sp ssh <<< "$sw" ;;
    *) need_add "root-only-claude-box-setup(${sw:-no-answer})" ;;
  esac
fi
if [ -z "$need" ]; then
  sudo sh -c 'test -f /etc/claude-box/usb-dfu && test ! -L /etc/claude-box/usb-dfu' || need_add "/etc/claude-box/usb-dfu(enable-a-USB-device-first)"
  sudo sh -c 'test -f /etc/claude-box/usb-serial' || need_add "/etc/claude-box/usb-serial(enable-a-serial-port-first)"
fi
ht_tree
ht_begin T11b
echo "setup (resolved as root, step-0 rule checked, hashed as root): ${sw#ok }"
echo "setup: $sp sha256 $ssh   (both root runs use this real path; RESULTS.md: T11b's tested subject)"

sudo /bin/bash -s -- "$o" "$sp" "$ssh" "$HT_SETUP_WALK" "$sw" <<'ROOT' || fail "root-part(see FAIL lines)"
# NOTE: this here-doc is root's script; every line below runs as root.
O=$1 SP=$2 SSH=$3 WALK=$4 SW=$5
f=/etc/claude-box/usb-dfu
sf=/etc/claude-box/usb-serial
rb=0; broken=0; serial_off=0; hb=; hr=; hs=; B=
cd / || exit 1
# The results folder must be the caller's (not root's) T11b folder: RESTORE.txt is written there.
ou=$(stat -c %u -- "$O" 2>/dev/null) || ou=
case $O in
  */host-results/T11b-*) [ -d "$O" ] && [ ! -L "$O" ] && [ -n "$ou" ] && [ "$ou" != 0 ] || { echo "FAIL results-folder-check (nothing changed)"; exit 1; } ;;
  *) echo "FAIL results-folder-check (nothing changed)"; exit 1 ;;
esac

# Serial entries, read as claude-box-setup fb36913 reads its stored list (entries(), line 207;
# tr -d '[:blank:]\r', line 2743) and checked as it checks --usb-serial values (SERIAL_RE,
# line 1635; at most SERIAL_MAX=4, line 1634). Any other line: refuse before changing anything.
SERIAL_RE='^([0-9a-fA-F]{4}:[0-9a-fA-F]{4})(:[A-Za-z0-9._:-]{1,64})?$'
mapfile -t ents < <(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$sf" | tr -d '[:blank:]\r')
echo "serial entries enabled before the test:"; printf '  %s\n' "${ents[@]}"
if [ "${#ents[@]}" -lt 1 ] || [ "${#ents[@]}" -gt 4 ]; then echo "FAIL serial-entry-count(${#ents[@]}) (nothing changed)"; exit 1; fi
# the same resolution, step-0 walk and hash as in the needs check (as root again; nothing may have changed)
w=$(/bin/sh -c "$WALK" sh 2>&1 </dev/null)
[ "$w" = "$SW" ] || { echo "FAIL setup-walk-as-root(now: '$w'; at the needs check: '$SW') (nothing changed)"; exit 1; }
hsp=$(sha256sum < "${SP:?}" 2>/dev/null | cut -d' ' -f1)
[ -n "$hsp" ] && [ "$hsp" = "$SSH" ] || { echo "FAIL setup-sha256-as-root($SP: ${hsp:-unreadable}, caller: $SSH) (nothing changed)"; exit 1; }
re="sudo $SP"; rargs=()
for e in "${ents[@]}"; do
  [[ $e =~ $SERIAL_RE ]] || { echo "FAIL serial-entry-format('$e' is not VID:PID[:SERIAL]) (nothing changed)"; exit 1; }
  re="$re --usb-serial $e"; rargs+=(--usb-serial "$e")
done

B=$(mktemp -d /root/ht-T11.XXXXXX) || { echo "FAIL backup-folder (nothing changed)"; exit 1; }
echo "created (root): $B"
cp -p -- "$f" "${B:?}/usb-dfu" || { echo "FAIL backup-copy (nothing changed; left for you: $B)"; exit 1; }
hf=$(sha256sum < "$f" | cut -d' ' -f1)
hb=$(sha256sum < "${B:?}/usb-dfu" | cut -d' ' -f1)
echo "backup sha256: $hb"
{ [ -n "$hb" ] && [ "$hf" = "$hb" ]; } || { echo "FAIL backup-hash (nothing changed; left for you: $B)"; exit 1; }
# usb-serial too: --usb-serial off removes it; the re-enable below regenerates it and is compared with this copy
cp -p -- "$sf" "${B:?}/usb-serial" || { echo "FAIL backup-copy-serial (nothing changed; left for you: $B)"; exit 1; }
hsf=$(sha256sum < "$sf" | cut -d' ' -f1)
hs=$(sha256sum < "${B:?}/usb-serial" | cut -d' ' -f1)
echo "serial backup sha256: $hs"
{ [ -n "$hs" ] && [ "$hsf" = "$hs" ]; } || { echo "FAIL backup-hash-serial (nothing changed; left for you: $B)"; exit 1; }
restore_cmd="sudo cp -p -- '$B/usb-dfu' '$f' && sudo sha256sum -- '$f'   # want $hb"
restore_s_cmd="sudo cp -p -- '$B/usb-serial' '$sf' && sudo sha256sum -- '$sf'   # want $hs (the udev rule: run the re-enable command)"
# RESTORE.txt in the results folder, written before the break (new file, then given to its owner)
if ! ( set -C; printf '%s\n' "backup of $f: $B/usb-dfu (sha256 $hb)" "restore: $restore_cmd" \
         "backup of $sf: $B/usb-serial (sha256 $hs)" "restore serial file: $restore_s_cmd" \
         "re-enable serial (T11b runs it at the end): $re" > "${O:?}/RESTORE.txt" ) ||
   ! chown -h -- "$ou" "${O:?}/RESTORE.txt"; then
  echo "FAIL restore-note (nothing changed; left for you: $B)"; exit 1
fi
# ASSUMPTION: sync FILE… (GNU coreutils 8.24+; uutils not checked) – else a plain sync
{ sync -- "${B:?}/usb-dfu" "${B:?}/usb-serial" "${O:?}/RESTORE.txt" 2>/dev/null || sync; } ||
  { echo "FAIL sync (nothing changed; left for you: $B)"; exit 1; }
echo "synced: backups and RESTORE.txt"
echo "RESTORE COMMAND (also in $O/RESTORE.txt): $restore_cmd"
echo "RESTORE SERIAL FILE: $restore_s_cmd"
echo "re-enable serial (T11b runs it at the end): $re"

restore_now() {   # restore from the backup; rc 0 only if the hash equals the backup's
  cp -p -- "${B:?}/usb-dfu" "$f" || return 1
  hr=$(sha256sum < "$f" | cut -d' ' -f1)
  [ "$hr" = "$hb" ]
}
on_sig() {        # hangup, Ctrl-C, TERM, or a dead output pipe: restore first, then report, exit non-zero
  trap '' HUP INT TERM PIPE
  local m
  if [ "$broken" = 1 ]; then
    if restore_now; then broken=0; m="signal $1: $f restored from $B (sha256 $hr = backup); backup kept"
    else m="FAIL signal $1: restore failed – run: $restore_cmd"; fi
  else
    m="signal $1: $f is not broken (not changed yet, or already restored)"
  fi
  [ "$serial_off" = 0 ] || m="$m; serial: re-enable with: $re (or restore the file: $restore_s_cmd)"
  printf '%s\n' "$m" >> "${O:?}/RESTORE.txt" 2>/dev/null
  echo "$m" 2>/dev/null
  exit "$2"
}
# ASSUMPTION: on a closed terminal this root bash gets HUP (relayed by sudo) or SIGPIPE on its next write;
# either way on_sig restores. Not verified with the host's sudo-rs; the dry run sent HUP to the whole group.
trap 'on_sig HUP 129' HUP; trap 'on_sig INT 130' INT; trap 'on_sig TERM 143' TERM; trap 'on_sig PIPE 141' PIPE

broken=1
printf 'broken-by-T11b\n' > "$f" || { echo "FAIL break"; rb=1; }
if [ "$rb" = 0 ]; then
  serial_off=1
  "${SP:?}" --usb-serial off < /dev/null 2>&1 | tee -- "${B:?}/setup.out"
  r=${PIPESTATUS[0]}
  echo "setup rc=$r"
  [ "$r" = 0 ] || { echo "FAIL setup-rc"; rb=1; }
  # the 6b/6c lines as printed by claude-box-setup fb36913 (lines 2567 and 2840)
  grep -qF "6b ✓ USB: not changed" "${B:?}/setup.out" || { echo "FAIL 6b-not-changed-line"; rb=1; }
  grep -qF "6c ✓ serial: no enablement (rule and /etc/claude-box/usb-serial removed)" "${B:?}/setup.out" || { echo "FAIL 6c-removed-line"; rb=1; }
  [ ! -e "$sf" ] || { echo "FAIL usb-serial-still-there"; rb=1; }
fi
if restore_now; then broken=0; else echo "FAIL restore"; rb=1; fi
echo "restored sha256: $hr"
# re-enable the serial port(s) as before (only with usb-dfu restored), then compare with the backup
sr=0
if [ "$serial_off" = 1 ] && [ "$broken" = 0 ]; then
  echo "=== re-enable: $re"
  "${SP:?}" "${rargs[@]}" < /dev/null 2>&1 | tee -- "${B:?}/setup-re.out"
  r=${PIPESTATUS[0]}
  echo "re-enable rc=$r"
  if [ "$r" != 0 ]; then echo "FAIL serial-re-enable"; sr=1
  else
    hn=$(sha256sum < "$sf" 2>/dev/null | cut -d' ' -f1)
    echo "regenerated usb-serial sha256: ${hn:-missing} (backup $hs)"
    if [ "$hn" = "$hs" ]; then serial_off=0; echo "serial file equal to the backup"
    else echo "FAIL serial-differs"; diff -- "${B:?}/usb-serial" "$sf" | head -20; sr=1; fi
  fi
elif [ "$serial_off" = 1 ]; then
  echo "FAIL serial-not-re-enabled (usb-dfu not restored)"; sr=1
fi
trap - HUP INT TERM PIPE
[ "$sr" = 0 ] || rb=1
if [ "$broken" = 0 ] && [ "$rb" = 0 ]; then
  case $B in
    /root/ht-T11.??????) rm -rf -- "${B:?}" && echo "removed (root): $B" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$B'"; rb=1 ;;
  esac
  printf '%s\n' "restored at the end (usb-dfu sha256 equal; serial re-enabled, usb-serial sha256 equal); backup removed: $B" >> "${O:?}/RESTORE.txt"
else
  [ "$broken" = 0 ] || echo "FAIL restored-hash"
  echo "left for you: $B (backups of $f and $sf; remove when done: sudo rm -rf -- '$B')"
  echo "  restore usb-dfu:    $restore_cmd"
  echo "  restore usb-serial: $restore_s_cmd"
  [ "$sr" = 0 ] || echo "  or re-enable serial: $re"
  printf '%s\n' "end of run: bad result, backup kept: $B" >> "${O:?}/RESTORE.txt"
fi
exit "$rb"
ROOT
ht_end
