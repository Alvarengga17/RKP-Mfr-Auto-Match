<p align="center">
  <img src="module/webroot/logo.png" width="128" alt="RKP Manufacturer Auto-Match">
</p>

<h1 align="center">RKP Manufacturer Auto-Match</h1>

<p align="center">
  <a href="https://github.com/Najip/RKP-Mfr-Auto-Match/releases/latest"><img src="https://img.shields.io/github/v/release/Najip/RKP-Mfr-Auto-Match?label=release&color=2ea043" alt="release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/Najip/RKP-Mfr-Auto-Match" alt="license"></a>
  <img src="https://img.shields.io/badge/root-KernelSU%20%7C%20APatch%20%7C%20Magisk-3d85f8" alt="root">
</p>

<p align="center">
  <a href="https://github.com/Najip/RKP-Mfr-Auto-Match/releases"><img src="https://img.shields.io/github/v/release/Najip/RKP-Mfr-Auto-Match?include_prereleases&filter=*-canary-*&label=canary&color=orange" alt="canary"></a>
</p>

<p align="center"><a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a></p>

KSU / APatch / Magisk module that matches the manufacturer apps see to your active RKP keybox, through its own kernel object first and Zygisk as fallback.

At boot it reads `map[3]` straight from the keybox that your keystore module actually uses, and gives that manufacturer to the apps that check it. The main way is the module's own **kernel object (LKM)**: it sets each app's `Build.MANUFACTURER` as the app starts and shows picked apps a green boot state, with CPU hardware breakpoints, so nothing in memory changes for a hook scan to find. **Zygisk is the fallback**: it covers phones where the object can't load, and the few jobs the kernel can't do. It keeps working when you switch to a different RKP keybox later.

<table align="center">
  <tr>
    <td><img src="docs/images/home.png" width="280" alt="Home tab"></td>
    <td><img src="docs/images/apps.png" width="280" alt="Apps tab"></td>
  </tr>
</table>

## Quick start

