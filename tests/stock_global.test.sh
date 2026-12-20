#!/bin/sh
# Fixture tests for the phones that keep their own ro.product.manufacturer (STOCK_GLOBAL_MFR, decided by
# needs_stock_global in post-fs-data.sh from the phone model, never by the user).
# A made-up phone under a temp folder: post-fs-data.sh is copied in with its /data and /dev paths pointed there, and
# getprop / resetprop are stand-ins that keep the props in files, so every prop write can be seen.
# Why: a vendor part that reads ro.product.manufacturer (the camera service of a Meizu 20) is not an app, so no app
# list can give it the stock value back. Issue #14.
cd "$(dirname "$0")/.."
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

CONF="$T/data/adb/rkp_mfr_auto/state/conf"
MOD="$T/data/adb/modules/rkp_mfr_auto"
S="$MOD/post-fs-data.sh"
CALLS="$T/calls.log"

phone() {  # phone MAKER MODEL [DEVICE]: a fresh phone, Zygisk Next, Oh My Keymint with an RKP keybox whose map[3] is Google
  MK="${1:-meizu}"; MD="${2:-MEIZU 20}"; DV="${3:-meizu20}"
  rm -rf "$T/data" "$T/dev" "$T/props" "$T/bin" "$CALLS"
  mkdir -p "$T/data/adb/modules/oh_my_keymint" "$T/data/adb/modules/zygisksu" "$MOD" "$T/data/adb/rkp_mfr_auto/state" "$T/data/adb/rkp_mfr_auto/logs" "$T/data/adb/ksu/bin" \
    "$T/data/misc/keystore/omk" "$T/dev" "$T/props" "$T/bin"
  printf 'id=oh_my_keymint\nname=Oh My Keymint\nversion=v1\n' > "$T/data/adb/modules/oh_my_keymint/module.prop"
  printf 'id=zygisksu\nname=Zygisk Next\nversion=v1\n' > "$T/data/adb/modules/zygisksu/module.prop"
  printf 'id=rkp_mfr_auto\nname=RKP-Mfr-Auto-Match\nversion=v1\ndescription=x\n' > "$MOD/module.prop"
  sed -e "s#/data/#$T/data/#g" -e "s#/dev/\\.rkp#$T/dev/.rkp#g" module/post-fs-data.sh > "$S"
  sed -e "s#/data/#$T/data/#g" module/paths.sh > "${S%/*}/paths.sh"
  # the first certificate carries the RKP extension: its OID, then a CBOR map {1: "x", 3: "Google"}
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
    printf '%s\n' "$MK" > "$T/props/$p"
  done
  for p in ro.product.model ro.product.vendor.model; do printf '%s\n' "$MD" > "$T/props/$p"; done
  for p in ro.product.device ro.product.vendor.device ro.product.name; do printf '%s\n' "$DV" > "$T/props/$p"; done
  echo 1 > "$T/props/sys.boot_completed"
  printf '#!/bin/sh\ncat "%s/props/$1" 2>/dev/null\nexit 0\n' "$T" > "$T/bin/getprop"
  # resetprop -n NAME VALUE: remember the call and set the prop
  printf '#!/bin/sh\necho "resetprop $*" >> "%s"\n[ "$1" = "-n" ] && [ -n "$3" ] && printf "%%s\\n" "$3" > "%s/props/$2"\nexit 0\n' "$CALLS" "$T" > "$T/data/adb/ksu/bin/resetprop"
  for f in pm cmd am dumpsys; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$f"; done
  for f in pidof magisk; do printf '#!/bin/sh\nexit 1\n' > "$T/bin/$f"; done
  chmod 755 "$T/bin/"* "$T/data/adb/ksu/bin/resetprop"
}
run() { PATH="$T/bin:$PATH" sh "$S" "$@" 2>/dev/null; }
prop() { cat "$T/props/$1" 2>/dev/null; }
wrote() { grep -q "^resetprop -n $1 " "$CALLS" 2>/dev/null; }
desc() { sed -n 's/^description=//p' "$MOD/module.prop"; }

