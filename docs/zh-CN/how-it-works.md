# 工作原理

[README](../../README.zh-CN.md) · [English](../how-it-works.md) · **简体中文**

开机时（`post-fs-data`），模块先检测当前生效的密钥库模块及其密钥库（见[密钥库模块](keystore.md)），然后用 BusyBox 的 `awk` / `base64` / `od` 从证书扩展（`1.3.6.1.4.1.11129.2.1.30`，`map[3]`）中提取 RKP 厂商，并与 **Zygisk** 配合（必需：ReZygisk、Zygisk Next、BreZygisk、NeoZygisk、Magisk Zygisk，或任何兼容的 Zygisk 提供者）：

- **默认模式**：通过 `resetprop -n` 将 `ro.product.manufacturer` 设为 RKP 厂商；当 Oh My Keymint 未启用时，`ro.product.manufacturer_for_attestation` 也设为同一值，启用时则跟随 OMK 的 `config.toml`。这样检测器可在无 Zygisk 映射的情况下通过；我们的 Zygisk `.so` 会立即调用 `DLCLOSE_MODULE_LIBRARY`（普通应用 / 检测器中不残留任何 Zygisk 映射）。
- **Pixel 相机**：仅当真实 Pixel 相机（`com.google.android.GoogleCamera`）安装在真正的 Google Pixel 或基于 Pixel 的 ROM 上时，才恢复原始厂商（`Build.MANUFACTURER` + native 属性），以避免崩溃。GCam 移植版和 OEM 相机不做处理。
- **保留自身 `ro.product.manufacturer` 的手机**（自动，无需设置）：有些手机的厂商组件会读取该属性，读到其他值就出错。在魅族 20 系列上，相机服务会异常退出，系统自带相机一打开就关闭；在所有三星手机上，自带相机会提示“相机出错”。这类组件是原生的 vendor 进程，不是应用：Zygisk 不会进入其中，所以 **应用** 列表帮不上忙。与 Pixel 相机修复一样，模块认识这些手机（`post-fs-data.sh` 中的 `needs_stock_global`，依据 vendor 厂商和型号属性），在这些手机上不写全局的 `ro.product.manufacturer`；`ro.product.manufacturer_for_attestation` 仍会设置。本来就会看到 keybox 厂商的应用（检测器应用、Google 核心组件，以及由你的列表及其模式选中的应用）改为在自身进程内获得该值（`Build.MANUFACTURER` 和 `Build.MANUFACTURER_FOR_ATTESTATION`），随后卸载库。脚本会在 `/data/adb/rkp_mfr_auto.conf` 中记为 `STOCK_GLOBAL_MFR=1` 供 Zygisk 部分读取；这不是用户设置，每次开机都会被纠正。Duck Detector 还会在 Java 之下读取该属性（通过 libc，以及直接读属性文件），仅有 Java 层的值对它不够。在 **Android 17 及以上**，模块使用 Android 自带的按应用属性覆盖：脚本同时把 keybox 厂商写入 `ro.appcompat_override.ro.product.manufacturer`，Zygisk 部分只在 Duck Detector 的进程内开启 libc 的覆盖查找（`__system_properties_zygote_reload`）。在该进程内，所有对 `ro.product.manufacturer` 的读取都得到 keybox 厂商；相机服务和其他所有进程仍然得到手机自身的值。Duck Detector 随后会把 Build 与属性的比较报告为已跳过（“overrides active”，覆盖范围降低），而不是不一致。开启调试日志后，每个 Duck Detector 进程都会有一行 `property override on, libc says the keybox manufacturer`。在 **Android 16 及以下** 没有这种查找：以原生方式读取该属性的代码看到的是原始值，因此在这些手机上 Duck Detector 仍会显示不一致。此时模块卡片末尾会带有“(system manufacturer stock)”，首页的当前属性下方也会说明。其他手机也有同样问题？请提交 issue：只需加一行。
- **用户白名单应用**：在 WebUI **应用** 页开启的应用（保存在 `/data/adb/rkp_mfr_auto.exclude`）会通过隐蔽的 Java `Build.MANUFACTURER` 恢复，并立即调用 `DLCLOSE_MODULE_LIBRARY`，因此 `/proc/self/maps` 中不会残留常驻的 PLT hook 或 `.so` 映射。
- **黑名单模式**（WebUI **应用** 页，默认模式）：应用列表顶部的开关可在黑名单和白名单之间切换。黑名单模式下，除了你开启的应用（仍看到伪装后的厂商）以外，所有应用都会恢复其真实厂商。模式保存在 `/data/adb/rkp_mfr_auto.mode`。部分包是写死的，列表无法改变它们：检测器应用和 Google 核心包（Play 服务、Play 商店、GSF）始终看到伪装值，Pixel 相机仍由其专属修复处理。该模式需要更新后的 Zygisk 库，更新后请重启一次。从默认白名单的旧版本更新时，会一次性切换为黑名单：原来的列表和模式保存在 **设置 > 备份** 中，列表清空（因此你原来加入白名单的应用仍得到真实厂商），首页会说明原因。之后若重新选择白名单，会保持不变。
- **Root 管理器**：KernelSU、KernelSU Next、SukiSU Ultra、ReSukiSU / BakaSU、APatch、Magisk、Kitsune Mask、MMRL、WebUI X 和 KsuWebUI 始终恢复其真实厂商（隐蔽 Java 恢复后立即卸载），两种列表模式下都是如此，且没有开关，因此管理器自己的设备信息会显示手机的真实厂商。改了包名的分支不在其中：请在 **应用** 页中开启。这属于 Zygisk 库的改动，带来它的更新之后需重启一次。
- **检测器应用**：Duck Detector、Momo 等已知检测器会在自身进程内拿到 keybox 厂商（`Build.MANUFACTURER` 和 `Build.MANUFACTURER_FOR_ATTESTATION`），随后立即卸载，因此即使全局认证 ID 属性跟随 OMK，它们的 RKP 厂商检查仍会看到一致的值。
- **认证一致性检查器**：Key Attestation 和 Trust Attestor 会把 `Build.MANUFACTURER` 与 keystore 证书里认证的值比较，因此必须看到真实原始厂商，而不是 keybox 厂商。它们会在自身进程内拿到真实厂商（隐蔽 Java 恢复后立即卸载），两种列表模式下都是如此，且没有开关。若改为给它们伪装 keybox 值，会导致其 Build 与认证值的比较失败，因此在此处理，而不是当作检测器应用。
- **受保护的系统应用**：部分系统应用（最常见的是相机）在伪装厂商下会出问题，因此一组内置应用——以及你在 WebUI **设置 > 受保护的系统应用** 中添加、保存到 `/data/adb/rkp_mfr_auto.protected` 的任意包名——始终在自身进程内获得真实厂商，两种列表模式下都是如此，并且不会出现在 **应用** 列表中。检测器不受影响：它们始终被伪装，因此 Duck 保持绿色。这仅针对应用；原生 vendor 相机服务（不是应用）走的是 stock-global 路径。
- 在 KSU / APatch / Magisk 模块页面更新描述，显示检测到的密钥库模块、Zygisk 后端和 RKP 状态。

使用 **Oh My Keymint** 时，认证 ID 属性（`ro.product.manufacturer_for_attestation`）会对齐 OMK `config.toml [device] manufacturer`，而不是 keybox 的 `map[3]`。OMK 会用该文件校验 keystore2 请求的认证 ID；如果发送 keybox 厂商，密钥生成会以 `CANNOT_ATTEST_IDS` 失败，Play Integrity 掉到 BASIC。全局 `ro.product.manufacturer` 仍然跟随 `map[3]`，两者不一致时 WebUI 会同时显示并给出说明。

如果密钥库不是 RKP（没有 `map[3]`），或手机已经匹配，则不会修改任何内容。
