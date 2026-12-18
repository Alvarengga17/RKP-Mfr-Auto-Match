#!/system/bin/sh
# rkpvb_jstr_diag_v2.sh - feasibility test: can the manufacturer spoof move into the kernel object?
# v2: finds Build.MANUFACTURER as well as MANUFACTURER_FOR_ATTESTATION (v1 found only the second on HyperOS 3, where two
#     fields sit between it and MODEL and BRAND holds the same text).
#
# Android sets Build.MANUFACTURER once, in zygote64, and every app inherits that String at the same address. If it can
# be found there and rewritten in one app's own copy of the page, the kernel object can give each app its own
# manufacturer at start, with no Zygisk code in the app. This script checks that on this phone. Nothing is changed
# outside the one app the test mode names, and that app only until it is closed.
#
#   su -c sh /data/adb/modules/rkp_mfr_auto/rkpvb_jstr_diag_v2.sh              report (changes nothing)
#   su -c sh /data/adb/modules/rkp_mfr_auto/rkpvb_jstr_diag_v2.sh test <pkg> [value]
#        restart <pkg>, rewrite its Build manufacturer to <value> (default: a test value of the same length class),
#        then see what it holds; open the app and look at the manufacturer it shows
#
# The result goes to /sdcard/Download/rkpvb_jstr_diag_v2.txt (also printed here).
MODE=${1:-report}; PKG=$2; NEW=$3
MODDIR="${0%/*}"; [ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/rkp_mfr_auto
. "$MODDIR/paths.sh" || exit 1   # where the module keeps its files: one folder, see paths.sh
H="$MODDIR/lkm/helper/arm64-v8a/rkpvb_jstr"
OUT=${JSTR_DIAG_OUT:-/sdcard/Download/rkpvb_jstr_diag_v2.txt}
[ -d "${OUT%/*}" ] || OUT=/storage/emulated/0/Download/rkpvb_jstr_diag_v2.txt
: > "$OUT" 2>/dev/null || OUT=/data/local/tmp/rkpvb_jstr_diag_v2.txt
log() { printf '%s\n' "$*" | tee -a "$OUT"; }
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

[ "$(id -u)" = 0 ] || { echo "Run it as root: su -c sh $0"; exit 1; }
[ -x "$H" ] || chmod 0755 "$H" 2>/dev/null
[ -f "$H" ] || { log "rkpvb_jstr helper missing ($H): flash the test build of the feat/lkm-spoof branch"; exit 1; }

log "== rkpvb_jstr_diag_v2 $(date '+%Y-%m-%d %H:%M:%S') mode=$MODE =="
log "module=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)"
log "android=$(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk) kernel=$(uname -r) page=$(getconf PAGESIZE 2>/dev/null)"
log "gc: uffd=$(getprop ro.dalvik.vm.enable_uffd_gc) uffd2=$(getprop persist.device_config.runtime_native_boot.enable_uffd_gc_2) heapsize=$(getprop dalvik.vm.heapsize)"
MFR=$(getprop ro.product.manufacturer)
REAL=$(head -n 1 $RKP_STATE/real_mfr 2>/dev/null)
KB=$(head -n 1 $RKP_STATE/mfr 2>/dev/null)
log "props: manufacturer=$MFR attestation=$(getprop ro.product.manufacturer_for_attestation) vendor=$(getprop ro.product.vendor.manufacturer)"
log "module: real=$REAL keybox=$KB stock_global=$(grep -c '^STOCK_GLOBAL_MFR=1' $RKP_STATE/conf 2>/dev/null)"

Z=$(pidof zygote64 2>/dev/null); [ -n "$Z" ] || Z=$(pidof zygote 2>/dev/null); Z=${Z%% *}
[ -n "$Z" ] || { log "zygote64 not found"; exit 1; }
log "zygote64 pid=$Z since $(stat -c %y /proc/$Z 2>/dev/null | cut -c1-19)"
log "-- ART mappings read (size, name) --"
n=0
while read -r range perms off dev inode name; do
  case "$name" in "[anon:dalvik-"*space*|"[anon:dalvik-"*.art*|*.art) ;; *) continue ;; esac
  case "$name" in *bitmap*|*from-space*|*mark*) continue ;; esac
  n=$((n + 1)); [ "$n" -gt 40 ] && break
  log "  $(( (0x${range#*-} - 0x${range%-*}) / 1024 )) KB  $perms  $name"
done < /proc/$Z/maps

# The Build values zygote holds: the manufacturer then MODEL (the helper finds MODEL right after it), then others.
MODEL=$(getprop ro.product.model)
EVID=""
for p in ro.product.device ro.product.brand ro.product.name ro.product.board ro.hardware; do
  v=$(getprop "$p"); [ -n "$v" ] && EVID="$EVID
