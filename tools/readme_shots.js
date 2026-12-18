// README screenshots: Home (kernel object active, Zygisk as fallback) and Apps (Boot state switches), dark, 412x1100 @2x.
// Fake ksu bridge and made-up apps only; nothing comes from a real phone.
//   NODE_PATH=$(npm root -g) node tools/readme_shots.js module/webroot/index.html /tmp/shots
// then copy home.png and apps.png into docs/images/. Needs Playwright with Chromium.
const { chromium } = require('playwright');
const path = require('path');
const [, , pagePath, outDir] = process.argv;

const status = {
  IS_RKP: '1', RKP_MFR: 'nubia', RKP_MFRS: 'nubia', ATTEST_MFR: 'nubia', CUR_MFR: 'nubia', CUR_ATTEST_MFR: 'nubia',
  CUR_VENDOR_MFR: 'Xiaomi', REAL_MFR: 'Xiaomi', RKP_VB: 'orange', ZYGISK_BACKEND: 'Zygisk Next',
  KEYSTORE_MODULE: 'OhMyKeymint', KEYBOX_PATH: '/data/misc/keystore/omk/keybox.xml', WARNINGS: 'none',
  DETECTED_APPS: 'Duck Detector|com.eltavine.duckdetector', PIXEL_CAM: '0', CONFLICTS: '', PROP_MISMATCH: '0',
  PENDING_REBOOT: '0', STOCK_GLOBAL_MFR: '0', LKM_ONLY: '0',
};
const lkm = {
  STATE: 'loaded', BOOT: 'loaded', AUTO: '1', KMI: 'android14-6.1', KMI_AUTO: 'android14-6.1', VARIANT: 'gki', SRC: 'builtin',
  KMIS: 'android12-5.10 android13-5.10 android13-5.15 android14-5.15 android14-6.1 android15-6.6 android16-6.12',
  SLOT: '_a', PARTS: 'boot_a init_boot_a boot_b init_boot_b', APPS_OFF: '0', MFR_OFF: '0', UID: '10497', APPS: '2',
  PATCHED: '24', KEEP: 'running', MFR_STATE: 'on', MFR_REASON: 'ok', MFR_KAPPS: '183', MFR_ZAPPS: '0', RELOAD: 'reloaded',
};
const apps = [
  ['com.eltavine.duckdetector', 'Duck Detector'], ['com.example.bank', 'Bank'], ['com.example.game', 'Game'],
  ['com.google.android.gms', 'Google Play services'], ['com.android.vending', 'Google Play Store'],
  ['io.github.vvb2060.keyattestation', 'Key Attestation'], ['com.example.wallet', 'Wallet'], ['com.example.chat', 'Chat'],
];
const colors = ['#14b8a6', '#3b82f6', '#f97316', '#ef4444', '#f59e0b', '#8b5cf6', '#22c55e', '#ec4899'];
const kv = (o, pre) => Object.entries(o).map(([k, v]) => (pre || '') + k + '=' + v).join('\n') + '\n';

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 412, height: 1100 }, deviceScaleFactor: 2, colorScheme: 'dark' });
  await page.addInitScript(([status, lkm, apps, colors]) => {
    const list = apps.map(([p], i) => `${p}|user|0|${1700000000 - i}|0`).join('\n') + '\n';
    window.ksu = {
      exec(cmd, opts, cb) {
        let o = '';
        if (/rkpvb_lkm\.sh"? status/.test(cmd)) o = lkm;
        else if (cmd.indexOf('--status') >= 0) o = status;
        else if (cmd.indexOf('--list-apps') >= 0) o = list;
        else if (cmd.indexOf('@@VB') >= 0) o = '@@CAM\n@@PROT\n@@VB\ncom.example.bank\ncom.example.wallet\n';
        setTimeout(() => { if (window[cb]) window[cb](0, o, ''); }, 5);
      },
      getPackagesInfo(json) { return JSON.stringify(JSON.parse(json).map((p) => ({ packageName: p, appLabel: (apps.find((a) => a[0] === p) || [p, ''])[1] }))); },
    };
    // the manager's icons: a coloured tile with a dot, as in the earlier screenshots
    const tile = (c) => 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="80" height="80"><rect width="80" height="80" fill="${c}"/><circle cx="40" cy="40" r="15" fill="#ffffff" opacity=".9"/></svg>`);
    new MutationObserver((ms) => ms.forEach((m) => m.addedNodes.forEach((n) => {
      if (!n.querySelectorAll) return;
      n.querySelectorAll('img[data-pkg]').forEach((img) => {
        const i = apps.findIndex((a) => a[0] === img.dataset.pkg);
        if (i > 0) img.src = tile(colors[(i - 1) % colors.length]); else img.removeAttribute('src');
      });
    }))).observe(document, { childList: true, subtree: true });
  }, [kv(status), kv(lkm, 'RKPVB_'), apps, colors]);
  await page.goto('file://' + path.resolve(pagePath));
  await page.waitForTimeout(1200);
  const g = (sel) => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, ' ').trim()).catch(() => '?');
  console.log('banner:', await g('#statusTitle'), '| mode:', await g('#modeVal'), '| zygisk:', await g('#zygiskVal'), '| vb:', await g('#kbVb'));
  await page.screenshot({ path: path.join(outDir, 'home.png') });
  await page.evaluate(() => document.querySelector('[data-tab="apps"]').click());
  await page.waitForTimeout(1200);
  await page.evaluate(() => { const w = document.getElementById('appsWarn'); if (w) w.style.display = 'none';
    const s = document.getElementById('appCountText'); window.scrollTo(0, s.getBoundingClientRect().top + window.scrollY - 330); });
  await page.waitForTimeout(400);
  console.log('apps:', await g('#appCountText'));
  await page.screenshot({ path: path.join(outDir, 'apps.png') });
  await browser.close();
})();
