#!/bin/sh
# "Make the object from the boot image": the helper reads the kernel out of a boot image (header v2 and v4, raw, LZ4
# legacy and frame, gzip left for zcat), finds the kernel's release and the vermagic it asks of modules, and writes an
# object copy with that vermagic. Boot images and kernels are built here byte by byte (python3, standard library only).
cd "$(dirname "$0")/.."
fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
CC=$(command -v cc || command -v gcc || command -v clang)
[ -n "$CC" ] && command -v python3 >/dev/null || { echo "SKIP rkpvb_kimg (needs a C compiler and python3)"; exit 0; }
"$CC" -std=c11 -O1 -o "$T/h" lkm/helper/jni/rkpvb_va.c lkm/helper/jni/rkpvb_kimg.c || { echo "FAIL helper does not compile"; exit 1; }
REL="5.10.226-android12-9-00004-gabc123"
VM="$REL SMP preempt mod_unload modversions aarch64"

python3 - "$T" "$REL" "$VM" <<'PY'
import gzip, struct, sys
T, REL, VM = sys.argv[1], sys.argv[2], sys.argv[3]
# an arm64 Image: its header (magic at 0x38), the decoys a real kernel has, the banner and the vermagic string
img = bytearray(64); img[0x38:0x3c] = b"ARM\x64"
img += b"\0" * 100 + b"%s version magic '%s' should be '%s'\n\0"
img += REL.encode() + b"\0"                                   # UTS_RELEASE alone: not the vermagic
img += b"\0Linux version %s (%s@%s) (%s) %s\n\0"              # the /proc banner's format, not the banner
img += b"\0Linux version " + REL.encode() + b" (builder@host) (Android clang 17) #1 SMP PREEMPT Mon Dec 1 2026\n\0"
img += b"\0" + REL.encode() + b" SMP not a vermagic: has a colon\0"
img += b"\0" + VM.encode() + b"\0" + bytes(range(256)) * 40
open(T + "/Image", "wb").write(img)
open(T + "/Image.gz", "wb").write(gzip.compress(bytes(img)))

def lz4_block(data):
    # literals, one match (offset 4, length 12) when the data allows, literals to the end: a valid LZ4 block
    out = bytearray()
    def lit(seq, mlen=None, off=None):
        n = len(seq); tok = (min(n, 15) << 4) | (0 if mlen is None else min(mlen - 4, 15))
        out.append(tok)
        if n >= 15:
            r = n - 15
            while r >= 255: out.append(255); r -= 255
            out.append(r)
        out.extend(seq)
        if mlen is not None:
            out.extend(struct.pack("<H", off))
            if mlen - 4 >= 15:
                r = mlen - 4 - 15
                while r >= 255: out.append(255); r -= 255
                out.append(r)
    lit(b"abcd", 12, 4)          # "abcd" then "abcdabcdabcd"
    lit(data)                     # the rest as literals
    return bytes(out), b"abcd" * 4 + data
blk, plain = lz4_block(bytes(img))
open(T + "/Image.plain", "wb").write(plain)
legacy = struct.pack("<I", 0x184C2102) + struct.pack("<I", len(blk)) + blk
open(T + "/Image.lz4", "wb").write(legacy)
# frame: FLG 0x60 (version 1, independent blocks), BD 0x70, HC; a stored block, then a compressed one, end mark
half = len(plain) // 2
b2, p2 = lz4_block(plain[half:][16:])
assert p2 == b"abcd" * 4 + plain[half:][16:]
frame = struct.pack("<I", 0x184D2204) + bytes([0x60, 0x70, 0x00])
frame += struct.pack("<I", half | 0x80000000) + plain[:half]
frame += struct.pack("<I", len(b2)) + b2 + struct.pack("<I", 0)
open(T + "/Image.lz4f", "wb").write(frame)
open(T + "/Image.lz4f.plain", "wb").write(plain[:half] + p2)

def boot_v2(kernel, page=4096):
    h = bytearray(page); h[0:8] = b"ANDROID!"
    struct.pack_into("<I", h, 8, len(kernel)); struct.pack_into("<I", h, 36, page); struct.pack_into("<I", h, 40, 2)
    pad = (-len(kernel)) % page
    return bytes(h) + kernel + b"\0" * pad + b"RAMDISK" * 10
def boot_v4(kernel):
    h = bytearray(4096); h[0:8] = b"ANDROID!"
    struct.pack_into("<I", h, 8, len(kernel)); struct.pack_into("<I", h, 12, 70); struct.pack_into("<I", h, 40, 4)
    return bytes(h) + kernel + b"\0" * ((-len(kernel)) % 4096) + b"R" * 70
open(T + "/boot_v2.img", "wb").write(boot_v2(bytes(img), 2048))
open(T + "/boot_v4_lz4.img", "wb").write(boot_v4(legacy))
open(T + "/boot_v4_gz.img", "wb").write(boot_v4(gzip.compress(bytes(img))))
open(T + "/init_boot.img", "wb").write(boot_v4(b""))
vb = bytearray(8192); vb[0:8] = b"VNDRBOOT"; open(T + "/vendor_boot.img", "wb").write(bytes(vb))
open(T + "/junk.img", "wb").write(b"\x7fELF" + b"\0" * 5000)
PY

