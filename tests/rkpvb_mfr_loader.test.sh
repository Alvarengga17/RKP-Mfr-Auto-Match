#!/bin/sh
# Build's manufacturer through the kernel object, the loader's side (module/rkpvb_lkm.sh mfr_conf / mfr_sync): the
# objects the finder reports, what each installed app gets (the Zygisk companion's rules), the ranges handed to the
# object and the coverage file the companion reads. The finder is a stand-in here; tests/rkpvb_jstr.test.sh covers it.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
ADB="$T/adb"; P="$T/params"; mkdir -p "$ADB/rkp_mfr_auto/state" "$P"
# the finder: zygote64 holds the keybox's value (Google) in both fields
cat > "$T/jstr" <<'J'
#!/bin/sh
[ "$1" = find ] || exit 2
case "$3" in
  Google) printf 'JSTR_KLASS=0x707480e8\nJSTR_FIELD=0x715465d4:0x71986d00:4\nJSTR_FIELD=0x715465d8:0x71986d18:4\nJSTR_FIND=ok\n' ;;
  *) printf 'JSTR_KLASS=0x707480e8\nJSTR_CANDIDATES=0\nJSTR_FIND=not-found\n' ;;
esac
J
chmod 755 "$T/jstr"
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"; echo Google > "$ADB/rkp_mfr_auto/state/mfr"
printf 'com.bank.app\n' > "$ADB/rkp_mfr_auto/state/exclude"
cat > "$T/pl" <<'L'
com.app.one 10100 0 /x default 1
com.app.two 10101 0 /x default 1
com.bank.app 10102 0 /x default 1
com.app.three 10103 0 /x default 1
com.eltavine.duckdetector 10104 0 /x default 1
com.google.android.gms 10105 0 /x default 1
com.google.android.gsf 10105 0 /x default 1
me.weishu.kernelsu 10106 0 /x default 1
com.app.four 10110 0 /x default 1
com.shared.one 10120 0 /x default 1
com.android.vending 10120 0 /x default 1
android 1000 0 /x default 1
L
run() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="$T/jstr" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_ZYGOTE=1654 RKPVB_TEST_PARAMS="$P" \
  RKPVB_TEST=1 RKPVB_TEST_PROC_MODULES="$T/mods" sh module/rkpvb_lkm.sh "$@"; }

# not loaded: what it would hand over
o=$(run mfr)
check "blacklist: the listed app keeps the keybox's value (0), the rest get the real one (1); Duck the keybox's (2)" \
  "$(printf '%s\n' "$o" | sed -n 's/^RKPVB_MFR_APP=//p' | tr '\n' ' ')" "10100 1 10101 1 10102 0 10103 1 10104 2 10105 0 10106 1 10110 1 "
has "the value: zygote's objects, the two values, the ranges" "$o" \
  'zp=1654;k=0x707480e8;o=0x71986d00:Google,0x71986d18:Google;a=Xiaomi;b=Google;m=10100-10101:1,10102:0,10103:1,10104:2,10105:0,10106:1,10110:1'
case "$o" in *10120*) echo "FAIL a uid shared by packages that disagree must stay with Zygisk"; fail=1 ;; *) echo "ok   a uid shared by packages that disagree stays with Zygisk" ;; esac
case "$o" in *"1000 "*|*":1000"*) echo "FAIL a system uid must not be listed"; fail=1 ;; *) echo "ok   system uids are not listed" ;; esac
# Android 17: Duck's override is the Zygisk part's; in LKM mode (installed without Zygisk) the object gives Duck the
# keybox's value instead
export RKPVB_TEST_SDK=37
check "Android 17: Duck stays with Zygisk" "$(run mfr | grep -c '^RKPVB_MFR_APP=10104 ')" "0"
: > "$ADB/rkp_mfr_auto/state/lkm_mode"
check "Android 17, LKM mode: the object covers Duck" "$(run mfr | sed -n 's/^RKPVB_MFR_APP=10104 //p')" "2"
rm -f "$ADB/rkp_mfr_auto/state/lkm_mode"; unset RKPVB_TEST_SDK

