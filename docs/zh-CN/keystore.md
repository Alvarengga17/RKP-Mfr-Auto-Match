# 密钥库模块

[README](../../README.zh-CN.md) · [English](../keystore.md) · **简体中文**

模块会检测设备上安装的密钥库 / 认证提供者，并读取该提供者使用的密钥库。已在真机上用 Oh My Keymint、它的 ITxiao6666 分支版本和 TEESimulator 测试过。也可能支持其他引擎（TrickyStore 系列以相同方式检测）。**如果某个引擎无法正常使用，请反馈**，可使用设置里的 **反馈问题** 按钮：

| 密钥库模块 | 模块 ID | 密钥库位置 |
| --- | --- | --- |
| [Oh My Keymint](https://github.com/qwq233/OhMyKeymint)（James Clef / qwq233 的原版，首选） | `oh_my_keymint` | `/data/misc/keystore/omk/keybox.xml` |
| Oh My Keymint 分支版本（例如 [ITxiao6666/OhMyKeymint](https://github.com/ITxiao6666/OhMyKeymint)） | `oh_my_keymint` | `/data/misc/keystore/omk/keybox.xml`（结构相同，仍受支持） |
| [TrickyStore](https://github.com/5ec1cff/TrickyStore) | `tricky_store` | `/data/adb/tricky_store/keybox.xml` |
| [TrickyStore OSS](https://github.com/beakthoven/TrickyStoreOSS) | `tricky_store` | `/data/adb/tricky_store/keybox.xml`（以及 `target.txt` 中的 `[file.xml]` 标题） |
| [TEESimulator-RS](https://github.com/Enginex0/TEESimulator-RS) | `tricky_store` | `/data/adb/tricky_store/keybox.xml`（以及 `target.txt` 中的 `[file.xml]` 标题） |
| [TEESimulator](https://github.com/JingMatrix/TEESimulator) | `teesim` | `/data/adb/teesim/config.json` 中每个 profile 引用的密钥库 |
| 未知 / 旧版环境 | - | `/data/adb/TEESimulator/keybox.xml`、`/data/adb/omk/keybox.xml` |

当前密钥库的选择规则：

- **已启用的模块优先于仅存在于磁盘上的路径。** 残留的 Oh My Keymint 密钥库不会再覆盖已启用的 TrickyStore / TEESimulator，此前这会导致应用错误的厂商。
- **优先级最高的已启用模块具有决定权**（TEESimulator → TrickyStore 系列 → Oh My Keymint）。按其密钥库顺序检查，第一个包含 `map[3]` 的 RKP 密钥库生效。
- **支持多密钥库配置。** 会解析 TEESimulator 的 profile，以及 TrickyStore / TEESimulator-RS 的 `[file.xml]` 标题，因此备用密钥库也能被发现。
- **冲突会被报告。** 若同时启用多个密钥库模块，或正在使用的密钥库声明了不同的厂商，WebUI 会显示兼容性提示，而不是静默选择其中一个。
- **不会使用已禁用的模块。** 如果唯一的密钥库模块处于禁用状态，模块会等待，而不是用过期数据伪装。

**首选 qwq233 的原版 Oh My Keymint**，下面推荐的 WebUI 附加模块也是为它而做。它的分支版本在这里依然可用：它们使用相同的模块 ID 和密钥库位置，WebUI 会显示分支作者以便你分辨安装的是哪一个，厂商匹配逻辑不变。密钥库模块的 Canary 构建（版本以 `-Canary` 结尾，例如每日重新构建上游最新提交的版本）会显示上游作者，因为其代码来自上游。

同一时间只应保留一个密钥库模块：它们挂接同一个 keystore 路径，安装第二个通常会禁用或破坏第一个。
