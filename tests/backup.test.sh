#!/bin/sh
# Fixture test for module/backup.sh: backups are made before changes (one per 10 minutes, none when nothing changed),
# the newest 20 are kept, restore puts a backup back and backs up the current file first.
cd "$(dirname "$0")/.." || exit 1
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d); export RKP_TEST_ADB="$T"
B="sh module/backup.sh"; BK="$T/rkp_mfr_auto/backup"; EX="$T/rkp_mfr_auto/state/exclude"
chk "no file yet: nothing to back up" '$B save exclude | grep -q "BK_RESULT=nofile"'
printf 'com.a.one\ncom.b.two\n' > "$EX"
chk "first save makes a backup" '$B save exclude | grep -q "BK_RESULT=ok" && [ "$(ls "$BK" | wc -l)" = 1 ]'
chk "backup folder only for root (700)" '[ "$(stat -c %a "$BK")" = 700 ]'
chk "unchanged file: no second backup" '$B save exclude | grep -q "BK_RESULT=same"'
printf 'com.a.one\n' > "$EX"
chk "changed again within 10 minutes: skipped" '$B save exclude | grep -q "BK_RESULT=recent"'
chk "force (Back up now, restore): made anyway" '$B save exclude force | grep -q "BK_RESULT=ok" && [ "$(ls "$BK" | wc -l)" = 2 ]'
touch -d "@$(( $(date +%s) - 700 ))" "$BK"/exclude.* ; printf 'com.c.three\n' > "$EX"
chk "after 10 minutes: a new one" '$B save exclude | grep -q "BK_RESULT=ok"'
L=$($B list)
chk "list: newest first, with app count" 'echo "$L" | head -n 1 | grep -qE "^BK=exclude\|exclude\.[0-9]{8}-[0-9]{6}(-[0-9]+)?\|[0-9]+\|1$"'
first=$(ls "$BK" | sort | head -n 1)   # the oldest: com.a.one + com.b.two
R=$($B restore "$first")
chk "restore: ok and says which kind" 'echo "$R" | grep -q "BK_RESULT=ok" && echo "$R" | grep -q "BK_KIND=exclude"'
chk "restore: the file is back" '[ "$(cat "$EX")" = "$(printf "com.a.one\ncom.b.two")" ]'
chk "restore: readable by the Zygisk side (644)" '[ "$(stat -c %a "$EX")" = 644 ]'
chk "restore: the replaced file was backed up first (undo)" 'grep -lx "com.c.three" "$BK"/exclude.* >/dev/null'
chk "restore: bad names refused" '$B restore "../../etc/passwd" | grep -q badname && $B restore "exclude.20260101-000000" | grep -q missing'
printf 'black\n' > "$T/rkp_mfr_auto/state/mode"; printf 'DEBUG_LOG=1\n' > "$T/rkp_mfr_auto/state/conf"
$B now >/dev/null
L=$($B list)
chk "Back up now: mode and settings too, summaries" 'echo "$L" | grep -q "^BK=mode|.*|black$" && echo "$L" | grep -q "^BK=conf|.*|debug1$"'
for i in $(seq 1 25); do printf 'com.x.n%s\n' "$i" > "$EX"; $B save exclude force >/dev/null; done
chk "only the newest 20 are kept" '[ "$(ls "$BK" | grep -c "^exclude\.")" = 20 ] && grep -qx com.x.n25 "$(ls -d "$BK"/exclude.* | sort | tail -n 1)"'
# migrate-black: Blacklist becomes the default, once
M="$T/rkp_mfr_auto/state/mode"; MK="$T/rkp_mfr_auto/state/mode_migrated"; NT="$T/rkp_mfr_auto/state/mode_notice"
rm -f "$M" "$MK" "$NT"; printf 'com.wl.one\ncom.wl.two\n' > "$EX"; nb=$(ls "$BK" | wc -l)
R=$($B migrate-black)
chk "migrate: old whitelist (no mode file) switched to black" 'echo "$R" | grep -q "MIGRATE_RESULT=migrated" && [ "$(cat "$M")" = black ]'
chk "migrate: list emptied, count in the notice" '[ ! -s "$EX" ] && [ "$(cat "$NT")" = 2 ] && echo "$R" | grep -q "MIGRATE_APPS=2"'
chk "migrate: old list and mode backed up" 'grep -lx com.wl.two "$BK"/exclude.* >/dev/null && grep -lx white "$BK"/mode.* >/dev/null'
printf 'white\n' > "$M"; printf 'com.mine\n' > "$EX"
chk "migrate: only once, user's Whitelist choice kept" '$B migrate-black | grep -q "MIGRATE_RESULT=done" && [ "$(cat "$M")" = white ] && grep -qx com.mine "$EX"'
rm -f "$M" "$MK" "$NT"; printf 'black\n' > "$M"
chk "migrate: already black: list kept, no notice" '$B migrate-black | grep -q "MIGRATE_RESULT=already" && grep -qx com.mine "$EX" && [ ! -f "$NT" ] && [ -f "$MK" ]'
rm -f "$M" "$MK" "$NT"
chk "migrate: first install: black, no notice" '$B migrate-black first | grep -q "MIGRATE_RESULT=fresh" && [ "$(cat "$M")" = black ] && [ ! -f "$NT" ]'
rm -rf "$T"
[ "$fail" = 0 ] && echo "backup.sh: all passed" || { echo "backup.sh: FAILED"; exit 1; }
