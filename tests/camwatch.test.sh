#!/bin/sh
# Fixture test for the live part of the camera safety net in module/service.sh: while ro.product.manufacturer is
# changed for the whole phone, a new camera crash dump makes it run post-fs-data.sh --cam-check and then --hot-apply.
# service.sh is copied in with its /data paths pointed to a temp folder; post-fs-data.sh is a stand-in that logs its
# calls. Two runs: with a busybox that has inotifyd (played by inotifywait, when this PC has it) and without one (the
# 30 second look, shortened here).
cd "$(dirname "$0")/.."
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d)
PIDS=""
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$T"' EXIT

setup() {  # setup with-inotifyd|without
  rm -rf "$T/data" "$T/mod" "$T/bin"
  mkdir -p "$T/data/adb/rkp_mfr_auto/state" "$T/data/adb/rkp_mfr_auto/logs" "$T/data/adb/ksu/bin" "$T/data/tombstones" "$T/mod" "$T/bin"
  printf 'SPOOF_VENDOR_MFR=0\nSTOCK_GLOBAL_MFR=0\nDEBUG_LOG=0\n' > "$T/data/adb/rkp_mfr_auto/state/conf"
  touch -d "2026-01-01 00:00:00" "$T/data/adb/rkp_mfr_auto/state/global_since"
  sed -e "s#/data/#$T/data/#g" -e "s#sleep 30#sleep 1#; s#^sleep 3\$#sleep 0#" module/service.sh > "$T/mod/service.sh"
  sed -e "s#/data/#$T/data/#g" module/paths.sh > "$T/mod/paths.sh"
  # stand-in post-fs-data.sh: --cam-check marks on any dump naming a camera provider, like the real one
  cat > "$T/mod/post-fs-data.sh" <<EOF
echo "\$*" >> "$T/calls"
case "\$1" in
  --cam-check)
    if grep -l "camera.provider" "$T/data/tombstones"/tombstone_* 2>/dev/null | grep -qv '\.pb\$'; then
      echo x > "$T/data/adb/rkp_mfr_auto/state/cam_crash"; echo CAM_CRASH=1
    else echo CAM_CRASH=0; fi ;;
  --hot-apply) sed -i 's/STOCK_GLOBAL_MFR=0/STOCK_GLOBAL_MFR=1/' "$T/data/adb/rkp_mfr_auto/state/conf" ;;
esac
EOF
  printf '#!/bin/sh\n[ "$1" = sys.boot_completed ] && echo 1\nexit 0\n' > "$T/bin/getprop"
  if [ "$1" = with-inotifyd ]; then
    # busybox stand-in: "inotifyd - DIR:MASK" prints "n<TAB>DIR<TAB>file" lines, as busybox does
    cat > "$T/data/adb/ksu/bin/busybox" <<'EOF'
#!/bin/sh
case "$1" in
  --list) echo sh; echo inotifyd ;;
  sh) shift; exec sh "$@" ;;
  mkfifo) shift; exec mkfifo "$@" ;;
  inotifyd) exec inotifywait -q -m -e create,close_write,moved_to --format "n	%w	%f" "${3%:*}" ;;
esac
EOF
  else
    printf '#!/bin/sh\ncase "$1" in --list) echo sh ;; sh) shift; exec sh "$@" ;; esac\n' > "$T/data/adb/ksu/bin/busybox"
  fi
  chmod 755 "$T/bin/getprop" "$T/data/adb/ksu/bin/busybox"
  : > "$T/calls"
}
start() { PATH="$T/bin:$PATH" sh "$T/mod/service.sh" >/dev/null 2>&1 & SPID=$!; PIDS="$PIDS $SPID"; sleep 2; }
waitfor() { _i=0; while [ "$_i" -lt "$2" ]; do eval "$1" && return 0; sleep 1; _i=$((_i + 1)); done; return 1; }
alive() { kill -0 "$SPID" 2>/dev/null; }

for mode in with-inotifyd without; do
  if [ "$mode" = with-inotifyd ] && ! command -v inotifywait >/dev/null 2>&1; then
    echo "skip $mode (no inotifywait on this PC)"; continue
  fi
  setup "$mode"
  start
  chk "[$mode] keeps watching while the prop is changed" 'alive'
  printf 'pid: 1, name: sf  >>> /system/bin/surfaceflinger <<<\n' > "$T/data/tombstones/tombstone_00"
  waitfor 'grep -q -- --cam-check "$T/calls"' 8
  chk "[$mode] another crash is checked, nothing switched" '! grep -q -- --hot-apply "$T/calls" && alive'
  printf 'pid: 2, name: p  >>> /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64 <<<\n' > "$T/data/tombstones/tombstone_01"
  chk "[$mode] a camera crash switches the phone (hot apply)" 'waitfor "grep -q -- --hot-apply \"$T/calls\"" 10'
  chk "[$mode] the watcher ends after that" 'waitfor "! alive" 6'
  chk "[$mode] no helper left running" '! pgrep -f "inotifywait.*$T" >/dev/null 2>&1'
  chk "[$mode] nothing left in the temp folder" '[ -z "$(ls -A "$T/data/adb/rkp_mfr_auto/tmp" 2>/dev/null)" ]'
done

# no watcher when there is nothing to watch for
setup without
rm -f "$T/data/adb/rkp_mfr_auto/state/global_since"
start
chk "no stamp (the prop is not changed): service.sh ends at once" 'waitfor "! alive" 3'
setup without
echo x > "$T/data/adb/rkp_mfr_auto/state/cam_crash"
start
chk "already marked: service.sh ends at once" 'waitfor "! alive" 3'

[ "$fail" = 0 ] && echo "ALL OK" || { echo "SOME FAILED"; exit 1; }