# --- the fixture itself
phone Xiaomi "2407FPN8EG" degas
chk "fixture: the keybox is read as RKP, manufacturer Google" 'run --status | grep -qx "RKP_MFR=Google"'

# --- any other phone: as before
phone Xiaomi "2407FPN8EG" degas
run
chk "other phone: ro.product.manufacturer is set to the keybox's manufacturer" '[ "$(prop ro.product.manufacturer)" = Google ]'
chk "other phone: manufacturer_for_attestation is set" '[ "$(prop ro.product.manufacturer_for_attestation)" = Google ]'
chk "other phone: the vendor prop is left alone" '[ "$(prop ro.product.vendor.manufacturer)" = Xiaomi ]'
chk "other phone: status says STOCK_GLOBAL_MFR=0" 'run --status | grep -qx "STOCK_GLOBAL_MFR=0"'
chk "other phone: nothing about it on the module card" 'case "$(desc)" in *"Active"*"RKP: Google"*) ! desc | grep -q "stock" ;; *) false ;; esac'
chk "other phone: nothing about it in the boot log" '! grep -q "kept stock" "$MOD/last.log"'
chk "other phone: no settings file is made" '[ ! -e "$CONF" ]'

# --- Meizu 20: the prop is left alone, with no settings file to start from
phone meizu "MEIZU 20" meizu20
run
chk "Meizu 20: ro.product.manufacturer is never written" '! wrote ro.product.manufacturer'
chk "Meizu 20: it still holds the phone's own value" '[ "$(prop ro.product.manufacturer)" = meizu ]'
chk "Meizu 20: manufacturer_for_attestation is still set" '[ "$(prop ro.product.manufacturer_for_attestation)" = Google ]'
chk "Meizu 20: the vendor prop is left alone" '[ "$(prop ro.product.vendor.manufacturer)" = meizu ]'
chk "Meizu 20: the settings file tells the Zygisk part" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "Meizu 20: the module card says so" 'case "$(desc)" in *"Active"*"RKP: Google"*"(system manufacturer stock)"*) true ;; *) false ;; esac'
chk "Meizu 20: the boot log says so" 'grep -q "system manufacturer kept stock" "$MOD/last.log"'
chk "Meizu 20: the stock manufacturer is remembered for the Zygisk part" '[ "$(cat "$T/data/adb/rkp_mfr_auto/state/real_mfr")" = meizu ]'
chk "Meizu 20: the keybox manufacturer is saved for the Zygisk part" '[ "$(cat "$T/data/adb/rkp_mfr_auto/state/mfr")" = Google ]'
st=$(run --status)
chk "Meizu 20: status says STOCK_GLOBAL_MFR=1" 'printf "%s\n" "$st" | grep -qx "STOCK_GLOBAL_MFR=1"'
chk "Meizu 20: the stock value is not reported as a mismatch" 'printf "%s\n" "$st" | grep -qx "PROP_MISMATCH="'
chk "Meizu 20: no reboot is asked for" 'printf "%s\n" "$st" | grep -qx "PENDING_REBOOT=0"'
chk "Meizu 20: dry run names it" 'run --dry-run | grep -qx "Keep system manufacturer stock: 1"'
: > "$CALLS"
run --hot-apply >/dev/null
chk "Meizu 20: Hot Apply does not write it either" '! wrote ro.product.manufacturer'
echo Other > "$T/props/ro.product.manufacturer_for_attestation"
chk "Meizu 20: a changed manufacturer_for_attestation is still reported" 'run --status | grep -q "^PROP_MISMATCH=ro.product.manufacturer_for_attestation=Other;$"'

