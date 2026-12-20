#!/bin/sh
# Installs without Zygisk (LKM mode): customize.sh allows them when the kernel object loads (rkpvb_lkm.sh probe) and
# leaves /data/adb/rkp_mfr_auto/state/lkm_only; post-fs-data.sh then runs with the kernel patch as its engine. A made-up phone
# under a temp folder, as in tests/stock_global.test.sh: post-fs-data.sh copied in with its /data paths pointed there,
# getprop / resetprop stand-ins that keep the props in files.
# What has to hold: with no Zygisk to give apps the phone's own manufacturer back, ro.product.manufacturer is never
# changed for the whole phone (stock mode); the keybox's and the real manufacturer are still saved, since the kernel
# path reads them; the Android 17 overrides are not made (they need the Zygisk part); the card and the status say LKM.
# Once a Zygisk is there again, the module works the usual way, whatever the flag says.
cd "$(dirname "$0")/.."
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
CONF="$T/data/adb/rkp_mfr_auto/state/conf"
MOD="$T/data/adb/modules/rkp_mfr_auto"
S="$MOD/post-fs-data.sh"
CALLS="$T/calls.log"

phone() {  # phone [zygisk]: Xiaomi phone, Oh My Keymint with an RKP keybox whose map[3] is Google; Zygisk Next if asked
  rm -rf "$T/data" "$T/props" "$T/bin" "$CALLS"
  mkdir -p "$T/data/adb/modules/oh_my_keymint" "$MOD" "$T/data/adb/rkp_mfr_auto/state" "$T/data/adb/rkp_mfr_auto/logs" "$T/data/adb/ksu/bin" "$T/data/misc/keystore/omk" "$T/props" "$T/bin"
  if [ "$1" = zygisk ]; then
    mkdir -p "$T/data/adb/modules/zygisksu"; printf 'id=zygisksu\nname=Zygisk Next\nversion=v1\n' > "$T/data/adb/modules/zygisksu/module.prop"
  fi
  printf 'id=oh_my_keymint\nname=Oh My Keymint\nversion=v1\n' > "$T/data/adb/modules/oh_my_keymint/module.prop"
  printf 'id=rkp_mfr_auto\nname=RKP-Mfr-Auto-Match\nversion=v1\ndescription=x\n' > "$MOD/module.prop"
  sed -e "s#/data/#$T/data/#g" -e "s#/dev/\\.rkp#$T/dev/.rkp#g" module/post-fs-data.sh > "$S"
  sed -e "s#/data/#$T/data/#g" module/paths.sh > "${S%/*}/paths.sh"
  b64=$( { head -c 200 /dev/zero | tr '\0' 'A'
           printf '\006\012\053\006\001\004\001\326\171\002\001\036\004\014\242\001\141\170\003\146Google'
           head -c 300 /dev/zero | tr '\0' 'B'; } | base64 | tr -d '\n')
  {
    echo '<?xml version="1.0"?>'
    echo '<AndroidAttestation><NumberOfKeyboxes>1</NumberOfKeyboxes><Keybox DeviceID="x">'
    echo '<Key algorithm="ecdsa"><PrivateKey format="pem">-----BEGIN PRIVATE KEY-----'
    echo 'AAAA'
    echo '-----END PRIVATE KEY-----</PrivateKey><CertificateChain><NumberOfCertificates>1</NumberOfCertificates>'
    echo '<Certificate format="pem">-----BEGIN CERTIFICATE-----'
    printf '%s\n' "$b64" | fold -w 64
    echo '-----END CERTIFICATE-----</Certificate>'
    echo '</CertificateChain></Key></Keybox></AndroidAttestation>'
  } > "$T/data/misc/keystore/omk/keybox.xml"
  for p in ro.product.manufacturer ro.product.vendor.manufacturer ro.product.system.manufacturer ro.product.brand; do
    echo Xiaomi > "$T/props/$p"
  done
  echo 2407FPN8EG > "$T/props/ro.product.model"; echo rothko > "$T/props/ro.product.device"
  echo 1 > "$T/props/sys.boot_completed"; echo 37 > "$T/props/ro.build.version.sdk"
  printf '#!/bin/sh\ncat "%s/props/$1" 2>/dev/null\nexit 0\n' "$T" > "$T/bin/getprop"
  printf '#!/bin/sh\necho "resetprop $*" >> "%s"\n[ "$1" = "-n" ] && [ -n "$3" ] && printf "%%s\\n" "$3" > "%s/props/$2"\nexit 0\n' "$CALLS" "$T" > "$T/data/adb/ksu/bin/resetprop"
  for f in pm cmd am dumpsys; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$f"; done
  for f in pidof magisk; do printf '#!/bin/sh\nexit 1\n' > "$T/bin/$f"; done
  chmod 755 "$T/bin/"* "$T/data/adb/ksu/bin/resetprop"
}
run() { PATH="$T/bin:$PATH" sh "$S" "$@" 2>/dev/null; }
prop() { cat "$T/props/$1" 2>/dev/null; }
wrote() { grep -q "^resetprop -n $1 " "$CALLS" 2>/dev/null; }
desc() { sed -n 's/^description=//p' "$MOD/module.prop"; }
FLAG="$T/data/adb/rkp_mfr_auto/state/lkm_only"; MARK="$T/data/adb/rkp_mfr_auto/state/lkm_mode"

