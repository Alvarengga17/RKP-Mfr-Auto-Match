#!/system/bin/sh
MODDIR="${0%/*}"
LOG="$MODDIR/last.log"
# The module's own files live in one folder (paths.sh). On the boot run, move what an older version left loose in
# /data/adb and drop the links its install left; each change is noted in logs/migrate.log.
RKP_ADB="${RKP_TEST_ADB:-/data/adb}"
. "$MODDIR/paths.sh" || exit 1
if [ -z "$1" ]; then
  _rkp_mig=$(rkp_migrate)
  [ -n "$_rkp_mig" ] && printf '%s\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$_rkp_mig" >> "$RKP_LOGS/migrate.log" 2>/dev/null
fi
CONF="$RKP_STATE/conf"
MFR_FILE="$RKP_STATE/mfr"
REAL_MFR_FILE="$RKP_STATE/real_mfr"
# OMK WebUI addon handshake (paired use only; RKP and OMK each work standalone without it). RKP_ABI is the capability
# contract version - bump it when the fields OMK relies on change; RKP_CAPS lists the features this build guarantees.
# OMK reads ABI_FILE / the RKP_ABI line in --status and requires a minimum before it trusts REAL_MFR and the status.
ABI_FILE="$RKP_STATE/abi"
RKP_ABI=2
RKP_CAPS="real_mfr status hot_apply boot_recapture"
EXCLUDE_FILE="$RKP_STATE/exclude"
MODE_FILE="$RKP_STATE/mode"     # "white" = whitelist mode; anything else or missing = blacklist (default)
CAM_AUTO_FILE="$RKP_STATE/cam_auto"
REBOOT_FLAG="$RKP_STATE/reboot"
# The WebUI's developer option: one line, until=<epoch seconds> (on for 7 days) or until=forever. Written by the
# WebUI; --status reports it and removes it once its time is over.
DEV_FLAG="$RKP_STATE/dev"
DEBUG_LOG_FILE="$RKP_LOGS/log"
UPD_NOTE_FILE="$RKP_STATE/update.note"
BOOT_DBG_FILE="$RKP_STATE/boot_dbg"
IDLE_IDX_FILE="$RKP_STATE/idle_idx"
HOT_APPLIED_FILE="$RKP_STATE/hot_applied"
# Advanced opt-in (no WebUI switch, on purpose): when this marker file exists, per-app mode is forced
# on any phone (see the STOCK_GLOBAL_MFR block below). Create it from a root shell to turn it on.
PER_APP_FILE="$RKP_STATE/per_app"
# Android 17+, only on the phones that keep ro.product.manufacturer stock (needs_stock_global): the keybox's
# manufacturer is also written here. Nothing reads this prop by itself. The Zygisk part switches on libc's
# "appcompat override" lookup inside Duck Detector's own process, and there every read of ro.product.manufacturer
# (libc, getprop, Duck's own reader of the prop files) answers with this prop, while the camera service and every
# other process keep the phone's own value. See kOverrideProp in zygisk/jni/main.cpp and issue #21.
OVERRIDE_PROP="ro.appcompat_override.ro.product.manufacturer"
# The same for ro.product.manufacturer_for_attestation, on any phone where that prop is not the keybox's
# manufacturer (with Oh My Keymint it follows OMK's own identity, see ATTEST_MFR).
OVERRIDE_ATTEST_PROP="ro.appcompat_override.ro.product.manufacturer_for_attestation"
OVERRIDE_MIN_SDK=37
# Camera safety net (camera_crash_check): GLOBAL_STAMP is touched each time ro.product.manufacturer is changed for the
# whole phone, and a camera service crash dump newer than it marks the phone in CAM_CRASH_FILE. A marked phone keeps
# its own value from then on, as the phones in STOCK_RULES do. Delete CAM_CRASH_FILE to try the change again.
CAM_CRASH_FILE="$RKP_STATE/cam_crash"
GLOBAL_STAMP="$RKP_STATE/global_since"
TOMBSTONE_DIR="/data/tombstones"
TMP_DIR="$RKP_TMP"
MODPROP="$MODDIR/module.prop"

cur_boot_id() {
  head -n 1 /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n'
}

read_boot_val() {
  [ -f "$1" ] || return 1
  _bv_line=$(head -n 1 "$1" 2>/dev/null | tr -d '\r')
  _bv_bid=$(cur_boot_id)
  case "$_bv_line" in
    "${_bv_bid}|"*) printf '%s\n' "${_bv_line#*\|}"; return 0 ;;
  esac
  return 1
}

write_boot_val() {
  _bv_bid=$(cur_boot_id)
  printf '%s|%s\n' "$_bv_bid" "$2" > "$1" 2>/dev/null
  chmod 0600 "$1" 2>/dev/null
}

detect_zygisk_backend() {
  # 0. Built-in KazeZygisk in KazeSU (subcommand is kazezygisk, not zygisk)
  KSUD_BIN=""
  [ -x /data/adb/ksud ] && KSUD_BIN=/data/adb/ksud
  [ -z "$KSUD_BIN" ] && [ -x /data/adb/ksu/bin/ksud ] && KSUD_BIN=/data/adb/ksu/bin/ksud
  if [ -n "$KSUD_BIN" ]; then
    zs=$("$KSUD_BIN" kazezygisk status 2>/dev/null)
    if printf '%s\n' "$zs" | grep -qiE '"(enabled|fully_active|zygote_injected|operational)"[[:space:]]*:[[:space:]]*true'; then
      echo "KazeZygisk (built-in)"
      return
    fi
  fi
  if [ -d /data/adb/ksu/kazezygisk ] && { pidof kazezygiskd64 >/dev/null 2>&1 || pidof kazezygiskd32 >/dev/null 2>&1; }; then
    echo "KazeZygisk (built-in)"
    return
  fi

  # 1. Built-in NyaZygisk in SukiSU Nova (suppresses external providers in memory when enabled)
  if [ -n "$KSUD_BIN" ] && [ ! -f /data/adb/ksu/zygisk.json ] && [ ! -f /data/adb/ksu/bin/folkzygisk ]; then
    zs=$("$KSUD_BIN" zygisk status 2>/dev/null)
    # no \b here: Android's grep rejects it ("bad regex ... trailing backslash"), so this check never matched
    if printf '%s\n' "$zs" | grep -qiE '"(enabled|fully_active|zygote_injected)"[[:space:]]*:[[:space:]]*true|^[[:space:]]*(enabled|active)[[:space:]]*:[[:space:]]*(true|yes|on|1)([^[:alnum:]_]|$)'; then
      echo "NyaZygisk (built-in)"
      return
    fi
  fi

  # 2. Known external Zygisk provider modules (read module.prop name so forks like BreZygisk show right)
  # The "|" in ${x%%\|*} and ${x#*\|} is escaped on purpose, here and further down. Android's own sh
  # (mksh) reads an unescaped one in such a pattern as "or" (a ksh rule): the id then comes out empty
  # and the label is the whole pair. BusyBox sh reads it as a plain character, so a boot run was right
  # while a WebUI run on a manager without /data/adb/ksu (APatch for one) took /data/adb/modules/
  # itself for a module called "rezygisk|ReZygisk" and found no keystore module at all.
  # tests/shell_portable.test.sh keeps an unescaped one from coming back.
  for pair in \
    "rezygisk|ReZygisk" \
    "zygisksu|Zygisk Next" \
    "brezygisk|BreZygisk" \
    "BreZygisk|BreZygisk" \
    "neozygisk|NeoZygisk" \
    "nyazygisk|NyaZygisk" \
    "yukizygisk|YukiZygisk" \
    "nextzygisk|NextZygisk" \
    "NextZygisk|NextZygisk"
  do
    id="${pair%%\|*}"
    label="${pair#*\|}"
    [ -n "$id" ] || continue
    d="/data/adb/modules/$id"
    if [ -d "$d" ] && [ ! -f "$d/disable" ] && [ ! -f "$d/remove" ]; then
      mname=""
      [ -f "$d/module.prop" ] && mname=$(grep -iE '^name=' "$d/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      echo "${mname:-$label}"
      return
    fi
  done

  # 3. Built-in Magisk Zygisk (Magisk and forks)
  if command -v magisk >/dev/null 2>&1; then
    ZVAL=$(magisk --sqlite "SELECT value FROM settings WHERE key='zygisk';" 2>/dev/null | sed 's/.*=//')
    if [ "$ZVAL" = "1" ]; then
      echo "Magisk Zygisk"
      return
    fi
  fi

  # 4. Built-in FolkZygisk in FinaSU (stands down automatically when an external provider is active)
  if [ -f /data/adb/ksu/zygisk.json ] && grep -qE '"enabled"[[:space:]]*:[[:space:]]*true' /data/adb/ksu/zygisk.json 2>/dev/null; then
    echo "FolkZygisk (built-in)"
    return
  fi

  # 5. Built-in YukiZygisk in YukiSU
  if [ -x /data/adb/ksud ]; then
    yz=$(/data/adb/ksud yzctl status --json 2>/dev/null)
    if printf '%s\n' "$yz" | grep -qiE '"(enabled|feature_enabled|injected)"[[:space:]]*:[[:space:]]*true|"zygote"[[:space:]]*:[[:space:]]*"injected"'; then
      echo "YukiZygisk (built-in)"
      return
    fi
  fi
  if [ -f /data/adb/ksu/yukizygisk/yzconfig.json ] && grep -qE '"enabled"[[:space:]]*:[[:space:]]*true' /data/adb/ksu/yukizygisk/yzconfig.json 2>/dev/null; then
    echo "YukiZygisk (built-in)"
    return
  fi

  # 6. Generic external Zygisk provider scan (skipping consumer modules with zygisk/)
  for d in /data/adb/modules/*; do
    [ -d "$d" ] || continue
    [ -f "$d/disable" ] && continue
    [ -f "$d/remove" ] && continue
    # Skip Zygisk consumer modules (like HMA-OSS) that ship a zygisk/ hooks folder
    [ -d "$d/zygisk" ] && continue
    bname="${d##*/}"
    [ "$bname" = "rkp_mfr_auto" ] && continue
    mname=""
    [ -f "$d/module.prop" ] && mname=$(grep -iE '^name=' "$d/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    # Structural check: real Zygisk providers ship libzygisk.so or zygiskd/zygisk binaries
    for f in "$d"/lib64/libzygisk*.so "$d"/lib/libzygisk*.so "$d"/bin/*zygisk* "$d"/zygiskd; do
      if [ -f "$f" ]; then
        echo "${mname:-$bname}"
        return
      fi
    done
    # Name fallback for future Zygisk providers (already excluded consumer modules with zygisk/)
    case "$(printf '%s %s' "$bname" "$mname" | tr 'A-Z' 'a-z')" in
      *zygisk*)
        echo "${mname:-$bname}"
        return
        ;;
    esac
  done

  # 7. Runtime daemon fallback (Zygisk providers running outside /data/adb/modules)
  for proc in zygiskd zygiskd64 zygiskd32 zn-daemon folkzygisk nyazygiskd yukizygiskd kazezygiskd64 kazezygiskd32 kazezygisk-ptrace64; do
    if pidof "$proc" >/dev/null 2>&1; then
      echo "Zygisk (active)"
      return
    fi
  done
  echo ""
}

ZYGISK_BACKEND=$(detect_zygisk_backend)

# Installed without Zygisk (customize.sh: the kernel object loaded on this phone instead): the kernel patch is the
# module's engine. Only while no Zygisk is found; once one is, the module works the usual way again. LKM_MODE_FILE says
# so for this boot to rkpvb_lkm.sh (written by the boot and hot-apply runs below).
LKM_ONLY_FILE="$RKP_STATE/lkm_only"
LKM_MODE_FILE="$RKP_STATE/lkm_mode"
LKM_ONLY=0
[ -z "$ZYGISK_BACKEND" ] && [ -f "$LKM_ONLY_FILE" ] && LKM_ONLY=1
ENGINE="$ZYGISK_BACKEND"
[ "$LKM_ONLY" = "1" ] && ENGINE="LKM"

# Phones that need ro.product.manufacturer left as the phone maker set it. A vendor part there reads the
# prop and breaks on another value: the camera service aborts and the phone's own camera closes. Such a part
# is a native vendor process, not an app, and Zygisk never enters it, so no app list can help. Like the Pixel
# Camera fix this is decided here, from the phone itself, with no switch for the user.
#
# STOCK_RULES, one phone family per line: brand | model patterns | first Android SDK it applies to.
#   brand            ro.product.vendor.manufacturer (else ro.product.brand), lower case. Vendor props are read
#                    because this module never writes them.
#   model patterns   comma separated shell patterns, lower case, matched against the model, device and name
#                    props; * = every model of the brand.
#   first SDK        the rule applies from this Android version up (0 = every version). Keep it at the oldest
#                    version a crash was actually reported on: below it the prop is changed for the whole phone,
#                    which is what makes a detector fully green, and the camera safety net (camera_crash_check)
#                    still catches a phone that does break.
# Samsung: reported on One UI 9 / Android 17 only (S928B, S938B, issue #21). Older Samsungs had the prop changed
#   for the whole phone up to v0.4.5 with no such report. Android 17 is also where Duck Detector can be given the
#   keybox's value per process (OVERRIDE_PROP), so on Samsung both sides are covered.
# Meizu 20 family: Android 16 (issue #14), so every version. The Meizu 21 and 22 are fine.
STOCK_RULES="samsung|*|37
meizu|meizu 20*,meizu20*,meizu_20*|0"
STOCK_REASON=""

# model_matches PATTERNS: true when one of the model props matches one of the comma separated patterns
model_matches() {
  [ "$1" = "*" ] && return 0
  for _p in ro.product.vendor.model ro.product.model ro.product.system.model ro.product.vendor.device ro.product.device ro.product.name; do
    _m=$(getprop "$_p" 2>/dev/null | tr 'A-Z' 'a-z')
    [ -n "$_m" ] || continue
    _rest="$1,"
    while [ -n "$_rest" ]; do
      _pat=${_rest%%,*}; _rest=${_rest#*,}
      [ -n "$_pat" ] || continue
      # unquoted on purpose: the pattern is a shell pattern
      case "$_m" in $_pat) return 0 ;; esac
    done
  done
  return 1
}

# needs_stock_global: true when a line of STOCK_RULES names this phone and its Android version; sets STOCK_REASON.
# An Android version that cannot be read counts as new enough: keeping the phone's own value is the safe side.
needs_stock_global() {
  _v=$(getprop ro.product.vendor.manufacturer 2>/dev/null)
  [ -n "$_v" ] || _v=$(getprop ro.product.brand 2>/dev/null)
  _v=$(printf '%s' "$_v" | tr 'A-Z' 'a-z')
  _sdk=$(getprop ro.build.version.sdk 2>/dev/null)
  case "$_sdk" in ''|*[!0-9]*) _sdk="" ;; esac
  while IFS='|' read -r _rb _rm _rs; do
    [ -n "$_rb" ] && [ "$_rb" = "$_v" ] || continue
    model_matches "$_rm" || continue
    [ -n "$_sdk" ] && [ "$_sdk" -lt "${_rs:-0}" ] && continue
    STOCK_REASON="known phone ($_rb${_sdk:+, SDK $_sdk})"
    return 0
  done <<EOF
$STOCK_RULES
EOF
  return 1
}

# The camera safety net, for every phone the rules above do not name (any brand, or a Samsung below SDK 37): when a
# camera service crashed after this module changed ro.product.manufacturer for the whole phone, the phone keeps its
# own value from then on. A crash dump (tombstone) names the process on one line:
#   pid: 1234, tid: 1240, name: provider-servic  >>> /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64 <<<
# Camera services are vendor programs named after camera + provider (AOSP, Qualcomm, Samsung, Meizu) or MediaTek's
# camerahalserver. Only dumps newer than GLOBAL_STAMP count, so an old crash from before the change never does. A
# false hit only keeps the prop stock (the camera is safe; a detector may show the manufacturer mismatch). It cannot
# catch a camera that fails without crashing its service: there, `touch $RKP_STATE/per_app` does it.
# service.sh watches the dump folder while the prop is changed, so the switch happens within seconds, not at the next
# boot. CAM_CRASH_NEW=1 when this run found it (logged once dlog exists).
CAM_CRASH_NEW=0
camera_crash_check() {
  [ -f "$CAM_CRASH_FILE" ] && return 0
  [ -f "$GLOBAL_STAMP" ] && [ -d "$TOMBSTONE_DIR" ] || return 1
  for _t in "$TOMBSTONE_DIR"/tombstone_*; do
    case "$_t" in *.pb) continue ;; esac
    [ -f "$_t" ] && [ "$_t" -nt "$GLOBAL_STAMP" ] || continue
    _who=$(grep -m 1 -oiE '>>> [^<]*(camera[^<]*provider|camerahalserver)[^<]* <<<' "$_t" 2>/dev/null)
    [ -n "$_who" ] || continue
    _who=${_who#>>> }; _who=${_who% <<<}
    printf '%s %s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "${_t##*/}" "$_who" > "$CAM_CRASH_FILE"
    chmod 0644 "$CAM_CRASH_FILE" 2>/dev/null
    CAM_CRASH_NEW=1
    return 0
  done
  return 1
}

