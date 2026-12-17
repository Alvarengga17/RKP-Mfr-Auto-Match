#!/system/bin/sh
# rkpvb_lkm.sh - load/unload the RKP vb_state kernel object (Duck Detector and
# the apps picked in the WebUI).
#
# This is the whole userspace side of the LKM path. It does three things and
# nothing else:
#   1. resolve the uids of the apps to patch: Duck Detector from the hardcoded
#      package below (always), plus the apps picked in the WebUI (Apps tab, Boot
#      state), listed one package per line in $VB_APPS;
#   2. compute the runtime VA of i2d_ASN1_OCTET_STRING with the bundled helper
#      (needs zygote64 to be up, i.e. run this after boot, not at post-fs-data);
#   3. insmod the per-KMI object through maxsteeel/lkmloader (insmod fallback),
#      passing bp_addr + duck_uid + apps; or rmmod it. "sync" hands a changed
#      list to the loaded object, which swaps it live.
#
# The kernel object itself also hardcodes Duck's package and re-checks every
# app's package from the process's own argv[0] before patching (see
# lkm/kernel/rkpvb.c, "WHO GETS THE PATCH").
#
# Commands:
#   kmi                 print the detected GKI KMI (android14-6.1, ...) or empty
#   va                  print the resolved breakpoint VA (needs zygote64 up)
#   load [debug]        resolve uid+VA, insmod the object; debug=1 for verbose dmesg
#   boot                load at boot (service.sh, only when the user turned it on):
#                       retries, records the result, bootloop guard - see cmd_boot
#   unload              rmmod the object
#   status              RKPVB_* lines: KMI, ko, loaded, rewrites since load, uid, picked apps, load at boot and
#                       its last result
#   sync                give the loaded object the current app list (live, no reload); nothing when not loaded
#
# Hot (un)load: load and unload may be run at any time after boot; the object
# arms Duck's threads at once (and every new one) and a plain unload removes it
# cleanly. Nothing here auto-runs at boot unless the user turned load-at-boot on
# (off by default - see docs/troubleshooting.md, RKP-08), and even then a boot
# that dies while loading it turns it back off (cmd_boot), so a bad build cannot
# bootloop the phone.
#
# Runs under the root manager's BusyBox sh (boot) and Android's sh (WebUI): keep
# it to plain POSIX sh and commands both have.

MODDIR="${0%/*}"
KODIR="$MODDIR/lkm/ko"
LOADER="$MODDIR/lkm/lkmloader"
HELPERDIR="$MODDIR/lkm/helper"

# Always patched; the app list only adds to it (see header).
DUCK_PKG="com.eltavine.duckdetector"

MODNAME="rkpvb"

# Runtime state, next to the module's other files in /data/adb (tests point it elsewhere).
ADB_DIR="${RKPVB_TEST_ADB:-/data/adb}"
AUTOFLAG="$ADB_DIR/rkp_mfr_auto.vb_lkm_auto"     # load at every boot (the WebUI toggle)
BOOTSTATE="$ADB_DIR/rkp_mfr_auto.vb_lkm_boot"    # the last boot attempt's result, for the WebUI
GUARD="$ADB_DIR/rkp_mfr_auto.vb_lkm_guard"       # exists while a boot load is in flight
VB_APPS="$ADB_DIR/rkp_mfr_auto.vb_apps"          # apps picked for the boot-state patch, one package per line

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

PROC_MODULES="${RKPVB_TEST_PROC_MODULES:-/proc/modules}"
PARAMS="${RKPVB_TEST_PARAMS:-/sys/module/$MODNAME/parameters}"
is_loaded() { grep -q "^$MODNAME " "$PROC_MODULES" 2>/dev/null; }

