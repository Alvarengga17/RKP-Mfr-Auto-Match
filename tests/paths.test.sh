#!/bin/sh
# The module's files in one folder (module/paths.sh): what an older version left loose in /data/adb is moved into
# /data/adb/rkp_mfr_auto at install (with links left at the old names for the version still running) and at boot
# (links dropped), nothing is lost or overwritten, a second run does nothing, and uninstall leaves nothing behind.
cd "$(dirname "$0")/.."
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
A="$T/adb"; H="$A/rkp_mfr_auto"
mig() { ( RKP_ADB="$A"; . module/paths.sh; rkp_migrate "$@" ); }
old() {   # an older version's layout: loose files (one world-writable, as KernelSU's umask 0 left them) and folders
  rm -rf "$A"; mkdir -p "$A/rkp_mfr_auto_lkm" "$A/rkp_mfr_auto_backup/sub" "$A/rkp_mfr_auto_tmp" "$A/modules/rkp_mfr_auto"
  echo Google > "$A/rkp_mfr_auto.mfr"; echo DEBUG_LOG=1 > "$A/rkp_mfr_auto.conf"; echo loaded > "$A/rkp_mfr_auto.vb_lkm_boot"
  chmod 0666 "$A/rkp_mfr_auto.vb_lkm_boot"
  echo line > "$A/rkp_mfr_auto.log"; echo up > "$A/rkp_mfr_auto.update.log"; echo seen > "$A/rkp_mfr_auto.seen.123"
  echo ko > "$A/rkp_mfr_auto_lkm/made.ko"; echo bk > "$A/rkp_mfr_auto_backup/sub/exclude.1"
  echo other > "$A/ksud"   # not ours: must stay
}
mode() { stat -c %a "$1" 2>/dev/null; }

# --- boot: everything moves into the folder
old; out=$(mig)
chk "state files: in state/" '[ "$(cat "$H/state/mfr")" = Google ] && [ -f "$H/state/conf" ] && [ -f "$H/state/seen.123" ]'
chk "logs: in logs/" '[ "$(cat "$H/logs/log")" = line ] && [ "$(cat "$H/logs/update.log")" = up ]'
chk "folders: their contents in the subfolders" '[ -f "$H/lkm/made.ko" ] && [ -f "$H/backup/sub/exclude.1" ]'
chk "nothing of ours left loose" '[ -z "$(ls -d "$A"/rkp_mfr_auto.* "$A"/rkp_mfr_auto_* 2>/dev/null)" ]'
chk "the module folder and other files untouched" '[ -d "$A/modules/rkp_mfr_auto" ] && [ -f "$A/ksud" ]'
chk "the folder is root-only (700)" '[ "$(mode "$H")" = 700 ] && [ "$(mode "$H/state")" = 700 ] && [ "$(mode "$H/lkm")" = 700 ]'
chk "a world-writable file is not any more" '[ "$(mode "$H/state/vb_lkm_boot")" = 600 ]'
chk "each move is reported" 'printf "%s\n" "$out" | grep -q "^moved $A/rkp_mfr_auto.mfr -> $H/state/mfr$"'
chk "a second run does nothing" '[ -z "$(mig)" ]'

# --- an old file next to a newer one: the newer one is kept
old; mkdir -p "$H/state"; echo OnePlus > "$H/state/mfr"; mig >/dev/null
chk "newer one kept" '[ "$(cat "$H/state/mfr")" = OnePlus ] && [ ! -e "$A/rkp_mfr_auto.mfr" ]'

# --- install: moved, with a link at each old name for the version still running
old; mig bridge >/dev/null
chk "install: moved" '[ "$(cat "$H/state/mfr")" = Google ] && [ -f "$H/lkm/made.ko" ]'
chk "install: the old names still work (links)" '[ -L "$A/rkp_mfr_auto.mfr" ] && [ "$(cat "$A/rkp_mfr_auto.mfr")" = Google ] && [ -f "$A/rkp_mfr_auto_lkm/made.ko" ]'
echo Sony > "$A/rkp_mfr_auto.mfr"
chk "install: a write by the old version lands in the folder" '[ "$(cat "$H/state/mfr")" = Sony ]'
chk "install again: no change" '[ -z "$(mig bridge | grep "^moved")" ]'
out=$(mig)
chk "boot: the links are gone" '[ -z "$(ls -d "$A"/rkp_mfr_auto.* "$A"/rkp_mfr_auto_* 2>/dev/null)" ]'
chk "boot: the data stayed" '[ "$(cat "$H/state/mfr")" = Sony ] && [ -f "$H/lkm/made.ko" ]'
chk "boot: reports the links" 'printf "%s\n" "$out" | grep -q "^removed link $A/rkp_mfr_auto.mfr$"'

# --- uninstall: the folder and any old leftovers go, nothing else
old; mig >/dev/null; echo again > "$A/rkp_mfr_auto.cross"
mkdir -p "$T/mod"; cp module/uninstall.sh module/paths.sh "$T/mod/"
RKP_ADB="$A" sh "$T/mod/uninstall.sh"
chk "uninstall: nothing of ours left" '[ ! -e "$H" ] && [ -z "$(ls -d "$A"/rkp_mfr_auto.* "$A"/rkp_mfr_auto_* 2>/dev/null)" ]'
chk "uninstall: other files stay" '[ -f "$A/ksud" ] && [ -d "$A/modules/rkp_mfr_auto" ]'

# --- one place for the paths: no script, the WebUI or the Zygisk part spells an old top-level path
chk "no old paths in the scripts" '[ -z "$(grep -nE "/data/adb/rkp_mfr_auto[._]|ADB(_DIR)?/rkp_mfr_auto[._]" module/*.sh | grep -v "^module/paths.sh:" | grep -v "^module/uninstall.sh:")" ]'
chk "no old paths in the WebUI" '! grep -qE "/data/adb/rkp_mfr_auto[._]" module/webroot/index.html'
chk "no old paths in the Zygisk part" '! grep -qE "\"/data/adb/rkp_mfr_auto[._]" zygisk/jni/main.cpp'
chk "Zygisk reads state/ and logs/ where paths.sh puts them" 'grep -q "\"/data/adb/rkp_mfr_auto/state/mfr\"" zygisk/jni/main.cpp && grep -q "\"/data/adb/rkp_mfr_auto/logs/log\"" zygisk/jni/main.cpp'
chk "the WebUI's folder is paths.sh's" 'grep -q "var RKP_HOME = \"/data/adb/rkp_mfr_auto\";" module/webroot/index.html'
chk "the boot run moves files, other runs do not" 'grep -q "^if \[ -z \"\$1\" \]; then" module/post-fs-data.sh && grep -q "rkp_migrate)$" module/post-fs-data.sh'
chk "a hot install copies paths.sh too" 'grep -q "cp -f \"\$MODPATH/paths.sh\" \"\$LIVE_DIR/paths.sh\"" module/customize.sh'
chk "the installer moves with links" 'grep -q "rkp_migrate bridge" module/customize.sh'

[ "$fail" = 0 ] && echo "ALL OK" || { echo "SOME FAILED"; exit 1; }
