#!/bin/sh
# Custom GKI kernels: choosing the KMI by hand (setkmi) and making the object from the boot image (parts, make), as
# KernelSU's LKM install does with its KMI and partition choice. Runs the loader from a module folder made here, with
# fake built-in objects, fake partitions and a host build of the helper.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
CC=$(command -v cc || command -v gcc || command -v clang)
[ -n "$CC" ] && command -v python3 >/dev/null || { echo "SKIP rkpvb_make (needs a C compiler and python3)"; exit 0; }
"$CC" -std=c11 -O1 -o "$T/h" lkm/helper/jni/rkpvb_va.c lkm/helper/jni/rkpvb_kimg.c || { echo "FAIL helper does not compile"; exit 1; }

M="$T/mod"; ADB="$T/adb"; BN="$T/by-name"; mkdir -p "$M/lkm/ko" "$ADB" "$BN"
cp module/rkpvb_lkm.sh "$M/"
ko() {  # ko <out> <vermagic>
  printf '%s\n' '__attribute__((section(".modinfo"), used)) static const char a[] = "name=rkpvb";' \
    "__attribute__((section(\".modinfo\"), used)) static const char b[] = \"vermagic=$2\";" > "$T/m.c"
  "$CC" -c -o "$1" "$T/m.c"
}
for k in android12-5.10 android13-5.10 android14-6.1; do ko "$M/lkm/ko/$k.ko" "5.10.0 SMP preempt mod_unload modversions aarch64"; done

# a custom GKI kernel whose name leaves the KMI out, and the stock one
CUSTOM="5.10.236-Kokuban-g5d1c"; STOCK="5.10.226-android12-9-00004-gabc123"
python3 - "$T" "$CUSTOM" "$STOCK" <<'PY'
import struct, sys
T, CUSTOM, STOCK = sys.argv[1:4]
def kernel(rel):
    k = bytearray(64); k[0x38:0x3c] = b"ARM\x64"
    k += b"\0Linux version " + rel.encode() + b" (u@h) (clang) #1 SMP PREEMPT\n\0"
    k += b"\0" + rel.encode() + b" SMP preempt mod_unload aarch64\0" + b"x" * 300
    return bytes(k)
def boot(kern):
    h = bytearray(4096); h[0:8] = b"ANDROID!"; struct.pack_into("<I", h, 8, len(kern)); struct.pack_into("<I", h, 40, 4)
    return bytes(h) + kern + b"\0" * ((-len(kern)) % 4096)
open(T + "/by-name/boot_a", "wb").write(boot(kernel(CUSTOM)))
open(T + "/by-name/boot_b", "wb").write(boot(kernel(STOCK)))
open(T + "/by-name/init_boot_a", "wb").write(boot(b""))
open(T + "/by-name/init_boot_b", "wb").write(boot(b""))
open(T + "/stock_boot.img", "wb").write(boot(kernel(STOCK)))
open(T + "/init_boot.img", "wb").write(boot(b""))
PY
printf '%s\n' "com.eltavine.duckdetector 10345 0 x d 1" > "$T/pl"
run() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_HELPER="$T/h" RKPVB_TEST_BYNAME="$BN" RKPVB_TEST_SLOT=_a \
  RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_PKGDIR="$T/none" RKPVB_TEST_VA=0x1000 RKPVB_TEST_DRYLOAD=1 "$@"; }
S="$M/rkpvb_lkm.sh"
st() { run RKPVB_TEST_RELEASE="${REL:-$CUSTOM}" sh "$S" status; }

# --- the KMI ---
REL=$CUSTOM
o=$(st)
has "kmis: the objects the module has" "$o" "RKPVB_KMIS=android12-5.10 android13-5.10 android14-6.1"
has "a custom kernel's name gives no KMI" "$o" "RKPVB_KMI_AUTO=$"
# which options the card shows: gki when the module has an object for the kernel's version, else non-gki
has "variant: a custom GKI kernel" "$o" "RKPVB_VARIANT=gki"
has "variant: 6.1" "$(REL=6.1.99-android14-11 st)" "RKPVB_VARIANT=gki"
has "variant: 4.14 is not GKI" "$(REL=4.14.186-perf+ st)" "RKPVB_VARIANT=non-gki"
has "variant: a version the module has no object for" "$(REL=5.15.123-android14-11 st)" "RKPVB_VARIANT=non-gki"
check "so a load stops at no-kmi" "$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" load | head -n 1)" "RKPVB_STATE=no-kmi"
check "setkmi: an unknown one" "$(run sh "$S" setkmi android99-9.9)" "RKPVB_SETKMI=no-ko"
check "setkmi: not a KMI" "$(run sh "$S" setkmi '../../x-1.2')" "RKPVB_SETKMI=bad"
check "setkmi: choose one" "$(run sh "$S" setkmi android13-5.10)" "RKPVB_SETKMI=ok"
o=$(st); has "status: chosen" "$o" "RKPVB_KMI_PICK=android13-5.10"; has "status: in use" "$o" "RKPVB_KMI=android13-5.10"
has "load takes the chosen KMI's object" "$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" load)" "RKPVB_KO=$M/lkm/ko/android13-5.10.ko"
check "setkmi auto" "$(run sh "$S" setkmi auto)" "RKPVB_SETKMI=ok"
has "auto again: detected from the name" "$(REL=$STOCK st)" "RKPVB_KMI=android12-5.10"

