#!/bin/sh
# rkpvb_jstr_diag_v2.sh end to end on the host: a fake zygote64 (a heap with Build's Strings and static slots) forks a
# fake app that inherits it at the same addresses, as Android's zygote does. Android's tools (getprop, pidof, ps, am,
# monkey) are stand-ins on PATH. Report mode finds the fields and sees the app untouched; test mode rewrites the app's
# copy only, and zygote keeps its value.
cd "$(dirname "$0")/.."
CC=$(command -v cc || command -v gcc || command -v clang)
[ -n "$CC" ] || { echo "SKIP rkpvb_jstr_diag (no C compiler)"; exit 0; }
case "$(uname -s)" in Linux) ;; *) echo "SKIP rkpvb_jstr_diag (needs Linux /proc)"; exit 0 ;; esac
[ "$(id -u)" = 0 ] || { echo "SKIP rkpvb_jstr_diag (needs root, as on the phone)"; exit 0; }
T=$(mktemp -d)
fail=0
has() { if printf '%s' "$2" | grep -q -- "$3"; then echo "ok   $1"; else echo "FAIL $1: '$3' not in output"; fail=1; fi; }
M="$T/mod"; mkdir -p "$M/lkm/helper/arm64-v8a" "$T/bin" "$T/dl"
printf 'id=rkp_mfr_auto\nversion=test\n' > "$M/module.prop"
cp module/rkpvb_jstr_diag_v2.sh module/paths.sh "$M/"
"$CC" -std=c11 -O2 -o "$M/lkm/helper/arm64-v8a/rkpvb_jstr" lkm/helper/jni/rkpvb_jstr.c || { echo "FAIL helper"; exit 1; }
cat > "$T/z.c" <<'C'
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/prctl.h>
static unsigned char *b;
static void str(uint32_t at, const char *s) { uint32_t k = 0x70000010u, c = strlen(s) << 1; unsigned char *o = b + (at - 0x40000000u);
	memcpy(o, &k, 4); memcpy(o + 8, &c, 4); memcpy(o + 16, s, strlen(s)); }
static void ref(uint32_t at, uint32_t v) { memcpy(b + (at - 0x40000000u), &v, 4); }
int main(void) {
	b = mmap((void *)0x40000000, 1 << 20, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
	if (b != (void *)0x40000000) return 1;
	str(0x40001000, "Google"); str(0x40001040, "Google"); str(0x40002000, "Pixel 9"); str(0x40002040, "tokay"); str(0x40002080, "google");
	ref(0x40030000, 0x40002080); ref(0x4003000c, 0x40002040); ref(0x40030020, 0x40001000); ref(0x40030024, 0x40001040); ref(0x40030028, 0x40002000);
	prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
	pid_t app = fork();                       /* the app: the same heap, copy-on-write */
	if (!app) { prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0); for (;;) pause(); }
	printf("%d %d\n", getpid(), app); fflush(stdout);
	for (;;) pause();
}
C
"$CC" -O1 -o "$T/z" "$T/z.c" || { echo "FAIL fake zygote"; exit 1; }
"$T/z" > "$T/pids" & ZP=$!
i=0; while [ ! -s "$T/pids" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
read -r Z APP < "$T/pids"
# Android's tools, stand-ins
cat > "$T/bin/getprop" <<G
#!/bin/sh
case "\$1" in
  ro.product.manufacturer) echo Google ;; ro.product.model) echo "Pixel 9" ;; ro.product.device) echo tokay ;;
  ro.product.brand) echo google ;; ro.build.version.sdk) echo 36 ;; *) echo "" ;;
esac
G
printf '#!/bin/sh\ncase "$1" in zygote64) echo %s ;; com.test.app) echo %s ;; *) exit 1 ;; esac\n' "$Z" "$APP" > "$T/bin/pidof"
printf '#!/bin/sh\necho "PID PPID NAME"\necho "%s %s com.test.app"\necho "1 0 init"\n' "$APP" "$Z" > "$T/bin/ps"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/am"; cp "$T/bin/am" "$T/bin/monkey"
chmod 755 "$T/bin/"*
run() { PATH="$T/bin:$PATH" JSTR_DIAG_OUT="$T/dl/rkpvb_jstr_diag_v2.txt" JSTR_TEST_ALL_ANON=1 sh "$M/rkpvb_jstr_diag_v2.sh" "$@"; }

o=$(run 2>&1)
has "report: found in zygote64" "$o" 'found: old="Google"'
has "report: both fields" "$o" "fields=0x40030020:0x40001000 0x40030024:0x40001040"
has "report: the app holds zygote's String" "$o" "com.test.app: same|Google same|Google"
has "report: written to the file" "$(cat "$T/dl/rkpvb_jstr_diag_v2.txt")" "VERDICT: found"
o=$(run test com.test.app 2>&1)
has "test: a value of the same size class" "$o" '"Google" -> "RKPtest"'
has "test: the app reads it" "$o" "VERDICT: com.test.app reads \"RKPtest\""
o=$(run 2>&1)
has "zygote keeps its value (found again as Google)" "$o" 'found: old="Google"'
has "and the app keeps its own copy" "$o" "com.test.app: same|RKPtest same|RKPtest"
o=$(run test com.test.app Fairphone 2>&1)
has "test: a value that does not fit is refused" "$o" 'does not fit'
kill "$APP" "$ZP" 2>/dev/null; wait "$ZP" 2>/dev/null
rm -rf "$T"
[ $fail = 0 ] && echo "PASS rkpvb_jstr_diag" || { echo "SOME FAILED"; exit 1; }
