// SPDX-License-Identifier: GPL-2.0
//
// rkpvb - Duck-Detector-only RKP boot-state patch (GKI loadable kernel module)
// ===========================================================================
//
// WHAT THIS DOES, IN ONE SENTENCE
//   Inside the Duck Detector process ONLY, right before it reads the RKP
//   provisioning-info extension's vb_state (CBOR map key 8) out of an
//   attestation certificate, rewrite that value so Duck sees "green" instead of
//   the device's real orange/yellow/red boot state - without touching the
//   certificate's signed bytes, so the chain still verifies.
//
// WHY A KERNEL MODULE, AND WHY A HARDWARE BREAKPOINT
//   Duck Detector actively hunts for the usual userspace hooks: it CRC-checks
//   libc/libart/.text for inline hooks, walks the GOT/PLT for redirected
//   entries, and - the killer for uprobes - compares executable pages against
//   their backing file to catch the BRK byte a uprobe leaves as a privately
//   copied (COW) page. Anything that edits code or a GOT entry in Duck's
//   address space is therefore visible to Duck.
//
//   A CPU hardware breakpoint (an arm64 debug register, BRP) changes NO bytes
//   anywhere: not in .text, not in the GOT, not as a COW page. It is set only
//   on Duck's own threads, as a per-task perf breakpoint, so no other process
//   on the phone is affected and the global boot state is never altered - we do
//   not lie to anything except the one detector the user pointed us at. It is
//   not a ptrace breakpoint either, so the NT_ARM_HW_BREAK regset Duck reads
//   from a traced child of its own stays empty.
//
// WHERE THE BREAKPOINT SITS
//   Conscrypt reads an X.509 extension value with
//       NativeCrypto_X509_get_ext_oid -> ASN1ToByteArray<ASN1_OCTET_STRING>(
//           ..., X509_EXTENSION_get_data(ext), i2d_ASN1_OCTET_STRING)
//   i2d_ASN1_OCTET_STRING(obj, out) serialises the extension's OCTET STRING.
//   x0 on entry is the ASN1_STRING* whose ->data/->length is the extension
//   value - for OID 1.3.6.1.4.1.11129.2.1.30 that payload is the CBOR map that
//   carries vb_state at key 8. We breakpoint the FIRST instruction of
//   i2d_ASN1_OCTET_STRING (its VA, identical in every zygote child, is computed
//   by the userspace helper and passed as bp_addr) and edit that parsed buffer
//   in place before conscrypt copies it up to Java. getEncoded() and every
//   signature check use BoringSSL's saved original DER, so rewriting this parsed
//   copy leaves all signatures valid.
//
// STEPPING PAST THE BREAKPOINT (arm64) - read this before touching the handler
//   A breakpoint exception is taken BEFORE the instruction runs. arm64 has no
//   "resume flag" (x86 has RF), so returning to the same PC hits the same
//   breakpoint again. The kernel's breakpoint handler only steps a thread past
//   a hit when the perf event uses perf's DEFAULT overflow handler; with a
//   custom handler (ours, or ptrace's) it assumes the owner moves the thread on.
//   The first build of this module did not, so a hooked Duck thread re-hit
//   i2d_ASN1_OCTET_STRING forever at 100% CPU: Duck's TEE scan froze on its
//   very first getExtensionValue() and Android reported or killed the app.
//
//   rkpvb_step_over() therefore does, on EVERY hit, exactly what
//   arch/arm64/kernel/hw_breakpoint.c does for a default handler: mark this
//   thread's breakpoints suspended (thread.debug.bps_disabled), switch the EL0
//   breakpoint slots off on this CPU, and arm a one-instruction software step.
//   When the step completes, the kernel's own single-step handler
//   (reinstall_suspended_bps / try_step_suspended_breakpoints) sees
//   bps_disabled, switches the slots back on and ends the step - no SIGTRAP
//   ever reaches the app. The per-task flag also keeps the slots off across a
//   context switch or migration in between: hw_breakpoint_thread_switch() and
//   the install path both honour it. Unchanged from 5.10 to 6.18.
//
// THE EDIT (size-safe)
//   The CBOR value is a definite-length text string: 0x60|len then the bytes.
//   A definite map header counts PAIRS, not bytes, so shrinking one value does
//   not disturb the map header.
//     * value length >= 5 (e.g. "orange"/"yellow"): rewrite it as the 6-byte
//       item 0x65 "green", shift the trailing CBOR bytes left by the
//       difference, and shrink the ASN1_STRING->length so conscrypt copies up
//       the shorter buffer.
//     * value length < 5 (e.g. "red"): "green" would not fit, so instead flip
//       the map KEY from 8 to 9 (its last byte, 0x08 -> 0x09). Duck then
//       finds no vb_state at key 8 and - per its own logic, a missing/unverified
//       state produces no row - raises no warning.
//   The walker understands every definite-length CBOR item (1/2/4/8-byte
//   arguments, tags, simple values, floats) so an undocumented nested key 5
//   before key 8 is skipped correctly; it bails out, changing nothing, on
//   anything it cannot measure (indefinite lengths, nesting deeper than
//   CBOR_MAX_DEPTH).
//
// THE DUCK-ONLY LOCK (this is the whole point of the module)
//   There is deliberately NO package or app-list module parameter. The target
//   package is the compile-time constant TARGET_PKG below and nothing else.
//     * duck_uid (a module param the loader fills in purely from TARGET_PKG) is
//       only a cheap filter deciding which processes are worth arming.
//     * The authority is enforced in-kernel, in the breakpoint handler: before
//       patching a process we read THAT process's own argv[0] and it must be
//       exactly TARGET_PKG - the same bytes AND the terminating NUL right after
//       them, so Duck's own ":ksu_timing"-style helper processes and any
//       look-alike package that merely starts with the name do not match. A
//       process is re-checked on each hit until it matches (the zygote renames
//       argv[0] only during bindApplication); a match is remembered per
//       process instance.
//     * A process instance is identified by its tgid AND its leader's start
//       time, so a later, unrelated process that reuses Duck's old pid can
//       never inherit Duck's state.
//   So even a hand-edited insmod line that passes some other uid cannot make
//   this module spoof vb_state for any app but Duck Detector.
//
// CONTEXT SAFETY
//   The breakpoint handler and the kprobe pre-handlers run in atomic context
//   (debug exception / preemption-disabled), so they must not sleep: they only
//   touch the small process-state table under a spinlock, do nofault user
//   copies, flip this thread's own debug state, and defer anything that can
//   sleep. All register/unregister of breakpoints (which can sleep) happens in
//   process context, guarded by a mutex, never from a handler.
//
// LIFECYCLE / HOT (UN)LOAD
//   commit_creds (kprobe)      - a zygote child just took an app uid; if its
//                                appid matches duck_uid, start tracking the
//                                process and queue a task_work that arms this
//                                thread before it runs any more user code.
//   wake_up_new_task (kprobe)  - a new thread of a tracked process; queue a
//                                task_work on it so it self-arms before it
//                                runs. (Breakpoints are deliberately NOT
//                                perf-inherited: a fork child Duck traces must
//                                keep all of its debug slots free.)
//   module init                - hot load while Duck is already running: every
//                                live process with Duck's appid is tracked and
//                                each of its threads armed.
//   arm time                   - dead armed entries are reaped here (process
//                                context), bounding memory without an exit hook.
//   module exit                - drop both kprobes, wait for any queued
//                                task_work (module code) to finish, then free
//                                every breakpoint; rmmod works at runtime.
//
// This file is original work for RKP-Mfr-Auto-Match. It shares no code with any
// private StrongBox-hiding module; only the generic "generic-GKI object loaded
// by maxsteeel/lkmloader, built per KMI in a DDK container" shape is in common.

