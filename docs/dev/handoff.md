# Handoff

Updated 2026-12-18. For whoever picks this module up next: where things stand, what is not
checked yet, and how to work here. Keep it current at each milestone.

## Do first (asked 2026-12-18): tidy /data/adb

Najip: "Folder of rkp mfr auto match is a mess. Fix it." The module keeps about 50 loose files
(`/data/adb/rkp_mfr_auto.*`) and 5 folders (`rkp_mfr_auto_backup`, `_bg`, `_export`, `_lkm`, `_tmp`)
directly in /data/adb. Why, file by file, and the world-writable files at boot:
[handoff-stray.md](handoff-stray.md). Plan:
1. One folder, `/data/adb/rkp_mfr_auto/` (0700), with subfolders (state/, lkm/, backup/, bg/,
   export/, tmp/, logs/); one path constant per file in a shared shell include and in the WebUI, no
   hard-coded paths left (`grep -rn '/data/adb/rkp_mfr_auto' module`).
2. Migration on install and at boot: move each old file to its new place if the new one is absent,
   then delete the old one; safe to run twice; logged. Uninstall removes the folder.
3. Keep the other end in step: the OhMyKeymint WebUI addon reads RKP's boot-state files
   (Keybox and Targets tabs); update it in the same change, reading both old and new paths for one
   release. Also check tools/custom-lkm and the docs.
4. Tests (tests/*.sh) for the migration; WebUI harness paths; then a canary and a phone check.

## Where things are

- **main**: newest full release `v0.4.8`. Canaries are published from pushes to main.
- **Branch `feat/lkm-spoof`**, draft pull request #30 ("Manufacturer spoof in the kernel object:
  feasibility test"). All work below is on this branch, not merged. Its last build: run 50149677456
  (build 223), all 10 jobs green, module version `v0.4.9-canary-223`.

## What the branch adds

- **Kernel object (rkpvb LKM) as the main method.** Green boot state for Duck Detector and the apps
  picked in Apps; the per-app manufacturer set by the kernel (LKM mode), with Zygisk only as the
  fallback for what the kernel cannot do; install goes on without Zygisk when the object loads.
- **Controls**: one Hot load / unload button, reload on module update, boot guard, KMI choice,
  "Make from boot image" (greyed out while an object is loaded, with a "Make & load anyway" tick;
  the new object goes in under the boot guard and the old one is kept if it fails).
- **Text**: shorter kernel card, Duck wording off Home, "manual" label, value wrapping fixed.
- **Docs**: README (en, zh) presents the kernel object first ("LKM first, Zygisk as fallback");
  how-it-works, install, webui, troubleshooting and roadmap item 6 cover the object and LKM mode.
  The "instead of hardcoding nubia" line is gone.
- **README**: badge for the latest full release, the canary badge on its own line below; new
  screenshots in `docs/images/` showing LKM mode (made with `tools/readme_shots.js`).
- **Shorter canary versions**: `vX.Y.Z-canary-<build>` (a re-run adds `.attempt`), the same in the
  release tag, module.prop and the WebUI. The zip keeps the old name
  (`rkp-mfr-auto-canary-vX.Y.Z-<commit>.zip`) and the tag keeps `-canary-`, because installed
  WebUIs find canaries by those. `canaryOf` in `module/webroot/index.html` shows the short tag
  and still reads the old `vX.Y.Z-canary-<sha>-b<run>` form.

## Not checked yet

1. **README badges.** The badge site (img.shields.io) was blocked from the session that made them.
   The release badge should read `release v0.4.8`. The canary badge uses shields' tag filter
   (`filter=*-canary-*`) and should show the newest canary; if it shows "no releases", change the
   filter.
2. **The first short canary.** Canaries are published only from main, so `v0.4.9-canary-<N>`
   appears after the merge. Then check: the release tag and title, an installed older WebUI
   offering it under Settings > Updates > Canary, and the new WebUI showing the short version.
3. **On the phone.** Which branch features were confirmed on the 14T Pro is not recorded here.
   Write results into this file as they come in.

## Open, waiting for the owner

- **Merging pull request #30**: the owner's call; it is still a draft.
- **Custom kernel builder for the owner's own Samsung kernel repo**: asked for later (2026-12-17).
  The fork workflow (`custom-lkm.yml`) rejected that repo; the wish is a path only the owner can use
  (gated by a secret, for example). Not started.
- **Dropped (2026-12-18)**: applying dumped values to the kernel object without a rebuild, and building
  the object inside the module. Looked at, judged too much hassle.

## How to work here

- **Tests**: `for t in tests/*.sh; do bash "$t" || echo "FAIL $t"; done` (23 suites). The WebUI tests
  and `tools/readme_shots.js` use Playwright with a fake ksu bridge: `NODE_PATH=$(npm root -g)`.
- **CI** (`.github/workflows/build.yml`, GitHub's runners, public repo): `lkm` builds one object per GKI
  KMI, `loader` the helper, `build` the module zip; pushes to main publish the canary,
  `promote-release.yml` makes pre-releases and releases, `custom-lkm.yml` is for forks with
  non-GKI kernels. A change to the docs alone builds nothing. The next version is one step above
  the newest full release (`.github/scripts/base_version.sh`).
- **Commits**: as Najip Ali Munajat, GPG-signed so GitHub shows Verified. This repo's git config needs
  `gpg.format openpgp`, `commit.gpgsign true` and the signing key; a machine default of SSH signing
  shows Unverified. Check with
  `gh api repos/Najip/RKP-Mfr-Auto-Match/commits/<sha> --jq .commit.verification.verified`.
  Only the author's name: no co-author lines or tool footers. Short subject line, short body.
- **Order**: tasks are done in the order they were asked.
- **Pairs with** the OhMyKeymint WebUI addon (Najip/OhMyKeymint-webui-addon): its Keybox tab shows this
  module's boot state and its Targets tab shares the per-app boot-state list.