$v"
done
FIELDS=""; KLASS=""; OLD=""
for m in "$MFR" "$KB" "$REAL" "$(getprop ro.product.vendor.manufacturer)"; do
  [ -n "$m" ] || continue
  case " $TRIED " in *" $m "*) continue ;; esac
  TRIED="$TRIED $m"
  log "-- find: manufacturer \"$m\", model \"$MODEL\" --"
  set -- "$m" "$MODEL"
  OLDIFS=$IFS; IFS='
'
  for v in $EVID; do [ "$v" != "$m" ] && set -- "$@" "$v"; done
  IFS=$OLDIFS
  t0=$(date +%s)
  r=$("$H" find "$Z" "$@" 2>&1)
  printf '%s\n' "$r" | tee -a "$OUT"
  log "  (took $(( $(date +%s) - t0 )) s)"
  if [ "$(kv JSTR_FIND "$r")" = ok ]; then
    FIELDS=$(printf '%s\n' "$r" | sed -n 's/^JSTR_FIELD=\([^:]*:[^:]*\):.*/\1/p' | tr '\n' ' ')
    KLASS=$(kv JSTR_KLASS "$r"); OLD=$m
    break
  fi
done
if [ -z "$FIELDS" ]; then
  log "VERDICT: Build.MANUFACTURER's String was not found in zygote64. Send this file."
  exit 0
fi
log "found: old=\"$OLD\" klass=$KLASS fields=$FIELDS"

if [ "$MODE" != test ]; then
  # what the running apps hold: the same String (nothing set it) or another one (a Zygisk module set the field)
  log "-- running apps (children of zygote64) --"
  n=0; same=0; repl=0
  ps -A -o PID,PPID,NAME 2>/dev/null | awk -v z="$Z" 'NR > 1 && $2 == z { print $1, $3 }' > "$OUT.ps"
  while read -r pid name; do
    [ "$n" -ge 60 ] && break
    [ -n "$name" ] || continue
    n=$((n + 1))
    # shellcheck disable=SC2086
    c=$("$H" check "$pid" "$KLASS" $FIELDS 2>/dev/null | grep '^JSTR_SEEN=' | sed 's/^JSTR_SEEN=0x[0-9a-f]*|//' | tr '\n' ' ')
    case "$c" in *replaced*) repl=$((repl + 1)) ;; *same*) same=$((same + 1)) ;; esac
    log "  $name: $c"
  done < "$OUT.ps"
  rm -f "$OUT.ps"
  log "apps: $n, untouched (zygote's String): $same, set by a Zygisk module: $repl"
  log "VERDICT: found. Next: run the test mode on an app that shows the manufacturer, for example:"
  log "  su -c sh $MODDIR/rkpvb_jstr_diag_v2.sh test <package>"
  exit 0
fi

# ---- test mode: one app ----
case "$PKG" in ''|*[!A-Za-z0-9._]*) log "test: give a package name"; exit 1 ;; esac
fits() { [ $(( (16 + ${#1} + 7) / 8 )) -eq $(( (16 + ${#OLD} + 7) / 8 )) ]; }
if [ -z "$NEW" ]; then
  # a value that plainly comes from the test when the app shows it
  for c in RKPtest RKPtest-mfr; do [ "$c" != "$OLD" ] && fits "$c" && { NEW=$c; break; }; done
fi
fits "$NEW" || { log "test: \"$NEW\" does not fit where \"$OLD\" is (lengths 1-8, 9-16, ... share a size)"; exit 1; }
log "-- test: $PKG, \"$OLD\" -> \"$NEW\" --"
am force-stop "$PKG" 2>/dev/null
sleep 1
monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 &
pid=""; i=0; end=$(( $(date +%s) + 15 ))
while [ -z "$pid" ] && [ "$(date +%s)" -lt "$end" ]; do pid=$(pidof "$PKG" 2>/dev/null); pid=${pid%% *}; i=$((i + 1)); done
[ -n "$pid" ] || { log "test: $PKG did not start"; exit 1; }
# shellcheck disable=SC2086
r=$("$H" patch "$pid" "$KLASS" "$OLD" "$NEW" $FIELDS 2>&1)
printf '%s\n' "$r" | tee -a "$OUT"
log "  (patched after $i polls)"
sleep 3
# shellcheck disable=SC2086
c=$("$H" check "$pid" "$KLASS" $FIELDS 2>&1)
printf '%s\n' "$c" | tee -a "$OUT"
if printf '%s\n' "$c" | grep -q "|same|$NEW\$"; then
  log "VERDICT: $PKG reads \"$NEW\" through Build now. Look at the manufacturer the app shows, then send this file."
elif printf '%s\n' "$c" | grep -q '|replaced|'; then
  log "VERDICT: a Zygisk module set Build.MANUFACTURER in $PKG after the rewrite (it gets its own String there). Try an app this module leaves alone."
else
  log "VERDICT: the rewrite did not hold in $PKG. Send this file."
fi
log "Close $PKG to undo (its next start has zygote's value again)."
