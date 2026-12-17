# Keystore modules

[README](../README.md) · **English** · [简体中文](zh-CN/keystore.md)

The module detects which keystore / attestation provider is installed and reads the keybox that provider uses. Tested on a real device with Oh My Keymint, the ITxiao6666 fork of it, and TEESimulator. It may support other engines too (the TrickyStore family is detected the same way). **If an engine does not work for you, please report it** with the **Report Issue** button in Settings:

| Keystore module | Module ID | Keybox location |
| --- | --- | --- |
| [Oh My Keymint](https://github.com/qwq233/OhMyKeymint) (original by James Clef / qwq233, preferred) | `oh_my_keymint` | `/data/misc/keystore/omk/keybox.xml` |
| Oh My Keymint forks (for example [ITxiao6666/OhMyKeymint](https://github.com/ITxiao6666/OhMyKeymint)) | `oh_my_keymint` | `/data/misc/keystore/omk/keybox.xml` (same layout, still supported) |
| [TrickyStore](https://github.com/5ec1cff/TrickyStore) | `tricky_store` | `/data/adb/tricky_store/keybox.xml` |
| [TrickyStore OSS](https://github.com/beakthoven/TrickyStoreOSS) | `tricky_store` | `/data/adb/tricky_store/keybox.xml` (+ `[file.xml]` headers in `target.txt`) |
| [TEESimulator-RS](https://github.com/Enginex0/TEESimulator-RS) | `tricky_store` | `/data/adb/tricky_store/keybox.xml` (+ `[file.xml]` headers in `target.txt`) |
| [TEESimulator](https://github.com/JingMatrix/TEESimulator) | `teesim` | keybox referenced by every profile in `/data/adb/teesim/config.json` |
| Unknown / legacy setup | - | `/data/adb/TEESimulator/keybox.xml`, `/data/adb/omk/keybox.xml` |

How the active keybox is chosen:

- **Enabled modules win over paths that only exist.** A leftover Oh My Keymint keybox no longer overrides an enabled TrickyStore / TEESimulator install, which used to apply the wrong manufacturer.
- **The highest-priority enabled module is authoritative** (TEESimulator, then the TrickyStore family, then Oh My Keymint). Its keyboxes are checked in order and the first RKP keybox with `map[3]` is applied.
- **Multi-keybox setups are understood.** TEESimulator profiles and TrickyStore / TEESimulator-RS `[file.xml]` headers are all parsed, so an alternate keybox is still found.
- **Conflicts are reported.** If more than one keystore module is enabled, or the keyboxes in use declare different manufacturers, the WebUI shows a compatibility warning instead of silently picking one.
- **Disabled modules are not used.** If the only keystore module is disabled, the module waits instead of spoofing from stale data.

The **original Oh My Keymint by qwq233 is the preferred setup** and the one the recommended WebUI addon (see the [README](../README.md#recommended-pair)) is built for. Forks of it keep working here: they share the module id and keybox location, the WebUI names the fork's author so you can tell which one is installed, and nothing about the manufacturer matching changes. A Canary build of a keystore module (version ending in `-Canary`, such as the daily rebuilds of upstream's newest commit) is named after upstream's author, since its code is upstream's.

Only one keystore module should stay active: they hook the same keystore path, and installing a second one usually disables or breaks the first.