#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/kprobes.h>
#include <linux/perf_event.h>
#include <linux/hw_breakpoint.h>
#include <linux/sched.h>
#include <linux/sched/task.h>
#include <linux/sched/signal.h>
#include <linux/sched/mm.h>
#include <linux/cred.h>
#include <linux/uaccess.h>
#include <linux/slab.h>
#include <linux/list.h>
#include <linux/mutex.h>
#include <linux/spinlock.h>
#include <linux/task_work.h>
#include <linux/atomic.h>
#include <linux/delay.h>
#include <linux/rcupdate.h>
#include <linux/thread_info.h>
#include <linux/err.h>
#include <linux/ratelimit.h>
#include <asm/debug-monitors.h>
#include <asm/hw_breakpoint.h>
#include <asm/sysreg.h>

#define RKPVB_TAG "rkpvb: "

// The one package this module will ever patch. Compile-time constant on purpose
// (see "THE DUCK-ONLY LOCK" above) - there is no way to change it at load time.
static const char TARGET_PKG[] = "com.eltavine.duckdetector";

// android app uids start here; appid = uid % AID_USER_OFFSET.
#define AID_APP_START 10000
#define AID_USER_OFFSET 100000

// ---- module parameters (filled by the loader, derived only from TARGET_PKG) ----
static unsigned long bp_addr;   // VA of i2d_ASN1_OCTET_STRING in every zygote child
module_param(bp_addr, ulong, 0444);
MODULE_PARM_DESC(bp_addr, "user VA of i2d_ASN1_OCTET_STRING (from the helper)");