# --- Meizu 20, updated without a reboot from a version that still wrote the prop
phone meizu "MEIZU 20" meizu20
echo Google > "$T/props/ro.product.manufacturer"                 # written at boot by the old version
echo meizu > "$T/data/adb/rkp_mfr_auto/state/real_mfr"                 # which also saved the phone's own value
printf 'SPOOF_VENDOR_MFR=0\nSTOCK_GLOBAL_MFR=0\nDEBUG_LOG=1\n' > "$CONF"
run --status >/dev/null
chk "update: a status run changes nothing" 'grep -qx "STOCK_GLOBAL_MFR=0" "$CONF" && [ "$(prop ro.product.manufacturer)" = Google ] && [ ! -s "$CALLS" ]'
run --hot-apply >/dev/null
chk "update: the phone's own value is put back at once" '[ "$(prop ro.product.manufacturer)" = meizu ]'
chk "update: the settings file is put right" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "update: the debug choice is kept" 'grep -qx "DEBUG_LOG=1" "$CONF"'
chk "update: a reboot is asked for" '[ -e "$T/data/adb/rkp_mfr_auto/state/reboot" ] && desc | grep -q "Needs reboot"'
run
chk "update: after the reboot the card is back to Active" 'case "$(desc)" in *"Active"*"(system manufacturer stock)"*) true ;; *) false ;; esac'
chk "update: and the reboot request is gone" '[ ! -e "$T/data/adb/rkp_mfr_auto/state/reboot" ]'

# --- which phones: the Meizu 20 family only, whatever the letter case, found by model or by device name
for m in "MEIZU 20" "MEIZU 20 Pro" "MEIZU 20 INFINITY" "meizu 20"; do
  phone Meizu "$m" x
  run
  chk "model '$m': left alone" '[ "$(prop ro.product.manufacturer)" = Meizu ]'
done
phone meizu "M381Q" meizu_20_CN
run
chk "device name meizu_20_CN: left alone" '[ "$(prop ro.product.manufacturer)" = meizu ]'
phone meizu "MEIZU 22" meizu22
run
chk "Meizu 22: set as on any other phone" '[ "$(prop ro.product.manufacturer)" = Google ]'
phone meizu "MEIZU 21 Pro" meizu21pro
run
chk "Meizu 21 Pro: set as on any other phone" '[ "$(prop ro.product.manufacturer)" = Google ]'

# --- Samsung: the whole brand, any model (its stock camera breaks off-brand, #21)
phone samsung "SM-S928B" e3q
run
chk "Samsung S928B: ro.product.manufacturer left stock" '[ "$(prop ro.product.manufacturer)" = samsung ]'
chk "Samsung S928B: the settings file tells the Zygisk part" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "Samsung S928B: manufacturer_for_attestation is still set" '[ "$(prop ro.product.manufacturer_for_attestation)" = Google ]'
phone samsung "SM-A546E" a54x
run
chk "Samsung A54 (any model): left stock too" '[ "$(prop ro.product.manufacturer)" = samsung ]'

# --- Android 17+: the per-process override prop for Duck Detector, only on the phones that stay stock (#21)
OV=ro.appcompat_override.ro.product.manufacturer
phone samsung "SM-S938B" pa3q
echo 37 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, Android 17: the override prop gets the keybox manufacturer" '[ "$(prop $OV)" = Google ]'
chk "Samsung, Android 17: ro.product.manufacturer itself stays stock" '[ "$(prop ro.product.manufacturer)" = samsung ] && ! wrote ro.product.manufacturer'
chk "Samsung, Android 17: status shows it" 'run --status | grep -qx "OVERRIDE_MFR=Google"'
: > "$CALLS"
run --hot-apply >/dev/null
chk "Samsung, Android 17: not written again when it is already right" "! wrote $OV"
echo Other > "$T/props/$OV"
run --hot-apply >/dev/null
chk "Samsung, Android 17: a keybox switch updates it" '[ "$(prop $OV)" = Google ]'
phone samsung "SM-S928B" e3q
echo 36 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, Android 16: no override prop (that Android has no such lookup)" "! wrote $OV"
phone samsung "SM-S928B" e3q
run
chk "Samsung, unknown Android version: no override prop" "! wrote $OV"
phone Xiaomi "2407FPN8EG" degas
echo 37 > "$T/props/ro.build.version.sdk"
run
chk "other phone, Android 17: no override prop (the real prop is set there)" "! wrote $OV"