# Default settings (vendor prop and debug logging off by default)
SPOOF_VENDOR_MFR=0
DEBUG_LOG=0
CONF_STOCK=0
# Parse the config instead of sourcing it: only the three known 0/1 keys are
# honoured, so a tampered file cannot execute arbitrary code as root at boot.
if [ -f "$CONF" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      SPOOF_VENDOR_MFR=0|SPOOF_VENDOR_MFR=1) SPOOF_VENDOR_MFR="${line#*=}" ;;
      STOCK_GLOBAL_MFR=0|STOCK_GLOBAL_MFR=1) CONF_STOCK="${line#*=}" ;;
      DEBUG_LOG=0|DEBUG_LOG=1) DEBUG_LOG="${line#*=}" ;;
    esac
  done < "$CONF"
fi
[ "$DEBUG_LOG" = "1" ] || DEBUG_LOG=0
# STOCK_GLOBAL_MFR is decided here, not in the WebUI: it is 1 on the phones needs_stock_global names, and
# also whenever the advanced marker file (PER_APP_FILE) is present. It is kept in the config only because
# the Zygisk part reads it there: with 1, the apps that need the keybox's manufacturer get it inside their
# own process, as ro.product.manufacturer is not written globally (so vendor parts, banking and RCS apps
# keep the phone's own manufacturer and are never disturbed). There is deliberately no WebUI toggle: in
# per-app mode an app that is neither a built-in detector nor on the Apps list is NOT spoofed, so flipping
# this blind can quietly change which apps pass. Enable it from a root shell instead:
#   touch $RKP_STATE/per_app   (delete the file to return to the global default)
STOCK_GLOBAL_MFR=0
needs_stock_global && STOCK_GLOBAL_MFR=1
# The crash dumps are only looked through by the runs that may act on them; the read-only modes go by the mark.
case "$1" in
  ""|--hot-apply|--cam-check) _cam=0; camera_crash_check && _cam=1 ;;
  *) _cam=0; [ -f "$CAM_CRASH_FILE" ] && _cam=1 ;;
esac
if [ "$_cam" = "1" ] && [ "$STOCK_GLOBAL_MFR" = "0" ]; then
  STOCK_GLOBAL_MFR=1
  STOCK_REASON="camera crash seen ($(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null | cut -d' ' -f4- | cut -c1-120))"
fi
if [ -f "$PER_APP_FILE" ] && [ "$STOCK_GLOBAL_MFR" = "0" ]; then
  STOCK_GLOBAL_MFR=1
  STOCK_REASON="per_app file"
fi
# LKM mode: no Zygisk to give apps the phone's own manufacturer back, so ro.product.manufacturer is not changed for the
# whole phone; the kernel object gives the keybox's to the apps that should read it as they start (rkpvb_lkm.sh, mfr).
if [ "$LKM_ONLY" = "1" ] && [ "$STOCK_GLOBAL_MFR" = "0" ]; then
  STOCK_GLOBAL_MFR=1
  STOCK_REASON="no Zygisk, kernel patch (LKM mode)"
fi
# The vendor prop toggle is hidden from the WebUI and forced off. Only rewrite
# the config during a boot/apply run: read-only modes (--keybox, --status,
# --list-apps, --export-log...) must not consume the old value before
# customize.sh has seen it.
CONF_NEEDS_RESET=0
if [ -f "$CONF" ] && grep -q '^SPOOF_VENDOR_MFR=1' "$CONF" 2>/dev/null; then
  CONF_NEEDS_RESET=1
fi
[ "$CONF_STOCK" != "$STOCK_GLOBAL_MFR" ] && CONF_NEEDS_RESET=1
case "$1" in
  ""|--hot-apply)
    if [ "$CONF_NEEDS_RESET" = "1" ]; then
      printf 'SPOOF_VENDOR_MFR=0\nSTOCK_GLOBAL_MFR=%s\nDEBUG_LOG=%s\n' "$STOCK_GLOBAL_MFR" "$DEBUG_LOG" > "$CONF" 2>/dev/null
      chmod 0644 "$CONF" 2>/dev/null
    fi
    if [ "$LKM_ONLY" = "1" ]; then : > "$LKM_MODE_FILE" 2>/dev/null; chmod 0644 "$LKM_MODE_FILE" 2>/dev/null; else rm -f "$LKM_MODE_FILE"; fi
    ;;
esac
SPOOF_VENDOR_MFR=0

dlog() {
  [ "$DEBUG_LOG" = "1" ] || return 0
  if [ -f "$DEBUG_LOG_FILE" ]; then
    sz=$(wc -c < "$DEBUG_LOG_FILE" 2>/dev/null || echo 0)
    [ "${sz:-0}" -gt 262144 ] && : > "$DEBUG_LOG_FILE"
  fi
  printf '[%s] [sh] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo boot)" "$*" >> "$DEBUG_LOG_FILE" 2>/dev/null
  chmod 0644 "$DEBUG_LOG_FILE" 2>/dev/null
}

[ "$CAM_CRASH_NEW" = "1" ] && dlog "camera safety net: $(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null | cut -d' ' -f4-) crashed while ro.product.manufacturer was changed ($(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null | cut -d' ' -f3)); keeping it stock from now on"

# --cam-check: run by service.sh when a crash dump appears. CAM_CRASH=1 when this phone is (now) marked.
if [ "$1" = "--cam-check" ]; then
  if [ -f "$CAM_CRASH_FILE" ]; then echo "CAM_CRASH=1"; else echo "CAM_CRASH=0"; fi
  exit 0
fi

# Read-only check: other enabled modules that set or mention the same props.
# Prints "module|file:line|sets|mentions|text"; nothing is changed.
CONFLICT_RE='ro\.product\.(vendor\.)?manufacturer(_for_attestation)?([^._a-zA-Z0-9]|$)'
scan_conflicts() {
  # First ONE grep over the files of many modules at a time (grep -l: only the names of files with a match), then
  # the line-by-line look below only at those files - usually none. A grep and a head for every script of every
  # module, as before, was most of what --status cost on phones with many modules. Forty files a time keeps the
  # argument list short on any phone. The lines printed are the same as before, in the same order.
  {
    set --
    for d in /data/adb/modules/*; do
      [ -d "$d" ] || continue
      id="${d##*/}"
      [ "$id" = "rkp_mfr_auto" ] && continue
      [ -f "$d/disable" ] && continue
      [ -f "$d/remove" ] && continue
      for f in "$d"/system.prop "$d"/*.sh "$d"/common/*.sh "$d"/common/system.prop; do
        [ -f "$f" ] || continue
        set -- "$@" "$f"
        if [ $# -ge 40 ]; then
          grep -lE "$CONFLICT_RE" "$@" 2>/dev/null
          set --
        fi
      done
    done
    [ $# -gt 0 ] && grep -lE "$CONFLICT_RE" "$@" 2>/dev/null
  } | while IFS= read -r f; do
    id="${f#/data/adb/modules/}"
    id="${id%%/*}"
    d="/data/adb/modules/$id"
    grep -nE "$CONFLICT_RE" "$f" 2>/dev/null | head -n 5 | while IFS= read -r ln; do
      num="${ln%%:*}"
      txt=$(printf '%s' "${ln#*:}" | tr -d '\r' | sed 's/^[ \t]*//' | cut -c1-120 | tr '|;' '//')
      case "$txt" in
        "#"*) continue ;;
      esac
      kind="mentions"
      case "$f" in
        *system.prop) kind="sets" ;;
      esac
      case "$txt" in
        *resetprop*|*setprop*) kind="sets" ;;
        *getprop*) continue ;;
      esac
      echo "${id}|${f#$d/}:${num}|${kind}|${txt}"
    done
  done
}

RP=""
for bin in /data/adb/ksu/bin/resetprop /data/adb/ap/bin/resetprop /data/adb/magisk/resetprop; do
  if [ -x "$bin" ]; then
    RP="$bin"
    break
  fi
done
[ -n "$RP" ] || RP=$(command -v resetprop 2>/dev/null)

parse_keybox() {
  awk '
    {
      gsub(/\r/, "")
      while (length($0) > 0) {
        if (!in_cert) {
          p = index($0, "-----BEGIN CERTIFICATE-----")
          if (p == 0) break
          $0 = substr($0, p + 27)
          in_cert = 1
          buf = ""
        } else {
          p = index($0, "-----END CERTIFICATE-----")
          if (p > 0) {
            buf = buf substr($0, 1, p - 1)
            gsub(/[ \t\n]/, "", buf)
            print buf
            $0 = substr($0, p + 25)
            in_cert = 0
            buf = ""
          } else {
            buf = buf $0
            break
          }
        }
      }
    }
  ' "$1" | {
    rkp_seen=0
    while IFS= read -r b64; do
      [ -z "$b64" ] && continue
    res=$(printf '%s\n' "$b64" | base64 -d 2>/dev/null | od -An -tx1 -v | awk '
      function hex2dec(h,    i, c, v) {
        v = 0
        for (i = 1; i <= length(h); i++) {
          c = substr(h, i, 1)
          v = v * 16 + index("0123456789abcdef", c) - 1
        }
        return v
      }
      function read_uint(ai,    n, val, k) {
        if (ai < 24) return ai
        if (ai == 24) n = 1
        else if (ai == 25) n = 2
        else if (ai == 26) n = 4
        else if (ai == 27) n = 8
        else return -1
        val = 0
        for (k = 0; k < n; k++) {
          if (pos > total) return -1
          val = val * 256 + b[pos++]
        }
        return val
      }
      function skip_cbor(    ib, mt, ai, len, k) {
        if (pos > total) return 0
        ib = b[pos++]
        mt = int(ib / 32)
        ai = ib % 32
        if (mt == 0 || mt == 1) return (read_uint(ai) >= 0)
        if (mt == 2 || mt == 3) {
          len = read_uint(ai)
          if (len < 0) return 0
          pos += len
          return (pos <= total + 1)
        }
        if (mt == 4) {
          len = read_uint(ai)
          if (len < 0) return 0
          for (k = 0; k < len; k++) if (!skip_cbor()) return 0
          return 1
        }
        if (mt == 5) {
          len = read_uint(ai)
          if (len < 0) return 0
          for (k = 0; k < len; k++) {
            if (!skip_cbor()) return 0
            if (!skip_cbor()) return 0
          }
          return 1
        }
        if (mt == 6) {
          if (read_uint(ai) < 0) return 0
          return skip_cbor()
        }
        if (mt == 7) {
          if (ai < 24) return 1
          if (ai == 24) pos += 1
          else if (ai == 25) pos += 2
          else if (ai == 26) pos += 4
          else if (ai == 27) pos += 8
          else return 0
          return (pos <= total + 1)
        }
        return 0
      }
      {
        for (i = 1; i <= NF; i++) b[++total] = hex2dec(tolower($i))
      }
      END {
        # OID 1.3.6.1.4.1.11129.2.1.30 (RKP Provisioning Information)
        split("6 10 43 6 1 4 1 214 121 2 1 30", oid, " ")
        found_rkp = 0
        for (i = 1; i <= total - 15; i++) {
          ok = 1
          for (j = 1; j <= 12; j++) {
            if (b[i + j - 1] != oid[j] + 0) { ok = 0; break }
          }
          if (!ok) continue
          found_rkp = 1
          pos = i + 12
          if (pos + 2 <= total && b[pos] == 1 && b[pos+1] == 1) pos += 3
          if (pos > total || b[pos] != 4) continue
          pos++
          if (pos > total) continue
          lb = b[pos++]
          if (lb >= 128) pos += (lb - 128)
          if (pos <= total && b[pos] == 4) {
            pos++
            lb = b[pos++]
            if (lb >= 128) pos += (lb - 128)
          }
          if (pos > total) continue
          ib = b[pos++]
          if (int(ib / 32) != 5) continue
          pairs = read_uint(ib % 32)
          if (pairs < 0) continue
          # map[3] is the manufacturer; map[8] (optional) the Verified Boot state KeyMint reported when this key was
          # provisioned, as signed by the RKP server ("green", "yellow", "orange", "red"). Both are read in one pass.
          mfr = ""; vb = ""
          for (p = 0; p < pairs; p++) {
            if (pos > total) break
            kib = b[pos++]
            kmt = int(kib / 32)
            kai = kib % 32
            if (kmt == 0) {
              key = read_uint(kai)
              if (key == 3 || key == 8) {
                if (pos > total) break
                vib = b[pos++]
                if (int(vib / 32) == 3) {
                  vlen = read_uint(vib % 32)
                  if (vlen < 0 || pos + vlen - 1 > total) break
                  out = ""
                  for (c = 0; c < vlen; c++) out = out sprintf("%c", b[pos + c])
                  pos += vlen
                  if (key == 3) mfr = out; else vb = out
                } else {
                  pos--
                  if (!skip_cbor()) break
                }
              } else {
                if (!skip_cbor()) break
              }
            } else {
              pos--
              if (!skip_cbor()) break
              if (!skip_cbor()) break
            }
          }
          if (mfr != "") {
            print "RKP:" mfr
            if (vb != "") print "VB:" vb
            exit 0
          }
        }
        if (found_rkp) print "RKP:"
      }
    ')
      case "$res" in
        RKP:*)
          m="${res#RKP:}"
          if [ -n "$m" ]; then
            printf 'RKP:%s\n' "$m"
            exit 0
          fi
          rkp_seen=1
          ;;
      esac
    done
    # No certificate carried a manufacturer: report the RKP extension once.
    if [ "$rkp_seen" = "1" ]; then
      printf 'RKP:\n'
    fi
    exit 0
  }
}

# ---------------------------------------------------------------------------
# Keystore provider detection and keybox discovery
#
# Supported providers and where they keep the active keybox:
#   Oh My Keymint    id=oh_my_keymint  /data/misc/keystore/omk/keybox.xml
#   TrickyStore      id=tricky_store   /data/adb/tricky_store/keybox.xml
#   TrickyStore OSS  id=tricky_store   /data/adb/tricky_store/keybox.xml (+ [file.xml] in target.txt)
#   TEESimulator-RS  id=tricky_store   /data/adb/tricky_store/keybox.xml (+ [file.xml] in target.txt)
#   TEESimulator     id=teesim         /data/adb/teesim/<keybox from config.json profiles>
#   Unknown / legacy                   /data/adb/TEESimulator/keybox.xml, /data/adb/omk/keybox.xml
#
# A keybox that merely exists on disk must not win over the keybox of the module
# that is actually enabled: a leftover Oh My Keymint keybox on a device that now
# runs TrickyStore used to be parsed first. Enabled modules are therefore
# scanned before disabled ones, and only then legacy paths are tried.
# ---------------------------------------------------------------------------

