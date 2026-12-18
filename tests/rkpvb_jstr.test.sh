#!/bin/sh
# rkpvb_jstr finds the java.lang.String objects behind Build.MANUFACTURER and Build.MANUFACTURER_FOR_ATTESTATION in
# zygote64 by their contents and by the static slots that point at them (the last ones before MODEL), then checks and
# rewrites them in place. On the host a small process lays out the same shapes below 4 GiB as HyperOS 3 on a Xiaomi
# phone: BRAND with the manufacturer's text too, two OEM fields between MANUFACTURER_FOR_ATTESTATION and MODEL, decoys
# with the same text (a wrong count, another class) and a lone reference elsewhere.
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
	/* HyperOS 3 on a Xiaomi phone: BRAND holds the manufacturer's text too, and two fields sit before MODEL */
	str(0x40001000, SK, "Xiaomi", 12);        /* Build.MANUFACTURER */
	str(0x40001040, SK, "Xiaomi", 12);        /* Build.MANUFACTURER_FOR_ATTESTATION: same text, its own object */
	str(0x40001080, SK, "Xiaomi", 14);        /* decoy: wrong count */
	str(0x400010c0, OK, "Xiaomi", 12);        /* decoy: not a String */
	str(0x40001100, SK, "Xiaomi", 12);        /* a copy referenced from somewhere else */
	str(0x40001140, SK, "Xiaomi", 12);        /* Build.BRAND */
	str(0x40001180, SK, "Xiaomi", 12);        /* Build.BRAND_FOR_ATTESTATION */
	str(0x40002000, SK, "2407FPN8EG", 20);    /* Build.MODEL */
	str(0x40002040, SK, "2407FPN8EG", 20);    /* Build.MODEL_FOR_ATTESTATION */
	str(0x40002080, SK, "rothko", 12);        /* Build.DEVICE */
	str(0x400020c0, SK, "rothko", 12);        /* Build.BOARD */
	str(0x40002100, SK, "rothko_global", 26); /* Build.PRODUCT */
	str(0x40002140, SK, "mt6989", 12);        /* Build.HARDWARE */
	str(0x40002180, SK, "Google", 12);        /* what a Zygisk module would set */
	/* Build's static reference fields, by name */
	ref(0x40030000, 0x400020c0);  /* BOARD */
	ref(0x40030008, 0x40001140);  /* BRAND */
	ref(0x4003000c, 0x40001180);  /* BRAND_FOR_ATTESTATION */
	ref(0x40030018, 0x40002080);  /* DEVICE */
	ref(0x40030028, 0x40002140);  /* HARDWARE */
	ref(0x40030034, replaced ? 0x40002180 : 0x40001000);  /* MANUFACTURER */
	ref(0x40030038, 0x40001040);  /* MANUFACTURER_FOR_ATTESTATION */
	ref(0x4003003c, 0x40002100);  /* a field the OEM added */
	ref(0x40030044, 0x40002000);  /* MODEL */
	ref(0x40030048, 0x40002040);  /* MODEL_FOR_ATTESTATION */
	ref(0x40030050, 0x40002100);  /* PRODUCT */
	ref(0x40050000, 0x40001100);  /* the lone reference: no Build values around it */
	prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
	printf("READY\n"); fflush(stdout);
	for (;;) pause();
}
C
"$CC" -O1 -o "$T/fake" "$T/fake.c" || { echo "FAIL fake heap does not compile"; exit 1; }
start_fake() { "$T/fake" "$@" > "$T/fake.out" & FAKE=$!; i=0; while ! grep -q READY "$T/fake.out" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
F1=0x40030034:0x40001000; F2=0x40030038:0x40001040
find_() { JSTR_TEST_ALL_ANON=1 "$T/jstr" find "$FAKE" Xiaomi 2407FPN8EG rothko rothko_global mt6989 2>&1; }

start_fake
o=$(find_)
has "find: ok" "$o" "JSTR_FIND=ok"
has "find: String's class learned" "$o" "JSTR_KLASS=0x70000010"
has "find: MANUFACTURER (two OEM fields before MODEL)" "$o" "JSTR_FIELD=$F1:"
has "find: MANUFACTURER_FOR_ATTESTATION" "$o" "JSTR_FIELD=$F2:"
check "find: just those two fields" "$(printf '%s\n' "$o" | grep -c '^JSTR_FIELD=')" "2"
has "find: BRAND with the same text is no field" "$o" "JSTR_OTHER=0x40030008:0x40001140"
has "find: nor BRAND_FOR_ATTESTATION" "$o" "JSTR_OTHER=0x4003000c:0x40001180"
has "find: the lone reference is no field" "$o" "JSTR_OTHER=0x40050000:0x40001100:0"
has "find: room in its size step" "$o" "JSTR_CAP=8"
check "check: as zygote left them" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 $F2 | head -n 2 | tr '\n' ' ')" "JSTR_SEEN=0x40030034|same|Xiaomi JSTR_SEEN=0x40030038|same|Xiaomi "
check "patch: too long for its size step" "$("$T/jstr" patch "$FAKE" 0x70000010 Xiaomi Fairphone $F1 $F2)" "JSTR_PATCH=does-not-fit"
check "patch: a wrong old value changes nothing" "$("$T/jstr" patch "$FAKE" 0x70000010 Samsung Google $F1 $F2 | tail -n 1)" "JSTR_PATCH=none"
o=$("$T/jstr" patch "$FAKE" 0x70000010 Xiaomi RKPtest $F1 $F2)
check "patch: both fields" "$(printf '%s\n' "$o" | grep -c '|ok$')" "2"
has "patch: ok" "$o" "JSTR_PATCH=ok"
check "check: the app now reads the new value" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 $F2 | head -n 2 | tr '\n' ' ')" "JSTR_SEEN=0x40030034|same|RKPtest JSTR_SEEN=0x40030038|same|RKPtest "
o=$(find_)
has "BRAND is untouched" "$o" "JSTR_OTHER=0x40030008:0x40001140"
has "the copy elsewhere is untouched" "$o" "JSTR_OTHER=0x40050000:0x40001100"
check "patch: back" "$("$T/jstr" patch "$FAKE" 0x70000010 RKPtest Xiaomi $F1 $F2 | tail -n 1)" "JSTR_PATCH=ok"
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null

# an app where a Zygisk module already set Build.MANUFACTURER to a String of its own
start_fake replaced
check "check: replaced by another String" "$("$T/jstr" check "$FAKE" 0x70000010 $F1 | head -n 1)" "JSTR_SEEN=0x40030034|replaced|Google"
has "patch: leaves a replaced field alone" "$("$T/jstr" patch "$FAKE" 0x70000010 Xiaomi RKPtest $F1)" "JSTR_DONE=0x40030034|replaced"
kill "$FAKE" 2>/dev/null; wait "$FAKE" 2>/dev/null
rm -rf "$T"
[ $fail = 0 ] && echo "PASS rkpvb_jstr" || { echo "SOME FAILED"; exit 1; }
