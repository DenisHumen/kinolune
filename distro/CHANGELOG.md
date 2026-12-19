# Changelog

## [0.1.0-alpha.1](https://github.com/DenisHumen/kinolune/compare/distro-v0.1.0-alpha.0...distro-v0.1.0-alpha.1) (2026-12-19)


### Новое · Features

* **dist:** admin rebuilt around an object tree with live status [DIST-040] ([#1052](https://github.com/DenisHumen/kinolune/issues/1052)) ([be3e7cd](https://github.com/DenisHumen/kinolune/commit/be3e7cd97f8c5cff15916f6e79a77f916843ec36))
* **dist:** data pools by goal through the admin, RAID 5 test in QEMU [DIST-015] ([#1039](https://github.com/DenisHumen/kinolune/issues/1039)) ([039d269](https://github.com/DenisHumen/kinolune/commit/039d269237092c251ca8bf50c970786d8c019778))
* **dist:** greenboot health checks of updates, automatic rollback test in CI [DIST-011] ([#1035](https://github.com/DenisHumen/kinolune/issues/1035)) ([6c89f3f](https://github.com/DenisHumen/kinolune/commit/6c89f3ffe7922392eed9a2eb03ef7e1374c54899))
* **dist:** install test in QEMU with Secure Boot, TPM and 3 HDD, in CI [DIST-008] ([#1029](https://github.com/DenisHumen/kinolune/issues/1029)) ([9f65618](https://github.com/DenisHumen/kinolune/commit/9f6561868c7468a0c5a45b29e8a1d82d1a07aeb0))
* **dist:** Kinolune OS admin rewritten, Proxmox-like, Onyx palette [DIST-040] ([#1045](https://github.com/DenisHumen/kinolune/issues/1045)) ([38232f9](https://github.com/DenisHumen/kinolune/commit/38232f9633bb35d99c87f6e020b8b33691088dc8))
* **dist:** maintenance timers and notices, RAID failure test in QEMU [DIST-016] ([#1041](https://github.com/DenisHumen/kinolune/issues/1041)) ([459ec23](https://github.com/DenisHumen/kinolune/commit/459ec23fb7d22a93bcd7af9ea35ef6eb63dcc5b3))
* **dist:** replacing a failed disk of a pool, RAID 5 and RAID 1 in QEMU [DIST-017] ([#1043](https://github.com/DenisHumen/kinolune/issues/1043)) ([e5c7402](https://github.com/DenisHumen/kinolune/commit/e5c7402a61315666e65241715680c6a7cac5b7a6))
* **dist:** staged rollout of OS updates by signed channel manifests [DIST-012] ([#1031](https://github.com/DenisHumen/kinolune/issues/1031)) ([105313e](https://github.com/DenisHumen/kinolune/commit/105313e5bda0177e422e24cf94364d659d3da253))
* **dist:** the real media server and its FFmpeg in Kinolune OS [DIST-019] ([#1021](https://github.com/DenisHumen/kinolune/issues/1021)) ([2e32dda](https://github.com/DenisHumen/kinolune/commit/2e32dda9ed1450923b6155181ba20d3351705c36))
* **dist:** update Kinolune OS from the device's own screen [DIST-036] ([#1044](https://github.com/DenisHumen/kinolune/issues/1044)) ([7bf30ec](https://github.com/DenisHumen/kinolune/commit/7bf30eca7aae4c1fa6dabc3e45f511b58b67f565))
* **dsn:** «Графит и серебро» palette for comparison [DSN-036] ([#761](https://github.com/DenisHumen/kinolune/issues/761)) ([3212980](https://github.com/DenisHumen/kinolune/commit/3212980e47bba37f0edc781b994b206d4556c076))
* **dsn:** logo v2 glass crescent on all app and server icons [DSN-027] ([#513](https://github.com/DenisHumen/kinolune/issues/513)) ([6883056](https://github.com/DenisHumen/kinolune/commit/68830568c535094a8580f158a0a3901d4a6affca))
* **dsn:** Onyx is the default palette everywhere [DSN-036] ([#1049](https://github.com/DenisHumen/kinolune/issues/1049)) ([7a0f773](https://github.com/DenisHumen/kinolune/commit/7a0f773f841e514ec9484246a084383722884b19))
* **dsn:** premium glass and floating update banner [DSN-034] ([#763](https://github.com/DenisHumen/kinolune/issues/763)) ([d1101c9](https://github.com/DenisHumen/kinolune/commit/d1101c98102b4a664d65d4d146c5f5d589244926))
* **dsn:** redesign v2 foundation — palette, background, glass chrome, cards [DSN-030] ([#743](https://github.com/DenisHumen/kinolune/issues/743)) ([ceb9942](https://github.com/DenisHumen/kinolune/commit/ceb99420c748b1e04b3dc2edccad57bd32e11613))
* **dsn:** solid glass fallback in every palette [DSN-022] ([#1056](https://github.com/DenisHumen/kinolune/issues/1056)) ([a697fe2](https://github.com/DenisHumen/kinolune/commit/a697fe2d6eeb34dcebc2a2343402fcd65c76c102))
* **srv:** updates of Kinolune OS from the app [DIST-035] ([#1018](https://github.com/DenisHumen/kinolune/issues/1018)) ([eeb6f8a](https://github.com/DenisHumen/kinolune/commit/eeb6f8a316fd2cc3029df7a23276145d5676f629))


### Исправления · Bug Fixes

* **dist:** alpha-admin no longer treats CGNAT 100.64/10 as home network [BUG-048] ([#543](https://github.com/DenisHumen/kinolune/issues/543)) ([f8a64c7](https://github.com/DenisHumen/kinolune/commit/f8a64c7923af5e104b3dfdb86b06581c2fd7c11b))
* **dist:** build the ISO payload with the media server sources ([#1034](https://github.com/DenisHumen/kinolune/issues/1034)) ([5a7aee5](https://github.com/DenisHumen/kinolune/commit/5a7aee59ed535cb63e17fcadddb5b82b23cafd9a))
* **dist:** copy the updated design tokens into the admin web UI ([#584](https://github.com/DenisHumen/kinolune/issues/584)) ([da89610](https://github.com/DenisHumen/kinolune/commit/da89610409e585c8221935ee5a2540eb2fda50be))
* **dist:** the console shows the admin panel, not the Cockpit hint [BUG-034] ([#708](https://github.com/DenisHumen/kinolune/issues/708)) ([d38581e](https://github.com/DenisHumen/kinolune/commit/d38581e8fc7c0f497f1329bdaae98c2da85276e7))
* **dist:** the installer's first screen in Cyrillic, not Latin [BUG-033] ([#709](https://github.com/DenisHumen/kinolune/issues/709)) ([439ce60](https://github.com/DenisHumen/kinolune/commit/439ce60867cb868a9315e88f95a81d6ab511f7b5))
* **dist:** the live installer reboots without its medium [BUG-032] [BUG-033] ([#1026](https://github.com/DenisHumen/kinolune/issues/1026)) ([19e596b](https://github.com/DenisHumen/kinolune/commit/19e596b3606fc8c10d85fd768e7c6373752e3301))
