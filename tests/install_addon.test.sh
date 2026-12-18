#!/bin/sh
# Fixture tests for the "Install" button of the recommended WebUI addon (post-fs-data.sh --install-addon): it takes the
# latest full release, or the newest pre-release while there is no full release, and never a canary build.
cd "$(dirname "$0")/.."
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
D="https://github.com/Najip/OhMyKeymint-webui-addon/releases/download"

# --- which zip is picked from a GitHub reply
sed -n '/^addon_zip_url() {/,/^}/p' module/post-fs-data.sh > "$T/pick.sh"
. "$T/pick.sh"
rel() {  # tag, asset name, prerelease: one release object, formatted like the GitHub API
  printf '  {\n    "tag_name": "%s",\n    "prerelease": %s,\n    "assets": [\n      {\n        "name": "%s",\n        "browser_download_url": "%s/%s/%s"\n      }\n    ],\n    "zipball_url": "https://api.github.com/repos/Najip/OhMyKeymint-webui-addon/zipball/%s"\n  }' "$1" "$3" "$2" "$D" "$1" "$2" "$1"
}
CANARY=$(rel canary OhMyKeymint-webui-addon-canary-v0.1.2-abc1234.zip true)
PRE1=$(rel v0.1.1-pre.1 OhMyKeymint-webui-addon-v0.1.1-pre.1.zip true)
PRE2=$(rel v0.1.1-pre.2 OhMyKeymint-webui-addon-v0.1.1-pre.2.zip true)
FULL=$(rel v0.1.1 OhMyKeymint-webui-addon-v0.1.1.zip false)
list() { printf '[\n'; first=1; for r in "$@"; do [ $first = 1 ] || printf ',\n'; first=0; printf '%s' "$r"; done; printf '\n]\n'; }

chk "a full release: its zip" '[ "$(addon_zip_url "$FULL")" = "$D/v0.1.1/OhMyKeymint-webui-addon-v0.1.1.zip" ]'
chk "list, canary first: the newest pre-release" '[ "$(addon_zip_url "$(list "$CANARY" "$PRE2" "$PRE1")")" = "$D/v0.1.1-pre.2/OhMyKeymint-webui-addon-v0.1.1-pre.2.zip" ]'
chk "list, canary in the middle: still the newest pre-release" '[ "$(addon_zip_url "$(list "$PRE2" "$CANARY" "$PRE1")")" = "$D/v0.1.1-pre.2/OhMyKeymint-webui-addon-v0.1.1-pre.2.zip" ]'
chk "only a canary build: nothing" '[ -z "$(addon_zip_url "$(list "$CANARY")")" ]'
chk "a canary tagged with a version: nothing" '[ -z "$(addon_zip_url "$(rel v0.1.2-canary-abc1234-b7 addon-canary-v0.1.2-abc1234.zip true)")" ]'
chk "written Canary or CANARY: nothing" '[ -z "$(addon_zip_url "$(rel Canary Addon-CANARY.zip true)")" ]'
chk "the source archive link is not an asset" '[ -z "$(addon_zip_url "$(printf "{\"zipball_url\": \"https://api.github.com/x/zipball/v1\"}")")" ]'
chk "one line of JSON works too" '[ "$(addon_zip_url "{\"assets\":[{\"browser_download_url\":\"$D/v0.1.1/a.zip\"}]}")" = "$D/v0.1.1/a.zip" ]'
chk "an empty or failed reply: nothing" '[ -z "$(addon_zip_url "")" ] && [ -z "$(addon_zip_url "{\"message\": \"Not Found\"}")" ]'

