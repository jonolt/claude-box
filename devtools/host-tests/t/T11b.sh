#!/usr/bin/env bash
# T11b Revoking the serial port does not read the USB (DFU) file – it breaks /etc/claude-box/usb-dfu
# on purpose (backup first, restore at the end or on hangup/Ctrl-C/TERM), and re-enables the serial
# port(s) afterwards (usb-serial and the serial udev rule backed up too and compared with the regenerated files;
# usb-dfu compared again after the re-enable).
# Run: bash <reviewed copy>/devtools/host-tests/t/T11b.sh
# Two root parts (HT-F5 B3): (1) checks, backups and root's own RESTORE.txt in a new /root/ht-T11.XXXXXX, and a dry
# check of the re-enable – nothing broken; (2) break, revoke, restore, re-enable, compare. Root never opens a path in a
# folder you own: THIS script (as you) writes <results>/RESTORE.txt from root's "RESTORE.txt+ …" output lines.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"

need_cmd sudo flock timeout sync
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
  ht_sudo /bin/sh -c 'test -f /etc/claude-box/usb-dfu && test ! -L /etc/claude-box/usb-dfu' </dev/null || need_add "/etc/claude-box/usb-dfu(enable-a-USB-device-first)"
  ht_sudo /bin/sh -c 'test -f /etc/claude-box/usb-serial && test ! -L /etc/claude-box/usb-serial' </dev/null || need_add "/etc/claude-box/usb-serial(enable-a-serial-port-first)"
  # the serial udev rule (claude-box-setup fb36913 SERIAL_RULE, line 2659): backed up and compared too (HT-F5 B6)
  ht_sudo /bin/sh -c 'test -f /etc/udev/rules.d/72-claude-box-serial.rules && test ! -L /etc/udev/rules.d/72-claude-box-serial.rules' </dev/null ||
    need_add "/etc/udev/rules.d/72-claude-box-serial.rules(setup-writes-it-with-usb-serial:-run-sudo-claude-box-setup---usb-serial-…)"
fi
# No running claude-box session may hold start's serial or USB lock (HT-F5 B6): the re-enable resets the tty and
# USB nodes. Setup's own rule (session_lock_held, fb36913 lines 2530-2545; 6b/6c lines 2595, 2800): the lock file
# /run/user/<your uid>/claude-box.{serial,usb}.lock, a regular file (no symlink), opened read-only as you, a shared
# non-blocking flock try within 5 s; only a last output line "held" counts. Setup only warns; T11b refuses.
HT_RUN=/run/user
me=$(id -u 2>/dev/null) || me=
for lf in "$HT_RUN/$me/claude-box.serial.lock" "$HT_RUN/$me/claude-box.usb.lock"; do
  [ -n "$me" ] && [ -f "$lf" ] && [ ! -L "$lf" ] || continue
  # shellcheck disable=SC2016  # $1 is expanded by the inner bash
  ls_=$(timeout 5 bash -c 'exec 3<"$1" || exit 2; flock -n -s 3; [[ $? != 1 ]] || echo held' _ "$lf" 2>/dev/null </dev/null)
  [ "${ls_##*$'\n'}" != held ] || need_add "no-claude-box-session(${lf##*/}-is-held:-end-the-session-first)"
done
ht_tree
ht_begin T11b
echo "setup (resolved as root, step-0 rule checked, hashed as root): ${sw#ok }"
echo "setup: $sp sha256 $ssh   (both root runs use this real path; RESULTS.md: T11b's tested subject)"

# RESTORE.txt in the results folder: created by you (this script), new (noclobber), opened ONCE on fd 7; ht_inner
# appends root's "RESTORE.txt+ …" lines through that fd (HT-F5 B3). Root keeps its own copy in its backup folder.
if { set -C; exec 7>"${o:?}/RESTORE.txt"; } 2>/dev/null; then set +C; else set +C; fail restore-note-create; fi
if [ "$bad" = 0 ]; then
echo "=== root part 1: checks, backups, root's RESTORE.txt, dry check of the re-enable (nothing is broken yet)"
ht_sudo /bin/bash -s -- "$sp" "$ssh" "$HT_SETUP_WALK" "$sw" <<'ROOT1' 2>&1 | ht_inner 7; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "root-part-1(see FAIL lines)"
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
# NOTE: this here-doc is root's script; every line below runs as root. It writes only in its own new /root folder.
ie() { echo INNER-END; exit "$1"; }
SP=$1 SSH=$2 WALK=$3 SW=$4
f=/etc/claude-box/usb-dfu
sf=/etc/claude-box/usb-serial
rf=/etc/udev/rules.d/72-claude-box-serial.rules
cd / || ie 1

