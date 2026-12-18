# Install

[README](../README.md) · **English** · [简体中文](zh-CN/install.md)

Flash the zip from Releases in KSU / APatch / Magisk. If an old hardcoded module like `rkp_nubia` is still present, `customize.sh` disables it non-destructively (it can be re-enabled from the manager) so both modules do not fight over `ro.product.manufacturer`.

- If you are updating from a previous version and the Zygisk native libraries did not change (WebUI / script-only updates), `customize.sh` hot-installs directly into `/data/adb/modules/rkp_mfr_auto` and clears KernelSU's pending `update` marker so the WebUI stays accessible right away without a reboot.
- On a first install, whenever the Zygisk `.so` changes, or when an update has to reset an old Zygisk setting, it installs the normal way and the module card asks for a reboot.
- **Without Zygisk** (LKM mode): the installer tries the module's kernel object with a hot load. If it goes in, the module installs in LKM mode with **Load at every boot** on; if not, the install stops with *This module needs Zygisk, or a kernel its kernel object loads on*. See [Kernel object and LKM mode](how-it-works.md#kernel-object-and-lkm-mode).
- **A loaded kernel object stays loaded through hot updates**: when the update's object is the same it is kept, when it changed the new one goes in, and when the new one will not load the old one stays. Settings shows how it went as **Last update** ([RKP-08](troubleshooting.md#rkp-08)).
- You can also tap **Hot Apply** in the WebUI after swapping keyboxes or switching keystore modules. It also hands the new state to a loaded kernel object.
- Removing the module runs `uninstall.sh`, which deletes the module's folder `/data/adb/rkp_mfr_auto` (settings, state, logs, backups and exports) and anything an older version left loose in `/data/adb`. Props return to their stock values on the next reboot.
- The module keeps all its files in one root-only folder, `/data/adb/rkp_mfr_auto` (`state/`, `logs/`, and work folders). Updating from an older version, which kept them loose in `/data/adb`, moves them there on its own (at install and at the first boot); `logs/migrate.log` lists each file moved.

## Updates and canary

**Settings > Updates** in the WebUI checks GitHub only when you press **Check for update**, then installs with your module manager (KernelSU, APatch or Magisk). Three channels:

| Channel | What it follows |
| --- | --- |
| Release (default) | The newest full release. |
| Pre-release | The newest release or pre-release (`vX.Y.Z-pre.N`), never the canary. |
| Canary | The rolling CI build of the `main` branch, may be broken. Use it only to test. |

Every push to `main` that changes the module publishes a pre-release tagged with a short version, `vX.Y.Z-canary-<build number>` such as `v0.4.9-canary-87` (the same version the module shows once installed, and the release date is the time of that build) and then deletes the older canary releases, so there is always one canary. `vX.Y.Z` is one step above the newest full release: after `v0.4.4`, canaries are `v0.4.5-canary-...`, and so are the next pre-release (`v0.4.5-pre.1`) and release (`v0.4.5`). A push that only changes the docs builds nothing. It holds one zip, `rkp-mfr-auto-canary-<version>-<commit>.zip`, and its notes carry the `versionCode`, which is how the WebUI knows a canary is newer than the one you have. A new tag each time also works when the repository has immutable releases turned on, where a tag name can never be reused. You can also flash that zip by hand.

While it runs, an update window sits on top of everything (the page stays visible behind it, faded, and cannot be touched until the update is over; **Show update output** opens it again afterwards). In it, one progress bar shows the percentage (the download in real bytes, then the install) and the live output under it: which downloader is tried and what it answered, then the installer's own lines. After the download, the zip is compared with the SHA-256 GitHub publishes for that file; if it does not match, the file is deleted and nothing is installed. If an update fails, the bar turns red with the reason and the output stays; the bar glides instead of jumping (drawn by the GPU, at 30 frames per second on phones with 4 cores or fewer or 2 GB of memory or less, and the progress is read less often when the phone is slow); a connection problem is retried by itself (3 tries in all, with a short wait shown in the bar), and if all fail **Try again** unlocks after 30 seconds, to give time to fix what blocks GitHub (internet, VPN, private DNS, an ad blocker or firewall), with a small **Internet works fine? Report it** link in case it is on our side; any other failure that happens twice in a row asks you to report it with a **Report bug** button (a pre-filled GitHub issue with that output). When the update changed the Zygisk code, the card ends with a reboot prompt (**Reboot now**, tap twice) instead of closing the manager. The download only accepts files from this repository's releases and is checked to be this module (`id=rkp_mfr_auto`) before anything is installed; if a step fails nothing is changed. The installer output is kept in `/data/adb/rkp_mfr_auto/logs/update.log`. The normal rules above apply, and a message tells you how the update ended: **hot** (WebUI / script-only update, live right away; the manager keeps a cached copy of the module list, so after an 8 second countdown the WebUI closes the manager app for you and you open it again to see the new version; **Cancel** keeps it open, **Close now** skips the wait; only a known root manager is ever closed, anything else just closes the WebUI) or **reboot needed** (the Zygisk code changed: the Reboot banner at the top of the WebUI appears).

## Downloads

Stock Android has no `curl` or `wget` for shell scripts, so updates and installs from GitHub use the module's own tiny downloader, `bin/dl.jar` (about 3 KB, source in `tools/dl`, written for these modules). It runs with Android's built-in `app_process` and uses the phone's own HTTPS stack and system certificates, so nothing third-party is bundled. Only `https` is allowed, also for redirects. If it fails, `curl`, the root manager's busybox `wget` and a `wget` on the PATH are tried. A failed download says what each one answered, for example `nodownload: dex: UnknownHostException ...`.

Check what got detected:
```sh
su -c cat /data/adb/modules/rkp_mfr_auto/last.log
```

Test detection without changing props:
```sh
su -c "/data/adb/ksu/bin/busybox sh /data/adb/modules/rkp_mfr_auto/post-fs-data.sh --dry-run"
```

`--dry-run` prints the detected keystore module, every keybox that was inspected, the chosen `map[3]` manufacturer and any compatibility warnings.
