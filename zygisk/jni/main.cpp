#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/system_properties.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include "zygisk.hpp"

namespace {

constexpr const char *kMfrPath = "/data/adb/rkp_mfr_auto.mfr";
constexpr const char *kRealMfrPath = "/data/adb/rkp_mfr_auto.real_mfr";
constexpr const char *kConfPath = "/data/adb/rkp_mfr_auto.conf";
constexpr const char *kExcludePath = "/data/adb/rkp_mfr_auto.exclude";
constexpr const char *kModePath = "/data/adb/rkp_mfr_auto.mode";
constexpr const char *kProtectedPath = "/data/adb/rkp_mfr_auto.protected";
constexpr const char *kCamAutoPath = "/data/adb/rkp_mfr_auto.cam_auto";
constexpr const char *kHotAppliedPath = "/data/adb/rkp_mfr_auto.hot_applied";
constexpr const char *kDebugLogPath = "/data/adb/rkp_mfr_auto.log";
// Zygisk vb_state fallback: present only when the user opted in (WebUI) AND the
// kernel object could not load on this device. See kVbFallbackPath usage below.
constexpr const char *kVbFallbackPath = "/data/adb/rkp_mfr_auto.vb_fallback";
constexpr off_t kMaxLogBytes = 256 * 1024;
static pthread_mutex_t g_log_mu = PTHREAD_MUTEX_INITIALIZER;

// Detector apps compare the RKP keybox manufacturer with Build fields. They get
// the keybox manufacturer in-process so the comparison sees one consistent
// value; the global attestation-ID property can then stay aligned with OMK.
constexpr const char *kDetectorPackages[] = {
    "com.eltavine.duckdetector",
    // Only Duck Detector is hardcoded as a spoof detector for now. The rest are kept here, commented out, to
    // re-add easily: uncomment a line to make that detector auto-spoofed again, and re-add its matching
    // "pkg|Label" to detect_apps() in post-fs-data.sh so it also shows in the WebUI's detector list.
    // Key Attestation is deliberately NOT here: it compares Build.MANUFACTURER with the keystore-attested value,
    // so spoofing the keybox manufacturer breaks it. It is kept on the real manufacturer in kStockIdentityPackages
    // below, together with Trust Attestor (see issue #25).
    // "icu.nullptr.nativetest",
    // "com.reveny.nativecheck",
    // "io.github.vvb2060.mahoshojo",
    // "com.byxiaorun.detector",
    // "io.github.huskydg.memorydetector",
    // "com.zhenxi.hunter",
};

// Root managers and WebUI hosts always keep the real manufacturer (no toggle): they never need the spoofed value,
// and the manager's own "Device model" line should show the phone as it is. Forks with a changed package name are
// not covered; those can be turned on in the Apps tab like any other app.
constexpr const char *kManagerPackages[] = {
    "me.weishu.kernelsu",           // KernelSU
    "com.rifsxd.ksunext",           // KernelSU Next
    "com.sukisu.nova",              // SukiSU Ultra
    "com.sukisu.ultra",             // SukiSU Ultra (older builds)
    "com.resukisu.resukisu",        // ReSukiSU / BakaSU
    "org.bakasu.bakasu",            // BakaSU
    "me.bmax.apatch",               // APatch
    "com.topjohnwu.magisk",         // Magisk
    "io.github.huskydg.magisk",     // Kitsune Mask
    "com.dergoogler.mmrl",          // MMRL
    "com.dergoogler.mmrl.wx",       // WebUI X
    "io.github.a13e300.ksuwebui",   // KsuWebUI
};

// Attestation consistency verifiers compare Build.MANUFACTURER with the value attested by the keystore. The global
// manufacturer prop follows the keybox, but OMK attests its own configured stock identity, so these apps must see
// the real manufacturer in-process (handled like the user whitelist, no WebUI entry, in both list modes). Spoofing
// the keybox value for them instead makes their Build-vs-attested check fail (issue #25).
constexpr const char *kStockIdentityPackages[] = {
    "com.lingqing.trustattestor",       // Trust Attestor
    "io.github.vvb2060.keyattestation", // Key Attestation
};

// Protected system apps: apps that misbehave on a spoofed manufacturer and are better off on the real one (so the
// camera keeps running, etc.). They always get the real manufacturer in-process, in both list modes, and the WebUI
// keeps them out of the Apps list. This is per-app only: a native vendor service (not an app) is the stock-global
// path, not this. The user can add more packages in kProtectedPath (is_protected_package). Pixel Camera already has
// its own fixer (is_camera_package), so it is not repeated here.
constexpr const char *kProtectedSystemPackages[] = {
    "com.android.camera",         // AOSP / MIUI / HyperOS camera
    "com.android.camera2",        // AOSP camera2
    "com.sec.android.app.camera", // Samsung camera
    "com.oneplus.camera",         // OnePlus camera
    "com.oplus.camera",           // Oppo / realme / ColorOS camera
    "com.huawei.camera",          // Huawei / Honor camera
};

// Action returned by companion:
// 0 = do nothing (dlclose immediately)
// 1 = stealth Java Build.MANUFACTURER set + dlclose (zero maps left behind)
// 2 = full native PLT hook + Java Build.MANUFACTURER set (Pixel Camera only)
// 3 = stealth Java spoof to the keybox manufacturer + dlclose (detector apps)
enum Action : uint8_t {
    ACTION_NONE = 0,
    ACTION_STEALTH_JAVA = 1,
    ACTION_FULL_CAMERA = 2,
    ACTION_STEALTH_SPOOF = 3,
};

struct CompanionReply {
    uint8_t action;
    uint8_t hook_vendor;
    uint8_t prop_override;  // 1 = also switch on libc's property overrides in this process (see kOverrideProp)
    uint8_t debug;          // 1 = the debug log is on: report what the override did
    uint8_t vb_fallback;    // 1 = this is Duck, the LKM is not loaded, and the fallback is enabled: GOT-patch
                            // i2d_ASN1_OCTET_STRING in-process to green the RKP boot state (see kVbFallbackPath).
                            // Detectable (our library stays resident), so only used where no kernel object fits.
    char target_mfr[PROP_VALUE_MAX];
};

// Phones that keep ro.product.manufacturer stock (stock-global mode: Samsung, Meizu 20, their camera service reads
// it) and Duck Detector. Duck does not stop at Build.MANUFACTURER: it also reads ro.product.manufacturer through libc
// and straight from the /dev/__properties__ files, and reports DANGER when the three differ or when the value is not
// the keybox's (issue #21). A Java-only spoof can never pass that, and the prop itself must stay stock for the camera.
//
// Android 17 has what is needed built in ("appcompat overrides", bionic system_properties.cpp): once
// __system_properties_zygote_reload() ran in a process, every property lookup there tries
// "ro.appcompat_override.<name>" first and falls back to <name>. Android turns this on only for chosen apps on
// userdebug builds; here it is turned on by hand, in the detector's process only. post-fs-data.sh writes
// kOverrideProp with the keybox's manufacturer on these phones. So in that one process libc says the keybox's
// manufacturer, Duck's own file reader (which follows the same rule when BIONIC_APPCOMPAT_OVERRIDE is set) agrees,
// and every other process, the camera service first, still gets the phone's own value. Duck then skips its
// Build-vs-property comparison ("overrides active") instead of failing it.
// Android 15/16 do this with a second property folder and a bind mount; not done here, the Java spoof stays as is.
//
// The same goes for ro.product.manufacturer_for_attestation on every phone, stock-global or not: with Oh My Keymint
// that prop follows OMK's own identity, not the keybox, while the detector is given the keybox's manufacturer as
// Build.MANUFACTURER_FOR_ATTESTATION. Duck compares that field with the prop too, so it gets its own override prop.
constexpr const char *kOverrideProp = "ro.appcompat_override.ro.product.manufacturer";
constexpr const char *kOverrideAttestProp = "ro.appcompat_override.ro.product.manufacturer_for_attestation";
constexpr int kOverrideMinSdk = 37;  // Android 17

// What libc answers for prop once the override lookup is on: the override prop when there is one, else the prop.
static bool reads_as(const char *prop, const char *override_prop, const char *want, bool *overridden) {
    char cur[PROP_VALUE_MAX] = {0};
    if (__system_property_get(override_prop, cur) > 0) {
        *overridden = true;
        return strcmp(cur, want) == 0;
    }
    cur[0] = '\0';
    __system_property_get(prop, cur);
    return strcmp(cur, want) == 0;
}

// True when switching the override lookup on makes both props read as the keybox's manufacturer, through at least
// one override prop. A stale override prop (keybox changed, script not run yet) makes this false: better no
// override than a third value.
static bool override_prop_ready(const char *target_mfr) {
    if (!target_mfr || target_mfr[0] == '\0') return false;
    char sdk[PROP_VALUE_MAX] = {0};
    if (__system_property_get("ro.build.version.sdk", sdk) <= 0 || atoi(sdk) < kOverrideMinSdk) return false;
    bool overridden = false;
    return reads_as("ro.product.manufacturer", kOverrideProp, target_mfr, &overridden) &&
           reads_as("ro.product.manufacturer_for_attestation", kOverrideAttestProp, target_mfr, &overridden) &&
           overridden;
}

// Runs in the app's own process before it is specialized: main thread, nothing of the app loaded yet. Returns 1 when
// libc now answers both manufacturer props with want, 0 when it does not, -1 when libc has no such function.
static int enable_prop_override(const char *want) {
    // the function aborts off the main thread (bionic: CHECK(getpid() == gettid()))
    if (getpid() != gettid()) return -1;
    using reload_fn = int (*)();
    auto reload = reinterpret_cast<reload_fn>(dlsym(RTLD_DEFAULT, "__system_properties_zygote_reload"));
    if (!reload) return -1;
    reload();
    char mfr[PROP_VALUE_MAX] = {0};
    char attest[PROP_VALUE_MAX] = {0};
    __system_property_get("ro.product.manufacturer", mfr);
    __system_property_get("ro.product.manufacturer_for_attestation", attest);
    return strcmp(mfr, want) == 0 && strcmp(attest, want) == 0 ? 1 : 0;
}

static char g_target_mfr[PROP_VALUE_MAX] = {0};
static bool g_hook_vendor = false;

using prop_callback_t = void (*)(void *, const char *, const char *, uint32_t);
using prop_read_cb_t = void (*)(const prop_info *, prop_callback_t, void *);
using prop_get_t = int (*)(const char *, char *);

static prop_read_cb_t orig_read_callback = nullptr;
static prop_get_t orig_prop_get = nullptr;

static bool is_target_prop(const char *name) {
    if (!name) return false;
    if (strcmp(name, "ro.product.manufacturer") == 0) return true;
    if (strcmp(name, "ro.product.manufacturer_for_attestation") == 0) return true;
    if (g_hook_vendor && strcmp(name, "ro.product.vendor.manufacturer") == 0) return true;
    return false;
}

struct CallbackWrap {
    prop_callback_t orig_cb;
    void *orig_cookie;
};

static void wrapped_prop_callback(void *cookie, const char *name, const char *value, uint32_t serial) {
    auto *w = static_cast<CallbackWrap *>(cookie);
    if (g_target_mfr[0] != '\0' && is_target_prop(name)) {
        w->orig_cb(w->orig_cookie, name, g_target_mfr, serial);
    } else {
        w->orig_cb(w->orig_cookie, name, value, serial);
    }
}

static void hooked_read_callback(const prop_info *pi, prop_callback_t callback, void *cookie) {
    if (!orig_read_callback) return;
    if (g_target_mfr[0] != '\0' && callback) {
        CallbackWrap w{callback, cookie};
        orig_read_callback(pi, wrapped_prop_callback, &w);
        return;
    }
    orig_read_callback(pi, callback, cookie);
}

static int hooked_prop_get(const char *name, char *value) {
    if (g_target_mfr[0] != '\0' && value && is_target_prop(name)) {
        size_t len = strlen(g_target_mfr);
        if (len >= PROP_VALUE_MAX) len = PROP_VALUE_MAX - 1;
        memcpy(value, g_target_mfr, len);
        value[len] = '\0';
        return static_cast<int>(len);
    }
    return orig_prop_get ? orig_prop_get(name, value) : 0;
}

static bool read_exact(int fd, void *buf, size_t len) {
    auto *p = static_cast<uint8_t *>(buf);
    while (len > 0) {
        ssize_t n = read(fd, p, len);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        len -= static_cast<size_t>(n);
    }
    return true;
}

static bool write_exact(int fd, const void *buf, size_t len) {
    const auto *p = static_cast<const uint8_t *>(buf);
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        len -= static_cast<size_t>(n);
    }
    return true;
}

