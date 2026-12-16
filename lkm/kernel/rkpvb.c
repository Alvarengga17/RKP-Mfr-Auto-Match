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
//   not lie to anything except the one detector the user pointed us at.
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
// THE EDIT (size-safe)
//   The CBOR value is a definite-length text string: 0x60|len then the bytes.
//   A definite map header counts PAIRS, not bytes, so shrinking one value does
//   not disturb the map header.
//     * value length >= 5 (e.g. "orange"/"yellow"): overwrite with "green",
//       shift the trailing CBOR bytes left by the difference, and shrink the
//       ASN1_STRING->length so conscrypt copies up the shorter buffer.
//     * value length < 5 (e.g. "red"): "green" would not fit, so instead flip
//       the map KEY from 8 to 9 (both single CBOR bytes 0x08/0x09). Duck then
//       finds no vb_state at key 8 and - per its own logic, a missing/unverified
//       state produces no row - raises no warning.
//
// THE DUCK-ONLY LOCK (this is the whole point of the module)
//   There is deliberately NO package or app-list module parameter. The target
//   package is the compile-time constant TARGET_PKG below and nothing else.
//     * duck_uid (a module param the loader fills in purely from TARGET_PKG) is
//       only a cheap filter deciding which processes are worth arming.
//     * The authority is enforced in-kernel, in the breakpoint handler: the
//       first time the breakpoint fires in a process we read THAT process's own
//       argv[0]; unless it is exactly TARGET_PKG we mark the process rejected
//       and never patch a single byte of it.
//   So even a hand-edited insmod line that passes some other uid cannot make
//   this module spoof vb_state for any app but Duck Detector.
//
// CONTEXT SAFETY
//   The breakpoint handler and the kprobe pre-handlers run in atomic context
//   (debug exception / preemption-disabled), so they must not sleep: they only
//   touch the small tgid-state table under a spinlock, do nofault user copies,
//   and defer anything that can sleep. All register/unregister of breakpoints
//   (which can sleep) happens in process or workqueue context, guarded by a
//   mutex, never from a handler.
//
// LIFECYCLE / HOT (UN)LOAD
//   commit_creds (kprobe)      - a zygote child just took an app uid; if its
//                                appid matches duck_uid, start tracking the tgid
//                                and queue a task_work that arms this thread.
//   wake_up_new_task (kprobe)  - a new thread of a tracked tgid; queue a
//                                task_work on it so it self-arms.
//   module init                - hot load while Duck is already running: scan
//                                for a live process whose appid matches and arm
//                                each of its threads.
//   arm time                   - dead armed entries are reaped here (process
//                                context), bounding memory without an exit hook.
//   module exit                - free every remaining breakpoint and drop all
//                                kprobes; the module can be rmmod'd at runtime.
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
#include <linux/err.h>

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

// ---- tgid state table (touched from atomic handlers: spinlock only) --------
//  state: 0 = empty slot
//         'U' = tracked, package not yet confirmed
//         'Y' = confirmed Duck, patch allowed
//         'N' = confirmed NOT Duck, never patch
#define MAX_TRACKED 8
static struct { pid_t tgid; char state; } tracked[MAX_TRACKED];
static DEFINE_SPINLOCK(tracked_lock);

static bool appid_is_duck(kuid_t uid)
{
	int u = __kuid_val(uid);
	if (duck_uid < 0)
		return false;
	return u >= AID_APP_START &&
	       (u % AID_USER_OFFSET) == (duck_uid % AID_USER_OFFSET);
}

static char tgid_state(pid_t tgid)
{
	unsigned long flags;
	char s = 0;
	int i;
	spin_lock_irqsave(&tracked_lock, flags);
	for (i = 0; i < MAX_TRACKED; i++)
		if (tracked[i].state && tracked[i].tgid == tgid) { s = tracked[i].state; break; }
	spin_unlock_irqrestore(&tracked_lock, flags);
	return s;
}

