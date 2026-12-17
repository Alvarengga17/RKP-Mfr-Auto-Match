#!/system/bin/sh
# rkpvb_lkm.sh - load/unload the RKP vb_state kernel object (Duck Detector and
# the apps picked in the WebUI).
#
# This is the whole userspace side of the LKM path. It does three things and
# nothing else:
#   1. resolve the uids of the apps to patch: Duck Detector from the hardcoded
#      package below (always), plus the apps picked in the WebUI (the boot state
#      switch under each app in the Apps tab), listed one package per line in
#      $VB_APPS - unless that switch is turned off in Settings ($VB_APPS_OFF);
#   2. compute the runtime VA of i2d_ASN1_OCTET_STRING with the bundled helper
#      (needs zygote64 to be up, i.e. run this after boot, not at post-fs-data);
#   3. insmod the object through maxsteeel/lkmloader (insmod fallback), passing
#      bp_addr + duck_uid + apps; or rmmod it. "sync" hands a changed list to the
#      loaded object, which swaps it live. The object is the one CI built for
#      this GKI KMI, or your own, built in a fork for any other kernel (non-GKI
#      and custom ones; docs/custom-lkm.md) and installed with "install".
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
#   dump                write rkpvb-kernel-info.txt to Download: what a fork needs to build an object for this kernel
#   install [file]      take your own object (default: the newest rkpvb*.ko in Download) after checking it is an
#                       arm64 rkpvb object built for exactly this kernel
#   remove              delete your own object and a made one (the built-in one is used again, if there is one)
#   kmis                the KMIs the module has an object for, the detected one and the one you chose
#   setkmi <kmi|auto>   choose the KMI whose built-in object loads (custom GKI kernels whose name leaves it out), or
#                       go back to detecting it from uname -r
#   parts               the boot partitions there are (boot, init_boot; per slot), active slot first
#   make <part|file>    make the object from a boot image (a partition above, or an image file): read its kernel, take
#                       the built-in object of its KMI, give it that kernel's exact vermagic, and load it. init_boot
#                       holds no kernel: its slot's boot is read. Only the kernel that runs now can be made for.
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
VB_APPS_OFF="$ADB_DIR/rkp_mfr_auto.vb_apps_off"  # exists: per-app boot state switched off in Settings (Duck only; the
                                                 # picks stay in $VB_APPS for when it is switched on again)

# "5.10.226-android12-9-..." -> android12-5.10; empty when the release does not say (custom kernels often drop it)
kmi_of() {
  _ver=$(printf '%s' "$1" | grep -oE '^[0-9]+\.[0-9]+' | head -n 1)
  _and=$(printf '%s' "$1" | grep -oE 'android[0-9]+' | head -n 1)
  [ -n "$_ver" ] && [ -n "$_and" ] && printf '%s-%s' "$_and" "$_ver"
}
detect_kmi() { kmi_of "${RKPVB_TEST_RELEASE:-$(uname -r)}"; }
valid_kmi() {
  case "$1" in android[0-9]*-[0-9]*.[0-9]*) ;; *) return 1 ;; esac
  case "$1" in *[!a-z0-9.-]*|*..*) return 1 ;; esac
}
# the KMIs with a built-in object, sorted
builtin_kmis() { for _f in "$KODIR"/*.ko; do [ -f "$_f" ] && { _n=${_f##*/}; printf '%s\n' "${_n%.ko}"; }; done | sort | tr '\n' ' ' | sed 's/ $//'; }
# the KMI you chose, when the module still has its object
pinned_kmi() {
  _p=$(head -n 1 "$KMI_PICK" 2>/dev/null)
  valid_kmi "$_p" && [ -f "$KODIR/$_p.ko" ] && printf '%s' "$_p"
}
# gki: the module ships an object for this kernel's version (5.10 on), so the KMI choice and "make from the boot image"
# apply; non-gki: it does not (4.9 to 5.4, GKI 1.0, a version newer than the module), and only an object built in a
# fork can load
kernel_variant() {
  _xy=$(printf '%s' "$(kernel_release)" | grep -oE '^[0-9]+\.[0-9]+' | head -n 1)
  for _k in $(builtin_kmis); do [ -n "$_xy" ] && [ "${_k##*-}" = "$_xy" ] && { echo gki; return; }; done
  echo non-gki
}
# the KMI a load uses: yours, else the detected one
effective_kmi() { _e=$(pinned_kmi); [ -n "$_e" ] && { printf '%s' "$_e"; return; }; detect_kmi; }

