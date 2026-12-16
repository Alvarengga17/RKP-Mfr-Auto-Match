# Duck-only RKP boot-state patch (LKM + Zygisk fallback)

## The problem

Duck Detector (commit `c99a155`, 2026-12-16, "warn when RKP reports a non-green
boot state") reads the RKP provisioning-info extension (OID
`1.3.6.1.4.1.11129.2.1.30`) from the attestation chain and raises a warning when
its `vb_state` (CBOR map key 8) is not `green`. On a device with an unlocked or
non-green verified-boot state the keybox is fine but Duck flags the boot state.

`vb_state` is signed by Google's RKP server as part of the certificate, so it
**cannot be changed in the certificate bytes** — any edit breaks the chain
signature. What we *can* do is change the value Duck reads *after* the signature
has been verified, in Duck's process only, leaving the signed bytes untouched.

Conscrypt reads the extension through BoringSSL:

```
NativeCrypto_X509_get_ext_oid
  -> ASN1ToByteArray<ASN1_OCTET_STRING>(env, X509_EXTENSION_get_data(ext),
                                        i2d_ASN1_OCTET_STRING)
```

`X509_EXTENSION_get_data(ext)` returns the extension's `ASN1_OCTET_STRING`
(`struct asn1_string_st { int length; int type; unsigned char *data; long flags; }`);
its `data`/`length` is the CBOR map. `i2d_ASN1_OCTET_STRING(a, out)` then
serialises that into the byte array Java receives. Signature verification and
`getEncoded()` use BoringSSL's **saved original DER** (the `X509_CINF enc`
copy), not this parsed `ASN1_STRING`, so rewriting the parsed copy before
`i2d` runs leaves every signature valid. Duck's other raw-byte uses
(fingerprints, chain equality, PEM export) also read the original encoding.

## Why not a userspace hook

Duck hunts for exactly the hooks a userspace spoof would use: `.text` CRC checks
on libc/libart/linker, GOT/PLT walks, and a comparison of executable pages
against their backing file that catches the BRK byte a uprobe leaves as a
copy-on-write page. A global property spoof is also wrong here: it would lie
about the whole device's boot state, not just to the one detector.

## The LKM (primary path)

A **per-task CPU hardware breakpoint** (arm64 debug register, `HW_BREAKPOINT_X`)
on the first instruction of `i2d_ASN1_OCTET_STRING`. A debug register changes no
bytes anywhere — not `.text`, not the GOT, not a COW page — so none of Duck's
scans see it. It is set only on Duck's own threads, as a perf breakpoint bound to
each task, so no other process is touched and the global boot state is unchanged.

When it fires, the handler (running in Duck's thread context, so its user pages
are reachable with `copy_from_user_nofault`) reads `x0` (the `ASN1_STRING*`),
sniffs the CBOR at `->data`, and if it is the provisioning map:

- `vb_state` length ≥ 5 (`orange`/`yellow`) → overwrite with `green`, shift the
  trailing CBOR left, shrink `->length` (the map header counts *pairs*, not
  bytes, so it is untouched);
- `vb_state` length < 5 (`red`) → flip the map key `8` → `9` (both single CBOR
  bytes), so Duck finds no `vb_state` and — per its own logic, a
  missing/unverified state yields no row — raises nothing.

`i2d` is called twice by conscrypt (measure with `out=NULL`, then fill); the
first call shrinks `->length`, the second sees `green` already and is a no-op.

### The Duck-only lock

There is **no package or app-list module parameter**. The target is the
compile-time constant `TARGET_PKG = "com.eltavine.duckdetector"` in
`kernel/rkpvb.c`. The loader fills in `duck_uid` purely from that package (the
owner of `/data/data/com.eltavine.duckdetector`), and that uid is only a filter
for which processes are worth arming. The authority is in the handler: the first
time the breakpoint fires in a process it reads that process's own `argv[0]`
(`mm->arg_start`) and, unless it is exactly `TARGET_PKG`, marks the process `N`
and never patches it. A hand-edited `insmod` line with another uid therefore
still cannot spoof `vb_state` for any app but Duck.

### Lifecycle (hot load / unload)

| hook | purpose |
|------|---------|
| kprobe `commit_creds` | a zygote child took an app uid matching `duck_uid`: track the tgid, queue a task_work that arms the (main) thread |
| kprobe `wake_up_new_task` | a new thread of a tracked tgid: queue a task_work so it self-arms |
| module init | hot load while Duck is already running: snapshot its threads and arm each |
| arm time | dead armed entries are reaped here (process context), bounding memory without an exit hook |
| module exit | unregister every breakpoint and drop both kprobes — `rmmod` works at runtime |

**Context safety:** the breakpoint handler and both kprobe pre-handlers run in
atomic context, so they only touch a small spinlock-guarded tgid-state table and
do nofault user copies; everything that can sleep (register/unregister of
breakpoints) runs in process or task_work context under a mutex.

### Breakpoint address

The VA of `i2d_ASN1_OCTET_STRING` is identical in every zygote child (APEX libs
are mapped once in zygote and inherited copy-on-write), so the userspace helper
`helper/jni/rkpvb_va.c` reads **zygote64**'s own maps + the ELF dynsym of the
conscrypt `libcrypto.so` (or `libjavacrypto.so` when BoringSSL is linked static)
and prints the VA. The loader passes it as `bp_addr`. The helper must run after
zygote is up, i.e. not at `post-fs-data` — which is why loading is done after
boot, on demand (and is also why hot load is natural here).

## The Zygisk fallback (unsupported devices only)

On a device with no matching `.ko` (KMI not built, or it will not load), the
companion sets `vb_fallback` for Duck **only when** the user opted in
(`/data/adb/rkp_mfr_auto.vb_fallback` exists) **and** the kernel object is not in
`/proc/modules`. The module then GOT-patches `i2d_ASN1_OCTET_STRING` in
`libjavacrypto.so` inside Duck's process and stays resident (it cannot
`dlclose`, since the trampoline lives in it). The replacement does the same CBOR
edit on the parsed `ASN1_STRING` before calling the original.

This writes a GOT entry, which Duck's GOT/PLT scan can see — that is why it is
only the fallback, never the default. If `/proc/modules` cannot be read the
companion assumes the LKM is present and leaves the fallback off, preferring
stealth over a detectable hook.

## Build / CI

Objects are built on GitHub-hosted runners (this repo is public):

- `lkm` matrix job — one `rkpvb.ko` per GKI KMI in `ghcr.io/ylarod/ddk-min:<kmi>-<tag>`, cached on `lkm/kernel/**`; a KMI without an image or that fails to compile is skipped;
- `loader` job — `maxsteeel/lkmloader` built with `zig cc`;
- `build` job — builds the VA helper with the runner's NDK and stages the objects, loader and helper into `module/lkm/` for the flashable zip.

Nothing is committed prebuilt; the committed tree carries only sources and
`module/lkm/ko/.gitkeep`.

## Credits

Kernel-module loading uses [maxsteeel/lkmloader](https://github.com/maxsteeel/lkmloader),
which patches vermagic and resolves unexported symbols from `/proc/kallsyms` so a
generic GKI object inserts on an OEM kernel; see that project for its license.
DDK containers are [ylarod/ddk](https://github.com/ylarod/ddk).
