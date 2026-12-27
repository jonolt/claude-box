#!/usr/bin/env bash
# Send results – copies each folder under ~/host-results into the sandbox's inbox under the same
# name, readable for claude. Never overwrites or removes anything in the inbox.
# Run: bash <reviewed copy>/devtools/host-tests/t/Send.sh
#      bash <reviewed copy>/devtools/host-tests/t/Send.sh --interrupted <folder>
#        sends exactly that one T11b folder cut off by a signal (RESTORE.txt there, no RESULT line in its
#        result.txt), as <inbox>/<name>.interrupted; nothing else (no glob)
# Each folder is copied into <inbox>/.partial-<name> (a new folder) and renamed to <name> only when
# the copy, setfacl, a file-list/size comparison and the folder sha256 comparison (content) succeeded.
[ -n "${BASH_VERSION:-}" ] || { echo "run with bash: bash $0"; exit 2; }
set -u
. "$(dirname -- "$(readlink -f -- "$0")")/lib.sh"
in=/srv/claude-work-inbox

need_cmd setfacl find stat sort mv cp tail grep sed date
{ [ -d "$in" ] && [ ! -L "$in" ] && [ -w "$in" ]; } || need_add "writable-$in"
isrc= smsg=
case $# in
  0) ;;
  2) if [ "$1" != --interrupted ]; then need_add "usage(Send.sh-or-Send.sh---interrupted-<folder>)"
     else
       isrc=${2%"${2##*[!/]}"}      # without trailing slashes (Tab completion adds one; HT-F3 C)
       case $isrc in
         "${HOME:?}"/host-results/T11b-*.??????)
           { [ -d "$isrc" ] && [ ! -L "$isrc" ]; } || need_add "interrupted-folder-is-a-folder($isrc)"
           { [ -f "$isrc/RESTORE.txt" ] && [ ! -L "$isrc/RESTORE.txt" ]; } || need_add "interrupted-folder-has-RESTORE.txt($isrc)"
           if [ -e "$isrc/result.txt" ] && { [ ! -f "$isrc/result.txt" ] || [ -L "$isrc/result.txt" ] ||
                                              grep -q '^RESULT: ' -- "$isrc/result.txt"; }; then
             need_add "interrupted-folder-has-no-RESULT-line($isrc/result.txt-has-one:-send-it-without---interrupted)"
           fi
           # the T11b run must have ended (lib.sh ht_procs t11b, from /proc/<pid>/cmdline split on NUL): no bash/sh
           # running a T11b.sh (any folder: a second T11b run is refused too), no process with this folder or the
           # backup folder named in RESTORE.txt as an argument (root's `sudo bash -s -- <folder> …` side), no
           # claude-box-setup process. RESTORE.txt's "signal …" line (T11b on_sig) is shown, not required.
           bk=
           if [ -f "$isrc/RESTORE.txt" ]; then
             # "backup of /etc/claude-box/usb-dfu: /root/ht-T11.XXXXXX/usb-dfu (sha256 …)" (T11b.sh, RESTORE.txt line 1)
             while IFS= read -r l; do
               case $l in "backup of "*": /root/ht-T11."??????"/usb-dfu (sha256 "*) bk=${l#*: }; bk=${bk%%/usb-dfu (sha256 *}; break ;; esac
             done < "$isrc/RESTORE.txt" 2>/dev/null
             case $bk in /root/ht-T11.??????) ;; *) bk= ;; esac
             # a signal line reaches this copy only while T11b's frame still runs; root's own copy in the backup
             # folder always gets it (T11b root part 2, HT-F5 B3)
             sl=$(grep -E '^(FAIL )?signal ' -- "$isrc/RESTORE.txt" 2>/dev/null | tail -n 1)
             if [ -n "$sl" ]; then smsg="RESTORE.txt signal line: $sl"
             else smsg="RESTORE.txt: no signal recorded here${bk:+ (the copy in the backup folder has it, if any: sudo /usr/bin/cat -- $bk/RESTORE.txt)} – make sure the T11b run has ended"; fi
             echo "$smsg"
             [ -z "$bk" ] || echo "backup folder (RESTORE.txt): $bk"
           fi
           if ! ht_procs_visible; then
             echo "cannot see other users' processes (/proc hidepid?) – cannot tell whether T11b has ended"
             need_add "see-other-users-processes(/proc-hidepid?:cannot-tell-whether-T11b-has-ended)"
           else
             tp=$(ht_procs t11b "$isrc" ${bk:+"$bk"})
             if [ -n "$tp" ]; then
               echo "a T11b run may still be going (bash/sh running T11b.sh, this folder${bk:+ or $bk} as an argument, or claude-box-setup):"
               printf '%s\n' "$tp" | head -5 | sed 's/^/  /'
               # the matching rules stay (D-233); name the likely harmless cause (HT-F4 C, D-F1.new1b)
               echo "if one of these is an editor or viewer (less, vim, tail …) on claude-box-setup or on a file in this folder, close it and run Send again"
               need_add "no-T11b-run-going(wait-until-it-has-ended,-then-Send-again)"
             fi
           fi ;;
         *) need_add "interrupted-folder-is-~/host-results/T11b-<date>.XXXXXX($isrc)" ;;
       esac
     fi ;;
  *) need_add "usage(Send.sh-or-Send.sh---interrupted-<folder>)" ;;