# loaded: written to the object, and the coverage file for the companion
echo "rkpvb 1 0 - Live" > "$T/mods"; : > "$P/mfr"
o=$(run mfr)
has "loaded: on" "$o" "RKPVB_MFR=on"
has "loaded: 8 apps covered" "$o" "RKPVB_MFR_APPS=8"
has "written to the object" "$(cat "$P/mfr")" "zp=1654;k=0x707480e8;o=0x71986d00:Google"
check "the coverage file: zygote64's pid first" "$(head -n 1 "$ADB/rkp_mfr_auto/state/mfr_kmap")" "zp=1654"
has "the coverage file: the apps" "$(cat "$ADB/rkp_mfr_auto/state/mfr_kmap")" "10104 2"

# whitelist mode: only the listed app (and managers) get the real value
echo white > "$ADB/rkp_mfr_auto/state/mode"
o=$(run mfr)
check "whitelist (the shared uid agrees here: covered)" "$(sed -n '2,$p' "$ADB/rkp_mfr_auto/state/mfr_kmap" | tr '\n' ' ')" "10100 0 10101 0 10102 1 10103 0 10104 2 10105 0 10106 1 10110 0 10120 0 "
rm -f "$ADB/rkp_mfr_auto/state/mode"

# Pixel Camera fixer: stays with Zygisk
echo com.app.three > "$ADB/rkp_mfr_auto/state/cam_auto"
o=$(run mfr)
case "$(cat "$ADB/rkp_mfr_auto/state/mfr_kmap")" in *"10103 "*) echo "FAIL the camera app must stay with Zygisk"; fail=1 ;; *) echo "ok   the camera app stays with Zygisk" ;; esac
has "the ranges skip it" "$(cat "$P/mfr")" "m=10100-10101:1,10102:0,10104:2"
rm -f "$ADB/rkp_mfr_auto/state/cam_auto"

# a value that does not fit the objects' size: those apps stay with Zygisk
echo "Fairphone" > "$ADB/rkp_mfr_auto/state/real_mfr"
o=$(run mfr)
check "a value of another size: only the keybox's and none are covered" "$(sed -n '2,$p' "$ADB/rkp_mfr_auto/state/mfr_kmap" | tr '\n' ' ')" "10102 0 10104 2 10105 0 "
echo Xiaomi > "$ADB/rkp_mfr_auto/state/real_mfr"

# nothing to do: one manufacturer, switched off, unloaded
echo Xiaomi > "$ADB/rkp_mfr_auto/state/mfr"
o=$(run mfr)
has "one manufacturer: off" "$o" "RKPVB_MFR=off"
check "and the object is told so" "$(cat "$P/mfr")" ""
[ ! -f "$ADB/rkp_mfr_auto/state/mfr_kmap" ] && echo "ok   and the companion takes everything" || { echo "FAIL coverage file left"; fail=1; }
echo Google > "$ADB/rkp_mfr_auto/state/mfr"
: > "$ADB/rkp_mfr_auto/state/vb_mfr_off"
has "switched off" "$(run mfr)" "RKPVB_MFR=off"
rm -f "$ADB/rkp_mfr_auto/state/vb_mfr_off"
run mfr >/dev/null
: > "$T/mods"
env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_PROC_MODULES="$T/mods" sh module/rkpvb_lkm.sh unload >/dev/null 2>&1
[ ! -f "$ADB/rkp_mfr_auto/state/mfr_kmap" ] && echo "ok   unload hands everything back to the companion" || { echo "FAIL unload must remove the coverage file"; fail=1; }
# trying the kernel path on one app with a value of your choice
echo "rkpvb 1 0 - Live" > "$T/mods"
cat > "$T/jstr" <<'J'
#!/bin/sh
printf 'JSTR_KLASS=0x707480e8\nJSTR_FIELD=0x715465d4:0x71986d00:4\nJSTR_FIELD=0x715465d8:0x71986d18:4\nJSTR_FIND=ok\n'
J
o=$(env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="$T/jstr" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_ZYGOTE=1654 RKPVB_TEST_PARAMS="$P" \
  RKPVB_TEST_PROC_MODULES="$T/mods" RKPVB_TEST=1 sh module/rkpvb_lkm.sh mfr-test com.eltavine.duckdetector RKPtest)
