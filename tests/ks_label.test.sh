#!/bin/sh
# How a keystore module is named on Home, in the installer and on the module card (post-fs-data.sh ks_display_name):
# upstream as it is, a fork with its owner, and an unmodified Canary build of upstream (version "...-Canary", update
# link to the account that publishes it) credited to upstream's author, not to that account.
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
# the function alone, as post-fs-data.sh has it
sed -n '/^ks_display_name() {$/,/^}$/p' module/post-fs-data.sh > "$T/f.sh"
[ -s "$T/f.sh" ] || { echo "FAIL ks_display_name not found"; exit 1; }
. "$T/f.sh"
omk() {  # omk <version> <updateJson owner> [author]
  mkdir -p "$T/$2"
  printf 'id=oh_my_keymint\nname=Oh My Keymint\nversion=%s\nauthor=%s\nupdateJson=https://raw.githubusercontent.com/%s/OhMyKeymint/changelog/update.json\n' \
    "$1" "${3:-James Clef}" "$2" > "$T/$2/module.prop"
  ks_display_name OhMyKeymint "$T/$2"
}
check "upstream release: as it is" "$(omk v1.2.0 qwq233)" "Oh My Keymint"
check "Canary build of upstream: upstream's author" "$(omk v1.2.0-Canary Najip)" "Oh My Keymint (James Clef)"
check "a fork: its owner" "$(omk v1.2.0 someone)" "Oh My Keymint (someone)"
check "a fork with its own author: still its owner" "$(omk v1.2.0 other Foo)" "Oh My Keymint (other)"
check "a fork's own Canary with its own author: that author" "$(omk v1.2.0-Canary third Bar)" "Oh My Keymint (Bar)"
[ "$fail" = 0 ] && echo "PASS ks_label" || { echo "SOME FAILED"; exit 1; }