detect_abi() {
  case "$(uname -m)" in
    aarch64|arm64) echo arm64-v8a ;;
    armv8l|armv7l|arm) echo armeabi-v7a ;;
    *) echo arm64-v8a ;;
  esac
}

# Your own object (built in a fork, docs/custom-lkm.md). Outside the module folder so module updates keep it.
LKMDIR="$ADB_DIR/rkp_mfr_auto_lkm"
CUSTOM_KO="$LKMDIR/custom.ko"
# The KMI you chose (setkmi): its built-in object loads whatever uname -r says
KMI_PICK="$ADB_DIR/rkp_mfr_auto.vb_lkm_kmi"
# Made from a boot image (make): where from, and the vermagic of that kernel. The object itself (made.ko) is written
# again from the built-in one at every load, so a module update never leaves an older copy in use.
MADE_SRC="$LKMDIR/made.src"
MADE_VM="$LKMDIR/made.vermagic"
MADE_KO="$LKMDIR/made.ko"
DL_DIR="${RKPVB_TEST_DL:-/sdcard/Download}"
DUMP_NAME="rkpvb-kernel-info.txt"

kernel_release() { printf '%s' "${RKPVB_TEST_RELEASE:-$(uname -r)}"; }
machine() { printf '%s' "${RKPVB_TEST_MACHINE:-$(uname -m)}"; }

# The bundled helper for this ABI (tests point at a host build).
run_helper() {
  _h="${RKPVB_TEST_HELPER:-$HELPERDIR/$(detect_abi)/rkpvb_va}"
  [ -x "$_h" ] || chmod 0755 "$_h" 2>/dev/null
  [ -f "$_h" ] || return 1
  "$_h" "$@"
}

# KO_ARCH, KO_NAME or KO_VERMAGIC of a kernel object (the helper reads its ELF header and .modinfo, loads nothing).
ko_get() { run_helper --ko "$1" 2>/dev/null | sed -n "s/^KO_$2=//p" | head -n 1; }
# The kernel an object was built for: the first word of its vermagic (the fork workflow sets it to the dump's uname -r).
ko_release() { _v=$(ko_get "$1" VERMAGIC); printf '%s' "${_v%% *}"; }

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
# Nothing while the per-app switch is off in Settings.
apps_param() {
  _list="${RKPVB_TEST_PKGLIST:-/data/system/packages.list}"
  [ -f "$VB_APPS_OFF" ] && return 0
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
  # The zygote's /proc/<pid>/comm reads "main", not "zygote64", so resolve the pid
  # with pidof (which matches the process name) and hand it to the helper. On a ROM
  # where the 64-bit zygote is just "zygote", that name is tried next.
  _z=$(pidof zygote64 2>/dev/null); [ -n "$_z" ] || _z=$(pidof zygote 2>/dev/null)
  _z=${_z%% *}
  run_helper $_z 2>/dev/null
}

