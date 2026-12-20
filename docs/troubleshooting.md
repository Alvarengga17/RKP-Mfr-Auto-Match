# Troubleshooting

[README](../README.md) · **English** · [简体中文](zh-CN/troubleshooting.md)

Every error in the WebUI has a code. An error message shows it at the end, like **(UPD-03)**: look it up below. The **Help** link in the status banner on Home and the **Help** button in the update window open the help for that code directly. Messages are shown as your root manager's own toast, which cannot be tapped; on a manager without one, the WebUI shows its own message that says **Tap for help**, and a tap opens the help too. Anything about this module or its WebUI opens the matching section below. When the message is about how Android itself works (Remote Key Provisioning keyboxes), it opens Android's own documentation instead. Every code is listed here as well, with the same outside links.

Still stuck? Turn on the debug log (Settings > Debug Logging), reboot, do what went wrong again, tap **Capture Snapshot**, then **Report Issue**: it opens a pre-filled GitHub issue. Please report there rather than in chats.

| Codes | Area |
| --- | --- |
| [App stopped working after a change](#app-broke) | A banking app crashes, or RCS stops — a reinstall fixes it |
| [RKP-01 to RKP-09](#rkp-01) | Status banner and Keybox card on Home, the kernel patch |
| [UPD-01 to UPD-09](#upd-01) | Updating this module (Settings > Updates) |
| [ADD-01 to ADD-08](#add-01) | Installing the Oh My Keymint WebUI addon (Home > Recommended modules) |
| [SET-01 to SET-06](#set-01) | Saving settings, the app list, Hot Apply and backups |
| [LOG-01 to LOG-03](#log-01) | Debug log and Report Issue |

<a id="app-broke"></a>
## An app stopped working after a change

**A banking or payment app crashes on launch, or Google Messages loses RCS, after you changed your setup** — toggled an app in or out of the keystore scope, restarted KeyMint, switched keybox, or changed the spoofed manufacturer. Clearing the app's data or cache does **not** fix it; only a reinstall does.

**Why it happens.** These apps keep encrypted data — logins, tokens, RCS registration — locked to a hardware-backed key in Android Keystore. When the keystore routing underneath the app changes, the key it first created can no longer unlock that data, so the app crashes or the feature stops.

**Why clearing data doesn't help.** That key lives in Android's keystore, tied to the app's identity, not in the app's own data folder. Wiping the app's data leaves the broken key in place, so the next launch hits the same wall.

**The fix.** Uninstall the app completely, then reinstall it and sign in again. Uninstalling deletes the app's keystore key, so a fresh one is created and the app rebuilds its encrypted data. Google Messages re-registers RCS by itself after you reopen it.

**How to avoid it.** The trigger is *changing* things, not a working setup sitting still. Once a setup passes, leave these apps alone:

- In Oh My Keymint, keep banking, payment and Messages apps out of the **Targets** scope — each toggle there force-stops the app, clears its cache and restarts KeyMint, which is the churn that breaks them.
- In RKP-Mfr-Auto-Match, don't add these apps to the spoof list, and avoid needless keybox or manufacturer changes.

## Status banner and Keybox card (RKP)

### RKP-01
**Could not read the module status.** The WebUI asks the module's script for its status and got no answer. Open the WebUI from your root manager (KernelSU, APatch or Magisk with a WebUI app), not from a normal browser. If it already is, the module files may be damaged: flash the latest zip again and reboot.

### RKP-02
**No Zygisk backend found.** The per-app part of this module (stock manufacturer for Pixel Camera and the apps in your list) needs Zygisk. Install one of ReZygisk, Zygisk Next, BreZygisk or NeoZygisk, or turn on Zygisk in Magisk, then reboot. The global manufacturer props still work without it. See [How it works](how-it-works.md).

**LKM mode (no Zygisk at all).** The module also installs without Zygisk when its kernel object loads on the phone: the installer tries it (a hot load) and installs in LKM mode only if it went in, with **Load at every boot** on. The kernel object is then the whole module: the green boot state, and Build's manufacturer per app (the keybox's for detectors and Google's apps). `ro.product.manufacturer` is not changed for the whole phone, as nothing could give the other apps their own back. Not in LKM mode: the Pixel Camera fix and the Android 17 override for detectors, which need Zygisk. Home shows **Mode: LKM**; if the kernel object is ever not loaded, it says so (RKP-08). Installing a Zygisk later turns the usual way back on.

### RKP-03
**The keystore module is disabled.** A keystore module (Oh My Keymint, TrickyStore, TEESimulator...) is installed but switched off in your root manager, so the module does not use its keybox and waits. Switch it on, reboot, then open this page again. See [Keystore modules](keystore.md).

More: [what happens if Oh My Keymint is disabled](https://github.com/qwq233/OhMyKeymint/blob/master/docs/FAQ.md#what-happens-if-i-disable-or-uninstall-omk) (Oh My Keymint FAQ).

### RKP-04
**No keybox.xml found.** None of the supported keystore modules has a keybox in its usual place. Import a keybox in your keystore module first (for Oh My Keymint: its WebUI's Keybox tab), then press **Refresh**. The places checked are listed in [Keystore modules](keystore.md).

More: [what makes a keybox valid](https://github.com/qwq233/OhMyKeymint/blob/master/docs/FAQ.md#what-makes-a-keybox-valid) (Oh My Keymint FAQ).

### RKP-05
**This module is not needed (no RKP keybox).** Not an error. Your keybox is a classic one, not a Remote Key Provisioning (RKP) keybox, so it carries no manufacturer for this module to match and nothing is changed. You can keep the module or remove it.

Opens: [Remote Key Provisioning](https://source.android.com/docs/core/ota/modular-system/remote-key-provisioning) (Android Open Source Project).

### RKP-06
**This module is not needed (no `map[3]` manufacturer).** Not an error. Your keybox is an RKP keybox, but it has no `map[3]` manufacturer field, so there is nothing to match and nothing is changed.

Opens: [Remote Key Provisioning](https://source.android.com/docs/core/ota/modular-system/remote-key-provisioning) (Android Open Source Project).

### RKP-07
**The keybox's RKP certificate records a boot state other than green (`map[8]`).** Not an error of this module. The signed value itself cannot be changed, but the value Duck (and apps you pick) read can — see RKP-08. The RKP provisioning extension (`1.3.6.1.4.1.11129.2.1.30`) can carry key 8, `vb_state`: the Verified Boot state KeyMint reported when the key was provisioned (`green`, `yellow`, `orange` or `red`; `orange` means an unlocked bootloader). Google's RKP server signs that value into the certificate together with the manufacturer of `map[3]`. Duck Detector reads it only after the chain verifies against Google's root (signatures, issuance roles, revocation), and since its update of 16 December 2026 it raises the review warning **RKP verified boot** for anything but `green`. Changing the signed value would break that signature, so the clean fix is a keybox whose RKP certificate records `green`, or one from before the field existed (no `map[8]`). What *is* possible is to change the value **Duck and the apps you pick** read, in their own processes, without touching the signed bytes — see RKP-08. The Keybox card on Home shows the value as **RKP map[8] boot state**. It is the state at provisioning, not the phone's current boot state, which other checks look at separately.

Opens: [the provisioning information extension](https://source.android.com/docs/security/features/keystore/attestation#provisioninginfo_extension_schema) (Android Open Source Project).

### RKP-08
**Greening the boot state for Duck Detector and the apps you pick (kernel patch).** When `map[8]` is not green (RKP-07), Settings has the card **Green boot state for picked apps (kernel)**, which the Keybox card's **Kernel patch settings** button opens. A loadable kernel object sets a CPU **hardware breakpoint** on the threads of those apps alone and, as one of them reads the provisioning extension, rewrites the `vb_state` it receives to `green` (or hides key 8 when `green` will not fit, e.g. for `red`). A debug register changes no bytes in memory — not code, not the GOT, not a copied page — so hook scans like Duck's do not see it, and nothing else on the phone is affected: the real boot state and every other app are untouched.

Which apps: **Duck Detector always** (its package is hardcoded in the kernel object and in the Zygisk module, so its switch is on and greyed out everywhere), plus the apps you turn on with the small **Boot state** switch under each app in the **Apps** tab (Settings card: **Pick apps**). Those switches are green, or yellow when the keybox records `yellow`, and they show only while the Settings switch **Boot state switch on each app** is on (the default) and the keybox records a boot state other than green: with `green`, no boot state or a keybox without an RKP certificate there is nothing to change, so that switch is greyed out and off. Turned off, only Duck gets the patch and your picks are kept for later (`/data/adb/rkp_mfr_auto/state/vb_apps_off` exists). The picks are saved in `/data/adb/rkp_mfr_auto/state/vb_apps` (one package per line, backed up like the app list) and handed to the loaded object at once: new apps are armed, removed ones disarmed, no reload or reboot. An app reads the new value the next time it checks the certificate (reopen it). The OMK WebUI addon edits the same list (its Targets tab on **Boot state (RKP)**) and shows the keybox's boot state with what these apps read on its Keybox tab; its **Kernel patch settings (RKP)** button opens this WebUI on the kernel patch card. Before any patch the object re-checks the app from its own `argv[0]`: Duck's main process exactly; a picked app's package or its own `package:process` names. Only apps that read the extension through Android's certificate API (Conscrypt), as Duck does, are affected.

How to use it:
- **Build first.** The kernel object is built per GKI KMI in CI (GitHub Actions). Flash a build that includes the object for your device's KMI; if there is none, the card shows *no kernel object for this device*.
- **Hot load** runs the loader once (the phone must be booted — the breakpoint address is read from a running `zygote64`); once it is in, the same button reads **Hot unload** and removes it. Both are hot; no reboot. Duck may already be open: its running threads are armed at once, and every thread it starts later is armed before it runs. A hot load runs under the same boot guard as load at boot: if it ever takes the phone down, the next boot does not load at boot.
- **Module updates** that install without a reboot keep a loaded patch loaded, with no Hot unload and Hot load by hand: when the update's kernel object is the same, it stays in; when it changed, the new one goes in; when the new one will not load, the previous one stays in. **Last update** in the card says which happened (this boot only). An update that needs a reboot leaves it to load at boot.
- **Load at every boot** is off by default. Turn it on only after a Hot load has worked. The boot load runs in the background a few seconds after boot completes; it reads the apps' uids from `/data/system/packages.list`, so it works at the lock screen before your first unlock, and it retries for about a minute while Duck's uid or the zygote cannot be read yet. **At last boot** on the card shows how it went. If a boot dies while loading the object (or within 15 s after), the next boot does not try again: it switches *Load at every boot* off and shows *skipped* there, so a faulty object cannot bootloop the phone. Turn it back on once a manual Load works again.

What the rows say:

| Shown | `RKPVB_STATE` / `RKPVB_BOOT` | Meaning |
|---|---|---|
| loaded | `loaded`, `loaded-insmod` | Active. `insmod` means the bundled lkmloader failed and plain `insmod` worked. |
| not loaded | `off` | Not loaded (never loaded since boot, unloaded, or load at boot is off). |
| none of the apps to patch is installed | `no-duck` | Neither Duck's uid nor any picked app's was found in `packages.list` (or, for Duck, its data folders). |
| could not detect this kernel's KMI | `no-kmi` | `uname -r` has no `androidNN-X.Y` part (not a GKI kernel): [build your own object](custom-lkm.md). |
| no kernel object for this device | `no-ko` | This build has no object for your KMI: [build your own object](custom-lkm.md). |
| your object was built for another kernel | `custom-mismatch` | The kernel changed since you built your own object: [build it again](custom-lkm.md#after-a-kernel-or-rom-update). |
| could not read the breakpoint address | `no-va` | The zygote was not found, or `i2d_ASN1_OCTET_STRING` is not exported by its conscrypt `libcrypto.so`/`libjavacrypto.so`. |
| load failed | `load-failed` | The kernel refused the object; see `dmesg \| grep rkpvb`. |
| still loading | `pending` | The boot load is still retrying. |
| skipped | `boot-guard` | The previous boot died while loading it; load at boot was turned off. |
| not tried yet | `none` | Load at boot is on but has not run since it was turned on; reboot. |

**How to tell it works.** The Keybox card on Home then shows the real value next to what the apps read — `orange → green for Duck` (`for Duck + 2 apps` with picks; `red → hidden`) — and its note counts the rewrites they have received since the object loaded (`RKPVB_PATCHED` in `status`, from the object's read-only `patched` parameter). `0` only means Duck has not read the certificate since then: open it or scan again.

The breakpoint is EL0-only and set on the target apps' threads alone; on every hit the kernel object patches the value (in a process that passed the `argv[0]` check) and then steps the thread past the breakpoint the same way the kernel does for its own breakpoints, so Duck runs on normally. `debug=1` (`rkpvb_lkm.sh load 1`) logs arming and each patch to `dmesg` with the `rkpvb:` prefix.

From a shell you can do the same: `su -c 'sh /data/adb/modules/rkp_mfr_auto/rkpvb_lkm.sh load'` (also `status` / `unload` / `sync` after editing the list by hand; `load 1` for verbose `dmesg`).

### RKP-09
**Your own kernel object (non-GKI and custom kernels).** For a kernel the module ships no object for, the kernel patch card in Settings has **Other kernels: build your own object** (shown only on such kernels; GKI kernels the module has an object for see **KMI** and **Make from the boot image** instead): **Dump kernel info** writes `rkpvb-kernel-info.txt` to Download, your fork of this repository builds `rkpvb.ko` from it on GitHub, and **Install a file** takes the result through the module's own file picker (it opens in Download). A message with this code comes from one of those steps: the dump could not be written, or the file you picked is not this phone's `rkpvb.ko` (not found, not a kernel object, not arm64, not `rkpvb`, or built for another kernel). Custom GKI kernels whose name leaves out the KMI first try **KMI** (choose it by hand) or **Make from the boot image** in the same card; a message from **Make & load** names what it found: no kernel in that image, another kernel than the running one (the other slot), no KMI in the kernel's name (choose it under **KMI**), or no built-in object for that KMI. The whole procedure, every error and the kernels that cannot load such an object at all: [docs/custom-lkm.md](custom-lkm.md).

## Updates (UPD)

### UPD-01
**The download link was refused.** The updater only downloads from this module's own GitHub releases. A different link means the release list looked wrong. Press **Check for update** again; if it keeps happening, report it.

### UPD-02
**No downloader on this phone.** The module brings its own (`bin/dl.jar`, run with Android's `app_process`). If it is missing, the module was installed from an old zip: flash the latest zip once by hand, then updates work from the WebUI again.

### UPD-03
**The download failed.** The update window says what each downloader answered. Usually a connection problem: no internet, a VPN, private DNS or an ad blocker or firewall that blocks `github.com` or `objects.githubusercontent.com`. The updater tries 3 times by itself; after that, fix the connection and press **Try again**. If your internet works fine (other apps and the browser load GitHub), use **Internet works fine? Report it**.

### UPD-04
**The downloaded file does not match the SHA-256 GitHub publishes for it.** The file was deleted and nothing was installed. It was damaged on the way or changed in between (a proxy, a captive portal page, a bad connection). Try again, on another network if you can. If it happens again, report it.

### UPD-05
**The downloaded file is not this module.** Nothing was installed. Usually a web page (login or captive portal) came back instead of the zip. Try again on another network; if it keeps happening, report it.

### UPD-06
**No root manager installer found.** The updater installs with KernelSU (`ksud`), APatch (`apd`) or Magisk. If none of them is found, install the zip by hand from your manager, and report it with your manager's name and version.

### UPD-07
**The installer failed.** The update window shows its own output: the last lines say why. Common causes: not enough space, a manager that refuses to install while it is busy, or a module the manager has marked for removal. Reboot and try again; if it fails again, use **Report bug** (it attaches that output).

### UPD-08
**Could not check GitHub for updates.** No internet, or GitHub's API limit was reached (60 checks per hour per network without a login). Wait a while and check again.

### UPD-09
**Could not open the OMK WebUI addon from the update prompt.** The button only shows when the app in front is a WebUI screen (KernelSU and its forks, APatch, MMRL, WebUI X, KsuWebUI), and it asks that same app to open the other module. Some apps or versions refuse that. Open the addon from your manager's module list (or the OhMyKeymint card while it is linked there) and update it there.

## Installing the WebUI addon (ADD)

### ADD-01
**The download link was refused.** Only the latest release of Najip/OhMyKeymint-webui-addon is downloaded. Try again later; if it keeps happening, report it.

### ADD-02
**No downloader on this phone.** Same as [UPD-02](#upd-02): flash the latest zip of this module once by hand.

### ADD-03
**Could not read the latest release from GitHub.** No internet, or GitHub's API limit was reached. Wait a while and try again.

### ADD-04
**There is no release to install.** The latest full release (or, while there is none, the newest pre-release) has no zip yet: it may still be uploading. Canary builds are never installed from here. Try again later, or install it by hand from the [addon's releases page](https://github.com/Najip/OhMyKeymint-webui-addon/releases).

### ADD-05
**The download failed.** See [UPD-03](#upd-03).

### ADD-06
**The downloaded file is not the addon.** Its module ID (`omk_control`) is checked before installing. Nothing was installed. Try again; if it keeps happening, report it.

### ADD-07
**No root manager installer found.** See [UPD-06](#upd-06).

### ADD-08
**The installer failed.** Nothing was changed. Reboot and try again, or install the zip by hand from the [addon's releases page](https://github.com/Najip/OhMyKeymint-webui-addon/releases).

## Settings (SET)

### SET-01
**A setting could not be saved.** The module keeps its settings in small files in its own folder, `/data/adb/rkp_mfr_auto/state/` (for example `mode` and `exclude`). Writing there failed: the WebUI may have lost root access, or `/data` is full or read-only. Check that your root manager still grants the WebUI root, free some space, then try again.

### SET-02
**The mode (whitelist / blacklist) could not be saved.** Same causes as [SET-01](#set-01). The old mode stays in use.

### SET-03
**The app list could not be saved.** Same causes as [SET-01](#set-01). The old list stays in use.

### SET-04
**The selected apps could not be restarted.** The WebUI force-stops them and clears their cache, so they start again with the new manufacturer. Close them by hand (recent apps, or App info > Force stop) and open them again.

### SET-05
**Hot Apply failed.** Hot Apply sets the manufacturer props again without a reboot. The message shows what the script answered. Reboot instead: the module applies everything at boot.

### SET-06
**A backup could not be restored (or made).** The message says why: `missing` (the backup was deleted meanwhile), `badname`, or `failed` (`/data` full or the WebUI lost root access). Nothing was changed. Backups are in `/data/adb/rkp_mfr_auto/backup`.

## Debug log (LOG)

### LOG-01
**The log could not be exported.** The message shows why. Usually storage that is not writable: `/data` is full, or, for a copy in `/sdcard/Download`, the phone has not been unlocked since boot. Free some space or unlock the phone, then try again.

### LOG-02
**Report Issue could not collect the module information.** Turn on the debug log, reboot, and try again. If it keeps failing, open a new issue on [GitHub](https://github.com/Najip/RKP-Mfr-Auto-Match/issues/new/choose) by hand and describe what happened.

### LOG-03
**The log could not be copied.** Your WebUI does not allow the clipboard. The log file is `/data/adb/rkp_mfr_auto/logs/log`.
