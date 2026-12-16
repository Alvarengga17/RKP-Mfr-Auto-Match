#!/bin/sh
# rkpvb_lkm.sh is the userspace side of the Duck-only RKP vb_state kernel object.
# It must (1) refuse to run for anything but the hardcoded Duck package, (2) take
# no package/app argument at all, and (3) report the right state when Duck is
# missing, in test mode, or when no KMI object is present. The actual insmod and
# the kernel patch are device-only; this exercises the script's decision logic
# and the "Duck-only" invariant across the kernel, loader and Zygisk sources.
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

# --- with Duck present but no GKI KMI (host has no android-* uname) -----------
out=$(RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" load 2>&1)
check "Duck present, no KMI -> no-kmi" "$out" "RKPVB_STATE=no-kmi"

# --- status without the module loaded ----------------------------------------
has "status off when not loaded" "$(RKPVB_TEST_PKGDIR="$T/duck" sh "$SH" status 2>&1)" "RKPVB_STATE=off"

# --- the Duck-only lock ------------------------------------------------------
# 1. the loader hardcodes the package and takes NO package/app argument
has "loader hardcodes the package" "$(cat "$SH")" "DUCK_PKG=\"$PKG\""
if grep -qE 'DUCK_PKG=.*\$[0-9]|load\)[^)]*pkg=|--pkg|--package' "$SH"; then
  echo "FAIL loader must not accept a package argument"; fail=1
else
  echo "ok   loader takes no package argument"
fi

# 2. the kernel source hardcodes the same package and exposes no package param
has "kernel hardcodes the package" "$(cat lkm/kernel/rkpvb.c)" "TARGET_PKG\[\] = \"$PKG\""
if grep -qE 'module_param\([^,]*(pkg|package|app|target)' lkm/kernel/rkpvb.c; then
  echo "FAIL kernel must not expose a package/app module_param"; fail=1
else
  echo "ok   kernel exposes no package/app module_param"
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