KB=""
KB_OWNER=""
IS_RKP=0
MFR=""
RKP_VB=""      # map[8] of the chosen keybox: the boot state its RKP certificate was provisioned with (Duck Detector reads it)
CHOSEN=0
RKP_MFRS=""
WARNINGS=""
KS_ENTRIES=""
KS_MODULES=""
KS_ENABLED_COUNT=0
KS_PRIMARY=""
TEESIM_MFR_OVERRIDE=""
SEEN_FILE="$RKP_STATE/seen.$$"
TMP_PROP=""
ADDON_ZIP=""
SU_RC=""
SU_PART=""
: > "$SEEN_FILE" 2>/dev/null
trap 'rc=$?; rm -f "$SEEN_FILE" "$TMP_PROP" "$ADDON_ZIP" "${ADDON_ZIP:+$ADDON_ZIP.json}" "${ADDON_ZIP:+$ADDON_ZIP.part}" "$SU_RC" "$SU_PART" 2>/dev/null; exit $rc' 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

warn() {
  case ";$WARNINGS;" in
    *";$1;"*) ;;
    *) WARNINGS="${WARNINGS:+$WARNINGS;}$1" ;;
  esac
}

valid_mfr() {
  [ -n "$1" ] || return 1
  [ "${#1}" -le 48 ] || return 1
  printf '%s' "$1" | grep -q '[^A-Za-z0-9._ -]' && return 1
  return 0
}

# Manufacturer that Oh My Keymint expects for attestation IDs. OMK validates the
# IDs requested by keystore2 (taken from ro.product.*_for_attestation) against
# config.toml [device], so this value must follow OMK instead of the keybox.
omk_attest_manufacturer() {
  cfg=""
  for p in /data/misc/keystore/omk/config.toml /data/adb/omk/config.toml; do
    if [ -f "$p" ]; then
      cfg="$p"
      break
    fi
  done
  [ -n "$cfg" ] || return 1
  awk '
    { sub(/\r$/, "") }
    /^[ \t]*\[[ \t]*device[ \t]*\][ \t]*(#.*)?$/ { d = 1; next }
    /^[ \t]*\[/ { d = 0 }
    d && /^[ \t]*manufacturer[ \t]*=/ {
      v = $0
      sub(/^[^=]*=[ \t]*/, "", v)
      q = substr(v, 1, 1)
      if (q == "\"" || q == "\047") {
        v = substr(v, 2)
        e = index(v, q)
        if (e > 0) v = substr(v, 1, e - 1)
      } else {
        sub(/[ \t]*#.*$/, "", v)
        sub(/[ \t]+$/, "", v)
      }
      print v
      exit
    }
  ' "$cfg" 2>/dev/null
}

# Variant of the shared tricky_store id (TrickyStore, OSS, TEESimulator-RS).
ks_tricky_variant() {
  d="$1"
  nm="$2"
  if [ -f "$d/libTrickyStoreOSS.so" ]; then
    echo "TrickyStoreOSS"
    return
  fi
  if [ -f "$d/libcertgen.so" ] || [ -f "$d/supervisor" ]; then
    echo "TEESimulatorRS"
    return
  fi
  case "$nm" in
    *Tricky*Store*OSS*|*TrickyStore*OSS*) echo "TrickyStoreOSS"; return ;;
    *TEESimulator*RS*|*TEESimulator-RS*) echo "TEESimulatorRS"; return ;;
    *TEESimulator*|*TEESim*) echo "TEESimulator"; return ;;
  esac
  echo "TrickyStore"
}

# name= line of a module.prop into $KS_NM: the raw text after the first "=" of the first such line, exactly what the
# grep | head | cut it replaces gave. Built-ins only, no subshell: scan_ks_dirs asks this for EVERY installed module,
# and this script runs in post-fs-data, where the boot waits for it. Three processes per module added up on phones
# with many modules.
ks_namev() {
  KS_NM=""
  [ -f "$1" ] || return 0
  { while IFS= read -r _kl || [ -n "$_kl" ]; do
      case "$_kl" in [Nn][Aa][Mm][Ee]=*) KS_NM=${_kl#*=}; return 0 ;; esac
    done < "$1"; } 2>/dev/null
  return 0
}

# Which keystore provider a module folder is, into $KS_LABEL (empty: none). Own variable names (_kd, _kid): it runs in
# the caller's shell, not in a $(...) subshell.
ks_labelv() {
  _kd="$1"
  _kid="${_kd##*/}"
  ks_namev "$_kd/module.prop"
  # Known module ids are authoritative.
  case "$_kid" in
    rkp_mfr_auto|omk_control) KS_LABEL=""; return ;;
    oh_my_keymint) KS_LABEL="OhMyKeymint"; return ;;
    teesim) KS_LABEL="TEESimulator"; return ;;
    tricky_store) KS_LABEL=$(ks_tricky_variant "$_kd" "$KS_NM"); return ;;
  esac
  # Forks with a custom id need a provider-specific file or an exact name.
  # Deliberately no bare "*OSS*" match: HMA-OSS Zygisk and other consumer
  # modules used to be mistaken for TrickyStore OSS and could win the keybox
  # selection over the keystore module that is actually installed.
  [ -f "$_kd/libTrickyStoreOSS.so" ] && { KS_LABEL="TrickyStoreOSS"; return; }
  if [ -f "$_kd/libcertgen.so" ] || [ -f "$_kd/supervisor" ]; then
    KS_LABEL="TEESimulatorRS"
    return
  fi
  [ -f "$_kd/libTrickyStore.so" ] && { KS_LABEL="TrickyStore"; return; }
  case "$KS_NM" in
    *Tricky*Store*OSS*|*TrickyStore*OSS*) KS_LABEL="TrickyStoreOSS"; return ;;
    *TEESimulator*RS*|*TEESimulator-RS*) KS_LABEL="TEESimulatorRS"; return ;;
    *TEESimulator*|*TEESim*) KS_LABEL="TEESimulator"; return ;;
    *Tricky*Store*|*TrickyStore*) KS_LABEL="TrickyStore"; return ;;
    *Oh*Keymint*|*OhMyKeymint*) KS_LABEL="OhMyKeymint"; return ;;
  esac
  KS_LABEL=""
}
ks_label_from_dir() {
  ks_labelv "$1"
  echo "$KS_LABEL"
}

ks_display_name() {
  fam="$1"
  d="$2"
  prop="$d/module.prop"
  nm=""
  au=""
  uj=""
  ver=""
  if [ -f "$prop" ]; then
    ver=$(grep -iE '^version=' "$prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r')
    nm=$(grep -iE '^name=' "$prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r|;' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    au=$(grep -iE '^author=' "$prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r|;' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    uj=$(grep -iE '^updateJson=' "$prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  fi
  [ -n "$nm" ] || nm="$fam"

  # Extract GitHub owner from updateJson if present
  owner=""
  case "$uj" in
    *raw.githubusercontent.com/*)
      owner=$(printf '%s' "$uj" | sed -n 's|.*raw\.githubusercontent\.com/\([^/]*\)/.*|\1|p')
      ;;
    *github.com/*)
      owner=$(printf '%s' "$uj" | sed -n 's|.*github\.com/\([^/]*\)/.*|\1|p')
      ;;
  esac

  # An unmodified Canary build of upstream (version "...-Canary", such as the daily OhMyKeymint Canary): only its version
  # and update link differ, so it is credited to upstream's author (module.prop's author), not to the account whose
  # update link it carries.
  canary=0
  case "$ver" in *-[Cc]anary) canary=1 ;; esac

  # Check if owner or trailing author differs from canonical upstream
  tag=""
  if [ -n "$owner" ]; then
    ol=$(printf '%s' "$owner" | tr 'A-Z' 'a-z')
    is_up=0
    case "$fam:$ol" in
      OhMyKeymint:qwq233|OhMyKeymint:clef-j|OhMyKeymint:jamesclef|OhMyKeymint:ohmykeymint) is_up=1 ;;
      TrickyStore:5ec1cff|TrickyStore:avmm) is_up=1 ;;
      TrickyStoreOSS:beakthoven|TrickyStoreOSS:trickystoreoss|TrickyStoreOSS:5ec1cff) is_up=1 ;;
      TEESimulator:jingmatrix) is_up=1 ;;
      TEESimulatorRS:enginex0|TEESimulatorRS:jingmatrix|TEESimulatorRS:teesimulator|TEESimulatorRS:engstk) is_up=1 ;;
    esac
    [ "$is_up" = "0" ] && [ "$canary" = "0" ] && tag="$owner"
  fi

  if [ -z "$tag" ] && [ -n "$au" ]; then
    # If author is comma/slash-separated (e.g. "James Clef,ITxiao6666"), check the last entry
    last_au=$(printf '%s' "$au" | awk -F'[,/&]' '{s=$NF; gsub(/^[ \t]+|[ \t]+$/, "", s); print s}')
    al=$(printf '%s' "$last_au" | tr 'A-Z' 'a-z')
    is_up=0
    case "$fam:$al" in
      OhMyKeymint:"james clef"|OhMyKeymint:jamesclef|OhMyKeymint:clef-j|OhMyKeymint:qwq233) is_up=1 ;;
      TrickyStore:5ec1cff|TrickyStore:avmm) is_up=1 ;;
      TrickyStoreOSS:beakthoven|TrickyStoreOSS:5ec1cff|TrickyStoreOSS:"beakthoven & 5ec1cff") is_up=1 ;;
      TEESimulator:jingmatrix) is_up=1 ;;
      TEESimulatorRS:enginex0|TEESimulatorRS:jingmatrix|TEESimulatorRS:engstk) is_up=1 ;;
    esac
    # a fork credits its own author; a Canary build of upstream credits upstream's
    if [ -n "$last_au" ] && { [ "$is_up" = "0" ] || [ "$canary" = "1" ]; }; then tag="$last_au"; fi
  fi

  if [ -n "$tag" ]; then
    nml=$(printf '%s' "$nm" | tr 'A-Z' 'a-z')
    tgl=$(printf '%s' "$tag" | tr 'A-Z' 'a-z')
    case "$nml" in
      *"$tgl"*) echo "$nm" ;;
      *) echo "$nm ($tag)" ;;
    esac
  else
    echo "$nm"
  fi
}

scan_ks_dirs() {
  seen_ids=""
  for base in /data/adb/modules /data/adb/modules_update; do
    [ -d "$base" ] || continue
    for d in "$base"/*; do
      [ -d "$d" ] || continue
      id="${d##*/}"
      case ";$seen_ids;" in
        *";$id;"*) continue ;;
      esac
      ks_labelv "$d"; label=$KS_LABEL
      [ -n "$label" ] || continue
      seen_ids="$seen_ids;$id"
      disp=$(ks_display_name "$label" "$d")
      en=1
      if [ -f "$d/disable" ] || [ -f "$d/remove" ]; then en=0; fi
      case "$label" in
        TEESimulator|TEESimulatorRS|TrickyStore|TrickyStoreOSS) w=5 ;;
        OhMyKeymint) w=4 ;;
        *) w=3 ;;
      esac
      # entry layout: weight|family|enabled|module_dir
      KS_ENTRIES="$KS_ENTRIES ${w}|${label}|${en}|${d}"
      if [ "$en" = "1" ]; then
        KS_ENABLED_COUNT=$((KS_ENABLED_COUNT + 1))
        KS_MODULES="${KS_MODULES}${disp}|${id}|enabled;"
      else
        KS_MODULES="${KS_MODULES}${disp}|${id}|disabled;"
      fi
    done
  done
}

# Read every value of a JSON string key ("keybox", "manufacturer", ...) without jq.
teesim_json_values() {
  awk -v key="$1" '
    {
      line = $0
      pat = "\"" key "\"[ \t]*:[ \t]*\"[^\"]*\""
      while (match(line, pat) > 0) {
        s = substr(line, RSTART, RLENGTH)
        sub(/.*:[ \t]*"/, "", s)
        sub(/"$/, "", s)
        print s
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' "$2" 2>/dev/null
}

add_mfr_variant() {
  m="$1"
  case ";$RKP_MFRS;" in
    *";$m;"*) ;;
    *) RKP_MFRS="${RKP_MFRS:+$RKP_MFRS;}$m" ;;
  esac
  dlog "keybox: RKP map[3]=$m from $2"
}

try_keybox() {
  f="$1"
  owner="$2"
  choose="${3:-1}"
  [ -n "$f" ] || return 0
  [ -f "$f" ] || return 0
  if [ -f "$SEEN_FILE" ] && grep -Fxq "$f" "$SEEN_FILE" 2>/dev/null; then
    return 0
  fi
  printf '%s\n' "$f" >> "$SEEN_FILE" 2>/dev/null
  out=$(parse_keybox "$f")
  case "$out" in
    RKP:*)
      # first line RKP:<map[3]>, then VB:<map[8]> when the certificate has one
      m=$(printf '%s\n' "$out" | sed -n '1s/^RKP://p' | tr -d '\r\n\t' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      vb=$(printf '%s\n' "$out" | sed -n 's/^VB://p' | head -n 1 | tr -d '\r\n\t' | tr 'A-Z' 'a-z')
      case "$vb" in ''|*[!a-z]*) vb="" ;; esac
      [ "${#vb}" -le 16 ] || vb=""
      if [ -n "$m" ] && ! valid_mfr "$m"; then
        warn bad_mfr
        dlog "keybox: rejected unsafe map[3] value in $f"
        m=""
      fi
      [ -n "$m" ] && add_mfr_variant "$m" "$f"
      [ -n "$m" ] && [ -n "$vb" ] && dlog "keybox: RKP map[8] vb_state=$vb from $f"
      if [ "$choose" = "1" ] && [ "$CHOSEN" = "0" ]; then
        if [ -n "$m" ]; then
          KB="$f"; KB_OWNER="$owner"; MFR="$m"; IS_RKP=1; CHOSEN=1; RKP_VB="$vb"
        elif [ -z "$KB" ]; then
          KB="$f"; KB_OWNER="$owner"; IS_RKP=1
        fi
      fi
      ;;
    *)
      if [ "$choose" = "1" ] && [ "$CHOSEN" = "0" ] && [ -z "$KB" ]; then
        KB="$f"; KB_OWNER="$owner"; IS_RKP=0
      fi
      ;;
  esac
}