static void trim_line(char *s) {
    size_t len = strlen(s);
    while (len > 0 && (s[len - 1] == '\n' || s[len - 1] == '\r' || s[len - 1] == ' ' || s[len - 1] == '\t')) {
        s[--len] = '\0';
    }
}

static bool pkg_matches(const char *proc_name, const char *pattern) {
    if (!proc_name || !pattern) return false;
    size_t plen = strlen(pattern);
    if (plen == 0) return false;
    if (strncmp(proc_name, pattern, plen) != 0) return false;
    char next = proc_name[plen];
    return next == '\0' || next == ':' || strcmp(proc_name + plen, "_zygote") == 0;
}

static bool pkg_or_subprocess(const char *proc_name, const char *pkg) {
    if (!proc_name || !pkg) return false;
    size_t n = strlen(pkg);
    if (n == 0) return false;
    return strncmp(proc_name, pkg, n) == 0 &&
           (proc_name[n] == '\0' || proc_name[n] == ':' || proc_name[n] == '.' || strcmp(proc_name + n, "_zygote") == 0);
}

static bool file_has_package(const char *path, const char *proc_name) {
    FILE *fp = fopen(path, "re");
    if (!fp) return false;
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        trim_line(line);
        if (line[0] == '\0' || line[0] == '#') continue;
        if (pkg_matches(proc_name, line)) {
            fclose(fp);
            return true;
        }
    }
    fclose(fp);
    return false;
}

