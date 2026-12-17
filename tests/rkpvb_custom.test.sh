#!/bin/sh
# Your own kernel object (docs/custom-lkm.md): the helper's --ko check, rkpvb_lkm.sh dump / install / remove and how
# a load picks the object, and the fork build script's plan step (tools/custom-lkm/build.sh), all on the build host.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
SH=module/rkpvb_lkm.sh

# --- the helper's object check, built for this host -------------------------------------------------------------------
CC=$(command -v cc || command -v gcc || command -v clang)
if [ -z "$CC" ]; then echo "SKIP rkpvb_custom (no C compiler)"; exit 0; fi
"$CC" -std=c11 -D_GNU_SOURCE -O1 -o "$T/rkpvb_va" lkm/helper/jni/rkpvb_va.c lkm/helper/jni/rkpvb_kimg.c || { echo "FAIL helper does not compile"; exit 1; }
# fake kernel objects: a .modinfo section is all the check reads
mk() {  # mk <out> <compiler and flags...> -- name vermagic
  out=$1; shift; cc=$1; shift
  printf '%s\n' "__attribute__((section(\".modinfo\"), used)) static const char a[] = \"name=$1\";" \
    "__attribute__((section(\".modinfo\"), used)) static const char b[] = \"vermagic=$2 SMP preempt mod_unload modversions aarch64\";" > "$T/m.c"
  $cc -c -o "$out" "$T/m.c" 2>/dev/null
}
REL="4.14.186-test-g1"
A64=""
if command -v clang >/dev/null && mk "$T/probe.o" "clang --target=aarch64-linux-gnu" rkpvb x 2>/dev/null && [ -s "$T/probe.o" ]; then A64="clang --target=aarch64-linux-gnu"
elif command -v aarch64-linux-gnu-gcc >/dev/null; then A64="aarch64-linux-gnu-gcc"; fi
mk "$T/host.ko" "$CC" rkpvb "$REL"
o=$("$T/rkpvb_va" --ko "$T/host.ko")
has "--ko reads the name" "$o" "KO_NAME=rkpvb"
has "--ko reads the vermagic" "$o" "KO_VERMAGIC=$REL SMP"
printf 'not an elf\n' > "$T/text"
"$T/rkpvb_va" --ko "$T/text" >/dev/null 2>&1; check "--ko refuses a non-ELF file" "$?" "5"

# --- install / status / remove ------------------------------------------------------------------------------------------
ADB="$T/adb"; DL="$T/dl"; mkdir -p "$ADB" "$DL"
run() { env RKPVB_TEST_ADB="$ADB" RKPVB_TEST_DL="$DL" RKPVB_TEST_HELPER="$T/rkpvb_va" RKPVB_TEST_RELEASE="$REL" "$@"; }
check "install: nothing in Download" "$(run sh $SH install | tail -n 1)" "RKPVB_INSTALL=no-file"
cp "$T/text" "$DL/rkpvb.ko"
check "install: not a kernel object" "$(run sh $SH install | tail -n 1)" "RKPVB_INSTALL=not-ko"
case "$(uname -m)" in
  aarch64|arm64) echo "ok   (wrong-arch check skipped on an arm64 host)" ;;
  *) cp "$T/host.ko" "$DL/rkpvb.ko"; check "install: wrong architecture" "$(run sh $SH install | tail -n 1)" "RKPVB_INSTALL=wrong-arch" ;;
