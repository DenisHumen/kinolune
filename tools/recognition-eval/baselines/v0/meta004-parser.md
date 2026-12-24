# Отчёт распознавания: `parser+search`

Корпус: dev.jsonl, test.jsonl, train.jsonl · кейсов 2035 · файлов 5631 · порог авто 0.5

## Итог

| Группа | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| всё | 5138 | 4784 | 93.62 % | 91.72 % | 85.87 % | 5.85 % (280) | 0.0943 | 0.00 % | 8.28 % |

## По категориям

| Категория | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 574 | 574 | 94.60 % | 100.00 % | 94.60 % | 5.40 % (31) | 0.1205 | 0.00 % | 0.00 % |
| A2 | 979 | 979 | 98.95 % | 97.24 % | 96.22 % | 1.02 % (10) | 0.1895 | 0.00 % | 2.76 % |
| A3 | 419 | 419 | 97.61 % | 100.00 % | 97.61 % | 2.39 % (10) | 0.1395 | 0.00 % | 0.00 % |
| A4 | 541 | 532 | 88.10 % | 71.05 % | 62.59 % | 8.46 % (45) | 0.1054 | 0.00 % | 28.95 % |
| A5 | 335 | 320 | 93.86 % | 86.56 % | 81.25 % | 5.31 % (17) | 0.1117 | 0.00 % | 13.44 % |
| A6 | 3140 | 2871 | 93.39 % | 92.16 % | 86.07 % | 6.10 % (175) | 0.1046 | 0.00 % | 7.84 % |
| A7 | 942 | 787 | 93.49 % | 87.80 % | 82.08 % | 5.72 % (45) | 0.0622 | 0.00 % | 12.20 % |
| A8 | 221 | 221 | 63.38 % | 96.38 % | 61.09 % | 35.29 % (78) | 0.2207 | 0.00 % | 3.62 % |
| A9 | 262 | 262 | 94.55 % | 98.09 % | 92.75 % | 5.34 % (14) | 0.1434 | 0.00 % | 1.91 % |
| A10 | 751 | 679 | 87.08 % | 75.26 % | 65.54 % | 9.72 % (66) | 0.0876 | 0.00 % | 24.74 % |
| A11 | 302 | 302 | 100.00 % | 100.00 % | 100.00 % | 0.00 % (0) | 0.1500 | 0.00 % | 0.00 % |
| A12 | 115 | 115 | 95.54 % | 97.39 % | 93.04 % | 4.35 % (5) | 0.0527 | 0.00 % | 2.61 % |
| A13 | 269 | 232 | 100.00 % | 95.69 % | 95.69 % | 0.00 % (0) | 0.0500 | 0.00 % | 4.31 % |
| A14 | 1169 | 1013 | 99.38 % | 95.56 % | 94.97 % | 0.59 % (6) | 0.1586 | 0.00 % | 4.44 % |
| A15 | 720 | 532 | 93.92 % | 98.87 % | 92.86 % | 6.02 % (32) | 0.0563 | 0.00 % | 1.13 % |
| A16 | 744 | 743 | 100.00 % | 99.60 % | 99.60 % | 0.00 % (0) | 0.2091 | 0.00 % | 0.40 % |
| A17 | 669 | 577 | 96.27 % | 92.89 % | 89.43 % | 3.47 % (20) | 0.0634 | 0.00 % | 7.11 % |

## По типам

| Тип | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| anime | 2854 | 2854 | 92.33 % | 90.43 % | 83.50 % | 6.94 % (198) | 0.1183 | 0.00 % | 9.57 % |
| movie | 1143 | 1143 | 94.96 % | 91.95 % | 87.31 % | 4.64 % (53) | 0.0705 | 0.00 % | 8.05 % |
| show | 787 | 787 | 96.16 % | 96.06 % | 92.38 % | 3.68 % (29) | 0.1180 | 0.00 % | 3.94 % |

## Эпизоды по схемам нумерации

| Схема | Размечено | Авто | Верно | Точность | Полнота |
|---|---:|---:|---:|---:|---:|
| anidb | 2341 | 2182 | 785 | 35.98 % | 33.53 % |
| tmdb | 2032 | 1979 | 922 | 46.59 % | 45.37 % |
| tvdb_absolute | 1882 | 1821 | 1094 | 60.08 % | 58.13 % |

## Парсинг имён по полям

| Поле | Размечено | Верно | Точность |
|---|---:|---:|---:|
| absolute | 574 | 175 | 30.49 % |
| crc32 | 1298 | 1298 | 100.00 % |
| episodes | 2252 | 2173 | 96.49 % |
| number | 2826 | 2820 | 99.79 % |
| part | 232 | 232 | 100.00 % |
| release_group | 2558 | 2558 | 100.00 % |
| season | 893 | 893 | 100.00 % |
| title | 4482 | 4479 | 99.93 % |
| version | 23 | 23 | 100.00 % |
| year | 1092 | 1091 | 99.91 % |

## Парсинг имён по категориям