discover_module_keyboxes() {
  fam="$1"
  owner_disp="$2"
  choose="${3:-1}"
  case "$fam" in
    TEESimulator)
      cfg="/data/adb/teesim/config.json"
      if [ -f "$cfg" ]; then
        while IFS= read -r alt; do
          [ -n "$alt" ] || continue
          case "$alt" in
            /*) try_keybox "$alt" "$owner_disp" "$choose" ;;
            *)  try_keybox "/data/adb/teesim/$alt" "$owner_disp" "$choose" ;;
          esac
        done <<EOF
$(teesim_json_values keybox "$cfg")
EOF
        while IFS= read -r mfr; do
          [ -n "$mfr" ] || continue
          TEESIM_MFR_OVERRIDE="${TEESIM_MFR_OVERRIDE:+$TEESIM_MFR_OVERRIDE;}$mfr"
        done <<EOF
$(teesim_json_values manufacturer "$cfg")
EOF
      fi
      try_keybox "/data/adb/teesim/keybox.xml" "$owner_disp" "$choose"
      ;;
    TrickyStore|TrickyStoreOSS|TEESimulatorRS)
      try_keybox "/data/adb/tricky_store/keybox.xml" "$owner_disp" "$choose"
      if [ -f /data/adb/tricky_store/target.txt ]; then
        while IFS= read -r alt; do
          [ -n "$alt" ] || continue
          case "$alt" in
            /*) try_keybox "$alt" "$owner_disp" "$choose" ;;
            *)  try_keybox "/data/adb/tricky_store/$alt" "$owner_disp" "$choose" ;;
          esac
        done <<EOF
$(awk -F'[][]' '/^[ \t]*\[[^]]+\.xml\][ \t]*$/ {print $2}' /data/adb/tricky_store/target.txt 2>/dev/null)
EOF
      fi
      for alt in /data/adb/tricky_store/*.xml; do
        [ -f "$alt" ] && try_keybox "$alt" "$owner_disp" "$choose"
      done
      ;;
    OhMyKeymint)
      try_keybox "/data/misc/keystore/omk/keybox.xml" "$owner_disp" "$choose"
      try_keybox "/data/adb/omk/keybox.xml" "$owner_disp" "$choose"
      try_keybox "/data/misc/keystore/omk/keybox_strongbox.xml" "$owner_disp" "$choose"
      try_keybox "/data/adb/omk/keybox_strongbox.xml" "$owner_disp" "$choose"
      ;;
  esac
}

scan_ks_dirs

# The highest-priority enabled module is authoritative: only its keyboxes may be
# applied. Keyboxes of any other enabled module are parsed for conflict reporting
# but never override the active module. Disabled modules contribute nothing.
for weight in 5 4 3; do
  for entry in $KS_ENTRIES; do
    e_w="${entry%%\|*}"
    e_rest="${entry#*\|}"
    [ "$e_w" = "$weight" ] || continue
    e_label="${e_rest%%\|*}"
    e_rest="${e_rest#*\|}"
    e_en="${e_rest%%\|*}"
    e_dir="${e_rest#*\|}"
    [ "$e_en" = "1" ] || continue
    e_disp=$(ks_display_name "$e_label" "$e_dir")
    if [ -z "$KS_PRIMARY" ]; then
      KS_PRIMARY="$e_disp"
      discover_module_keyboxes "$e_label" "$e_disp" 1
    else
      discover_module_keyboxes "$e_label" "$e_disp" 0
    fi
  done
done

# Nothing recognisable installed: keep supporting unknown forks by path only.
if [ -z "$KS_ENTRIES" ]; then
  warn unknown_setup
  for f in /data/adb/teesim/keybox.xml /data/adb/tricky_store/keybox.xml \
           /data/adb/TEESimulator/keybox.xml /data/adb/omk/keybox.xml \
           /data/misc/keystore/omk/keybox.xml; do
    try_keybox "$f" "Unknown"
  done
fi

[ "$KS_ENABLED_COUNT" -gt 1 ] && warn multi_module
[ -n "$KS_ENTRIES" ] && [ "$KS_ENABLED_COUNT" -eq 0 ] && warn module_disabled

case "$RKP_MFRS" in
  *";"*) warn mfr_conflict ;;
esac

if [ -n "$TEESIM_MFR_OVERRIDE" ] && [ -n "$MFR" ]; then
  case ";$TEESIM_MFR_OVERRIDE;" in
    *";$MFR;"*) ;;
    *) warn teesim_mfr_override ;;
  esac
fi

# The keybox manufacturer drives the global prop, but Oh My Keymint validates
# attestation IDs against its own config.toml. Sending the keybox manufacturer
# there makes keygen fail with CANNOT_ATTEST_IDS and breaks Play Integrity, so
# the attestation ID property follows OMK's configured identity instead.
ATTEST_MFR="$MFR"
if [ -n "$MFR" ]; then
  case "$KB_OWNER" in
    "Oh My Keymint"*|"OhMyKeymint"*)
      OMK_ATTEST_MFR=$(omk_attest_manufacturer)
      if [ -n "$OMK_ATTEST_MFR" ]; then
        if valid_mfr "$OMK_ATTEST_MFR"; then
          ATTEST_MFR="$OMK_ATTEST_MFR"
          dlog "omk: attestation ID manufacturer=$OMK_ATTEST_MFR from config.toml (keybox map[3]=$MFR)"
        else
          dlog "omk: rejected unsafe manufacturer in config.toml"
        fi
      fi
      ;;
  esac
fi
[ -n "$ATTEST_MFR" ] || ATTEST_MFR="$MFR"

detect_apps() {
  PKGS=$(pm list packages 2>/dev/null | sed 's/^package://')
  [ -z "$PKGS" ] && return
  # Reuse the same package list in detect_pixel_camera instead of calling pm twice.
  PKGS_CACHE="$PKGS"

  FOUND=""
  # Only Duck Detector is hardcoded as a spoof detector for now. To re-add a detector to the WebUI's detected-apps
  # list, put its "pkg|Label" back in the for-list below (and uncomment the matching line in zygisk
  # kDetectorPackages). Key Attestation is NOT a detector: it is an attestation verifier handled in zygisk
  # kStockIdentityPackages (kept on the real manufacturer, issue #25), so it is not listed here.
  #   "icu.nullptr.nativetest|Native Detector"
  #   "com.reveny.nativecheck|Native Detector (Reveny)"
  #   "io.github.vvb2060.mahoshojo|Momo"
  #   "com.byxiaorun.detector|Ruru"
  #   "io.github.huskydg.memorydetector|Memory Detector"
  #   "com.zhenxi.hunter|Hunter"
  for entry in \
    "com.eltavine.duckdetector|Duck Detector"
  do
    pkg="${entry%%\|*}"
    label="${entry#*\|}"
    if printf '%s\n' "$PKGS" | grep -qx "$pkg"; then
      if [ -n "$FOUND" ]; then
        FOUND="${FOUND};${label}|${pkg}"
      else
        FOUND="${label}|${pkg}"
      fi
    fi
  done

  echo "DETECTED_APPS=$FOUND"
  detect_pixel_camera
  if [ -s "$CAM_AUTO_FILE" ]; then
    echo "PIXEL_CAM=1"
    echo "PIXEL_CAM_REASON=$PIXEL_CAM_REASON"
  else
    echo "PIXEL_CAM=0"
  fi
}

update_module_desc() {
  [ -f "$MODPROP" ] || return
  NEED_REBOOT=0
  [ -f "$REBOOT_FLAG" ] && NEED_REBOOT=1
  if [ "$DEBUG_LOG" = "1" ]; then
    BDBG=$(read_boot_val "$BOOT_DBG_FILE")
    [ "$BDBG" = "0" ] && NEED_REBOOT=1
  fi
  # Which variant gives apps the manufacturer, the same rule as the WebUI's Mode line (modeInfo in index.html): the
  # kernel object (LKM) when it is loaded and its manufacturer path is on for the zygote running now, Zygisk otherwise.
  # With both, Zygisk still serves the apps the kernel cannot (rkpvb_lkm.sh writes "on|off <why> <kernel> <zygisk>").
  # The object loads late (service.sh), so rkpvb_lkm.sh refreshes this line (--refresh-desc) when that path changes.
  VARIANT="Zygisk"
  if [ "$LKM_ONLY" = "1" ]; then
    VARIANT="LKM"
  elif grep -q '^rkpvb ' "${RKPVB_TEST_PROC_MODULES:-/proc/modules}" 2>/dev/null; then
    _vs=""; _vz=0
    [ -f "$RKP_STATE/mfr_state" ] && read -r _vs _vr _vk _vz < "$RKP_STATE/mfr_state"
    _vzp=$(pidof zygote64 2>/dev/null); _vzp=${RKPVB_TEST_ZYGOTE:-${_vzp%% *}}
    if [ "$_vs" = on ] && [ "$(sed -n '1s/^zp=//p' "$RKP_STATE/mfr_kmap" 2>/dev/null)" = "$_vzp" ]; then
      case "${_vz:-0}" in ''|0|*[!0-9]*) VARIANT="LKM" ;; *) VARIANT="LKM + Zygisk" ;; esac
    fi
  fi
  # the label on the card: the variant, then the Zygisk in use (or idle when the kernel does it all)
  ENGINE_SHOW="$VARIANT"
  case "$VARIANT" in
    Zygisk|"LKM + Zygisk") [ -n "$ZYGISK_BACKEND" ] && ENGINE_SHOW="$VARIANT · $ZYGISK_BACKEND" ;;
    LKM) [ -n "$ZYGISK_BACKEND" ] && ENGINE_SHOW="LKM · $ZYGISK_BACKEND idle" ;;
  esac
  OWNER_STR=""
  if [ -n "$KB_OWNER" ]; then
    OWNER_STR=" | ${KB_OWNER}"
  elif [ -n "$KS_PRIMARY" ]; then
    OWNER_STR=" | ${KS_PRIMARY}"
  fi
  if [ -z "$ENGINE" ]; then
    DESC="❌ Error: Zygisk missing — install ReZygisk, Zygisk Next, BreZygisk, or Magisk Zygisk"
  elif [ -z "$KB" ]; then
    DESC="❌ Error: No keybox found (${ENGINE_SHOW}${OWNER_STR}) — waiting for keybox.xml"
  elif [ "$IS_RKP" -eq 1 ] && [ -z "$MFR" ]; then
    DESC="❌ Error: RKP keybox has no valid manufacturer (${ENGINE_SHOW}${OWNER_STR})"
  elif [ "$IS_RKP" -eq 1 ] && [ -z "$RP" ]; then
    DESC="❌ Error: resetprop not found (${ENGINE_SHOW}${OWNER_STR})"
  elif [ "$NEED_REBOOT" = "1" ]; then
    if [ "$IS_RKP" -eq 0 ]; then
      DESC="🔁 Needs reboot — Standby, non-RKP keybox (${ENGINE_SHOW}${OWNER_STR})"
    else
      DESC="🔁 Needs reboot — ${ENGINE_SHOW} | RKP: ${MFR}${OWNER_STR}"
    fi
  elif [ "$IS_RKP" -eq 0 ]; then
    IDLE_IDX=$(read_boot_val "$IDLE_IDX_FILE")
    if [ -z "$IDLE_IDX" ]; then
      SEED=$(( $(date '+%s' 2>/dev/null || echo 0) + $$ ))
      IDLE_IDX=$((SEED % 4))
      write_boot_val "$IDLE_IDX_FILE" "$IDLE_IDX"
    fi
    case "$IDLE_IDX" in
      1) DESC="☕ Idle — Standard keybox, taking a break (${ENGINE_SHOW}${OWNER_STR})" ;;
      2) DESC="🛡️ All good — Non-RKP keybox, no spoofing needed (${ENGINE_SHOW}${OWNER_STR})" ;;
      3) DESC="🌙 Resting — Non-RKP keybox, nothing to spoof (${ENGINE_SHOW}${OWNER_STR})" ;;
      *) DESC="💤 Standby — Non-RKP keybox, nothing to spoof (${ENGINE_SHOW}${OWNER_STR})" ;;
    esac
  else
    # Already matched: the keybox's manufacturer already is the phone's own, so nothing is spoofed. Read the phone's real
    # manufacturer from the vendor partition (not spoofed), then the saved value, and compare it with the keybox, ignoring case.
    _realm=$(getprop ro.product.vendor.manufacturer 2>/dev/null); [ -n "$_realm" ] || _realm=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null | tr -d '\r')
    if [ -n "$_realm" ] && [ "$(printf '%s' "$_realm" | tr 'A-Z' 'a-z')" = "$(printf '%s' "$MFR" | tr 'A-Z' 'a-z')" ]; then
      DESC="✅ Already matched — ${ENGINE_SHOW} | keybox: ${MFR}, no spoofing needed${OWNER_STR}"
    else
      # the camera note only where it applies: a Pixel or Pixel-based ROM with the real Pixel Camera (list not empty)
      CAM_NOTE=""; [ -s "$CAM_AUTO_FILE" ] && CAM_NOTE=" (Pixel Camera excluded)"
      # and a word on the phones where ro.product.manufacturer is left stock, so a screenshot of the card tells
      [ "$STOCK_GLOBAL_MFR" = "1" ] && CAM_NOTE="$CAM_NOTE (system manufacturer stock)"
      DESC="✅ Active — ${ENGINE_SHOW} | RKP: ${MFR}${OWNER_STR}${CAM_NOTE}"
    fi
  fi
  # A newer release the WebUI found when the user checked (one line, written by the WebUI, removed by every install)
  UPD_NOTE=$(head -n 1 "$UPD_NOTE_FILE" 2>/dev/null | tr -d '\r')
  [ -n "$UPD_NOTE" ] && DESC="$DESC · $UPD_NOTE"
  TMP_PROP="${MODPROP}.$$.tmp"
  if awk -v d="$DESC" 'BEGIN{done=0} /^description=/{print "description=" d; done=1; next} {print} END{if(!done) print "description=" d}' "$MODPROP" > "$TMP_PROP" 2>/dev/null; then
    cmp -s "$TMP_PROP" "$MODPROP" || mv "$TMP_PROP" "$MODPROP"
  fi
  rm -f "$TMP_PROP" 2>/dev/null
  TMP_PROP=""
}

detect_pkg_tool() {
  if command -v pm >/dev/null 2>&1; then
    echo "pm"
  elif [ -x /system/bin/pm ]; then
    echo "/system/bin/pm"
  elif command -v cmd >/dev/null 2>&1; then
    echo "cmd"
  elif [ -x /system/bin/cmd ]; then
    echo "/system/bin/cmd"
  else
    echo "none"
  fi
}

list_packages_raw() {
  tool="$1"
  shift
  case "$tool" in
    pm) pm list packages "$@" 2>/dev/null ;;
    /system/bin/pm) /system/bin/pm list packages "$@" 2>/dev/null ;;
    cmd) cmd package list packages "$@" 2>/dev/null ;;
    /system/bin/cmd) /system/bin/cmd package list packages "$@" 2>/dev/null ;;
  esac
}

# Pixel Camera only. GCam ports and OEM cameras are left alone.
# Fix is applied only when the real Pixel Camera package is installed AND
# the phone is a real Google Pixel or the ROM is Pixel based.
PIXEL_CAM_PKG="com.google.android.GoogleCamera"
PIXEL_CAM_SVC="com.google.android.apps.camera.services"
PIXEL_ROM_PROPS='^\[(ro|net|org)\.(pixelos|pixelexperience|pixel|evolution|evolutionx|elixir|derp|derpfest|infinity|ppui|pixelplusui|yaap|afterlife|pixelextended|blaze|voltage|statix)[._]'
PIXEL_CAM_REASON=""

is_real_pixel() {
  for p in ro.product.system.manufacturer ro.product.odm.manufacturer ro.product.brand ro.product.system.brand; do
    v=$(getprop "$p" 2>/dev/null | tr 'A-Z' 'a-z')
    [ "$v" = "google" ] && return 0
  done
  r=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null | tr 'A-Z' 'a-z')
  [ "$r" = "google" ] && return 0
  return 1
}

is_pixel_rom() {
  feats=""
  if command -v pm >/dev/null 2>&1; then
    feats=$(pm list features 2>/dev/null)
  elif [ -x /system/bin/pm ]; then
    feats=$(/system/bin/pm list features 2>/dev/null)
  fi
  printf '%s\n' "$feats" | grep -qE 'com\.google\.android\.feature\.PIXEL(_[0-9]{4})?_EXPERIENCE' && return 0
  grep -qsE 'com\.google\.android\.feature\.PIXEL(_[0-9]{4})?_EXPERIENCE' \
    /product/etc/sysconfig/*.xml /system/etc/sysconfig/*.xml /system_ext/etc/sysconfig/*.xml 2>/dev/null && return 0
  # Known Pixel based ROMs by their own props (PixelOS, Pixel Experience,
  # Evolution X, Project Elixir, DerpFest, Infinity-X, PixelPlusUI, YAAP,
  # AfterLife, Pixel Extended, Project Blaze, Voltage, Statix ...)
  getprop 2>/dev/null | grep -qiE "$PIXEL_ROM_PROPS" && return 0
  # Pixel Camera baked into the ROM itself (not sideloaded) = Pixel based ROM
  # (-s still lists it after a Play Store update)
  pm list packages -s 2>/dev/null | grep -qx "package:$PIXEL_CAM_PKG" && return 0
  return 1
}

detect_pixel_camera() {
  PKGS_ALL="$PKGS_CACHE"
  if [ -z "$PKGS_ALL" ]; then
    PKGS_ALL=$(pm list packages 2>/dev/null | sed 's/^package://')
  fi
  # PackageManager not ready yet (early boot): keep the previous result
  [ -z "$PKGS_ALL" ] && return 0

  PIXEL_CAM_REASON=""
  OUT=""
  if printf '%s\n' "$PKGS_ALL" | grep -qx "$PIXEL_CAM_PKG"; then
    if is_real_pixel; then
      PIXEL_CAM_REASON="pixel"
    elif is_pixel_rom; then
      PIXEL_CAM_REASON="pixel_rom"
    fi
    if [ -n "$PIXEL_CAM_REASON" ]; then
      OUT="$PIXEL_CAM_PKG
"
      printf '%s\n' "$PKGS_ALL" | grep -qx "$PIXEL_CAM_SVC" && OUT="${OUT}${PIXEL_CAM_SVC}
"
      dlog "pixel-cam: detected ($PIXEL_CAM_REASON), fix applied"
    else
      dlog "pixel-cam: $PIXEL_CAM_PKG installed but not a Pixel / Pixel based ROM, skipped"
    fi
  fi

  printf '%s' "$OUT" > "${CAM_AUTO_FILE}.$$.tmp" 2>/dev/null
  mv "${CAM_AUTO_FILE}.$$.tmp" "$CAM_AUTO_FILE" 2>/dev/null || rm -f "${CAM_AUTO_FILE}.$$.tmp" 2>/dev/null
  chmod 0644 "$CAM_AUTO_FILE" 2>/dev/null
}

if [ "$1" = "--scan-cams" ]; then
  detect_pixel_camera
  exit 0
fi

emit_diag_log() {
    echo "=== RKP Manufacturer Auto-Match Diagnostic Log ==="
    echo "Generated: $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)"
    if [ -f "$MODPROP" ]; then
      grep -E '^(id|name|version|versionCode)=' "$MODPROP" 2>/dev/null
    fi
    echo "Android: $(getprop ro.build.version.release 2>/dev/null) (SDK $(getprop ro.build.version.sdk 2>/dev/null))"
    echo "Device: $(getprop ro.product.brand 2>/dev/null) / $(getprop ro.product.model 2>/dev/null) / $(getprop ro.product.device 2>/dev/null)"
    echo "ABI: $(getprop ro.product.cpu.abi 2>/dev/null)"
    echo ""
    echo "=== Status ==="
    echo "ZYGISK_BACKEND=${ZYGISK_BACKEND:-missing}"
    echo "KEYSTORE_MODULE=${KB_OWNER:-${KS_PRIMARY:-none}}"
    echo "KEYSTORE_MODULES=${KS_MODULES:-none}"
    echo "KEYBOX_PATH=${KB:-none}"
    echo "IS_RKP=$IS_RKP"
    echo "RKP_MFR=${MFR:-none}"
    echo "RKP_VB=${RKP_VB:-none}"
    echo "ATTEST_MFR=${ATTEST_MFR:-none}"
    echo "RKP_MFRS=${RKP_MFRS:-none}"
    echo "WARNINGS=${WARNINGS:-none}"
    echo "REAL_MFR=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null)"
    echo "CUR_MFR=$(getprop ro.product.manufacturer 2>/dev/null)"
    echo "CUR_SYSTEM_MFR=$(getprop ro.product.system.manufacturer 2>/dev/null)"
    echo "CUR_VENDOR_MFR=$(getprop ro.product.vendor.manufacturer 2>/dev/null)"
    echo "CUR_ODM_MFR=$(getprop ro.product.odm.manufacturer 2>/dev/null)"
    echo "CUR_PRODUCT_MFR=$(getprop ro.product.product.manufacturer 2>/dev/null)"
    echo "CUR_ATTEST_MFR=$(getprop ro.product.manufacturer_for_attestation 2>/dev/null)"
    echo "CUR_BRAND=$(getprop ro.product.brand 2>/dev/null)"
    echo "CUR_FINGERPRINT=$(getprop ro.build.fingerprint 2>/dev/null)"
    echo "SPOOF_VENDOR_MFR=$SPOOF_VENDOR_MFR"
    echo "STOCK_GLOBAL_MFR=$STOCK_GLOBAL_MFR"
    echo "STOCK_REASON=$STOCK_REASON"
    echo "CAM_CRASH=$(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null)"
    echo "OVERRIDE_MFR=$(getprop "$OVERRIDE_PROP" 2>/dev/null)"
    echo "OVERRIDE_ATTEST_MFR=$(getprop "$OVERRIDE_ATTEST_PROP" 2>/dev/null)"
    echo "DEBUG_LOG=$DEBUG_LOG"
    echo "RESETPROP=${RP:-none}"
    echo "LAST_LOG=$(head -n 1 "$LOG" 2>/dev/null)"
    echo ""
    echo "=== Package Listing Check ==="
    PKG_TOOL=$(detect_pkg_tool)
    U_RAW=$(list_packages_raw "$PKG_TOOL" -3)
    A_RAW=$(list_packages_raw "$PKG_TOOL")
    echo "PKG_TOOL=$PKG_TOOL"
    echo "PATH=$PATH"
    echo "USER_PKG_COUNT=$(printf '%s\n' "$U_RAW" | grep -c '^package:' 2>/dev/null || echo 0)"
    echo "ALL_PKG_COUNT=$(printf '%s\n' "$A_RAW" | grep -c '^package:' 2>/dev/null || echo 0)"
    echo ""
    echo "=== Installed Modules ==="
    for d in /data/adb/modules/*; do
      [ -d "$d" ] || continue
      st="enabled"
      [ -f "$d/disable" ] && st="disabled"
      [ -f "$d/remove" ] && st="remove"
      mname=$(grep -iE '^name=' "$d/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2-)
      has_z="no"
      [ -d "$d/zygisk" ] && has_z="yes"
      echo "${d##*/} | $st | zygisk_dir=$has_z | $mname"
    done
    echo ""
    echo "=== Possible Conflicts (other modules touching manufacturer props) ==="
    CF=$(scan_conflicts)
    if [ -n "$CF" ]; then printf '%s\n' "$CF"; else echo "(none found)"; fi
    if [ "$IS_RKP" = "1" ] && [ -n "$MFR" ] && [ -n "$RP" ]; then
      for cp in ro.product.manufacturer ro.product.manufacturer_for_attestation; do
        [ "$STOCK_GLOBAL_MFR" = "1" ] && [ "$cp" = "ro.product.manufacturer" ] && continue   # kept stock on purpose
        want="$MFR"
        [ "$cp" = "ro.product.manufacturer_for_attestation" ] && want="${ATTEST_MFR:-$MFR}"
        cv=$(getprop "$cp" 2>/dev/null)
        [ "$cv" != "$want" ] && echo "MISMATCH: $cp is '$cv' but should be '$want' (changed after us, or reboot pending)"
      done
    fi
    echo ""
    echo "=== Auto-Detected Cameras ($CAM_AUTO_FILE) ==="
    if [ -f "$CAM_AUTO_FILE" ]; then cat "$CAM_AUTO_FILE"; else echo "(none)"; fi
    echo ""
    echo "=== App list mode ($MODE_FILE): $([ "$(head -n 1 "$MODE_FILE" 2>/dev/null)" = white ] && echo whitelist || echo blacklist) ==="
    echo "=== Custom Whitelist ($EXCLUDE_FILE) ==="
    if [ -f "$EXCLUDE_FILE" ]; then cat "$EXCLUDE_FILE"; else echo "(none)"; fi
    echo ""
    # A hint for "the phone's own camera closes with the module on" on a brand needs_stock_global does not know
    # yet: the vendor camera files that carry the prop's name. It only shows that the camera service CAN read the
    # prop, not that it breaks on another value (many phones list files here and are fine), so nothing is decided
    # from it; it is here so a report shows it at once. Only run for the exported log.
    echo "=== Vendor camera files that mention ro.product.manufacturer (hint only) ==="
    _n=0
    for _d in /vendor/bin/hw /vendor/lib64/hw /odm/lib64/hw /vendor/lib64 /odm/lib64; do
      [ -d "$_d" ] || continue
      for _f in "$_d"/*[Cc]am* "$_d"/*chi.override* "$_d"/*[Ee]xynos[Cc]amera*; do
        [ -f "$_f" ] || continue
        _n=$((_n + 1)); [ "$_n" -gt 400 ] && break 2
        grep -q -F "ro.product.manufacturer" "$_f" 2>/dev/null && echo "$_f"
      done
    done
    echo "(checked $_n files)"
    echo ""
    echo "=== Debug Log ($DEBUG_LOG_FILE) ==="
    if [ -f "$DEBUG_LOG_FILE" ]; then cat "$DEBUG_LOG_FILE"; else echo "(empty)"; fi
}

# --export-log        private root-only copy (0600) used by the WebUI by default
# --export-log-public explicit copy to shared storage after the user confirms
if [ "$1" = "--export-log" ] || [ "$1" = "--export-log-public" ]; then
  TS=$(date '+%Y%m%d_%H%M%S' 2>/dev/null || echo "latest")
  if [ "$1" = "--export-log" ]; then
    OUT_DIR="$RKP_EXPORT"
    mkdir -p "$OUT_DIR" 2>/dev/null
    chmod 0700 "$OUT_DIR" 2>/dev/null
  else
    OUT_DIR="/sdcard/Download"
    [ -d "$OUT_DIR" ] || OUT_DIR="/storage/emulated/0/Download"
    mkdir -p "$OUT_DIR" 2>/dev/null
  fi
  OUT_FILE="$OUT_DIR/rkp_mfr_auto_log_${TS}.txt"
  emit_diag_log > "$OUT_FILE" 2>/dev/null
  [ "$1" = "--export-log" ] && chmod 0600 "$OUT_FILE" 2>/dev/null
  if [ -f "$OUT_FILE" ]; then
    echo "$OUT_FILE"
    exit 0
  fi
  echo "Failed to write $OUT_FILE" >&2
  exit 1
fi

if [ "$1" = "--issue-info" ]; then
  MOD_VER=$(grep -E '^version=' "$MODPROP" 2>/dev/null | head -n 1 | cut -d= -f2-)
  BRAND=$(getprop ro.product.brand 2>/dev/null)
  MODEL=$(getprop ro.product.model 2>/dev/null)
  DEV=$(getprop ro.product.device 2>/dev/null)
  AREL=$(getprop ro.build.version.release 2>/dev/null)
  ASDK=$(getprop ro.build.version.sdk 2>/dev/null)
  ROM=""
  for rp in ro.miui.ui.version.name ro.pixelos.version ro.lineage.version ro.crdroid.version ro.evolution.version ro.modversion ro.build.display.id; do
    rv=$(getprop "$rp" 2>/dev/null)
    if [ -n "$rv" ]; then
      ROM="$rv"
      break
    fi
  done
  DEV_STR="$MODEL"
  case "$MODEL" in
    "$BRAND"*) ;;
    *) [ -n "$BRAND" ] && DEV_STR="$BRAND $MODEL" ;;
  esac
  [ -n "$DEV" ] && DEV_STR="$DEV_STR ($DEV)"
  [ -n "$ROM" ] && DEV_STR="$DEV_STR, $ROM"
  [ -n "$AREL" ] && DEV_STR="$DEV_STR, Android $AREL${ASDK:+ (SDK $ASDK)}"

  ROOT_STR="unknown"
  if [ -x /data/adb/ksud ]; then
    KV=$(/data/adb/ksud -V 2>/dev/null | head -n 1)
    if [ -x /data/adb/ksu/bin/folkzygisk ] || [ -f /data/adb/ksu/zygisk.json ]; then
      ROOT_STR="FinaSU${KV:+ ($KV)}"
    elif [ -d /data/adb/ksu/yukizygisk ]; then
      ROOT_STR="YukiSU${KV:+ ($KV)}"
    elif [ -d /data/adb/ksu/kazezygisk ] || /data/adb/ksud kazezygisk status >/dev/null 2>&1; then
      ROOT_STR="KazeSU${KV:+ ($KV)}"
    elif /data/adb/ksud zygisk status >/dev/null 2>&1; then
      ROOT_STR="SukiSU${KV:+ ($KV)}"
    elif [ -d /data/data/org.bakasu.bakasu ] || [ -d /data/user/0/org.bakasu.bakasu ] || \
         [ -d /data/data/com.resukisu.resukisu ] || [ -d /data/user/0/com.resukisu.resukisu ]; then
      ROOT_STR="BakaSU (ReSukiSU)${KV:+ ($KV)}"
    elif [ -d /data/data/com.rifsxd.ksunext ] || [ -d /data/user/0/com.rifsxd.ksunext ]; then
      ROOT_STR="KernelSU Next${KV:+ ($KV)}"
    elif [ -d /data/data/com.sukisu.nova ] || [ -d /data/user/0/com.sukisu.nova ] || \
         [ -d /data/data/com.sukisu.ultra ] || [ -d /data/user/0/com.sukisu.ultra ]; then
      ROOT_STR="SukiSU${KV:+ ($KV)}"
    else
      ROOT_STR="KernelSU${KV:+ ($KV)}"
    fi
  elif [ -x /data/adb/apd ]; then
    AV=$(/data/adb/apd -V 2>/dev/null | head -n 1)
    ROOT_STR="APatch${AV:+ ($AV)}"
  elif command -v magisk >/dev/null 2>&1; then
    MV=$(magisk -v 2>/dev/null | head -n 1)
    ROOT_STR="Magisk${MV:+ ($MV)}"
  fi

  TEE_STR=""
  if [ -n "$KS_MODULES" ]; then
    TEE_STR=$(printf '%s\n' "$KS_MODULES" | tr ';' '\n' | while IFS='|' read -r kl ki ks; do
      [ -n "$kl" ] || continue
      printf '%s (%s), ' "$kl" "$ks"
    done | sed 's/, $//')
  fi
  for pdir in /data/adb/modules/*; do
    [ -d "$pdir" ] || continue
    [ -f "$pdir/disable" ] && continue
    [ -f "$pdir/remove" ] && continue
    pid="${pdir##*/}"
    case "$pid" in
      *playintegrity*|*PlayIntegrity*|*pif*|*PIF*)
        pname=$(grep -iE '^name=' "$pdir/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2-)
        [ -n "$pname" ] || pname="$pid"
        case ", $TEE_STR," in
          *", $pname"*) ;;
          *) TEE_STR="${TEE_STR:+$TEE_STR + }$pname" ;;
        esac
        ;;
    esac
  done
  [ -n "$TEE_STR" ] || TEE_STR="none detected"

  echo "VERSION=${MOD_VER:-unknown}"
  echo "DEVICE=$DEV_STR"
  echo "ROOT=$ROOT_STR"
  echo "ZYGISK=${ZYGISK_BACKEND:-none}"
  echo "TEE=$TEE_STR"
  echo "LOG_BEGIN"
  echo "version=${MOD_VER:-unknown}"
  echo "ZYGISK_BACKEND=${ZYGISK_BACKEND:-missing}"
  echo "KEYSTORE_MODULE=${KB_OWNER:-${KS_PRIMARY:-none}}"
  echo "KEYSTORE_MODULES=${KS_MODULES:-none}"
  echo "KEYBOX_PATH=${KB:-none}"
  echo "IS_RKP=$IS_RKP RKP_MFR=${MFR:-none} RKP_VB=${RKP_VB:-none} ATTEST_MFR=${ATTEST_MFR:-none} RKP_MFRS=${RKP_MFRS:-none}"
  echo "WARNINGS=${WARNINGS:-none}"
  echo "REAL_MFR=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null)"
  echo "CUR_MFR=$(getprop ro.product.manufacturer 2>/dev/null)"
  echo "CUR_VENDOR_MFR=$(getprop ro.product.vendor.manufacturer 2>/dev/null)"
  echo "CUR_ATTEST_MFR=$(getprop ro.product.manufacturer_for_attestation 2>/dev/null)"
  echo "STOCK_GLOBAL_MFR=$STOCK_GLOBAL_MFR STOCK_REASON=$STOCK_REASON"
  echo "CAM_CRASH=$(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null)"
  echo "OVERRIDE_MFR=$(getprop "$OVERRIDE_PROP" 2>/dev/null) OVERRIDE_ATTEST_MFR=$(getprop "$OVERRIDE_ATTEST_PROP" 2>/dev/null)"
  echo "DEBUG_LOG=$DEBUG_LOG RESETPROP=${RP:-none}"
  echo "LAST_LOG=$(head -n 1 "$LOG" 2>/dev/null)"
  CF=$(scan_conflicts)
  if [ -n "$CF" ]; then
    echo "--- Possible Conflicts ---"
    printf '%s\n' "$CF"
  fi
  if [ "$IS_RKP" = "1" ] && [ -n "$MFR" ] && [ -n "$RP" ]; then
    for cp in ro.product.manufacturer ro.product.manufacturer_for_attestation; do
      [ "$STOCK_GLOBAL_MFR" = "1" ] && [ "$cp" = "ro.product.manufacturer" ] && continue   # kept stock on purpose
      want="$MFR"
      [ "$cp" = "ro.product.manufacturer_for_attestation" ] && want="${ATTEST_MFR:-$MFR}"
      cv=$(getprop "$cp" 2>/dev/null)
      [ "$cv" != "$want" ] && echo "MISMATCH: $cp='$cv' expected='$want'"
    done
  fi
  if [ -s "$CAM_AUTO_FILE" ]; then
    echo "--- Auto Cameras ---"
    cat "$CAM_AUTO_FILE"
  fi
  if [ -s "$EXCLUDE_FILE" ]; then
    echo "--- App list mode: $([ "$(head -n 1 "$MODE_FILE" 2>/dev/null)" = white ] && echo whitelist || echo blacklist) ---"
    echo "--- Custom Whitelist ---"
    cat "$EXCLUDE_FILE"
  fi
  if [ -s "$DEBUG_LOG_FILE" ]; then
    echo "--- Debug Log (tail) ---"
    tail -n 35 "$DEBUG_LOG_FILE" 2>/dev/null
  fi
  exit 0
