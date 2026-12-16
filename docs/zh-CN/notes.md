# 关于 Pixel 相机与严格的银行 / UPI 应用

[README](../../README.zh-CN.md) · [English](../notes.md) · **简体中文**

- **Pixel 相机**：仅在真正的 Pixel（品牌 / 系统厂商为 `google`）或基于 Pixel 的 ROM 上检测。判断依据包括：存在 Google 的 `com.google.android.feature.PIXEL_EXPERIENCE` 特性、ROM 预装 Pixel 相机，或 ROM 自身属性表明其为 PixelOS、Pixel Experience、Evolution X、Project Elixir、DerpFest、Infinity-X、PixelPlusUI、YAAP、AfterLife、Pixel Extended、Project Blaze、Voltage 或 Statix。未内置 Pixel 相机的 Lineage 系 ROM（如 crDroid）会被跳过。可在首页查看 Pixel 相机修复提示。如果其他相机应用崩溃，将其加入 **应用** 白名单即可。
- **系统自带相机一打开就关闭**（启用本模块时，无论 **应用** 列表如何设置都会出现，禁用模块后恢复正常）：厂商的相机服务自己读取 `ro.product.manufacturer`。已知于魅族 20 系列和 Android 17 及以上的三星手机，模块会在这些手机上自动保留该属性；其他手机在相机服务第一次崩溃后由相机安全网自动切换（见[工作原理](how-it-works.md)）。其他手机出现时，请提交 issue 并注明手机型号：需要把它加入模块。
- **严格的银行 / UPI 应用**：
  1. 先在 **应用** 白名单中开启该应用，然后强行停止并重新打开。白名单应用使用隐蔽的 Java 恢复并立即 `dlclose`，内存中不会保留 Zygisk `.so`。
  2. 如果仍有问题，请在设置中开启 **启用调试日志**，复现一次问题，然后点击 **反馈问题**（打开预填的 GitHub 问题表单）。请在那里反馈，不要在聊天中发送。
