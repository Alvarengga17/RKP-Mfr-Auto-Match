#!/bin/sh
# map[8] of the RKP provisioning extension (the Verified Boot state the key was provisioned with, signed by the RKP
# server) is read next to map[3]. Duck Detector warns about any value but "green" there since its 2026-12-16 update;
# the WebUI shows it on the Keybox card (RKP-07). The real parser runs on certificates built here byte by byte.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }

awk '/^parse_keybox\(\)/{p=1} p{print} p&&/^}$/{exit}' module/post-fs-data.sh > "$T/parse.sh"
awk '
  /^warn\(\)/ { p = 1 }
  /^ks_tricky_variant\(\)/ { p = 0 }
  /^add_mfr_variant\(\)/ { p = 1 }
  /^scan_ks_dirs$/ { exit }
  p { print }
' module/post-fs-data.sh | sed "s|/data/|$T/data/|g" > "$T/helpers.sh"
dlog() { :; }
. "$T/parse.sh"
. "$T/helpers.sh"

# hex text -> bytes
unhex() { h=$(printf '%s' "$1" | tr -d ' '); while [ -n "$h" ]; do b=${h%"${h#??}"}; h=${h#??}; printf "\\$(printf '%03o' "0x$b")"; done; }
# A keybox with one certificate: some DER around the extension OID 1.3.6.1.4.1.11129.2.1.30, its OCTET STRING, and
# the CBOR map given in hex.
keybox() {  # file cbor-hex
  len=$(printf '%02X' $(( $(printf '%s' "$2" | tr -d ' ' | wc -c) / 2 )))
  { unhex "30820100A003020102"; unhex "060A2B060104 01D679 02011E"; unhex "04$len $2"; unhex "300A06082A8648CE3D040302"; } > "$T/der"
  { echo '<AndroidAttestation><Keybox><Key algorithm="ecdsa"><CertificateChain><Certificate format="pem">'
    echo '-----BEGIN CERTIFICATE-----'; base64 < "$T/der"; echo '-----END CERTIFICATE-----'
    echo '</Certificate></CertificateChain></Key></Keybox></AndroidAttestation>'; } > "$1"
}
parse() { parse_keybox "$1" | tr '\n' ' ' | sed 's/ $//'; }
GOOGLE=476F6F676C65; ORANGE=6F72616E6765

keybox "$T/kb1.xml" "A4 01 07 03 66 $GOOGLE 04 63 746565 08 66 $ORANGE"
check "map[3] and map[8]" "$(parse "$T/kb1.xml")" "RKP:Google VB:orange"
keybox "$T/kb2.xml" "A3 01 07 03 66 $GOOGLE 04 63 746565"
check "no map[8]: the manufacturer alone" "$(parse "$T/kb2.xml")" "RKP:Google"
keybox "$T/kb3.xml" "A2 08 65 677265656E 03 67 53616D73756E67"
check "map[8] before map[3]" "$(parse "$T/kb3.xml")" "RKP:Samsung VB:green"
keybox "$T/kb4.xml" "A2 03 66 $GOOGLE 08 C1 05"
check "map[8] not text (tagged): ignored" "$(parse "$T/kb4.xml")" "RKP:Google"
keybox "$T/kb5.xml" "A3 03 66 $GOOGLE 05 A1 61 61 01 08 66 79656C6C6F77"
check "a nested map before map[8] is skipped" "$(parse "$T/kb5.xml")" "RKP:Google VB:yellow"
keybox "$T/kb6.xml" "A1 08 66 $ORANGE"
check "map[8] without map[3]: RKP, no manufacturer" "$(parse "$T/kb6.xml")" "RKP:"

# try_keybox: the chosen keybox's map[8] becomes RKP_VB, sanitised; the manufacturer is not touched by it
st() { KB=""; KB_OWNER=""; MFR=""; RKP_VB=""; IS_RKP=0; CHOSEN=0; RKP_MFRS=""; WARNINGS=""; SEEN_FILE="$T/seen"; : > "$SEEN_FILE"; }
st; try_keybox "$T/kb1.xml" oh_my_keymint
check "chosen keybox: manufacturer" "$MFR" "Google"
check "chosen keybox: RKP_VB" "$RKP_VB" "orange"
check "chosen keybox: no bad_mfr warning" "$WARNINGS" ""
st; try_keybox "$T/kb2.xml" oh_my_keymint
check "no map[8]: RKP_VB empty" "$MFR/$RKP_VB" "Google/"
keybox "$T/kb7.xml" "A2 03 66 $GOOGLE 08 66 4F52414E4745"
st; try_keybox "$T/kb7.xml" oh_my_keymint
check "upper case is folded" "$RKP_VB" "orange"
keybox "$T/kb8.xml" "A2 03 66 $GOOGLE 08 66 6F7240616E67"
st; try_keybox "$T/kb8.xml" oh_my_keymint
check "anything but letters is dropped, the manufacturer stays" "$MFR/$RKP_VB" "Google/"

exit $fail
