# v0.4.6

### Changes

- [`81f8cc7`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/81f8cc7d7dd6f27d5ee6c895a9f1c58aa9e38cc4) Swap the Diagnostics and Settings tabs
- [`5a60abb`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/5a60abbaa9f458a81eb31daa001c812aebf17a06) Advertise capability level for the OMK WebUI addon
- [`294b246`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/294b246055259c9ac57a86cf39a990df7424b00a) Recapture the real maker at boot, overwrite stale
- [`6532815`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/653281507841cd8431d7f569fc8ed7b9afa3c53f) Keep the saved real maker across a hot keybox switch
- [`7ee3e63`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/7ee3e632827bbb1a4c5112f7cdcdc325829f4c08) Offer a matching keybox when the keybox does not fit
- [`62a1269`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/62a12695de41089222808f772ff3650b40eaa312) Refresh README look and screenshots
- [`52b9324`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/52b9324de2e9bdebe08aaf1be3741831c11f02ba) Avoid the reboot button on hot updates
- [`b441b06`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/b441b0642e37075066fbf246d8dea1f07911c1a3) Show module icon in the manager
- [`d194715`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/d19471513cd2b755c3b61d967633dc6c9b0d2201) Add an app icon
- [`ada30c0`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/ada30c0621c23d35387ebc97ad37f09075f8bc17) Pin hardcoded detectors to the top of the Apps list
- [`42cf156`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/42cf15683ba64f23195b74f972ebf77fa34ce6f9) Add protected system apps and lock detector toggles (#26)
- [`e783135`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/e7831355116b0216dc88e57605baca755a6c8c77) Lock detector toggles and warn before app-list changes
- [`29681f5`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/29681f59115281b08e3cdd9ca517394eefebfe07) Keep attestation verifiers on the real manufacturer
- [`4dd8b70`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/4dd8b70f2521898594951083fcf8124c6fda0347) Hardcode only Duck Detector; comment out the rest
- [`d995d37`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/d995d37874999b43abf06bff04c9e98721ccb613) Add an app-recovery section to the troubleshooting guide
- [`0edd386`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/0edd386f9afe8d67f3f0f423fadd8a07b9ee2b19) Add a marker file to force per-app mode on any phone
- [`c8ab5bc`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/c8ab5bc292ddb22af66a4b5c5be591234f62f97b) Keep manufacturer stock on Samsung too (camera fix, #21)
- [`9db9024`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/9db90244282d481687627088a61b678619a77eb3) Reconnect the OMK WebUI addon as the recommended pair
- [`6a5a2fc`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/6a5a2fc8dd09a2e3e9a16c552aa337d667599923) fix: remove /dev and /data/local/tmp artifacts, skip no-op detector JNI, harden scripts
- [`29ccbb8`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/29ccbb8087e6c627409836edf8f58517e2b66ba9) fix: match *_zygote processes, guard WebUI crash, detect BakaSU & ignore omk_control

...and 11 more commits. [See more](https://github.com/Najip/RKP-Mfr-Auto-Match/compare/v0.4.5...v0.4.6)
