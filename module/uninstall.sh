#!/system/bin/sh
# Called by Magisk / KernelSU / APatch when the module is removed.
#
# resetprop changes are not persistent, so the props return to their stock
# values after the next reboot. Remove the runtime state this module created.
# the kernel manufacturer path's keeper (rkpvb_lkm.sh keep), if it runs
_kp=$(cat /data/adb/rkp_mfr_auto.mfr_keep.pid 2>/dev/null)
[ -n "$_kp" ] && grep -q rkpvb_lkm "/proc/$_kp/cmdline" 2>/dev/null && kill "$_kp" 2>/dev/null
rm -f /data/adb/rkp_mfr_auto.conf \
      /data/adb/rkp_mfr_auto.mfr \
      /data/adb/rkp_mfr_auto.real_mfr \
      /data/adb/rkp_mfr_auto.exclude \
      /data/adb/rkp_mfr_auto.mode \
      /data/adb/rkp_mfr_auto.mode_migrated \
      /data/adb/rkp_mfr_auto.mode_notice \
      /data/adb/rkp_mfr_auto.cam_auto \
      /data/adb/rkp_mfr_auto.cam_auto.tmp \
      /data/adb/rkp_mfr_auto.reboot \
      /data/adb/rkp_mfr_auto.dev \
      /data/adb/rkp_mfr_auto.cross \
      /data/adb/rkp_mfr_auto.strongbox_ack \
      /data/adb/rkp_mfr_auto.applist_warn_ack \
      /data/adb/rkp_mfr_auto.protected \
      /data/adb/rkp_mfr_auto.update.log \
      /data/adb/rkp_mfr_auto.update_autocheck \
      /data/adb/rkp_mfr_auto.update_cache.json \
      /data/adb/rkp_mfr_auto.update_later \
      /data/adb/rkp_mfr_auto.boot_dbg \
      /data/adb/rkp_mfr_auto.idle_idx \
      /data/adb/rkp_mfr_auto.hot_applied \
      /data/adb/rkp_mfr_auto.cam_crash \
      /data/adb/rkp_mfr_auto.global_since \
      /data/adb/rkp_mfr_auto.vb_lkm_auto \
      /data/adb/rkp_mfr_auto.vb_lkm_boot \
      /data/adb/rkp_mfr_auto.vb_lkm_guard \
      /data/adb/rkp_mfr_auto.vb_lkm_loaded \
      /data/adb/rkp_mfr_auto.vb_lkm_reload \
      /data/adb/rkp_mfr_auto.lkm_only \
      /data/adb/rkp_mfr_auto.lkm_mode \
      /data/adb/rkp_mfr_auto.vb_apps \
      /data/adb/rkp_mfr_auto.vb_apps_off \
      /data/adb/rkp_mfr_auto.vb_lkm_kmi \
      /data/adb/rkp_mfr_auto.picker \
      /data/adb/rkp_mfr_auto.mfr_kmap \
      /data/adb/rkp_mfr_auto.vb_mfr_off \
      /data/adb/rkp_mfr_auto.mfr_state \
      /data/adb/rkp_mfr_auto.mfr_test \
      /data/adb/rkp_mfr_auto.mfr_keep.pid \
      /data/adb/rkp_mfr_auto.open_hint \
      /data/adb/rkp_mfr_auto.log
rm -f /data/adb/rkp_mfr_auto.seen.* /data/adb/rkp_mfr_auto.cam_auto.*.tmp /data/adb/rkp_mfr_auto.cross.tmp /data/adb/rkp_mfr_auto.*.restore.tmp
rm -rf /data/adb/rkp_mfr_auto_export /data/adb/rkp_mfr_auto_backup /data/adb/rkp_mfr_auto_tmp /data/adb/rkp_mfr_auto_lkm /data/adb/rkp_mfr_auto_bg
rm -f /data/adb/rkp_mfr_auto.update.note /data/adb/rkp_mfr_auto.update.progress /data/adb/rkp_mfr_auto.update.progress.rc
rm -f /dev/.rkp_mfr_auto_boot_dbg /dev/.rkp_mfr_auto_idle_idx \
      /data/local/tmp/rkp_mfr_auto_update.zip /data/local/tmp/rkp_mfr_auto_update.zip.part \
      /data/local/tmp/omk_control_install.zip /data/local/tmp/omk_control_install.zip.json
exit 0
