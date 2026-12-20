# 安装

[README](../../README.zh-CN.md) · [English](../install.md) · **简体中文**

在 KSU / APatch / Magisk 中刷入 Releases 里的 zip。如果仍存在 `rkp_nubia` 这类旧的硬编码模块，`customize.sh` 会以非破坏性方式将其禁用（可在管理器中重新启用），避免两个模块同时修改 `ro.product.manufacturer`。

- 如果从旧版本升级且 Zygisk native 库未改变（仅 WebUI / 脚本更新），`customize.sh` 会直接热安装到 `/data/adb/modules/rkp_mfr_auto`，并清除 KernelSU 的待处理 `update` 标记，使 WebUI 无需重启即可立即访问。
- 首次安装、Zygisk `.so` 发生变化，或此次更新需要重置旧的 Zygisk 设置时，会走普通安装流程，模块卡片会提示重启。
- **没有 Zygisk 时**（LKM 模式）：安装程序会通过一次热加载尝试本模块的内核对象。加载成功则以 LKM 模式安装并开启 **每次开机加载**；否则安装停止，并提示 *This module needs Zygisk, or a kernel its kernel object loads on*。见[内核对象与 LKM 模式](how-it-works.md#内核对象与-lkm-模式)。
- **热更新时已加载的内核对象保持加载**：更新中的对象相同时保留，有变化时换上新的，新的无法加载时保留旧的。设置中以 **上次更新** 显示结果（[RKP-08](troubleshooting.md#rkp-08)）。
- 更换密钥库或切换密钥库模块后，也可以在 WebUI 中点击 **立即应用**。它也会把新的状态交给已加载的内核对象。
- 卸载模块时会执行 `uninstall.sh`，删除模块的文件夹 `/data/adb/rkp_mfr_auto`（设置、状态、日志、备份和导出）以及旧版本留在 `/data/adb` 中的文件。属性会在下次重启后恢复原始值。
- 模块的所有文件都放在一个仅 root 可访问的文件夹 `/data/adb/rkp_mfr_auto` 中（`state/`、`logs/` 和工作文件夹）。从旧版本（文件散放在 `/data/adb` 中）更新时，会自动把它们移进来（安装时和首次启动时）；`logs/migrate.log` 记录每个移动的文件。

## 更新与 Canary

WebUI 的 **设置 > 更新** 仅在你点击 **检查更新** 时才会查询 GitHub，然后用你的模块管理器（KernelSU、APatch 或 Magisk）安装。三个通道：

| 通道 | 跟随内容 |
| --- | --- |
| 正式版（默认） | 最新的正式版本。 |
| 预发布 | 最新的发布版或预发布版（`vX.Y.Z-pre.N`），不含 Canary。 |
| Canary | `main` 分支的滚动 CI 构建，可能有问题，仅用于测试。 |

每次改动模块的 `main` 推送都会发布一个标签为简短版本 `vX.Y.Z-canary-<构建号>`（例如 `v0.4.9-canary-87`）的预发布（安装后模块显示的也是这个版本，发布日期就是该次构建的时间），然后删除较旧的 Canary 发布，因此始终只有一个 Canary。`vX.Y.Z` 比最新的正式版高一个修订号：`v0.4.4` 之后，Canary 是 `v0.4.5-canary-...`，下一个预发布（`v0.4.5-pre.1`）和正式版（`v0.4.5`）也是如此。只改文档的推送不会触发构建。它只含一个 zip：`rkp-mfr-auto-canary-<版本>-<提交>.zip`，说明里带有 `versionCode`，WebUI 据此判断 Canary 是否比已安装的更新。每次使用新标签，在仓库开启“不可变发布”（标签名永远不能重复使用）时也能正常工作。你也可以手动刷入该 zip。

更新过程中会在最上层打开更新窗口（页面在其后保持可见但变淡，更新结束前无法操作；之后可用 **查看更新输出** 再次打开）。窗口中显示一个带百分比的进度条（下载按实际字节数，然后是安装），下方是实时输出：尝试了哪个下载工具及其结果，然后是安装程序自己的输出。下载后会把压缩包与 GitHub 为该文件公布的 SHA-256 进行比对；不一致时会删除文件且不安装任何内容。更新失败时进度条变红并显示原因，输出会保留；进度条平滑移动而不是跳动（由 GPU 绘制，在 4 核以下或内存 2 GB 以下的手机上以每秒 30 帧绘制，手机较慢时读取进度的频率也会降低）；网络问题会自动重试（共 3 次，进度条中显示等待时间），如果都失败，**重试** 按钮会在 30 秒后解锁，留出时间排除阻止访问 GitHub 的原因（网络、VPN、私人 DNS、广告拦截器或防火墙），另有一个小的 **网络正常？反馈给我们** 链接，以防问题出在我们这边；其他原因连续失败两次时会请你用 **反馈问题** 按钮反馈（打开附带这些输出的预填 GitHub 问题页面）。如果此次更新改动了 Zygisk 代码，卡片最后会显示重启提示（**立即重启**，需点两次），而不是关闭管理器。下载只接受本仓库发布页的文件，并在安装前确认它是本模块（`id=rkp_mfr_auto`）；任何一步失败都不会更改任何内容。安装器输出保存在 `/data/adb/rkp_mfr_auto/logs/update.log`。上面的常规规则仍然适用，完成后会弹出提示说明结果：**热安装**（仅 WebUI / 脚本的更新，立即生效；管理器会缓存模块列表，所以倒数 8 秒后 WebUI 会替你关闭管理器应用，再次打开即可看到新版本；**取消**可保持打开，**立即关闭**可跳过等待；只会关闭已知的 root 管理器，其他情况只关闭 WebUI），或**需要重启**（Zygisk 代码有变化：WebUI 顶部会出现重启提示条）。

## 下载

原生 Android 没有可供 shell 脚本使用的 `curl` 或 `wget`，所以从 GitHub 更新和安装时使用模块自带的小型下载器 `bin/dl.jar`（约 3 KB，源码在 `tools/dl`，为这些模块编写）。它通过 Android 内置的 `app_process` 运行，使用手机自身的 HTTPS 和系统证书，不包含任何第三方代码。只允许 `https`（包括重定向）。如果它失败，会依次尝试 `curl`、Root 管理器自带 busybox 的 `wget` 以及 PATH 中的 `wget`。下载失败时会显示每个工具的结果，例如 `nodownload: dex: UnknownHostException ...`。

检查检测结果：
```sh
su -c cat /data/adb/modules/rkp_mfr_auto/last.log
```

在不修改属性的情况下测试检测：
```sh
su -c "/data/adb/ksu/bin/busybox sh /data/adb/modules/rkp_mfr_auto/post-fs-data.sh --dry-run"
```

`--dry-run` 会输出检测到的密钥库模块、检查过的所有密钥库、选中的 `map[3]` 厂商以及兼容性提示。