has "mfr-test: ok" "$o" "RKPVB_MFR_TEST=ok"
check "mfr-test: only that app, the value given" "$(cat "$P/mfr")" "zp=1654;k=0x707480e8;o=0x71986d00:test,0x71986d18:test;a=RKPtest;b=RKPtest;m=10104:1"
check "mfr-test: the companion leaves it to the object" "$(tr '\n' ' ' < "$ADB/rkp_mfr_auto/state/mfr_kmap")" "zp=1654 10104 1 "
has "mfr-test: a value of another size class" "$(env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="$T/jstr" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_PARAMS="$P" \
  RKPVB_TEST_PROC_MODULES="$T/mods" RKPVB_TEST=1 RKPVB_TEST_ZYGOTE=1654 sh module/rkpvb_lkm.sh mfr-test com.app.one RKPtest-long-value)" "RKPVB_MFR_TEST=does-not-fit"
has "mfr-test: a value with a separator" "$(env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_PROC_MODULES="$T/mods" RKPVB_TEST=1 sh module/rkpvb_lkm.sh mfr-test com.app.one 'a;b')" "RKPVB_MFR_TEST=bad-value"
# a test build's zip has no exec bits: the helper arrives 0644 and must still run (it read as not-found before)
mt() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_JSTR="$1" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_PARAMS="$P" \
  RKPVB_TEST_PROC_MODULES="$T/mods" RKPVB_TEST=1 ${2:+RKPVB_TEST_ZYGOTE=$2} sh module/rkpvb_lkm.sh mfr-test com.eltavine.duckdetector RKPtest; }
cp "$T/jstr" "$T/jstr644"; chmod 0644 "$T/jstr644"
has "mfr-test: a helper without exec bits still runs" "$(mt "$T/jstr644" 1654)" "RKPVB_MFR_TEST=ok"
[ -x "$T/jstr644" ] && echo "ok   mfr-test: the helper is made executable" || { echo "FAIL mfr-test must make the helper executable"; fail=1; }
has "mfr-test: no helper" "$(mt "$T/none" 1654)" "RKPVB_MFR_TEST=no-helper"
has "mfr-test: no zygote64" "$(mt "$T/jstr" "")" "RKPVB_MFR_TEST=no-zygote"
printf '#!/bin/sh\necho "cannot read /proc/1654/mem: Permission denied" >&2\nprintf "JSTR_KLASS=0x707480e8\\nJSTR_FIND=not-found\\n"\n' > "$T/jstrnf"; chmod 755 "$T/jstrnf"
o=$(mt "$T/jstrnf" 1654)
has "mfr-test: nothing found" "$o" "RKPVB_MFR_TEST=not-found"
has "mfr-test: says what the finder said" "$o" "RKPVB_MFR_TEST_FIND=not-found"
has "mfr-test: and its error" "$o" "RKPVB_MFR_TEST_ERR=cannot read /proc/1654/mem: Permission denied"
printf '#!/bin/sh\nexit 1\n' > "$T/jstrq"; chmod 755 "$T/jstrq"
has "mfr-test: a finder that prints nothing" "$(mt "$T/jstrq" 1654)" "RKPVB_MFR_TEST_FIND=no-output"
grep -q 'lkm/helper/\*/rkpvb_jstr' module/customize.sh && echo "ok   install marks the helpers executable" || { echo "FAIL customize.sh must set 0755 on the helpers"; fail=1; }
grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes the coverage file" || { echo "FAIL uninstall.sh must remove mfr_kmap"; fail=1; }
grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes the switch" || { echo "FAIL uninstall.sh must remove vb_mfr_off"; fail=1; }

[ $fail = 0 ] && echo "PASS rkpvb_mfr_loader" || { echo "SOME FAILED"; exit 1; }
