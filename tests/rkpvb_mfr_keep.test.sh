#!/bin/sh
# The kernel manufacturer path following the phone (module/rkpvb_lkm.sh): why it is off (mfr_conf's reasons), what the
# last sync did (the state file status and the WebUI's Mode line read), and the keeper (keep), which syncs again when
# apps are installed or zygote64 restarts, and leaves an mfr-test alone. The finder is a stand-in that counts its runs.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
ADB="$T/adb"; P="$T/params"; mkdir -p "$ADB/rkp_mfr_auto/state" "$P"; : > "$P/apps"; : > "$P/mfr"
# zygote64 holds the keybox's value (Google); every run is counted
cat > "$T/jstr" <<J
#!/bin/sh
echo x >> "$T/runs"
[ "\$1" = find ] || exit 2
case "\$3" in
  Google) printf 'JSTR_KLASS=0x707480e8\nJSTR_FIELD=0x715465d4:0x71986d00:4\nJSTR_FIND=ok\n' ;;
  *) printf 'JSTR_KLASS=0x707480e8\nJSTR_FIND=not-found\n' ;;
esac
J
chmod 755 "$T/jstr"
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"; echo Google > "$ADB/rkp_mfr_auto/state/mfr"
printf 'com.app.one 10100 0 /x default 1\ncom.app.two 10101 0 /x default 1\ncom.cam 10102 0 /x default 1\n' > "$T/pl"
runs() { [ -f "$T/runs" ] && grep -c . "$T/runs" || echo 0; }
lkm() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="${JS:-$T/jstr}" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_ZYGOTE="${ZP-1654}" \
  RKPVB_TEST_PARAMS="$P" RKPVB_TEST=1 RKPVB_TEST_PROC_MODULES="$T/mods" sh module/rkpvb_lkm.sh "$@"; }
st() { lkm status | sed -n "s/^RKPVB_MFR_$1=//p"; }

# ---- why it is off, before anything is loaded (the mfr command shows what would be handed over)
: > "$T/mods"
has "covered and Zygisk apps counted" "$(lkm mfr)" "RKPVB_MFR_ZAPPS=0"
echo com.cam > "$ADB/rkp_mfr_auto/state/cam_auto"
has "the camera fixer counts as a Zygisk app" "$(lkm mfr)" "RKPVB_MFR_ZAPPS=1"
case "$(lkm mfr)" in *"RKPVB_MFR_APP=#"*) echo "FAIL the Zygisk count must not read as an app"; fail=1 ;; *) echo "ok   the Zygisk count is not an app" ;; esac
echo Google > "$ADB/rkp_mfr_auto/state/real_mfr"
has "keybox and phone alike: not needed" "$(lkm mfr)" "RKPVB_MFR_REASON=not-needed"
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"
: > "$ADB/rkp_mfr_auto/state/vb_mfr_off"
has "the Settings switch: switched off" "$(lkm mfr)" "RKPVB_MFR_REASON=switched-off"
rm -f "$ADB/rkp_mfr_auto/state/vb_mfr_off"
has "no finder: no-helper" "$(JS="$T/none" lkm mfr)" "RKPVB_MFR_REASON=no-helper"
echo Fairphone > "$ADB/rkp_mfr_auto/state/mfr"
has "nothing found in zygote64: not-found" "$(lkm mfr)" "RKPVB_MFR_REASON=not-found"
echo Google > "$ADB/rkp_mfr_auto/state/mfr"
check "status when not loaded" "$(st STATE) $(st REASON)" "off not-loaded"

# ---- loaded: the sync writes what it did
echo "rkpvb 1 0 - Live" > "$T/mods"
check "loaded, never synced" "$(st REASON)" "not-synced"
o=$(lkm sync)
has "sync: on" "$o" "RKPVB_MFR=on"
has "sync: the Zygisk count" "$o" "RKPVB_MFR_ZAPPS=1"
check "the state file" "$(cat "$ADB/rkp_mfr_auto/state/mfr_state")" "on ok 2 1"
check "the coverage file holds no count line" "$(grep -c '^#' "$ADB/rkp_mfr_auto/state/mfr_kmap")" "0"
check "status: on, 2 in the kernel, 1 with Zygisk" "$(st STATE) $(st REASON) $(st KAPPS) $(st ZAPPS)" "on ok 2 1"
check "status: a new zygote64 is not covered yet" "$(ZP=2001 st STATE) $(ZP=2001 st REASON)" "off zygote-restarted"
echo Google > "$ADB/rkp_mfr_auto/state/real_mfr"
lkm sync >/dev/null
check "status after a sync with nothing to do" "$(st STATE) $(st REASON)" "off not-needed"
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"
rm -f "$P/mfr"
has "an object without the parameter: old-object" "$(lkm sync)" "RKPVB_MFR_REASON=old-object"
: > "$P/mfr"
has "no zygote64" "$(ZP= lkm sync)" "RKPVB_MFR_REASON=no-zygote"