# --- Android 17+: the attestation prop gets its own override wherever it is not the keybox's (Oh My Keymint keeps
# its own identity there), on any phone
OVA=ro.appcompat_override.ro.product.manufacturer_for_attestation
phone Xiaomi "2407FPN8EG" degas
echo 37 > "$T/props/ro.build.version.sdk"
printf "[device]\nmanufacturer = 'Xiaomi'\n" > "$T/data/misc/keystore/omk/config.toml"
run
chk "OMK identity, Android 17: the attestation prop follows OMK" '[ "$(prop ro.product.manufacturer_for_attestation)" = Xiaomi ]'
chk "OMK identity, Android 17: its override prop gets the keybox manufacturer" '[ "$(prop $OVA)" = Google ]'
chk "OMK identity, Android 17: no override for ro.product.manufacturer (it is set for real)" "! wrote $OV"
chk "OMK identity, Android 17: status shows it" 'run --status | grep -qx "OVERRIDE_ATTEST_MFR=Google"'
phone Xiaomi "2407FPN8EG" degas
echo 37 > "$T/props/ro.build.version.sdk"
run
chk "no OMK identity, Android 17: no attestation override (the prop is the keybox's)" "! wrote $OVA"
echo Stale > "$T/props/$OVA"
run --hot-apply >/dev/null
chk "an override prop that exists is kept equal to the keybox manufacturer" '[ "$(prop $OVA)" = Google ]'
phone Xiaomi "2407FPN8EG" degas
echo 36 > "$T/props/ro.build.version.sdk"
printf "[device]\nmanufacturer = 'Xiaomi'\n" > "$T/data/misc/keystore/omk/config.toml"
run
chk "OMK identity, Android 16: no attestation override" "! wrote $OVA"
phone samsung "SM-S938B" pa3q
echo 37 > "$T/props/ro.build.version.sdk"
printf "[device]\nmanufacturer = 'samsung'\n" > "$T/data/misc/keystore/omk/config.toml"
run
chk "Samsung + OMK identity, Android 17: both override props" '[ "$(prop $OV)" = Google ] && [ "$(prop $OVA)" = Google ]'

phone Xiaomi "MEIZU 20" meizu20
run
chk "the model name on another maker's phone: set" '[ "$(prop ro.product.manufacturer)" = Google ]'
# the vendor props decide: this module (and most spoofing) never touches them
phone meizu "MEIZU 20" meizu20
echo Google > "$T/props/ro.product.brand"; echo "Pixel 9" > "$T/props/ro.product.model"
run
chk "Meizu 20 with brand and model spoofed by another module: still left alone" '! wrote ro.product.manufacturer'

# --- it is not a user setting: a hand-edited file is put right at boot, both ways
phone Xiaomi "2407FPN8EG" degas
printf 'SPOOF_VENDOR_MFR=1\nSTOCK_GLOBAL_MFR=1\nDEBUG_LOG=1\n' > "$CONF"
run --status >/dev/null
chk "other phone, file says 1: a status run does not rewrite the file" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF" && grep -qx "SPOOF_VENDOR_MFR=1" "$CONF"'
chk "other phone, file says 1: status already says 0" 'run --status | grep -qx "STOCK_GLOBAL_MFR=0"'
run
chk "other phone, file says 1: boot puts 0 back" 'grep -qx "STOCK_GLOBAL_MFR=0" "$CONF"'
chk "other phone, file says 1: the prop is set" '[ "$(prop ro.product.manufacturer)" = Google ]'
chk "other phone: the old vendor toggle is turned off" 'grep -qx "SPOOF_VENDOR_MFR=0" "$CONF" && ! wrote ro.product.vendor.manufacturer'
chk "other phone: the debug choice is kept" 'grep -qx "DEBUG_LOG=1" "$CONF"'
phone meizu "MEIZU 20" meizu20
printf 'SPOOF_VENDOR_MFR=0\nSTOCK_GLOBAL_MFR=0\nDEBUG_LOG=0\n' > "$CONF"
run
chk "Meizu 20, file says 0: boot puts 1 back" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF" && ! wrote ro.product.manufacturer'

