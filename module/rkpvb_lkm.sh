#!/system/bin/sh
# rkpvb_lkm.sh - load/unload the Duck-only RKP vb_state kernel object.
#
# This is the whole userspace side of the LKM path. It does three things and
# nothing else:
#   1. resolve Duck Detector's uid - ONLY from the hardcoded package below, so
#      there is no way to aim the module at another app from here;
#   2. compute the runtime VA of i2d_ASN1_OCTET_STRING with the bundled helper
#      (needs zygote64 to be up, i.e. run this after boot, not at post-fs-data);
#   3. insmod the per-KMI object through maxsteeel/lkmloader (insmod fallback),
#      passing bp_addr + duck_uid; or rmmod it.
#
# The kernel object itself also hardcodes the package and re-checks it from the
# target's own argv[0] before patching, so a tampered load still cannot spoof
# vb_state for anything but Duck (see lkm/kernel/rkpvb.c, "THE DUCK-ONLY LOCK").
#
# Commands:
#   kmi                 print the detected GKI KMI (android14-6.1, ...) or empty
#   va                  print the resolved breakpoint VA (needs zygote64 up)
#   load [debug]        resolve uid+VA, insmod the object; debug=1 for verbose dmesg
#   unload              rmmod the object
#   status              RKPVB_* lines: KMI, ko, loaded, uid, va
#
# Hot (un)load: load and unload may be run at any time after boot; the object
# arms Duck's threads on the next attestation read and a plain unload removes it
# cleanly. Nothing here auto-runs at boot unless service.sh is told to (off by
# default - see docs/troubleshooting.md), so a bad build can never bootloop: a
# reboot comes up with the module not loaded.

MODDIR="${0%/*}"
KODIR="$MODDIR/lkm/ko"
LOADER="$MODDIR/lkm/lkmloader"
HELPERDIR="$MODDIR/lkm/helper"

# The one package this ever targets. No argument overrides it (see header).
DUCK_PKG="com.eltavine.duckdetector"

MODNAME="rkpvb"

detect_kmi() {
  _r=$(uname -r)
  _ver=$(printf '%s' "$_r" | grep -oE '^[0-9]+\.[0-9]+' | head -n 1)
  _and=$(printf '%s' "$_r" | grep -oE 'android[0-9]+' | head -n 1)
  [ -n "$_ver" ] && [ -n "$_and" ] && printf '%s-%s' "$_and" "$_ver"
}

detect_abi() {
  case "$(uname -m)" in
    aarch64|arm64) echo arm64-v8a ;;
    armv8l|armv7l|arm) echo armeabi-v7a ;;
    *) echo arm64-v8a ;;
  esac
}

is_loaded() { grep -q "^$MODNAME " /proc/modules 2>/dev/null; }

# Duck's uid = owner of its data dir. Empty if Duck is not installed.
resolve_uid() {
  [ -n "$RKPVB_TEST_UID" ] && { printf '%s' "$RKPVB_TEST_UID"; return; }
  _dir="/data/data/$DUCK_PKG"
  [ -n "$RKPVB_TEST_PKGDIR" ] && _dir="$RKPVB_TEST_PKGDIR"
  [ -d "$_dir" ] || return 1
  stat -c '%u' "$_dir" 2>/dev/null
}

# Breakpoint VA from the helper (reads the 64-bit zygote's maps). Empty if it cannot.
resolve_va() {
  [ -n "$RKPVB_TEST_VA" ] && { printf '%s' "$RKPVB_TEST_VA"; return; }
  _h="$HELPERDIR/$(detect_abi)/rkpvb_va"
  [ -x "$_h" ] || chmod 0755 "$_h" 2>/dev/null
  [ -f "$_h" ] || return 1
  # The zygote's /proc/<pid>/comm reads "main", not "zygote64", so resolve the pid
  # with pidof (which matches the process name) and hand it to the helper. On a ROM
  # where the 64-bit zygote is just "zygote", that name is tried next.
  _z=$(pidof zygote64 2>/dev/null); [ -n "$_z" ] || _z=$(pidof zygote 2>/dev/null)
  _z=${_z%% *}
  "$_h" $_z 2>/dev/null
}

cmd_load() {
  _dbg=${1:-0}
  if [ -n "$RKPVB_TEST" ]; then echo "RKPVB_STATE=test-skip"; return 0; fi

  _uid=$(resolve_uid)
  if [ -z "$_uid" ]; then echo "RKPVB_STATE=no-duck"; return 1; fi

  _kmi=$(detect_kmi)
  if [ -z "$_kmi" ]; then echo "RKPVB_STATE=no-kmi"; return 1; fi
  _ko="$KODIR/$_kmi.ko"
  if [ ! -f "$_ko" ]; then echo "RKPVB_STATE=no-ko"; return 1; fi

  _va=$(resolve_va)
  if [ -z "$_va" ]; then echo "RKPVB_STATE=no-va"; return 1; fi

  [ -f "$LOADER" ] && chmod 0755 "$LOADER" 2>/dev/null
  # reload with fresh params if already in
  is_loaded && rmmod "$MODNAME" 2>/dev/null

  _args="bp_addr=$_va duck_uid=$_uid debug=$_dbg"
  if [ -x "$LOADER" ] && "$LOADER" "$_ko" $_args >/dev/null 2>&1 && is_loaded; then
    echo "RKPVB_STATE=loaded"
  elif insmod "$_ko" $_args 2>/dev/null && is_loaded; then
    echo "RKPVB_STATE=loaded-insmod"
  else
    echo "RKPVB_STATE=load-failed"
    return 1
  fi
  echo "RKPVB_UID=$_uid"
  echo "RKPVB_VA=$_va"
}

cmd_unload() {
  if [ -n "$RKPVB_TEST" ]; then echo "RKPVB_STATE=test-skip"; return 0; fi
  rmmod "$MODNAME" 2>/dev/null
  if is_loaded; then echo "RKPVB_STATE=still-loaded"; return 1; fi
  echo "RKPVB_STATE=unloaded"
}

cmd_status() {
  _kmi=$(detect_kmi)
  echo "RKPVB_KMI=$_kmi"
  echo "RKPVB_KO=$KODIR/$_kmi.ko"
  echo "RKPVB_ABI=$(detect_abi)"
  if [ -n "$RKPVB_TEST" ]; then echo "RKPVB_STATE=test"; return 0; fi
  _uid=$(resolve_uid); echo "RKPVB_UID=${_uid:-none}"
  is_loaded && echo "RKPVB_STATE=loaded" || echo "RKPVB_STATE=off"
}

case "$1" in
  kmi)    detect_kmi ;;
  va)     resolve_va ;;
  load)   cmd_load "$2" ;;
  unload) cmd_unload ;;
  status) cmd_status ;;
  *) echo "usage: rkpvb_lkm.sh kmi|va|load [debug]|unload|status" >&2; exit 2 ;;
esac
exit 0