# Duck's uid. Empty if Duck is not installed.
# /data/system/packages.list and the device-encrypted /data/user_de/0/<pkg> can be
# read from early boot on. /data/data/<pkg> is credential-encrypted: until the
# first unlock after a reboot its name does not resolve, which is why load at boot
# (it runs at the lock screen) used to find no Duck and give up. It is the last
# fallback only.
resolve_uid() {
  [ -n "$RKPVB_TEST_UID" ] && { printf '%s' "$RKPVB_TEST_UID"; return; }
  if [ -n "$RKPVB_TEST_PKGDIR" ]; then
    _list="$RKPVB_TEST_PKGLIST"; _dirs="$RKPVB_TEST_PKGDIR"
  else
    _list="${RKPVB_TEST_PKGLIST:-/data/system/packages.list}"
    _dirs="/data/user_de/0/$DUCK_PKG /data/data/$DUCK_PKG"
  fi
  # packages.list: "<package> <uid> <debuggable> <data dir> <seinfo> <gids>"
  if [ -n "$_list" ] && [ -r "$_list" ]; then
    while read -r _p _u _rest; do
      if [ "$_p" = "$DUCK_PKG" ]; then
        case "$_u" in ''|*[!0-9]*) ;; *) printf '%s' "$_u"; return 0 ;; esac
      fi
    done < "$_list"
  fi
  for _dir in $_dirs; do
    [ -d "$_dir" ] || continue
    _u=$(stat -c '%u' "$_dir" 2>/dev/null)
    case "$_u" in ''|*[!0-9]*) ;; *) printf '%s' "$_u"; return 0 ;; esac
  done
  return 1
}

# The picked apps for the object's apps parameter: uid:package,... for each one that is installed, from
# packages.list (readable before the first unlock, like Duck's uid). Duck is left out (the object covers it through
# duck_uid); a line that is not a plain package name is skipped, so nothing else can ride along. At most 32.
apps_param() {
  _list="${RKPVB_TEST_PKGLIST:-/data/system/packages.list}"
  [ -f "$VB_APPS" ] && [ -r "$_list" ] || return 0
  _want=" "
  while read -r _p _rest; do
    case "$_p" in ''|"$DUCK_PKG"|*[!A-Za-z0-9._]*) continue ;; esac
    _want="$_want$_p "
  done < "$VB_APPS"
  [ "$_want" = " " ] && return 0
  _out=""; _n=0
  while read -r _p _u _rest; do
    case "$_want" in *" $_p "*) ;; *) continue ;; esac
    case "$_u" in ''|*[!0-9]*) continue ;; esac
    _out="$_out${_out:+,}$_u:$_p"; _n=$((_n + 1))
    [ "$_n" -ge 32 ] && break
  done < "$_list"
  printf '%s' "$_out"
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
  _apps=$(apps_param)
  # nothing to patch: Duck is not installed and no picked app is
  if [ -z "$_uid" ] && [ -z "$_apps" ]; then echo "RKPVB_STATE=no-duck"; return 1; fi

  _kmi=$(detect_kmi)
  if [ -z "$_kmi" ]; then echo "RKPVB_STATE=no-kmi"; return 1; fi
  _ko="$KODIR/$_kmi.ko"
  if [ ! -f "$_ko" ]; then echo "RKPVB_STATE=no-ko"; return 1; fi

  _va=$(resolve_va)
  if [ -z "$_va" ]; then echo "RKPVB_STATE=no-va"; return 1; fi

  [ -f "$LOADER" ] && chmod 0755 "$LOADER" 2>/dev/null
  # reload with fresh params if already in
  is_loaded && rmmod "$MODNAME" 2>/dev/null

  _args="bp_addr=$_va duck_uid=${_uid:--1} debug=$_dbg"
  # lkmloader passes at most ~1000 bytes of parameters: a long list loads with the entries that fit, and the whole
  # list follows through the parameter file right after the load (as sync does)
  _first=$_apps
  while [ "${#_first}" -gt 900 ]; do _first=${_first%,*}; done
  [ -n "$_first" ] && _args="$_args apps=$_first"
  if [ -x "$LOADER" ] && "$LOADER" "$_ko" $_args >/dev/null 2>&1 && is_loaded; then
    echo "RKPVB_STATE=loaded"
  elif insmod "$_ko" $_args 2>/dev/null && is_loaded; then
    echo "RKPVB_STATE=loaded-insmod"
  else
    echo "RKPVB_STATE=load-failed"
    return 1
  fi
  [ "$_first" != "$_apps" ] && printf '%s\n' "$_apps" > "$PARAMS/apps" 2>/dev/null
  echo "RKPVB_UID=${_uid:-none}"
  echo "RKPVB_VA=$_va"
}