| Категория | строго | номер без схемы | absolute | crc32 | episodes | number | part | release_group | season | title | version | year |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 79.22 % | 100.00 % | 30.49 % | 100.00 % | — | 100.00 % | — | 100.00 % | — | 100.00 % | — | — |
| A2 | 92.46 % | 100.00 % | 26.84 % | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | — | — |
| A3 | 81.94 % | 100.00 % | 26.84 % | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | — | — |
| A4 | 98.82 % | 100.00 % | — | 100.00 % | 94.84 % | 100.00 % | — | 100.00 % | — | 100.00 % | 100.00 % | — |
| A5 | 99.09 % | 100.00 % | — | 100.00 % | 96.48 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % |
| A6 | 96.25 % | 100.00 % | 32.41 % | 100.00 % | 95.69 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % |
| A7 | 99.20 % | 99.95 % | — | 100.00 % | 96.08 % | 100.00 % | — | 100.00 % | 100.00 % | 99.87 % | — | 100.00 % |
| A8 | 99.57 % | 100.00 % | — | — | 98.23 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % |
| A9 | 98.43 % | 99.33 % | — | 100.00 % | 94.66 % | 97.71 % | — | 100.00 % | 100.00 % | 100.00 % | — | — |
| A10 | 98.37 % | 100.00 % | — | 100.00 % | 88.41 % | 100.00 % | — | 100.00 % | — | 100.00 % | — | 100.00 % |
| A11 | 100.00 % | 100.00 % | — | — | — | — | — | 100.00 % | — | 100.00 % | — | — |
| A12 | 99.05 % | 99.05 % | — | — | — | — | — | — | — | 99.13 % | — | 98.95 % |
| A13 | 100.00 % | 100.00 % | — | — | — | — | 100.00 % | 100.00 % | — | 100.00 % | — | 100.00 % |
| A14 | 98.59 % | 99.93 % | 0.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 99.79 % | 100.00 % | 100.00 % |
| A15 | 97.94 % | 100.00 % | 0.00 % | 100.00 % | 87.84 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % |
| A16 | 90.60 % | 100.00 % | 3.21 % | 100.00 % | 100.00 % | 100.00 % | — | 100.00 % | 100.00 % | 100.00 % | 100.00 % | — |
| A17 | 98.64 % | 99.93 % | — | 100.00 % | 86.05 % | 100.00 % | — | 100.00 % | 100.00 % | 99.81 % | — | 100.00 % |

## Калибровка (reliability)

ECE: 0.0943

| Уверенность | Элементов | Средняя уверенность | Доля верных |
|---|---:|---:|---:|
| 0.5–0.6 | 444 | 0.5000 | 0.6419 |
| 0.8–0.9 | 2746 | 0.8500 | 0.9559 |
| 0.9–1.0 | 1198 | 0.9500 | 1.0000 |

## Производительность

- запросов к провайдерам: 5631
- на 1 000 файлов: 1000.0000
- промахов кассеты (replay): 0

## Тихие ошибки (280)