esac
if [ -n "$A64" ]; then
  mk "$DL/rkpvb.ko" "$A64" other "$REL"
  check "install: another module's object" "$(run sh $SH install | tail -n 1)" "RKPVB_INSTALL=wrong-name"
  mk "$DL/rkpvb.ko" "$A64" rkpvb "4.14.100-other"
  o=$(run sh $SH install)
  has "install: built for another kernel" "$o" "RKPVB_INSTALL=wrong-kernel"
  has "install: says which kernel" "$o" "RKPVB_INSTALL_FOR=4.14.100-other"
  [ ! -f "$ADB/rkp_mfr_auto_lkm/custom.ko" ] && echo "ok   nothing kept after a refusal" || { echo "FAIL a refused object was kept"; fail=1; }
  # the newest rkpvb*.ko in Download is the one taken (browsers number repeat downloads)
  sleep 1; mk "$DL/rkpvb (1).ko" "$A64" rkpvb "$REL"; touch "$DL/rkpvb (1).ko"
  o=$(run sh $SH install)
  has "install: ok" "$o" "RKPVB_INSTALL=ok"
  has "install: the newest file" "$o" "RKPVB_INSTALL_FILE=rkpvb (1).ko"
  cmp -s "$DL/rkpvb (1).ko" "$ADB/rkp_mfr_auto_lkm/custom.ko" && echo "ok   object kept outside the module folder" || { echo "FAIL custom.ko"; fail=1; }
  o=$(run RKPVB_TEST_PKGDIR="$T/none" sh $SH status)
  has "status: your own object" "$o" "RKPVB_SRC=custom"
  has "status: no built-in object for 4.14, so the build-your-own options" "$o" "RKPVB_VARIANT=non-gki"
  has "status: built for" "$o" "RKPVB_CUSTOM_FOR=$REL"
  has "status: from which file" "$o" "RKPVB_CUSTOM_FROM=rkpvb (1).ko"
  # a load takes it (dry: stops before the insmod); after a kernel update it is refused, not loaded
  printf '%s\n' "com.eltavine.duckdetector 10345 0 x d 1" > "$T/pl"
  o=$(run RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_PKGDIR="$T/none" RKPVB_TEST_VA=0x1000 RKPVB_TEST_DRYLOAD=1 sh $SH load)
  has "load uses your object" "$o" "RKPVB_KO=$ADB/rkp_mfr_auto_lkm/custom.ko"
  o=$(RKPVB_TEST_ADB="$ADB" RKPVB_TEST_HELPER="$T/rkpvb_va" RKPVB_TEST_RELEASE="4.14.190-new" RKPVB_TEST_PKGLIST="$T/pl" RKPVB_TEST_PKGDIR="$T/none" RKPVB_TEST_VA=0x1000 RKPVB_TEST_DRYLOAD=1 sh $SH load)
  check "a kernel update stops it" "$o" "RKPVB_STATE=custom-mismatch"
  check "remove" "$(run sh $SH remove)" "RKPVB_REMOVE=ok"
  has "status after remove" "$(run RKPVB_TEST_PKGDIR="$T/none" sh $SH status)" "RKPVB_SRC=none"
else
  echo "ok   (arm64 object tests skipped: no arm64 compiler)"
fi
grep -q '/data/adb/rkp_mfr_auto_lkm' module/uninstall.sh && echo "ok   uninstall removes your object" || { echo "FAIL uninstall must remove rkp_mfr_auto_lkm"; fail=1; }

# --- dump -------------------------------------------------------------------------------------------------------------
F="$T/dev"; mkdir -p "$F"
printf '%s\n' "0000000000000000 T register_kprobe" "0000000000000000 T register_user_hw_breakpoint" "0000000000000000 T module_layout" \
  "0000000000000000 T for_each_kernel_tracepoint" "0000000000000000 T tracepoint_probe_register" "0000000000000000 t x	[wlan]" > "$F/ks"
printf 'CONFIG_MODULES=y\nCONFIG_KPROBES=y\nCONFIG_MODVERSIONS=y\n# CONFIG_X is not set\n' | gzip -c > "$F/config.gz"
echo "Linux version $REL (b@h) (Android (6443078 based on r383902) clang version 11.0.1, LLD 11.0.1) #1 SMP PREEMPT" > "$F/version"
echo "rkpvb 1 0 - Live" > "$F/modules"; echo N > "$F/sig"
dump() { RKPVB_TEST=1 RKPVB_TEST_ADB="$ADB" RKPVB_TEST_DL="$DL" RKPVB_TEST_HELPER="$T/rkpvb_va" RKPVB_TEST_RELEASE="$REL" RKPVB_TEST_MACHINE=aarch64 \
  RKPVB_TEST_KALLSYMS="$F/ks" RKPVB_TEST_CONFIGGZ="$F/config.gz" RKPVB_TEST_PROCVERSION="$F/version" RKPVB_TEST_PROC_MODULES="$F/modules" \
  RKPVB_TEST_SIGENF="$F/sig" "$@" sh $SH dump; }