# --- advanced per-app opt-in: the marker file forces STOCK_GLOBAL_MFR=1 on any phone (no WebUI toggle)
PERAPP="$T/data/adb/rkp_mfr_auto/state/per_app"
phone Xiaomi "2407FPN8EG" degas
: > "$PERAPP"
run
chk "per-app marker: ro.product.manufacturer left stock" '[ "$(prop ro.product.manufacturer)" = Xiaomi ] && ! wrote ro.product.manufacturer'
chk "per-app marker: manufacturer_for_attestation is still set" '[ "$(prop ro.product.manufacturer_for_attestation)" = Google ]'
chk "per-app marker: the settings file tells the Zygisk part" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "per-app marker: status says STOCK_GLOBAL_MFR=1" 'run --status | grep -qx "STOCK_GLOBAL_MFR=1"'
rm -f "$PERAPP"
run
chk "per-app marker gone: boot returns to the global default" 'grep -qx "STOCK_GLOBAL_MFR=0" "$CONF" && [ "$(prop ro.product.manufacturer)" = Google ]'

# --- installer: an update carries the value over and still resets the old vendor toggle
sed -n '/^OLD_CONF=/,/^# Show the pending reboot/p' module/customize.sh | sed "s#/data/adb/#$T/data/adb/#g" > "$T/inst.sh"
inst() { ( ui_print() { echo "$*"; }; RKP_ADB="$T/data/adb"; . module/paths.sh; REBOOT_FLAG="$T/data/adb/rkp_mfr_auto/state/reboot"; . "$T/inst.sh"; echo "NEED_REBOOT=$NEED_REBOOT" ); }
phone
printf 'SPOOF_VENDOR_MFR=0\nSTOCK_GLOBAL_MFR=1\nDEBUG_LOG=1\n' > "$CONF"
out=$(inst)
chk "installer: the value is carried over" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "installer: the debug choice stays" 'grep -qx "DEBUG_LOG=1" "$CONF"'
chk "installer: no reboot is asked for because of it" 'printf "%s\n" "$out" | grep -qx "NEED_REBOOT=0"'
printf 'SPOOF_VENDOR_MFR=1\nSTOCK_GLOBAL_MFR=0\nDEBUG_LOG=0\n' > "$CONF"
out=$(inst)
chk "installer: the old vendor toggle is turned off" 'grep -qx "SPOOF_VENDOR_MFR=0" "$CONF" && printf "%s\n" "$out" | grep -q "turned it off"'
chk "installer: a 0 stays 0" 'grep -qx "STOCK_GLOBAL_MFR=0" "$CONF"'
chk "installer: that asks for a reboot" 'printf "%s\n" "$out" | grep -qx "NEED_REBOOT=1"'