static void set_tgid_state(pid_t tgid, char state)
{
	unsigned long flags;
	int i, slot = -1;
	spin_lock_irqsave(&tracked_lock, flags);
	for (i = 0; i < MAX_TRACKED; i++) {
		if (tracked[i].state && tracked[i].tgid == tgid) { tracked[i].state = state; goto out; }
		if (!tracked[i].state && slot < 0) slot = i;
	}
	if (slot >= 0) { tracked[slot].tgid = tgid; tracked[slot].state = state; }
out:
	spin_unlock_irqrestore(&tracked_lock, flags);
}

// ---- CBOR surgery on the parsed extension value ---------------------------
static bool is_vb_word(const unsigned char *p, int n)
{
	if (n == 5 && !memcmp(p, "green", 5)) return true;
	if (n == 6 && !memcmp(p, "orange", 6)) return true;
	if (n == 6 && !memcmp(p, "yellow", 6)) return true;
	if (n == 3 && !memcmp(p, "red", 3)) return true;
	return false;
}

static int cbor_head(const unsigned char *p, int avail, int *val, int *hdr)
{
	unsigned char mt, ai;
	if (avail < 1) return -1;
	mt = p[0] >> 5;
	ai = p[0] & 0x1f;
	if (ai < 24)       { *val = ai;  *hdr = 1; }
	else if (ai == 24) { if (avail < 2) return -1; *val = p[1]; *hdr = 2; }
	else if (ai == 25) { if (avail < 3) return -1; *val = (p[1] << 8) | p[2]; *hdr = 3; }
	else return -1;    // 4/8-byte lengths, indefinite: out of scope, bail
	return mt;
}

// byte length of the CBOR item at p, for the shapes we expect; 0 if unsure.
static int cbor_item_len(const unsigned char *p, int avail)
{
	int val, hdr, mt, i, n, each;
	mt = cbor_head(p, avail, &val, &hdr);
	if (mt < 0) return 0;
	switch (mt) {
	case 0: case 1:                      // uint / negint
		return hdr;
	case 2: case 3:                      // byte / text string
		return (hdr + val <= avail) ? hdr + val : 0;
	case 4:                              // array of val items
		n = hdr;
		for (i = 0; i < val; i++) {
			each = cbor_item_len(p + n, avail - n);
			if (!each) return 0;
			n += each;
		}
		return n;
	case 5:                              // map of val pairs
		n = hdr;
		for (i = 0; i < val * 2; i++) {
			each = cbor_item_len(p + n, avail - n);
			if (!each) return 0;
			n += each;
		}
		return n;
	default:
		return 0;                        // tags/floats/simple: bail
	}
}

// Edit buf in place if it is the provisioning map with a vb_state at key 8.
// Returns the (possibly smaller) length. did_edit is set if any byte changed.
static int patch_vb(unsigned char *buf, int len, bool *did_edit)
{
	int val, hdr, mt, off, i;
	*did_edit = false;
	mt = cbor_head(buf, len, &val, &hdr);
	if (mt != 5)                         // top level must be the provisioning map
		return len;
	off = hdr;
	for (i = 0; i < val; i++) {
		int kval = 0, khdr, kmt, vval = 0, vhdr, vmt, vlen, keypos = off;
		kmt = cbor_head(buf + off, len - off, &kval, &khdr);
		if (kmt < 0) return len;
		off += khdr;
		vmt = cbor_head(buf + off, len - off, &vval, &vhdr);
		if (vmt < 0) return len;

		if (kmt == 0 && kval == 8 && vmt == 3 && is_vb_word(buf + off + vhdr, vval)) {
			unsigned char *v = buf + off + vhdr;
			if (vval == 5 && !memcmp(v, "green", 5))
				return len;                          // already green
			if (vval >= 5) {                         // overwrite with "green"
				int shrink = vval - 5, tail = off + vhdr + vval;
				memcpy(v, "green", 5);
				buf[off] = 0x60 | 5;                 // fix text-string header len
				if (shrink)
					memmove(v + 5, buf + tail, len - tail);
				*did_edit = true;
				dlog("vb_state -> green (was %d bytes)\n", vval);
				return len - shrink;
			}
			buf[keypos] = 0x09;                      // "red": hide key 8 -> 9
			*did_edit = true;
			dlog("vb_state key 8->9 hidden (value was %d bytes)\n", vval);
			return len;
		}
		vlen = cbor_item_len(buf + off, len - off);
		if (!vlen) return len;
		off += vlen;
	}
	return len;
}