static int duck_uid = -1;       // Duck's full uid; appid = duck_uid % AID_USER_OFFSET
module_param(duck_uid, int, 0444);
MODULE_PARM_DESC(duck_uid, "Duck Detector's uid, resolved by the loader from the package");

static int debug;               // 1 = chatty dmesg
module_param(debug, int, 0644);
MODULE_PARM_DESC(debug, "verbose logging");

#define dlog(fmt, ...) do { if (debug) pr_info(RKPVB_TAG fmt, ##__VA_ARGS__); } while (0)

// How many vb_state rewrites Duck has received since load: read-only proof
// that the patch is applied, shown by the WebUI next to the real value
// ("orange, Duck sees green"). Writing it is refused.
static atomic_t patched_count = ATOMIC_INIT(0);
static int patched_get(char *buf, const struct kernel_param *kp)
{
	return scnprintf(buf, PAGE_SIZE, "%d\n", atomic_read(&patched_count));
}
static int patched_set(const char *val, const struct kernel_param *kp)
{
	return -EPERM;
}
static const struct kernel_param_ops patched_ops = {
	.set = patched_set,
	.get = patched_get,
};
module_param_cb(patched, &patched_ops, NULL, 0444);
MODULE_PARM_DESC(patched, "vb_state rewrites Duck received since load (read-only)");

static bool shutting_down;

// ---- process-state table (touched from atomic handlers: spinlock only) -----
//  state: 0 = empty slot / not tracked
//         'U' = tracked (has Duck's appid), argv[0] not yet confirmed
//         'Y' = argv[0] confirmed exactly TARGET_PKG, patch allowed
//  A process is (tgid, leader start time). Slots are never left to fill up:
//  Duck starts 4-5 processes with its uid per launch (main, :ksu_timing,
//  :srcu_timing, :zygisk_fd_detector, its app zygote), so when the table is
//  full the least recently seen process - normally long dead - gives up its
//  slot. (The first build had 8 slots that were never freed, so after about
//  two Duck launches new Duck processes went untracked and the patch silently
//  stopped working.)
#define MAX_TRACKED 32
static struct {
	pid_t tgid;
	char state;
	u64 born;       // group leader's start_time
	u64 last;       // LRU stamp
} tracked[MAX_TRACKED];
static u64 tracked_tick;
static DEFINE_SPINLOCK(tracked_lock);

static u64 proc_born(struct task_struct *t)
{
	return t->group_leader->start_time;
}

static bool appid_is_duck(kuid_t uid)
{
	int u = __kuid_val(uid);
	if (duck_uid < 0)
		return false;
	return u >= AID_APP_START &&
	       (u % AID_USER_OFFSET) == (duck_uid % AID_USER_OFFSET);
}

