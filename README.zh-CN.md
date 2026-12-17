<p align="center">
  <img src="module/webroot/logo.png" width="128" alt="RKP 厂商自动匹配">
</p>

<h1 align="center">RKP 厂商自动匹配</h1>

<p align="center">
  <a href="https://github.com/Najip/RKP-Mfr-Auto-Match/releases"><img src="https://img.shields.io/github/v/release/Najip/RKP-Mfr-Auto-Match?include_prereleases&label=release" alt="release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/Najip/RKP-Mfr-Auto-Match" alt="license"></a>
  <img src="https://img.shields.io/badge/root-KernelSU%20%7C%20APatch%20%7C%20Magisk-3d85f8" alt="root">
</p>

<p align="center"><a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a></p>

用于 KSU / APatch / Magisk 的简单模块：根据当前生效的 RKP 密钥库自动匹配厂商属性。

本模块不再硬编码 `nubia`（或公开 RKP 密钥库所属的其他 OEM），而是在开机时直接从你的密钥库模块**实际使用**的 `keybox.xml` 中读取 `map[3]`，通过 `resetprop` 应用。按应用的部分（Pixel 相机、你的应用列表、检测器应用）由 Zygisk 处理；若模块的内核对象能在你的内核上加载，也可由内核完成（LKM 模式，无需 Zygisk）。之后更换其他公开 RKP 密钥库时仍然有效。

<table align="center">
  <tr>
    <td><img src="docs/images/home.png" width="280" alt="主页"></td>
    <td><img src="docs/images/apps.png" width="280" alt="应用页"></td>
  </tr>
</table>

## 快速开始