fi

if [ "$1" = "--list-apps" ]; then
  SHOW_ALL=0
  [ "$2" = "all" ] && SHOW_ALL=1
  PKG_TOOL=$(detect_pkg_tool)
  USER_RAW=$(list_packages_raw "$PKG_TOOL" -3)
  ALL_RAW=$(list_packages_raw "$PKG_TOOL")
  if [ "$DEBUG_LOG" = "1" ]; then
    u_cnt=$(printf '%s\n' "$USER_RAW" | grep -c '^package:' 2>/dev/null || echo 0)
    a_cnt=$(printf '%s\n' "$ALL_RAW" | grep -c '^package:' 2>/dev/null || echo 0)
    dlog "list-apps show_all=$SHOW_ALL tool=$PKG_TOOL user_cnt=$u_cnt all_cnt=$a_cnt path=$PATH"
  fi
  {
    printf '%s\n' "$USER_RAW" | sed -n 's/^package:/U|/p'
    stat -c 'I|%Y|%n' /data/user/0/* 2>/dev/null
    stat -c 'L|%Y|%n' /data/user/0/*/cache /data/user/0/*/code_cache /data/user/0/*/shared_prefs /data/user/0/*/databases 2>/dev/null
    printf '%s\n' "$ALL_RAW" | sed -n 's/^package:/A|/p' | sort -u
  } | awk -F'|' -v show_all="$SHOW_ALL" -v efile="$EXCLUDE_FILE" -v cfile="$CAM_AUTO_FILE" '
    BEGIN {
      if (efile != "") {
        while ((getline line < efile) > 0) {
          gsub(/\r/, "", line)
          gsub(/^[ \t]+|[ \t]+$/, "", line)
          if (line != "" && substr(line, 1, 1) != "#") is_excl[line] = 1
        }
        close(efile)
      }
      if (cfile != "") {
        while ((getline line < cfile) > 0) {
          gsub(/\r/, "", line)
          gsub(/^[ \t]+|[ \t]+$/, "", line)
          if (line != "" && substr(line, 1, 1) != "#") is_cam[line] = 1
        }
        close(cfile)
      }
    }
    $1 == "U" {
      gsub(/\r/, "", $2)
      if ($2 != "") is_user[$2] = 1
      next
    }
    $1 == "I" {
      ts = $2 + 0
      p = $3
      sub(/^\/data\/user\/0\//, "", p)
      if (p != "" && ts > inst_ts[p] + 0) inst_ts[p] = ts
      next
    }
    $1 == "L" {
      ts = $2 + 0
      p = $3
      sub(/^\/data\/user\/0\//, "", p)
      sub(/\/.*$/, "", p)
      if (p != "" && ts > used_ts[p] + 0) used_ts[p] = ts
      next
    }
    $1 == "A" {
      p = $2
      gsub(/\r/, "", p)
      if (p == "") next
      if (p in is_cam) next
      u = (p in is_user) ? 1 : 0
      e = (p in is_excl) ? 1 : 0
      if (show_all || u || e) {
        it = (p in inst_ts) ? inst_ts[p] : 0
        ut = (p in used_ts) ? used_ts[p] : it
        printf "%s|%s|%d|%d|%d\n", p, (u ? "user" : "sys"), e, it, ut
      }
    }
  '
  exit 0
fi

if [ "$1" = "--mark-reboot" ]; then
  touch "$REBOOT_FLAG" 2>/dev/null
  update_module_desc
  exit 0
fi

# Downloader. Stock Android has no curl or wget for shell scripts, so the first choice is our own tiny downloader
# (bin/dl.jar, source in tools/dl): it runs with Android's app_process and uses the phone's own HTTPS stack and
# certificates. Then curl, then the busybox of the root manager (KernelSU, APatch, Magisk) and a wget on the PATH.
# On failure DL_ERR says what each one answered.
DL_JAR="${DL_JAR:-${0%/*}/bin/dl.jar}"
DL_APP="${DL_APP:-/system/bin/app_process}"
dl_tools() {
  [ -f "$DL_JAR" ] && [ -x "$DL_APP" ] && echo dex
  command -v curl >/dev/null 2>&1 && echo curl
  for _b in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox $(command -v busybox 2>/dev/null); do
    [ -x "$_b" ] && echo "$_b"
  done
  command -v wget >/dev/null 2>&1 && echo wget
}
dl_get() {  # url out [accept]: 0 when the file arrived and is not empty
  DL_ERR=""
  for _t in $(dl_tools); do
    rm -f "$2" "$2.part"
    [ -n "$DL_LOG" ] && echo "  trying ${_t##*/}..." >> "$DL_LOG"
    case "$_t" in
      dex)  _e=$(CLASSPATH="$DL_JAR" "$DL_APP" /system/bin najip.dl.Main "$1" "$2" "${3:-*/*}" 2>&1)
            # A name lookup can fail once (network just woke up or switched): wait 2 s and try once more.
            if [ ! -s "$2" ] && printf '%s' "$_e" | grep -q 'UnknownHostException'; then
              [ -n "$DL_LOG" ] && echo "  dex: name lookup failed, trying again in 2 s..." >> "$DL_LOG"
              sleep 2; rm -f "$2" "$2.part"
              _e=$(CLASSPATH="$DL_JAR" "$DL_APP" /system/bin najip.dl.Main "$1" "$2" "${3:-*/*}" 2>&1)
            fi ;;
      curl) _e=$(curl -fsSL --connect-timeout 15 --max-time 180 ${3:+-H "Accept: $3"} -o "$2" "$1" 2>&1) ;;
      wget) _e=$(wget -q -T 30 -O "$2" "$1" 2>&1) ;;
      *)    _e=$("$_t" wget -q -T 30 -O "$2" "$1" 2>&1) ;;
    esac
    [ -s "$2" ] && { [ -n "$DL_LOG" ] && echo "  ${_t##*/}: ok" >> "$DL_LOG"; return 0; }
    DL_ERR="$DL_ERR${DL_ERR:+; }${_t##*/}: $(printf '%s' "$_e" | grep -v '^DL_OK' | tail -n 1 | cut -c1-80)"
    [ -n "$DL_LOG" ] && echo "  ${_t##*/} failed: $(printf '%s' "$_e" | grep -v '^DL_OK' | tail -n 1 | cut -c1-120)" >> "$DL_LOG"
  done
  rm -f "$2" "$2.part"; [ -n "$DL_ERR" ] || DL_ERR="no downloader"; return 1
}

