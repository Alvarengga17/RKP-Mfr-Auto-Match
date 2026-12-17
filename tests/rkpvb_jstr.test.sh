#!/bin/sh
# rkpvb_jstr finds the java.lang.String objects behind Build.MANUFACTURER and Build.MANUFACTURER_FOR_ATTESTATION in
# zygote64 by their contents and by the static slots that point at them (MODEL right after them, DEVICE, BRAND, ...
# nearby), then checks and rewrites them in place. On the host a small process lays out the same shapes below 4 GiB:
# the two Strings, decoys with the same text (a wrong count, another class), a lone reference elsewhere, and a fake
# block of Build's static fields in name order.
cd "$(dirname "$0")/.."
CC=$(command -v cc || command -v gcc || command -v clang)
[ -n "$CC" ] || { echo "SKIP rkpvb_jstr (no C compiler)"; exit 0; }
case "$(uname -s)" in Linux) ;; *) echo "SKIP rkpvb_jstr (needs Linux /proc)"; exit 0 ;; esac
T=$(mktemp -d)
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got='$2' want='$3'"; fail=1; fi; }
has()   { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
"$CC" -std=c11 -O2 -o "$T/jstr" lkm/helper/jni/rkpvb_jstr.c || { echo "FAIL helper does not compile"; exit 1; }

cat > "$T/fake.c" <<'C'
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#define SK 0x70000010u   /* java.lang.String's class */
#define OK 0x70000020u   /* another class */
static unsigned char *base;
static void str(uint32_t at, uint32_t klass, const char *s, int count) {
	unsigned char *o = base + (at - 0x40000000u);
	memcpy(o, &klass, 4); memset(o + 4, 0, 4); memcpy(o + 8, &count, 4); memset(o + 12, 0, 4); memcpy(o + 16, s, strlen(s));
}
static void ref(uint32_t at, uint32_t v) { memcpy(base + (at - 0x40000000u), &v, 4); }
int main(int argc, char **argv) {
	base = mmap((void *)0x40000000, 1 << 20, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
	if (base != (void *)0x40000000) { perror("mmap"); return 1; }
	int replaced = argc > 1;
	str(0x40001000, SK, "Google", 12);        /* Build.MANUFACTURER */
	str(0x40001040, SK, "Google", 12);        /* Build.MANUFACTURER_FOR_ATTESTATION: same text, its own object */
	str(0x40001080, SK, "Google", 14);        /* decoy: wrong count */
	str(0x400010c0, OK, "Google", 12);        /* decoy: not a String */
	str(0x40001100, SK, "Google", 12);        /* a copy referenced from somewhere else */
	str(0x40002000, SK, "Pixel 9", 14);       /* Build.MODEL */
	str(0x40002040, SK, "tokay", 10);         /* Build.DEVICE */
	str(0x40002080, SK, "google", 12);        /* Build.BRAND */
	str(0x400020c0, SK, "tokay_beta", 20);    /* Build.PRODUCT */
	str(0x40002100, SK, "Xiaomi", 12);        /* what a Zygisk module would set */
	/* Build's static reference fields, by name: BRAND .. DEVICE .. MANUFACTURER, MANUFACTURER_FOR_ATTESTATION, MODEL .. PRODUCT */
	ref(0x40030000, 0x40002080);
	ref(0x4003000c, 0x40002040);
	ref(0x40030020, replaced ? 0x40002100 : 0x40001000);
	ref(0x40030024, 0x40001040);
	ref(0x40030028, 0x40002000);
	ref(0x40030034, 0x400020c0);
	ref(0x40050000, 0x40001100);              /* the lone reference: no Build values around it */
	prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
	printf("READY\n"); fflush(stdout);
	for (;;) pause();
}
C
"$CC" -O1 -o "$T/fake" "$T/fake.c" || { echo "FAIL fake heap does not compile"; exit 1; }
start_fake() { "$T/fake" "$@" > "$T/fake.out" & FAKE=$!; i=0; while ! grep -q READY "$T/fake.out" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
F1=0x40030020:0x40001000; F2=0x40030024:0x40001040

start_fake
o=$(JSTR_TEST_ALL_ANON=1 "$T/jstr" find "$FAKE" Google "Pixel 9" tokay google tokay_beta 2>&1)
has "find: ok" "$o" "JSTR_FIND=ok"
has "find: String's class learned" "$o" "JSTR_KLASS=0x70000010"
has "find: MANUFACTURER" "$o" "JSTR_FIELD=$F1:"
has "find: MANUFACTURER_FOR_ATTESTATION" "$o" "JSTR_FIELD=$F2:"
check "find: just those two fields" "$(printf '%s\n' "$o" | grep -c '^JSTR_FIELD=')" "2"
has "find: the lone reference is no field" "$o" "JSTR_OTHER=0x40050000:0x40001100:0"
has "find: room in its size step" "$o" "JSTR_CAP=8"
check "check: as zygote left them" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 $F2 | head -n 2 | tr '\n' ' ')" "JSTR_SEEN=0x40030020|same|Google JSTR_SEEN=0x40030024|same|Google "
check "patch: too long for its size step" "$("$T/jstr" patch "$FAKE" 0x70000010 Google Fairphone $F1 $F2)" "JSTR_PATCH=does-not-fit"
check "patch: a wrong old value changes nothing" "$("$T/jstr" patch "$FAKE" 0x70000010 Samsung Xiaomi $F1 $F2 | tail -n 1)" "JSTR_PATCH=none"
o=$("$T/jstr" patch "$FAKE" 0x70000010 Google Xiaomi $F1 $F2)
check "patch: both fields" "$(printf '%s\n' "$o" | grep -c '|ok$')" "2"
has "patch: ok" "$o" "JSTR_PATCH=ok"
check "check: the app now reads the new value" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 $F2 | head -n 2 | tr '\n' ' ')" "JSTR_SEEN=0x40030020|same|Xiaomi JSTR_SEEN=0x40030024|same|Xiaomi "
o=$(JSTR_TEST_ALL_ANON=1 "$T/jstr" find "$FAKE" Google "Pixel 9" tokay google tokay_beta 2>&1)
has "the copy elsewhere is untouched" "$o" "JSTR_OTHER=0x40050000:0x40001100"
check "patch: back" "$("$T/jstr" patch "$FAKE" 0x70000010 Xiaomi Google $F1 $F2 | tail -n 1)" "JSTR_PATCH=ok"
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null

# an app where a Zygisk module already set Build.MANUFACTURER to a String of its own
start_fake replaced
check "check: replaced by another String" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 | head -n 1)" "JSTR_SEEN=0x40030020|replaced|Xiaomi"
has "patch: leaves a replaced field alone" "$("$T/jstr" patch "$FAKE" 0x70000010 Google Xiaomi $F1)" "JSTR_DONE=0x40030020|replaced"
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null
rm -rf "$T"
[ $fail = 0 ] && echo "PASS rkpvb_jstr" || { echo "SOME FAILED"; exit 1; }
