#!/system/bin/sh
MODDIR="${0%/*}"
. "$MODDIR/paths.sh" || exit 1   # where the module keeps its files: one folder, see paths.sh

BB=""
for _b in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
  [ -x "$_b" ] && { BB="$_b"; break; }
done
run_pfs() {
  if [ -n "$BB" ]; then "$BB" sh "$MODDIR/post-fs-data.sh" "$@"; else sh "$MODDIR/post-fs-data.sh" "$@"; fi
}

# Wait for PackageManagerService after boot, then check for Pixel Camera (real Pixel / Pixel based ROM only)
# regardless of cloned package names.
i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$i" -lt 60 ]; do
  sleep 2
  i=$((i + 1))
done
sleep 3

run_pfs --scan-cams >/dev/null 2>&1

# Opt-in only: auto-load the Duck-only RKP vb_state kernel object at boot. OFF by
# default; turn it on by creating the flag (WebUI, or by hand), and only after it
# has been verified with a manual `rkpvb_lkm.sh load`. zygote must be up for the
# VA helper, which is why this runs here (late), not in post-fs-data. The boot
# mode retries for about a minute, records its result for the WebUI, and switches
# itself off if the previous boot died while loading the object (bootloop guard,
# see cmd_boot in rkpvb_lkm.sh). Background, so the camera watch below starts now.
if [ -f "$RKP_STATE/vb_lkm_auto" ] && [ -f "$MODDIR/rkpvb_lkm.sh" ]; then
  sh "$MODDIR/rkpvb_lkm.sh" boot >/dev/null 2>&1 &
fi

# Camera safety net, live part (camera_crash_check in post-fs-data.sh has the rules). While ro.product.manufacturer
# is changed for the whole phone, watch the crash dump folder. When a camera service crashes, switch this phone to
# keeping its own manufacturer at once (a hot apply), so the camera service starts again with the value it expects,
# without waiting for the next boot. Event driven with busybox inotifyd (sleeps until a dump is written); without
# it, the folder is looked at every 30 seconds. Ends as soon as the phone is switched or keeps its own value anyway.
CONF=$RKP_STATE/conf
CAM_CRASH_FILE=$RKP_STATE/cam_crash
GLOBAL_STAMP=$RKP_STATE/global_since
TDIR=/data/tombstones
WTMP=$RKP_TMP

watch_needed() {
  [ -f "$CAM_CRASH_FILE" ] && return 1
  [ -f "$GLOBAL_STAMP" ] || return 1
  grep -qx 'STOCK_GLOBAL_MFR=1' "$CONF" 2>/dev/null && return 1
  [ -d "$TDIR" ]
}
# true once the phone has been switched
cam_check() {
  sleep 2   # let the crash dump be written out
  case "$(run_pfs --cam-check 2>/dev/null)" in
    *CAM_CRASH=1*) run_pfs --hot-apply >/dev/null 2>&1; return 0 ;;
  esac
  return 1
}

watch_needed || exit 0
mkdir -p "$WTMP" 2>/dev/null
if [ -n "$BB" ] && "$BB" --list 2>/dev/null | grep -qx inotifyd; then
  FIFO="$WTMP/camwatch.fifo"
  rm -f "$FIFO"
  if mkfifo "$FIFO" 2>/dev/null || "$BB" mkfifo "$FIFO" 2>/dev/null; then
    # n = created, w = written and closed, y = moved in; one line per event: "n<TAB>/data/tombstones<TAB>tombstone_03"
    "$BB" inotifyd - "$TDIR:nwy" > "$FIFO" 2>/dev/null &
    IPID=$!
    while IFS= read -r ev; do
      case "$ev" in *tombstone_[0-9]*.pb) continue ;; *tombstone_[0-9]*) ;; *) continue ;; esac
      cam_check && break
      watch_needed || break
    done < "$FIFO"
    kill "$IPID" 2>/dev/null
    rm -f "$FIFO"
    exit 0
  fi
fi
MARK="$WTMP/camwatch.mark"
touch "$MARK"
while watch_needed; do
  sleep 30
  for _t in "$TDIR"/tombstone_*; do
    [ -f "$_t" ] && [ "$_t" -nt "$MARK" ] || continue
    touch "$MARK"
    cam_check && break 2
    break
  done
done
rm -f "$MARK"
exit 0