// ---- the breakpoint handler (atomic context) ------------------------------
// struct asn1_string_st { int length; int type; unsigned char *data; long flags; }
struct asn1_string_peek { int length; int type; unsigned long data; };

static bool cmdline_is_target(void)
{
	struct mm_struct *mm = current->mm;
	char buf[sizeof(TARGET_PKG)];
	unsigned long start;
	if (!mm) return false;
	start = READ_ONCE(mm->arg_start);
	if (!start) return false;
	if (copy_from_user_nofault(buf, (void __user *)start, sizeof(buf)))
		return false;
	buf[sizeof(buf) - 1] = '\0';
	return strcmp(buf, TARGET_PKG) == 0;
}

static void rkpvb_bp_handler(struct perf_event *bp,
			     struct perf_sample_data *data,
			     struct pt_regs *regs)
{
	struct asn1_string_peek st;
	unsigned long obj;
	unsigned char kbuf[256];
	int newlen;
	bool did_edit;
	char state = tgid_state(current->tgid);

	if (state == 0 || state == 'N')
		return;
	if (state == 'U') {                          // confirm the package once
		bool ok = cmdline_is_target();
		set_tgid_state(current->tgid, ok ? 'Y' : 'N');
		if (!ok) {
			dlog("rejected non-Duck pid=%d\n", current->tgid);
			return;
		}
	}

	obj = regs->regs[0];                         // x0 = ASN1_STRING*
	if (!obj || copy_from_user_nofault(&st, (void __user *)obj, sizeof(st)))
		return;
	if (st.length <= 0 || st.length > (int)sizeof(kbuf) || !st.data)
		return;
	if (copy_from_user_nofault(kbuf, (void __user *)st.data, st.length))
		return;

	newlen = patch_vb(kbuf, st.length, &did_edit);
	if (!did_edit)
		return;

	if (copy_to_user_nofault((void __user *)st.data, kbuf, newlen))
		return;
	if (newlen != st.length) {                   // tell conscrypt the new size
		int nl = newlen;
		copy_to_user_nofault((void __user *)obj, &nl, sizeof(nl));
	}
}

// ---- arming / freeing (process / workqueue context: mutex OK) -------------
struct armed {
	struct list_head node;
	struct perf_event *bp;
	struct task_struct *task;
};

static LIST_HEAD(armed_list);
static DEFINE_MUTEX(armed_lock);
static bool shutting_down;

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

static void arm_task(struct task_struct *task)
{
	struct perf_event_attr attr;
	struct armed *a, *it;
	struct perf_event *bp;

	if (shutting_down || !bp_addr)
		return;

	mutex_lock(&armed_lock);
	reap_dead();
	list_for_each_entry(it, &armed_list, node)
		if (it->task == task) { mutex_unlock(&armed_lock); return; }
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

	mutex_lock(&armed_lock);
	list_add(&a->node, &armed_list);
	mutex_unlock(&armed_lock);
	dlog("armed tid=%d\n", task->pid);
}

// task_work body: a tracked thread self-arms just before returning to user.
static void arm_tw(struct callback_head *head)
{
	arm_task(current);
	kfree(head);
}