esac
HT_ANY_HEAD=1      # Send runs no test code from the tree; run it BEFORE the switch back (main has no Send.sh until the merge)
ht_tree
ht_begin Send

# listing DIR – type, size (files only) and relative name of everything below DIR except DIR/local-only (lib.sh
# HT_LOCAL: never sent; HT-F5 B4), sorted
listing() {
  ( cd -- "${1:?}" && find . -mindepth 1 -path "./$HT_LOCAL" -prune -o -exec stat -c '%F|%s|%n' -- {} + ) |
    sed 's/^directory|[0-9]*|/directory||/' | LC_ALL=C sort
}

# remedies ITEM – for an inbox folder this run did NOT create: both choices, numbered; Send runs neither
remedies() {
  local a
  a="$1.aside-$(date +%Y%m%d-%H%M%S)"
  echo "  choose one yourself (Send runs neither), then run Send again:"
  if [ -e "$a" ] || [ -L "$a" ]; then
    echo "  (1) recommended, keeps it: move it aside – NOT possible under '$a' (that name exists); pick another new name:"
    echo "      mv -n -T -- '$1' '$1.aside-<new name>'"
  else
    echo "  (1) recommended, keeps it: move it aside: mv -n -T -- '$1' '$a'"
  fi
  echo "  (2) removes it: rm -rf -- '$1'"
}

# rstate FILE – the state of a record file's last line: "ok" (a full RESULT line, see below, and the file ends with
# a newline), "invalid <line>" (an INVALID: line), "none" (no file, or no RESULT line at its end) or "bad <line>"
# (a last line that starts "RESULT: " but is not one of the full forms, or no trailing newline, e.g. a
# truncated "RESULT: FAI" on a full disk). The full forms (lib.sh ht_end):
ht_result_re='^RESULT: (PASS|FAIL \(.*\)|MANUAL \(result in [A-Za-z0-9._-]+\))$'
rstate() {
  local l
  { [ -f "$1" ] && [ ! -L "$1" ]; } || { echo none; return; }
  l=$(tail -n 1 -- "$1") || { echo none; return; }
  case $l in
    'INVALID: '*) echo "invalid $l"; return ;;
    'RESULT:'*) ;;
    *) echo none; return ;;
  esac
  # the trailing newline without wc (its output form differs between implementations): $(…) strips one
  # newline, so the last byte is a newline exactly when it gives the empty string (HT-F3 A)
  if [[ $l =~ $ht_result_re ]] && [ -s "$1" ] && [ -z "$(tail -c 1 -- "$1")" ]; then echo ok; else echo "bad $l"; fi
}
# the files the T9 / T10 Run steps ask you to save into the folder (HOST-TESTS.md T9 steps 4-5, T10 step 7
# and "Answers into"): each must exist, be a regular file (not a symlink) and not be empty
manual_files() {
  case $1 in
    T9-*) echo "konsole-screen.txt notes.txt" ;;
    T10-*) echo "uxterm-check.txt start-command.txt" ;;
  esac
}

# finished SRC – 0 if SRC is a finished run that may be sent; else prints why it is skipped and returns 1.
# The record is SRC/result.txt; for T11c the newest SRC/check-<n>/result.txt (check may run more than
# once), and start.txt must end with its RESULT line too (a failed start with no check: start.txt).
# A record whose last line is INVALID, or a RESULT line that is not a full form or lacks its newline: "not valid".
finished() {
  local src=$1 n=${1##*/} rf=$1/result.txt d k=0 last mf st f miss
  case $n in
    T11c-*)
      st=$(rstate "$src/start.txt")
      case $st in
        ok) ;;
        none) echo "not finished, skipped: $n (start.txt does not end with its RESULT line)"; return 1 ;;
        *) echo "not valid, skipped: $n (start.txt: ${st#* })"; return 1 ;;
      esac
      for d in "$src"/check-*; do
        case ${d##*/} in check-[1-9]|check-[1-9][0-9]) [ "${d##*/check-}" -gt "$k" ] && k=${d##*/check-} ;; esac
      done
      if [ "$k" -gt 0 ]; then rf=$src/check-$k/result.txt
      elif tail -n 1 -- "$src/start.txt" | grep -q '^RESULT: FAIL'; then rf=$src/start.txt   # a failed start: finished
      else echo "not finished, skipped: $n (T11c: no check-<n> folder yet – run check)"; return 1; fi ;;
  esac
  st=$(rstate "$rf")
  case $st in
    ok) last=$(tail -n 1 -- "$rf") ;;
    none) echo "not finished, skipped: $n (no ${rf#"$src"/} whose last line is the RESULT line)"; return 1 ;;
    invalid*) echo "not valid, skipped: $n (${rf#"$src"/}: ${st#invalid })"; return 1 ;;
    *) echo "not valid, skipped: $n (${rf#"$src"/}: last line '${st#bad }' is not a full RESULT line with its newline)"; return 1 ;;
  esac
  # T9/T10: "RESULT: MANUAL (result in <notes file>)" – sent only once the notes file and every other file the
  # Run steps ask for (manual_files) exist and are not empty
  case $last in
    'RESULT: MANUAL'*)
      mf=$(printf '%s\n' "$last" | sed -n 's/^RESULT: MANUAL (result in \([A-Za-z0-9._-]*\))$/\1/p')
      if [ -z "$mf" ]; then echo "not valid, skipped: $n (a MANUAL RESULT line without a notes file name)"; return 1; fi
      miss=
      for f in $(manual_files "$n") "$mf"; do
        case " $miss " in *" $f "*) continue ;; esac
        { [ -f "$src/$f" ] && [ ! -L "$src/$f" ] && [ -s "$src/$f" ]; } || miss="$miss $f"
      done
      if [ -n "$miss" ]; then
        echo "manual files missing: ${miss# }, skipped: $n (missing, empty or not a plain file; save them, then run Send again)"; return 1
      fi ;;
  esac
  return 0
}