static char tgid_state(pid_t tgid, u64 born)
{
	unsigned long flags;
	char s = 0;
	int i;
	spin_lock_irqsave(&tracked_lock, flags);
	for (i = 0; i < MAX_TRACKED; i++)
		if (tracked[i].state && tracked[i].tgid == tgid && tracked[i].born == born) {
			s = tracked[i].state;
			tracked[i].last = ++tracked_tick;
			break;
		}
	spin_unlock_irqrestore(&tracked_lock, flags);
	return s;
}

// Insert or update. 'U' never downgrades an already confirmed 'Y'.
static void set_tgid_state(pid_t tgid, u64 born, char state)
{
	unsigned long flags;
	int i, slot = -1, lru = 0;
	spin_lock_irqsave(&tracked_lock, flags);
	for (i = 0; i < MAX_TRACKED; i++) {
		if (tracked[i].state && tracked[i].tgid == tgid && tracked[i].born == born) {
			if (state == 'Y' || tracked[i].state != 'Y')
				tracked[i].state = state;
			tracked[i].last = ++tracked_tick;
			goto out;
		}
		if (!tracked[i].state) {
			if (slot < 0)
				slot = i;
		} else if (tracked[i].last < tracked[lru].last) {
			lru = i;
		}
	}
	if (slot < 0)
		slot = lru;     // full: evict the least recently seen process
	tracked[slot].tgid = tgid;
	tracked[slot].born = born;
	tracked[slot].state = state;
	tracked[slot].last = ++tracked_tick;
out:
	spin_unlock_irqrestore(&tracked_lock, flags);
}

// ---- CBOR surgery on the parsed extension value ---------------------------
// Pure byte logic, kept in its own header so tests/rkpvb_cbor.test.sh can run it
// on the build host against real-shaped provisioning maps.
#include "rkpvb_cbor.h"

// ---- user memory access that works on tagged pointers (atomic context) -----
// Android tags heap pointers: TBI puts 0xb4 in the top byte of every malloc()
// result (MTE, when on, puts a tag there too). The kernel's
// copy_{from,to}_user_nofault() now range-check the raw address with
// __access_ok() (6.1.y since ~6.1.150, 6.12, 6.18), which rejects every
// tagged pointer. The ASN1_STRING and its data come from BoringSSL's malloc,
// so the first build could not read a single one ("cannot read the
// ASN1_STRING") and never patched anything. Range-check the untagged address
// here, then access through the original pointer: the arm64 uaccess routines
// keep the tag (they only clear bit 55), so an MTE process stays tag-correct.
#ifdef TASK_SIZE_MAX
#define USER_TOP TASK_SIZE_MAX
#else
#define USER_TOP (UL(1) << VA_BITS)              // 5.10 has no TASK_SIZE_MAX
#endif

static bool user_range_ok(unsigned long uaddr, size_t n)
{
	unsigned long a = untagged_addr(uaddr);
	return n <= USER_TOP && a <= USER_TOP - n;
}

static int peek_user(void *dst, unsigned long uaddr, size_t n)
{
	unsigned long left;
	if (!uaddr || !user_range_ok(uaddr, n))
		return -EFAULT;
	pagefault_disable();
	left = __copy_from_user_inatomic(dst, (const void __user *)uaddr, n);
	pagefault_enable();
	return left ? -EFAULT : 0;
}

static int poke_user(unsigned long uaddr, const void *src, size_t n)
{
	unsigned long left;
	if (!uaddr || !user_range_ok(uaddr, n))
		return -EFAULT;
	pagefault_disable();
	left = __copy_to_user_inatomic((void __user *)uaddr, src, n);
	pagefault_enable();
	return left ? -EFAULT : 0;
}

// ---- the Duck-only check (atomic context) ---------------------------------
// argv[0] must be exactly TARGET_PKG: the same bytes AND the NUL right after.
static bool cmdline_is_target(void)
{
	struct mm_struct *mm = current->mm;
	char buf[sizeof(TARGET_PKG)];        // the name plus its terminating NUL
	unsigned long start;
	if (!mm)
		return false;
	start = READ_ONCE(mm->arg_start);
	if (!start)
		return false;
	if (peek_user(buf, start, sizeof(buf)))
		return false;
	return buf[sizeof(buf) - 1] == '\0' &&
	       !memcmp(buf, TARGET_PKG, sizeof(buf) - 1);
}