# --- the kernel out of a boot image ---
o=$("$T/h" --kimg "$T/boot_v2.img" "$T/k1")
has "v2: ok" "$o" "KIMG=ok"; has "v2: format" "$o" "KIMG_FMT=boot-v2"; has "v2: plain arm64 Image" "$o" "KIMG_COMP=none"
cmp -s "$T/k1" "$T/Image" && echo "ok   v2: the kernel, page size 2048" || { echo "FAIL v2 kernel bytes"; fail=1; }
o=$("$T/h" --kimg "$T/boot_v4_lz4.img" "$T/k2")
has "v4 lz4: unpacked here" "$o" "KIMG_COMP=none"
cmp -s "$T/k2" "$T/Image.plain" && echo "ok   v4 lz4 legacy: the kernel, matches included" || { echo "FAIL lz4 legacy bytes"; fail=1; }
o=$("$T/h" --kimg "$T/Image.lz4f" "$T/k3")
has "raw lz4 frame file: a kernel by itself" "$o" "KIMG_FMT=raw"
cmp -s "$T/k3" "$T/Image.lz4f.plain" && echo "ok   lz4 frame: stored and compressed blocks" || { echo "FAIL lz4 frame bytes"; fail=1; }
o=$("$T/h" --kimg "$T/boot_v4_gz.img" "$T/k4")
has "v4 gzip: left for zcat" "$o" "KIMG_COMP=gzip"
gzip -dc "$T/k4" > "$T/k4.raw" 2>/dev/null && cmp -s "$T/k4.raw" "$T/Image" && echo "ok   gzip kernel unpacks to the Image" || { echo "FAIL gzip kernel"; fail=1; }
check "init_boot: no kernel" "$("$T/h" --kimg "$T/init_boot.img" "$T/k5" | tail -n 1)" "KIMG=nokernel"
check "vendor_boot: not a boot image" "$("$T/h" --kimg "$T/vendor_boot.img" "$T/k6" | tail -n 1)" "KIMG=notboot"
check "unreadable source" "$("$T/h" --kimg "$T/missing.img" "$T/k7" | tail -n 1)" "KIMG=readfail"
printf '\002\041\114\030\020\000\000\000garbage-garbage!' > "$T/bad.lz4"
check "broken lz4 is refused" "$("$T/h" --kimg "$T/bad.lz4" "$T/k8" | tail -n 1)" "KIMG=badlz4"

# --- release and vermagic ---
o=$("$T/h" --kver "$T/Image")
check "release from the banner" "$(printf '%s\n' "$o" | sed -n 's/^KVER_RELEASE=//p')" "$REL"
check "vermagic string, decoys skipped" "$(printf '%s\n' "$o" | sed -n 's/^KVER_VERMAGIC=//p')" "$VM"
o=$("$T/h" --kver "$T/junk.img"); has "no banner: empty release" "$o" "KVER_RELEASE=$"

# --- an object copy with that vermagic ---
printf '%s\n' '__attribute__((section(".modinfo"), used)) static const char a[] = "license=GPL";' \
  '__attribute__((section(".modinfo"), used)) static const char b[] = "vermagic=5.10.0 SMP preempt mod_unload modversions aarch64";' \
  '__attribute__((section(".modinfo"), used)) static const char c[] = "name=rkpvb";' 'int rkpvb_code(void) { return 42; }' > "$T/m.c"
"$CC" -c -o "$T/in.ko" "$T/m.c"
check "rewrite: ok" "$("$T/h" --ko-vermagic "$T/in.ko" "$T/out.ko" "$VM")" "KOV=ok"
o=$("$T/h" --ko "$T/out.ko")
has "rewrite: new vermagic" "$o" "KO_VERMAGIC=$VM"
has "rewrite: the name is kept" "$o" "KO_NAME=rkpvb"
if command -v readelf >/dev/null; then
  readelf -p .modinfo "$T/out.ko" 2>/dev/null | grep -q "license=GPL" && echo "ok   rewrite: other entries kept" || { echo "FAIL license entry lost"; fail=1; }
  [ "$(readelf -s "$T/out.ko" 2>/dev/null | grep -c rkpvb_code)" = 1 ] && echo "ok   rewrite: the rest of the object untouched" || { echo "FAIL symbols"; fail=1; }
fi
check "rewrite: a vermagic with odd characters is refused" "$("$T/h" --ko-vermagic "$T/in.ko" "$T/o2.ko" "5.10 \$(reboot)")" "KOV=bad"
check "rewrite: not an object" "$("$T/h" --ko-vermagic "$T/Image" "$T/o3.ko" "$VM")" "KOV=bad"

[ $fail = 0 ] && echo "PASS rkpvb_kimg" || { echo "SOME FAILED"; exit 1; }