static bool is_camera_package(const char *proc_name) {
    // Only filled by post-fs-data.sh when the real Pixel Camera is installed
    // on a real Pixel or a Pixel based ROM.
    if (!proc_name || proc_name[0] == '\0') return false;
    return file_has_package(kCamAutoPath, proc_name);
}

static bool read_single_line(const char *path, char *out, size_t out_sz);

static bool is_user_whitelisted(const char *proc_name) {
    if (!proc_name || proc_name[0] == '\0') return false;
    return file_has_package(kExcludePath, proc_name);
}

// App list mode (WebUI Apps tab): "black" (default, also when the file is missing or unreadable) = every app keeps its
// real manufacturer except the listed ones; "white" = only the listed apps keep it.
static bool is_blacklist_mode() {
    char mode[16] = {0};
    return !(read_single_line(kModePath, mode, sizeof(mode)) && strcmp(mode, "white") == 0);
}

static bool is_detector_package(const char *proc_name) {
    if (!proc_name || proc_name[0] == '\0') return false;
    for (const char *pkg : kDetectorPackages) {
        if (pkg_or_subprocess(proc_name, pkg)) return true;
    }
    return false;
}

static bool is_manager_package(const char *proc_name) {
    if (!proc_name || proc_name[0] == '\0') return false;
    for (const char *pkg : kManagerPackages) {
        if (pkg_matches(proc_name, pkg)) return true;
    }
    return false;
}