o=$(dump)
has "dump: written" "$o" "RKPVB_DUMP=$DL/rkpvb-kernel-info.txt"
check "dump: no blockers" "$(printf '%s\n' "$o" | sed -n 's/^RKPVB_DUMP_BLOCKERS=//p')" ""
D="$DL/rkpvb-kernel-info.txt"
has "dump: marker" "$(cat "$D")" "^RKPVB_DUMP=1"
has "dump: release" "$(cat "$D")" "^RELEASE=$REL"
has "dump: compiler line" "$(cat "$D")" "^VERSION=Linux version"
has "dump: kprobes seen" "$(cat "$D")" "^HAS_KPROBES=y"
has "dump: config options" "$(cat "$D")" "^CFG_KPROBES=y"
sed -n '/^-----BEGIN CONFIG-----$/,/^-----END CONFIG-----$/p' "$D" | sed '1d;$d' | base64 -d > "$T/cfg.gz" 2>/dev/null
cmp -s "$T/cfg.gz" "$F/config.gz" && echo "ok   dump: the config comes back byte for byte" || { echo "FAIL dump config block"; fail=1; }
if grep -qE 'ro\.(boot\.)?serialno|imei|getprop ro\.serial' "$SH"; then echo "FAIL dump must not read serial numbers"; fail=1; else echo "ok   dump reads no serial number"; fi
# what stops every object: no hardware breakpoints and no hooks, signed modules only, no module support
printf '0000000000000000 T module_layout\n' > "$F/ks"; echo Y > "$F/sig"; rm -f "$F/modules"
check "dump: blockers" "$(dump | sed -n 's/^RKPVB_DUMP_BLOCKERS=//p')" "modules signed-only hw-breakpoints hooks"

# --- the fork build's plan step ---------------------------------------------------------------------------------------
if command -v bash >/dev/null; then
  B=tools/custom-lkm/build.sh
  printf 'KERNEL_SOURCE=https://example.invalid/k.git\n' > "$T/build.conf"
  plan() { DUMP="$1" CONF="$T/build.conf" WORK="$T/w" OUT="$T/o" bash $B plan 2>&1; }
  printf '0000000000000000 T register_kprobe\n0000000000000000 T register_user_hw_breakpoint\n' > "$F/ks"; echo N > "$F/sig"; echo "rkpvb 1 0 - Live" > "$F/modules"
  dump >/dev/null; cp "$D" "$T/good.txt"
  has "plan: no dump, nothing to do" "$(DUMP="$T/none.txt" CONF="$T/build.conf" bash $B plan 2>&1)" "READY=0"
  o=$(plan "$T/good.txt"); has "plan: ready" "$o" "READY=1"; has "plan: AOSP clang by revision" "$o" "TOOLCHAIN_ID=aosp-clang-r383902"
  sed 's/^VERSION=.*/VERSION=Linux version 4.9.1 (gcc version 4.9.x 20150123 (prerelease) (GCC)) #1 SMP/' "$T/good.txt" > "$T/gcc.txt"
  has "plan: GCC kernel" "$(plan "$T/gcc.txt")" "TOOLCHAIN_ID=aosp-gcc-4.9"
  sed 's/^BLOCKERS=.*/BLOCKERS=signed-only/' "$T/good.txt" > "$T/blocked.txt"
  o=$(plan "$T/blocked.txt"); has "plan: a blocked kernel stops the run" "$o" "only loads modules signed"
  sed 's/^CONFIG=.*/CONFIG=none/' "$T/good.txt" > "$T/nocfg.txt"
  has "plan: no config needs DEFCONFIG" "$(plan "$T/nocfg.txt")" "set DEFCONFIG"
  : > "$T/build.conf"
  has "plan: no source set" "$(plan "$T/good.txt")" "Set KERNEL_SOURCE"
  printf 'KERNEL_SOURCE=x\nMAKE_ARGS=A=$(shell id)\n' > "$T/build.conf"
  has "plan: MAKE_ARGS with \$ refused" "$(plan "$T/good.txt")" "NAME=value words only"
  if grep -qE '^[[:space:]]*(source|\.)[[:space:]]+"?\$|(^|[;&|[:space:]])eval[[:space:]]' "$B"; then echo "FAIL build.sh must never run the dump or build.conf"; fail=1; else echo "ok   build.sh only reads the dump and build.conf"; fi
fi

[ $fail = 0 ] && echo "PASS rkpvb_custom" || { echo "SOME FAILED"; exit 1; }