# --save-log <base64>: the hidden "Save log to Download" (WebUI developer option). One text file in Download with the
# WebUI's own part (timings, errors; passed in as base64), the full diagnostic log, the updater output, the downloaders,
# and what the phone still has from before the debug log was on (filtered logcat since boot, processes), so no reboot is
# needed. Never keybox contents. Prints SAVE_FILE=<path>.
if [ "$1" = "--save-log" ]; then
  SL_DIR="${RKP_TEST_DOWNLOAD:-/sdcard/Download}"
  [ -d "$SL_DIR" ] || SL_DIR="/storage/emulated/0/Download"
  mkdir -p "$SL_DIR" 2>/dev/null
  SL_FILE="$SL_DIR/rkp-mfr-auto-log-$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo latest).txt"
  {
    [ -n "$2" ] && printf '%s' "$2" | base64 -d 2>/dev/null
    echo ""
    echo ""
    emit_diag_log
    echo ""
    echo "=== Debug switch ==="
    echo "DEBUG_LOG=$DEBUG_LOG (in $CONF), active since boot: $([ -f "$DEBUG_LOG_FILE" ] && echo "log file present" || echo "no log file"); boot completed: $(getprop sys.boot_completed 2>/dev/null), uptime: $(cut -d' ' -f1 /proc/uptime 2>/dev/null)s"
    echo ""
    echo "=== Last boot log ($LOG) ==="
    if [ -f "$LOG" ]; then cat "$LOG"; else echo "(none)"; fi
    echo ""
    echo "=== Updater output ($RKP_LOGS/update.log) ==="
    if [ -s $RKP_LOGS/update.log ]; then cat $RKP_LOGS/update.log; else echo "(none)"; fi
    echo ""
    echo "=== Downloaders (first one is tried first) ==="
    dl_tools | tr '\n' ' '; echo ""
    echo "app_process: $(ls -l /system/bin/app_process 2>/dev/null | sed 's/.* -> //'), dl.jar: $(ls -l "$DL_JAR" 2>/dev/null | awk '{print $5" bytes"}')"
    echo ""
    echo "=== Processes (zygisk, keystore) ==="
    ps -A -o PID,PPID,USER,NAME 2>/dev/null | grep -iE 'zygisk|zn-daemon|keystore|keymint|omk|teesim|tricky' | grep -v grep
    echo ""
    echo "=== Module folder ==="
    ls -la "$MODDIR" "$MODDIR/zygisk" 2>/dev/null
    ls -la /data/adb/modules_update/rkp_mfr_auto 2>/dev/null && echo "(an update is staged)"
    echo ""
    # The boot-state kernel object (RKP-08: Duck + picked apps): its state, load parameters and kernel log, which no other part of
    # this log shows. With debug=1 (rkpvb_lkm.sh load 1) the kernel log has one line per breakpoint hit in Duck.
    echo "=== Boot-state kernel patch (rkpvb) ==="
    if [ -f "$MODDIR/rkpvb_lkm.sh" ]; then
      sh "$MODDIR/rkpvb_lkm.sh" status 2>&1
      echo "RKPVB_VA_NOW=$(sh "$MODDIR/rkpvb_lkm.sh" va 2>/dev/null)"
      for p in bp_addr duck_uid apps debug; do
        [ -r "/sys/module/rkpvb/parameters/$p" ] && echo "param $p=$(cat "/sys/module/rkpvb/parameters/$p" 2>/dev/null)"
      done
      echo "picked apps ($RKP_STATE/vb_apps): $(tr '\n' ' ' < $RKP_STATE/vb_apps 2>/dev/null)"
      ls -la "$MODDIR/lkm/ko" 2>/dev/null
      echo "--- kernel log (rkpvb), last 150 lines"
      dmesg 2>/dev/null | grep 'rkpvb' | tail -n 150
    else
      echo "(rkpvb_lkm.sh not installed)"
    fi
    echo ""
    echo "=== logcat since boot, filtered (this module, Zygisk, keystore, root manager), last 400 lines ==="
    if [ -n "$RKP_TEST_LOGCAT" ]; then cat "$RKP_TEST_LOGCAT"; else logcat -d -b main,system,crash -v threadtime 2>/dev/null; fi \
      | grep -iE 'rkp|mfr_auto|zygisk|keystore|keymint|attest|ksud|kernelsu|apatch|magisk|teesim|trickystore|omk' | tail -n 400
    echo ""
    echo "=== end ==="
  } > "$SL_FILE" 2>/dev/null
  if [ -s "$SL_FILE" ]; then
    chmod 0644 "$SL_FILE" 2>/dev/null
    am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$SL_FILE" >/dev/null 2>&1
    echo "SAVE_FILE=$SL_FILE"
  else
    rm -f "$SL_FILE" 2>/dev/null; echo "SAVE_RESULT=failed"
  fi
  exit 0
fi

# The zip to install from a GitHub releases reply (one release, or a list with the newest first): the first .zip
# that is not a canary build. Canary builds are test builds from every change; they are never installed from here,
# only through the addon's own update channel when the user picks it there.
addon_zip_url() {
  printf '%s' "$1" | grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*\.zip"' |
    sed 's/.*:[[:space:]]*"//; s/"$//' | grep -v -i 'canary' | head -n 1
}

# Install the recommended WebUI addon (Najip/OhMyKeymint-webui-addon): download its latest full release from GitHub
# (that repository only), or its newest pre-release while there is no full release yet, never a canary build. Check
# that the zip is that module, then run the manager's own installer. Nothing is changed if any step fails.
# Prints ADDON_RESULT=ok|<reason>.
if [ "$1" = "--install-addon" ]; then
  ADDON_API="https://api.github.com/repos/Najip/OhMyKeymint-webui-addon/releases"
  ADDON_BASE="https://github.com/Najip/OhMyKeymint-webui-addon/releases/download/"
  ADDON_DIR="${RKP_TEST_TMP:-$TMP_DIR}"
  mkdir -p "$ADDON_DIR" 2>/dev/null && chmod 0700 "$ADDON_DIR" 2>/dev/null
  ADDON_ZIP="$ADDON_DIR/omk_control_install.zip"
  addon_get() { dl_get "$1" "$2" "$3"; }
  [ -n "$(dl_tools)" ] || { echo "ADDON_RESULT=nodownloader"; exit 0; }
  rm -f "$ADDON_ZIP" "$ADDON_ZIP.json"
  # the latest full release; if there is none yet (or it has no zip), the newest pre-release in the list
  addon_get "$ADDON_API/latest" "$ADDON_ZIP.json" application/vnd.github+json
  REL=$(cat "$ADDON_ZIP.json" 2>/dev/null)
  URL=$(addon_zip_url "$REL")
  if [ -z "$URL" ]; then
    addon_get "$ADDON_API?per_page=10" "$ADDON_ZIP.json" application/vnd.github+json
    REL=$(cat "$ADDON_ZIP.json" 2>/dev/null)
    URL=$(addon_zip_url "$REL")
  fi
  rm -f "$ADDON_ZIP.json"
  [ -n "$REL" ] || { [ -n "$DL_ERR" ] && echo "ADDON_DETAIL=$DL_ERR"; echo "ADDON_RESULT=noapi"; exit 0; }
  [ -n "$URL" ] || { echo "ADDON_RESULT=noasset"; exit 0; }
  case "$URL" in "$ADDON_BASE"*) ;; *) echo "ADDON_RESULT=badurl"; exit 0 ;; esac
  case "$URL" in *[!A-Za-z0-9._/:+%-]*) echo "ADDON_RESULT=badurl"; exit 0 ;; esac
  addon_get "$URL" "$ADDON_ZIP"
  [ -s "$ADDON_ZIP" ] || { rm -f "$ADDON_ZIP"; [ -n "$DL_ERR" ] && echo "ADDON_DETAIL=$DL_ERR"; echo "ADDON_RESULT=nodownload"; exit 0; }
  if ! unzip -p "$ADDON_ZIP" module.prop 2>/dev/null | tr -d '\r' | grep -q '^id=omk_control$'; then
    rm -f "$ADDON_ZIP"; echo "ADDON_RESULT=badzip"; exit 0
  fi
  MGR=""
  for k in /data/adb/ksud /data/adb/ksu/bin/ksud; do [ -x "$k" ] && { MGR="$k module install"; break; }; done
  if [ -z "$MGR" ]; then for a in /data/adb/apd /data/adb/ap/bin/apd; do [ -x "$a" ] && { MGR="$a module install"; break; }; done; fi
  if [ -z "$MGR" ] && command -v magisk >/dev/null 2>&1; then MGR="magisk --install-module"; fi
  [ -n "$MGR" ] || { rm -f "$ADDON_ZIP"; echo "ADDON_RESULT=nomanager"; exit 0; }
  if $MGR "$ADDON_ZIP" >/dev/null 2>&1; then echo "ADDON_RESULT=ok"; else echo "ADDON_RESULT=failed"; fi
  rm -f "$ADDON_ZIP"
  exit 0