# --- no Zygisk, no LKM mode: as before, nothing applied
phone
run
chk "no Zygisk: the card says Zygisk is missing" 'desc | grep -q "Zygisk missing"'
chk "no Zygisk: ro.product.manufacturer is not written" '! wrote ro.product.manufacturer'
chk "no Zygisk: status says LKM_ONLY=0" 'run --status | grep -qx "LKM_ONLY=0"'

# --- no Zygisk, installed in LKM mode
phone
: > "$FLAG"
run
chk "LKM mode: ro.product.manufacturer is never written" '! wrote ro.product.manufacturer && [ "$(prop ro.product.manufacturer)" = Xiaomi ]'
chk "LKM mode: manufacturer_for_attestation is set" '[ "$(prop ro.product.manufacturer_for_attestation)" = Google ]'
chk "LKM mode: no Android 17 override (it needs the Zygisk part)" '! wrote ro.appcompat_override.ro.product.manufacturer && ! wrote ro.appcompat_override.ro.product.manufacturer_for_attestation'
chk "LKM mode: the keybox's manufacturer is saved for the kernel path" '[ "$(cat "$T/data/adb/rkp_mfr_auto/state/mfr")" = Google ]'
chk "LKM mode: so is the phone's own" '[ "$(cat "$T/data/adb/rkp_mfr_auto/state/real_mfr")" = Xiaomi ]'
chk "LKM mode: the settings say stock (the kernel path reads it)" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "LKM mode: marked for this boot" '[ -f "$MARK" ]'
chk "LKM mode: the card names LKM" 'case "$(desc)" in *"Active — LKM | RKP: Google"*) true ;; *) false ;; esac'
chk "LKM mode: the boot log names LKM" 'grep -q "^LKM (no Zygisk" "$MOD/last.log"'
st=$(run --status)
chk "LKM mode: status says LKM_ONLY=1, and still no Zygisk" 'printf "%s\n" "$st" | grep -qx "LKM_ONLY=1" && printf "%s\n" "$st" | grep -qx "ZYGISK_BACKEND="'
: > "$CALLS"
chk "LKM mode: Hot Apply names LKM" 'run --hot-apply | grep -q "for LKM"'
chk "LKM mode: Hot Apply does not write it either" '! wrote ro.product.manufacturer'

# --- a Zygisk is there again: the usual way, the flag notwithstanding
phone zygisk
: > "$FLAG"; : > "$MARK"
run
chk "Zygisk back: ro.product.manufacturer is set for the whole phone again" '[ "$(prop ro.product.manufacturer)" = Google ]'
chk "Zygisk back: no longer marked" '[ ! -e "$MARK" ]'
chk "Zygisk back: the card names the Zygisk variant and Zygisk Next" 'desc | grep -q "Active — Zygisk · Zygisk Next | RKP: Google"'

# --- Zygisk and the kernel object both there: the card says which one gives apps the manufacturer (mfr_state)
ST="$T/data/adb/rkp_mfr_auto/state"; PM="$T/proc_modules"
echo "rkpvb 16384 0 - Live 0x0" > "$PM"; echo "zp=4242" > "$ST/mfr_kmap"
card() { RKPVB_TEST_PROC_MODULES="$PM" RKPVB_TEST_ZYGOTE="${1:-4242}" run --refresh-desc; desc; }
echo "on ok 12 0" > "$ST/mfr_state"
chk "kernel does it all: LKM, Zygisk Next idle" 'card | grep -q "Active — LKM · Zygisk Next idle | RKP: Google"'
echo "on ok 12 3" > "$ST/mfr_state"
chk "kernel plus Zygisk for some apps: LKM + Zygisk" 'card | grep -q "Active — LKM + Zygisk · Zygisk Next | RKP: Google"'
echo "off too-many 0 0" > "$ST/mfr_state"
chk "kernel path off: Zygisk" 'card | grep -q "Active — Zygisk · Zygisk Next | RKP: Google"'
echo "on ok 12 0" > "$ST/mfr_state"
chk "zygote restarted since the sync: Zygisk until the keeper syncs again" 'card 9999 | grep -q "Active — Zygisk · Zygisk Next"'
: > "$PM"
chk "object not loaded: Zygisk" 'card | grep -q "Active — Zygisk · Zygisk Next"'
chk "the kernel path refreshes the card when it turns on or off" 'awk "/^mfr_state\\(\\)/,/^}/" module/rkpvb_lkm.sh | grep -q -- "--refresh-desc"'
chk "unloading turns the kernel path off (so the card follows)" 'awk "/^cmd_unload\\(\\)/,/^}/" module/rkpvb_lkm.sh | grep -q "mfr_state off unloaded"'
chk "Zygisk back: status says LKM_ONLY=0" 'run --status | grep -qx "LKM_ONLY=0"'

# --- the installer: no Zygisk needs the probe to pass, Zygisk clears the flag; uninstall removes both files
chk "installer: probes the kernel patch when there is no Zygisk" 'grep -q "rkpvb_lkm.sh\" probe" module/customize.sh'
chk "installer: aborts when the probe fails" 'awk "/RKPVB_PROBE=ok/ { p = NR } /abort \"! This module needs Zygisk/ { a = NR } END { exit !(p && a > p) }" module/customize.sh'
chk "installer: a Zygisk install clears the flag" 'grep -B2 -A2 "Zygisk is here" module/customize.sh | grep -q "rm -f \"\$LKM_ONLY_FILE\""'
for f in lkm_only lkm_mode; do
  chk "uninstall removes $f" 'grep -q 'rkp_remove_all' module/uninstall.sh'
done

[ "$fail" = 0 ] && echo "PASS lkm_only" || { echo "SOME FAILED"; exit 1; }
