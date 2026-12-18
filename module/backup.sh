#!/system/bin/sh
# Backups of this module's settings, and restoring them.
#   sh backup.sh save <kind> [force]   keep a copy of the current file before it changes
#                                      (skipped when it equals the newest backup, or, without "force", when the newest
#                                      backup is less than 10 minutes old: one backup per editing session, not per switch)
#   sh backup.sh now                   keep a copy of every file now (Back up now)
#   sh backup.sh list                  BK=<kind>|<file>|<epoch>|<summary>, newest first
#   sh backup.sh restore <file>        put a backup back; the current file is backed up first, so a restore can be undone
#   sh backup.sh migrate-black [first] one time only (installer): Blacklist becomes the default list mode. A whitelist
#                                      user is switched over: the old list and mode are backed up, the list is emptied
#                                      (so the apps they had whitelisted still get their real manufacturer) and a notice
#                                      for the WebUI is left. After that the user can pick Whitelist again; it is kept.
# Kinds: exclude (the app list), mode (whitelist / blacklist), conf (settings: debug log), vbapps (the apps picked for
# the green boot state, Apps tab > Boot state).
# Prints BK_RESULT=ok|same|recent|nofile|badname|missing|failed.
ADB="${RKP_TEST_ADB:-/data/adb}"
RKP_ADB="$ADB"; . "$(dirname "$0")/paths.sh" || exit 1   # where the module keeps its files: one folder, see paths.sh
BK="$RKP_BACKUP"
KEEP=20
WINDOW=600

path_of() {
  case "$1" in
    exclude) echo "$RKP_STATE/exclude" ;;
    mode)    echo "$RKP_STATE/mode" ;;
    conf)    echo "$RKP_STATE/conf" ;;
    vbapps)  echo "$RKP_STATE/vb_apps" ;;
    *) return 1 ;;
  esac
}
# backups of one kind, newest first (names carry the time, so they sort by it)
list_kind() { ls -1 "$BK" 2>/dev/null | grep -E "^$1\.[0-9]{8}-[0-9]{6}(-[0-9]+)?\$" | sort -r; }

save() {
  k="$1"; f=$(path_of "$k") || { echo "BK_RESULT=badname"; return 1; }
  [ -f "$f" ] || { echo "BK_RESULT=nofile"; return 0; }
  mkdir -p "$BK" && chmod 700 "$BK" 2>/dev/null
  last=$(list_kind "$k" | head -n 1)
  if [ -n "$last" ]; then
    cmp -s "$f" "$BK/$last" && { echo "BK_RESULT=same"; return 0; }
    if [ "$2" != force ]; then
      age=$(( $(date +%s) - $(stat -c %Y "$BK/$last" 2>/dev/null || echo 0) ))
      [ "$age" -ge 0 ] && [ "$age" -lt "$WINDOW" ] && { echo "BK_RESULT=recent"; return 0; }
    fi
  fi
  ts=$(date +%Y%m%d-%H%M%S); n="$k.$ts"
  # Same second as the newest backup: number it after that one (zero-padded, so the names still sort by time; a name
  # freed by pruning is never reused, it would sort as the oldest).
  case "$last" in
    "$k.$ts"|"$k.$ts"-*)
      i=${last#"$k.$ts"}; i=$(echo "${i#-}" | sed 's/^0*//'); i=$(( ${i:-0} + 1 ))
      n="$k.$ts-$(printf '%03d' "$i")" ;;
  esac
  cp "$f" "$BK/$n" && chmod 600 "$BK/$n" || { rm -f "$BK/$n"; echo "BK_RESULT=failed"; return 1; }
  list_kind "$k" | tail -n +$((KEEP + 1)) | while read -r o; do rm -f "$BK/$o"; done
  echo "BK_RESULT=ok"
}

summary() {
  case "$1" in
    exclude|vbapps) echo "$(grep -cE '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' "$2" 2>/dev/null)" ;;
    mode)    [ "$(head -n 1 "$2" 2>/dev/null)" = white ] && echo white || echo black ;;
    conf)    grep -q '^DEBUG_LOG=1' "$2" 2>/dev/null && echo debug1 || echo debug0 ;;
  esac
}

case "$1" in
  save) save "$2" "$3" ;;
  now)
    for k in exclude mode conf vbapps; do r=$(save "$k" force); echo "$k: $r"; done ;;
  list)
    for k in exclude mode conf vbapps; do
      list_kind "$k" | while read -r f; do
        echo "BK=$k|$f|$(stat -c %Y "$BK/$f" 2>/dev/null)|$(summary "$k" "$BK/$f")"
      done
    done ;;
  restore)
    name="$2"
    echo "$name" | grep -qE '^(exclude|mode|conf|vbapps)\.[0-9]{8}-[0-9]{6}(-[0-9]+)?$' || { echo "BK_RESULT=badname"; exit 0; }
    [ -f "$BK/$name" ] || { echo "BK_RESULT=missing"; exit 0; }
    k="${name%%.*}"; f=$(path_of "$k")
    save "$k" force >/dev/null
    cp "$BK/$name" "$f.restore.tmp" && chmod 0644 "$f.restore.tmp" && mv -f "$f.restore.tmp" "$f" || { rm -f "$f.restore.tmp"; echo "BK_RESULT=failed"; exit 0; }
    echo "BK_RESULT=ok"
    echo "BK_KIND=$k" ;;
  migrate-black)
    MARK="$RKP_STATE/mode_migrated"; MODE_F="$RKP_STATE/mode"; EX_F="$RKP_STATE/exclude"
    NOTE="$RKP_STATE/mode_notice"
    if [ -f "$MARK" ]; then echo "MIGRATE_RESULT=done"; exit 0; fi
    cur=$(head -n 1 "$MODE_F" 2>/dev/null)
    if [ "$2" = first ] || [ "$cur" = black ]; then
      printf 'black\n' > "$MODE_F" && chmod 0644 "$MODE_F" 2>/dev/null
      touch "$MARK"; [ "$2" = first ] && echo "MIGRATE_RESULT=fresh" || echo "MIGRATE_RESULT=already"; exit 0
    fi
    # whitelist (an old build wrote "white", or no file = the old default): keep a copy of both, then switch
    [ -f "$MODE_F" ] || printf 'white\n' > "$MODE_F"
    save mode force >/dev/null
    apps=0
    if [ -f "$EX_F" ]; then
      apps=$(grep -cE '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' "$EX_F" 2>/dev/null)
      save exclude force >/dev/null   # (save uses $n itself: the count lives in $apps)
      : > "$EX_F"; chmod 0644 "$EX_F" 2>/dev/null
    fi
    printf 'black\n' > "$MODE_F" && chmod 0644 "$MODE_F" 2>/dev/null
    printf '%s\n' "${apps:-0}" > "$NOTE"; chmod 0644 "$NOTE" 2>/dev/null
    touch "$MARK"
    echo "MIGRATE_RESULT=migrated"; echo "MIGRATE_APPS=${apps:-0}" ;;
  *) echo "usage: backup.sh save <exclude|mode|conf|vbapps> [force] | now | list | restore <file> | migrate-black [first]"; exit 1 ;;
esac
exit 0