static bool is_stock_identity_package(const char *proc_name) {
    if (!proc_name || proc_name[0] == '\0') return false;
    for (const char *pkg : kStockIdentityPackages) {
        if (pkg_matches(proc_name, pkg)) return true;
    }
    return false;
}

// Protected system apps: the hardcoded kProtectedSystemPackages plus any package the user put in kProtectedPath.
// These always get the real manufacturer (see the is_wl override), so a system app that breaks on the spoofed value
// keeps working. Detector apps are never affected by this: is_detector is checked first and still forces the spoof.
static bool is_protected_package(const char *proc_name) {
    if (!proc_name || proc_name[0] == '\0') return false;
    for (const char *pkg : kProtectedSystemPackages) {
        if (pkg_matches(proc_name, pkg)) return true;
    }
    return file_has_package(kProtectedPath, proc_name);
}

static bool read_single_line(const char *path, char *out, size_t out_sz) {
    FILE *fp = fopen(path, "re");
    if (!fp) return false;
    bool ok = false;
    if (fgets(out, static_cast<int>(out_sz), fp)) {
        trim_line(out);
        ok = (out[0] != '\0');
    }
    fclose(fp);
    return ok;
}

static bool is_hot_applied_this_boot() {
    char hot_line[128] = {0};
    if (!read_single_line(kHotAppliedPath, hot_line, sizeof(hot_line))) return false;
    char boot_id[128] = {0};
    if (!read_single_line("/proc/sys/kernel/random/boot_id", boot_id, sizeof(boot_id))) return true;
    size_t blen = strlen(boot_id);
    return strncmp(hot_line, boot_id, blen) == 0 && hot_line[blen] == '|';
}

static bool props_already_match(const char *target_mfr) {
    if (!target_mfr || target_mfr[0] == '\0') return true;
    // After a hot-apply without reboot, Zygote may still hold stale pre-update Build fields.
    if (is_hot_applied_this_boot()) return false;
    char cur_mfr[PROP_VALUE_MAX] = {0};
    char cur_attest[PROP_VALUE_MAX] = {0};
    __system_property_get("ro.product.manufacturer", cur_mfr);
    __system_property_get("ro.product.manufacturer_for_attestation", cur_attest);
    const char *eff_attest = (cur_attest[0] != '\0') ? cur_attest : cur_mfr;
    return strcmp(cur_mfr, target_mfr) == 0 && strcmp(eff_attest, target_mfr) == 0;
}

// Hardcoded in blacklist mode, so the list can never change what happens to them:
// - Google's core packages keep the spoofed value (the same as in the default mode); a restored value would break them.
// - Pixel Camera stays with its own fixer (is_camera_package, only filled on a real Pixel / Pixel based ROM). On any other
//   device it is left alone as before, instead of being swept up by "every app except the listed ones".
// Google's core apps must keep the keybox manufacturer: Play Integrity compares what they see with the keybox, and
// given the real manufacturer back ("every app except the listed ones"), integrity drops to BASIC. Play services names
// most of its processes with a dot (com.google.android.gms.unstable is Play Integrity / DroidGuard, also .persistent,
// .ui, ...), not only with a colon, so these are matched with both. pkg_matches (colon only) missed gms.unstable.
static bool is_hardcoded_package(const char *proc_name) {
    return pkg_or_subprocess(proc_name, "com.google.android.gms") || pkg_or_subprocess(proc_name, "com.google.android.gsf") ||
           pkg_or_subprocess(proc_name, "com.android.vending") || pkg_matches(proc_name, "com.google.android.GoogleCamera");
}