# --- the developer option of the WebUI: a flag file with an end time, reported by --status
DEVF="$T/data/adb/rkp_mfr_auto/state/dev"
phone Xiaomi "2407FPN8EG" degas
chk "dev: off without the flag" 'run --status | grep -qx "DEV_OPTION=0"'
now=$(date +%s)
echo "until=$((now + 7 * 86400))" > "$DEVF"
st=$(run --status)
chk "dev: on while its 7 days run" 'printf "%s\n" "$st" | grep -qx "DEV_OPTION=1" && printf "%s\n" "$st" | grep -qx "DEV_UNTIL=$((now + 7 * 86400))" && [ -f "$DEVF" ]'
run
chk "dev: a boot leaves the flag alone" '[ -f "$DEVF" ]'
echo "until=$((now - 60))" > "$DEVF"
st=$(run --status)
chk "dev: off once the days are over, and the flag is removed" 'printf "%s\n" "$st" | grep -qx "DEV_OPTION=0" && printf "%s\n" "$st" | grep -qx "DEV_UNTIL=" && [ ! -e "$DEVF" ]'
echo "until=forever" > "$DEVF"
st=$(run --status)
chk "dev: kept for good" 'printf "%s\n" "$st" | grep -qx "DEV_OPTION=1" && printf "%s\n" "$st" | grep -qx "DEV_UNTIL=forever" && [ -f "$DEVF" ]'
for v in "" "until=" "until=soon" "until=12x" "forever" 'until=$(id)'; do
  printf '%s\n' "$v" > "$DEVF"
  chk "dev: flag '$v' is not a known form: off, removed" 'run --status | grep -qx "DEV_OPTION=0" && [ ! -e "$DEVF" ]'
done
printf 'until=%s\r\n' "$((now + 7 * 86400))" > "$DEVF"
chk "dev: CRLF flag file still parses cleanly" 'run --status | grep -qx "DEV_OPTION=1"'
chk "dev: uninstall removes the flag and runtime state" 'grep -q "rkp_remove_all" module/uninstall.sh'

# --- omk_control (WebUI addon) must not count as a second keystore module (no false multi_module warning)
phone Xiaomi "2407FPN8EG" degas
mkdir -p "$T/data/adb/modules/omk_control"
printf 'id=omk_control\nname=OhMyKeymint-webui-addon\nauthor=Najip\nversion=v1\n' > "$T/data/adb/modules/omk_control/module.prop"
st=$(run --status)
chk "omk_control: does not trigger multi_module warning" 'printf "%s\n" "$st" | grep -qx "WARNINGS="'
chk "omk_control: not listed as a keystore module" '! printf "%s\n" "$st" | grep -q "omk_control"'

# --- --issue-info: root manager fork detection (BakaSU / ReSukiSU, KernelSU Next, plain KernelSU)
phone Xiaomi "2407FPN8EG" degas
printf '#!/bin/sh\n[ "$1" = "-V" ] && { echo "ksud 4.2.0-rc3"; exit 0; }\nexit 1\n' > "$T/data/adb/ksud"
chmod 755 "$T/data/adb/ksud"
chk "issue-info: plain ksud reports KernelSU" 'run --issue-info | grep -qx "ROOT=KernelSU (ksud 4.2.0-rc3)"'
mkdir -p "$T/data/user/0/com.resukisu.resukisu"
chk "issue-info: com.resukisu.resukisu reports BakaSU (ReSukiSU)" 'run --issue-info | grep -qx "ROOT=BakaSU (ReSukiSU) (ksud 4.2.0-rc3)"'
rm -rf "$T/data/user/0/com.resukisu.resukisu"
mkdir -p "$T/data/user/0/org.bakasu.bakasu"
chk "issue-info: org.bakasu.bakasu reports BakaSU (ReSukiSU)" 'run --issue-info | grep -qx "ROOT=BakaSU (ReSukiSU) (ksud 4.2.0-rc3)"'
rm -rf "$T/data/user/0/org.bakasu.bakasu"
mkdir -p "$T/data/user/0/com.rifsxd.ksunext"
chk "issue-info: com.rifsxd.ksunext reports KernelSU Next" 'run --issue-info | grep -qx "ROOT=KernelSU Next (ksud 4.2.0-rc3)"'

