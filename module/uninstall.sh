#!/system/bin/sh
# Called by Magisk / KernelSU / APatch when the module is removed.
#
# resetprop changes are not persistent, so the props return to their stock
# values after the next reboot. Remove the runtime state this module created:
# its folder (paths.sh), plus anything an older version left loose in /data/adb.
MODDIR="${0%/*}"
if [ -f "$MODDIR/paths.sh" ]; then
  . "$MODDIR/paths.sh"
else   # a half-removed module: the folder is still where paths.sh puts it
  RKP_ADB=/data/adb; RKP_HOME=/data/adb/rkp_mfr_auto; RKP_STATE="$RKP_HOME/state"
  rkp_remove_all() { rm -rf "$RKP_HOME" "$RKP_ADB"/rkp_mfr_auto.* "$RKP_ADB"/rkp_mfr_auto_backup "$RKP_ADB"/rkp_mfr_auto_bg \
                            "$RKP_ADB"/rkp_mfr_auto_export "$RKP_ADB"/rkp_mfr_auto_lkm "$RKP_ADB"/rkp_mfr_auto_tmp 2>/dev/null; }
fi
# the kernel manufacturer path's keeper (rkpvb_lkm.sh keep), if it runs (new place first, then an older version's)
for _pf in "$RKP_STATE/mfr_keep.pid" "$RKP_ADB/rkp_mfr_auto.mfr_keep.pid"; do
  _kp=$(cat "$_pf" 2>/dev/null)
  [ -n "$_kp" ] && grep -q rkpvb_lkm "/proc/$_kp/cmdline" 2>/dev/null && kill "$_kp" 2>/dev/null
done
rkp_remove_all
rm -f /dev/.rkp_mfr_auto_boot_dbg /dev/.rkp_mfr_auto_idle_idx \
      /data/local/tmp/rkp_mfr_auto_update.zip /data/local/tmp/rkp_mfr_auto_update.zip.part \
      /data/local/tmp/omk_control_install.zip /data/local/tmp/omk_control_install.zip.json
exit 0
