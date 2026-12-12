# Changelog

## [0.1.0-alpha.3](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.2...server-v0.1.0-alpha.3) (2026-12-12)


### Исправления · Bug Fixes

* **srv:** pick a library folder anywhere the server can read [BUG-080] ([#704](https://github.com/DenisHumen/kinolune/issues/704)) ([d4f803a](https://github.com/DenisHumen/kinolune/commit/d4f803a0262e7d1047e69068a2f6dcec1a8d6478))
* **twi:** Twitch sign-in waits forever for another device; one sign-in also allows chat [BUG-108] ([#777](https://github.com/DenisHumen/kinolune/issues/777)) ([c0d655b](https://github.com/DenisHumen/kinolune/commit/c0d655b0ec6745783881b0ba2867ba4626e2019f))

## [0.1.0-alpha.2](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.1...server-v0.1.0-alpha.2) (2026-12-04)


### Новое · Features

* **app:** remote access to your server over iroh [SRV-013] ([#660](https://github.com/DenisHumen/kinolune/issues/660)) ([515bcf8](https://github.com/DenisHumen/kinolune/commit/515bcf8b36d259d390b664b18429acd6132abf4d))
* **pkg:** compatibility advice in the app and on the server [PKG-001] ([#623](https://github.com/DenisHumen/kinolune/issues/623)) ([d80968f](https://github.com/DenisHumen/kinolune/commit/d80968fbcf7e2266ec4975eb4deb9c4fe05508b7))
* **srv:** AniDB UDP and trickplay on the server [SRV-024] ([#540](https://github.com/DenisHumen/kinolune/issues/540)) ([fac6aed](https://github.com/DenisHumen/kinolune/commit/fac6aed57ff6f06d135314919ea8cb5ce8e7068a))
* **srv:** hardware transcoding and HDR tone mapping [SRV-009] ([#615](https://github.com/DenisHumen/kinolune/issues/615)) ([364671f](https://github.com/DenisHumen/kinolune/commit/364671fe2263741eeee512ea96d52c0822125f3d))
* **srv:** notice of a new server on the LAN, also with the app closed [SRV-023] ([#501](https://github.com/DenisHumen/kinolune/issues/501)) ([15c7806](https://github.com/DenisHumen/kinolune/commit/15c78061703b4df167b493d27bd038332ead3d03))
* **srv:** one library of several servers in the app [SRV-025] ([#504](https://github.com/DenisHumen/kinolune/issues/504)) ([468190d](https://github.com/DenisHumen/kinolune/commit/468190da7a32315220ac2a878b7cd10c4b6600cc))
* **srv:** optimize for download [SRV-012] ([#503](https://github.com/DenisHumen/kinolune/issues/503)) ([5520f07](https://github.com/DenisHumen/kinolune/commit/5520f07085f44ac58b04c3f9b9e10a7352bf8a72))
* **srv:** remux with stream copy and audio-only transcode [SRV-010] ([#505](https://github.com/DenisHumen/kinolune/issues/505)) ([6713c81](https://github.com/DenisHumen/kinolune/commit/6713c81bbe49280aae8cdc37d1022421fe74223f))
* **srv:** server load tests and security review [SRV-017] ([#537](https://github.com/DenisHumen/kinolune/issues/537)) ([0ae9b7e](https://github.com/DenisHumen/kinolune/commit/0ae9b7e9cd9a4f73405f4db5dbb70262b22ee151))
* **srv:** several equal servers as one library [SRV-022] ([#500](https://github.com/DenisHumen/kinolune/issues/500)) ([53968cb](https://github.com/DenisHumen/kinolune/commit/53968cbb53cf67c524fa3f21e65dcaa498ff14a0))
* **srv:** storage targets, quotas, retention and trash on the server [SRV-015] ([#601](https://github.com/DenisHumen/kinolune/issues/601)) ([b155192](https://github.com/DenisHumen/kinolune/commit/b15519229b3d02f1d01abf6984c0582669c499be))
* **srv:** transcode manager with HLS fMP4 and seek restart [SRV-008] ([#499](https://github.com/DenisHumen/kinolune/issues/499)) ([83da29e](https://github.com/DenisHumen/kinolune/commit/83da29e35fe0b8ed9f713ec21da224c38c82cf1d))
* **srv:** Twitch jobs on the server — sign-in, live monitor, recordings [SRV-016] ([#625](https://github.com/DenisHumen/kinolune/issues/625)) ([efb9598](https://github.com/DenisHumen/kinolune/commit/efb9598b5cf7a96b376939c6e36c7c0078c91d88))
* **sync:** tolerate different clocks on the nodes [SYNC-018] ([#534](https://github.com/DenisHumen/kinolune/issues/534)) ([39bb5eb](https://github.com/DenisHumen/kinolune/commit/39bb5eb26997d4359121a499c9086145cc577067))


### Исправления · Bug Fixes

* **srv:** check the URI authority for the loopback trust [BUG-042] ([#588](https://github.com/DenisHumen/kinolune/issues/588)) ([a8319e9](https://github.com/DenisHumen/kinolune/commit/a8319e95a309b74fb22218df6d191ea745c458e5))
* **srv:** first connection to the own server proves its certificate [BUG-046] ([#545](https://github.com/DenisHumen/kinolune/issues/545)) ([e80ec67](https://github.com/DenisHumen/kinolune/commit/e80ec678a4b4f4e5f211d4f4d852908a84aecb5e))
* **srv:** secrets key outside the data volume [BUG-044] ([#548](https://github.com/DenisHumen/kinolune/issues/548)) ([2211b4e](https://github.com/DenisHumen/kinolune/commit/2211b4e7b3b606a97656b0a747e047405bdc46ab))

## [0.1.0-alpha.1](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.0...server-v0.1.0-alpha.1) (2026-12-01)


### Новое · Features

* **lib:** live upload visible on all devices [LIB-028] ([#434](https://github.com/DenisHumen/kinolune/issues/434)) ([b8b0398](https://github.com/DenisHumen/kinolune/commit/b8b03985b4b3a0165b9a14e4f50d3736296b4057))
* **srv:** direct play with Range and short-lived stream tokens [SRV-007] ([#491](https://github.com/DenisHumen/kinolune/issues/491)) ([984b28f](https://github.com/DenisHumen/kinolune/commit/984b28f37b899dbf529d12ca4108c8983706c949))
* **srv:** job API and live events over WebSocket [SRV-011] ([#493](https://github.com/DenisHumen/kinolune/issues/493)) ([206db4d](https://github.com/DenisHumen/kinolune/commit/206db4d4b47755d5efcedba49c9c36138a2ed9d7))
* **srv:** media API and own-server client in core [SRV-006] ([#484](https://github.com/DenisHumen/kinolune/issues/484)) ([165fd8e](https://github.com/DenisHumen/kinolune/commit/165fd8ee1d4ad3e94ed02898c14d41e441e317cb))
* **srv:** set up the own server from the app: find, owner, folders, scan [SRV-021] ([#495](https://github.com/DenisHumen/kinolune/issues/495)) ([355aedf](https://github.com/DenisHumen/kinolune/commit/355aedf5c45509b146601005b58820fac1b66dd1))