# The object to load: your own when there is one, else the one CI built for this KMI. Sets _ko, or prints the
# state that stops the load and returns 1. Yours must still be built for the running kernel: after a kernel or ROM
# update it is not loaded until rebuilt, since a stale struct layout could crash the phone.
pick_ko() {
  if [ -f "$CUSTOM_KO" ]; then
    _ko="$CUSTOM_KO"
    if [ "$(ko_release "$_ko")" != "$(kernel_release)" ]; then echo "RKPVB_STATE=custom-mismatch"; return 1; fi
    return 0
  fi
  _kmi=$(effective_kmi)
  if [ -z "$_kmi" ]; then echo "RKPVB_STATE=no-kmi"; return 1; fi
  _ko="$KODIR/$_kmi.ko"
  if [ ! -f "$_ko" ]; then echo "RKPVB_STATE=no-ko"; return 1; fi
  # made from the boot image: the same object with this kernel's exact vermagic, while that kernel still runs (after a
  # kernel update the plain one loads and lkmloader fits its vermagic, as for any other)
  if [ -f "$MADE_VM" ]; then
    _vm=$(head -n 1 "$MADE_VM" 2>/dev/null)
    if [ "${_vm%% *}" = "$(kernel_release)" ] && run_helper --ko-vermagic "$_ko" "$MADE_KO" "$_vm" 2>/dev/null | grep -q '^KOV=ok'; then
      _ko="$MADE_KO"
    fi
  fi
}

cmd_load() {
  _dbg=${1:-0}
  if [ -n "$RKPVB_TEST" ]; then echo "RKPVB_STATE=test-skip"; return 0; fi

  _uid=$(resolve_uid)
  _apps=$(apps_param)
  # nothing to patch: Duck is not installed and no picked app is
  if [ -z "$_uid" ] && [ -z "$_apps" ]; then echo "RKPVB_STATE=no-duck"; return 1; fi

  pick_ko || return 1

  _va=$(resolve_va)
  if [ -z "$_va" ]; then echo "RKPVB_STATE=no-va"; return 1; fi
  # tests: everything up to the insmod itself
  if [ -n "$RKPVB_TEST_DRYLOAD" ]; then echo "RKPVB_STATE=would-load"; echo "RKPVB_KO=$_ko"; return 0; fi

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
  _kmi=$(effective_kmi)
  echo "RKPVB_KMI=$_kmi"
  echo "RKPVB_KMI_AUTO=$(detect_kmi)"
  echo "RKPVB_KMI_PICK=$(pinned_kmi)"
  echo "RKPVB_KMIS=$(builtin_kmis)"
  echo "RKPVB_VARIANT=$(kernel_variant)"
  echo "RKPVB_SLOT=$(slot)"
  echo "RKPVB_PARTS=$(list_parts | tr '\n' ' ' | sed 's/ $//')"
  echo "RKPVB_RELEASE=$(kernel_release)"
  echo "RKPVB_ABI=$(detect_abi)"
  # which object a load uses: yours (and the kernel it was built for), the built-in one, or none
  if [ -f "$CUSTOM_KO" ]; then
    echo "RKPVB_KO=$CUSTOM_KO"
    echo "RKPVB_SRC=custom"
    echo "RKPVB_CUSTOM_FOR=$(ko_release "$CUSTOM_KO")"
    echo "RKPVB_CUSTOM_FROM=$(head -n 1 "$LKMDIR/custom.src" 2>/dev/null)"
  elif [ -n "$_kmi" ] && [ -f "$KODIR/$_kmi.ko" ]; then
    echo "RKPVB_KO=$KODIR/$_kmi.ko"
    if [ -f "$MADE_SRC" ]; then
      echo "RKPVB_SRC=made"
      echo "RKPVB_MADE_FROM=$(head -n 1 "$MADE_SRC" 2>/dev/null)"
      _mv=$(head -n 1 "$MADE_VM" 2>/dev/null); echo "RKPVB_MADE_FOR=${_mv%% *}"
    else
      echo "RKPVB_SRC=builtin"
    fi
  else
    echo "RKPVB_KO="
    echo "RKPVB_SRC=none"
  fi
  if [ -f "$AUTOFLAG" ]; then echo "RKPVB_AUTO=1"; else echo "RKPVB_AUTO=0"; fi
  if [ -f "$VB_APPS_OFF" ]; then echo "RKPVB_APPS_OFF=1"; else echo "RKPVB_APPS_OFF=0"; fi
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

# install [file]: your own object, built in your fork from this phone's dump. It has to be an arm64 kernel object
# named rkpvb whose vermagic starts with this kernel's release: the fork workflow sets that from the dump, so an
# object built for another phone or an older kernel is refused here instead of being loaded.
cmd_install() {
  _f="$1"
  [ -n "$_f" ] || _f=$(ls -t "$DL_DIR"/rkpvb*.ko 2>/dev/null | head -n 1)
  if [ -z "$_f" ] || [ ! -f "$_f" ]; then echo "RKPVB_INSTALL=no-file"; return 1; fi
  echo "RKPVB_INSTALL_FILE=${_f##*/}"
  _arch=$(ko_get "$_f" ARCH)
  if [ -z "$_arch" ]; then echo "RKPVB_INSTALL=not-ko"; return 1; fi
  if [ "$_arch" != aarch64 ]; then echo "RKPVB_INSTALL=wrong-arch"; return 1; fi
  if [ "$(ko_get "$_f" NAME)" != "$MODNAME" ]; then echo "RKPVB_INSTALL=wrong-name"; return 1; fi
  _for=$(ko_release "$_f")
  if [ "$_for" != "$(kernel_release)" ]; then echo "RKPVB_INSTALL_FOR=$_for"; echo "RKPVB_INSTALL=wrong-kernel"; return 1; fi
  mkdir -p "$LKMDIR" && cp -f "$_f" "$CUSTOM_KO.new" && chmod 0600 "$CUSTOM_KO.new" && mv -f "$CUSTOM_KO.new" "$CUSTOM_KO" \
    || { rm -f "$CUSTOM_KO.new"; echo "RKPVB_INSTALL=copy-failed"; return 1; }
  echo "${_f##*/}" > "$LKMDIR/custom.src"
  rm -f "$MADE_SRC" "$MADE_VM" "$MADE_KO"
  echo "RKPVB_INSTALL=ok"
}

cmd_remove() {
  rm -f "$CUSTOM_KO" "$LKMDIR/custom.src" "$MADE_SRC" "$MADE_VM" "$MADE_KO"
  rmdir "$LKMDIR" 2>/dev/null
  echo "RKPVB_REMOVE=ok"
}

cmd_setkmi() {
  case "$1" in
    auto|'') rm -f "$KMI_PICK"; echo "RKPVB_SETKMI=ok" ;;
    *)
      valid_kmi "$1" || { echo "RKPVB_SETKMI=bad"; return 1; }
      [ -f "$KODIR/$1.ko" ] || { echo "RKPVB_SETKMI=no-ko"; return 1; }
      printf '%s\n' "$1" > "$KMI_PICK" && chmod 0644 "$KMI_PICK" 2>/dev/null
      echo "RKPVB_SETKMI=ok" ;;
  esac
}