# ---- the keeper: syncs once, again only when something changed
keep() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="${JS:-$T/jstr}" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_ZYGOTE="${ZP-1654}" \
  RKPVB_TEST_PARAMS="$P" RKPVB_TEST=1 RKPVB_TEST_PROC_MODULES="$T/mods" RKPVB_KEEP_ROUNDS="$1" RKPVB_KEEP_SECS=0 \
  RKPVB_KEEP_TRIES="${2:-5}" sh module/rkpvb_lkm.sh keep; }
rm -f "$T/runs"
keep 3 >/dev/null
check "keeper: three rounds, nothing changed: one sync (two finds)" "$(runs)" "2"
check "keeper: the sync it did" "$(cat "$ADB/rkp_mfr_auto/state/mfr_state")" "on ok 2 1"
[ ! -f "$ADB/rkp_mfr_auto/state/mfr_keep.pid" ] && echo "ok   keeper: its pid file goes when it ends" || { echo "FAIL keeper pid file left"; fail=1; }
# an app installed during the first round: the next round syncs again
cat > "$T/jstr2" <<J
#!/bin/sh
echo x >> "$T/runs"
[ -f "$T/added" ] || { echo "com.app.new 10103 0 /x default 1" >> "$T/pl"; : > "$T/added"; }
printf 'JSTR_KLASS=0x707480e8\nJSTR_FIELD=0x715465d4:0x71986d00:4\nJSTR_FIND=ok\n'
J
chmod 755 "$T/jstr2"
rm -f "$T/runs"
JS="$T/jstr2" keep 3 >/dev/null
check "keeper: an app installed: synced again (four finds)" "$(runs)" "4"
has "keeper: the new app is in the kernel's list" "$(cat "$ADB/rkp_mfr_auto/state/mfr_kmap")" "10103 1"
# a new zygote64 (or the first round after one): synced; one that finds nothing is tried again, a few times only
rm -f "$T/runs"
echo Fairphone > "$ADB/rkp_mfr_auto/state/mfr"
keep 6 3 >/dev/null
check "keeper: nothing found: tried 3 times, then left until something changes" "$(runs)" "6"
echo Google > "$ADB/rkp_mfr_auto/state/mfr"
# not loaded, switched off: nothing runs
rm -f "$T/runs"; : > "$T/mods"
keep 2 >/dev/null
check "keeper: object not loaded: no find" "$(runs)" "0"
echo "rkpvb 1 0 - Live" > "$T/mods"; : > "$ADB/rkp_mfr_auto/state/vb_mfr_off"
keep 2 >/dev/null
check "keeper: switched off: no find" "$(runs)" "0"
rm -f "$ADB/rkp_mfr_auto/state/vb_mfr_off"

# ---- mfr-test holds its setting against the keeper; sync ends it; a new zygote64 ends it too
cat > "$T/jstr3" <<J
#!/bin/sh
echo x >> "$T/runs"
printf 'JSTR_KLASS=0x707480e8\nJSTR_FIELD=0x715465d4:0x71986d00:4\nJSTR_FIND=ok\n'
J
chmod 755 "$T/jstr3"
has "mfr-test: ok" "$(JS="$T/jstr3" lkm mfr-test com.app.one RKPtst)" "RKPVB_MFR_TEST=ok"
check "mfr-test: hold written with zygote64's pid" "$(cat "$ADB/rkp_mfr_auto/state/mfr_test")" "1654"
check "mfr-test: status says test" "$(st REASON)" "test"
rm -f "$T/runs"
keep 2 >/dev/null
check "keeper: leaves the test alone" "$(runs)" "0"
has "keeper: the test value stays" "$(cat "$P/mfr")" "a=RKPtst"
ZP=2001 keep 1 >/dev/null
check "keeper: a new zygote64 ends the test (synced)" "$(runs)" "2"
JS="$T/jstr3" lkm mfr-test com.app.one RKPtst >/dev/null
lkm sync >/dev/null
[ ! -f "$ADB/rkp_mfr_auto/state/mfr_test" ] && echo "ok   sync ends the test" || { echo "FAIL sync must remove the hold"; fail=1; }

# ---- the files go with the module
for f in mfr_state mfr_test mfr_keep.pid; do
  grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes $f" || { echo "FAIL uninstall.sh must remove $f"; fail=1; }
done

[ $fail = 0 ] && echo "PASS rkpvb_mfr_keep" || { echo "SOME FAILED"; exit 1; }