# copy_sent SRC DST – copy every top-level entry of SRC into DST except SRC/local-only (HT_LOCAL: T7's listings of
# your home, /tmp, … stay on the host; HT-F5 B4). The folder sha256 and listing() skip it the same way.
copy_sent() {
  ( shopt -s nullglob dotglob; cd -- "${1:?}" || exit 1
    for e in *; do [ "$e" = "$HT_LOCAL" ] && continue; cp -R -- "$e" "${2:?}/" || exit 1; done )
}
# send_one SRC NAME – copy SRC into <inbox>/.partial-NAME, compare, rename to <inbox>/NAME; never
# overwrites or removes anything in the inbox
send_one() {
  local src=$1 n=$2 fs dst part
  if ! fs=$(ht_folder_sha "$src"); then
    echo "FAIL read $n: a file in $src could not be read (nothing sent)"; fail "read-$n"; return 1
  fi
  dst="$in/$n"; part="$in/.partial-$n"
  if [ -e "$part" ] || [ -L "$part" ]; then
    echo "FAIL partial copy in the inbox: $part"
    echo "  an earlier send of $n was cut off (not this run); its copy there may be incomplete."
    remedies "$part"
    fail "partial-$n"; return 1
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if [ -d "$dst" ] && [ ! -L "$dst" ] && [ "$(listing "$src")" = "$(listing "$dst")" ] &&
       [ "$(ht_folder_sha "$dst")" = "$fs" ]; then
      echo "already in the inbox: $n (folder sha256: $fs, the same for the inbox copy)"
    else
      echo "FAIL in the inbox but different from $src: $dst (file list, sizes or content (folder sha256) differ)"
      echo "  an earlier send (not this run) left a different copy there: incomplete, or the folder changed"
      echo "  after it was sent (e.g. notes added later). Compare first: diff -r -- '$src' '$dst'"
      remedies "$dst"
      fail "differs-$n"
    fi
    return 0
  fi
  if ! mkdir -- "$part"; then
    echo "FAIL mkdir $part (not created by this run; nothing changed)"; fail "mkdir-$n"; return 1
  fi
  if copy_sent "$src" "$part" && setfacl -R -m u:claude:rX -- "$part" &&
     [ "$(listing "$src")" = "$(listing "$part")" ] && [ "$(ht_folder_sha "$part")" = "$fs" ]; then
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      echo "FAIL $dst appeared during the copy; the copy stays as $part"; fail "race-$n"
    # ASSUMPTION: the host's mv (GNU 9.7 on the Ubuntu host) honours -n with -T; checked after the rename anyway
    elif mv -n -T -- "$part" "$dst" && [ ! -e "$part" ] && [ -d "$dst" ]; then
      echo "sent: $dst (folder sha256: $fs)"
    else
      echo "FAIL rename $part -> $dst (left as it is)"; fail "rename-$n"
    fi
  else
    echo "FAIL send $n: copy, setfacl or comparison (file list, sizes, folder sha256) failed – left as it is: '$part' (this run created it)"
    echo "  remove it after checking (rm -rf -- '$part'), then run Send again"
    fail "copy-$n"
  fi
}

if [ -n "$isrc" ]; then
  echo "interrupted T11b run: sending only $isrc (RESTORE.txt there, no RESULT line) as ${isrc##*/}.interrupted"
  echo "$smsg; no T11b process seen (no bash/sh running T11b.sh, none with this folder or its backup folder as an argument, no claude-box-setup)"
  send_one "$isrc" "${isrc##*/}.interrupted"
  ht_end
fi
for src in "${HOME:?}"/host-results/T*-*.?????? "${HOME:?}"/host-results/Send-*.??????; do
  { [ -d "$src" ] && [ ! -L "$src" ]; } || continue
  [ "${src:?}" = "${o:?}" ] && continue            # this run's own folder is still being written
  finished "$src" || continue
  send_one "$src" "${src##*/}"
done
ht_end