# The active slot ("_a", "_b"; empty on a phone without slots)
slot() { printf '%s' "${RKPVB_TEST_SLOT-$(getprop ro.boot.slot_suffix 2>/dev/null)}"; }
# a partition's block device, from the by-name links
part_dev() {
  for _d in ${RKPVB_TEST_BYNAME:-/dev/block/by-name /dev/block/bootdevice/by-name $(ls -d /dev/block/platform/*/by-name /dev/block/platform/*/*/by-name 2>/dev/null)}; do
    [ -e "$_d/$1" ] && { printf '%s' "$_d/$1"; return 0; }
  done
  return 1
}
# the boot partitions there are: the active slot's first
list_parts() {
  _s=$(slot); _o=""
  case "$_s" in _a) _o=_b ;; _b) _o=_a ;; esac
  for _p in "boot$_s" "init_boot$_s" ${_o:+"boot$_o" "init_boot$_o"} boot init_boot boot_a init_boot_a boot_b init_boot_b; do
    case " $_seen " in *" $_p "*) continue ;; esac
    _seen="$_seen $_p"
    part_dev "$_p" >/dev/null && printf '%s\n' "$_p"
  done
  _seen=""
}
kv_of() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

cmd_make() {
  _src=$1; _kp=""
  case "$_src" in
    boot|boot_a|boot_b|init_boot|init_boot_a|init_boot_b)
      _kp=${_src#init_}                 # init_boot holds no kernel: its slot's boot does
      _img=$(part_dev "$_kp") || { echo "RKPVB_MAKE=no-part"; return 1; }
      _label=$_src ;;
    /*)
      [ -f "$_src" ] || { echo "RKPVB_MAKE=no-file"; return 1; }
      _img=$_src; _label=${_src##*/} ;;
    *) echo "RKPVB_MAKE=bad-source"; return 1 ;;
  esac
  echo "RKPVB_MAKE_FROM=$_label"
  [ -n "$_kp" ] && [ "$_kp" != "$_src" ] && echo "RKPVB_MAKE_KERNEL_FROM=$_kp"
  mkdir -p "$LKMDIR" 2>/dev/null
  _k="$LKMDIR/kernel.tmp"
  _r=$(run_helper --kimg "$_img" "$_k")
  case "$(kv_of KIMG "$_r")" in
    ok) ;;
    nokernel) rm -f "$_k"; echo "RKPVB_MAKE=no-kernel"; return 1 ;;
    readfail) rm -f "$_k"; echo "RKPVB_MAKE=read-failed"; return 1 ;;
    *) rm -f "$_k"; echo "RKPVB_MAKE=not-boot"; return 1 ;;
  esac
  if [ "$(kv_of KIMG_COMP "$_r")" = gzip ]; then
    if gz_cat "$_k" > "$_k.raw" && [ -s "$_k.raw" ]; then mv -f "$_k.raw" "$_k"; else rm -f "$_k" "$_k.raw"; echo "RKPVB_MAKE=unpack-failed"; return 1; fi
  fi
  _v=$(run_helper --kver "$_k"); rm -f "$_k"
  _rel=$(kv_of KVER_RELEASE "$_v"); _vm=$(kv_of KVER_VERMAGIC "$_v")
  [ -n "$_rel" ] || { echo "RKPVB_MAKE=no-version"; return 1; }
  echo "RKPVB_MAKE_RELEASE=$_rel"
  # only the kernel that runs now can take the object (not the other slot's after an OTA, not another phone's)
  [ "$_rel" = "$(kernel_release)" ] || { echo "RKPVB_MAKE=other-kernel"; return 1; }
  _kmi=$(pinned_kmi); [ -n "$_kmi" ] || _kmi=$(kmi_of "$_rel")
  [ -n "$_kmi" ] || { echo "RKPVB_MAKE=pick-kmi"; return 1; }
  echo "RKPVB_MAKE_KMI=$_kmi"
  [ -f "$KODIR/$_kmi.ko" ] || { echo "RKPVB_MAKE=no-ko"; return 1; }
  if [ -n "$_vm" ]; then
    run_helper --ko-vermagic "$KODIR/$_kmi.ko" "$MADE_KO" "$_vm" 2>/dev/null | grep -q '^KOV=ok' || { echo "RKPVB_MAKE=write-failed"; return 1; }
    printf '%s\n' "$_vm" > "$MADE_VM"
  else
    rm -f "$MADE_VM" "$MADE_KO"         # no vermagic found: lkmloader fits it at load, as for the plain object
  fi
  echo "RKPVB_MAKE_VERMAGIC=$_vm"
  printf '%s\n' "$_label" > "$MADE_SRC"
  printf '%s\n' "$_kmi" > "$KMI_PICK"      # the KMI it was made for stays chosen
  rm -f "$CUSTOM_KO" "$LKMDIR/custom.src"   # it takes the place of an installed object of your own
  echo "RKPVB_MAKE=ok"
  cmd_load 0
}