static void append_debug_log(const char *proc_name, const CompanionReply &reply, bool stock_global, bool is_cam, bool is_wl) {
    pthread_mutex_lock(&g_log_mu);
    struct stat st{};
    const char *mode = "ae";
    if (stat(kDebugLogPath, &st) == 0 && st.st_size > kMaxLogBytes) {
        mode = "we";
    }
    FILE *lf = fopen(kDebugLogPath, mode);
    if (!lf) {
        pthread_mutex_unlock(&g_log_mu);
        return;
    }
    time_t now = time(nullptr);
    struct tm tm_buf{};
    localtime_r(&now, &tm_buf);
    char ts[32] = {0};
    strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tm_buf);
    const char *act_str = "DLCLOSE";
    if (reply.action == ACTION_FULL_CAMERA) act_str = "FULL_CAM_RESTORE";
    else if (reply.action == ACTION_STEALTH_SPOOF) act_str = "DETECTOR_SPOOF+DLCLOSE";
    else if (reply.action == ACTION_STEALTH_JAVA) act_str = stock_global ? "STEALTH_SPOOF+DLCLOSE" : "STEALTH_RESTORE+DLCLOSE";
    fprintf(lf, "[%s] [zygisk] %s -> %s mfr=%s (stock_global=%d cam=%d wl=%d prop_override=%d)\n",
            ts, proc_name, act_str,
            reply.target_mfr[0] ? reply.target_mfr : "-",
            stock_global ? 1 : 0, is_cam ? 1 : 0, is_wl ? 1 : 0, reply.prop_override ? 1 : 0);
    fclose(lf);
    chmod(kDebugLogPath, 0644);
    pthread_mutex_unlock(&g_log_mu);
}

static void append_debug_text(const char *text) {
    pthread_mutex_lock(&g_log_mu);
    if (FILE *lf = fopen(kDebugLogPath, "ae")) {
        time_t now = time(nullptr);
        struct tm tm_buf{};
        localtime_r(&now, &tm_buf);
        char ts[32] = {0};
        strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tm_buf);
        fprintf(lf, "[%s] [zygisk] %s\n", ts, text);
        fclose(lf);
    }
    pthread_mutex_unlock(&g_log_mu);
}

// A message that starts with this byte is not a process name: it is a line for the debug log, sent by the app
// process after it tried the property override (the process itself cannot write the log).
constexpr char kReportMark = '\x01';

// Is the rkpvb kernel object loaded right now? Reads /proc/modules (companion
// runs as root). If it cannot be read we assume loaded, so the detectable GOT
// fallback stays OFF unless we are sure the stealthy LKM is absent.
static bool lkm_loaded() {
    FILE *fp = fopen("/proc/modules", "re");
    if (!fp) return true;                 // conservative: prefer stealth
    char line[256];
    bool found = false;
    while (fgets(line, sizeof(line), fp)) {
        if (strncmp(line, "rkpvb ", 6) == 0) { found = true; break; }
    }
    fclose(fp);
    return found;
}

