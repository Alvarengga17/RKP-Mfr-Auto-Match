# Your own rkpvb.ko (non-GKI and custom kernels)

[README](../README.md) · **English** · [简体中文](zh-CN/custom-lkm.md)

The boot-state kernel patch ([RKP-08](troubleshooting.md#rkp-08)) ships one object per GKI KMI, `android12-5.10` to `android17-6.18`. Any other kernel needs an object built against its own source: non-GKI kernels (4.9 to 5.4), custom kernels whose config differs from GKI, or a KMI newer than the module. You build it in **your fork** of this repository, on GitHub's runners, from information the phone dumps. Nothing is compiled on the phone.

You need: the phone (rooted, this module installed), a GitHub account, and the source of the kernel the phone runs now.

## Custom GKI kernels: try these first

A custom kernel built from a GKI branch can usually take the built-in object of its KMI; what stops it is that its name (`uname -r`) does not say the KMI, as in `5.10.236-Kokuban`, so the card shows *could not detect this kernel's KMI*. In the card, under **Kernel object**:

- **KMI**: pick yours (`android13-5.10`, ...) instead of **Auto**, then **Hot load**. The choice stays until you set it back to Auto.
- **Make from the boot image**: pick the partition, the active slot first (`boot_a`, `init_boot_a`, ...), or **Image file…** to pick a boot image (or a kernel by itself, `Image`, `Image.gz`, `Image.lz4`) with the file picker, and **Make & load**. It reads the kernel there (init_boot holds none, so its slot's `boot` is read), takes the KMI from the kernel's name or from your choice above, gives the built-in object that kernel's exact vermagic and loads it, as KernelSU's LKM install does with its KMI and partition choice. Only the kernel that runs now can be used: the other slot's after an OTA is refused. The object is written again from the built-in one at every load, so module updates keep it current; after a kernel update the plain object is used until you make it again. **Remove mine** goes back to the built-in object.
  The made object goes in first, under the boot guard as a Hot load, and only replaces the object a load uses once it is in: if it will not load, nothing changes and the object that was in stays. While an object is loaded this part is greyed out, since one already works; tick **Make & load anyway** to use it.

The card shows these two only on a GKI kernel the module has an object for (its version, `5.10` to `6.18`). On any other kernel (`4.9` to `5.4`, or a version newer than the module) it shows the build-your-own options below instead; both sets stay hidden until the card has read which kind of kernel the phone runs.

If the object still does not load (a layout check fails, or the kernel is not GKI at all), build your own below.

## 1. Dump the kernel info

WebUI: **Settings**, kernel patch card, **Other kernels: build your own object**, **Dump kernel info**. It writes `rkpvb-kernel-info.txt` to Download:

- `RELEASE` (`uname -r`) and `VERSION` (`/proc/version`, which names the compiler the kernel was built with);
- the device's model, codename, platform and Android version, to find the source;
- what the kernel offers the object, read from `/proc/kallsyms` so it holds without a config: kprobes, tracepoints, hardware breakpoints, symbol versions, and whether it only loads signed modules;
- `/proc/config.gz` as base64, when the kernel has it.

Nothing in it identifies the phone itself: no serial number, IMEI or account. Under the buttons the card then says whether this kernel can load such an object at all (see [Kernels that cannot load it](#kernels-that-cannot-load-it)), or that it already has a built-in one.

## 2. Fork the repository and turn on Actions

1. Open [Najip/RKP-Mfr-Auto-Match](https://github.com/Najip/RKP-Mfr-Auto-Match) and press **Fork**.
2. In your fork, open the **Actions** tab and press **I understand my workflows, go ahead and enable them**. Forks start with workflows off.

## 3. Find your kernel's source

The source has to be the kernel the phone runs: same `VERSION.PATCHLEVEL` as the start of `RELEASE` (a `4.14.186-…` phone needs a 4.14 tree; the build stops on another one), ideally the same `SUBLEVEL` too (the build warns when it differs).

- **A custom kernel:** its repository, and the branch or tag of the build you flashed.
- **A stock kernel:** the maker's open-source release for your model and build number, for example Samsung's [opensource.samsung.com](https://opensource.samsung.com/) or Xiaomi's [MiCode/Xiaomi_Kernel_OpenSource](https://github.com/MiCode/Xiaomi_Kernel_OpenSource) (one branch per device). A download needs a direct link: when the site wants a login (Samsung), download the zip yourself, attach it to a release in your fork, and use that file's link.

## 4. Upload the dump and set `build.conf`

1. In your fork open the `custom-lkm` folder, press **Add file**, **Upload files**, pick `rkpvb-kernel-info.txt` and commit.
2. Open `custom-lkm/build.conf`, press the pencil, fill in the values and commit:

| Setting | When | Example |
|---|---|---|
| `KERNEL_SOURCE` | always | `https://github.com/you/android_kernel_samsung_a32` or a `.tar.gz` / `.zip` link |
| `KERNEL_REF` | a branch or tag other than the default one, or a commit | `lineage-21` |
| `KERNEL_DIR` | the kernel is in a subfolder that is not found by itself | `Kernel` |
| `DEFCONFIG` | the dump says `CONFIG=none` (the phone has no `/proc/config.gz`) | `vendor/a32_defconfig` |
| `MAKE_ARGS` | the tree wants extra make variables | `ANDROID_MAJOR_VERSION=r PLATFORM_VERSION=11` |
| `TOOLCHAIN` | rarely; see below | `auto`, `system-clang`, `system-gcc`, `clang-r383902` |

Every commit in `custom-lkm` starts **Build my rkpvb.ko** (Actions tab). It can also be started there by hand, with the same settings as inputs that override `build.conf`.

## 5. Install it on the phone

When the run is green, open your fork's **Releases**, **custom-lkm**, and download `rkpvb.ko` on the phone (the link stays the same for every build: `https://github.com/<you>/RKP-Mfr-Auto-Match/releases/download/custom-lkm/rkpvb.ko`). Then in the card press **Install a file**, pick it, and press **Hot load**.

**Install a file** opens the module's own file picker (the one of the OMK WebUI addon: folders, sorting, search, the Download and Documents places), in the folder you used last, the first time in Download (`/sdcard/Download`, else wherever the phone keeps its download folder). It lists `.ko` files; **All files** shows the rest. The file you pick is checked that it is an arm64 kernel object named `rkpvb` built for exactly this kernel: its vermagic starts with this phone's `uname -r`, which the build sets from the dump. It keeps it in `/data/adb/rkp_mfr_auto_lkm/custom.ko`, where module updates leave it, and from then on **Hot load** and **Load at every boot** use it instead of a built-in object. **Remove mine** deletes it.

Use **Hot load** first. Turn on **Load at every boot** only after a manual load worked: an object for a kernel this different from GKI is less tested, and the boot guard ([RKP-08](troubleshooting.md#rkp-08)) is there for the worst case, not as the test.

## After a kernel or ROM update

The phone's `uname -r` changes with the kernel, and the loader then refuses your object (*your object was built for another kernel*, `custom-mismatch`) instead of loading code built for a structure layout that may have moved. Dump again, replace the file in `custom-lkm`, install the new object.

## How the build works

`tools/custom-lkm/build.sh`, run by `.github/workflows/custom-lkm.yml`:

- **Reads, never runs, the dump and `build.conf`.** `MAKE_ARGS` is passed only as `NAME=value` words, without `$`, quotes or brackets.
- **Compiler.** From `VERSION`: a clang kernel gets the AOSP clang of the revision named there (`based on r383902`), downloaded from `android.googlesource.com` and cached by the workflow; a GCC kernel gets AOSP GCC 4.9. If that download fails, the runner's own clang or GCC is used (with a warning), which suits most kernels. Clang builds assemble with GNU binutils unless the kernel was linked with LLD.
- **Config.** The phone's own config (the struct layouts follow it), else `DEFCONFIG`, then `olddefconfig`. Options the toolchain had to drop are listed as a warning in the run.
- **Only `modules_prepare`**, never a whole kernel. Without a `Module.symvers` the object carries no symbol CRCs, not even `module_layout`; a kernel with `MODVERSIONS` accepts that with a *no symbol version* warning, so CRCs that a slightly different source computes differently cannot stop it.
- **vermagic.** `UTS_RELEASE` is set to the phone's `uname -r`, so the vermagic matches exactly.
- **Safety in the object.** At load it reads a few `task_struct` fields of its own loader two ways and refuses to start (`-ENOEXEC`, *task_struct does not match this kernel* in `dmesg`) when they disagree: an object built from the wrong source fails to load instead of misbehaving. Without kprobes, common on non-GKI kernels, it hooks the same two places through tracepoints (`task_rename`, `sched_process_fork`).

The result is published as the release `custom-lkm` of your fork (replaced on each build) and as the run's artifact.

## Errors

| Where | Message | What to do |
|---|---|---|
| run | *No kernel info yet* | Upload `rkpvb-kernel-info.txt` to `custom-lkm`. |
| run | *No module can load on this kernel: …* | See [Kernels that cannot load it](#kernels-that-cannot-load-it). |
| run | *Set KERNEL_SOURCE* | Fill in `build.conf`. |
| run | *This kernel has no /proc/config.gz, so set DEFCONFIG* | Set the defconfig the kernel is built from. |
| run | *The source is Linux X.Y but the phone runs …* | Wrong source or branch: it must be the same kernel version. |
| run | *no kernel Makefile found* | Set `KERNEL_DIR`. |
| run | *modules_prepare failed* | Read the log above it. Missing variables of the tree go in `MAKE_ARGS`; compiler errors: set `TOOLCHAIN` (try `system-clang` or the exact `clang-r…`). |
| run | warning: *config did not survive this toolchain* | Usually harmless. If the object later refuses to load, build with the exact clang revision. |
| card | *No rkpvb\*.ko in Download* | Download it from your fork's `custom-lkm` release first. |
| card | *is not a kernel object* / *not an arm64 kernel object* / *not an rkpvb object* | That file is not the build's `rkpvb.ko`. |
| card | *was built for …, this phone runs …* | It was built from another phone's or an older dump: build from this phone's dump. |
| card | *your object was built for another kernel* | The kernel changed since: [dump and build again](#after-a-kernel-or-rom-update). |
| card | *load failed* | `su -c 'dmesg \| grep -i rkpvb'`: *task_struct does not match* means the source or config is not the phone's; *Unknown symbol* means a symbol the kernel lacks. |

### Kernels that cannot load it

The dump checks these, and the run stops on them, since no build can get around them:

- **`signed-only`**: the kernel only loads modules signed with its own key (`module.sig_enforce=Y`). Only a kernel built without that (a custom kernel) can.
- **`lkmauth`**: Samsung's LKM authentication (`CONFIG_TIMA_LKMAUTH`) admits only Samsung's modules.
- **`modules`**: built without loadable module support.
- **`hw-breakpoints`**: no hardware breakpoint support (`CONFIG_HAVE_HW_BREAKPOINT`, `PERF_EVENTS`).
- **`hooks`**: neither kprobes nor tracepoints.
- **`arch`**: not an arm64 kernel.
