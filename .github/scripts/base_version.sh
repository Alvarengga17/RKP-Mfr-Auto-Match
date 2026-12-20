#!/usr/bin/env bash
# Prints the base version (vX.Y.Z) the next build belongs to: one patch above the newest full release, or what
# module/module.prop asks for when that is higher (the way to start a new minor or major line: set it there once).
#
# "Newest full release" is the highest of
#   - every plain vX.Y.Z tag (a full release made by the workflows), and
#   - the version in update.json (the release the module managers offer; a suffix such as -hotfix.2 counts as its X.Y.Z).
#
# So after v0.4.4 is released, the next canary is v0.4.5-canary-<build>, the next pre-release v0.4.5-pre.1 and the
# next release v0.4.5, without anyone editing module.prop. The rule this replaces walked up from module.prop one
# number at a time and stopped at the first one that had no plain tag; one release published under another name
# (v0.4.2-hotfix) was enough to leave every later canary behind the release.
#
# Needs the tags (actions/checkout with fetch-depth: 0). Used by build.yml and promote-release.yml.
set -euo pipefail
cd "$(dirname "$0")/../.."

# "v0.4.2-hotfix.2" -> "0.4.2"; prints nothing when the text is not a version
triple() {
  local v="${1#v}"
  v="${v%%-*}"
  if [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "$v"; fi
}

released="$(
  {
    git tag -l 'v[0-9]*' 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sed 's/^v//' || true
    triple "$(jq -r '.version // empty' update.json 2>/dev/null || true)"
  } | sort -V | tail -n 1
)"
wanted="$(triple "$(grep -E '^version=' module/module.prop | head -n 1 | cut -d= -f2- | tr -d '\r')")"
wanted="${wanted:-0.1.0}"

if [[ -n "$released" ]]; then
  IFS='.' read -r major minor patch <<< "$released"
  next="${major}.${minor}.$((patch + 1))"
else
  next="$wanted"
fi
echo "v$(printf '%s\n%s\n' "$wanted" "$next" | sort -V | tail -n 1)"
