# Changelog

## [0.1.0-alpha.5](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.4...server-v0.1.0-alpha.5) (2026-12-29)


### Новое · Features

* **lib:** one file found two ways is one version, the own server first [LIB-034] ([#1428](https://github.com/DenisHumen/kinolune/issues/1428)) ([e5da9c4](https://github.com/DenisHumen/kinolune/commit/e5da9c4e1cc18e30bf91aace0077bbc1cd20da0c))
* **play:** away from home the quality follows the connection by itself [SRV-031] ([#1463](https://github.com/DenisHumen/kinolune/issues/1463)) ([111dfee](https://github.com/DenisHumen/kinolune/commit/111dfee70aa62059e059361083fa7e3ca2f81564))
* **srv:** a new device gets the ready library from the server and asks the providers nothing [SRV-032] ([#1464](https://github.com/DenisHumen/kinolune/issues/1464)) ([674fac7](https://github.com/DenisHumen/kinolune/commit/674fac7158e8127518adfad974c1bc6057f42d78))
* **srv:** films are deleted from the app, the server has a card, the library travels in changes [SRV-030] [SRV-031] [SRV-032] [UI-085] [UI-086] ([#1474](https://github.com/DenisHumen/kinolune/issues/1474)) ([1ca3bc0](https://github.com/DenisHumen/kinolune/commit/1ca3bc017733a9673c2f4c6c8ff0be6daa5f1a22))
* **srv:** the own server on one page, on every device, away from home by default [SRV-029] ([#1439](https://github.com/DenisHumen/kinolune/issues/1439)) ([7d20ca8](https://github.com/DenisHumen/kinolune/commit/7d20ca84836898721e1e7e22bde68aee481929f0))
* **srv:** the server sees the folders of the computer by their real names [SRV-028] [SRV-033] ([#1443](https://github.com/DenisHumen/kinolune/issues/1443)) ([b731491](https://github.com/DenisHumen/kinolune/commit/b731491207bcc260094cc7b187b8953c3f2daa64))
* **sync:** the devices of one person find each other after signing in [SUB-043] ([#1445](https://github.com/DenisHumen/kinolune/issues/1445)) ([c8e2686](https://github.com/DenisHumen/kinolune/commit/c8e268620d948b6f9906309102d800f6fd136ba9))


### Исправления · Bug Fixes

* **lib,srv:** a disk that is not connected does not empty the library, the server says how many watch [BUG-431] [UI-086] ([#1485](https://github.com/DenisHumen/kinolune/issues/1485)) ([d8cdd41](https://github.com/DenisHumen/kinolune/commit/d8cdd41fd6a324060e96c5a83f1515823c5e221d))
* **lib:** a write waits for its turn instead of failing at once [BUG-412] ([#1418](https://github.com/DenisHumen/kinolune/issues/1418)) ([cb3a984](https://github.com/DenisHumen/kinolune/commit/cb3a9845eb5b5b3dc189510f6f2058c7d11077b7))
* **srv:** a power cut no longer signs people out of their server [BUG-425] ([#1444](https://github.com/DenisHumen/kinolune/issues/1444)) ([703438b](https://github.com/DenisHumen/kinolune/commit/703438b6d50eaed96381ed2a53fd2ed3fb5955a3))
* **sync:** a failed journal write and a corrected source leave no old state [BUG-419] [BUG-422] ([#1468](https://github.com/DenisHumen/kinolune/issues/1468)) ([59f3a77](https://github.com/DenisHumen/kinolune/commit/59f3a773b97f2441bec96e665da3bc1c6896fc1d))

## [0.1.0-alpha.4](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.3...server-v0.1.0-alpha.4) (2026-12-26)


### Исправления · Bug Fixes

* **srv:** the server is built with the TMDB key and finds posters [BUG-413] ([#1416](https://github.com/DenisHumen/kinolune/issues/1416)) ([fd85326](https://github.com/DenisHumen/kinolune/commit/fd85326aea411b6f7f94a3f63b3012da8101910e))

## [0.1.0-alpha.3](https://github.com/DenisHumen/kinolune/compare/server-v0.1.0-alpha.2...server-v0.1.0-alpha.3) (2026-12-25)


### Новое · Features

* **dsn:** Onyx is the default palette everywhere [DSN-036] ([#1049](https://github.com/DenisHumen/kinolune/issues/1049)) ([7a0f773](https://github.com/DenisHumen/kinolune/commit/7a0f773f841e514ec9484246a084383722884b19))
* **dsn:** the glass moon is the logo everywhere [DSN-058] ([#1201](https://github.com/DenisHumen/kinolune/issues/1201)) ([ee8722c](https://github.com/DenisHumen/kinolune/commit/ee8722c39d6a5c500e13992f01d4b5aca1192c9b))
* **lib:** repair notice on Apple TV and server, rollbacks keep marks [LIB-030] ([#1051](https://github.com/DenisHumen/kinolune/issues/1051)) ([47aa07b](https://github.com/DenisHumen/kinolune/commit/47aa07b09605fd6a50470a8242e97f2080c4b4c5))
* **meta:** titles nobody knows are translated on the device for the search [META-041] ([#1131](https://github.com/DenisHumen/kinolune/issues/1131)) ([7ce6ceb](https://github.com/DenisHumen/kinolune/commit/7ce6ceb43bf297a71280ea0893f158669487906a))
* **remote:** our relay for Kinolune+ outside the home [SUB-011] ([#926](https://github.com/DenisHumen/kinolune/issues/926)) ([549c912](https://github.com/DenisHumen/kinolune/commit/549c912bbe87344369510b1fe8bdfa9f1342ad80))
* **srv:** one-command server install and web setup wizard [SRV-026] ([#960](https://github.com/DenisHumen/kinolune/issues/960)) ([28ae48c](https://github.com/DenisHumen/kinolune/commit/28ae48c3a0564b7cebbcdd6ca613fe6f5cfe2ae4))
* **srv:** the server's anonymous daily install count [SUB-030] ([#1098](https://github.com/DenisHumen/kinolune/issues/1098)) ([dc614f9](https://github.com/DenisHumen/kinolune/commit/dc614f9da40885e77e79bb41fb195d9cf2d8f799))
* **srv:** Twitch recordings on your own server from the app and the browser [SRV-016] ([#1115](https://github.com/DenisHumen/kinolune/issues/1115)) ([9dcdff7](https://github.com/DenisHumen/kinolune/commit/9dcdff7466847ba3e895636e6025f88bc5457794))
* **srv:** updates of Kinolune OS from the app [DIST-035] ([#1018](https://github.com/DenisHumen/kinolune/issues/1018)) ([eeb6f8a](https://github.com/DenisHumen/kinolune/commit/eeb6f8a316fd2cc3029df7a23276145d5676f629))
* **sync:** app runs no longer grow the version vector [SYNC-024] ([#1132](https://github.com/DenisHumen/kinolune/issues/1132)) ([535138b](https://github.com/DenisHumen/kinolune/commit/535138b1a374ad8020e3fdec6ee3b7e6a112c86a))
* **sync:** random failures of a server cluster, and what they broke [SYNC-020] ([#1133](https://github.com/DenisHumen/kinolune/issues/1133)) ([9329dae](https://github.com/DenisHumen/kinolune/commit/9329dae8c60991fc8b852dea28942317eeaa589c))
* **sync:** servers compact their journals and catch up from the base [SYNC-019] ([#1128](https://github.com/DenisHumen/kinolune/issues/1128)) ([929f9dc](https://github.com/DenisHumen/kinolune/commit/929f9dcc66222eacf9e5f6e3c0b5423344721cc5))
* **sync:** what a rolled back library lost comes back from the family [LIB-030] ([#1001](https://github.com/DenisHumen/kinolune/issues/1001)) ([e5e94ba](https://github.com/DenisHumen/kinolune/commit/e5e94baf54c76f03d4703e3dd11a183c758353fa))
* **sync:** your own server takes part in live sync, progress moves while another device plays [SYNC-023] ([#1179](https://github.com/DenisHumen/kinolune/issues/1179)) ([152382f](https://github.com/DenisHumen/kinolune/commit/152382fb0ed8792071d2a89e590b9b8562915b41))
* **twi:** chat on the phone while the stream plays on the TV [TWI-038] ([#811](https://github.com/DenisHumen/kinolune/issues/811)) ([47969df](https://github.com/DenisHumen/kinolune/commit/47969df220a605bcae07f8f8086d0b4b426936c5))
* **twi:** Twitch chat history is kept, searchable, and encrypted in the cloud [TWI-053] ([#1171](https://github.com/DenisHumen/kinolune/issues/1171)) ([1f0b998](https://github.com/DenisHumen/kinolune/commit/1f0b99877cb65e58ef0e465775cb9998e7cad5ad))
* **ui:** the phone is a remote of the TV, also in the Dynamic Island [UI-050] ([#987](https://github.com/DenisHumen/kinolune/issues/987)) ([c2214dd](https://github.com/DenisHumen/kinolune/commit/c2214dde53a3f0ee2ead6cffff6796eb6dfe1352))


### Исправления · Bug Fixes

* **app:** own server session and 5 more bugs from the Windows run [BUG-196] [BUG-197] [BUG-198] [BUG-199] [BUG-200] [BUG-201] [QA-017] ([#1015](https://github.com/DenisHumen/kinolune/issues/1015)) ([2bcb68a](https://github.com/DenisHumen/kinolune/commit/2bcb68ae5870ab6afb9f6f5c194c436459f2b152))
* **core:** one TLS provider helper, rustls and ureq current [BUG-116] ([#898](https://github.com/DenisHumen/kinolune/issues/898)) ([7082052](https://github.com/DenisHumen/kinolune/commit/708205288de415909e2de8a9cb880dc4d4a50a0c))
* **lib:** extras and later episodes get their duration everywhere [BUG-152] ([#997](https://github.com/DenisHumen/kinolune/issues/997)) ([e64a0d9](https://github.com/DenisHumen/kinolune/commit/e64a0d9b1c4c20811ae718d680fa6a8a2ed1ceb5))
* **net:** say when our relay is used up and until when [BUG-349] ([#1355](https://github.com/DenisHumen/kinolune/issues/1355)) ([9350de2](https://github.com/DenisHumen/kinolune/commit/9350de2fee1f87a365f2e5bb586cb9c050dfe70e))
* **srv:** a library added while scans finish is scanned; macOS tests pass [BUG-089] ([#1027](https://github.com/DenisHumen/kinolune/issues/1027)) ([9bd164f](https://github.com/DenisHumen/kinolune/commit/9bd164f5ba4c9b12f4a5677242fd8008b3638d06))
* **srv:** Matroska cue reader never overflows on hostile offsets [BUG-117] ([#890](https://github.com/DenisHumen/kinolune/issues/890)) ([d9137ab](https://github.com/DenisHumen/kinolune/commit/d9137abc3011d027387bf6cca672d2a6dad0c885))
* **srv:** take the default relay address from pa-endpoints [SUB-011] ([#931](https://github.com/DenisHumen/kinolune/issues/931)) ([046f207](https://github.com/DenisHumen/kinolune/commit/046f20705392badd48ac9ad27d2568277802e397))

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