fi

# SHA-256 of a file (toybox or the root manager's busybox), empty when no tool is there.
sha_of() {
  for _s in sha256sum /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    case "$_s" in sha256sum) command -v sha256sum >/dev/null 2>&1 || continue; _h=$(sha256sum "$1" 2>/dev/null) ;;
      *) [ -x "$_s" ] || continue; _h=$("$_s" sha256sum "$1" 2>/dev/null) ;; esac
    _h=${_h%% *}; [ ${#_h} -eq 64 ] && { echo "$_h"; return 0; }
  done
  return 1
}

# --self-update fetch <url> [sha256 from GitHub] | install: update this module from a release zip (WebUI: Settings > Updates).
# fetch    downloads the zip (only from this repository's GitHub releases) and checks that it is this module
# install  runs the manager's own installer (KernelSU, APatch or Magisk) on that zip. The installer keeps the
#          hot-install rule: when the native Zygisk code did not change nothing needs a reboot, otherwise the
#          module card and the WebUI banner ask for one. The installer's output is in $RKP_LOGS/update.log.
# Prints UPD_RESULT=ok|<reason>; after install also UPD_APPLY=hot (live now) or reboot (reboot needed).
if [ "$1" = "--self-update" ]; then
  SU_BASE="https://github.com/Najip/RKP-Mfr-Auto-Match/releases/download/"
  SU_DIR="${RKP_TEST_TMP:-$TMP_DIR}"
  mkdir -p "$SU_DIR" 2>/dev/null && chmod 0700 "$SU_DIR" 2>/dev/null
  SU_ZIP="$SU_DIR/rkp_mfr_auto_update.zip"
  SU_PART="$SU_ZIP.part"
  SU_LOG="$RKP_LOGS/update.log"
  # Live progress for the WebUI (read while an update runs): what the downloader tries, then the installer's own output.
  SU_PROG="$RKP_STATE/update.progress"
  su_ours() { [ -f "$1" ] && unzip -p "$1" module.prop 2>/dev/null | tr -d '\r' | grep -q '^id=rkp_mfr_auto$'; }
  case "$2" in
    fetch)
      case "$3" in "$SU_BASE"*.zip) ;; *) echo "UPD_RESULT=badurl"; exit 0 ;; esac
      case "$3" in *[!A-Za-z0-9._/:+%-]*) echo "UPD_RESULT=badurl"; exit 0 ;; esac
      rm -f "$SU_ZIP" "$SU_ZIP.part"
      { echo "- Downloading ${3##*/}"; echo "  from ${3%/*}"; } > "$SU_PROG"
      [ -n "$(dl_tools)" ] || { echo "! No downloader found on this phone" >> "$SU_PROG"; echo "UPD_RESULT=nodownloader"; exit 0; }
      DL_LOG="$SU_PROG"
      dl_get "$3" "$SU_ZIP" || { rm -f "$SU_ZIP" "$SU_ZIP.part"; echo "! Download failed" >> "$SU_PROG"; echo "UPD_DETAIL=$DL_ERR"; echo "UPD_RESULT=nodownload"; exit 0; }
      echo "- Downloaded $(wc -c < "$SU_ZIP" 2>/dev/null | tr -d ' ') bytes" >> "$SU_PROG"
      # Compare with the SHA-256 GitHub publishes for this file (passed in by the WebUI), when there is one.
      SU_WANT=$(printf '%s' "$4" | sed 's/^sha256://' | tr 'A-F' 'a-f')
      if [ ${#SU_WANT} -eq 64 ] && [ -z "$(printf '%s' "$SU_WANT" | tr -d '0-9a-f')" ]; then
        SU_GOT=$(sha_of "$SU_ZIP")
        if [ -z "$SU_GOT" ]; then echo "  (no sha256sum on this phone: checksum not checked)" >> "$SU_PROG"
        elif [ "$SU_GOT" = "$SU_WANT" ]; then echo "- SHA-256 matches GitHub: ${SU_GOT%"${SU_GOT#????????????????}"}..." >> "$SU_PROG"
        else
          rm -f "$SU_ZIP"
          { echo "! SHA-256 does not match GitHub, the file was deleted"; echo "  GitHub:     $SU_WANT"; echo "  downloaded: $SU_GOT"; } >> "$SU_PROG"
          echo "UPD_DETAIL=checksum mismatch"; echo "UPD_RESULT=badhash"; exit 0
        fi
      fi
      su_ours "$SU_ZIP" || { rm -f "$SU_ZIP"; echo "! The file is not this module (wrong or damaged zip)" >> "$SU_PROG"; echo "UPD_RESULT=badzip"; exit 0; }
      echo "- Checked: it is this module (id rkp_mfr_auto)" >> "$SU_PROG"
      echo "UPD_RESULT=ok"
      ;;
    install)
      su_ours "$SU_ZIP" || { rm -f "$SU_ZIP" "$SU_ZIP.part"; echo "! The file is not this module" >> "$SU_PROG"; echo "UPD_RESULT=badzip"; exit 0; }
      if [ -n "$RKP_TEST_MANAGER" ]; then MGR="$RKP_TEST_MANAGER"; else
        MGR=""
        for k in /data/adb/ksud /data/adb/ksu/bin/ksud; do [ -x "$k" ] && { MGR="$k module install"; break; }; done
        if [ -z "$MGR" ]; then for a in /data/adb/apd /data/adb/ap/bin/apd; do [ -x "$a" ] && { MGR="$a module install"; break; }; done; fi
        if [ -z "$MGR" ] && command -v magisk >/dev/null 2>&1; then MGR="magisk --install-module"; fi
      fi
      [ -n "$MGR" ] || { rm -f "$SU_ZIP"; echo "! No root manager installer found (KernelSU, APatch or Magisk)" >> "$SU_PROG"; echo "UPD_RESULT=nomanager"; exit 0; }
      echo "- Installing with ${MGR%% *}" >> "$SU_PROG"
      # the installer's output goes to the update log and, line by line, to the live progress file
      SU_RC="$SU_PROG.rc"; rm -f "$SU_RC"
      { $MGR "$SU_ZIP" 2>&1; echo $? > "$SU_RC"; } | tee "$SU_LOG" >> "$SU_PROG"
      SU_EXIT=$(cat "$SU_RC" 2>/dev/null); rm -f "$SU_RC"
      if [ "${SU_EXIT:-1}" = 0 ]; then
        # customize.sh clears the reboot flag on a hot install and sets it when the Zygisk code changed.
        SU_ADB="${RKP_TEST_ADB:-/data/adb}"
        if [ -f "$RKP_STATE/reboot" ]; then
          echo "- Done: the Zygisk code changed, reboot to load it" >> "$SU_PROG"
          echo "UPD_APPLY=reboot"
        else
          echo "- Finishing the hot install..." >> "$SU_PROG"
          # Hot install: customize.sh clears the manager's update marker and the staged copy in the background.
          # Wait for that, so closing the manager right afterwards cannot cut it off.
          n=0
          while { [ -f "$SU_ADB/modules/rkp_mfr_auto/update" ] || [ -d "$SU_ADB/modules_update/rkp_mfr_auto" ]; } && [ "$n" -lt 15 ]; do sleep 1; n=$((n + 1)); done
          echo "- Done: live now, no reboot needed" >> "$SU_PROG"
          echo "UPD_APPLY=hot"
        fi
        echo "UPD_RESULT=ok"
      else echo "! The installer failed (exit code ${SU_EXIT:-?}), see the lines above" >> "$SU_PROG"; echo "UPD_RESULT=failed"; fi
      rm -f "$SU_ZIP"
      ;;
    *) echo "usage: --self-update fetch <url> | install" ;;
  esac
  exit 0
fi

if [ "$1" = "--refresh-desc" ]; then
  update_module_desc
  exit 0
fi

if [ "$1" = "--restart-apps" ]; then
  shift
  AM_BIN=""
  if command -v am >/dev/null 2>&1; then
    AM_BIN="am"
  elif [ -x /system/bin/am ]; then
    AM_BIN="/system/bin/am"
  fi
  STOPPED=0
  AUTOSTARTED=0
  SEEN_PKGS=" "
  EXTRA_CAMS=""
  if [ -s "$CAM_AUTO_FILE" ]; then
    while IFS= read -r cp; do
      case "$cp" in
        ""|"#"*|"."|".."|*..*|*[!a-zA-Z0-9._-]*) continue ;;
      esac
      EXTRA_CAMS="$EXTRA_CAMS $cp"
    done < "$CAM_AUTO_FILE"
  fi
  for pkg in "$@" $EXTRA_CAMS; do
    case "$pkg" in
      ""|"."|".."|*..*|*[!a-zA-Z0-9._-]*) continue ;;
    esac
    case "$SEEN_PKGS" in
      *" $pkg "*) continue ;;
    esac
    SEEN_PKGS="${SEEN_PKGS}${pkg} "
    if [ -n "$AM_BIN" ]; then
      "$AM_BIN" force-stop "$pkg" >/dev/null 2>&1
    fi
    rm -rf \
      "/data/user/0/$pkg/cache/"* \
      "/data/user/0/$pkg/code_cache/"* \
      "/data/user_de/0/$pkg/cache/"* \
      "/data/user_de/0/$pkg/code_cache/"* \
      "/sdcard/Android/data/$pkg/cache/"* 2>/dev/null
    STOPPED=$((STOPPED + 1))

    # Only autostart apps that are currently whitelisted and allowed to autostart in background
    IS_WL=0
    if [ -f "$EXCLUDE_FILE" ] && grep -qxF "$pkg" "$EXCLUDE_FILE" 2>/dev/null; then
      IS_WL=1
    fi
    # blacklist mode: it is the other way round, an app that is not on the list is the one that gets its real value
    if [ "$(head -n 1 "$MODE_FILE" 2>/dev/null)" != white ]; then IS_WL=$((1 - IS_WL)); fi
    if [ "$IS_WL" = "1" ] && [ -n "$AM_BIN" ]; then
      CAN_AUTO=0
      MIUI_OP=$(appops get "$pkg" 10008 2>/dev/null)
      case "$MIUI_OP" in
        *allow*) CAN_AUTO=1 ;;
        *ignore*|*deny*) CAN_AUTO=0 ;;
        *)
          if dumpsys package "$pkg" 2>/dev/null | grep -q 'android.permission.RECEIVE_BOOT_COMPLETED: granted=true'; then
            BG_OP=$(appops get "$pkg" RUN_IN_BACKGROUND 2>/dev/null)
            case "$BG_OP" in
              *ignore*|*deny*) CAN_AUTO=0 ;;
              *) CAN_AUTO=1 ;;
            esac
          fi
          ;;
      esac
      if [ "$CAN_AUTO" = "1" ]; then
        "$AM_BIN" broadcast -a android.intent.action.BOOT_COMPLETED -p "$pkg" >/dev/null 2>&1 && AUTOSTARTED=$((AUTOSTARTED + 1))
      fi
    fi
    dlog "restart-apps pkg=$pkg wl=$IS_WL autostart=${CAN_AUTO:-0}"
  done
  echo "STOPPED=$STOPPED AUTOSTARTED=$AUTOSTARTED"
  exit 0
fi

if [ "$1" = "--keybox" ]; then
  echo "ZYGISK_BACKEND=$ZYGISK_BACKEND"
  echo "KEYSTORE_MODULE=${KB_OWNER:-${KS_PRIMARY:-}}"
  echo "KEYSTORE_MODULES=$KS_MODULES"
  echo "KEYBOX_PATH=$KB"
  echo "KEYBOX_OWNER=$KB_OWNER"
  echo "IS_RKP=$IS_RKP"
  echo "RKP_MFR=$MFR"
  echo "RKP_VB=$RKP_VB"
  echo "ATTEST_MFR=$ATTEST_MFR"
  echo "RKP_MFRS=$RKP_MFRS"
  echo "WARNINGS=$WARNINGS"
  exit 0
fi

if [ "$1" = "--status" ]; then
  PENDING_REBOOT=0
  [ -f "$REBOOT_FLAG" ] && PENDING_REBOOT=1
  update_module_desc
  if [ "$DEBUG_LOG" = "1" ]; then
    MODS=""
    for d in /data/adb/modules/*; do
      [ -d "$d" ] || continue
      st="on"
      [ -f "$d/disable" ] && st="off"
      [ -f "$d/remove" ] && st="rm"
      MODS="${MODS} ${d##*/}(${st})"
    done
    dlog "status zygisk=${ZYGISK_BACKEND:-missing} kb=${KB:-none} is_rkp=$IS_RKP mfr=${MFR:-none} rp=${RP:-none} vendor=$SPOOF_VENDOR_MFR"
    dlog "modules:${MODS:- none}"
  fi
  CF=$(scan_conflicts)
  CF_ONE=$(printf '%s' "$CF" | tr '\n' ';')
  PROP_MISMATCH=""
  if [ "$IS_RKP" = "1" ] && [ -n "$MFR" ] && [ -n "$RP" ] && [ "$PENDING_REBOOT" = "0" ]; then
    for cp in ro.product.manufacturer ro.product.manufacturer_for_attestation; do
      [ "$STOCK_GLOBAL_MFR" = "1" ] && [ "$cp" = "ro.product.manufacturer" ] && continue   # kept stock on purpose
      want="$MFR"
      [ "$cp" = "ro.product.manufacturer_for_attestation" ] && want="${ATTEST_MFR:-$MFR}"
      cv=$(getprop "$cp" 2>/dev/null)
      [ "$cv" != "$want" ] && PROP_MISMATCH="${PROP_MISMATCH}${cp}=${cv};"
    done
  fi
  [ -n "$CF" ] && dlog "conflicts: $CF_ONE"
  [ -n "$PROP_MISMATCH" ] && dlog "prop mismatch (want $MFR): $PROP_MISMATCH"
  echo "CONFLICTS=$CF_ONE"
  echo "PROP_MISMATCH=$PROP_MISMATCH"
  echo "KEYBOX_PATH=$KB"
  echo "IS_RKP=$IS_RKP"
  echo "RKP_MFR=$MFR"
  echo "RKP_VB=$RKP_VB"
  echo "ATTEST_MFR=$ATTEST_MFR"
  echo "RKP_ABI=$RKP_ABI"
  echo "RKP_CAPS=$RKP_CAPS"
  echo "REAL_MFR=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null)"
  echo "CUR_MFR=$(getprop ro.product.manufacturer 2>/dev/null)"
  echo "CUR_SYSTEM_MFR=$(getprop ro.product.system.manufacturer 2>/dev/null)"
  echo "CUR_VENDOR_MFR=$(getprop ro.product.vendor.manufacturer 2>/dev/null)"
  echo "CUR_ODM_MFR=$(getprop ro.product.odm.manufacturer 2>/dev/null)"
  echo "CUR_PRODUCT_MFR=$(getprop ro.product.product.manufacturer 2>/dev/null)"
  echo "CUR_ATTEST_MFR=$(getprop ro.product.manufacturer_for_attestation 2>/dev/null)"
  echo "CUR_BRAND=$(getprop ro.product.brand 2>/dev/null)"
  echo "CUR_FINGERPRINT=$(getprop ro.build.fingerprint 2>/dev/null)"
  echo "SPOOF_VENDOR_MFR=$SPOOF_VENDOR_MFR"
  echo "STOCK_GLOBAL_MFR=$STOCK_GLOBAL_MFR"
  echo "STOCK_REASON=$STOCK_REASON"
  echo "CAM_CRASH=$(head -n 1 "$CAM_CRASH_FILE" 2>/dev/null)"
  echo "OVERRIDE_MFR=$(getprop "$OVERRIDE_PROP" 2>/dev/null)"
  echo "OVERRIDE_ATTEST_MFR=$(getprop "$OVERRIDE_ATTEST_PROP" 2>/dev/null)"
  echo "DEBUG_LOG=$DEBUG_LOG"
  DEV_OPTION=0; DEV_UNTIL=""
  if [ -f "$DEV_FLAG" ]; then
    DEV_UNTIL=$(sed -n 's/^until=//p' "$DEV_FLAG" 2>/dev/null | head -n 1 | tr -d '\r')
    case "$DEV_UNTIL" in
      forever) DEV_OPTION=1 ;;
      ""|*[!0-9]*) DEV_UNTIL=""; rm -f "$DEV_FLAG" ;;     # not a form this version writes
      *) if [ "$(date +%s 2>/dev/null || echo 0)" -lt "$DEV_UNTIL" ] 2>/dev/null; then DEV_OPTION=1; else DEV_UNTIL=""; rm -f "$DEV_FLAG"; fi ;;
    esac
  fi
  echo "DEV_OPTION=$DEV_OPTION"
  echo "DEV_UNTIL=$DEV_UNTIL"
  BOOT_DEBUG_LOG=$(read_boot_val "$BOOT_DBG_FILE")
  if [ -z "$BOOT_DEBUG_LOG" ]; then
    BOOT_DEBUG_LOG="$DEBUG_LOG"
    write_boot_val "$BOOT_DBG_FILE" "$BOOT_DEBUG_LOG"
  fi
  [ "$BOOT_DEBUG_LOG" = "1" ] || BOOT_DEBUG_LOG=0
  echo "BOOT_DEBUG_LOG=$BOOT_DEBUG_LOG"
  echo "ZYGISK_BACKEND=$ZYGISK_BACKEND"
  echo "LKM_ONLY=$LKM_ONLY"
  echo "PENDING_REBOOT=$PENDING_REBOOT"
  echo "KEYSTORE_MODULE=${KB_OWNER:-${KS_PRIMARY:-}}"
  echo "KEYSTORE_MODULES=$KS_MODULES"
  echo "RKP_MFRS=$RKP_MFRS"
  echo "WARNINGS=$WARNINGS"
  detect_apps
  if [ -f "$LOG" ]; then
    echo "LAST_LOG=$(head -n 1 "$LOG")"
  else
    echo "LAST_LOG="
  fi
  exit 0