// ---- stepping past our breakpoint (atomic context) ------------------------
// See "STEPPING PAST THE BREAKPOINT" at the top. This mirrors the user-mode
// branch of the kernel's breakpoint handler for a default perf handler; the
// kernel's single-step handler undoes it.
#define BCR_E           0x1ULL                  // DBGBCR<n>_EL1.E (enable)
#define BCR_PMC_MASK    (0x3ULL << 1)           // DBGBCR<n>_EL1.PMC
#define BCR_PMC_EL0     ((u64)AARCH64_BREAKPOINT_EL0 << 1)

#define BCR_R(n) case n: AARCH64_DBG_READ(n, bcr, v); break
#define BCR_W(n) case n: AARCH64_DBG_WRITE(n, bcr, v); break

static u64 bcr_read(int n)
{
	u64 v = 0;
	switch (n) {
	BCR_R(0); BCR_R(1); BCR_R(2); BCR_R(3); BCR_R(4); BCR_R(5); BCR_R(6); BCR_R(7);
	BCR_R(8); BCR_R(9); BCR_R(10); BCR_R(11); BCR_R(12); BCR_R(13); BCR_R(14); BCR_R(15);
	}
	return v;
}

static void bcr_write(int n, u64 v)
{
	switch (n) {
	BCR_W(0); BCR_W(1); BCR_W(2); BCR_W(3); BCR_W(4); BCR_W(5); BCR_W(6); BCR_W(7);
	BCR_W(8); BCR_W(9); BCR_W(10); BCR_W(11); BCR_W(12); BCR_W(13); BCR_W(14); BCR_W(15);
	}
}

// breakpoint slots this CPU implements (ID_AA64DFR0_EL1.BRPs + 1); never touch
// a DBGBCR beyond them, an unimplemented one is UNDEFINED.
static int brps_here(void)
{
	int n = (int)((read_sysreg(id_aa64dfr0_el1) >> 12) & 0xf) + 1;
	return n > ARM_MAX_BRP ? ARM_MAX_BRP : n;
}

static void rkpvb_step_over(struct pt_regs *regs)
{
	struct debug_info *di = &current->thread.debug;
	int i, n;

	// Ours are EL0 breakpoints, so the hit is always from user mode. If this
	// thread's breakpoints are already suspended, a step past this very hit is
	// already set up (a duplicate slot fired in the same exception): arming a
	// second one would end in a stray SIGTRAP.
	if (!user_mode(regs) || di->bps_disabled)
		return;

	// toggle_bp_registers(AARCH64_DBG_REG_BCR, DBG_ACTIVE_EL0, 0)
	di->bps_disabled = 1;
	n = brps_here();
	for (i = 0; i < n; i++) {
		u64 ctrl = bcr_read(i);
		if ((ctrl & BCR_E) && (ctrl & BCR_PMC_MASK) == BCR_PMC_EL0)
			bcr_write(i, ctrl & ~BCR_E);
	}

	// A pending watchpoint step re-enables breakpoints too when it completes.
	if (di->wps_disabled)
		return;

	if (test_thread_flag(TIF_SINGLESTEP)) {
		di->suspended_step = 1;              // someone else is stepping already
	} else {
		set_thread_flag(TIF_SINGLESTEP);     // user_enable_single_step(current)
		regs->pstate |= DBG_SPSR_SS;
	}
}

// ---- the breakpoint handler (atomic context) ------------------------------
// struct asn1_string_st { int length; int type; unsigned char *data; long flags; }
struct asn1_string_peek { int length; int type; unsigned long data; };

#define PATCH_MAX 512   // the provisioning map is ~20-200 bytes

// What one hit did, for the debug=1 log line (one per hit, rate-limited).
enum hit_result {
	HIT_UNTRACKED, HIT_NOT_DUCK, HIT_BAD_PTR, HIT_SIZE, HIT_READ_FAIL,
	HIT_NO_EDIT, HIT_GREEN, HIT_KEY8_HIDDEN, HIT_WRITE_FAIL,
};
static const char * const hit_name[] = {
	"untracked process", "argv[0] is not Duck", "cannot read the ASN1_STRING",
	"value size out of range", "cannot read the value", "no vb_state edit",
	"vb_state -> green", "vb_state key 8 -> 9", "cannot write the value",
};
struct hit_info {
	enum hit_result result;
	unsigned long ptr;                       // x0 (the ASN1_STRING*), as passed
	int len;                                 // ASN1_STRING->length, when read
	int nhead;                               // bytes of head[] filled
	unsigned char head[8];                   // first bytes of the value
};

