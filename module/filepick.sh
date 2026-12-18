#!/system/bin/sh
# filepick.sh - the WebUI's own file picker (Settings, kernel patch card): your own rkpvb.ko for "Install file", a
# boot image for "Make from the boot image". The same picker as the OMK WebUI addon's (its filepick.sh), cut down to
# what the shell needs: a path. Android's picker would hand the page a file's bytes, not its path, and goes by the
# type the phone stored for a file, so a .ko or .img saved by a browser often shows up greyed out there.
#
# Only the phone's shared storage (/sdcard), the files any file manager shows without root: nothing above it, no link
# that leads out of it, and not the apps' private folders (Android/data, Android/obb).
#
#   where                     BASE=<storage>, START=<the folder used last, else Download>, SORT=<last sorting>,
#                             PLACE=<id>|<folder> for download and documents when they exist
#   list <dir> <ko|img|all>   DIR=<folder shown>, then E|<type>|<size>|<time>|./<name> for each folder and each file
#                             of that kind (all: every file); LIST=ok at the end
#   save <dir> <sort>         remembers the folder and the sorting for next time
ADB="${RKPVB_TEST_ADB:-/data/adb}"
RKP_ADB="$ADB"; . "$(dirname "$0")/paths.sh" || exit 1   # where the module keeps its files: one folder, see paths.sh
STATE="$RKP_STATE/picker"
FMT='E|%F|%s|%Y|%n'

# the shared storage as a real path: /sdcard first, else where it really lives
base() {
  for _b in ${RKPVB_TEST_SDCARD:-/sdcard /storage/emulated/0 /data/media/0}; do
    _p=$(cd "$_b" 2>/dev/null && pwd -P) || continue
    [ -n "$_p" ] && [ "$_p" != / ] && ls "$_p" >/dev/null 2>&1 && { printf '%s\n' "$_p"; return 0; }
  done
  return 1
}
# inside DIR: the real path of that folder when it is in the storage, else fails. A link that leads out of the storage
# resolves to a path outside of it and is refused here.
inside() {
  [ -n "$1" ] || return 1
  _p=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  case "$_p" in "$BASE"|"$BASE"/*) ;; *) return 1 ;; esac
  case "$_p/" in "$BASE"/Android/data/*|"$BASE"/Android/obb/*) return 1 ;; esac
  printf '%s\n' "$_p"
}
# Download, else Downloads, else whichever download folder the storage has
download_dir() {
  for _d in "$BASE/Download" "$BASE/Downloads"; do [ -d "$_d" ] && { printf '%s\n' "$_d"; return 0; }; done
  _d=$(find "$BASE" -maxdepth 1 -mindepth 1 -type d -iname 'download*' 2>/dev/null | head -n 1)
  [ -n "$_d" ] && { printf '%s\n' "$_d"; return 0; }
  return 1
}

BASE=$(base) || { echo "BASE="; echo "PICK=nostorage"; exit 0; }

case "$1" in
  where)
    echo "BASE=$BASE"
    last=""; srt=""
    [ -r "$STATE" ] && { IFS= read -r last; IFS= read -r srt; } < "$STATE"
    start=$(inside "$last") || start=$(download_dir) || start=$BASE
    echo "START=$start"
    echo "SORT=$srt"
    d=$(download_dir) && echo "PLACE=download|$d"
    [ -d "$BASE/Documents" ] && echo "PLACE=documents|$BASE/Documents"
    ;;
  list)
    d=$(inside "$2") || d=$BASE
    cd "$d" 2>/dev/null || { echo "LIST=failed"; exit 0; }
    echo "DIR=$d"
    # one "find" hands all names to one "stat": no program is started per file, also in a big folder
    case "$3" in
      ko)  find . -maxdepth 1 -mindepth 1 \( -type d -o -type f -iname '*.ko' \) -exec stat -c "$FMT" {} + 2>/dev/null ;;
      img) find . -maxdepth 1 -mindepth 1 \( -type d -o -type f \( -iname '*.img' -o -iname 'Image*' \) \) -exec stat -c "$FMT" {} + 2>/dev/null ;;
      *)   find . -maxdepth 1 -mindepth 1 \( -type d -o -type f \) -exec stat -c "$FMT" {} + 2>/dev/null ;;
    esac
    echo "LIST=ok"
    ;;
  save)
    d=$(inside "$2") || exit 0
    case "$3" in date-desc|date-asc|name-asc|name-desc|size-desc|size-asc) s=$3 ;; *) s=date-desc ;; esac
    printf '%s\n%s\n' "$d" "$s" > "$STATE"
    ;;
  *) echo "usage: filepick.sh where|list <dir> <ko|img|all>|save <dir> <sort>"; exit 2 ;;
esac
exit 0