fi

if [ "$1" = "--dry-run" ]; then
  echo "Zygisk backend: ${ZYGISK_BACKEND:-missing}"
  echo "Keystore module: ${KB_OWNER:-${KS_PRIMARY:-none}}"
  echo "Keystore modules: ${KS_MODULES:-none}"
  echo "Keybox: ${KB:-none}"
  echo "RKP keybox: $IS_RKP"
  echo "Detected RKP map[3]: ${MFR:-none}"
  echo "Attestation ID manufacturer: ${ATTEST_MFR:-none}"
  echo "Other RKP manufacturers: ${RKP_MFRS:-none}"
  echo "Warnings: ${WARNINGS:-none}"
  echo "Spoof vendor manufacturer: $SPOOF_VENDOR_MFR"
  echo "Keep system manufacturer stock: $STOCK_GLOBAL_MFR"
  exit 0
fi

# Clear pending-reboot flag, legacy /dev markers, and record boot-time debug log state on normal boot
if [ "$1" != "--hot-apply" ]; then
  rm -f "$REBOOT_FLAG" "$IDLE_IDX_FILE" "$HOT_APPLIED_FILE" /dev/.rkp_mfr_auto_boot_dbg /dev/.rkp_mfr_auto_idle_idx 2>/dev/null
  write_boot_val "$BOOT_DBG_FILE" "$DEBUG_LOG"
fi

# Advertise this module's capability level so the OMK WebUI addon can confirm it speaks the newer contract before
# relying on it (paired use only; RKP and OMK each work fine without this). See RKP_ABI near the top.
printf '%s\n' "$RKP_ABI" > "$ABI_FILE"
chmod 0644 "$ABI_FILE" 2>/dev/null

if [ -z "$ENGINE" ]; then
  rm -f "$MFR_FILE"
  update_module_desc
  echo "Zygisk backend missing; install ReZygisk / Zygisk Next / BreZygisk / Magisk Zygisk" > "$LOG"
  [ "$1" = "--hot-apply" ] && echo "Zygisk backend missing"
  exit 0
fi

if [ -z "$KB" ]; then
  rm -f "$MFR_FILE"
  update_module_desc
  echo "No keybox.xml found (Zygisk: $ZYGISK_BACKEND)" > "$LOG"
  [ "$1" = "--hot-apply" ] && echo "No keybox.xml found"
  exit 0
fi

if [ "$IS_RKP" -eq 0 ]; then
  rm -f "$MFR_FILE"
  update_module_desc
  echo "Not an RKP keybox ($KB), module not needed (Zygisk: $ZYGISK_BACKEND)" > "$LOG"
  [ "$1" = "--hot-apply" ] && echo "Not an RKP keybox, nothing applied"
  exit 0
fi

if [ -z "$MFR" ]; then
  rm -f "$MFR_FILE"
  update_module_desc
  echo "RKP keybox found but no map[3] manufacturer in $KB (Zygisk: $ZYGISK_BACKEND)" > "$LOG"
  [ "$1" = "--hot-apply" ] && echo "No map[3] manufacturer in keybox"
  exit 0
fi

# Save the real stock manufacturer before changing ro.product.manufacturer. This value is the source of truth other
# tools read from $REAL_MFR_FILE, so it must never become a spoofed value. A hot apply is the danger: this running
# session may already have spoofed ro.product.manufacturer (a keybox switch without a reboot), so the live prop can be
# another maker's name - saving it would make, say, a Xiaomi phone report OnePlus as "real" after switching keyboxes.
# At boot every prop here is the ROM's own (we run before this script spoofs, and resetprop does not survive a reboot),
# so at boot we recapture the real maker from the props and OVERWRITE any saved value - a stale one left by an odd
# hot-switch sequence must not win, and the real maker can legitimately equal the keybox maker (a Xiaomi phone on a
# Xiaomi keybox), so it is not excluded. Reading before any spoof also stays correct if a future version spoofs the
# vendor/odm/system props that are untouched today. A hot apply never reads live props for this - it only reads what
# boot saved. CUR_M is still read because the apply logic below uses the live prop to decide whether to resetprop.
CUR_M=$(getprop ro.product.manufacturer 2>/dev/null)
REAL_MFR=""
if [ "$1" = "--hot-apply" ] && [ -f "$REAL_MFR_FILE" ]; then
  REAL_MFR=$(head -n 1 "$REAL_MFR_FILE" 2>/dev/null | tr -d '\r')
else
  for p in ro.product.vendor.manufacturer ro.product.odm.manufacturer ro.product.system.manufacturer ro.product.system_ext.manufacturer ro.product.product.manufacturer; do
    val=$(getprop "$p" 2>/dev/null)
    if [ -n "$val" ]; then
      REAL_MFR="$val"
      break
    fi
  done
  [ -z "$REAL_MFR" ] && REAL_MFR="$CUR_M"
  if [ -n "$REAL_MFR" ]; then
    printf '%s\n' "$REAL_MFR" > "$REAL_MFR_FILE"
    chmod 0644 "$REAL_MFR_FILE" 2>/dev/null
  fi
fi

# Save detected manufacturer for status/reference
printf '%s\n' "$MFR" > "$MFR_FILE"
chmod 0644 "$MFR_FILE" 2>/dev/null

# Apply RKP manufacturer via resetprop:
# - Default (STOCK_GLOBAL_MFR=0): set ro.product.manufacturer globally so detectors pass
#   with zero Zygisk maps; Zygisk restores real_mfr for Pixel Camera & whitelisted apps.
# - Stock global mode (STOCK_GLOBAL_MFR=1, only on the phones needs_stock_global names):
#   ro.product.manufacturer is not written, so vendor parts and unlisted apps see the phone's own
#   value; only manufacturer_for_attestation is set globally.
PROP_CHANGED=0
if [ -n "$RP" ]; then
  if [ "$STOCK_GLOBAL_MFR" = "0" ]; then
    if [ "$CUR_M" != "$MFR" ]; then
      "$RP" -n ro.product.manufacturer "$MFR"
      PROP_CHANGED=1
      # the camera safety net only counts crashes from here on (see camera_crash_check)
      if [ -n "$REAL_MFR" ] && [ "$REAL_MFR" != "$MFR" ]; then
        touch "$GLOBAL_STAMP" 2>/dev/null
        chmod 0644 "$GLOBAL_STAMP" 2>/dev/null
      fi
    fi
  elif [ "$CUR_M" = "$MFR" ] && [ -n "$REAL_MFR" ] && [ "$REAL_MFR" != "$MFR" ]; then
    # Updated without a reboot from a version that did not know this phone yet: that version wrote the
    # prop at boot. Put the phone's own value back now, and ask for a reboot, as a vendor part that is
    # already running may keep the old value until it starts again.
    "$RP" -n ro.product.manufacturer "$REAL_MFR"
    PROP_CHANGED=1
    touch "$REBOOT_FLAG" 2>/dev/null
    dlog "stock global (${STOCK_REASON:-?}): put ro.product.manufacturer back to $REAL_MFR, reboot asked"
  fi
  # No whole-phone change now (stock mode, or the keybox is the phone's own maker): from here on a camera crash is
  # not this module's doing, so the safety net stops counting crashes.
  if [ "$STOCK_GLOBAL_MFR" = "1" ] || [ -z "$REAL_MFR" ] || [ "$REAL_MFR" = "$MFR" ]; then
    rm -f "$GLOBAL_STAMP" 2>/dev/null
  fi
  CUR_A=$(getprop ro.product.manufacturer_for_attestation 2>/dev/null)
  if [ "$CUR_A" != "$ATTEST_MFR" ]; then
    "$RP" -n ro.product.manufacturer_for_attestation "$ATTEST_MFR"
    PROP_CHANGED=1
  fi
  # Android 17+: the per-process overrides for Duck Detector (see OVERRIDE_PROP). One for ro.product.manufacturer
  # on the phones that keep it stock, one for manufacturer_for_attestation wherever that prop is not the keybox's.
  # An override prop is never removed again: without the Zygisk part switching the lookup on, no process ever
  # reads it, and removing a prop leaves a hole in the prop area that detectors look for. Once it exists it is
  # kept equal to the keybox manufacturer, so it can never hold a third value.
  _sdk=$(getprop ro.build.version.sdk 2>/dev/null)
  case "$_sdk" in ''|*[!0-9]*) _sdk=0 ;; esac
  if [ "$_sdk" -ge "$OVERRIDE_MIN_SDK" ] && [ "$LKM_ONLY" != "1" ]; then
    _want_m=0; [ "$STOCK_GLOBAL_MFR" = "1" ] && _want_m=1
    _want_a=0; [ "$ATTEST_MFR" != "$MFR" ] && _want_a=1
    for _o in "$OVERRIDE_PROP:$_want_m" "$OVERRIDE_ATTEST_PROP:$_want_a"; do
      _op=${_o%:*}
      _cur=$(getprop "$_op" 2>/dev/null)
      if { [ "${_o##*:}" = "1" ] || [ -n "$_cur" ]; } && [ "$_cur" != "$MFR" ]; then
        "$RP" -n "$_op" "$MFR"
        dlog "override: $_op=$MFR (per-process, for detectors, SDK $_sdk)"
      fi
    done
  fi
  if [ "$SPOOF_VENDOR_MFR" = "1" ]; then
    CUR_V=$(getprop ro.product.vendor.manufacturer 2>/dev/null)
    [ "$CUR_V" != "$MFR" ] && "$RP" -n ro.product.vendor.manufacturer "$MFR"
  fi
fi
if [ "$1" = "--hot-apply" ] && [ "$PROP_CHANGED" = "1" ]; then
  write_boot_val "$HOT_APPLIED_FILE" "1"
fi

update_module_desc

dlog "apply mode=${1:-boot} zygisk=${ZYGISK_BACKEND:-missing} kb=$KB mfr=$MFR attest_mfr=$ATTEST_MFR real_mfr=${REAL_MFR:-none} rp=${RP:-none} vendor=$SPOOF_VENDOR_MFR stock_global=$STOCK_GLOBAL_MFR${STOCK_REASON:+ ($STOCK_REASON)}"

ENGINE_LOG="Zygisk ($ZYGISK_BACKEND)"
[ "$LKM_ONLY" = "1" ] && ENGINE_LOG="LKM (no Zygisk; the kernel patch gives apps the keybox's manufacturer)"
if [ "$1" = "--hot-apply" ]; then
  detect_pixel_camera
  IS_FIRST=0
  [ "$2" = "--first-install" ] && IS_FIRST=1
  HAS_WL=0
  if [ -f "$EXCLUDE_FILE" ] && grep -qE '^[a-zA-Z0-9._-]+$' "$EXCLUDE_FILE" 2>/dev/null; then
    HAS_WL=1
  fi
  [ "$(head -n 1 "$MODE_FILE" 2>/dev/null)" != white ] && HAS_WL=1
  CAM_CLEARED=0
  if [ "$IS_FIRST" = "0" ] && [ -s "$CAM_AUTO_FILE" ]; then
    AM_BIN=""
    if command -v am >/dev/null 2>&1; then
      AM_BIN="am"
    elif [ -x /system/bin/am ]; then
      AM_BIN="/system/bin/am"
    fi
    while IFS= read -r cp; do
      case "$cp" in
        ""|"#"*|"."|".."|*..*|*[!a-zA-Z0-9._-]*) continue ;;
      esac
      [ -n "$AM_BIN" ] && "$AM_BIN" force-stop "$cp" >/dev/null 2>&1
      rm -rf \
        "/data/user/0/$cp/cache/"* \
        "/data/user/0/$cp/code_cache/"* \
        "/data/user_de/0/$cp/cache/"* \
        "/data/user_de/0/$cp/code_cache/"* \
        "/sdcard/Android/data/$cp/cache/"* 2>/dev/null
      CAM_CLEARED=1
      dlog "hot-apply cleared Pixel Camera cache: $cp"
    done < "$CAM_AUTO_FILE"
  fi
  echo "$ENGINE_LOG: hot-updated mfr=$MFR from $KB" > "$LOG"
  MSG="Updated RKP mfr=$MFR for $ENGINE"
  EXTRA=""
  if [ "$IS_FIRST" = "0" ]; then
    [ "$CAM_CLEARED" = "1" ] && EXTRA="Pixel Camera restarted & cache cleared"
    if [ "$HAS_WL" = "1" ]; then
      EXTRA="${EXTRA:+$EXTRA; }restart whitelisted apps if needed"
    fi
  fi
  if [ -n "$EXTRA" ]; then
    echo "$MSG ($EXTRA)"
  else
    echo "$MSG"
  fi
else
  STOCK_LOG=""; [ "$STOCK_GLOBAL_MFR" = "1" ] && STOCK_LOG=", system manufacturer kept stock"
  [ -f "$CAM_CRASH_FILE" ] && [ "$STOCK_GLOBAL_MFR" = "1" ] && STOCK_LOG="$STOCK_LOG after a camera crash"
  echo "$ENGINE_LOG: mfr=$MFR from $KB (per-app, Pixel Camera excluded${STOCK_LOG})" > "$LOG"
fi