# Serial entries, read as claude-box-setup fb36913 reads its stored list (entries(), line 207;
# tr -d '[:blank:]\r', line 2743) and checked as it checks --usb-serial values (SERIAL_RE,
# line 1635; at most SERIAL_MAX=4, line 1634). Any other line: refuse before changing anything.
SERIAL_RE='^([0-9a-fA-F]{4}:[0-9a-fA-F]{4})(:[A-Za-z0-9._:-]{1,64})?$'
mapfile -t ents < <(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$sf" | tr -d '[:blank:]\r')
echo "serial entries enabled before the test:"; printf '  %s\n' "${ents[@]}"
if [ "${#ents[@]}" -lt 1 ] || [ "${#ents[@]}" -gt 4 ]; then echo "FAIL serial-entry-count(${#ents[@]}) (nothing changed)"; ie 1; fi
# the same resolution, step-0 walk and hash as in the needs check (as root again; nothing may have changed)
c0=${SW#ok }; c0=${c0%% *}   # the command -v path of the needs check: checked again, not looked up again (HT-F6)
w=$(/bin/sh -c "$WALK" sh "$c0" 2>&1)
[ "$w" = "$SW" ] || { echo "FAIL setup-walk-as-root(now: '$w'; at the needs check: '$SW') (nothing changed)"; ie 1; }
hsp=$(sha256sum < "${SP:?}" 2>/dev/null | cut -d' ' -f1)
[ -n "$hsp" ] && [ "$hsp" = "$SSH" ] || { echo "FAIL setup-sha256-as-root($SP: ${hsp:-unreadable}, caller: $SSH) (nothing changed)"; ie 1; }
re="sudo $SP"; rargs=()
for e in "${ents[@]}"; do
  [[ $e =~ $SERIAL_RE ]] || { echo "FAIL serial-entry-format('$e' is not VID:PID[:SERIAL]) (nothing changed)"; ie 1; }
  re="$re --usb-serial $e"; rargs+=(--usb-serial "$e")
done

B=$(mktemp -d /root/ht-T11.XXXXXX) || { echo "FAIL backup-folder (nothing changed)"; ie 1; }
echo "created (root): $B"
# bk SRC NAME – copy SRC into B/NAME and check both hashes; prints the hash
bk() {
  local a b
  cp -p -- "$1" "${B:?}/$2" || return 1
  a=$(sha256sum < "$1" | cut -d' ' -f1); b=$(sha256sum < "${B:?}/$2" | cut -d' ' -f1)
  [ -n "$b" ] && [ "$a" = "$b" ] && echo "$b"
}
hb=$(bk "$f" usb-dfu) || { echo "FAIL backup-hash (nothing changed; left for you: $B)"; ie 1; }
echo "backup sha256: $hb"
hs=$(bk "$sf" usb-serial) || { echo "FAIL backup-hash-serial (nothing changed; left for you: $B)"; ie 1; }
echo "serial backup sha256: $hs"
hrb=$(bk "$rf" serial.rules) || { echo "FAIL backup-hash-rule (nothing changed; left for you: $B)"; ie 1; }
echo "serial rule backup sha256: $hrb"
printf '%s\n' "${ents[@]}" > "${B:?}/entries" || { echo "FAIL backup-entries (nothing changed; left for you: $B)"; ie 1; }
restore_cmd="sudo /usr/bin/cp -p -- '$B/usb-dfu' '$f' && sudo /usr/bin/sha256sum -- '$f'   # want $hb"
restore_s_cmd="sudo /usr/bin/cp -p -- '$B/usb-serial' '$sf' && sudo /usr/bin/sha256sum -- '$sf'   # want $hs (the udev rule: run the re-enable command)"
restore_r_cmd="sudo /usr/bin/cp -p -- '$B/serial.rules' '$rf' && sudo /usr/bin/sha256sum -- '$rf'   # want $hrb (then the re-enable command reloads udev)"
# root's own RESTORE.txt, in its own folder (new file); the same lines go to the caller as "RESTORE.txt+ …"
rl=("backup of $f: $B/usb-dfu (sha256 $hb)" "restore: $restore_cmd" \
    "backup of $sf: $B/usb-serial (sha256 $hs)" "restore serial file: $restore_s_cmd" \
    "backup of $rf: $B/serial.rules (sha256 $hrb)" "restore serial rule: $restore_r_cmd" \
    "re-enable serial (T11b runs it at the end): $re" \
    "root's own copy of this file (with any signal line): sudo /usr/bin/cat -- '$B/RESTORE.txt'")
if ! ( set -C; printf '%s\n' "${rl[@]}" > "${B:?}/RESTORE.txt" ); then
  echo "FAIL restore-note (nothing changed; left for you: $B)"; ie 1
fi
printf 'RESTORE.txt+ %s\n' "${rl[@]}"
# ASSUMPTION: sync FILE… (GNU coreutils 8.24+; uutils not checked) – else a plain sync
{ sync -- "${B:?}/usb-dfu" "${B:?}/usb-serial" "${B:?}/serial.rules" "${B:?}/RESTORE.txt" 2>/dev/null || sync; } ||
  { echo "FAIL sync (nothing changed; left for you: $B)"; ie 1; }
echo "synced: backups and root's RESTORE.txt"
echo "RESTORE COMMAND: $restore_cmd"
echo "RESTORE SERIAL FILE: $restore_s_cmd"
echo "RESTORE SERIAL RULE: $restore_r_cmd"
echo "re-enable serial (T11b runs it at the end): $re"

# Dry check (HT-F5 B6): the re-enable command once, BEFORE anything is broken. It is a device-only run, so it needs
# setup's devices_only_ok (user claude, its runtime dir, podman info, both images, the base image's pins and
# base-inputs label equal to this setup's; fb36913 lines 1873-1927); those cannot be re-derived outside setup (the
# pins and the base inputs live in the script), so the cheapest reliable check is setup's own. With the files as
# they are, it rewrites usb-dfu (6b, without --usb-dfu: the stored VID:PID is kept and the file rewritten,
# lines 2584-2614), usb-serial and the rule (6c): each must still equal its backup.
echo "=== dry check (nothing broken yet): $re"
"${SP:?}" "${rargs[@]}" < /dev/null 2>&1 | tee -- "${B:?}/setup-dry.out"
r=${PIPESTATUS[0]}
echo "dry check rc=$r"
db=0
[ "$r" = 0 ] || { echo "FAIL re-enable-dry-check (rc $r: the re-enable would fail too; nothing broken)"; db=1; }
for x in "$f:usb-dfu:$hb" "$sf:usb-serial:$hs" "$rf:serial.rules:$hrb"; do
  p=${x%%:*}; n=${x#*:}; h=${n#*:}; n=${n%%:*}
  hn=$(sha256sum < "$p" 2>/dev/null | cut -d' ' -f1)
  [ "$hn" = "$h" ] || { echo "FAIL dry-check-$n-differs ($p rewritten: ${hn:-missing}, backup $h; nothing broken)"; diff -- "${B:?}/$n" "$p" | head -20; db=1; }
done
if [ "$db" != 0 ]; then
  echo "left for you: $B (backups; remove when done: sudo /usr/bin/rm -rf -- '$B')"
  echo "  restore usb-dfu:     $restore_cmd"
  echo "  restore usb-serial:  $restore_s_cmd"
  echo "  restore serial rule: $restore_r_cmd"
  printf '%s\n' "dry check: bad result, nothing broken by T11b, backup kept: $B" >> "${B:?}/RESTORE.txt"
  echo "RESTORE.txt+ dry check: bad result, nothing broken by T11b, backup kept: $B"
  ie 1
fi
echo "dry check: rc 0, usb-dfu, usb-serial and the serial rule equal to their backups"
ie 0
} </dev/null
ROOT1
fi
# the backup folder, from RESTORE.txt line 1 as root wrote it ("backup of …usb-dfu: /root/ht-T11.XXXXXX/usb-dfu (sha256 …)",
# the form Send --interrupted reads); RESTORE.txt is synced BEFORE part 2 breaks anything
B=
if [ "$bad" = 0 ]; then
  l1=$(head -n 1 -- "${o:?}/RESTORE.txt" 2>/dev/null)
  case $l1 in "backup of "*": /root/ht-T11."??????"/usb-dfu (sha256 "*) B=${l1#*: }; B=${B%%/usb-dfu (sha256 *} ;; esac
  case $B in /root/ht-T11.??????) ;; *) B= ;; esac
  if [ -n "$B" ] && { sync -- "${o:?}/RESTORE.txt" 2>/dev/null || sync; }; then
    echo "RESTORE.txt: $o/RESTORE.txt (root's lines, synced; root's own copy: $B/RESTORE.txt)"
  else
    fail restore-note
    echo "nothing broken; RESTORE.txt has no backup line or could not be synced${B:+; left for you: $B (sudo /usr/bin/rm -rf -- '$B')}"
    B=
  fi