# --- boot state stays in /data/adb (no /dev/.rkp_mfr_auto_* oracle), hot-apply marks stale Zygote Build
phone Xiaomi "2407FPN8EG" degas
touch "$T/dev/.rkp_mfr_auto_boot_dbg" "$T/dev/.rkp_mfr_auto_idle_idx"
run
chk "boot: no /dev/.rkp_mfr_auto_* files remain" '[ ! -e "$T/dev/.rkp_mfr_auto_boot_dbg" ] && [ ! -e "$T/dev/.rkp_mfr_auto_idle_idx" ]'
chk "boot: boot_dbg stored under /data/adb" '[ -f "$T/data/adb/rkp_mfr_auto/state/boot_dbg" ] && [ ! -e "$T/data/adb/rkp_mfr_auto/state/hot_applied" ]'
echo Other > "$T/props/ro.product.manufacturer"
run --hot-apply >/dev/null
chk "hot-apply: marks hot_applied when prop changes after boot" '[ -f "$T/data/adb/rkp_mfr_auto/state/hot_applied" ]'
run
chk "boot: clears hot_applied marker" '[ ! -e "$T/data/adb/rkp_mfr_auto/state/hot_applied" ]'

# --- brand and Android version: Samsung keeps its own value from Android 17 (where the crash is reported and Duck gets
# the per-process override); below that the prop is changed for the whole phone, as up to v0.4.5
STAMP="$T/data/adb/rkp_mfr_auto/state/global_since"
MARK="$T/data/adb/rkp_mfr_auto/state/cam_crash"
TS="$T/data/tombstones"
phone samsung "SM-S928B" e3q
echo 36 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, Android 16: ro.product.manufacturer is set for the whole phone" '[ "$(prop ro.product.manufacturer)" = Google ]'
chk "Samsung, Android 16: status says STOCK_GLOBAL_MFR=0" 'run --status | grep -qx "STOCK_GLOBAL_MFR=0"'
chk "Samsung, Android 16: the safety net stamp is set" '[ -f "$STAMP" ]'
phone samsung "SM-A325F" a32
echo 33 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, Android 13: set for the whole phone too" '[ "$(prop ro.product.manufacturer)" = Google ]'
phone samsung "SM-S938B" pa3q
echo 37 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, Android 17: kept stock" '[ "$(prop ro.product.manufacturer)" = samsung ]'
chk "Samsung, Android 17: status names the rule" 'run --status | grep -q "^STOCK_REASON=known phone (samsung, SDK 37)"'
chk "Samsung, Android 17: no safety net stamp" '[ ! -e "$STAMP" ]'
phone samsung "SM-S938B" pa3q
echo 38 > "$T/props/ro.build.version.sdk"
run
chk "Samsung, a newer Android: kept stock" '[ "$(prop ro.product.manufacturer)" = samsung ]'
phone meizu "MEIZU 20" meizu20
echo 36 > "$T/props/ro.build.version.sdk"
run
chk "Meizu 20, Android 16: kept stock (every version)" '[ "$(prop ro.product.manufacturer)" = meizu ]'
phone meizu "MEIZU 20 Pro" meizu20pro
echo 33 > "$T/props/ro.build.version.sdk"
run
chk "Meizu 20 Pro, Android 13: kept stock" '[ "$(prop ro.product.manufacturer)" = meizu ]'

