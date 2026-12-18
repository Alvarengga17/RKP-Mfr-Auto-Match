# Handoff

Updated 2026-12-18. For whoever picks this module up next: where things stand, what is not
checked yet, and how to work here. Keep it current at each milestone.

## Done 2026-12-18: tidy /data/adb (not checked on a phone yet)

Najip: "Folder of rkp mfr auto match is a mess. Fix it." Why it was a mess: [handoff-stray.md](handoff-stray.md).
- **One folder**, `/data/adb/rkp_mfr_auto/` (0700): `state/` (the old `rkp_mfr_auto.<name>` files, same names),
  `logs/` (`log*`, `update.log*`, `migrate.log`), `lkm/ backup/ bg/ export/ tmp/` (the old `rkp_mfr_auto_<name>` folders).
  Paths come from `module/paths.sh` (sourced by every script); the WebUI (`RKP_HOME` in index.html) and
  `zygisk/jni/main.cpp` hold the same paths. `tests/paths.test.sh` fails if an old path comes back.
- **The move**: at install `rkp_migrate bridge` moves everything and leaves a link at each old name, because the
  version being replaced runs from the old names until the reboot (this update changes the Zygisk library, so it
  never hot-installs). The first boot (`post-fs-data.sh` without arguments) drops the links and moves anything still
  loose. A newer file is never overwritten; safe to run twice; each change goes to `logs/migrate.log`.
- **Modes**: the folder is root-only, so no file in it is reachable by others whatever its mode; moved files lose
  group/other bits, and `vb_lkm_boot` / `vb_lkm_loaded` are written 0600. No blanket `umask 077`: the same scripts write
  module.prop and exports, where it could break things.
- **Uninstall** removes the folder and any old-layout leftovers (`rkp_remove_all`).
- **OMK addon** (branch `fix/rkp-folder` there): reads and writes RKP's files in whichever layout the installed RKP
  uses; the old layout can go one release after this ships.
- **Open**: `module/rkpvb_jstr_diag_v2.sh` (shipped diagnostic) is used by neither the WebUI nor the docs; keep or drop
  is the owner's call. `mode_migrated` (an earlier settings move) can go once nobody updates from that old a version.
- **To check on the phone**: update from v0.4.8, reboot, `ls -la /data/adb | grep rkp` shows only the folder (and
  `modules/`), the settings and app lists survived, `logs/migrate.log` lists the moves, Duck and Play Integrity as before.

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
