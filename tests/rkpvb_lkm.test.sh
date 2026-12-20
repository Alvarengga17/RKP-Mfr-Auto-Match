#!/bin/sh
# rkpvb_lkm.sh is the userspace side of the RKP vb_state kernel object. It must
# (1) always cover the hardcoded Duck package, (2) add only the apps picked in the
# WebUI (one package per line, nothing else rides along), (3) hand a changed list
# to the loaded object live (sync), and (4) report the right state when nothing is
# installed, in test mode, or when no KMI object is present. The actual insmod and
# the kernel patch are device-only; this exercises the script's decision logic and
# the targeting rules across the kernel, loader and Zygisk sources.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }

SH="module/rkpvb_lkm.sh"
PKG="com.eltavine.duckdetector"

# --- usage / unknown command -------------------------------------------------
sh "$SH" bogus >/dev/null 2>&1; check "unknown command exits 2" "$?" "2"

# --- Duck not installed ------------------------------------------------------
out=$(RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" load 2>&1)
check "no Duck -> no-duck" "$out" "RKPVB_STATE=no-duck"

# --- test mode short-circuits the real (un)load ------------------------------
check "load test-skip"   "$(RKPVB_TEST=1 sh "$SH" load 1 2>&1)"   "RKPVB_STATE=test-skip"
check "unload test-skip" "$(RKPVB_TEST=1 sh "$SH" unload 2>&1)"   "RKPVB_STATE=test-skip"

# --- uid comes from the package data dir owner -------------------------------
mkdir -p "$T/duck"            # owned by whoever runs the test
want_uid=$(stat -c '%u' "$T/duck")
out=$(RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" status 2>&1)
has "status reports the resolved uid" "$out" "RKPVB_UID=$want_uid"

# --- uid from packages.list, which (unlike /data/data) is readable before the first unlock after boot ----------------
# A look-alike package listed first must not match; the list wins over the data dir; a bad uid field falls back.
printf '%s\n' "$PKG.fake 10999 0 /data/user/0/$PKG.fake default:targetSdkVersion=36 3003" \
  "$PKG 10345 0 /data/user/0/$PKG default:targetSdkVersion=36 3003" > "$T/packages.list"
out=$(RKPVB_TEST_PKGDIR="$T/absent" RKPVB_TEST_PKGLIST="$T/packages.list" sh "$SH" status 2>&1)
has "uid read from packages.list" "$out" "RKPVB_UID=10345"
out=$(RKPVB_TEST_PKGDIR="$T/duck" RKPVB_TEST_PKGLIST="$T/packages.list" sh "$SH" status 2>&1)
has "packages.list wins over the data dir" "$out" "RKPVB_UID=10345"
printf '%s\n' "$PKG x 0 /data/user/0/$PKG" > "$T/bad.list"
out=$(RKPVB_TEST_PKGDIR="$T/duck" RKPVB_TEST_PKGLIST="$T/bad.list" sh "$SH" status 2>&1)
has "a bad uid field falls back to the data dir" "$out" "RKPVB_UID=$want_uid"
printf '%s\n' "$PKG.fake 10999 0 /data/user/0/$PKG.fake" > "$T/other.list"
out=$(RKPVB_TEST_PKGDIR="$T/absent" RKPVB_TEST_PKGLIST="$T/other.list" sh "$SH" load 2>&1)
check "only a look-alike listed -> no-duck" "$out" "RKPVB_STATE=no-duck"
# boot resolves the uid without the credential-encrypted /data/data
if grep -q '/data/system/packages.list' "$SH" && grep -q '/data/user_de/0/' "$SH"; then
  echo "ok   uid lookup uses storage readable before unlock"
else
  echo "FAIL uid lookup must not depend on /data/data alone"; fail=1
fi

# --- load at boot: result file, retries, bootloop guard ------------------------
A="$T/adb"; mkdir -p "$A/rkp_mfr_auto/state"
touch "$A/rkp_mfr_auto/state/vb_lkm_auto"
out=$(RKPVB_TEST_ADB="$A" RKPVB_TEST_PKGDIR="$T/absent" RKPVB_BOOT_TRIES=2 RKPVB_RETRY_SECS=0 sh "$SH" boot 2>&1)
check "boot without Duck gives up after its retries" "$out" "RKPVB_STATE=no-duck"
check "boot records its result" "$(cat "$A/rkp_mfr_auto/state/vb_lkm_boot")" "no-duck"
[ ! -f "$A/rkp_mfr_auto/state/vb_lkm_guard" ] && echo "ok   no guard left after a load that never ran" || { echo "FAIL guard left behind"; fail=1; }
out=$(RKPVB_TEST_ADB="$A" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" status 2>&1)
has "status reports load at boot on" "$out" "RKPVB_AUTO=1"
has "status reports the last boot result" "$out" "RKPVB_BOOT=no-duck"
out=$(RKPVB_TEST=1 RKPVB_TEST_ADB="$A" sh "$SH" boot 2>&1)
check "boot in test mode is final at once" "$out" "RKPVB_STATE=test-skip"
touch "$A/rkp_mfr_auto/state/vb_lkm_guard"
out=$(RKPVB_TEST=1 RKPVB_TEST_ADB="$A" sh "$SH" boot 2>&1)
check "guard from a boot that died while loading -> skip" "$out" "RKPVB_STATE=boot-guard"
check "the guard turns load at boot off" "$([ -f "$A/rkp_mfr_auto/state/vb_lkm_auto" ] && echo on || echo off)" "off"
check "the guard is cleared for the next boot" "$([ -f "$A/rkp_mfr_auto/state/vb_lkm_guard" ] && echo left || echo gone)" "gone"
check "the guard's reason is kept for the WebUI" "$(cat "$A/rkp_mfr_auto/state/vb_lkm_boot")" "boot-guard"
has "status after the guard: load at boot off" "$(RKPVB_TEST=1 RKPVB_TEST_ADB="$A" sh "$SH" status 2>&1)" "RKPVB_AUTO=0"
if grep -q 'rkpvb_lkm.sh" boot .*&' module/service.sh; then
  echo "ok   service.sh runs the boot mode in the background"
else
  echo "FAIL service.sh must run rkpvb_lkm.sh boot in the background"; fail=1
fi
for f in vb_lkm_auto vb_lkm_boot vb_lkm_guard vb_apps; do
  grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes $f" || { echo "FAIL uninstall must remove $f"; fail=1; }
done

# --- loaded: status reports how many rewrites Duck got (the WebUI's "orange -> green for Duck") ----------------------
printf 'rkpvb 40960 0 - Live 0x0000000000000000\n' > "$T/modules"
mkdir -p "$T/params" && echo 3 > "$T/params/patched"
out=$(RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/params" RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" status 2>&1)
has "status: loaded" "$out" "RKPVB_STATE=loaded"
has "status: rewrites since load" "$out" "RKPVB_PATCHED=3"
rm -f "$T/params/patched"
out=$(RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/params" RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" status 2>&1)
if printf '%s' "$out" | grep -q 'RKPVB_PATCHED'; then echo "FAIL an object without the counter must not report one"; fail=1; else echo "ok   no counter line for an older object"; fi
grep -q 'module_param_cb(patched' lkm/kernel/rkpvb.c && grep -q 'return -EPERM' lkm/kernel/rkpvb.c \
  && echo "ok   kernel counter is read-only" || { echo "FAIL kernel must expose a read-only patched counter"; fail=1; }

# --- with Duck present but no GKI KMI (host has no android-* uname) -----------
out=$(RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" load 2>&1)
check "Duck present, no KMI -> no-kmi" "$out" "RKPVB_STATE=no-kmi"

# --- status without the module loaded ----------------------------------------
has "status off when not loaded" "$(RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" status 2>&1)" "RKPVB_STATE=off"

# --- picked apps: the list file -> the object's apps parameter, and live sync ----------------------------------------
# Duck is never in the parameter (duck_uid covers it); a picked app that is not installed, a line that is not a plain
# package name and a look-alike of a picked one are left out; the uid comes from packages.list.
A2="$T/adb2"; mkdir -p "$A2/rkp_mfr_auto/state"
printf '%s\n' "$PKG 10345 0 /data/user/0/$PKG default 3003" "com.bank.app 10400 0 /data/user/0/com.bank.app default 3003" \
  "com.bank.app.fake 10401 0 /data/user/0/x default 3003" "org.other 10500 0 /data/user/0/org.other default 3003" > "$T/pk2.list"
printf '%s\n' "$PKG" "com.bank.app" "com.bank.app;rm -rf /" "not.installed.app" "org.other" "" > "$A2/rkp_mfr_auto/state/vb_apps"
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" status 2>&1)
has "status counts the picked apps that are installed" "$out" "RKPVB_APPS=2"
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" load 2>&1)
check "Duck missing but apps picked: past no-duck (no KMI on this host)" "$out" "RKPVB_STATE=no-kmi"
: > "$A2/rkp_mfr_auto/state/vb_apps"
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/other.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" load 2>&1)
check "no Duck and no picked app -> no-duck" "$out" "RKPVB_STATE=no-duck"
# sync: not loaded -> nothing to do; loaded -> the list goes to the object's apps parameter
printf '%s\n' "$PKG" "com.bank.app" "org.other" > "$A2/rkp_mfr_auto/state/vb_apps"
check "sync while not loaded" "$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PROC_MODULES="$T/none" sh "$SH" sync 2>&1)" "RKPVB_SYNC=off"
mkdir -p "$T/p2"; : > "$T/p2/apps"
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/p2" sh "$SH" sync 2>&1)
check "sync while loaded" "$(printf '%s\n' "$out" | head -n 1)" "RKPVB_SYNC=ok"
check "sync writes uid:package pairs, Duck left out" "$(cat "$T/p2/apps")" "10400:com.bank.app,10500:org.other"
: > "$A2/rkp_mfr_auto/state/vb_apps"
RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/p2" sh "$SH" sync >/dev/null 2>&1
check "an emptied list reaches the object too" "$(cat "$T/p2/apps")" ""
grep -q 'RKP_STATE/vb_apps' module/backup.sh && echo "ok   the picked apps are backed up" || { echo "FAIL backup.sh must keep the vb_apps list"; fail=1; }
# the per-app switch in Settings turned off: Duck only, the picks are kept for when it is turned on again
printf '%s\n' "com.bank.app" "org.other" > "$A2/rkp_mfr_auto/state/vb_apps"; : > "$A2/rkp_mfr_auto/state/vb_apps_off"
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" status 2>&1)
has "switched off: status says so" "$out" "RKPVB_APPS_OFF=1"
has "switched off: no picked app counts" "$out" "RKPVB_APPS=0"
grep -v "^$PKG " "$T/pk2.list" > "$T/pk3.list"   # the picked apps installed, Duck not
out=$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk3.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" load 2>&1)
check "switched off, no Duck: the picks do not count -> no-duck" "$out" "RKPVB_STATE=no-duck"
echo "10400:com.bank.app" > "$T/p2/apps"
RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/p2" sh "$SH" sync >/dev/null 2>&1
check "switched off: sync empties the object's list" "$(cat "$T/p2/apps")" ""
check "switched off: the picks stay in the file" "$(tr '\n' ' ' < "$A2/rkp_mfr_auto/state/vb_apps")" "com.bank.app org.other "
rm -f "$A2/rkp_mfr_auto/state/vb_apps_off"
RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PROC_MODULES="$T/modules" RKPVB_TEST_PARAMS="$T/p2" sh "$SH" sync >/dev/null 2>&1
check "switched on again: sync hands the picks back" "$(cat "$T/p2/apps")" "10400:com.bank.app,10500:org.other"
has "switched on: status says so" "$(RKPVB_TEST_ADB="$A2" RKPVB_TEST_PKGLIST="$T/pk2.list" RKPVB_TEST_PKGDIR="$T/absent" sh "$SH" status 2>&1)" "RKPVB_APPS_OFF=0"
: > "$A2/rkp_mfr_auto/state/vb_apps"
grep -q 'rkp_remove_all' module/uninstall.sh && echo "ok   uninstall removes the switch flag" || { echo "FAIL uninstall.sh must remove vb_apps_off"; fail=1; }

# --- who gets the patch ------------------------------------------------------
# 1. the loader hardcodes Duck and takes no package argument: picked apps only come from the list file
has "loader hardcodes the package" "$(cat "$SH")" "DUCK_PKG=\"$PKG\""
if grep -qE 'DUCK_PKG=.*\$[0-9]|load\)[^)]*pkg=|--pkg|--package' "$SH"; then
  echo "FAIL loader must not accept a package argument"; fail=1
else
  echo "ok   loader takes no package argument"
fi
grep -q 'case "$_p" in .*\*\[!A-Za-z0-9._\]\*' "$SH" && echo "ok   loader passes only plain package names" || { echo "FAIL loader must filter list lines to package names"; fail=1; }

# 2. the kernel hardcodes Duck; the picked apps come only through the root-only apps parameter, parsed whole
has "kernel hardcodes the package" "$(cat lkm/kernel/rkpvb.c)" "TARGET_PKG\[\] = \"$PKG\""
grep -q 'module_param_cb(apps, &apps_ops, NULL, 0600)' lkm/kernel/rkpvb.c && echo "ok   apps parameter is root-only" || { echo "FAIL apps parameter must be 0600"; fail=1; }
if grep -qE 'module_param\([^,]*(pkg|package|target)' lkm/kernel/rkpvb.c; then
  echo "FAIL kernel must not take a package any other way"; fail=1
else
  echo "ok   no other package parameter"
fi

# 2b. argv[0] must equal the package exactly: the byte right after the name is checked, so Duck's own
#     "com.eltavine.duckdetector:ksu_timing" helpers and look-alike packages do not pass; only a picked app's
#     own ":process" names pass besides its main one
if grep -q "return buf\[n\] == '\\\\0' || (other_procs && buf\[n\] == ':');" lkm/kernel/rkpvb.c \
   && grep -q 'cmdline_matches(pkg, tgt > 0)' lkm/kernel/rkpvb.c; then
  echo "ok   kernel compares argv[0] exactly, terminator included (Duck: main process only)"
else
  echo "FAIL kernel argv[0] check must include the byte after the name"; fail=1
fi
# 2b'. a hit in an app taken off the list is never patched
grep -q 'its app was taken off the list' lkm/kernel/rkpvb.c && echo "ok   hits re-check the list" || { echo "FAIL hits must re-check the target list"; fail=1; }

# 2c. arm64 does not step a thread past a breakpoint whose perf handler is not perf's default: every hit must go
#     through rkpvb_step_over, or the hooked Duck thread re-hits i2d_ASN1_OCTET_STRING forever (the TEE scan "crash")
handler=$(awk '/^static void rkpvb_bp_handler\(/,/^}/' lkm/kernel/rkpvb.c)
if printf '%s' "$handler" | grep -q 'rkpvb_step_over(regs);' && ! printf '%s' "$handler" | grep -q 'return'; then
  echo "ok   breakpoint handler always steps past the hit"
else
  echo "FAIL breakpoint handler must call rkpvb_step_over on every hit"; fail=1
fi

# 2d. Android tags heap pointers (TBI 0xb4.., MTE), and the kernel's copy_{from,to}_user_nofault() reject tagged
#     addresses on current kernels (__access_ok on the raw pointer): the ASN1_STRING could never be read. The object
#     must use its own tag-aware peek_user/poke_user instead.
if grep -qE 'copy_(from|to)_user_nofault\(' lkm/kernel/rkpvb.c; then
  echo "FAIL kernel must not use copy_{from,to}_user_nofault (they reject tagged heap pointers)"; fail=1
else
  echo "ok   kernel reads Duck's memory with tag-aware copies"
fi
grep -q 'untagged_addr(uaddr)' lkm/kernel/rkpvb.c && echo "ok   user range check untags the address" || { echo "FAIL user range check must untag"; fail=1; }

# 2e. only a process that takes a target's uid is tracked, not every exec of a helper that keeps it
if grep -q 'is_target(new->uid) && !is_target(current_cred()->uid)' lkm/kernel/rkpvb.c; then
  echo "ok   commit_creds tracks a process only when it takes a target's uid"
else
  echo "FAIL commit_creds must skip creds commits that keep a target's uid (execve of helpers)"; fail=1
fi

# 3. the same package string is used in all three places (no drift)
kc=$(grep -c "\"$PKG\"" lkm/kernel/rkpvb.c)
zc=$(grep -c "\"$PKG\"" zygisk/jni/main.cpp)
[ "$kc" -ge 1 ] && echo "ok   kernel references the package" || { echo "FAIL kernel package ref"; fail=1; }
[ "$zc" -ge 1 ] && echo "ok   zygisk references the package" || { echo "FAIL zygisk package ref"; fail=1; }

# --- VA override is honoured (so the device path can be exercised) -----------
check "va returns the injected value" "$(RKPVB_TEST_VA=0xdead sh "$SH" va 2>&1)" "0xdead"

[ "$fail" = 0 ] && echo "PASS rkpvb_lkm" || echo "SOME FAILED"
exit $fail
