# 故障排查

[README](../../README.zh-CN.md) · [English](../troubleshooting.md) · **简体中文**

WebUI 中的每个错误都有一个代码。错误提示会在末尾显示它，例如 **(UPD-03)**：可在下面查找。首页状态横幅中的 **帮助** 链接和更新窗口中的 **帮助** 按钮会直接打开该代码的帮助。提示使用 root 管理器自带的系统提示显示，无法点按；管理器没有系统提示时，WebUI 会显示自己的提示并写有 **点击查看帮助**，点按同样会打开帮助。与本模块或其 WebUI 有关的问题会打开下面对应的小节；涉及 Android 本身工作方式（远程密钥配置 RKP 密钥库）的提示会打开 Android 官方文档。所有代码也都列在这里，并附有相同的外部链接。

仍然无法解决？开启调试日志（设置 > 调试日志），重启，重现问题，点 **抓取快照**，再点 **反馈问题**：会打开预填的 GitHub 问题页面。请在那里反馈，不要在聊天中发送。

| 代码 | 范围 |
| --- | --- |
| [应用在更改后无法使用](#app-broke) | 银行应用崩溃或 RCS 失效——重装即可修复 |
| [RKP-01 至 RKP-09](#rkp-01) | 首页状态横幅与密钥库卡片，内核补丁 |
| [UPD-01 至 UPD-09](#upd-01) | 更新本模块（设置 > 更新） |
| [ADD-01 至 ADD-08](#add-01) | 安装 Oh My Keymint WebUI 插件（首页 > 推荐模块） |
| [SET-01 至 SET-06](#set-01) | 保存设置、应用列表、立即应用与备份 |
| [LOG-01 至 LOG-03](#log-01) | 调试日志与反馈问题 |

<a id="app-broke"></a>
## 某个应用在更改后无法使用

**在你更改设置后——把某个应用加入或移出 keystore 范围、重启 KeyMint、更换 keybox，或更改伪装的厂商（manufacturer）——某个银行或支付应用一打开就崩溃，或者 Google Messages 的 RCS 失效。** 清除该应用的数据或缓存**并不能**解决，只有重装才行。

**原因。** 这些应用把加密数据（登录信息、令牌、RCS 注册状态）锁定在 Android Keystore 中一个由硬件支持的密钥上。当应用底层的 keystore 路由发生变化时，它最初创建的密钥就无法再解开这些数据，于是应用崩溃或功能失效。

**为什么清除数据没用。** 该密钥存放在 Android 的 keystore 中、与应用身份绑定，而不是在应用自己的数据目录里。清除应用数据后，损坏的密钥仍然存在，下次打开还是会撞到同一堵墙。

**解决办法。** 彻底卸载该应用，然后重新安装并重新登录。卸载会删除该应用的 keystore 密钥，于是会创建一个全新的密钥，应用也会重建其加密数据。重新打开 Google Messages 后，RCS 会自行重新注册。

**如何避免。** 触发问题的是“更改”，而不是一个正常运行、保持不动的设置。一旦设置可用，就别再去动这些应用：

- 在 Oh My Keymint 中，把银行、支付和 Messages 应用保持在 **Targets** 范围之外——在那里每切换一次都会强行停止该应用、清除其缓存并重启 KeyMint，而这正是导致它们损坏的扰动。
- 在 RKP-Mfr-Auto-Match 中，不要把这些应用加入伪装列表，也尽量避免无谓地更换 keybox 或更改厂商。

## 状态横幅与密钥库卡片（RKP）

### RKP-01
**无法读取模块状态。** WebUI 向模块脚本请求状态但没有得到回应。请从 root 管理器（KernelSU、APatch，或带 WebUI 应用的 Magisk）打开 WebUI，而不是普通浏览器。如果已经如此，模块文件可能已损坏：重新刷入最新压缩包并重启。

### RKP-02
**未找到 Zygisk 后端。** 本模块按应用生效的部分（为 Pixel 相机和列表中的应用恢复原始厂商）需要 Zygisk。请安装 ReZygisk、Zygisk Next、BreZygisk 或 NeoZygisk 之一，或在 Magisk 中开启 Zygisk，然后重启。全局厂商属性没有 Zygisk 也能生效。参见 [工作原理](how-it-works.md)。

### RKP-03
**密钥库模块已禁用。** 已安装密钥库模块（Oh My Keymint、TrickyStore、TEESimulator 等），但在 root 管理器中被关闭，因此本模块不会使用它的密钥库并等待。请启用它，重启，然后重新打开此页面。参见 [密钥库模块](keystore.md)。

更多：[禁用 Oh My Keymint 会怎样](https://github.com/qwq233/OhMyKeymint/blob/master/docs/FAQ.md#what-happens-if-i-disable-or-uninstall-omk)（Oh My Keymint 常见问题，英文）。

### RKP-04
**未找到 keybox.xml。** 支持的密钥库模块在常用位置都没有密钥库。请先在密钥库模块中导入密钥库（Oh My Keymint：其 WebUI 的密钥库标签页），然后点 **刷新**。检查的位置列在 [密钥库模块](keystore.md) 中。

更多：[怎样的密钥库才有效](https://github.com/qwq233/OhMyKeymint/blob/master/docs/FAQ.md#what-makes-a-keybox-valid)（Oh My Keymint 常见问题，英文）。

### RKP-05
**无需本模块（不是 RKP 密钥库）。** 这不是错误。你的密钥库是传统密钥库，不是远程密钥配置（RKP）密钥库，没有可供本模块匹配的厂商，因此不会修改任何内容。可以保留或卸载本模块。

打开：[远程密钥配置](https://source.android.com/docs/core/ota/modular-system/remote-key-provisioning)（Android 开源项目）。

### RKP-06
**无需本模块（没有 `map[3]` 厂商）。** 这不是错误。你的密钥库是 RKP 密钥库，但没有 `map[3]` 厂商字段，因此没有可匹配的内容，也不会修改任何内容。

打开：[远程密钥配置](https://source.android.com/docs/core/ota/modular-system/remote-key-provisioning)（Android 开源项目）。

### RKP-07
**密钥库的 RKP 证书记录的启动状态不是 green（`map[8]`）。** 这不是本模块的错误。已签名的值本身无法修改，但 Duck（以及你选择的应用）读到的值可以——见 RKP-08。RKP 配置信息扩展（`1.3.6.1.4.1.11129.2.1.30`）可以包含键 8，即 `vb_state`：密钥配置时 KeyMint 上报的验证启动状态（`green`、`yellow`、`orange` 或 `red`；`orange` 表示 bootloader 已解锁）。Google 的 RKP 服务器会把该值与 `map[3]` 的厂商一起签入证书。Duck Detector 只有在证书链通过 Google 根证书校验（签名、签发角色、吊销）后才会读取它，并自 2026 年 12 月 16 日的更新起，对非 `green` 的值显示审查警告 **RKP verified boot**。修改已签名的值会破坏签名，因此干净的解决方案是使用 RKP 证书记录为 `green` 的密钥库，或该字段出现之前的密钥库（没有 `map[8]`）。*可行* 的是在应用自己的进程内改变 **Duck 及你选择的应用读到** 的值，而不触碰已签名的字节——见 RKP-08。首页的密钥库卡片会以 **RKP map[8] 启动状态** 显示该值。它是配置时的状态，而不是手机当前的启动状态，后者由其他检测单独检查。

打开：[配置信息扩展](https://source.android.com/docs/security/features/keystore/attestation#provisioninginfo_extension_schema)（Android 开源项目）。

### RKP-08
**为 Duck Detector 及你选择的应用伪装启动状态（内核补丁）。** 当 `map[8]` 不是 green 时（RKP-07），设置页提供卡片 **为 Duck 及所选应用伪装启动状态（内核）**，可通过密钥库卡片上的 **内核补丁设置** 按钮打开。一个可加载内核对象仅在这些应用的线程上设置 CPU **硬件断点**，并在其中某个应用读取配置扩展时，把它收到的 `vb_state` 改写为 `green`（当 `green` 放不下时，例如 `red`，则隐藏键 8）。调试寄存器不改动内存中的任何字节——不改代码、不改 GOT、不产生被复制的页——因此 Duck 这类 hook 扫描无法发现它，手机上的其他部分也不受影响：真实启动状态和所有其他应用都保持原样。

哪些应用：**Duck Detector 始终包含**（包名硬编码在内核对象和 Zygisk 模块中，因此它的开关在各处都显示为开启并置灰），另加你在 **应用** 页（顶部开关切换到 **启动状态**）中开启的应用（设置卡片：**选择应用**）。所选应用保存在 `/data/adb/rkp_mfr_auto.vb_apps`（每行一个包名，像应用列表一样会备份），并立即交给已加载的对象：新应用会被设置断点，移除的应用会被解除，无需重新加载或重启。应用在下次检查证书时（重新打开它）读到新值。OMK WebUI 插件编辑的是同一个列表（其目标标签页的 **启动状态（RKP）**），并在其密钥库标签页显示 keybox 的启动状态以及这些应用读到的值；其 **内核补丁设置（RKP）** 按钮会在内核补丁卡片上打开本 WebUI。任何修补前，对象都会从进程自身的 `argv[0]` 再次核对：Duck 只匹配主进程；所选应用匹配其包名或其自身的 `包名:进程名`。只有像 Duck 一样通过 Android 证书 API（Conscrypt）读取该扩展的应用才会受影响。

使用方法：
- **先构建。** 内核对象按 GKI KMI 在 CI（GitHub Actions）中构建。请刷入包含适配你设备 KMI 对象的构建；若没有，卡片会显示 *没有适配此设备的内核对象*。
- **立即加载** 运行一次加载器（手机须已开机——断点地址读取自运行中的 `zygote64`）。**卸载** 移除它。两者都是热操作，无需重启。Duck 可以已经在运行：它正在运行的线程会立即被设置断点，之后启动的每个线程也会在运行前被设置。
- **每次开机加载** 默认关闭。请仅在手动“加载”成功后开启。开机加载会在开机完成几秒后于后台运行；它从 `/data/system/packages.list` 读取这些应用的 uid，因此在首次解锁前的锁屏界面也能工作，并会在 uid 或 zygote 尚不可读时重试约一分钟。卡片上的 **上次开机** 显示其结果。若某次开机在加载对象时（或之后 15 秒内）崩溃，下次开机不会再次尝试：它会关闭 *每次开机加载* 并在该处显示 *已跳过*，因此有问题的对象不会导致手机 bootloop。待手动“加载”再次成功后再重新开启。

各行含义：

| 显示 | `RKPVB_STATE` / `RKPVB_BOOT` | 含义 |
|---|---|---|
| 已加载 | `loaded`、`loaded-insmod` | 已生效。`insmod` 表示随附的 lkmloader 失败，改用普通 `insmod` 成功。 |
| 未加载 | `off` | 未加载（开机后从未加载、已卸载，或未开启开机加载）。 |
| 未安装 Duck Detector，所选应用也均未安装 | `no-duck` | 在 `packages.list`（对 Duck 还包括其数据目录）中既未找到 Duck 的 uid，也未找到任何所选应用的 uid。 |
| 无法识别此内核的 KMI | `no-kmi` | `uname -r` 中没有 `androidNN-X.Y` 部分（不是 GKI 内核）：[自行构建对象](custom-lkm.md)。 |
| 没有适配此设备的内核对象 | `no-ko` | 此构建中没有适配你 KMI 的对象：[自行构建对象](custom-lkm.md)。 |
| 你的对象是为其他内核构建的 | `custom-mismatch` | 自行构建对象后内核已变化：[重新构建](custom-lkm.md#内核或-rom-更新之后)。 |
| 无法读取断点地址 | `no-va` | 未找到 zygote，或其 conscrypt `libcrypto.so`/`libjavacrypto.so` 未导出 `i2d_ASN1_OCTET_STRING`。 |
| 加载失败 | `load-failed` | 内核拒绝了该对象；请查看 `dmesg \| grep rkpvb`。 |
| 仍在加载 | `pending` | 开机加载仍在重试。 |
| 已跳过 | `boot-guard` | 上次开机在加载时崩溃；已关闭开机加载。 |
| 尚未尝试 | `none` | 已开启开机加载，但开启后尚未运行过；请重启。 |

**如何确认生效。** 首页的密钥库卡片会在真实值旁显示这些应用读到的值——`orange → green 仅 Duck`（有所选应用时为 `Duck 及 2 个应用`；`red → 已隐藏`）——其说明会统计对象加载以来它们收到的改写次数（`status` 中的 `RKPVB_PATCHED`，来自对象的只读参数 `patched`）。`0` 仅表示此后 Duck 尚未读取证书：打开 Duck 或重新扫描即可。

断点仅作用于 EL0，且只设置在目标应用的线程上；每次命中时，内核对象修补该值（仅在通过 `argv[0]` 核对的进程中），然后以内核处理自身断点的同样方式让线程越过断点，因此应用照常运行。`debug=1`（`rkpvb_lkm.sh load 1`）会把设置断点和每次修补记录到带 `rkpvb:` 前缀的 `dmesg` 中。

在 shell 中也可以做同样的事：`su -c 'sh /data/adb/modules/rkp_mfr_auto/rkpvb_lkm.sh load'`（还有 `status` / `unload` / 手动编辑列表后用 `sync`；`load 1` 输出详细 `dmesg`）。

### RKP-09
**你自己的内核对象（非 GKI 与自定义内核）。** 对于模块未附带对象的内核，设置中的内核补丁卡片提供 **其他内核：自行构建对象**：**导出内核信息** 把 `rkpvb-kernel-info.txt` 写入下载目录，你的分叉据此在 GitHub 上构建 `rkpvb.ko`，**从下载目录安装** 则取用结果。带此代码的提示来自其中某一步：导出文件无法写入，或下载目录中的文件不是这台手机的 `rkpvb.ko`（未找到、不是内核对象、不是 arm64、不是 `rkpvb`，或为其他内核构建）。完整流程、所有错误以及根本无法加载此类对象的内核：[docs/zh-CN/custom-lkm.md](custom-lkm.md)。

## 更新（UPD）

### UPD-01
**下载链接被拒绝。** 更新程序只从本模块自己的 GitHub 发布页下载。链接不同说明发布列表看起来有问题。再点一次 **检查更新**；如果反复出现，请反馈。

### UPD-02
**手机上没有下载工具。** 模块自带下载工具（`bin/dl.jar`，用 Android 的 `app_process` 运行）。如果缺失，说明模块是从旧压缩包安装的：手动刷入一次最新压缩包，之后即可在 WebUI 中更新。

### UPD-03
**下载失败。** 更新窗口会显示每个下载工具的回应。通常是网络问题：没有网络、VPN、私人 DNS，或屏蔽了 `github.com` 或 `objects.githubusercontent.com` 的广告拦截器或防火墙。更新程序会自动尝试 3 次；之后请修复网络并点 **重试**。如果网络正常（其他应用和浏览器能打开 GitHub），请点 **网络正常？反馈给我们**。

### UPD-04
**下载的文件与 GitHub 公布的 SHA-256 不一致。** 文件已删除，未安装任何内容。文件在传输中损坏或被中途修改（代理、网络认证页面、网络不稳定）。请重试，最好换一个网络。如果再次出现，请反馈。

### UPD-05
**下载的文件不是本模块。** 未安装任何内容。通常是返回了网页（登录或网络认证页面）而不是压缩包。请换个网络重试；如果反复出现，请反馈。

### UPD-06
**未找到 root 管理器的安装程序。** 更新程序使用 KernelSU（`ksud`）、APatch（`apd`）或 Magisk 安装。如果都找不到，请在管理器中手动安装压缩包，并反馈你的管理器名称和版本。

### UPD-07
**安装程序失败。** 更新窗口会显示它的输出：最后几行说明了原因。常见原因：空间不足、管理器正忙而拒绝安装，或模块已被管理器标记为移除。重启后重试；如果仍然失败，请点 **反馈问题**（会附上这些输出）。

### UPD-08
**无法检查 GitHub 更新。** 没有网络，或达到了 GitHub API 的限制（未登录时每个网络每小时 60 次）。稍等一会儿再检查。

### UPD-09
**无法从更新提示打开 OMK WebUI 插件。** 只有当前台应用是 WebUI 界面时（KernelSU 及其分支、APatch、MMRL、WebUI X、KsuWebUI）才会显示该按钮，它会请求同一个应用打开另一个模块。部分应用或版本会拒绝。请从管理器的模块列表打开插件（链接到 OhMyKeymint 卡片时从该卡片打开）并在那里更新。

## 安装 WebUI 插件（ADD）

### ADD-01
**下载链接被拒绝。** 只会下载 Najip/OhMyKeymint-webui-addon 的最新发布。稍后再试；如果反复出现，请反馈。

### ADD-02
**手机上没有下载工具。** 同 [UPD-02](#upd-02)：手动刷入一次本模块的最新压缩包。

### ADD-03
**无法从 GitHub 读取最新发布。** 没有网络，或达到了 GitHub API 的限制。稍等一会儿再试。

### ADD-04
**没有可安装的发布。** 最新的正式版（还没有正式版时为最新的预发布版）中还没有压缩包：可能仍在上传。这里绝不安装 Canary 构建。稍后再试，或从 [插件的发布页](https://github.com/Najip/OhMyKeymint-webui-addon/releases) 手动安装。

### ADD-05
**下载失败。** 参见 [UPD-03](#upd-03)。

### ADD-06
**下载的文件不是该插件。** 安装前会检查其模块 ID（`omk_control`）。未安装任何内容。请重试；如果反复出现，请反馈。

### ADD-07
**未找到 root 管理器的安装程序。** 参见 [UPD-06](#upd-06)。

### ADD-08
**安装程序失败。** 未更改任何内容。重启后重试，或从 [插件的发布页](https://github.com/Najip/OhMyKeymint-webui-addon/releases) 手动安装。

## 设置（SET）

### SET-01
**无法保存设置。** 模块把设置保存在 `/data/adb/` 下的小文件中（例如 `rkp_mfr_auto.mode` 和 `rkp_mfr_auto.exclude`）。写入失败：WebUI 可能失去了 root 权限，或 `/data` 已满或只读。请确认 root 管理器仍授予 WebUI root 权限，释放一些空间后重试。

### SET-02
**无法保存模式（白名单 / 黑名单）。** 原因同 [SET-01](#set-01)。仍使用原来的模式。

### SET-03
**无法保存应用列表。** 原因同 [SET-01](#set-01)。仍使用原来的列表。

### SET-04
**无法重启所选应用。** WebUI 会强行停止这些应用并清除缓存，使其以新的厂商重新启动。请手动关闭它们（最近任务，或应用信息 > 强行停止）后再打开。

### SET-05
**立即应用失败。** 立即应用会在不重启的情况下重新设置厂商属性。提示中显示了脚本的回应。请改为重启：模块会在开机时应用所有设置。

### SET-06
**无法恢复（或创建）备份。** 提示中说明了原因：`missing`（备份已被删除）、`badname`，或 `failed`（`/data` 已满或 WebUI 失去了 root 权限）。未更改任何内容。备份位于 `/data/adb/rkp_mfr_auto_backup`。

## 调试日志（LOG）

### LOG-01
**无法导出日志。** 提示中显示了原因。通常是存储不可写：`/data` 已满，或者（复制到 `/sdcard/Download` 时）开机后尚未解锁手机。请释放空间或解锁手机后重试。

### LOG-02
**反馈问题无法收集模块信息。** 开启调试日志，重启后重试。如果仍然失败，请在 [GitHub](https://github.com/Najip/RKP-Mfr-Auto-Match/issues/new/choose) 手动新建问题并描述经过。

### LOG-03
**无法复制日志。** 你的 WebUI 不允许使用剪贴板。日志文件是 `/data/adb/rkp_mfr_auto.log`。