# --- the whole button, with GitHub and the root manager replaced by stand-ins
S="$T/root"; mkdir -p "$S/data/adb" "$S/data/local/tmp" "$T/bin" "$T/web" "$T/mod"
sed "s#/data/#$S/data/#g; s#/sdcard/#$S/sdcard/#g; s#/dev/\\.rkp#$S/dev/.rkp#g" module/post-fs-data.sh > "$T/mod/post-fs-data.sh"
sed "s#/data/#$S/data/#g" module/paths.sh > "$T/mod/paths.sh"
cp module/module.prop "$T/mod/" 2>/dev/null
mkzip() {  # name, marker: a zip that is the addon (module id omk_control)
  mkdir -p "$T/z"; printf 'id=omk_control\nname=OMK WebUI addon\nversion=%s\n' "$2" > "$T/z/module.prop"
  ( cd "$T/z" && zip -q -X "$T/web/$1" module.prop ) || echo "FAIL zip tool"
}
mkzip full.zip full; mkzip pre2.zip pre2; mkzip pre1.zip pre1; mkzip canary.zip canary
# curl: serves what the test put in $T/web (latest.json, list.json, the zips); a missing file is a failed download
cat > "$T/bin/curl" <<FAKE
#!/bin/sh
out=""; url=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out=\$2; shift ;; -H|--connect-timeout|--max-time) shift ;; -*) ;; *) url=\$1 ;; esac; shift; done
echo "\$url" >> "$T/curl.log"
case "\$url" in
  */releases/latest) f=latest.json ;;
  */releases\?per_page=*) f=list.json ;;
  */download/canary/*|*canary*) f=canary.zip ;;
  */download/v0.1.1-pre.2/*) f=pre2.zip ;;
  */download/v0.1.1-pre.1/*) f=pre1.zip ;;
  */download/v0.1.1/*) f=full.zip ;;
  *) f=none ;;
esac
[ -f "$T/web/\$f" ] || exit 22
cp "$T/web/\$f" "\$out"
FAKE
# magisk: the "root manager"; notes which zip it was asked to install
cat > "$T/bin/magisk" <<FAKE
#!/bin/sh
[ "\$1" = "--install-module" ] && unzip -p "\$2" module.prop | sed -n 's/^version=//p' > "$T/installed"
exit 0
FAKE
# no other downloader may reach the real network from a test: these two answer for wget and busybox and always fail
printf '#!/bin/sh\nexit 1\n' > "$T/bin/wget"; cp "$T/bin/wget" "$T/bin/busybox"
chmod +x "$T/bin/curl" "$T/bin/magisk" "$T/bin/wget" "$T/bin/busybox"
run() {
  rm -f "$T/installed" "$T/curl.log" "$T/web/latest.json" "$T/web/list.json"
  [ -n "$1" ] && printf '%s\n' "$1" > "$T/web/latest.json"
  [ -n "$2" ] && printf '%s\n' "$2" > "$T/web/list.json"
  PATH="$T/bin:$PATH" TMPDIR="$S/data/local/tmp" DL_JAR="$T/none.jar" sh "$T/mod/post-fs-data.sh" --install-addon 2>/dev/null | sed -n 's/^ADDON_RESULT=//p'
}
asked_list() { grep -c 'per_page' "$T/curl.log" 2>/dev/null; }

r=$(run "$FULL" "$(list "$CANARY" "$PRE2" "$FULL")")
chk "a full release exists: it is installed" '[ "$r" = ok ] && [ "$(cat "$T/installed" 2>/dev/null)" = full ]'
chk "... and the list is not even asked for" '[ "$(asked_list)" = 0 ]'
r=$(run "" "$(list "$CANARY" "$PRE2" "$PRE1")")
chk "no full release: the newest pre-release is installed" '[ "$r" = ok ] && [ "$(cat "$T/installed" 2>/dev/null)" = pre2 ]'
chk "... and no canary zip was downloaded" '! grep -q "canary" "$T/curl.log"'
r=$(run "" "$(list "$CANARY")")
chk "only a canary build: nothing is installed" '[ "$r" = noasset ] && [ ! -f "$T/installed" ]'
chk "... and no canary zip was downloaded" '! grep -q "/download/" "$T/curl.log"'
r=$(run "" "")
chk "GitHub not reachable: nothing is installed" '[ "$r" = noapi ] && [ ! -f "$T/installed" ]'
r=$(run "$(rel v0.1.1 notes.txt false)" "$(list "$CANARY" "$PRE1")")
chk "a full release without a zip yet: the newest pre-release" '[ "$r" = ok ] && [ "$(cat "$T/installed" 2>/dev/null)" = pre1 ]'
chk "nothing left in the temp folder" '[ -z "$(ls -A "$S/data/local/tmp" 2>/dev/null)" ]'
exit $fail