# gunzip to stdout with whatever this phone has.
gz_cat() {
  for _z in zcat "gzip -dc" "/data/adb/ksu/bin/busybox zcat" "/data/adb/ap/bin/busybox zcat" "/data/adb/magisk/busybox zcat"; do
    $_z "$1" 2>/dev/null && return 0
  done
  return 1
}
b64() {
  for _z in base64 "/data/adb/ksu/bin/busybox base64" "/data/adb/ap/bin/busybox base64" "/data/adb/magisk/busybox base64"; do
    $_z "$1" 2>/dev/null && return 0
  done
  return 1
}
prop() { [ -n "$RKPVB_TEST" ] && { printf 'test'; return; }; getprop "$1" 2>/dev/null; }

# dump: one text file in Download with what the fork workflow needs to build an object for this kernel: release,
# compiler, a few device names to find the source, what the kernel offers the object (from kallsyms, so it holds
# without a config) and /proc/config.gz as base64 when the kernel has it. Nothing that identifies the phone itself:
# no serial number, IMEI or accounts. BLOCKERS lists what stops any object from loading here.
cmd_dump() {
  _ks="${RKPVB_TEST_KALLSYMS:-/proc/kallsyms}"
  _cz="${RKPVB_TEST_CONFIGGZ:-/proc/config.gz}"
  _pm="${RKPVB_TEST_PROC_MODULES:-/proc/modules}"
  _se="${RKPVB_TEST_SIGENF:-/sys/module/module/parameters/sig_enforce}"
  mkdir -p "$DL_DIR" 2>/dev/null
  _out="$DL_DIR/$DUMP_NAME"
  # the few symbols that decide whether the object can work here (names are listed even with kptr_restrict)
  _syms=" $(grep -oE ' (register_kprobe|register_user_hw_breakpoint|for_each_kernel_tracepoint|tracepoint_probe_register|module_layout)$' "$_ks" 2>/dev/null | sort -u | tr -d ' ' | tr '\n' ' ')"
  _has() { case "$_syms" in *" $1 "*) echo y ;; *) echo n ;; esac; }
  _cfgs=""
  [ -f "$_cz" ] && _cfgs=$(gz_cat "$_cz" | grep -E '^CONFIG_(MODULES|MODULE_UNLOAD|MODVERSIONS|MODULE_SIG|MODULE_SIG_FORCE|KPROBES|TRACEPOINTS|PERF_EVENTS|HAVE_HW_BREAKPOINT|KALLSYMS|KALLSYMS_ALL|LTO_CLANG|CFI_CLANG|TIMA_LKMAUTH|LOCALVERSION)=')
  _bl=""
  [ "$(machine)" = aarch64 ] || _bl="$_bl arch"
  [ -f "$_pm" ] || _bl="$_bl modules"
  [ "$(cat "$_se" 2>/dev/null)" = Y ] && _bl="$_bl signed-only"
  printf '%s\n' "$_cfgs" | grep -q '^CONFIG_TIMA_LKMAUTH=y' && _bl="$_bl lkmauth"
  if [ "$_syms" != " " ]; then        # a kallsyms we could read: judge from it
    [ "$(_has register_user_hw_breakpoint)" = y ] || _bl="$_bl hw-breakpoints"
    if [ "$(_has register_kprobe)" = n ] && { [ "$(_has for_each_kernel_tracepoint)" = n ] || [ "$(_has tracepoint_probe_register)" = n ]; }; then
      _bl="$_bl hooks"
    fi
  fi
  _kmi=$(detect_kmi)
  _builtin=no; [ -n "$_kmi" ] && [ -f "$KODIR/$_kmi.ko" ] && _builtin=yes
  _donor=$(ls /vendor/lib/modules/*.ko /vendor_dlkm/lib/modules/*.ko /odm/lib/modules/*.ko /system/lib/modules/*.ko 2>/dev/null | head -n 1)
  {
    echo "# RKP-Mfr-Auto-Match: this phone's kernel, for building your own rkpvb.ko (docs/custom-lkm.md)."
    echo "# Upload this file to the custom-lkm folder of your fork. No serial number, IMEI or account is in it."
    echo "RKPVB_DUMP=1"
    echo "DATE=$(date '+%Y-%m-%dT%H:%M:%S%z' 2>/dev/null)"
    echo "MODULE=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)"
    echo "RELEASE=$(kernel_release)"
    echo "VERSION=$(cat "${RKPVB_TEST_PROCVERSION:-/proc/version}" 2>/dev/null)"
    echo "MACHINE=$(machine)"
    echo "KMI=$_kmi"
    echo "BUILTIN=$_builtin"
    _m=$(head -n 1 "$ADB_DIR/rkp_mfr_auto.real_mfr" 2>/dev/null); [ -n "$_m" ] || _m=$(prop ro.product.vendor.manufacturer)
    echo "MANUFACTURER=$_m"
    _v=$(prop ro.product.vendor.model); [ -n "$_v" ] || _v=$(prop ro.product.model); echo "MODEL=$_v"
    _v=$(prop ro.product.vendor.device); [ -n "$_v" ] || _v=$(prop ro.product.device); echo "DEVICE=$_v"
    echo "PLATFORM=$(prop ro.board.platform)"
    echo "ANDROID=$(prop ro.build.version.release)"
    echo "SDK=$(prop ro.build.version.sdk)"
    echo "INCREMENTAL=$(prop ro.vendor.build.version.incremental)"
    echo "HAS_KPROBES=$(_has register_kprobe)"
    echo "HAS_TRACEPOINTS=$(_has for_each_kernel_tracepoint)"
    echo "HAS_HW_BREAKPOINTS=$(_has register_user_hw_breakpoint)"
    echo "HAS_MODVERSIONS=$(_has module_layout)"
    echo "SIG_ENFORCE=$(cat "$_se" 2>/dev/null)"
    echo "DONOR=$_donor"
    [ -n "$_donor" ] && echo "DONOR_VERMAGIC=$(ko_get "$_donor" VERMAGIC)"
    printf '%s\n' "$_cfgs" | sed -n 's/^CONFIG_/CFG_/p'
    echo "BLOCKERS=${_bl# }"
    if [ -f "$_cz" ] && b64 "$_cz" > "$_out.cfg" 2>/dev/null && [ -s "$_out.cfg" ]; then
      echo "CONFIG=gzip-base64"
      echo "-----BEGIN CONFIG-----"
      cat "$_out.cfg"
      echo "-----END CONFIG-----"
    else
      echo "CONFIG=none"
    fi
    rm -f "$_out.cfg"
  } > "$_out" 2>/dev/null || { echo "RKPVB_DUMP="; return 1; }
  echo "RKPVB_DUMP=$_out"
  echo "RKPVB_DUMP_BLOCKERS=${_bl# }"
  echo "RKPVB_DUMP_BUILTIN=$_builtin"
  [ -f "$_cz" ] && echo "RKPVB_DUMP_CONFIG=1" || echo "RKPVB_DUMP_CONFIG=0"
}

case "$1" in
  kmi)    detect_kmi ;;
  va)     resolve_va ;;
  load)   cmd_load "$2" ;;
  boot)   cmd_boot ;;
  unload) cmd_unload ;;
  status) cmd_status ;;
  sync)    cmd_sync ;;
  dump)    cmd_dump ;;
  install) cmd_install "$2" ;;
  remove)  cmd_remove ;;
  kmis)    echo "RKPVB_KMIS=$(builtin_kmis)"; echo "RKPVB_KMI_AUTO=$(detect_kmi)"; echo "RKPVB_KMI_PICK=$(pinned_kmi)" ;;
  setkmi)  cmd_setkmi "$2" ;;
  parts)   echo "RKPVB_SLOT=$(slot)"; list_parts | sed 's/^/RKPVB_PART=/' ;;
  make)    cmd_make "$2" ;;
  *) echo "usage: rkpvb_lkm.sh kmi|va|load [debug]|boot|unload|status|sync|dump|install [file]|remove|kmis|setkmi <kmi|auto>|parts|make <part|file>" >&2; exit 2 ;;
esac
exit 0