1. Have a keystore module (the original [Oh My Keymint](https://github.com/qwq233/OhMyKeymint) is preferred; TrickyStore, TrickyStore OSS, TEESimulator and TEESimulator-RS are detected too). A GKI kernel (`android12-5.10` to `android17-6.18`) runs the kernel object as is; a Zygisk provider (ReZygisk, Zygisk Next, BreZygisk, NeoZygisk, Magisk Zygisk, ...) is the fallback and is not required when the object loads.
2. Flash the zip from Releases in KSU / APatch / Magisk. Without Zygisk, the installer loads the kernel object and installs in LKM mode; if the object will not load there, it stops and tells you. Updates install hot; reboot only when the module card asks for it.
3. Open the WebUI. With Zygisk installed, go to **Settings**, kernel patch card, tap **Hot load**, and once it works turn on **Load at every boot**. Home then shows **Mode: LKM**. If your keybox is not RKP, or your phone already matches, the module touches nothing.

## LKM first, Zygisk as fallback

| Job | Kernel object (main) | Zygisk (fallback) |
| --- | --- | --- |
| `Build.MANUFACTURER` per app (detectors and Google's apps get the keybox's, the rest their own) | Yes, as each app starts (**Manufacturer via kernel**, on by default) | When the object is not loaded, or for values longer than the phone's own |
| Green boot state for Duck Detector and the apps you pick | Yes, kernel only | No |
| Pixel Camera fix, Android 17 property override for detectors | No | Yes |
| Phone-wide `ro.product.manufacturer` | Not changed in LKM mode (no Zygisk) | Set with `resetprop`, apps given their own back |

Home's **Mode** row says which one is working and why; in LKM mode the Zygisk row reads *LKM used, Zygisk not required*. Everything is in Settings, card **Green boot state for picked apps (kernel)**:

- **One Hot load / Hot unload button**, no reboot. Module updates keep a loaded object loaded (the new one goes in only if it changed, and the old one stays if the new one fails), and **Hot Apply** also hands the new keybox state to the loaded object. **Load at every boot** has a boot guard, so a faulty object can't bootloop the phone. [RKP-08](docs/troubleshooting.md#rkp-08)
- **Boot state.** When your keybox's RKP certificate records a boot state other than green, Duck Detector and the apps you turn on (a **Boot state** switch under each app in the Apps tab) read `green`. The signed certificate itself never changes.
- **Other kernels.** A custom GKI kernel can pick its KMI by hand or **Make from the boot image** (greyed out while an object already works; tick **Make & load anyway** to use it, and the old object stays if the new one won't load). Non-GKI kernels can [build their own object](docs/custom-lkm.md) in a fork, or use Zygisk.

Found a problem? In the WebUI open **Settings > Report Issue**. If a keystore engine does not work for you, please report that too.

## Docs

| Page | What is in it |
| --- | --- |
| [Keystore modules](docs/keystore.md) | Supported modules, keybox locations, how the active keybox is chosen |
| [How it works](docs/how-it-works.md) | The kernel object and LKM mode, Zygisk fallback, props, whitelist / blacklist mode, detector apps, Oh My Keymint attestation IDs |
| [Install](docs/install.md) | Install, hot-install, LKM mode without Zygisk, update, uninstall, dry-run |
| [WebUI](docs/webui.md) | Home, Apps and Settings tabs |
| [Notes](docs/notes.md) | Pixel Camera, strict banking / UPI apps |
| [Troubleshooting](docs/troubleshooting.md) | Every error code in the WebUI, what it means and what to do |
| [Your own rkpvb.ko](docs/custom-lkm.md) | Build the boot-state kernel object for a non-GKI or custom kernel in your fork |
| [Roadmap](docs/roadmap.md) | What is planned and why |

## Recommended pair

[Najip/OhMyKeymint-webui-addon](https://github.com/Najip/OhMyKeymint-webui-addon): a separate KernelSU WebUI addon for the original [Oh My Keymint](https://github.com/qwq233/OhMyKeymint) by qwq233. It edits OMK's target list, trust values, device identity, filter and TEE / StrongBox keyboxes, and shows OMK's status on its first page and in the module manager.

Installing both the original Oh My Keymint and this addon next to RKP Manufacturer Auto-Match is **optional but recommended**; the three are made to work together, and each one points to the others (the OhMyKeymint-webui-addon README recommends this module too). The installer of this module only prints a short note about them (🟢 installed / 🟡 optional, with the link); it never asks, installs or changes anything for them.

The Home tab here has a **Recommended modules** card for it: 🔗 **Connected** when it is installed, 🟡 yellow with an **Install** button when it is not. The button downloads the latest full release from GitHub, or the newest pre-release while there is no full release yet, and never a canary build (that repository only, checked to be the addon) and installs it with your module manager, no browser needed. If it fails, nothing is changed.


### Better together (optional)

Each module works on its own. Installed together, they also:

- **Apply a new keybox right away.** A keybox you apply, restore or remove in the addon's Keybox tab is applied in RKP-Mfr-Auto-Match at once (its Hot Apply), so the manufacturer props follow the keybox without a reboot.
- **Check each other.** The addon's **Health** tab has a row for RKP-Mfr-Auto-Match: whether its manufacturer props match your keybox, whether it needs Zygisk, and an **Apply keybox in RKP** button if it has not caught up.
- **Share updates.** With the update check on, each WebUI shows the other module's update at the top of its first page, with a button that opens the other WebUI in the same manager (KernelSU and its forks, APatch, MMRL, WebUI X, KsuWebUI).
- **Show the link.** The recommended-module card says 🔗 **Connected** when the other one is installed, 🟡 with an **Install** button when it is not.
- **Share the boot state.** The addon's Keybox tab shows the keybox's RKP boot state and what Duck Detector and your picked apps read with the kernel patch loaded, with a button that opens the kernel patch card here. Its Targets tab, on **Boot state (RKP)**, edits the same per-app list as the **Boot state** switches under each app in this module's Apps tab.

## Roadmap

Easiest first. Details in [docs/roadmap.md](docs/roadmap.md).

- [x] Auto-read `map[3]` manufacturer from the keybox
- [x] WebUI (Home / Apps / Settings, themes)
- [x] Zygisk per-app restore, Pixel Camera detection, editable whitelist
- [x] Debug log and a pre-filled bug report button (log tools for developers are hidden)
- [x] Hot-install and KernelSU / Next update support
- [x] In-WebUI updater with Release / Pre-release / Canary channels (rolling canary build from CI)
- [x] Oh My Keymint / TrickyStore / TrickyStore OSS / TEESimulator / TEESimulator-RS detection and keybox discovery
- [x] English + Simplified Chinese WebUI that follows the system language
- [x] Report issue button with prefilled fields
- [x] Props health check in WebUI
- [x] Green boot state for picked apps through a kernel object (hardware breakpoints, hot load)
- [x] LKM mode: manufacturer via kernel, installs without Zygisk when the object loads
- [ ] Attestation-only test mode
- [ ] Read-only keybox / OMK audit helper
- [ ] Zygisk Next (ZN) API mode
- [ ] Keep up with detector changes

## Credits

- [dlagia](https://github.com/dlagia): original idea and RKP manufacturer fix script ([`archive/fix-rkp.sh`](archive/fix-rkp.sh)). This module grew from it.
- [qwq233/OhMyKeymint](https://github.com/qwq233/OhMyKeymint): the original Oh My Keymint, the preferred keystore module.
- [ITxiao6666/OhMyKeymint](https://github.com/ITxiao6666/OhMyKeymint): a fork of it, the setup this was first tested against; still supported.
- [5ec1cff/TrickyStore](https://github.com/5ec1cff/TrickyStore), [beakthoven/TrickyStoreOSS](https://github.com/beakthoven/TrickyStoreOSS), [JingMatrix/TEESimulator](https://github.com/JingMatrix/TEESimulator), [Enginex0/TEESimulator-RS](https://github.com/Enginex0/TEESimulator-RS): supported keystore providers.