static void companion_handler(int fd) {
    CompanionReply reply{};
    uint32_t name_len = 0;
    if (!read_exact(fd, &name_len, sizeof(name_len)) || name_len == 0 || name_len >= 256) {
        write_exact(fd, &reply, sizeof(reply));
        return;
    }

    char proc_name[256] = {0};
    if (!read_exact(fd, proc_name, name_len)) {
        return;
    }
    proc_name[name_len] = '\0';

    if (proc_name[0] == kReportMark) {
        // printable text only, whatever was sent
        for (char *c = proc_name + 1; *c; ++c) {
            if (static_cast<unsigned char>(*c) < 0x20 || static_cast<unsigned char>(*c) > 0x7e) *c = '?';
        }
        append_debug_text(proc_name + 1);
        write_exact(fd, &reply, sizeof(reply));
        return;
    }

    bool spoof_vendor = false;
    bool debug_log = false;
    bool stock_global = false;
    if (FILE *cf = fopen(kConfPath, "re")) {
        char line[128];
        while (fgets(line, sizeof(line), cf)) {
            trim_line(line);
            if (strcmp(line, "SPOOF_VENDOR_MFR=1") == 0) spoof_vendor = true;
            else if (strcmp(line, "DEBUG_LOG=1") == 0) debug_log = true;
            else if (strcmp(line, "STOCK_GLOBAL_MFR=1") == 0) stock_global = true;
        }
        fclose(cf);
    }

    bool is_cam = is_camera_package(proc_name);
    bool listed = is_user_whitelisted(proc_name);
    bool is_detector = is_detector_package(proc_name);
    // is_wl = "this app gets its real manufacturer back". Whitelist mode: the listed apps (excluding detector apps).
    // Blacklist mode: all apps except the listed ones, the detector apps, Pixel Camera and Google's core packages.
    bool is_wl = is_blacklist_mode() ? (!listed && !is_detector && !is_cam && !is_hardcoded_package(proc_name)) : (listed && !is_detector);
    // root managers: always the real manufacturer, whatever the list or its mode says
    if (is_manager_package(proc_name)) is_wl = true;
    // attestation verifiers (Key Attestation, Trust Attestor): always the real manufacturer too, in both modes, so
    // the value they read matches what OMK attests. Spoofing them makes their Build-vs-attested check fail (#25).
    if (is_stock_identity_package(proc_name)) is_wl = true;
    // protected system apps (camera and the like, plus anything in rkp_mfr_auto.protected): always the real
    // manufacturer so they keep running.
    if (is_protected_package(proc_name)) is_wl = true;
    // Detectors always get the spoof, whatever any list, manager, verifier or protected entry says above. This single
    // guard guarantees "no matter what the user put in any list, Duck is spoofed" and keeps detectors green.
    if (is_detector) is_wl = false;

    if (stock_global) {
        // Stock global mode: ro.product.manufacturer stays stock globally so DenyList/banking
        // apps and cameras stay untouched. For non-whitelisted apps, stealth-spoof Java Build
        // fields and immediately dlclose (zero maps).
        if (!is_cam && !is_wl) {
            if (read_single_line(kMfrPath, reply.target_mfr, sizeof(reply.target_mfr))) {
                if (props_already_match(reply.target_mfr)) {
                    reply.target_mfr[0] = '\0';
                } else {
                    reply.action = is_detector ? ACTION_STEALTH_SPOOF : ACTION_STEALTH_JAVA;
                    // detectors only: they are the ones that read the prop below Java (see kOverrideProp)
                    if (is_detector && override_prop_ready(reply.target_mfr)) reply.prop_override = 1;
                }
            }
        }
    } else {
        // Default mode: ro.product.manufacturer is set globally to RKP mfr so detectors pass
        // with zero Zygisk maps.
        // - Pixel Camera (real Pixel / Pixel based ROM only) gets full native+Java restore to real_mfr.
        // - User-whitelisted apps get stealth Java restore + immediate dlclose (zero maps).
        // - Detector apps get the keybox manufacturer in-process only when Build props do not
        //   already match (e.g. OMK attestation ID override or hot-apply without reboot).
        if (is_cam) {
            if (read_single_line(kRealMfrPath, reply.target_mfr, sizeof(reply.target_mfr))) {
                reply.action = ACTION_FULL_CAMERA;
                reply.hook_vendor = spoof_vendor ? 1 : 0;
            }
        } else if (is_wl) {
            if (read_single_line(kRealMfrPath, reply.target_mfr, sizeof(reply.target_mfr))) {
                if (props_already_match(reply.target_mfr)) {
                    reply.target_mfr[0] = '\0';
                } else {
                    reply.action = ACTION_STEALTH_JAVA;
                }
            }
        } else if (is_detector) {
            if (read_single_line(kMfrPath, reply.target_mfr, sizeof(reply.target_mfr))) {
                if (props_already_match(reply.target_mfr)) {
                    reply.target_mfr[0] = '\0';
                } else {
                    reply.action = ACTION_STEALTH_SPOOF;
                    // the attestation prop is not the keybox's here (OMK keeps its own): see kOverrideAttestProp
                    if (override_prop_ready(reply.target_mfr)) reply.prop_override = 1;
                }
            }
        }
    }

    // vb_state fallback: Duck only, user opted in, and no kernel object loaded.
    // The LKM is the stealthy path; this GOT patch is the detectable last resort
    // for devices with no matching .ko. Independent of the manufacturer spoof
    // above (boot state and manufacturer are different checks).
    if (is_detector && access(kVbFallbackPath, F_OK) == 0 && !lkm_loaded()) {
        reply.vb_fallback = 1;
    }

    if (debug_log) {
        reply.debug = 1;
        append_debug_log(proc_name, reply, stock_global, is_cam, is_wl);
    }

    write_exact(fd, &reply, sizeof(reply));
}

static bool find_lib_dev_inode(const char *lib_suffix, dev_t *out_dev, ino_t *out_ino) {
    FILE *fp = fopen("/proc/self/maps", "re");
    if (!fp) return false;
    char line[512];
    bool found = false;
    while (fgets(line, sizeof(line), fp)) {
        unsigned int maj = 0, min = 0;
        unsigned long long ino = 0;
        char path[256] = {0};
        if (sscanf(line, "%*lx-%*lx %*4s %*lx %x:%x %llu %255s", &maj, &min, &ino, path) == 4) {
            size_t plen = strlen(path);
            size_t slen = strlen(lib_suffix);
            if (plen >= slen && strcmp(path + plen - slen, lib_suffix) == 0) {
                *out_dev = makedev(maj, min);
                *out_ino = static_cast<ino_t>(ino);
                found = true;
                break;
            }
        }
    }
    fclose(fp);
    return found;
}

// ---------------------------------------------------------------------------
// vb_state GOT fallback (Duck only, when no kernel object is loaded).
//
// Same edit as the LKM, done in userspace: before conscrypt serialises the RKP
// provisioning extension with i2d_ASN1_OCTET_STRING, rewrite the parsed CBOR so
// map key 8 (vb_state) reads "green", or hide the key when "green" will not fit.
// This writes a GOT entry (detectable by Duck's GOT/PLT scan), which is exactly
// why it is only the fallback; the kernel hardware breakpoint leaves no trace.
// ---------------------------------------------------------------------------
struct Asn1StringLayout { int length; int type; unsigned char *data; long flags; };