static void rkpvb_patch_hit(struct pt_regs *regs, struct hit_info *hi)
{
	struct asn1_string_peek st;
	unsigned long obj;
	unsigned char kbuf[PATCH_MAX];
	int newlen;
	bool did_edit;
	pid_t tgid = current->tgid;
	u64 born = proc_born(current);
	char state = tgid_state(tgid, born);

	hi->result = HIT_UNTRACKED;
	if (!state)
		return;                              // not a process we track
	hi->result = HIT_NOT_DUCK;
	if (state != 'Y') {                      // not confirmed yet: check argv[0]
		if (!cmdline_is_target())
			return;
		set_tgid_state(tgid, born, 'Y');
		dlog("confirmed Duck pid=%d\n", tgid);
	}

	hi->result = HIT_BAD_PTR;
	obj = regs->regs[0];                     // x0 = ASN1_STRING*
	hi->ptr = obj;
	if (peek_user(&st, obj, sizeof(st)))
		return;
	hi->len = st.length;
	hi->result = HIT_SIZE;
	if (st.length <= 0 || st.length > (int)sizeof(kbuf) || !st.data)
		return;
	hi->result = HIT_READ_FAIL;
	if (peek_user(kbuf, st.data, st.length))
		return;
	hi->nhead = min_t(int, st.length, (int)sizeof(hi->head));
	memcpy(hi->head, kbuf, hi->nhead);

	hi->result = HIT_NO_EDIT;
	newlen = patch_vb(kbuf, st.length, &did_edit);
	if (!did_edit)
		return;

	hi->result = HIT_WRITE_FAIL;
	if (poke_user(st.data, kbuf, newlen))
		return;
	hi->result = newlen != st.length ? HIT_GREEN : HIT_KEY8_HIDDEN;
	if (newlen != st.length) {               // tell conscrypt the new size
		int nl = newlen;
		if (poke_user(obj, &nl, sizeof(nl)))
			hi->result = HIT_WRITE_FAIL;
	}
}

static DEFINE_RATELIMIT_STATE(hit_rs, 5 * HZ, 60);

static void rkpvb_bp_handler(struct perf_event *bp,
			     struct perf_sample_data *data,
			     struct pt_regs *regs)
{
	struct hit_info hi = { 0 };

	rkpvb_patch_hit(regs, &hi);              // never changes control flow
	rkpvb_step_over(regs);                   // always: move the thread on
	if (hi.result == HIT_GREEN || hi.result == HIT_KEY8_HIDDEN)
		atomic_inc(&patched_count);

	if (debug && __ratelimit(&hit_rs))
		pr_info(RKPVB_TAG "hit pid=%d tid=%d x0=%lx len=%d head=%*phN: %s\n",
			current->tgid, current->pid, hi.ptr, hi.len, hi.nhead, hi.head,
			hit_name[hi.result]);
}

// ---- arming / freeing (process context: mutex OK) -------------------------
struct armed {
	struct list_head node;
	struct perf_event *bp;
	struct task_struct *task;
};

static LIST_HEAD(armed_list);
static DEFINE_MUTEX(armed_lock);

// task_works queued by the kprobes and not yet run. Their callback is module
// code, so exit waits for this to reach zero before the module can go.
static atomic_t pending_tw = ATOMIC_INIT(0);

static void arm_free_locked(struct armed *a)   // armed_lock held
{
	list_del(&a->node);
	if (a->bp)
		unregister_hw_breakpoint(a->bp);
	put_task_struct(a->task);
	kfree(a);
}