# --- the partitions ---
o=$(run sh "$S" parts)
check "parts: active slot first" "$(printf '%s\n' "$o" | sed -n 's/^RKPVB_PART=//p' | tr '\n' ' ')" "boot_a init_boot_a boot_b init_boot_b "
has "parts: the slot" "$o" "RKPVB_SLOT=_a"
check "parts: slot b first on slot b" "$(run RKPVB_TEST_SLOT=_b sh "$S" parts | sed -n 's/^RKPVB_PART=//p' | head -n 1)" "boot_b"
has "status lists them too" "$(st)" "RKPVB_PARTS=boot_a init_boot_a boot_b init_boot_b"

# --- make from the boot image ---
o=$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" make boot_a)
check "custom kernel, no KMI chosen: asks for one" "$(printf '%s\n' "$o" | tail -n 1)" "RKPVB_MAKE=pick-kmi"
has "it read the kernel's release" "$o" "RKPVB_MAKE_RELEASE=$CUSTOM"
run sh "$S" setkmi android13-5.10 >/dev/null
o=$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" make init_boot_a)
has "init_boot: its slot's boot is read" "$o" "RKPVB_MAKE_KERNEL_FROM=boot_a"
has "made" "$o" "RKPVB_MAKE=ok"
has "with the chosen KMI" "$o" "RKPVB_MAKE_KMI=android13-5.10"
has "and this kernel's vermagic" "$o" "RKPVB_MAKE_VERMAGIC=$CUSTOM SMP preempt mod_unload aarch64"
has "then loaded right away (dry here)" "$o" "RKPVB_KO=$ADB/rkp_mfr_auto_lkm/made.ko"
has "the made object says that vermagic" "$("$T/h" --ko "$ADB/rkp_mfr_auto_lkm/made.ko")" "KO_VERMAGIC=$CUSTOM SMP preempt mod_unload aarch64"
o=$(st); has "status: made" "$o" "RKPVB_SRC=made"; has "status: from" "$o" "RKPVB_MADE_FROM=init_boot_a"; has "status: for" "$o" "RKPVB_MADE_FOR=$CUSTOM"
rm -f "$ADB/rkp_mfr_auto_lkm/made.ko"
has "a later load writes it again from the built-in object" "$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" load)" "RKPVB_KO=$ADB/rkp_mfr_auto_lkm/made.ko"
has "after a kernel update: the plain object" "$(run RKPVB_TEST_RELEASE=5.10.240-Kokuban-new sh "$S" load)" "RKPVB_KO=$M/lkm/ko/android13-5.10.ko"
check "the other slot's kernel is not the running one" "$(run RKPVB_TEST_RELEASE=$CUSTOM sh "$S" make boot_b | tail -n 1)" "RKPVB_MAKE=other-kernel"
run sh "$S" setkmi auto >/dev/null
o=$(run RKPVB_TEST_RELEASE=$STOCK sh "$S" make "$T/stock_boot.img")
has "an image file: the KMI from its kernel's name" "$o" "RKPVB_MAKE_KMI=android12-5.10"
has "an image file: made" "$o" "RKPVB_MAKE=ok"
has "an image file: named by its file" "$o" "RKPVB_MAKE_FROM=stock_boot.img"
check "an init_boot image file has no kernel" "$(run RKPVB_TEST_RELEASE=$STOCK sh "$S" make "$T/init_boot.img" | tail -n 1)" "RKPVB_MAKE=no-kernel"
check "not a partition name" "$(run sh "$S" make 'boot;reboot' | tail -n 1)" "RKPVB_MAKE=bad-source"
check "a missing file" "$(run sh "$S" make /nope/boot.img | tail -n 1)" "RKPVB_MAKE=no-file"
check "remove drops the made object" "$(run sh "$S" remove)" "RKPVB_REMOVE=ok"
has "status after remove: built in" "$(REL=$STOCK st)" "RKPVB_SRC=builtin"
grep -q 'rkp_mfr_auto.vb_lkm_kmi' module/uninstall.sh && echo "ok   uninstall removes the chosen KMI" || { echo "FAIL uninstall.sh must remove vb_lkm_kmi"; fail=1; }

[ $fail = 0 ] && echo "PASS rkpvb_make" || { echo "SOME FAILED"; exit 1; }