fi

if [ "$bad" = 0 ] && [ -n "$B" ]; then
echo "=== root part 2: break usb-dfu, revoke serial, restore, re-enable, compare"
ht_sudo /bin/bash -s -- "$B" "$sp" "$ssh" "$HT_SETUP_WALK" "$sw" <<'ROOT2' 2>&1 | ht_inner 7; ht_inner_end "${PIPESTATUS[0]}" "${PIPESTATUS[1]}" "root-part-2(see FAIL lines)"
{                                           # one group, stdin /dev/null: no child can read this script (ht_inner, lib.sh)
# NOTE: this here-doc is root's script; every line below runs as root. It writes only in its own /root folder $B
# and the files under test; its RESTORE.txt lines go to $B/RESTORE.txt and, as "RESTORE.txt+ …", to the caller.
ie() { echo INNER-END; exit "$1"; }
B=$1 SP=$2 SSH=$3 WALK=$4 SW=$5
f=/etc/claude-box/usb-dfu
sf=/etc/claude-box/usb-serial
rf=/etc/udev/rules.d/72-claude-box-serial.rules
rb=0; broken=0; serial_off=0; hr=
cd / || ie 1
case $B in
  /root/ht-T11.??????) [ -d "$B" ] && [ ! -L "$B" ] && [ -f "$B/RESTORE.txt" ] || { echo "FAIL backup-folder-check($B) (nothing changed)"; ie 1; } ;;
  *) echo "FAIL backup-folder-check($B) (nothing changed)"; ie 1 ;;
