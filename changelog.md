# v0.4.8

### Changes

- [`5ecd464`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/5ecd4641fe77a75a74fbfe10b681d999bf6454cd) Show kernel object options only for the matching kernel
- [`084abb5`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/084abb5ef3f95ac76bfdd2a735ede8ab0890712c) Pick files with the module's own file picker
- [`61920d0`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/61920d0ea80d8b818a0392d693f7bdb16f7d69f1) Choose the KMI or make the object from the boot image
- [`b11aee8`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/b11aee8d3a6d46e91d48f4e8b9e082f3b002a56f) Move the boot state switch to Settings
- [`08d7b8e`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/08d7b8e20f590f229476ddf86d4795bfedaf06be) Drop Duck from the Settings tab wording
- [`2a832af`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/2a832af11b795c877bd7139b45ee361216787365) Open on the kernel patch card from the OMK addon
- [`638a1d0`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/638a1d0a6873ab3d5640b7a334f45df0c478f8a1) Run slow WebUI jobs in the background
- [`fac4967`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/fac4967724cc470114aa3a92619237f959ec269a) Grey out busy cards with a spinner during slow jobs
- [`674ef02`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/674ef024e57cc2b972c1c14193fff93f891cc8a7) Add a fork builder for non-GKI kernel objects
- [`fdc39e4`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/fdc39e4f53584de52d3e19b481486635105268b5) Add per-app boot-state toggles in the Apps list
- [`0690b30`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/0690b304783afc042305f3494f232161800db1fe) Move the kernel patch controls to Settings
- [`fc6349d`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/fc6349d54f8ce0e7ae62eae7cc07491218317fbd) Show the real and Duck-seen RKP boot state
- [`f15cd0d`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/f15cd0d0b772d85f45a61e2abfdd28188e9a805f) Read Duck's tagged heap pointers in rkpvb
- [`d61b1a5`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/d61b1a50c454dd0ef61056e91da0493e85cff4f2) Log each rkpvb hit and add the kernel patch to the log
- [`6c1a4ad`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/6c1a4ade9aaf2fe4144825441207f432acad9916) Build the 5.10 kernel objects again
- [`0d5c65e`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/0d5c65e298bf7d3e39502d2aeb7c55925abd4b5f) Fix Duck freeze on hot load and load at boot
- [`b5eec68`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/b5eec68d2fc9d601c6bcd0d0b378fc3caca3b5de) Fix no-va: find the 64-bit zygote by pid, not comm
- [`911279a`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/911279abd9d7cc32389f7fc09334502036d73700) Drop the Zygisk vb_state fallback
- [`bb6772b`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/bb6772bd381f1dd054016b1cdb1eea07c4a3255a) CI: tolerate a stray kernel-header warning on older KMIs
- [`6e15811`](https://github.com/Najip/RKP-Mfr-Auto-Match/commit/6e15811b0606f48140c69c71a699cc999cb4402f) Add WebUI control and docs for the Duck-only boot-state patch

...and 3 more commits. [See more](https://github.com/Najip/RKP-Mfr-Auto-Match/compare/v0.4.7...v0.4.8)