static void queue_arm(struct task_struct *task)
{
	struct callback_head *tw;
	if (shutting_down)
		return;
	tw = kzalloc(sizeof(*tw), GFP_ATOMIC);
	if (!tw)
		return;
	init_task_work(tw, arm_tw);
	if (task_work_add(task, tw, TWA_RESUME))
		kfree(tw);              // task is dying; nothing to do
}

// ---- kprobes (atomic context) ---------------------------------------------
static int kp_commit_creds(struct kprobe *p, struct pt_regs *regs)
{
	struct cred *new = (struct cred *)regs->regs[0];
	if (!new || shutting_down)
		return 0;
	if (appid_is_duck(new->uid)) {
		if (!tgid_state(current->tgid))
			set_tgid_state(current->tgid, 'U');
		queue_arm(current);
	}
	return 0;
}

static int kp_wake_new(struct kprobe *p, struct pt_regs *regs)
{
	struct task_struct *t = (struct task_struct *)regs->regs[0];
	char s;
	if (!t || shutting_down)
		return 0;
	s = tgid_state(t->tgid);
	if (s == 'U' || s == 'Y')
		queue_arm(t);
	return 0;
}

static struct kprobe kp_cc = { .symbol_name = "commit_creds" };
static struct kprobe kp_wn = { .symbol_name = "wake_up_new_task" };

// ---- hot-load scan: Duck may already be running when we insmod -------------
#define SCAN_MAX_THREADS 64
static void scan_running(void)
{
	struct task_struct *g, *t, *leader = NULL;
	struct task_struct *threads[SCAN_MAX_THREADS];
	pid_t leader_tgid = 0;
	int n = 0, i;

	// Find Duck's leader and snapshot its threads under one rcu section, taking
	// a ref on each, then arm outside rcu (register_user_hw_breakpoint sleeps).
	rcu_read_lock();
	for_each_process(g) {
		if (appid_is_duck(task_uid(g))) {
			leader = g;
			break;
		}
	}
	if (leader) {
		leader_tgid = leader->tgid;
		for_each_thread(leader, t) {
			if (n >= SCAN_MAX_THREADS)
				break;
			get_task_struct(t);
			threads[n++] = t;
		}
	}
	rcu_read_unlock();

	if (!n)
		return;

	set_tgid_state(leader_tgid, 'U');
	for (i = 0; i < n; i++) {
		arm_task(threads[i]);
		put_task_struct(threads[i]);
	}
	dlog("hot-load: armed %d thread(s) of existing Duck\n", n);
}

// ---------------------------------------------------------------------------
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
	if (ret) { pr_err(RKPVB_TAG "kprobe commit_creds: %d\n", ret); return ret; }
	ret = register_kprobe(&kp_wn);
	if (ret) { pr_err(RKPVB_TAG "kprobe wake_up_new_task: %d\n", ret); goto e1; }

	scan_running();

	pr_info(RKPVB_TAG "loaded; bp_addr=0x%lx duck_uid=%d (Duck-only)\n",
		bp_addr, duck_uid);
	return 0;

e1:	unregister_kprobe(&kp_cc);
	return ret;
}

static void __exit rkpvb_exit(void)
{
	struct armed *a, *tmp;

	shutting_down = true;
	unregister_kprobe(&kp_cc);
	unregister_kprobe(&kp_wn);

	// task_works scheduled from the kprobes run at return-to-user; by the time
	// rmmod's syscall returns they have drained. New ones are refused above.
	mutex_lock(&armed_lock);
	list_for_each_entry_safe(a, tmp, &armed_list, node)
		arm_free_locked(a);
	mutex_unlock(&armed_lock);

	pr_info(RKPVB_TAG "unloaded\n");
}

module_init(rkpvb_init);
module_exit(rkpvb_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Najip Ali Munajat");
MODULE_DESCRIPTION("Duck-Detector-only RKP vb_state patch via per-task hw breakpoint");
