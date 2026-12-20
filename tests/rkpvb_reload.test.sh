#!/bin/sh
# Hot load and the reload a module update does (module/rkpvb_lkm.sh hotload / reload / reload-after): the boot guard
# around a hot load, the same object kept in, a changed one swapped in, the old one put back when the new one will not
# load, and the result the WebUI shows for this boot only. Loads go through a stand-in (RKPVB_TEST_INSMOD) that keeps a
# fake /proc/modules; the module is a copy in a temporary folder with its own lkm/ko.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
ADB="$T/adb"; P="$T/params"; M="$T/mod"; mkdir -p "$ADB" "$P" "$M/lkm/ko"
# the parameters a loaded object has
: > "$P/apps"; : > "$P/mfr"
cp module/rkpvb_lkm.sh module/paths.sh "$M/"
echo "object v1" > "$M/lkm/ko/android14-6.1.ko"
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"; echo Xiaomi > "$ADB/rkp_mfr_auto/state/mfr"
echo "boot-1" > "$T/bootid"
: > "$T/mods"
# the stand-in: insmod <ko> <args> puts it in (unless its path matches $T/fail), rmmod takes it out; both log
cat > "$T/ins" <<S
#!/bin/sh
case "\$1" in
  insmod) echo "insmod \$2" >> "$T/log"
          if [ -f "$T/fail" ] && printf '%s' "\$2" | grep -q "\$(cat "$T/fail")"; then exit 1; fi
          echo "rkpvb 1 0 - Live" > "$T/mods"; echo "\$2" > "$T/in" ;;
  rmmod)  echo "rmmod kmap=\$([ -f "$ADB/rkp_mfr_auto/state/mfr_kmap" ] && echo yes || echo no)" >> "$T/log"; : > "$T/mods"; rm -f "$T/in" ;;
esac
S
chmod 755 "$T/ins"
lkm() { env RKPVB_TEST=1 RKPVB_TEST_INSMOD="$T/ins" RKPVB_TEST_ADB="$ADB" RKPVB_TEST_PARAMS="$P" RKPVB_TEST_PROC_MODULES="$T/mods" \
  RKPVB_TEST_RELEASE=6.1.176-android14-4-g58865985 RKPVB_TEST_UID="${DU-10104}" RKPVB_TEST_VA=0x7b63950914 RKPVB_TEST_ZYGOTE=1654 \
  RKPVB_TEST_BOOTID="$T/bootid" RKPVB_GUARD_SECS=0 RKPVB_LIVE_WAIT=1 RKPVB_TEST_PKGLIST="$T/pl" sh "$M/rkpvb_lkm.sh" "$@"; }
: > "$T/pl"
G="$ADB/rkp_mfr_auto/state/vb_lkm_guard"
ins() { [ -f "$T/log" ] && grep -c '^insmod' "$T/log" || echo 0; }

# ---- Hot load: in, recorded, a copy kept, the guard gone once it worked
has "hotload: loaded" "$(lkm hotload)" "RKPVB_STATE=loaded"
check "the object that went in" "$(cat "$T/in")" "$M/lkm/ko/android14-6.1.ko"
check "recorded with its checksum" "$(cut -d' ' -f2 "$ADB/rkp_mfr_auto/state/vb_lkm_loaded")" "$M/lkm/ko/android14-6.1.ko"
check "a copy kept for a reload to fall back on" "$(cat "$ADB/rkp_mfr_auto/lkm/loaded.ko")" "object v1"
sleep 1
[ ! -f "$G" ] && echo "ok   hotload: the guard goes once it worked" || { echo "FAIL hotload left the guard"; fail=1; }
echo "android14" > "$T/fail"; : > "$T/mods"
has "hotload that fails" "$(lkm hotload)" "RKPVB_STATE=load-failed"
[ ! -f "$G" ] && echo "ok   hotload that failed: no guard left" || { echo "FAIL a failed hotload must remove the guard"; fail=1; }
rm -f "$T/fail"

# ---- reload, the update kept the same object: nothing goes out or in
lkm hotload >/dev/null; rm -f "$T/log"
has "reload: same object" "$(lkm reload)" "RKPVB_RELOAD=same"
check "reload: same object: no insmod" "$(ins)" "0"
check "status shows it, this boot" "$(lkm status | sed -n 's/^RKPVB_RELOAD=//p')" "same"
echo "boot-2" > "$T/bootid"
check "status: a later boot does not show it" "$(lkm status | sed -n 's/^RKPVB_RELOAD=//p')" ""
echo "boot-1" > "$T/bootid"