static int vb_cbor_head(const unsigned char *p, int avail, int *val, int *hdr) {
    if (avail < 1) return -1;
    unsigned char mt = p[0] >> 5, ai = p[0] & 0x1f;
    if (ai < 24)       { *val = ai; *hdr = 1; }
    else if (ai == 24) { if (avail < 2) return -1; *val = p[1]; *hdr = 2; }
    else if (ai == 25) { if (avail < 3) return -1; *val = (p[1] << 8) | p[2]; *hdr = 3; }
    else return -1;
    return mt;
}
static int vb_item_len(const unsigned char *p, int avail) {
    int val, hdr, mt = vb_cbor_head(p, avail, &val, &hdr), i, n, each;
    if (mt < 0) return 0;
    switch (mt) {
    case 0: case 1: return hdr;
    case 2: case 3: return (hdr + val <= avail) ? hdr + val : 0;
    case 4: n = hdr; for (i = 0; i < val; i++) { each = vb_item_len(p + n, avail - n); if (!each) return 0; n += each; } return n;
    case 5: n = hdr; for (i = 0; i < val * 2; i++) { each = vb_item_len(p + n, avail - n); if (!each) return 0; n += each; } return n;
    default: return 0;
    }
}
static bool vb_is_word(const unsigned char *p, int n) {
    return (n == 5 && !memcmp(p, "green", 5)) || (n == 6 && !memcmp(p, "orange", 6)) ||
           (n == 6 && !memcmp(p, "yellow", 6)) || (n == 3 && !memcmp(p, "red", 3));
}
// edit buf in place; returns new length, sets *edited if a byte changed.
static int vb_patch(unsigned char *buf, int len, bool *edited) {
    int val, hdr, mt = vb_cbor_head(buf, len, &val, &hdr), off, i;
    *edited = false;
    if (mt != 5) return len;
    off = hdr;
    for (i = 0; i < val; i++) {
        int kval = 0, khdr, kmt = vb_cbor_head(buf + off, len - off, &kval, &khdr);
        int vval = 0, vhdr, vmt, vlen, keypos = off;
        if (kmt < 0) return len;
        off += khdr;
        vmt = vb_cbor_head(buf + off, len - off, &vval, &vhdr);
        if (vmt < 0) return len;
        if (kmt == 0 && kval == 8 && vmt == 3 && vb_is_word(buf + off + vhdr, vval)) {
            unsigned char *v = buf + off + vhdr;
            if (vval == 5 && !memcmp(v, "green", 5)) return len;
            if (vval >= 5) {
                int shrink = vval - 5, tail = off + vhdr + vval;
                memcpy(v, "green", 5);
                buf[off] = 0x60 | 5;
                if (shrink) memmove(v + 5, buf + tail, len - tail);
                *edited = true;
                return len - shrink;
            }
            buf[keypos] = 0x09;                 // "red": hide key 8 -> 9
            *edited = true;
            return len;
        }
        vlen = vb_item_len(buf + off, len - off);
        if (!vlen) return len;
        off += vlen;
    }
    return len;
}

using i2d_oct_t = int (*)(const void *, unsigned char **);
static i2d_oct_t orig_i2d_oct = nullptr;

static int hooked_i2d_oct(const void *a, unsigned char **out) {
    auto *s = reinterpret_cast<Asn1StringLayout *>(const_cast<void *>(a));
    if (s && s->data && s->length > 0 && s->length < 4096) {
        bool edited = false;
        int nl = vb_patch(s->data, s->length, &edited);   // edits the parsed copy
        if (edited) s->length = nl;                        // orig then emits "green"
    }
    return orig_i2d_oct(a, out);
}

static bool install_vb_hook(zygisk::Api *api) {
    dev_t dev = 0; ino_t ino = 0;
    if (!find_lib_dev_inode("/libjavacrypto.so", &dev, &ino))
        return false;
    api->pltHookRegister(dev, ino, "i2d_ASN1_OCTET_STRING",
                         reinterpret_cast<void *>(hooked_i2d_oct),
                         reinterpret_cast<void **>(&orig_i2d_oct));
    api->pltHookCommit();
    return orig_i2d_oct != nullptr;
}

static void set_build_field(JNIEnv *env, jclass build_cls, const char *field_name, const char *val) {
    jfieldID fid = env->GetStaticFieldID(build_cls, field_name, "Ljava/lang/String;");
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return;
    }
    if (!fid) return;
    auto cur_obj = static_cast<jstring>(env->GetStaticObjectField(build_cls, fid));
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        if (cur_obj) env->DeleteLocalRef(cur_obj);
        return;
    }
    if (cur_obj) {
        const char *cur_str = env->GetStringUTFChars(cur_obj, nullptr);
        if (!cur_str) {
            if (env->ExceptionCheck()) env->ExceptionClear();
            env->DeleteLocalRef(cur_obj);
            return;
        }
        bool same = (strcmp(cur_str, val) == 0);
        env->ReleaseStringUTFChars(cur_obj, cur_str);
        env->DeleteLocalRef(cur_obj);
        if (same) return;
    }
    jstring jval = env->NewStringUTF(val);
    if (!jval) {
        if (env->ExceptionCheck()) env->ExceptionClear();
        return;
    }
    env->SetStaticObjectField(build_cls, fid, jval);
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(jval);
}