// reap entries whose task has exited; bounds memory without an exit kprobe.
static void reap_dead(void)                     // armed_lock held
{
	struct armed *a, *tmp;
	list_for_each_entry_safe(a, tmp, &armed_list, node)
		if (a->task->exit_state || !pid_alive(a->task))
			arm_free_locked(a);
}

static bool armed_locked(struct task_struct *task)   // armed_lock held
{
	struct armed *it;
	list_for_each_entry(it, &armed_list, node)
		if (it->task == task)
			return true;
	return false;
}

static void arm_task(struct task_struct *task)
{
	struct perf_event_attr attr;
	struct armed *a;
	struct perf_event *bp;
	bool keep = false;

	if (READ_ONCE(shutting_down) || !bp_addr)
		return;

	mutex_lock(&armed_lock);
	reap_dead();
	if (armed_locked(task)) {
		mutex_unlock(&armed_lock);
		return;
	}
	mutex_unlock(&armed_lock);

	a = kzalloc(sizeof(*a), GFP_KERNEL);
	if (!a)
		return;

	hw_breakpoint_init(&attr);
	attr.bp_addr = bp_addr;
	attr.bp_len = HW_BREAKPOINT_LEN_4;
	attr.bp_type = HW_BREAKPOINT_X;

	bp = register_user_hw_breakpoint(&attr, rkpvb_bp_handler, NULL, task);
	if (IS_ERR(bp)) {
		dlog("register bp on tid=%d failed: %ld\n", task->pid, PTR_ERR(bp));
		kfree(a);
		return;
	}
	get_task_struct(task);
	a->bp = bp;
	a->task = task;

	// Re-check under the lock: the hot-load scan and a thread's own task_work
	// can race to arm the same thread, and two slots on one address must never
	// both be live; exit may also have started meanwhile.
	mutex_lock(&armed_lock);
	if (!READ_ONCE(shutting_down) && !armed_locked(task)) {
		list_add(&a->node, &armed_list);
		keep = true;
	}
	mutex_unlock(&armed_lock);

	if (!keep) {
		unregister_hw_breakpoint(bp);
		put_task_struct(task);
		kfree(a);
		return;
	}
	dlog("armed tid=%d\n", task->pid);
}

// task_work body: a tracked thread self-arms just before returning to user.
static void arm_tw(struct callback_head *head)
{
	if (!(current->flags & PF_EXITING))
		arm_task(current);
	kfree(head);
	atomic_dec(&pending_tw);                // last touch; exit waits for zero
}

static void queue_arm(struct task_struct *task)
{
	struct callback_head *tw;
	if (READ_ONCE(shutting_down))
		return;
	tw = kzalloc(sizeof(*tw), GFP_ATOMIC);
	if (!tw)
		return;
	init_task_work(tw, arm_tw);
	atomic_inc(&pending_tw);
	if (task_work_add(task, tw, TWA_RESUME)) {   // task is dying; nothing to do
		atomic_dec(&pending_tw);
		kfree(tw);
	}
}

// ---- kprobes (atomic context) ---------------------------------------------
static int kp_commit_creds(struct kprobe *p, struct pt_regs *regs)
{
	struct cred *new = (struct cred *)regs->regs[0];
	if (!new || READ_ONCE(shutting_down))
		return 0;
	// Only a process that TAKES Duck's uid here (a zygote child or USAP being
	// specialised from root) is new to us. Every execve() also commits creds,
	// and Duck runs dozens of shell helpers that keep its uid: tracking those
	// would only crowd the table, since their argv[0] is never Duck's.
	if (appid_is_duck(new->uid) && !appid_is_duck(current_cred()->uid)) {
		set_tgid_state(current->tgid, proc_born(current), 'U');
		queue_arm(current);
		dlog("tracking pid=%d (uid %u)\n", current->tgid, __kuid_val(new->uid));
	}
	return 0;
}

static int kp_wake_new(struct kprobe *p, struct pt_regs *regs)
{
	struct task_struct *t = (struct task_struct *)regs->regs[0];
	if (!t || READ_ONCE(shutting_down))
		return 0;
	if (t->tgid == t->pid)                  // a new process, not a thread: skip
		return 0;
	if (tgid_state(t->tgid, proc_born(t)))
		queue_arm(t);
	return 0;
}

