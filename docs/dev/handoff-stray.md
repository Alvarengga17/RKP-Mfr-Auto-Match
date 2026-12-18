# Handoff: stray files in /data/adb

Updated 2026-12-18. Why the module's files are scattered in `/data/adb`, from a file manager
screenshot of the 14T Pro (2026-12-18) and the code on `feat/lkm-spoof`. Fixed on `feat/lkm-spoof` (2026-12-18): see
[handoff.md](handoff.md), "Done 2026-12-18: tidy /data/adb". Kept for the why.

## Cause 1: every feature added its own file at the top of /data/adb

Each script builds its paths itself as `$ADB_DIR/rkp_mfr_auto.<name>` (`ADB_DIR=/data/adb`), and so does
the WebUI (`module/webroot/index.html`). There is no shared list of paths, so each new feature added
one more top-level file, and helpers added top-level folders. Count in the code today: about 50 file
names and 5 folders (`rkp_mfr_auto_backup`, `_bg`, `_export`, `_lkm`, `_tmp`).
List them with: `grep -rhoE '/data/adb/rkp_mfr_auto[A-Za-z0-9_./-]*' module | sort -u`

Who uses the 17 files seen on the phone (all still in use; none is an orphan):

| File | Used by |
| --- | --- |
| abi | post-fs-data.sh |
| applist_warn_ack, cross | WebUI, uninstall.sh |
| boot_dbg | post-fs-data.sh, uninstall.sh |
| cam_auto | rkpvb_lkm.sh, post-fs-data.sh, customize.sh, WebUI |
| exclude, mode | backup.sh, rkpvb_lkm.sh, post-fs-data.sh, WebUI |
| mfr, real_mfr | rkpvb_lkm.sh, post-fs-data.sh, rkpvb_jstr_diag_v2.sh |
| mfr_keep.pid, mfr_state, vb_lkm_kmi, vb_lkm_loaded, vb_lkm_reload | rkpvb_lkm.sh |
| mode_migrated | backup.sh (marker of an earlier settings move; can go once the new move covers it) |
| vb_lkm_auto | service.sh, rkpvb_lkm.sh, WebUI |
| vb_lkm_boot | rkpvb_lkm.sh, WebUI |

## Cause 2: files written at boot come out world-writable (0666)

On the phone, `rkp_mfr_auto.vb_lkm_boot` and `rkp_mfr_auto.vb_lkm_loaded` are `-rw-rw-rw-`.
KernelSU runs module scripts with umask 0, and `module/rkpvb_lkm.sh` writes these two with a plain
`>` and no chmod (`$BOOTSTATE` around lines 587-616, `$LOADED` at line 550). Writes that chmod
explicitly (lines 391, 798, 817) are fine. TeeKa hit the same bug the same day (its status file).
Fix: `umask 077` at the top of every script that writes state (post-fs-data.sh, service.sh,
rkpvb_lkm.sh, backup.sh, crosswebui.sh, filepick.sh), and set modes on existing files when moving them.

## Not this module's: leave alone

`ksud`, `magisk.db` (0 bytes), `susfs_probe_map`, and the folders `sui`, `teesim`, `Re-Malwack`,
`vr25`, `Stryker` and the like belong to the root manager or other modules; no file in this repo
names them.

## Also to look at during the cleanup

- `module/rkpvb_jstr_diag_v2.sh`, a diagnostic script shipped inside the module: keep only if the
  WebUI or the docs still use it.
- The OhMyKeymint WebUI addon reads this module's boot-state files: move both ends together.