# ---- reload, the update changed the object: the new one goes in, Zygisk holds the manufacturer meanwhile
echo "object v2" > "$M/lkm/ko/android14-6.1.ko"
printf 'zp=1654\n10104 2\n' > "$ADB/rkp_mfr_auto/state/mfr_kmap"
rm -f "$T/log"
has "reload: a changed object goes in" "$(lkm reload)" "RKPVB_RELOAD=reloaded"
check "reload: one insmod, of the new object" "$(grep '^insmod' "$T/log")" "insmod $M/lkm/ko/android14-6.1.ko"
check "reload: the coverage file was gone before the old object went out" "$(grep '^rmmod' "$T/log")" "rmmod kmap=no"
check "reload: the copy is the new one now" "$(cat "$ADB/rkp_mfr_auto/lkm/loaded.ko")" "object v2"
sleep 1
[ ! -f "$G" ] && echo "ok   reload: the guard goes once it worked" || { echo "FAIL reload left the guard"; fail=1; }

# ---- reload, the new object will not load: the copy of the old one goes back in
echo "object v3" > "$M/lkm/ko/android14-6.1.ko"
echo "lkm/ko/android14-6.1.ko" > "$T/fail"
rm -f "$T/log"
has "reload: the new one fails: the old one stays" "$(lkm reload)" "RKPVB_RELOAD=kept-old"
check "reload: the copy went back in" "$(cat "$T/in")" "$ADB/rkp_mfr_auto/lkm/loaded.ko"
check "reload: and it is still the old object" "$(cat "$ADB/rkp_mfr_auto/lkm/loaded.ko")" "object v2"
check "status: kept-old" "$(lkm status | sed -n 's/^RKPVB_RELOAD=//p')" "kept-old"

# ---- neither loads: off, said so, no guard left
echo "ko" > "$T/fail"
rm -f "$T/log"
has "reload: nothing loads: failed" "$(lkm reload)" "RKPVB_RELOAD=failed"
check "reload: failed: not loaded" "$(cat "$T/mods")" ""
[ ! -f "$G" ] && echo "ok   reload: failed: no guard left" || { echo "FAIL a failed reload must remove the guard"; fail=1; }
rm -f "$T/fail"
has "reload: not loaded: nothing to do" "$(lkm reload)" "RKPVB_RELOAD=not-loaded"

# ---- reload-after: waits for the staged files to go live, then reloads with the live script
lkm hotload >/dev/null
mkdir -p "$T/staged"
has "reload-after: files never went live" "$(lkm reload-after "$T/staged" "$M")" "RKPVB_RELOAD=not-live"
rmdir "$T/staged"
has "reload-after: live: the live script reloads" "$(lkm reload-after "$T/staged" "$M")" "RKPVB_RELOAD=same"

# ---- unload forgets what was in
has "unload" "$(lkm unload)" "RKPVB_STATE=unloaded"
[ ! -f "$ADB/rkp_mfr_auto/state/vb_lkm_loaded" ] && [ ! -f "$ADB/rkp_mfr_auto/lkm/loaded.ko" ] && echo "ok   unload drops the record and the copy" \
  || { echo "FAIL unload must drop the record and the copy"; fail=1; }

# ---- probe: an install without Zygisk asks whether the object runs here (customize.sh)
A="$ADB/rkp_mfr_auto/state/vb_lkm_auto"; rm -f "$A"; : > "$T/mods"
has "a plain load with nothing to patch still refuses" "$(DU= lkm load)" "RKPVB_STATE=no-duck"
o=$(DU= lkm probe)
has "probe: loads even with nothing to patch yet" "$o" "RKPVB_PROBE=ok"
has "probe: by a hot load" "$o" "RKPVB_PROBE_HOW=hotload"
[ -f "$A" ] && echo "ok   probe: load at every boot turned on" || { echo "FAIL probe must turn on load at boot"; fail=1; }
has "probe: already loaded counts" "$(lkm probe)" "RKPVB_PROBE_HOW=loaded"
lkm unload >/dev/null; rm -f "$A"
echo "ko" > "$T/fail"
o=$(lkm probe)
has "probe: the object will not load: fail" "$o" "RKPVB_PROBE=fail"
has "probe: says why" "$o" "RKPVB_PROBE_WHY=load-failed"
[ ! -f "$A" ] && echo "ok   probe that failed: load at boot stays off" || { echo "FAIL a failed probe must not turn on load at boot"; fail=1; }
rm -f "$T/fail"

# ---- the installer starts it only while the object is in, in its own session, after the hot install
grep -q 'reload-after "\$MODPATH" "\$LIVE_DIR"' module/customize.sh && echo "ok   installer: reload-after with the staged and live folders" \
  || { echo "FAIL customize.sh must run reload-after"; fail=1; }
awk '/reload-after/ { r = NR } /Hot-install complete/ { h = NR } /grep -q .\^rkpvb . \/proc\/modules/ { g = NR } END { exit !(g && r > g && h > r) }' module/customize.sh \
  && echo "ok   installer: only when rkpvb is loaded, before the hot install ends" || { echo "FAIL customize.sh order"; fail=1; }
for f in vb_lkm_loaded vb_lkm_reload; do
  grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes $f" || { echo "FAIL uninstall.sh must remove $f"; fail=1; }
done

[ $fail = 0 ] && echo "PASS rkpvb_reload" || { echo "SOME FAILED"; exit 1; }
