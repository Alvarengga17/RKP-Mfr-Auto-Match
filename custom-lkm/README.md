# Your own rkpvb.ko

This folder is where a fork builds the boot-state kernel object for a kernel the module ships none for (non-GKI and
custom kernels). Put two files here in **your fork**:

- `rkpvb-kernel-info.txt`, from the WebUI: **Settings > kernel patch card > Dump kernel info** (it lands in Download);
- `build.conf`, with at least `KERNEL_SOURCE` set to your kernel's source.

Each upload builds it (Actions tab), and the result is the release **custom-lkm** of your fork: download `rkpvb.ko` on
the phone and tap **Install from Download** in the same card.

Step by step, with the errors and what they mean: [docs/custom-lkm.md](../docs/custom-lkm.md).