esac
c0=${SW#ok }; c0=${c0%% *}   # the command -v path of the needs check: checked again, not looked up again (HT-F6)
w=$(/bin/sh -c "$WALK" sh "$c0" 2>&1)
[ "$w" = "$SW" ] || { echo "FAIL setup-walk-as-root(now: '$w'; at the needs check: '$SW') (nothing changed)"; ie 1; }
hsp=$(sha256sum < "${SP:?}" 2>/dev/null | cut -d' ' -f1)
[ -n "$hsp" ] && [ "$hsp" = "$SSH" ] || { echo "FAIL setup-sha256-as-root($SP: ${hsp:-unreadable}, caller: $SSH) (nothing changed)"; ie 1; }
SERIAL_RE='^([0-9a-fA-F]{4}:[0-9a-fA-F]{4})(:[A-Za-z0-9._:-]{1,64})?$'
mapfile -t ents < "${B:?}/entries"
re="sudo $SP"; rargs=()
for e in "${ents[@]}"; do
  [[ $e =~ $SERIAL_RE ]] || { echo "FAIL serial-entry-format('$e') (nothing changed)"; ie 1; }
  re="$re --usb-serial $e"; rargs+=(--usb-serial "$e")
done
[ "${#rargs[@]}" -gt 0 ] || { echo "FAIL serial-entries-missing (nothing changed)"; ie 1; }
hb=$(sha256sum < "${B:?}/usb-dfu" | cut -d' ' -f1)
hs=$(sha256sum < "${B:?}/usb-serial" | cut -d' ' -f1)
hrb=$(sha256sum < "${B:?}/serial.rules" | cut -d' ' -f1)
{ [ "$(sha256sum < "$f" | cut -d' ' -f1)" = "$hb" ] && [ "$(sha256sum < "$sf" | cut -d' ' -f1)" = "$hs" ] &&
  [ "$(sha256sum < "$rf" | cut -d' ' -f1)" = "$hrb" ]; } ||
  { echo "FAIL files-changed-since-part-1 (nothing changed by part 2; left for you: $B)"; ie 1; }
restore_cmd="sudo /usr/bin/cp -p -- '$B/usb-dfu' '$f' && sudo /usr/bin/sha256sum -- '$f'   # want $hb"
restore_s_cmd="sudo /usr/bin/cp -p -- '$B/usb-serial' '$sf' && sudo /usr/bin/sha256sum -- '$sf'   # want $hs (the udev rule: run the re-enable command)"
restore_r_cmd="sudo /usr/bin/cp -p -- '$B/serial.rules' '$rf' && sudo /usr/bin/sha256sum -- '$rf'   # want $hrb (then the re-enable command reloads udev)"
# note TEXT – one RESTORE.txt line: into root's own copy, and to the caller ("RESTORE.txt+ …", ht_inner appends it)
note() { printf '%s\n' "$1" >> "${B:?}/RESTORE.txt" 2>/dev/null; echo "RESTORE.txt+ $1" 2>/dev/null; }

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
  [ "$serial_off" = 0 ] || m="$m; serial: re-enable with: $re (or restore the files: $restore_s_cmd; $restore_r_cmd)"
  note "$m"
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
  [ ! -e "$rf" ] || { echo "FAIL serial-rule-still-there"; rb=1; }
fi
if restore_now; then broken=0; else echo "FAIL restore"; rb=1; fi
echo "restored sha256: $hr"
# re-enable the serial port(s) as before (only with usb-dfu restored), then compare all three files with the backups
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
    if [ "$hn" = "$hs" ]; then echo "serial file equal to the backup"
    else echo "FAIL serial-differs"; diff -- "${B:?}/usb-serial" "$sf" | head -20; sr=1; fi
    hn=$(sha256sum < "$rf" 2>/dev/null | cut -d' ' -f1)
    echo "regenerated serial rule sha256: ${hn:-missing} (backup $hrb)"
    if [ "$hn" = "$hrb" ]; then echo "serial rule equal to the backup"
    else echo "FAIL serial-rule-differs"; diff -- "${B:?}/serial.rules" "$rf" | head -20; sr=1; fi
    [ "$sr" != 0 ] || serial_off=0
  fi
  # the re-enable is a normal device-only run: 6b rewrites usb-dfu (HT-F5 B5) – it must still equal the backup
  hd=$(sha256sum < "$f" 2>/dev/null | cut -d' ' -f1)
  echo "usb-dfu sha256 after the re-enable: ${hd:-missing} (backup $hb)"
  if [ "$hd" = "$hb" ]; then echo "usb-dfu equal to the backup"
  else echo "FAIL dfu-differs"; diff -- "${B:?}/usb-dfu" "$f" | head -20; echo "  restore usb-dfu: $restore_cmd"; rb=1; fi
elif [ "$serial_off" = 1 ]; then
  echo "FAIL serial-not-re-enabled (usb-dfu not restored)"; sr=1
fi
trap - HUP INT TERM PIPE
[ "$sr" = 0 ] || rb=1
if [ "$broken" = 0 ] && [ "$rb" = 0 ]; then
  note "restored at the end (usb-dfu sha256 equal, also after the re-enable; serial re-enabled, usb-serial and the serial rule sha256 equal); backup removed: $B"
  case $B in
    /root/ht-T11.??????) rm -rf -- "${B:?}" && echo "removed (root): $B" || { echo "FAIL cleanup"; rb=1; } ;;
    *) echo "NOT REMOVED: '$B'"; rb=1 ;;
  esac
else
  [ "$broken" = 0 ] || echo "FAIL restored-hash"
  echo "left for you: $B (backups of $f, $sf and $rf; remove when done: sudo /usr/bin/rm -rf -- '$B')"
  echo "  restore usb-dfu:     $restore_cmd"
  echo "  restore usb-serial:  $restore_s_cmd"
  echo "  restore serial rule: $restore_r_cmd"
  [ "$sr" = 0 ] || echo "  or re-enable serial: $re"
  note "end of run: bad result, backup kept: $B"
fi
ie "$rb"
} </dev/null
ROOT2
fi
exec 7>&-
ht_end