1. 需要一个 Zygisk 提供者（ReZygisk、Zygisk Next、BreZygisk、NeoZygisk、Magisk Zygisk 等），或一个能加载本模块内核对象的内核（LKM 模式，见下文），以及一个密钥库模块（首选原版 [Oh My Keymint](https://github.com/qwq233/OhMyKeymint)；也能检测 TrickyStore、TrickyStore OSS、TEESimulator 和 TEESimulator-RS）。
2. 在 KSU / APatch / Magisk 中刷入 Releases 里的 zip。更新为热安装；只有模块卡片提示时才需要重启。
3. 打开模块 WebUI 查看检测结果。如果你的密钥库不是 RKP，或手机本来就一致，模块不会改动任何内容。

## 内核对象（LKM）

本模块为 GKI 内核（`android12-5.10` 至 `android17-6.18`）附带一个小型内核对象。它不修改任何可被 hook 扫描发现的内存：只在它服务的应用中使用 CPU 硬件断点。设置中的卡片 **为所选应用伪装启动状态（内核）**：

- **为所选应用伪装启动状态。** 当密钥库的 RKP 证书记录的启动状态不是 green 时，Duck Detector 和你开启的应用（应用页每个应用下方的 **启动状态** 开关）读到 `green`。已签名的证书本身从不改变。[RKP-08](docs/zh-CN/troubleshooting.md#rkp-08)
- **内核设置制造商**（默认开启）。内核对象加载后，会在每个应用启动时设置其 `Build.MANUFACTURER`。Zygisk 只处理内核做不到的部分：Pixel 相机修复、Android 17 检测器覆盖和较长的值。首页显示 **模式：LKM** 或 **模式：Zygisk** 及原因。
- **LKM 模式，无需 Zygisk。** 没有 Zygisk 提供者时，安装程序会尝试加载内核对象；加载成功则以 LKM 模式安装，首页显示 *使用 LKM，无需 Zygisk*。[RKP-02](docs/zh-CN/troubleshooting.md#rkp-02)
- **一个热加载 / 热卸载按钮**，无需重启。模块更新会保持已加载的对象（仅在有变化时换上新的；新的失败时保留旧的），**立即应用** 也会把新的密钥库状态交给已加载的对象。**每次开机加载** 需手动开启，并有开机保护，故障对象不会导致 bootloop。
- **其他内核。** 自定义 GKI 内核可以手动选择 KMI，或使用 **从启动镜像制作**（已有可用对象时显示为灰色；勾选 **仍然制作并加载** 才可使用，新的无法加载时保留旧的）。非 GKI 内核可以在分支中[构建自己的对象](docs/zh-CN/custom-lkm.md)。

遇到问题？在 WebUI 中打开 **设置 > 反馈问题**。如果某个密钥库引擎无法使用，也请反馈。

## 文档

| 页面 | 内容 |
| --- | --- |
| [密钥库模块](docs/zh-CN/keystore.md) | 支持的模块、密钥库位置、如何选定生效的密钥库 |
| [工作原理](docs/zh-CN/how-it-works.md) | 属性、Zygisk 按应用恢复、白名单 / 黑名单模式、检测器应用、Oh My Keymint 认证 ID、内核对象与 LKM 模式 |
| [安装](docs/zh-CN/install.md) | 安装、热安装、无 Zygisk 的 LKM 模式、更新、卸载、dry-run |
| [WebUI](docs/zh-CN/webui.md) | 首页、应用、设置标签页 |
| [说明](docs/zh-CN/notes.md) | Pixel 相机、严格的银行 / UPI 应用 |
| [故障排查](docs/zh-CN/troubleshooting.md) | WebUI 中每个错误代码的含义与处理方法 |
| [自行构建 rkpvb.ko](docs/zh-CN/custom-lkm.md) | 在你的分叉中为非 GKI 或自定义内核构建启动状态内核对象 |
| [路线图](docs/roadmap.md) | 计划内容与原因（英文） |

## 推荐搭配

[Najip/OhMyKeymint-webui-addon](https://github.com/Najip/OhMyKeymint-webui-addon)：原版 [Oh My Keymint](https://github.com/qwq233/OhMyKeymint)（qwq233）的独立 KernelSU WebUI 附加模块。可编辑 OMK 的目标列表、信任值、设备身份、过滤以及 TEE / StrongBox keybox，并在其首页和模块管理器中显示 OMK 状态。

在 RKP Manufacturer Auto-Match 之外同时安装原版 Oh My Keymint 和这个附加模块是**可选但推荐的**；三者可以配合使用，并且互相推荐（OhMyKeymint-webui-addon 的 README 也推荐本模块）。本模块的安装程序只会打印一条简短说明（🟢 已安装 / 🟡 可选，附链接），不会询问，也不会为它们安装或更改任何东西。

本模块的主页有对应的**推荐模块**卡片：已安装时显示 🔗 **已连接**，未安装时显示 🟡 黄色和**安装**按钮。按钮会从 GitHub 下载最新的正式版；还没有正式版时下载最新的预发布版，绝不下载 Canary 构建（仅限该仓库，并校验确为该附加模块），再通过你的模块管理器安装，无需浏览器。失败时不会更改任何内容。


### 一起使用更好（可选）

每个模块都能单独使用。一起安装时还能：

- **立即应用新的密钥库。** 在附加模块的密钥库标签中应用、恢复或删除密钥库后，会立即在 RKP-Mfr-Auto-Match 中应用（它的“立即应用”），制造商属性无需重启即可跟随密钥库。
- **互相检查。** 附加模块的**健康**标签有一行检查 RKP-Mfr-Auto-Match：制造商属性是否与你的密钥库一致、是否需要 Zygisk；若它尚未跟上，会提供 **在 RKP 中应用密钥库** 按钮。
- **共享更新。** 开启更新检查后，每个 WebUI 都会在首页顶部显示另一个模块的更新，并带有在同一管理器中打开对方 WebUI 的按钮（KernelSU 及其分支、APatch、MMRL、WebUI X、KsuWebUI）。
- **显示连接。** 已安装另一个模块时，推荐模块卡片显示 🔗 **已连接**；未安装时显示 🟡 和 **安装** 按钮。
- **共享启动状态。** 插件的密钥库标签页显示 keybox 的 RKP 启动状态，以及内核补丁加载时 Duck Detector 和你所选应用读到的值，并附有打开本模块内核补丁卡片的按钮。其目标标签页切换到 **启动状态（RKP）** 时，编辑的是与本模块应用页中每个应用下方 **启动状态** 开关相同的按应用列表。

## 路线图

由易到难，详情见 [docs/roadmap.md](docs/roadmap.md)。

- [x] 从密钥库自动读取 `map[3]` 厂商
- [x] WebUI（首页 / 应用 / 设置，主题）
- [x] Zygisk 按应用恢复、Pixel 相机检测、可编辑白名单
- [x] 调试日志和预填的问题反馈按钮（开发者日志工具已隐藏）
- [x] 热安装以及 KernelSU / Next 更新支持
- [x] WebUI 内置更新器，含正式版 / 预发布 / Canary 通道（CI 滚动 Canary 构建）
- [x] Oh My Keymint / TrickyStore / TrickyStore OSS / TEESimulator / TEESimulator-RS 检测与密钥库发现
- [x] 跟随系统语言的英文 + 简体中文 WebUI
- [x] 带预填字段的问题报告按钮
- [x] WebUI 属性健康检查
- [x] 通过内核对象为所选应用伪装启动状态（硬件断点，热加载）
- [x] LKM 模式：内核设置制造商，内核对象可加载时无需 Zygisk 即可安装
- [ ] 仅认证测试模式
- [ ] 只读密钥库 / OMK 审计助手
- [ ] Zygisk Next（ZN）API 模式
- [ ] 跟进检测器变化

## 致谢

- [dlagia](https://github.com/dlagia)：最初的想法与 RKP 厂商修复脚本（[`archive/fix-rkp.sh`](archive/fix-rkp.sh)），本模块由此发展而来。
- [qwq233/OhMyKeymint](https://github.com/qwq233/OhMyKeymint)：原版 Oh My Keymint，首选的密钥库模块。
- [ITxiao6666/OhMyKeymint](https://github.com/ITxiao6666/OhMyKeymint)：它的分支版本，最初测试所用的环境，仍受支持。
- [5ec1cff/TrickyStore](https://github.com/5ec1cff/TrickyStore)、[beakthoven/TrickyStoreOSS](https://github.com/beakthoven/TrickyStoreOSS)、[JingMatrix/TEESimulator](https://github.com/JingMatrix/TEESimulator)、[Enginex0/TEESimulator-RS](https://github.com/Enginex0/TEESimulator-RS)：受支持的密钥库提供者。