# --- the camera safety net: a camera service crash after the whole-phone change switches the phone to its own value
tomb() {  # tomb NAME PROCESS [old]: a crash dump of PROCESS
  mkdir -p "$TS"
  printf '*** *** ***\nBuild fingerprint: x\npid: 812, tid: 840, name: provider  >>> %s <<<\nsignal 6 (SIGABRT)\n' "$2" > "$TS/$1"
  [ "$3" = old ] && touch -d "2020-01-01 00:00:00" "$TS/$1"
}
sam16() { phone samsung "SM-S928B" e3q; echo 36 > "$T/props/ro.build.version.sdk"; run; touch -d "2026-01-01 00:00:00" "$STAMP"; }
sam16
chk "safety net: nothing marked without a crash" '[ "$(run --cam-check)" = "CAM_CRASH=0" ] && [ ! -e "$MARK" ]'
tomb tombstone_00 /system/bin/surfaceflinger
chk "safety net: another program's crash does not count" '[ "$(run --cam-check)" = "CAM_CRASH=0" ]'
tomb tombstone_01 /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64 old
chk "safety net: a camera crash from before the change does not count" '[ "$(run --cam-check)" = "CAM_CRASH=0" ]'
tomb tombstone_02.pb /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64
chk "safety net: the .pb copy is not read" '[ "$(run --cam-check)" = "CAM_CRASH=0" ]'
chk "safety net: a read-only run never marks" 'run --status >/dev/null; [ ! -e "$MARK" ]'
tomb tombstone_03 /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64
chk "safety net: a Samsung camera service crash marks the phone" '[ "$(run --cam-check)" = "CAM_CRASH=1" ] && grep -q "tombstone_03 /vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64" "$MARK"'
run --hot-apply >/dev/null
chk "safety net: the hot apply puts the phone's own value back" '[ "$(prop ro.product.manufacturer)" = samsung ]'
chk "safety net: the Zygisk part is told (stock mode in the settings file)" 'grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "safety net: a reboot is asked" '[ -f "$T/data/adb/rkp_mfr_auto/state/reboot" ]'
chk "safety net: the stamp is gone (no more counting)" '[ ! -e "$STAMP" ]'
chk "safety net: status gives the reason" 'run --status | grep -q "^STOCK_REASON=camera crash seen (/vendor/bin/hw/vendor.samsung.hardware.camera.provider-service_64)"'
run
chk "safety net: kept stock at the next boot" '[ "$(prop ro.product.manufacturer)" = samsung ] && grep -qx "STOCK_GLOBAL_MFR=1" "$CONF"'
chk "safety net: the boot line says why" 'grep -q "kept stock after a camera crash" "$MOD/last.log"'
rm -f "$MARK"; rm -rf "$TS"
run
chk "safety net: deleting the mark tries the change again" '[ "$(prop ro.product.manufacturer)" = Google ]'
for proc in /vendor/bin/hw/android.hardware.camera.provider@2.4-service_64 /vendor/bin/hw/vendor.qti.camera.provider-service_64 /vendor/bin/hw/camerahalserver; do
  phone Xiaomi "2407FPN8EG" degas; run; touch -d "2026-01-01 00:00:00" "$STAMP"
  tomb tombstone_05 "$proc"
  chk "safety net, any brand: ${proc##*/} counts" '[ "$(run --cam-check)" = "CAM_CRASH=1" ]'
done
run --hot-apply >/dev/null
chk "safety net, any brand: switched to the phone's own value" '[ "$(prop ro.product.manufacturer)" = Xiaomi ]'
phone Xiaomi "2407FPN8EG" degas
run
chk "other phone: the safety net stamp is set" '[ -f "$STAMP" ]'
phone google "Pixel 9" tokay
for p in ro.product.manufacturer ro.product.vendor.manufacturer ro.product.system.manufacturer ro.product.brand; do echo Google > "$T/props/$p"; done
touch "$STAMP"
run
chk "keybox maker is the phone's own: no stamp (nothing changed, crashes are not ours)" '[ ! -e "$STAMP" ]'

# --- --restart-apps rejects path traversal entries (., .., a..b)
chk "restart-apps: rejects . and .. traversal" '[ "$(run --restart-apps . .. a..b)" = "STOPPED=0 AUTOSTARTED=0" ]'

# --- WebUI: no switch for it, a save keeps what the script wrote, and Home explains in both languages
H=module/webroot/index.html
chk "WebUI: there is no switch for it" '! grep -q "stockGlobalToggle" "$H"'
chk "WebUI: a save keeps the value in the file" 'grep -q "grep -q \"^STOCK_GLOBAL_MFR=1\"" "$H" && ! grep -q "var stockGlobal = \"0\"" "$H"'
chk "WebUI: the Home line has English and Chinese text" '[ "$(grep -c "^ *\"props.stockNote\": " "$H")" = 2 ] && grep -q "id=\"stockNote\"" "$H"'

[ "$fail" = 0 ] && echo "ALL OK" || { echo "SOME FAILED"; exit 1; }
