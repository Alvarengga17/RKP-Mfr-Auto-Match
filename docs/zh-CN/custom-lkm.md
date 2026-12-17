# 自行构建 rkpvb.ko（非 GKI 与自定义内核）

[README](../../README.zh-CN.md) · [English](../custom-lkm.md) · **简体中文**

启动状态内核补丁（[RKP-08](troubleshooting.md#rkp-08)）为每个 GKI KMI（`android12-5.10` 至 `android17-6.18`）各附带一个对象。其他内核都需要用其自身源码构建的对象：非 GKI 内核（4.9 至 5.4）、配置与 GKI 不同的自定义内核，或比模块更新的 KMI。构建在**你自己的分叉**中、在 GitHub 的运行器上完成，所需信息由手机导出。手机上不编译任何东西。

你需要：手机（已 root 并安装本模块）、一个 GitHub 账号，以及手机当前所运行内核的源码。

## 自定义 GKI 内核：先试这些

基于 GKI 分支构建的自定义内核通常可以使用其 KMI 的内置对象；阻碍它的是内核名称（`uname -r`）中没有写出 KMI，例如 `5.10.236-Kokuban`，于是卡片显示 *无法识别此内核的 KMI*。在卡片的 **内核对象** 下：

- **KMI**：选择你的 KMI（`android13-5.10` 等）而不是 **自动**，然后点 **热加载**。该选择会一直保留，直到你改回自动。
- **从启动镜像制作**：选择分区，当前槽位排在最前（`boot_a`、`init_boot_a` 等），或选择 **镜像文件…** 用文件选择器选取启动镜像（或单独的内核：`Image`、`Image.gz`、`Image.lz4`），然后点 **制作并加载**。它读取该分区中的内核（init_boot 中没有内核，因此改为读取同一槽位的 `boot`），从内核名称或你在上面的选择得到 KMI，把该内核确切的 vermagic 写入内置对象并加载，与 KernelSU 的 LKM 安装选择 KMI 和分区的方式相同。只能使用当前运行的内核：OTA 后另一槽位的内核会被拒绝。每次加载时都会从内置对象重新写出该对象，因此模块更新会让它保持最新；内核更新后会使用普通对象，直到你重新制作。**移除我的对象** 会恢复使用内置对象。
  制作出的对象会先在启动保护下加载（与热加载相同），加载成功后才会替换加载所用的对象：若无法加载，不会有任何更改，原先已加载的对象保持不变。已加载对象时此部分显示为灰色，因为已有可用的对象；勾选 **仍然制作并加载** 即可使用。

卡片只在模块附带了对应对象的 GKI 内核（其版本为 `5.10` 至 `6.18`）上显示这两项。在其他内核（`4.9` 至 `5.4`，或比模块更新的版本）上，卡片改为显示下文的自行构建选项；在卡片读到手机运行的是哪类内核之前，两组选项都保持隐藏。

如果对象仍然无法加载（布局检查失败，或内核根本不是 GKI），请按下文自行构建。

## 1. 导出内核信息

WebUI：**设置**，内核补丁卡片，**其他内核：自行构建对象**，**导出内核信息**。它会把 `rkpvb-kernel-info.txt` 写入下载目录：

- `RELEASE`（`uname -r`）和 `VERSION`（`/proc/version`，其中写明内核所用的编译器）；
- 设备型号、代号、平台和 Android 版本，用于查找源码；
- 内核能为对象提供什么，读取自 `/proc/kallsyms`，因此没有配置也成立：kprobes、tracepoints、硬件断点、符号版本，以及是否只加载已签名模块；
- 若内核有 `/proc/config.gz`，则以 base64 附上。

其中没有任何能识别手机本身的信息：没有序列号、IMEI 或账号。按钮下方随后会说明此内核能否加载此类对象（见[无法加载的内核](#无法加载的内核)），或说明它已有内置对象。

## 2. 分叉仓库并开启 Actions

1. 打开 [Najip/RKP-Mfr-Auto-Match](https://github.com/Najip/RKP-Mfr-Auto-Match)，点 **Fork**。
2. 在你的分叉中打开 **Actions** 标签页，点 **I understand my workflows, go ahead and enable them**。分叉默认关闭工作流。

## 3. 找到你的内核源码

源码必须是手机所运行的内核：与 `RELEASE` 开头相同的 `VERSION.PATCHLEVEL`（`4.14.186-…` 的手机需要 4.14 的源码树；版本不同时构建会停止），最好 `SUBLEVEL` 也相同（不同时构建会给出警告）。

- **自定义内核：** 它的仓库，以及你所刷入构建对应的分支或标签。
- **官方内核：** 厂商针对你的型号和版本号发布的开源代码，例如三星的 [opensource.samsung.com](https://opensource.samsung.com/) 或小米的 [MiCode/Xiaomi_Kernel_OpenSource](https://github.com/MiCode/Xiaomi_Kernel_OpenSource)（每个设备一个分支）。下载需要直链：网站要求登录时（三星），请自行下载压缩包，把它附加到你分叉的某个 release 中，再使用该文件的链接。

## 4. 上传导出文件并设置 `build.conf`

1. 在你的分叉中打开 `custom-lkm` 文件夹，点 **Add file**、**Upload files**，选择 `rkpvb-kernel-info.txt` 并提交。
2. 打开 `custom-lkm/build.conf`，点铅笔图标，填写各项并提交：

| 设置 | 何时需要 | 示例 |
|---|---|---|
| `KERNEL_SOURCE` | 始终需要 | `https://github.com/you/android_kernel_samsung_a32` 或 `.tar.gz` / `.zip` 链接 |
| `KERNEL_REF` | 非默认分支或标签，或某个提交 | `lineage-21` |
| `KERNEL_DIR` | 内核位于无法自动找到的子文件夹 | `Kernel` |
| `DEFCONFIG` | 导出文件写着 `CONFIG=none`（手机没有 `/proc/config.gz`） | `vendor/a32_defconfig` |
| `MAKE_ARGS` | 源码树需要额外的 make 变量 | `ANDROID_MAJOR_VERSION=r PLATFORM_VERSION=11` |
| `TOOLCHAIN` | 很少需要；见下文 | `auto`、`system-clang`、`system-gcc`、`clang-r383902` |

`custom-lkm` 中的每次提交都会启动 **Build my rkpvb.ko**（Actions 标签页）。也可以在那里手动启动，并以输入项覆盖 `build.conf` 中的设置。

## 5. 在手机上安装

运行变绿后，打开你分叉的 **Releases**、**custom-lkm**，在手机上下载 `rkpvb.ko`（每次构建链接都不变：`https://github.com/<你>/RKP-Mfr-Auto-Match/releases/download/custom-lkm/rkpvb.ko`）。然后在卡片中点 **安装文件**，选择它，再点 **热加载**。

**安装文件** 会打开模块自带的文件选择器（与 OMK WebUI 插件的相同：文件夹、排序、搜索、下载和文档快捷位置），从你上次使用的文件夹打开，第一次则从下载目录打开（`/sdcard/Download`，否则为手机实际的下载文件夹）。它列出 `.ko` 文件；**所有文件** 会显示其余文件。你选择的文件会被检查它是名为 `rkpvb` 的 arm64 内核对象，且正是为此内核构建的：它的 vermagic 以这台手机的 `uname -r` 开头，构建时根据导出文件设置。它被保存在 `/data/adb/rkp_mfr_auto_lkm/custom.ko`，模块更新不会动它；此后 **热加载** 和 **每次开机加载** 都使用它而非内置对象。**移除我的对象** 会删除它。

请先使用 **热加载**。只有手动加载成功后才开启 **每次开机加载**：与 GKI 差别如此大的内核上的对象测试较少，开机保护（[RKP-08](troubleshooting.md#rkp-08)）是为最坏情况准备的，而不是用来测试的。

## 内核或 ROM 更新之后

手机的 `uname -r` 会随内核变化，此时加载器会拒绝你的对象（*你的对象是为其他内核构建的*，`custom-mismatch`），而不是加载为可能已变化的结构布局所编译的代码。请重新导出，替换 `custom-lkm` 中的文件，再安装新对象。

## 构建的工作原理

`tools/custom-lkm/build.sh`，由 `.github/workflows/custom-lkm.yml` 运行：

- **只读取、从不执行导出文件和 `build.conf`。** `MAKE_ARGS` 只作为 `NAME=value` 词传入，不允许 `$`、引号或括号。
- **编译器。** 依据 `VERSION`：clang 内核使用其中写明修订版的 AOSP clang（`based on r383902`），从 `android.googlesource.com` 下载并由工作流缓存；GCC 内核使用 AOSP GCC 4.9。若下载失败，则使用运行器自带的 clang 或 GCC（并给出警告），这适合大多数内核。clang 构建使用 GNU binutils 汇编，除非内核是用 LLD 链接的。
- **配置。** 使用手机自身的配置（结构布局随之确定），否则使用 `DEFCONFIG`，然后运行 `olddefconfig`。工具链不得不丢弃的选项会在运行中以警告列出。
- **只运行 `modules_prepare`**，从不构建整个内核。没有 `Module.symvers`，对象就不带任何符号 CRC，连 `module_layout` 也没有；启用 `MODVERSIONS` 的内核会以 *no symbol version* 警告接受它，因此略有不同的源码算出的不同 CRC 不会阻止它加载。
- **vermagic。** `UTS_RELEASE` 被设为手机的 `uname -r`，因此 vermagic 完全一致。
- **对象内的安全检查。** 加载时它会用两种方式读取自身加载进程的几个 `task_struct` 字段，不一致时拒绝启动（`-ENOEXEC`，`dmesg` 中为 *task_struct does not match this kernel*）：用错误源码构建的对象会加载失败，而不是行为异常。没有 kprobes 时（非 GKI 内核常见），它通过 tracepoints（`task_rename`、`sched_process_fork`）挂接同样的两处。

结果会作为你分叉的 release `custom-lkm`（每次构建时替换）以及运行的 artifact 发布。

## 错误

| 位置 | 提示 | 处理 |
|---|---|---|
| 运行 | *No kernel info yet* | 把 `rkpvb-kernel-info.txt` 上传到 `custom-lkm`。 |
| 运行 | *No module can load on this kernel: …* | 见[无法加载的内核](#无法加载的内核)。 |
| 运行 | *Set KERNEL_SOURCE* | 填写 `build.conf`。 |
| 运行 | *This kernel has no /proc/config.gz, so set DEFCONFIG* | 设置构建该内核所用的 defconfig。 |
| 运行 | *The source is Linux X.Y but the phone runs …* | 源码或分支不对：必须是相同的内核版本。 |
| 运行 | *no kernel Makefile found* | 设置 `KERNEL_DIR`。 |
| 运行 | *modules_prepare failed* | 阅读其上方的日志。源码树缺少的变量填入 `MAKE_ARGS`；编译器错误则设置 `TOOLCHAIN`（试试 `system-clang` 或准确的 `clang-r…`）。 |
| 运行 | 警告：*config did not survive this toolchain* | 通常无害。若对象之后拒绝加载，请使用准确的 clang 修订版构建。 |
| 卡片 | *下载目录中没有 rkpvb\*.ko* | 先从你分叉的 `custom-lkm` 发布页下载。 |
| 卡片 | *不是内核对象* / *不是 arm64 内核对象* / *不是 rkpvb 对象* | 该文件不是构建产出的 `rkpvb.ko`。 |
| 卡片 | *是为 … 构建的，此手机运行 …* | 它是用其他手机或旧的导出文件构建的：请用这台手机的导出文件构建。 |
| 卡片 | *你的对象是为其他内核构建的* | 内核已变化：[重新导出并构建](#内核或-rom-更新之后)。 |
| 卡片 | *加载失败* | `su -c 'dmesg \| grep -i rkpvb'`：*task_struct does not match* 表示源码或配置不是手机的；*Unknown symbol* 表示内核缺少某个符号。 |

### 无法加载的内核

导出时会检查以下情况，运行也会因此停止，因为任何构建都无法绕过：

- **`signed-only`**：内核只加载用其自身密钥签名的模块（`module.sig_enforce=Y`）。只有未开启该项构建的内核（自定义内核）可以。
- **`lkmauth`**：三星的 LKM 认证（`CONFIG_TIMA_LKMAUTH`）只允许三星自己的模块。
- **`modules`**：构建时未启用可加载模块支持。
- **`hw-breakpoints`**：不支持硬件断点（`CONFIG_HAVE_HW_BREAKPOINT`、`PERF_EVENTS`）。
- **`hooks`**：既没有 kprobes 也没有 tracepoints。
- **`arch`**：不是 arm64 内核。