# sync: the WebUI runs this after the app list changed. The loaded object swaps its list live (new apps armed at
# once, removed ones disarmed). An object from before the app list has no apps parameter: it is reloaded instead.
cmd_sync() {
  if ! is_loaded; then echo "RKPVB_SYNC=off"; return 0; fi
  if [ ! -e "$PARAMS/apps" ]; then
    _st=$(cmd_load 0 | sed -n 's/^RKPVB_STATE=//p' | head -n 1)
    case "$_st" in loaded*) echo "RKPVB_SYNC=reloaded" ;; *) echo "RKPVB_SYNC=failed"; return 1 ;; esac
    return 0
  fi
  if printf '%s\n' "$(apps_param)" > "$PARAMS/apps" 2>/dev/null; then
    echo "RKPVB_SYNC=ok"
  else
    echo "RKPVB_SYNC=failed"; return 1
  fi
}

# Load at boot. service.sh runs this in the background only when $AUTOFLAG exists.
#  - Retries every 5 s for about a minute while Duck's uid or the zygote cannot be
#    read yet (no-duck / no-va); any other failure is final.
#  - Writes the outcome to $BOOTSTATE ("pending" while it runs), which status
#    reports and the WebUI shows, since nobody sees this run's output.
#  - Bootloop guard: $GUARD exists from just before each load until 15 s after a
#    successful one. Finding it at the next boot means that boot died inside or
#    right after loading the object, so load at boot is switched off rather than
#    tried again: the phone comes up without the object and the WebUI says why.
cmd_boot() {
  if [ -f "$GUARD" ]; then
    rm -f "$GUARD" "$AUTOFLAG"
    echo "boot-guard" > "$BOOTSTATE"
    echo "RKPVB_STATE=boot-guard"
    return 1
  fi
  echo "pending" > "$BOOTSTATE"
  _try=0
  while :; do
    touch "$GUARD"
    _st=$(cmd_load 0 | sed -n 's/^RKPVB_STATE=//p' | head -n 1)
    _st=${_st:-load-failed}
    case "$_st" in
      loaded|loaded-insmod)
        echo "$_st" > "$BOOTSTATE"
        echo "RKPVB_STATE=$_st"
        sleep "${RKPVB_GUARD_SECS:-15}"
        rm -f "$GUARD"
        return 0
        ;;
    esac
    rm -f "$GUARD"
    _try=$((_try + 1))
    case "$_st" in
      no-duck|no-va)
        if [ "$_try" -lt "${RKPVB_BOOT_TRIES:-12}" ]; then
          sleep "${RKPVB_RETRY_SECS:-5}"
          continue
        fi
        ;;
    esac
    echo "$_st" > "$BOOTSTATE"
    echo "RKPVB_STATE=$_st"
    return 1
  done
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
  if [ -f "$AUTOFLAG" ]; then echo "RKPVB_AUTO=1"; else echo "RKPVB_AUTO=0"; fi
  if [ -f "$BOOTSTATE" ]; then
    _b=$(head -n 1 "$BOOTSTATE" 2>/dev/null)
    echo "RKPVB_BOOT=${_b:-none}"
  else
    echo "RKPVB_BOOT=none"
  fi
  if [ -n "$RKPVB_TEST" ]; then echo "RKPVB_STATE=test"; return 0; fi
  _uid=$(resolve_uid); echo "RKPVB_UID=${_uid:-none}"
  # picked apps that are installed (Duck not counted)
  _apps=$(apps_param); _n=0
  [ -n "$_apps" ] && _n=$(printf '%s' "$_apps" | tr ',' '\n' | grep -c .)
  echo "RKPVB_APPS=$_n"
  if is_loaded; then
    echo "RKPVB_STATE=loaded"
    # rewrites Duck got since load (absent on objects older than this counter)
    if [ -r "$PARAMS/patched" ]; then echo "RKPVB_PATCHED=$(cat "$PARAMS/patched" 2>/dev/null)"; fi
  else
    echo "RKPVB_STATE=off"
  fi
}

case "$1" in
  kmi)    detect_kmi ;;
  va)     resolve_va ;;
  load)   cmd_load "$2" ;;
  boot)   cmd_boot ;;
  unload) cmd_unload ;;
  status) cmd_status ;;
  sync)   cmd_sync ;;
  *) echo "usage: rkpvb_lkm.sh kmi|va|load [debug]|boot|unload|status|sync" >&2; exit 2 ;;
esac
exit 0