class RkpMfrModule : public zygisk::ModuleBase {
public:
    void onLoad(zygisk::Api *api, JNIEnv *env) override {
        api_ = api;
        env_ = env;
    }

    void preServerSpecialize(zygisk::ServerSpecializeArgs *) override {
        api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
    }

    void preAppSpecialize(zygisk::AppSpecializeArgs *args) override {
        if (!args || !args->nice_name) {
            api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
            return;
        }

        const char *raw_name = env_->GetStringUTFChars(args->nice_name, nullptr);
        if (!raw_name) {
            if (env_->ExceptionCheck()) env_->ExceptionClear();
            api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
            return;
        }

        char proc_name[256] = {0};
        strncpy(proc_name, raw_name, sizeof(proc_name) - 1);
        env_->ReleaseStringUTFChars(args->nice_name, raw_name);

        int fd = api_->connectCompanion();
        if (fd < 0) {
            api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
            return;
        }

        uint32_t len = static_cast<uint32_t>(strlen(proc_name));
        CompanionReply reply{};
        bool ok = write_exact(fd, &len, sizeof(len)) &&
                  write_exact(fd, proc_name, len) &&
                  read_exact(fd, &reply, sizeof(reply));
        close(fd);

        // vb_state fallback: install the GOT patch before anything that might
        // dlclose. If it takes, we must stay resident (the trampoline lives in
        // this library), so every DLCLOSE below is skipped when vb_hooked_.
        if (ok && reply.vb_fallback)
            vb_hooked_ = install_vb_hook(api_);

        if (!ok || reply.action == ACTION_NONE || reply.target_mfr[0] == '\0') {
            if (!vb_hooked_)
                api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
            return;
        }

        strncpy(g_target_mfr, reply.target_mfr, sizeof(g_target_mfr) - 1);
        g_target_mfr[sizeof(g_target_mfr) - 1] = '\0';
        g_hook_vendor = (reply.hook_vendor != 0);
        action_ = reply.action;

        if (reply.prop_override) {
            int res = enable_prop_override(g_target_mfr);
            if (reply.debug) report_override(proc_name, res);
        }

        if (action_ == ACTION_STEALTH_JAVA || action_ == ACTION_STEALTH_SPOOF) {
            // Unload immediately after postAppSpecialize sets Java Build fields
            // so neither this .so nor libzygisk.so stays in /proc/self/maps -
            // unless the vb hook is in, in which case we must stay resident.
            if (!vb_hooked_)
                api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
            return;
        }

        // ACTION_FULL_CAMERA: restore stock manufacturer natively + in Java for camera apps
        dev_t dev = 0;
        ino_t ino = 0;
        if (find_lib_dev_inode("/libandroid_runtime.so", &dev, &ino)) {
            api_->pltHookRegister(
                dev, ino,
                "__system_property_read_callback",
                reinterpret_cast<void *>(hooked_read_callback),
                reinterpret_cast<void **>(&orig_read_callback));
            api_->pltHookRegister(
                dev, ino,
                "__system_property_get",
                reinterpret_cast<void *>(hooked_prop_get),
                reinterpret_cast<void **>(&orig_prop_get));
            api_->pltHookCommit();
        }
        if (!orig_read_callback && !orig_prop_get) {
            api_->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
        }
    }

    void postAppSpecialize(const zygisk::AppSpecializeArgs *) override {
        if (action_ == ACTION_NONE || g_target_mfr[0] == '\0') return;

        jclass build_cls = env_->FindClass("android/os/Build");
        if (env_->ExceptionCheck() || !build_cls) {
            env_->ExceptionClear();
            return;
        }

        set_build_field(env_, build_cls, "MANUFACTURER", g_target_mfr);
        set_build_field(env_, build_cls, "MANUFACTURER_FOR_ATTESTATION", g_target_mfr);
        env_->DeleteLocalRef(build_cls);
    }

private:
    // one line for the debug log, through a second companion call (see kReportMark)
    void report_override(const char *proc_name, int res) {
        char msg[200] = {0};
        int n = snprintf(msg, sizeof(msg), "%c%s: property override %s", kReportMark, proc_name,
                         res == 1 ? "on, libc says the keybox manufacturer"
                         : res == 0 ? "on, but libc does not say the keybox manufacturer (override prop not readable?)"
                         : "not available in this libc");
        if (n <= 0) return;
        int fd = api_->connectCompanion();
        if (fd < 0) return;
        uint32_t len = static_cast<uint32_t>(strlen(msg));
        CompanionReply ack{};
        if (write_exact(fd, &len, sizeof(len)) && write_exact(fd, msg, len)) read_exact(fd, &ack, sizeof(ack));
        close(fd);
    }

    zygisk::Api *api_ = nullptr;
    JNIEnv *env_ = nullptr;
    uint8_t action_ = ACTION_NONE;
    bool vb_hooked_ = false;   // the detectable vb_state GOT fallback is in: stay resident
};

} // namespace

REGISTER_ZYGISK_MODULE(RkpMfrModule)
REGISTER_ZYGISK_COMPANION(companion_handler)
