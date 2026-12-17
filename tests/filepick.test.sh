#!/bin/sh
# The WebUI's file picker (module/filepick.sh): starts in Download (else Downloads, else any download folder), lists
# folders and the files of one kind, stays inside the shared storage, keeps the apps' private folders out and
# remembers the folder and the sorting.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
hasnt() { if printf '%s' "$2" | grep -q -- "$3"; then echo "FAIL $1: '$3' should not be there"; fail=1; else echo "ok   $1"; fi; }
SD="$T/sd"; ADB="$T/adb"; mkdir -p "$SD/Download/kernels" "$SD/Documents" "$SD/Android/data/x" "$ADB" "$T/outside"
: > "$SD/Download/rkpvb.ko"; : > "$SD/Download/RKPVB (1).KO"; : > "$SD/Download/boot_a.img"; : > "$SD/Download/Image.lz4"
: > "$SD/Download/notes.txt"; : > "$SD/Download/.hidden.ko"; : > "$T/outside/secret.ko"
ln -s "$T/outside" "$SD/Download/escape"
P="sh module/filepick.sh"
run() { RKPVB_TEST_SDCARD="$SD" RKPVB_TEST_ADB="$ADB" $P "$@"; }
REAL=$(cd "$SD" && pwd -P)

o=$(run where)
check "base: the storage's real path" "$(printf '%s\n' "$o" | sed -n 's/^BASE=//p')" "$REAL"
check "first time: opens in Download" "$(printf '%s\n' "$o" | sed -n 's/^START=//p')" "$REAL/Download"
has "place: Download" "$o" "PLACE=download|$REAL/Download"
has "place: Documents" "$o" "PLACE=documents|$REAL/Documents"

o=$(run list "$REAL/Download" ko)
has "ko: a .ko" "$o" "|./rkpvb.ko$"
has "ko: any case, spaces in the name" "$o" "|./RKPVB (1).KO$"
has "ko: folders" "$o" "^E|directory|.*|./kernels$"
hasnt "ko: no image" "$o" "boot_a.img"
hasnt "ko: no text file" "$o" "notes.txt"
has "ko: done" "$o" "LIST=ok"
o=$(run list "$REAL/Download" img)
has "img: a boot image" "$o" "|./boot_a.img$"
has "img: a kernel by itself" "$o" "|./Image.lz4$"
hasnt "img: no object" "$o" "rkpvb.ko"
o=$(run list "$REAL/Download" all)
has "all: every file" "$o" "|./notes.txt$"
hasnt "a link is not listed" "$o" "./escape$"
o=$(run list "$REAL/Download/escape" ko)
check "but following it stays in the storage" "$(printf '%s\n' "$o" | sed -n 's/^DIR=//p')" "$REAL"
hasnt "the outside file never shows" "$o" "secret.ko"
check "a folder outside: the storage instead" "$(run list "$T/outside" ko | sed -n 's/^DIR=//p')" "$REAL"
check "the apps' private folders: the storage instead" "$(run list "$REAL/Android/data/x" all | sed -n 's/^DIR=//p')" "$REAL"

run save "$REAL/Download/kernels" name-asc
o=$(run where)
check "next time: the folder used last" "$(printf '%s\n' "$o" | sed -n 's/^START=//p')" "$REAL/Download/kernels"
check "and its sorting" "$(printf '%s\n' "$o" | sed -n 's/^SORT=//p')" "name-asc"
run save "$T/outside" date-desc
check "a folder outside is not remembered" "$(run where | sed -n 's/^START=//p')" "$REAL/Download/kernels"

# no Download: Downloads, then any download folder
SD2="$T/sd2"; mkdir -p "$SD2/downloads_old"
check "another download folder" "$(RKPVB_TEST_SDCARD="$SD2" RKPVB_TEST_ADB="$T/adb2" $P where | sed -n 's/^START=//p')" "$(cd "$SD2" && pwd -P)/downloads_old"
check "no storage" "$(RKPVB_TEST_SDCARD="$T/none" RKPVB_TEST_ADB="$ADB" $P where | tail -n 1)" "PICK=nostorage"
grep -q 'rkp_mfr_auto.picker' module/uninstall.sh && echo "ok   uninstall forgets the folder" || { echo "FAIL uninstall.sh must remove the picker state"; fail=1; }
grep -q 'filepick.sh' module/customize.sh && echo "ok   a hot install brings the picker" || { echo "FAIL customize.sh must copy filepick.sh"; fail=1; }

[ $fail = 0 ] && echo "PASS filepick" || { echo "SOME FAILED"; exit 1; }