- `v0-a1-bleach-012` `Anime/Bleach/[FFF] Bleach - 329 [720p][Multiple Subtitle][F42B5FFC].mkv` — уверенность 0.8500
- `v0-a1-bleach-012` `Anime/Bleach/[FFF] Bleach - 330 [720p][Multiple Subtitle][8705FB09].mkv` — уверенность 0.8500
- `v0-a1-bleach-012` `Anime/Bleach/[FFF] Bleach - 331 [720p][Multiple Subtitle][316CD857].mkv` — уверенность 0.8500
- `v0-a1-bleach-071` `Anime/Bleach/Bleach - 25 [1080p].mkv` — уверенность 0.8500
- `v0-a1-bleach-071` `Anime/Bleach/Bleach - 26 [1080p].mkv` — уверенность 0.8500
- `v0-a1-bleach-071` `Anime/Bleach/Bleach - 27 [1080p].mkv` — уверенность 0.8500
- `v0-a1-bleach-095` `Anime/Bleach/[sam] Bleach - 169 [WEB 720p HEVC 10bit AAC][E3271C51].mkv` — уверенность 0.8500
- `v0-a1-bleach-095` `Anime/Bleach/[sam] Bleach - 170 [WEB 720p HEVC 10bit AAC][F15080F9].mkv` — уверенность 0.8500
- `v0-a1-bleach-095` `Anime/Bleach/[sam] Bleach - 171 [WEB 720p HEVC 10bit AAC][CD36E589].mkv` — уверенность 0.8500
- `v0-a1-bleach-095` `Anime/Bleach/[sam] Bleach - 172 [WEB 720p HEVC 10bit AAC][113CA19C].mkv` — уверенность 0.8500
- `v0-a1-naruto-038` `Anime/Naruto/Naruto - 157 [720p].mkv` — уверенность 0.5000
- `v0-a1-naruto-038` `Anime/Naruto/Naruto - 158 [720p].mkv` — уверенность 0.5000
- `v0-a1-naruto-038` `Anime/Naruto/Naruto - 159 [720p].mkv` — уверенность 0.5000
- `v0-a1-naruto-038` `Anime/Naruto/Naruto - 160 [720p].mkv` — уверенность 0.5000
- `v0-a1-naruto-046` `Anime/Naruto/[VCB-Studio] Naruto - 145 [1080p].mkv` — уверенность 0.5000
- `v0-a1-naruto-055` `Anime/Naruto/[MTBB] Naruto - 168 [1080p].mkv` — уверенность 0.5000
- `v0-a1-naruto-055` `Anime/Naruto/[MTBB] Naruto - 169 [1080p].mkv` — уверенность 0.5000
- `v0-a1-naruto-056` `Anime/Naruto/Naruto - 39 [1080p].mkv` — уверенность 0.5000
- `v0-a1-naruto-100` `Anime/Naruto/[Underwater] Naruto - 104 [WEB 1080p HEVC 10bit AAC][E0015BFB].mkv` — уверенность 0.5000
- `v0-a1-naruto-106` `Anime/Naruto/[Arid] Naruto - 37 [720p].mkv` — уверенность 0.5000
- `v0-a1-naruto-106` `Anime/Naruto/[Arid] Naruto - 38 [720p].mkv` — уверенность 0.5000
- `v0-a10-10-cloverfield-lane-103` `Movies/10 Cloverfield Lane (2016)/Deleted Scenes/Deleted Scene 5.mkv` — уверенность 0.5000
- `v0-a10-101-dalmatians-048` `Movies/101 Dalmatians (1996)/Deleted Scenes/Deleted Scene 4.mkv` — уверенность 0.5000
- `v0-a10-2046-052` `Movies/2046.2004.480p.DVDRip.DivX-VoMiT/Deleted Scenes/Deleted Scene 1.mkv` — уверенность 0.5000
- `v0-a10-blade-runner-2049-078` `Movies/Blade.Runner.2049.2017.2160p.WEB-DL.AVC-LOL/Deleted Scenes/Deleted Scene 6.mkv` — уверенность 0.5000
- `v0-a10-district-9-055` `Movies/District.9.2009.2160p.BluRay.REMUX.x265-iNTERNAL/Deleted Scenes/Deleted Scene 3.mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-064` `Anime/[VCB-Studio] Dragon Ball Super [BD 1080p]/Extras/[VCB-Studio] Dragon Ball Super - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-111` `Anime/[HorribleSubs] Dragon Ball Z [BD 1080p]/Bonus/[HorribleSubs] Dragon Ball Z - Preview01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-drive-060` `Movies/Drive.2011.1080p.HDTV.HEVC-ION10/Deleted Scenes/Deleted Scene 4.mkv` — уверенность 0.5000
- `v0-a10-halloween-063` `Movies/Halloween (2018)/Deleted Scenes/Deleted Scene 3.mkv` — уверенность 0.5000
- `v0-a10-hellboy-062` `Movies/Hellboy.2019.1080p.WEBRip.x265-RARBG/Deleted Scenes/Deleted Scene 2.mkv` — уверенность 0.5000
- `v0-a10-interstellar-074` `Movies/Interstellar.2014.1080p.BluRay.x264-AMIABLE/Deleted Scenes/Deleted Scene 5.mkv` — уверенность 0.5000
- `v0-a10-john-wick-chapter-4-107` `Movies/John.Wick.Chapter.4.2023.1080p.BluRay.x264-GalaxyRG/Deleted Scenes/Deleted Scene 2.mkv` — уверенность 0.5000
- `v0-a10-nineteen-eighty-four-003` `Movies/Nineteen Eighty-Four (1984)/Deleted Scenes/Deleted Scene 4.mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/SPs/[neoDESU] One Piece - CM02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/Bonus/[ANE] One Piece - PV03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/SPs/[ANE] One Piece - CM01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-point-break-101` `Movies/Point.Break.2015.1080p.WEB-DL.x264-GalaxyRG/Deleted Scenes/Deleted Scene 4.mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Bonus/[SubsPlease] Steins;Gate - Menu02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - CM02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - NCOP03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/[SubsPlease] Steins;Gate - 23 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/Bonus/[Erai-raws] Steins;Gate - NCOP02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/SPs/[Erai-raws] Steins;Gate - PV01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 11 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 12 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 13 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-the-fly-008` `Movies/The Fly (1958)/Deleted Scenes/Deleted Scene 5.mkv` — уверенность 0.5000
- `v0-a10-the-godfather-part-ii-005` `Movies/The Godfather Part II (1974)/Deleted Scenes/Deleted Scene 4.mkv` — уверенность 0.5000
- `v0-a10-the-godfather-part-ii-117` `Movies/The.Godfather.Part.II.1974.480p.TVRip.XviD-aXXo/Deleted Scenes/Deleted Scene 3.mkv` — уверенность 0.5000
- `v0-a10-the-lord-of-the-rings-the-return-of-the-022` `Movies/The.Lord.of.the.Rings.The.Return.of.the.King.2003.720p.WEB-DL.x264-LOL/Deleted Scenes/Deleted Scene 1.mkv` — уверенность 0.5000
- `v0-a10-the-lord-of-the-rings-the-two-towers-002` `Movies/The Lord of the Rings - The Two Towers (2002)/Deleted Scenes/Deleted Scene 1.mkv` — уверенность 0.5000
- `v0-a10-the-prestige-086` `Movies/The Prestige (2006)/Deleted Scenes/Deleted Scene 5.mkv` — уверенность 0.5000
- `v0-a10-the-twelve-chairs-116` `Movies/The Twelve Chairs (1971)/Deleted Scenes/Deleted Scene 6.mkv` — уверенность 0.5000
- `v0-a10-thirteen-days-068` `Movies/Thirteen Days (2000)/Deleted Scenes/Deleted Scene 1.mkv` — уверенность 0.5000
- `v0-a10-we-are-from-the-future-033` `Movies/We Are from the Future (2008)/Deleted Scenes/Deleted Scene 6.mkv` — уверенность 0.5000
- `v0-a12-a-star-is-born-083` `BD/A STAR IS BORN` — уверенность 0.8500
- `v0-a12-back-to-the-future-090` `BD/BACK TO THE FUTURE` — уверенность 0.5000
- `v0-a12-beauty-and-the-beast-109` `Images/BEAUTY_AND_THE_BEAST.iso` — уверенность 0.8500
- `v0-a12-carrie-066` `Images/CARRIE.iso` — уверенность 0.8500
- `v0-a12-the-godfather-051` `BD/THE GODFATHER` — уверенность 0.5000
- `v0-a15-bleach-101` `Anime/Bleach/[Anime Time] Bleach - 261 [720p].mkv` — уверенность 0.8500
- `v0-a15-dump-012` `Video/The.Office.S01E03.2160p.BluRay.HEVC-GECKOS.mkv` — уверенность 0.8500
- `v0-a15-dump-077` `Desktop/new/The.Office.S01E03.2160p.NF.WEBRip.HEVC-GalaxyRG.mkv` — уверенность 0.8500
- `v0-a15-dump-096` `Desktop/new/House.of.Cards.S01E04.1080p.WEB.H.264-ROVERS.mkv` — уверенность 0.8500
- `v0-a15-dump-108` `NAS/incoming/House.S04E15.1080p.HDTV.x264-SiGMA.mkv` — уверенность 0.5000
- `v0-a15-naruto-013` `Anime/Naruto/[MTBB] Naruto - 128 [720p].mkv` — уверенность 0.5000
- `v0-a15-naruto-013` `Anime/Naruto/[MTBB] Naruto - 129 [720p].mkv` — уверенность 0.5000
- `v0-a15-naruto-110` `Anime/Naruto/[Judas] Naruto - 199 [1080p].mkv` — уверенность 0.5000
- `v0-a17-bleach-085` `Anime/Bleach/[sam] Bleach - 245 [1080p].mkv` — уверенность 0.8500
- `v0-a17-bleach-085` `Anime/Bleach/[sam] Bleach - 246 [1080p].mkv` — уверенность 0.8500
- `v0-a17-bleach-085` `Anime/Bleach/[sam] Bleach - 247 [1080p].mkv` — уверенность 0.8500
- `v0-a17-bleach-089` `Anime/Bleach/[Commie] Bleach - 193 [1080p].mkv` — уверенность 0.8500
- `v0-a17-bleach-089` `Anime/Bleach/[Commie] Bleach - 194 [1080p].mkv` — уверенность 0.8500
- `v0-a17-bleach-089` `Anime/Bleach/[Commie] Bleach - 195 [1080p].mkv` — уверенность 0.8500
- `v0-a17-naruto-045` `Anime/Naruto/[Beatrice-Raws] Naruto - 64 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-024` `Anime/Steins;Gate/[Moozzi2] Steins;Gate - 17 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-029` `Anime/Steins;Gate/[sam] Steins;Gate - 07 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-029` `Anime/Steins;Gate/[sam] Steins;Gate - 08 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-048` `Anime/Steins;Gate/[FFF] Steins;Gate - 02 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-048` `Anime/Steins;Gate/[FFF] Steins;Gate - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-104` `Anime/Steins;Gate/[neoDESU] Steins;Gate - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-104` `Anime/Steins;Gate/[neoDESU] Steins;Gate - 04 [1080p].mkv` — уверенность 0.5000
- `v0-a3-bleach-024` `Anime/Bleach/[Beatrice-Raws] Bleach - 388 [1080p].mkv` — уверенность 0.8500
- `v0-a3-bleach-024` `Anime/Bleach/[Beatrice-Raws] Bleach - 389 [1080p].mkv` — уверенность 0.8500
- `v0-a3-bleach-039` `Anime/Bleach/[SubsPlease] Bleach - 382 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-039` `Anime/Bleach/[SubsPlease] Bleach - 383 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-061` `Anime/Bleach/Bleach - 385 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-061` `Anime/Bleach/Bleach - 386 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-061` `Anime/Bleach/Bleach - 387 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-061` `Anime/Bleach/Bleach - 388 [720p].mkv` — уверенность 0.8500
- `v0-a3-bleach-107` `Anime/Bleach/[Judas] Bleach - 389 (720p) [46970E79].mkv` — уверенность 0.8500
- `v0-a3-bleach-107` `Anime/Bleach/[Judas] Bleach - 390 (720p) [391C92BE].mkv` — уверенность 0.8500
- `v0-a4-dragon-ball-super-054` `Anime/[GJM] Dragon Ball Super (BD 1080p)/Extras/[GJM] Dragon Ball Super - NCOP (BD 1080p) [751B02DC].mkv` — уверенность 0.5000
- `v0-a4-fruits-basket-102` `Anime/[Moozzi2] Fruits Basket (BD 1080p)/[Moozzi2] Fruits Basket - 03 (BD 1080p) [628D4A23].mkv` — уверенность 0.8500
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - 50 (BD 1080p) [247BE295].mkv` — уверенность 0.5000
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - NCED2 (BD 1080p) [A8163F7C].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/Extras/[neoDESU] Hellsing - NCOP2 (BD 1080p) [BFAAAFCD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 09 (BD 1080p) [2749C0FD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 10 (BD 1080p) [DCECDBFD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 11 (BD 1080p) [D3DD92EA].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 04 (BD 1080p) [084534B8].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 05 (BD 1080p) [CCA57952].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 06 (BD 1080p) [5E895AED].mkv` — уверенность 0.5000
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/Extras/[ASW] Kino no Tabi - NCED2 (BD 1080p) [1B37C12E].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/Extras/[ASW] Kino no Tabi - NCOP2 (BD 1080p) [BB6AC63C].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 05 (BD 1080p) [4E74D339].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 06 (BD 1080p) [8F926680].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 07 (BD 1080p) [2AED7335].mkv` — уверенность 0.8500
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/Extras/[Anime Time] Naruto - NCED2 (BD 1080p) [8DC18060].mkv` — уверенность 0.5000
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/[Anime Time] Naruto - 145 (BD 1080p) [0C2737D8].mkv` — уверенность 0.5000
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/[Anime Time] Naruto - NCOP (BD 1080p) [48F1AA0A].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/Extras/[Coalgirls] Naruto - NCOP2 (BD 1080p) [F1E22D1D].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/[Coalgirls] Naruto - 46 (BD 1080p) [08E9774D].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/[Coalgirls] Naruto - 47 (BD 1080p) [FDD4AE92].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/Extras/[UTW] Steins;Gate - NCED2 (BD 1080p) [533014FE].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/Extras/[UTW] Steins;Gate - NCOP2 (BD 1080p) [3A89822B].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/[UTW] Steins;Gate - 18 (BD 1080p) [EAD6BDCD].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/[UTW] Steins;Gate - 19 (BD 1080p) [C0BB12BE].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 03 (BD 1080p) [691F2C95].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 04 (BD 1080p) [B6AFF580].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - NCOP2 (BD 1080p) [E33D4DA2].mkv` — уверенность 0.5000
- `v0-a4-violet-evergarden-019` `Anime/[Reinforce] Violet Evergarden (BD 1080p)/Extras/[Reinforce] Violet Evergarden - NCOP (BD 1080p) [54DF875D].mkv` — уверенность 0.5000
- `v0-a5-hunter-x-hunter-083` `Anime/Hunter x Hunter/[VCB-Studio] Охотник х Охотник - 24 (720p) [1E9DDAF7].mkv` — уверенность 0.5000
- `v0-a5-hunter-x-hunter-083` `Anime/Hunter x Hunter/[VCB-Studio] Охотник х Охотник - 25 (720p) [507813BD].mkv` — уверенность 0.5000
- `v0-a5-hunter-x-hunter-083` `Anime/Hunter x Hunter/[VCB-Studio] Охотник х Охотник - 26 (720p) [5560222A].mkv` — уверенность 0.5000
- `v0-a5-hunter-x-hunter-083` `Anime/Hunter x Hunter/[VCB-Studio] Охотник х Охотник - 27 (720p) [1C39718E].mkv` — уверенность 0.5000
- `v0-a5-steins-gate-112` `Anime/Врата Штейна/[SubsPlease] Steins;Gate - 19 [720p].mkv` — уверенность 0.5000
- `v0-a5-steins-gate-112` `Anime/Врата Штейна/[SubsPlease] Steins;Gate - 20 [720p].mkv` — уверенность 0.5000
- `v0-a5-steins-gate-112` `Anime/Врата Штейна/[SubsPlease] Steins;Gate - 21 [720p].mkv` — уверенность 0.5000
- `v0-a5-steins-gate-112` `Anime/Врата Штейна/[SubsPlease] Steins;Gate - 22 [720p].mkv` — уверенность 0.5000
- `v0-a6-hagane-no-renkinjutsushi-113` `Anime/Hagane no Renkinjutsushi/[Kaleido-subs] Hagane no Renkinjutsushi - 45v2 [WEB 1080p HEVC 10bit AAC][C49F3EF6].mkv` — уверенность 0.5000
- `v0-a6-hagane-no-renkinjutsushi-113` `Anime/Hagane no Renkinjutsushi/[Kaleido-subs] Hagane no Renkinjutsushi - 46 [WEB 1080p HEVC 10bit AAC][A53E1681].mkv` — уверенность 0.5000
- `v0-a6-hagane-no-renkinjutsushi-113` `Anime/Hagane no Renkinjutsushi/[Kaleido-subs] Hagane no Renkinjutsushi - 47 [WEB 1080p HEVC 10bit AAC][EE88E043].mkv` — уверенность 0.5000
- `v0-a6-hagane-no-renkinjutsushi-113` `Anime/Hagane no Renkinjutsushi/[Kaleido-subs] Hagane no Renkinjutsushi - 48 [WEB 1080p HEVC 10bit AAC][11AF9769].mkv` — уверенность 0.5000
- `v0-a6-hellsing-051` `Anime/Hellsing/[UTW] Hellsing - 04 (1080p) [77029EEE].mkv` — уверенность 0.5000
- `v0-a6-hellsing-051` `Anime/Hellsing/[UTW] Hellsing - 05 (1080p) [F851B09D].mkv` — уверенность 0.5000
- `v0-a6-hellsing-051` `Anime/Hellsing/[UTW] Hellsing - 06 (1080p) [FAC241DB].mkv` — уверенность 0.5000
- `v0-a6-hellsing-051` `Anime/Hellsing/[UTW] Hellsing - 07 (1080p) [8A904935].mkv` — уверенность 0.5000
- `v0-a6-hellsing-051` `Anime/Hellsing/[UTW] Hellsing - 08 (1080p) [AB8EF365].mkv` — уверенность 0.5000
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 32 [1080p][Multiple Subtitle][2793B71E].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 33 [1080p][Multiple Subtitle][9122AF27].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 34 [1080p][Multiple Subtitle][0D0E6233].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 35 [1080p][Multiple Subtitle][C72A815F].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 36 [1080p][Multiple Subtitle][8004403F].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-080` `Anime/Hunter x Hunter/[Kametsu] Hunter x Hunter - 37 [1080p][Multiple Subtitle][9B5AA409].mkv` — уверенность 0.8500
- `v0-a6-kino-no-tabi-114` `Anime/Kino no Tabi/[UTW] Kino no Tabi - 02 (1080p) [4006EC97].mkv` — уверенность 0.8500
- `v0-a6-kino-no-tabi-114` `Anime/Kino no Tabi/[UTW] Kino no Tabi - 03 (1080p) [EE42E9A2].mkv` — уверенность 0.8500
- `v0-a6-kino-no-tabi-114` `Anime/Kino no Tabi/[UTW] Kino no Tabi - 04 (1080p) [572D9B9D].mkv` — уверенность 0.8500
- `v0-a6-kino-no-tabi-114` `Anime/Kino no Tabi/[UTW] Kino no Tabi - 05 (1080p) [5560FF5C].mkv` — уверенность 0.8500
- `v0-a6-naruto-007` `Anime/Naruto/[Underwater] Naruto - 94 (720p) [A8CB52A3].mkv` — уверенность 0.5000
- `v0-a6-naruto-007` `Anime/Naruto/[Underwater] Naruto - 95 (720p) [E4428AE7].mkv` — уверенность 0.5000
- `v0-a6-naruto-043` `Anime/Naruto/[LoliHouse] Naruto - 04 [1080p][Multiple Subtitle][20B12888].mkv` — уверенность 0.5000
- `v0-a6-naruto-043` `Anime/Naruto/[LoliHouse] Naruto - 05 [1080p][Multiple Subtitle][D04A2024].mkv` — уверенность 0.5000
- `v0-a6-naruto-043` `Anime/Naruto/[LoliHouse] Naruto - 06 [1080p][Multiple Subtitle][FC1B3D41].mkv` — уверенность 0.5000
- `v0-a6-naruto-074` `Anime/Naruto/[Moozzi2] Naruto - 116 (1080p) [E4AF7FEE].mkv` — уверенность 0.5000
- `v0-a6-naruto-074` `Anime/Naruto/[Moozzi2] Naruto - 117 (1080p) [D4477BE5].mkv` — уверенность 0.5000
- `v0-a6-naruto-074` `Anime/Naruto/[Moozzi2] Naruto - 118 (1080p) [A23D4582].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 19v2 (1080p) [1AA97E60].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 20 (1080p) [00DB0624].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 21 (1080p) [CED884BA].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 22 (1080p) [9636B50B].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 23 (1080p) [C8A30DA1].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 24 (1080p) [92252C87].mkv` — уверенность 0.5000
- `v0-a7-dororo-007` `Аниме/Дороро ∕ Dororo [TV] [26 из 26] [RUS(ext), JAP+Sub]/[StudioBand] Dororo [15] [1080p].mkv` — уверенность 0.8500
- `v0-a7-dororo-007` `Аниме/Дороро ∕ Dororo [TV] [26 из 26] [RUS(ext), JAP+Sub]/[StudioBand] Dororo [16] [1080p].mkv` — уверенность 0.8500
- `v0-a7-dororo-007` `Аниме/Дороро ∕ Dororo [TV] [26 из 26] [RUS(ext), JAP+Sub]/[StudioBand] Dororo [17] [1080p].mkv` — уверенность 0.8500
- `v0-a7-fruits-basket-069` `Аниме/Корзинка фруктов/Корзинка фруктов - 6 серия [JAM CLUB].mkv` — уверенность 0.8500
- `v0-a7-fruits-basket-069` `Аниме/Корзинка фруктов/Корзинка фруктов - 7 серия [JAM CLUB].mkv` — уверенность 0.8500
- `v0-a7-hagane-no-renkinjutsushi-050` `Аниме/Стальной алхимик ∕ Hagane no Renkinjutsushi [TV] [51 из 51] [RUS(ext), JAP+Sub]/[AniDUB] Hagane no Renkinjutsushi [34] [1080p].mkv` — уверенность 0.5000
- `v0-a7-hagane-no-renkinjutsushi-050` `Аниме/Стальной алхимик ∕ Hagane no Renkinjutsushi [TV] [51 из 51] [RUS(ext), JAP+Sub]/[AniDUB] Hagane no Renkinjutsushi [35] [1080p].mkv` — уверенность 0.5000
- `v0-a7-hagane-no-renkinjutsushi-050` `Аниме/Стальной алхимик ∕ Hagane no Renkinjutsushi [TV] [51 из 51] [RUS(ext), JAP+Sub]/[AniDUB] Hagane no Renkinjutsushi [36] [1080p].mkv` — уверенность 0.5000
- `v0-a7-hagane-no-renkinjutsushi-050` `Аниме/Стальной алхимик ∕ Hagane no Renkinjutsushi [TV] [51 из 51] [RUS(ext), JAP+Sub]/[AniDUB] Hagane no Renkinjutsushi [37] [1080p].mkv` — уверенность 0.5000
- `v0-a7-house-076` `Сериалы/Доктор Хаус/Сезон 2/House.S02E12.1080p.rus.NewStudio.mkv` — уверенность 0.5000
- `v0-a7-kino-no-tabi-006` `Аниме/Путешествие Кино ∕ Kino no Tabi [TV] [13 из 13] [RUS(ext), JAP+Sub]/[StudioBand] Kino no Tabi [03] [1080p].mkv` — уверенность 0.8500
- `v0-a7-kino-no-tabi-006` `Аниме/Путешествие Кино ∕ Kino no Tabi [TV] [13 из 13] [RUS(ext), JAP+Sub]/[StudioBand] Kino no Tabi [04] [1080p].mkv` — уверенность 0.8500
- `v0-a7-naruto-066` `Anime/Naruto [AnimeVost]/Naruto - 62 [WEBRip 1080p].mkv` — уверенность 0.5000
- `v0-a7-naruto-066` `Anime/Naruto [AnimeVost]/Naruto - 63 [WEBRip 1080p].mkv` — уверенность 0.5000
- `v0-a7-naruto-066` `Anime/Naruto [AnimeVost]/Naruto - 64 [WEBRip 1080p].mkv` — уверенность 0.5000
- `v0-a7-naruto-066` `Anime/Naruto [AnimeVost]/Naruto - 65 [WEBRip 1080p].mkv` — уверенность 0.5000
- `v0-a7-shameless-097` `Сериалы/Бесстыдники/Сезон 11/Shameless.S11E02.1080p.rus.LostFilm.mkv` — уверенность 0.8500
- `v0-a7-shameless-097` `Сериалы/Бесстыдники/Сезон 11/Shameless.S11E04.1080p.rus.LostFilm.mkv` — уверенность 0.8500
- `v0-a7-shameless-097` `Сериалы/Бесстыдники/Сезон 11/Shameless.S11E05.1080p.rus.LostFilm.mkv` — уверенность 0.8500
- `v0-a7-the-office-010` `Сериалы/Офис (Сезон 2, серии 1-6 из 6) [LostFilm]/Офис - 2 сезон 1 серия.mkv` — уверенность 0.8500
- `v0-a7-the-office-010` `Сериалы/Офис (Сезон 2, серии 1-6 из 6) [LostFilm]/Офис - 2 сезон 3 серия.mkv` — уверенность 0.8500
- `v0-a7-the-office-010` `Сериалы/Офис (Сезон 2, серии 1-6 из 6) [LostFilm]/Офис - 2 сезон 4 серия.mkv` — уверенность 0.8500
- `v0-a7-the-office-010` `Сериалы/Офис (Сезон 2, серии 1-6 из 6) [LostFilm]/Офис - 2 сезон 6 серия.mkv` — уверенность 0.8500
- `v0-a8-a-star-is-born-061` `Кино/A Star Is Born.mkv` — уверенность 0.8500
- `v0-a8-air-crew-074` `Кино/Экипаж 480p.mkv` — уверенность 0.8500
- `v0-a8-battlestar-galactica-024` `TV/Battlestar Galactica/Battlestar.Galactica.S01E16.720p.HDTV.x264.mkv` — уверенность 0.8500
- `v0-a8-battlestar-galactica-073` `TV/Battlestar Galactica/Battlestar Galactica - S01E16.mkv` — уверенность 0.8500
- `v0-a8-battlestar-galactica-077` `TV/Battlestar Galactica/Battlestar Galactica 1x16.avi` — уверенность 0.8500
- `v0-a8-battlestar-galactica-119` `TV/Battlestar Galactica/Battlestar.Galactica.S01E21.720p.HDTV.x264.mkv` — уверенность 0.8500
- `v0-a8-beauty-and-the-beast-064` `Кино/Красавица и Чудовище 720p.mkv` — уверенность 0.8500
- `v0-a8-cinderella-116` `Movies/Cinderella/Cinderella.mkv` — уверенность 0.8500
- `v0-a8-crash-059` `Movies/Crash/Crash.mkv` — уверенность 0.8500
- `v0-a8-dune-007` `Кино/Дюна 480p.mkv` — уверенность 0.5000
- `v0-a8-fantastic-four-049` `Movies/Fantastic Four.mkv` — уверенность 0.8500
- `v0-a8-fruits-basket-034` `Anime/Fruits Basket/[Underwater] Fruits Basket - 26 [480p].mkv` — уверенность 0.8500
- `v0-a8-fruits-basket-082` `Anime/Fruits Basket/[Moozzi2] Fruits Basket - 10 [480p].mkv` — уверенность 0.8500
- `v0-a8-fruits-basket-082` `Anime/Fruits Basket/[Moozzi2] Fruits Basket - 11 [480p].mkv` — уверенность 0.8500
- `v0-a8-fruits-basket-082` `Anime/Fruits Basket/[Moozzi2] Fruits Basket - 12 [480p].mkv` — уверенность 0.8500
- `v0-a8-godzilla-022` `Movies/Godzilla/Godzilla.mkv` — уверенность 0.8500
- `v0-a8-hagane-no-renkinjutsushi-014` `Anime/Hagane no Renkinjutsushi/[Commie] Hagane no Renkinjutsushi - 22 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-014` `Anime/Hagane no Renkinjutsushi/[Commie] Hagane no Renkinjutsushi - 23 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-014` `Anime/Hagane no Renkinjutsushi/[Commie] Hagane no Renkinjutsushi - 24 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-014` `Anime/Hagane no Renkinjutsushi/[Commie] Hagane no Renkinjutsushi - 25 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-014` `Anime/Hagane no Renkinjutsushi/[Commie] Hagane no Renkinjutsushi - 26 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-062` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 26 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-062` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 27 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-062` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 28 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-062` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 29 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-087` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 14 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-087` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 15 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-087` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 16 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-120` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 44 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-120` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 45 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-120` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 46 [480p].mkv` — уверенность 0.5000
- `v0-a8-hagane-no-renkinjutsushi-120` `Anime/Hagane no Renkinjutsushi/Hagane no Renkinjutsushi - 47 [480p].mkv` — уверенность 0.5000
- `v0-a8-halloween-010` `Video/Halloween.mkv` — уверенность 0.8500
- `v0-a8-hellboy-108` `Movies/Hellboy/Hellboy.mkv` — уверенность 0.8500
- `v0-a8-hellsing-099` `Anime/Hellsing/[MTBB] Hellsing - 11 [480p].mkv` — уверенность 0.5000
- `v0-a8-hellsing-099` `Anime/Hellsing/[MTBB] Hellsing - 12 [480p].mkv` — уверенность 0.5000
- `v0-a8-hellsing-099` `Anime/Hellsing/[MTBB] Hellsing - 13 [480p].mkv` — уверенность 0.5000
- `v0-a8-hunter-x-hunter-009` `Anime/Hunter x Hunter/Hunter x Hunter - 37 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-009` `Anime/Hunter x Hunter/Hunter x Hunter - 38 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-009` `Anime/Hunter x Hunter/Hunter x Hunter - 39 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-009` `Anime/Hunter x Hunter/Hunter x Hunter - 40 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-013` `Anime/Hunter x Hunter/[DameDesuYo] Hunter x Hunter - 37 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-013` `Anime/Hunter x Hunter/[DameDesuYo] Hunter x Hunter - 38 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-013` `Anime/Hunter x Hunter/[DameDesuYo] Hunter x Hunter - 39 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-114` `Anime/Hunter x Hunter/[Vodes] Hunter x Hunter - 16 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-114` `Anime/Hunter x Hunter/[Vodes] Hunter x Hunter - 17 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-114` `Anime/Hunter x Hunter/[Vodes] Hunter x Hunter - 18 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-114` `Anime/Hunter x Hunter/[Vodes] Hunter x Hunter - 19 [480p].mkv` — уверенность 0.8500
- `v0-a8-hunter-x-hunter-114` `Anime/Hunter x Hunter/[Vodes] Hunter x Hunter - 20 [480p].mkv` — уверенность 0.8500
- `v0-a8-king-kong-081` `Кино/King-Kong.720p.mkv` — уверенность 0.8500
- `v0-a8-little-women-038` `Movies/Little Women/Little Women.mkv` — уверенность 0.8500
- `v0-a8-robocop-083` `Video/RoboCop.720p.WEB-DL.HEVC-YTS.mkv` — уверенность 0.8500
- `v0-a8-robocop-122` `Кино/RoboCop.576p.DVD5.XviD-YTS.mkv` — уверенность 0.8500
- `v0-a8-shameless-018` `TV/Shameless/Shameless.S05E15.720p.HDTV.x264.mkv` — уверенность 0.8500
- `v0-a8-shameless-044` `TV/Shameless/Shameless - S08E17.mkv` — уверенность 0.8500
- `v0-a8-shameless-046` `TV/Shameless/Shameless - S06E16.mkv` — уверенность 0.8500
- `v0-a8-shameless-107` `TV/Shameless/Shameless.S05E13.720p.HDTV.x264.mkv` — уверенность 0.8500
- `v0-a8-shameless-113` `TV/Shameless/Shameless - S05E15.mkv` — уверенность 0.8500
- `v0-a8-shameless-121` `TV/Shameless/Shameless - S08E18.mkv` — уверенность 0.8500
- `v0-a8-solaris-110` `Movies/Solaris/Solaris.mkv` — уверенность 0.8500
- `v0-a8-suspiria-037` `Video/Suspiria.mkv` — уверенность 0.8500
- `v0-a8-suspiria-041` `Кино/Суспирия 480p.mkv` — уверенность 0.8500
- `v0-a8-the-evil-dead-084` `Кино/Зловещие мертвецы 576p.mkv` — уверенность 0.5000
- `v0-a8-the-fly-015` `Movies/The Fly/The Fly.mkv` — уверенность 0.8500
- `v0-a8-the-fly-055` `Кино/Муха 576p.mkv` — уверенность 0.8500
- `v0-a8-the-fly-126` `Кино/The.Fly.480p.DVD5.DivX-W4NK3R.mkv` — уверенность 0.8500
- `v0-a8-the-italian-job-050` `Кино/The.Italian.Job.480p.TVRip.DivX-BLOW.mkv` — уверенность 0.8500
- `v0-a8-the-italian-job-066` `Movies/The Italian Job/The Italian Job.mkv` — уверенность 0.8500
- `v0-a8-the-lion-king-086` `Movies/The Lion King/The Lion King.mkv` — уверенность 0.8500
- `v0-a8-the-mummy-019` `Movies/The Mummy/The Mummy.mkv` — уверенность 0.8500
- `v0-a8-the-mummy-030` `Movies/The.Mummy.480p.SATRip.x264-W4NK3R.mkv` — уверенность 0.8500
- `v0-a8-the-mummy-130` `Кино/Мумия 480p.mkv` — уверенность 0.8500
- `v0-a8-trigun-032` `Anime/Trigun/[Kaleido-subs] Trigun - 13 [480p].mkv` — уверенность 0.5000
- `v0-a8-trigun-032` `Anime/Trigun/[Kaleido-subs] Trigun - 16 [480p].mkv` — уверенность 0.5000
- `v0-a8-trigun-032` `Anime/Trigun/[Kaleido-subs] Trigun - 17 [480p].mkv` — уверенность 0.5000
- `v0-a8-trigun-043` `Anime/Trigun/[Coalgirls] Trigun - 19 [480p].mkv` — уверенность 0.5000
- `v0-a8-trigun-043` `Anime/Trigun/[Coalgirls] Trigun - 22 [480p].mkv` — уверенность 0.5000
- `v0-a8-trigun-123` `Anime/Trigun/[Kaleido-subs] Trigun - 20 [480p].mkv` — уверенность 0.5000
- `v0-a9-battlestar-galactica-037` `Series/Battlestar.Galactica.S01/Battlestar Galactica - S01E09-E10.mkv` — уверенность 0.8500
- `v0-a9-battlestar-galactica-037` `Series/Battlestar.Galactica.S01/Battlestar Galactica - S01E11.mkv` — уверенность 0.8500
- `v0-a9-battlestar-galactica-117` `Series/Battlestar.Galactica.S01/Battlestar Galactica - S01E09-E10.mkv` — уверенность 0.8500
- `v0-a9-battlestar-galactica-117` `Series/Battlestar.Galactica.S01/Battlestar Galactica - S01E11-E12.mkv` — уверенность 0.8500
- `v0-a9-dororo-064` `Anime/Dororo/[Judas] Dororo - 23-24 [WEB 1080p HEVC 10bit AAC][1AB116D3].mkv` — уверенность 0.8500
- `v0-a9-house-097` `Series/House.S02/House - S02E14-E15.mkv` — уверенность 0.5000
- `v0-a9-house-097` `Series/House.S02/House - S02E16.mkv` — уверенность 0.5000
- `v0-a9-house-097` `Series/House.S02/House - S02E17.mkv` — уверенность 0.5000
- `v0-a9-hunter-x-hunter-120` `Anime/Hunter x Hunter/[Anime Time] Hunter x Hunter - 55-56 [720p].mkv` — уверенность 0.8500
- `v0-a9-kino-no-tabi-006` `Anime/Kino no Tabi/[FFF] Kino no Tabi - 03-04 [720p].mkv` — уверенность 0.8500
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 42-43 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 44-45 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 46-47 [1080p].mkv` — уверенность 0.5000
- `v0-a9-steins-gate-063` `Anime/Steins;Gate/[UTW] Steins;Gate - 01-02 (1080p) [752610D1].mkv` — уверенность 0.5000
