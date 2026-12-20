#!/system/bin/sh
# Where this module keeps its own files: one folder, /data/adb/rkp_mfr_auto (0700), instead of about fifty loose
# /data/adb/rkp_mfr_auto.<name> files and five rkp_mfr_auto_<name> folders next to everything else in /data/adb.
#
# Sourced by every script ( . "$MODDIR/paths.sh" ). The same paths live in two places that cannot source this file;
# keep them in step: module/webroot/index.html (RKP_HOME and the constants below it) and zygisk/jni/main.cpp (kMfrPath and the paths after it).
# The OhMyKeymint WebUI addon reads a few of these files too (mfr, real_mfr, update.note, vb_apps, open_hint).
#
# The caller may set RKP_ADB first (a test points it at a temp folder); the default is the real /data/adb.
#
#   state/   settings and run-time state, one file per name (was /data/adb/rkp_mfr_auto.<name>)
#   logs/    the debug log and the updater's output (was rkp_mfr_auto.log*, rkp_mfr_auto.update.log*)
#   lkm/ backup/ bg/ export/ tmp/   were rkp_mfr_auto_lkm, _backup, _bg, _export, _tmp
#
# Nothing in the folder is reachable by anyone but root: the folder itself is 0700, so a file's own mode does not
# matter (KernelSU runs module scripts with umask 0, which made some files 0666 when they sat in /data/adb itself).

RKP_ADB="${RKP_ADB:-/data/adb}"
RKP_HOME="$RKP_ADB/rkp_mfr_auto"
RKP_STATE="$RKP_HOME/state"
RKP_LOGS="$RKP_HOME/logs"
RKP_LKM="$RKP_HOME/lkm"
RKP_BACKUP="$RKP_HOME/backup"
RKP_BG="$RKP_HOME/bg"
RKP_EXPORT="$RKP_HOME/export"
RKP_TMP="$RKP_HOME/tmp"

# Make the folder and its subfolders, root only. Cheap and safe to call from every script.
rkp_dirs() {
  mkdir -p "$RKP_STATE" "$RKP_LOGS" "$RKP_LKM" "$RKP_BACKUP" "$RKP_BG" "$RKP_EXPORT" "$RKP_TMP" 2>/dev/null
  chmod 0700 "$RKP_HOME" "$RKP_STATE" "$RKP_LOGS" "$RKP_LKM" "$RKP_BACKUP" "$RKP_BG" "$RKP_EXPORT" "$RKP_TMP" 2>/dev/null
  return 0   # a folder that cannot be made shows up where it is used; loading this file must not fail over it
}

# The new place of an old top-level name: the part after "rkp_mfr_auto." for files, after "rkp_mfr_auto_" for folders.
rkp_new_path() {
  case "$1" in
    log|log.*|update.log|update.log.*) echo "$RKP_LOGS/$1" ;;
    *) echo "$RKP_STATE/$1" ;;
  esac
}

# Move the old top-level files and folders into the folder. One line per change goes to stdout, for the caller's log.
#   rkp_migrate          at boot: move what is still loose, drop the links an install left (see below)
#   rkp_migrate bridge   at install: move everything, and leave a link at each old name pointing to the new place,
#                        because the version being replaced keeps running from the old names until the reboot
#                        (this update changes the Zygisk library, so it never goes live without one)
# A file whose new place already exists is not moved over it: the new one is newer, the old one is deleted. Safe to run
# any number of times; a second run finds nothing to do.
rkp_migrate() {
  _rm_bridge=1; [ "$1" = bridge ] && _rm_bridge=0
  rkp_dirs
  for _o in "$RKP_ADB"/rkp_mfr_auto.* "$RKP_ADB"/rkp_mfr_auto_backup "$RKP_ADB"/rkp_mfr_auto_bg \
            "$RKP_ADB"/rkp_mfr_auto_export "$RKP_ADB"/rkp_mfr_auto_lkm "$RKP_ADB"/rkp_mfr_auto_tmp; do
    [ -e "$_o" ] || [ -L "$_o" ] || continue
    case "$_o" in
      "$RKP_ADB"/rkp_mfr_auto.*) _n=${_o#"$RKP_ADB"/rkp_mfr_auto.}; [ -n "$_n" ] || { rm -f "$_o"; continue; }
                                 _new=$(rkp_new_path "$_n") ;;
      *) _new="$RKP_HOME/${_o#"$RKP_ADB"/rkp_mfr_auto_}" ;;
    esac
    if [ -L "$_o" ]; then   # a link an install left: gone at boot, kept at install
      [ "$_rm_bridge" = 1 ] && rm -f "$_o" && echo "removed link $_o"
      continue
    fi
    if [ -d "$_o" ]; then
      for _c in "$_o"/* "$_o"/.[!.]*; do
        [ -e "$_c" ] || [ -L "$_c" ] || continue
        if [ -e "$_new/${_c##*/}" ]; then rm -rf "$_c"; else mv -f "$_c" "$_new/" 2>/dev/null || cp -a "$_c" "$_new/"; fi
      done
      rm -rf "$_o"
    elif [ -e "$_new" ]; then
      rm -f "$_o"
    else
      mv -f "$_o" "$_new" 2>/dev/null || { cp -p "$_o" "$_new" && rm -f "$_o"; }
    fi
    chmod -R go-rwx "$_new" 2>/dev/null
    echo "moved $_o -> $_new"
    [ "$_rm_bridge" = 0 ] && ln -s "$_new" "$_o" 2>/dev/null
  done
}

# Everything this module ever kept in /data/adb, old and new layout, for uninstall.
rkp_remove_all() {
  rm -rf "$RKP_HOME" "$RKP_ADB"/rkp_mfr_auto.* "$RKP_ADB"/rkp_mfr_auto_backup "$RKP_ADB"/rkp_mfr_auto_bg \
         "$RKP_ADB"/rkp_mfr_auto_export "$RKP_ADB"/rkp_mfr_auto_lkm "$RKP_ADB"/rkp_mfr_auto_tmp 2>/dev/null
}

rkp_dirs