static struct kprobe kp_cc = { .symbol_name = "commit_creds" };
static struct kprobe kp_wn = { .symbol_name = "wake_up_new_task" };
static bool kp_cc_on, kp_wn_on;

// ---- hot-load scan: Duck may already be running when we insmod -------------
#define SCAN_MAX_THREADS 512
static void scan_running(void)
{
	struct task_struct *g, *t, **threads;
	int n = 0, procs = 0, i;

	threads = kcalloc(SCAN_MAX_THREADS, sizeof(*threads), GFP_KERNEL);
	if (!threads)
		return;

	// Track every live process with Duck's appid (main process, its helper
	// processes, its app zygote) and snapshot their threads under one rcu
	// section, taking a ref on each; arm outside rcu, since
	// register_user_hw_breakpoint sleeps. argv[0] still decides, per hit,
	// which of them may ever be patched.
	rcu_read_lock();
	for_each_process(g) {
		if (!appid_is_duck(task_uid(g)))
			continue;
		set_tgid_state(g->tgid, proc_born(g), 'U');
		procs++;
		for_each_thread(g, t) {
			if (n >= SCAN_MAX_THREADS)
				break;
			get_task_struct(t);
			threads[n++] = t;
		}
	}
	rcu_read_unlock();

	for (i = 0; i < n; i++) {
		arm_task(threads[i]);
		put_task_struct(threads[i]);
	}
	kfree(threads);
	if (n)
		dlog("hot-load: armed %d thread(s) in %d Duck process(es)\n", n, procs);
}

// ---------------------------------------------------------------------------
static void rkpvb_teardown(void)
{
	struct armed *a, *tmp;
	int i;

	WRITE_ONCE(shutting_down, true);
	if (kp_cc_on)
		unregister_kprobe(&kp_cc);           // waits for running pre-handlers
	if (kp_wn_on)
		unregister_kprobe(&kp_wn);
	kp_cc_on = kp_wn_on = false;

	// A queued self-arm runs module code when its thread next returns to user
	// space - normally within microseconds of being queued. Wait for all of
	// them before the module text can go away.
	for (i = 0; atomic_read(&pending_tw) > 0 && i < 500; i++)
		msleep(10);
	if (atomic_read(&pending_tw) > 0)
		pr_warn(RKPVB_TAG "%d arm request(s) still queued at unload\n",
			atomic_read(&pending_tw));
	synchronize_rcu();
	msleep(20);                              // let the last arm_tw return

	mutex_lock(&armed_lock);
	list_for_each_entry_safe(a, tmp, &armed_list, node)
		arm_free_locked(a);
	mutex_unlock(&armed_lock);
}

static int __init rkpvb_init(void)
{
	int ret;

	if (!bp_addr) {
		pr_err(RKPVB_TAG "no bp_addr given; refusing to load\n");
		return -EINVAL;
	}
	if (duck_uid < 0) {
		pr_err(RKPVB_TAG "no duck_uid given; Duck not installed?\n");
		return -EINVAL;
	}

	kp_cc.pre_handler = kp_commit_creds;
	kp_wn.pre_handler = kp_wake_new;

	ret = register_kprobe(&kp_cc);
	if (ret) {
		pr_err(RKPVB_TAG "kprobe commit_creds: %d\n", ret);
		return ret;
	}
	kp_cc_on = true;
	ret = register_kprobe(&kp_wn);
	if (ret) {
		pr_err(RKPVB_TAG "kprobe wake_up_new_task: %d\n", ret);
		rkpvb_teardown();
		return ret;
	}
	kp_wn_on = true;

	scan_running();

	pr_info(RKPVB_TAG "loaded; bp_addr=0x%lx duck_uid=%d (Duck-only)\n",
		bp_addr, duck_uid);
	return 0;
}

static void __exit rkpvb_exit(void)
{
	rkpvb_teardown();
	pr_info(RKPVB_TAG "unloaded\n");
}

module_init(rkpvb_init);
module_exit(rkpvb_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Najip Ali Munajat");
MODULE_DESCRIPTION("Duck-Detector-only RKP vb_state patch via per-task hw breakpoint");
