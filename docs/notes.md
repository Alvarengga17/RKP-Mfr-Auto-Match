# Notes: Pixel Camera & strict banking / UPI apps

[README](../README.md) · **English** · [简体中文](zh-CN/notes.md)

- **Pixel Camera**: detected only on a real Pixel (brand / system manufacturer is `google`) or a Pixel based ROM. That means any of: the Google `com.google.android.feature.PIXEL_EXPERIENCE` flag is there, Pixel Camera comes preinstalled in the ROM, or the ROM's own props show it's PixelOS, Pixel Experience, Evolution X, Project Elixir, DerpFest, Infinity-X, PixelPlusUI, YAAP, AfterLife, Pixel Extended, Project Blaze, Voltage or Statix. Lineage based ROMs (crDroid etc.) without Pixel Camera built in are skipped. Check Home for "Pixel Camera detected, fix applied". If some other camera app crashes for you, just turn it on in the **Apps** whitelist.
- **The phone's own camera closes at once** (with the module on, whatever the **Apps** list says, and fine again with the module off): the vendor's camera service reads `ro.product.manufacturer` itself. Known on the Meizu 20 family and on Samsung with Android 17 or newer, where the module leaves that prop alone by itself. On any other phone the camera safety net switches it to its own value after the first camera service crash (see [How it works](how-it-works.md)). If the camera still fails, please open an issue with the phone model and Android version.
- **Strict banking / UPI apps**:
  1. Toggle the app on in the **Apps** whitelist and force-stop/reopen it. User-whitelisted apps use stealth Java restore + immediate `dlclose` so no Zygisk `.so` stays mapped in memory.
  2. If you still hit issues, turn on **Enable debug log** in Settings, reproduce the issue once, then tap **Report Issue** (opens a pre-filled GitHub bug report). Please report there, not in chats.
