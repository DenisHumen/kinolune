# Отчёт распознавания: `guessit+search`

Корпус: dev.jsonl, test.jsonl, train.jsonl · кейсов 2035 · файлов 5631 · порог авто 0.5

## Итог

| Группа | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| всё | 5138 | 4784 | 91.08 % | 91.16 % | 83.03 % | 8.13 % (389) | 0.0938 | 0.00 % | 8.84 % |

## По категориям

| Категория | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 580 | 580 | 94.66 % | 100.00 % | 94.66 % | 5.34 % (31) | 0.1386 | 0.00 % | 0.00 % |
| A2 | 979 | 979 | 98.12 % | 98.06 % | 96.22 % | 1.84 % (18) | 0.1878 | 0.00 % | 1.94 % |
| A3 | 417 | 417 | 97.60 % | 100.00 % | 97.60 % | 2.40 % (10) | 0.1697 | 0.00 % | 0.00 % |
| A4 | 541 | 532 | 66.95 % | 87.03 % | 58.27 % | 28.76 % (153) | 0.1190 | 0.00 % | 12.97 % |
| A5 | 335 | 320 | 96.88 % | 80.00 % | 77.50 % | 2.50 % (8) | 0.1859 | 0.00 % | 20.00 % |
| A6 | 3139 | 2870 | 89.69 % | 93.59 % | 83.94 % | 9.65 % (277) | 0.0888 | 0.00 % | 6.41 % |
| A7 | 942 | 787 | 93.53 % | 82.47 % | 77.13 % | 5.34 % (42) | 0.0938 | 0.00 % | 17.53 % |
| A8 | 221 | 221 | 62.68 % | 94.57 % | 59.28 % | 35.29 % (78) | 0.2167 | 0.00 % | 5.43 % |
| A9 | 262 | 262 | 92.34 % | 99.62 % | 91.98 % | 7.63 % (20) | 0.1165 | 0.00 % | 0.38 % |
| A10 | 751 | 679 | 85.37 % | 86.60 % | 73.93 % | 12.67 % (86) | 0.0573 | 0.00 % | 13.40 % |
| A11 | 302 | 302 | 100.00 % | 70.53 % | 70.53 % | 0.00 % (0) | 0.1500 | 0.00 % | 29.47 % |
| A12 | 115 | 115 | 97.06 % | 88.70 % | 86.09 % | 2.61 % (3) | 0.1083 | 0.00 % | 11.30 % |
| A13 | 269 | 232 | 100.00 % | 95.69 % | 95.69 % | 0.00 % (0) | 0.0885 | 0.00 % | 4.31 % |
| A14 | 1166 | 1010 | 97.96 % | 92.18 % | 90.30 % | 1.88 % (19) | 0.1843 | 0.00 % | 7.82 % |
| A15 | 720 | 532 | 93.43 % | 94.36 % | 88.16 % | 6.20 % (33) | 0.0950 | 0.00 % | 5.64 % |
| A16 | 780 | 779 | 100.00 % | 99.61 % | 99.61 % | 0.00 % (0) | 0.2177 | 0.00 % | 0.39 % |
| A17 | 669 | 577 | 91.43 % | 90.99 % | 83.19 % | 7.80 % (45) | 0.1143 | 0.00 % | 9.01 % |

## По типам

| Тип | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| anime | 2854 | 2854 | 87.49 % | 92.40 % | 80.83 % | 11.56 % (330) | 0.1015 | 0.00 % | 7.60 % |
| movie | 1143 | 1143 | 97.21 % | 94.23 % | 91.60 % | 2.62 % (30) | 0.0996 | 0.00 % | 5.77 % |
| show | 787 | 787 | 95.52 % | 82.21 % | 78.53 % | 3.68 % (29) | 0.1116 | 0.00 % | 17.79 % |

## Эпизоды по схемам нумерации

| Схема | Размечено | Авто | Верно | Точность | Полнота |
|---|---:|---:|---:|---:|---:|
| anidb | 2341 | 2234 | 716 | 32.05 % | 30.59 % |
| tmdb | 2032 | 1928 | 872 | 45.23 % | 42.91 % |
| tvdb_absolute | 1877 | 1797 | 1006 | 55.98 % | 53.60 % |

## Парсинг имён по полям

| Поле | Размечено | Верно | Точность |
|---|---:|---:|---:|
| absolute | 580 | 537 | 92.59 % |
| crc32 | 1299 | 1299 | 100.00 % |
| episodes | 2246 | 983 | 43.77 % |
| number | 2826 | 2691 | 95.22 % |
| part | 232 | 52 | 22.41 % |
| release_group | 2557 | 2541 | 99.37 % |
| season | 893 | 893 | 100.00 % |
| title | 4482 | 3614 | 80.63 % |
| version | 23 | 23 | 100.00 % |
| year | 1092 | 1091 | 99.91 % |

## Парсинг имён по категориям

| Категория | строго | номер без схемы | absolute | crc32 | episodes | number | part | release_group | season | title | version | year |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 94.25 % | 94.66 % | 92.59 % | 100.00 % | — | 93.97 % | — | 100.00 % | — | 88.10 % | — | — |
| A2 | 89.02 % | 93.01 % | 91.39 % | 100.00 % | 77.54 % | 96.63 % | — | 99.85 % | 100.00 % | 78.96 % | — | — |
| A3 | 91.97 % | 93.03 % | 91.39 % | 100.00 % | 73.68 % | 92.57 % | — | 100.00 % | 100.00 % | 83.69 % | — | — |
| A4 | 65.71 % | 86.96 % | — | 100.00 % | 1.09 % | 94.02 % | — | 96.96 % | — | 62.92 % | 100.00 % | — |
| A5 | 63.49 % | 80.50 % | — | 100.00 % | 12.33 % | 78.41 % | — | 100.00 % | 100.00 % | 61.56 % | — | 100.00 % |
| A6 | 82.23 % | 92.93 % | 95.95 % | 100.00 % | 27.95 % | 96.87 % | 3.33 % | 99.37 % | 100.00 % | 82.08 % | 100.00 % | 100.00 % |
| A7 | 82.20 % | 89.98 % | — | 100.00 % | 46.48 % | 87.21 % | — | 100.00 % | 100.00 % | 80.51 % | — | 100.00 % |
| A8 | 77.61 % | 98.04 % | — | — | 16.81 % | 100.00 % | — | 100.00 % | 100.00 % | 95.93 % | — | 100.00 % |
| A9 | 80.54 % | 93.51 % | — | 100.00 % | 50.00 % | 94.27 % | — | 100.00 % | 100.00 % | 83.59 % | — | — |
| A10 | 79.64 % | 92.73 % | — | 100.00 % | 2.44 % | 95.73 % | — | 95.24 % | — | 83.29 % | — | 100.00 % |
| A11 | 75.28 % | 75.28 % | — | — | — | — | — | 100.00 % | — | 70.53 % | — | — |
| A12 | 87.14 % | 87.14 % | — | — | — | — | — | — | — | 77.39 % | — | 98.95 % |
| A13 | 75.61 % | 75.61 % | — | — | — | — | 22.41 % | 100.00 % | — | 91.81 % | — | 100.00 % |
| A14 | 81.85 % | 86.37 % | 0.00 % | 100.00 % | 59.92 % | 80.35 % | 26.67 % | 99.21 % | 100.00 % | 72.90 % | 100.00 % | 100.00 % |
| A15 | 85.81 % | 94.11 % | 100.00 % | 100.00 % | 20.95 % | 100.00 % | — | 100.00 % | 100.00 % | 84.40 % | — | 100.00 % |
| A16 | 89.19 % | 91.37 % | 88.26 % | 100.00 % | 83.57 % | 92.92 % | — | 99.80 % | 100.00 % | 77.02 % | 100.00 % | — |
| A17 | 83.89 % | 92.27 % | — | 100.00 % | 9.30 % | 100.00 % | — | 100.00 % | 100.00 % | 79.96 % | — | 100.00 % |

## Калибровка (reliability)

ECE: 0.0938

| Уверенность | Элементов | Средняя уверенность | Доля верных |
|---|---:|---:|---:|
| 0.5–0.6 | 717 | 0.5000 | 0.7406 |
| 0.8–0.9 | 2573 | 0.8500 | 0.9211 |
| 0.9–1.0 | 1071 | 0.9500 | 1.0000 |

## Производительность

- запросов к провайдерам: 5631
- на 1 000 файлов: 1000.0000
- промахов кассеты (replay): 0

## Тихие ошибки (389)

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
- `v0-a10-bleach-memories-of-nobody-061` `Аниме/Фильмы/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-064` `Anime/[VCB-Studio] Dragon Ball Super [BD 1080p]/Bonus/[VCB-Studio] Dragon Ball Super - NCED03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-064` `Anime/[VCB-Studio] Dragon Ball Super [BD 1080p]/Extras/[VCB-Studio] Dragon Ball Super - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-082` `Anime/[Beatrice-Raws] Dragon Ball Super [BD 1080p]/Bonus/[Beatrice-Raws] Dragon Ball Super - NCED02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-082` `Anime/[Beatrice-Raws] Dragon Ball Super [BD 1080p]/SPs/[Beatrice-Raws] Dragon Ball Super - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-111` `Anime/[HorribleSubs] Dragon Ball Z [BD 1080p]/Bonus/[HorribleSubs] Dragon Ball Z - Preview01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-111` `Anime/[HorribleSubs] Dragon Ball Z [BD 1080p]/SPs/[HorribleSubs] Dragon Ball Z - NCOP01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-111` `Anime/[HorribleSubs] Dragon Ball Z [BD 1080p]/SPs/[HorribleSubs] Dragon Ball Z - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-battle-of-gods-120` `Anime/Movies/Dragon Ball Z - Battle of Gods [1080p]/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-evangelion-2-0-you-can-not-advance-004` `Movies/Anime/Evangelion 2.0 You Can (Not) Advance [1080p].mkv` — уверенность 0.5000
- `v0-a10-evangelion-2-0-you-can-not-advance-004` `Movies/Anime/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-hotaru-no-haka-108` `Anime/Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-karigurashi-no-arrietty-020` `Anime Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-karigurashi-no-arrietty-037` `Anime/Movies/Extras/Trailer 1.mkv` — уверенность 0.5000
- `v0-a10-kaze-tachinu-071` `Аниме/Фильмы/Extras/Trailer 1.mkv` — уверенность 0.5000
- `v0-a10-metropolis-077` `Anime Movies/Metropolis [1080p]/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - NCED03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - NCOP01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - Teaser03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/SPs/[neoDESU] One Piece - CM02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/Bonus/[ANE] One Piece - PV03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/Extras/[ANE] One Piece - NCED02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/SPs/[ANE] One Piece - CM01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/SPs/[ANE] One Piece - Menu01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-ookami-kodomo-no-ame-to-yuki-009` `Movies/Anime/Ookami Kodomo no Ame to Yuki [2160p]/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a10-perfect-blue-050` `Movies/Anime/Extras/Trailer 1.mkv` — уверенность 0.5000
- `v0-a10-sen-to-chihiro-no-kamikakushi-089` `Anime/Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-sennen-joyuu-042` `Аниме/Фильмы/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Bonus/[SubsPlease] Steins;Gate - Menu02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - CM02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - NCOP03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/[SubsPlease] Steins;Gate - 23 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/Bonus/[Erai-raws] Steins;Gate - NCOP02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/SPs/[Erai-raws] Steins;Gate - PV01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 11 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 12 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 13 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-tokyo-godfathers-075` `Movies/Anime/Tokyo Godfathers [2160p]/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a10-vampire-hunter-d-bloodlust-051` `Аниме/Фильмы/Vampire Hunter D - Bloodlust [2160p]/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a12-beauty-and-the-beast-109` `Images/BEAUTY_AND_THE_BEAST.iso` — уверенность 0.8500
- `v0-a12-carrie-066` `Images/CARRIE.iso` — уверенность 0.8500
- `v0-a12-the-lord-of-the-rings-the-fellowship-of-049` `Images/THE_LORD_OF_THE_RINGS_-_THE_FELLOWSHIP_OF_THE_RING.iso` — уверенность 0.5000
- `v0-a14-byousoku-5-centimeter-011` `Anime/Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a15-bleach-101` `Anime/Bleach/[Anime Time] Bleach - 261 [720p].mkv` — уверенность 0.8500
- `v0-a15-dump-012` `Video/The.Office.S01E03.2160p.BluRay.HEVC-GECKOS.mkv` — уверенность 0.8500
- `v0-a15-dump-077` `Desktop/new/The.Office.S01E03.2160p.NF.WEBRip.HEVC-GalaxyRG.mkv` — уверенность 0.8500
- `v0-a15-dump-081` `Downloads/Evangelion 2.0 You Can (Not) Advance [1080p].mkv` — уверенность 0.5000
- `v0-a15-dump-096` `Desktop/new/House.of.Cards.S02E03.1080p.WEB.H.264-ROVERS.mkv` — уверенность 0.8500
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
- `v0-a17-kimitachi-wa-dou-ikiru-ka-067` `Anime/Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a17-mirai-no-mirai-065` `Anime Movies/Mirai no Mirai [2160p]/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a17-naruto-045` `Anime/Naruto/[Beatrice-Raws] Naruto - 64 [1080p].mkv` — уверенность 0.5000
- `v0-a17-omoide-poroporo-079` `Аниме/Фильмы/Omoide Poroporo [2160p]/Extras/Trailer 1.mkv` — уверенность 0.5000
- `v0-a17-sen-to-chihiro-no-kamikakushi-033` `Anime/Movies/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a17-steins-gate-024` `Anime/Steins;Gate/[Moozzi2] Steins;Gate - 17 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-029` `Anime/Steins;Gate/[sam] Steins;Gate - 07 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-029` `Anime/Steins;Gate/[sam] Steins;Gate - 08 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-048` `Anime/Steins;Gate/[FFF] Steins;Gate - 02 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-048` `Anime/Steins;Gate/[FFF] Steins;Gate - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-104` `Anime/Steins;Gate/[neoDESU] Steins;Gate - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a17-steins-gate-104` `Anime/Steins;Gate/[neoDESU] Steins;Gate - 04 [1080p].mkv` — уверенность 0.5000
- `v0-a17-toki-wo-kakeru-shoujo-034` `Аниме/Фильмы/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a17-toki-wo-kakeru-shoujo-037` `Anime/Movies/Extras/Trailer 2.mkv` — уверенность 0.5000
- `v0-a17-tokyo-godfathers-080` `Anime Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a17-tonari-no-totoro-110` `Anime/Movies/Extras/Trailer 3.mkv` — уверенность 0.5000
- `v0-a2-bleach-sennen-kessen-hen-ketsubetsu-tan-047` `Anime/Bleach - Sennen Kessen-hen - Ketsubetsu-tan/[VCB-Studio] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - 10 [720p][Multiple Subtitle][35B12934].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-ketsubetsu-tan-047` `Anime/Bleach - Sennen Kessen-hen - Ketsubetsu-tan/[VCB-Studio] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - 11 [720p][Multiple Subtitle][A5FB60D5].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-ketsubetsu-tan-047` `Anime/Bleach - Sennen Kessen-hen - Ketsubetsu-tan/[VCB-Studio] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - 12 [720p][Multiple Subtitle][2296A116].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-ketsubetsu-tan-047` `Anime/Bleach - Sennen Kessen-hen - Ketsubetsu-tan/[VCB-Studio] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - 13 [720p][Multiple Subtitle][2C2D9DAF].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-soukoku-tan-004` `Anime/Bleach - Sennen Kessen-hen - Soukoku-tan/[neoDESU] Bleach - Sennen Kessen-hen - Soukoku-tan - 02 (720p) [78C51B12].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-soukoku-tan-027` `Anime/Bleach - Sennen Kessen-hen - Soukoku-tan/[MTBB] Bleach - Sennen Kessen-hen - Soukoku-tan - 13 [WEB 1080p HEVC 10bit AAC][DFF533A1].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-soukoku-tan-027` `Anime/Bleach - Sennen Kessen-hen - Soukoku-tan/[MTBB] Bleach - Sennen Kessen-hen - Soukoku-tan - 14 [WEB 1080p HEVC 10bit AAC][7F76D29F].mkv` — уверенность 0.8500
- `v0-a2-bleach-sennen-kessen-hen-soukoku-tan-034` `Anime/Bleach - Sennen Kessen-hen - Soukoku-tan/[Cleo] Bleach - Sennen Kessen-hen - Soukoku-tan - 06 [WEB 1080p HEVC 10bit AAC][97F85456].mkv` — уверенность 0.8500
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
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCED (BD 1080p) [2128205B].mkv` — уверенность 0.5000
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCOP (BD 1080p) [C59111BA].mkv` — уверенность 0.5000
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCOP2 (BD 1080p) [619989F8].mkv` — уверенность 0.5000
- `v0-a4-fairy-tail-ova-009` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 04 (720p) [33B1F140].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-009` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 05 (720p) [707F44E4].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-033` `Anime/Fairy Tail OVA/[GJM] Fairy Tail OVA - 01 [WEB 720p HEVC 10bit AAC][447E41C7].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-033` `Anime/Fairy Tail OVA/[GJM] Fairy Tail OVA - 02 [WEB 720p HEVC 10bit AAC][9B13485E].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-033` `Anime/Fairy Tail OVA/[GJM] Fairy Tail OVA - 03 [WEB 720p HEVC 10bit AAC][80FD21F6].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-068` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 03 (720p) [3F6B097C].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-068` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 04 (720p) [586A7AD0].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-068` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 05 (720p) [44068E22].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-082` `Anime/Fairy Tail OVA/[ANE] Fairy Tail OVA - 01 [WEB 1080p HEVC 10bit AAC][DB7DF362].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-090` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 04 [720p].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-090` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 05 [720p].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-118` `Anime/Fairy Tail OVA/[Moozzi2] Fairy Tail OVA - 04 [WEB 720p HEVC 10bit AAC][FD4CD6CA].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-118` `Anime/Fairy Tail OVA/[Moozzi2] Fairy Tail OVA - 05 [WEB 720p HEVC 10bit AAC][B39862E0].mkv` — уверенность 0.8500
- `v0-a4-fairy-tail-ova-119` `Anime/Fairy Tail OVA/[Doki] Fairy Tail OVA - 01 [1080p][Multiple Subtitle][E3105220].mkv` — уверенность 0.8500
- `v0-a4-fruits-basket-102` `Anime/[Moozzi2] Fruits Basket (BD 1080p)/Extras/[Moozzi2] Fruits Basket - NCOP (BD 1080p) [C313F43C].mkv` — уверенность 0.8500
- `v0-a4-fruits-basket-102` `Anime/[Moozzi2] Fruits Basket (BD 1080p)/[Moozzi2] Fruits Basket - 03 (BD 1080p) [628D4A23].mkv` — уверенность 0.8500
- `v0-a4-fruits-basket-102` `Anime/[Moozzi2] Fruits Basket (BD 1080p)/[Moozzi2] Fruits Basket - NCED (BD 1080p) [39F2A085].mkv` — уверенность 0.8500
- `v0-a4-gintama-the-semi-final-100` `Anime/Gintama - The Semi-Final/[Underwater] Gintama - The Semi-Final - 01 [WEB 1080p HEVC 10bit AAC][F2FDEFC7].mkv` — уверенность 0.8500
- `v0-a4-gintama-the-semi-final-100` `Anime/Gintama - The Semi-Final/[Underwater] Gintama - The Semi-Final - 02 [WEB 1080p HEVC 10bit AAC][6BB81419].mkv` — уверенность 0.8500
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - 50 (BD 1080p) [247BE295].mkv` — уверенность 0.5000
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - NCED (BD 1080p) [FF622DC8].mkv` — уверенность 0.5000
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - NCED2 (BD 1080p) [A8163F7C].mkv` — уверенность 0.5000
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - NCOP (BD 1080p) [F0A271F5].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/Extras/[neoDESU] Hellsing - NCOP2 (BD 1080p) [BFAAAFCD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 09 (BD 1080p) [2749C0FD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 10 (BD 1080p) [DCECDBFD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 11 (BD 1080p) [D3DD92EA].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/Extras/[Doki] Hellsing - NCED (BD 1080p) [5888FFDD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/Extras/[Doki] Hellsing - NCOP (BD 1080p) [230D245F].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 04 (BD 1080p) [084534B8].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 05 (BD 1080p) [CCA57952].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 06 (BD 1080p) [5E895AED].mkv` — уверенность 0.5000
- `v0-a4-hunter-x-hunter-greed-island-015` `Anime/Hunter x Hunter - Greed Island/[Anime Time] Hunter x Hunter - Greed Island - 06 (1080p) [C77AB745].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-015` `Anime/Hunter x Hunter - Greed Island/[Anime Time] Hunter x Hunter - Greed Island - 07 (1080p) [7A42015D].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-015` `Anime/Hunter x Hunter - Greed Island/[Anime Time] Hunter x Hunter - Greed Island - 08 (1080p) [334F848C].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-022` `Anime/Hunter x Hunter - Greed Island/[Beatrice-Raws] Hunter x Hunter - Greed Island - 03 [WEB 1080p HEVC 10bit AAC][07C3944E].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-022` `Anime/Hunter x Hunter - Greed Island/[Beatrice-Raws] Hunter x Hunter - Greed Island - 04 [WEB 1080p HEVC 10bit AAC][09210728].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-036` `Anime/Hunter x Hunter - Greed Island/[Reinforce] Hunter x Hunter - Greed Island - 06 [1080p][Multiple Subtitle][50D7E590].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-036` `Anime/Hunter x Hunter - Greed Island/[Reinforce] Hunter x Hunter - Greed Island - 07 [1080p][Multiple Subtitle][351E03E9].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-036` `Anime/Hunter x Hunter - Greed Island/[Reinforce] Hunter x Hunter - Greed Island - 08 [1080p][Multiple Subtitle][5504FB12].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-050` `Anime/Hunter x Hunter - Greed Island/[UTW] Hunter x Hunter - Greed Island - 02 (720p) [431B825B].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-105` `Anime/Hunter x Hunter - Greed Island/[SubsPlease] Hunter x Hunter - Greed Island - 01 (720p) [F568F6EC].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-greed-island-105` `Anime/Hunter x Hunter - Greed Island/[SubsPlease] Hunter x Hunter - Greed Island - 02 (720p) [01E27A70].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-038` `Anime/Hunter x Hunter OVA/[neoDESU] Hunter x Hunter OVA - 04 [WEB 1080p HEVC 10bit AAC][70CE5133].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-047` `Anime/Hunter x Hunter OVA/Hunter x Hunter OVA - 08 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-051` `Anime/Hunter x Hunter OVA/[GJM] Hunter x Hunter OVA - 04 [WEB 720p HEVC 10bit AAC][5B100EFD].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-051` `Anime/Hunter x Hunter OVA/[GJM] Hunter x Hunter OVA - 05 [WEB 720p HEVC 10bit AAC][0A7E13A5].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 01 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-kidou-senshi-gundam-0080-pocket-no-naka-027` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a4-kidou-senshi-gundam-0080-pocket-no-naka-031` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[SubsPlease] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 05 [1080p].mkv` — уверенность 0.5000
- `v0-a4-kidou-senshi-gundam-0080-pocket-no-naka-055` `Anime/Mobile Suit Gundam 0080 - War in the Pocket/Mobile Suit Gundam 0080 - War in the Pocket - 03 [1080p].mkv` — уверенность 0.5000
- `v0-a4-kidou-senshi-gundam-0080-pocket-no-naka-055` `Anime/Mobile Suit Gundam 0080 - War in the Pocket/Mobile Suit Gundam 0080 - War in the Pocket - 04 [1080p].mkv` — уверенность 0.5000
- `v0-a4-kidou-senshi-gundam-0080-pocket-no-naka-055` `Anime/Mobile Suit Gundam 0080 - War in the Pocket/Mobile Suit Gundam 0080 - War in the Pocket - 05 [1080p].mkv` — уверенность 0.5000
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/Extras/[ASW] Kino no Tabi - NCED2 (BD 1080p) [1B37C12E].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/Extras/[ASW] Kino no Tabi - NCOP2 (BD 1080p) [BB6AC63C].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 05 (BD 1080p) [4E74D339].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 06 (BD 1080p) [8F926680].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 07 (BD 1080p) [2AED7335].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - NCOP (BD 1080p) [6D04859A].mkv` — уверенность 0.8500
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/Extras/[Anime Time] Naruto - NCED2 (BD 1080p) [8DC18060].mkv` — уверенность 0.5000
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/[Anime Time] Naruto - 145 (BD 1080p) [0C2737D8].mkv` — уверенность 0.5000
- `v0-a4-naruto-007` `Anime/[Anime Time] Naruto (BD 1080p)/[Anime Time] Naruto - NCOP (BD 1080p) [48F1AA0A].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/Extras/[Coalgirls] Naruto - NCOP2 (BD 1080p) [F1E22D1D].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/[Coalgirls] Naruto - 46 (BD 1080p) [08E9774D].mkv` — уверенность 0.5000
- `v0-a4-naruto-077` `Anime/[Coalgirls] Naruto (BD 1080p)/[Coalgirls] Naruto - 47 (BD 1080p) [FDD4AE92].mkv` — уверенность 0.5000
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-002` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[GJM] Re Zero kara Hajimeru Isekai Seikatsu OVA - 01 [WEB 1080p HEVC 10bit AAC][C06C9A72].mkv` — уверенность 0.8500
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-002` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[GJM] Re Zero kara Hajimeru Isekai Seikatsu OVA - 02 [WEB 1080p HEVC 10bit AAC][2BD1A624].mkv` — уверенность 0.8500
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-061` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[VCB-Studio] Re Zero kara Hajimeru Isekai Seikatsu OVA - 02 [1080p][Multiple Subtitle][7B921DC4].mkv` — уверенность 0.8500
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-094` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Arid] Re Zero kara Hajimeru Isekai Seikatsu OVA - 01 [1080p][Multiple Subtitle][DDCC4B54].mkv` — уверенность 0.8500
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-094` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Arid] Re Zero kara Hajimeru Isekai Seikatsu OVA - 02 [1080p][Multiple Subtitle][1B664E9C].mkv` — уверенность 0.8500
- `v0-a4-re-zero-kara-hajimeru-isekai-seikatsu-ov-103` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[ANE] Re Zero kara Hajimeru Isekai Seikatsu OVA - 01 (720p) [94C6DEDC].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-001` `Anime/Shingeki no Kyojin OVA/[Arid] Shingeki no Kyojin OVA - 03 [1080p][Multiple Subtitle][7B24A35F].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-066` `Anime/Shingeki no Kyojin OVA/[VCB-Studio] Shingeki no Kyojin OVA - 01 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-066` `Anime/Shingeki no Kyojin OVA/[VCB-Studio] Shingeki no Kyojin OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-066` `Anime/Shingeki no Kyojin OVA/[VCB-Studio] Shingeki no Kyojin OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-070` `Anime/Shingeki no Kyojin OVA/Shingeki no Kyojin OVA - 01 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-070` `Anime/Shingeki no Kyojin OVA/Shingeki no Kyojin OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-070` `Anime/Shingeki no Kyojin OVA/Shingeki no Kyojin OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-075` `Anime/Attack on Titan OVA/Attack on Titan OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-075` `Anime/Attack on Titan OVA/Attack on Titan OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-088` `Anime/Shingeki no Kyojin OVA/[Anime Time] Shingeki no Kyojin OVA - 01 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-088` `Anime/Shingeki no Kyojin OVA/[Anime Time] Shingeki no Kyojin OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-088` `Anime/Shingeki no Kyojin OVA/[Anime Time] Shingeki no Kyojin OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-108` `Anime/Attack on Titan OVA/[Reinforce] Attack on Titan OVA - 01 [720p][Multiple Subtitle][1C667BDD].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-108` `Anime/Attack on Titan OVA/[Reinforce] Attack on Titan OVA - 02 [720p][Multiple Subtitle][22FDDDE7].mkv` — уверенность 0.8500
- `v0-a4-shingeki-no-kyojin-ova-108` `Anime/Attack on Titan OVA/[Reinforce] Attack on Titan OVA - 03 [720p][Multiple Subtitle][CA28C783].mkv` — уверенность 0.8500
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/Extras/[UTW] Steins;Gate - NCED2 (BD 1080p) [533014FE].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/Extras/[UTW] Steins;Gate - NCOP2 (BD 1080p) [3A89822B].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/[UTW] Steins;Gate - 18 (BD 1080p) [EAD6BDCD].mkv` — уверенность 0.5000
- `v0-a4-steins-gate-099` `Anime/[UTW] Steins;Gate (BD 1080p)/[UTW] Steins;Gate - 19 (BD 1080p) [C0BB12BE].mkv` — уверенность 0.5000
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-040` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[Vodes] Tengen Toppa Gurren Lagann - Parallel Works - 03 (1080p) [F28E9B0F].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-040` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[Vodes] Tengen Toppa Gurren Lagann - Parallel Works - 04 (1080p) [F52BC163].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-040` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[Vodes] Tengen Toppa Gurren Lagann - Parallel Works - 05 (1080p) [2C45F3E7].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-040` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[Vodes] Tengen Toppa Gurren Lagann - Parallel Works - 06 (1080p) [88D29896].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-043` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[FFF] Tengen Toppa Gurren Lagann - Parallel Works - 07 [1080p][Multiple Subtitle][33F720DF].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-043` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[FFF] Tengen Toppa Gurren Lagann - Parallel Works - 08 [1080p][Multiple Subtitle][4798EA25].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 05 [720p].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 06 [720p].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 07 [720p].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-074` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/[ANE] Tengen Toppa Gurren Lagann - Parallel Works - 07 [1080p].mkv` — уверенность 0.8500
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 03 (BD 1080p) [691F2C95].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 04 (BD 1080p) [B6AFF580].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - NCOP2 (BD 1080p) [E33D4DA2].mkv` — уверенность 0.5000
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
- `v0-a6-hunter-x-hunter-ova-105` `Anime/Hunter x Hunter OVA/[Moozzi2] Hunter x Hunter OVA - 05 (1080p) [D2519615].mkv` — уверенность 0.8500
- `v0-a6-hunter-x-hunter-ova-105` `Anime/Hunter x Hunter OVA/[Moozzi2] Hunter x Hunter OVA - 06 (1080p) [0B5DFF8E].mkv` — уверенность 0.8500
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 01v2 [1080p][Multiple Subtitle][14F5157B].mkv` — уверенность 0.5000
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 02 [1080p][Multiple Subtitle][86943053].mkv` — уверенность 0.5000
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 03 [1080p][Multiple Subtitle][7CFA0B28].mkv` — уверенность 0.5000
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 04 [1080p][Multiple Subtitle][2C276DE7].mkv` — уверенность 0.5000
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 05 [1080p][Multiple Subtitle][C260C5F2].mkv` — уверенность 0.5000
- `v0-a6-kidou-senshi-gundam-0080-pocket-no-naka-033` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[UTW] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 06 [1080p][Multiple Subtitle][BDDB3986].mkv` — уверенность 0.5000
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
- `v0-a6-re-zero-kara-hajimeru-isekai-seikatsu-ov-017` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Judas] Re Zero kara Hajimeru Isekai Seikatsu OVA - 01 [1080p][Multiple Subtitle][FA3D9A2F].mkv` — уверенность 0.8500
- `v0-a6-re-zero-kara-hajimeru-isekai-seikatsu-ov-017` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Judas] Re Zero kara Hajimeru Isekai Seikatsu OVA - 02 [1080p][Multiple Subtitle][E4C71850].mkv` — уверенность 0.8500
- `v0-a6-re-zero-kara-hajimeru-isekai-seikatsu-ov-116` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Doki] Re Zero kara Hajimeru Isekai Seikatsu OVA - 01v2 (1080p) [73C1E869].mkv` — уверенность 0.8500
- `v0-a6-re-zero-kara-hajimeru-isekai-seikatsu-ov-116` `Anime/Re Zero kara Hajimeru Isekai Seikatsu OVA/[Doki] Re Zero kara Hajimeru Isekai Seikatsu OVA - 02 (1080p) [E24FEB1B].mkv` — уверенность 0.8500
- `v0-a6-shingeki-no-kyojin-ova-038` `Anime/Shingeki no Kyojin OVA/[Vodes] Shingeki no Kyojin OVA - 01v2 (720p) [3AAB4C91].mkv` — уверенность 0.8500
- `v0-a6-shingeki-no-kyojin-ova-038` `Anime/Shingeki no Kyojin OVA/[Vodes] Shingeki no Kyojin OVA - 02 (720p) [8B8B81D8].mkv` — уверенность 0.8500
- `v0-a6-shingeki-no-kyojin-ova-038` `Anime/Shingeki no Kyojin OVA/[Vodes] Shingeki no Kyojin OVA - 03 (720p) [726C1934].mkv` — уверенность 0.8500
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 19v2 (1080p) [1AA97E60].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 20 (1080p) [00DB0624].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 21 (1080p) [CED884BA].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 22 (1080p) [9636B50B].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 23 (1080p) [C8A30DA1].mkv` — уверенность 0.5000
- `v0-a6-trigun-100` `Anime/Trigun/[ANE] Trigun - 24 (1080p) [92252C87].mkv` — уверенность 0.5000
- `v0-a7-fruits-basket-069` `Аниме/Корзинка фруктов/Корзинка фруктов - 6 серия [JAM CLUB].mkv` — уверенность 0.8500
- `v0-a7-fruits-basket-069` `Аниме/Корзинка фруктов/Корзинка фруктов - 7 серия [JAM CLUB].mkv` — уверенность 0.8500
- `v0-a7-house-076` `Сериалы/Доктор Хаус/Сезон 2/House.S02E12.1080p.rus.NewStudio.mkv` — уверенность 0.5000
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
- `v0-a8-king-kong-081` `Кино/King-Kong.720p.mkv` — уверенность 0.5000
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
- `v0-a9-hunter-x-hunter-greed-island-047` `Anime/Hunter x Hunter - Greed Island/[HorribleSubs] Hunter x Hunter - Greed Island - 03-04 [1080p][Multiple Subtitle][E4137DEF].mkv` — уверенность 0.8500
- `v0-a9-hunter-x-hunter-ova-115` `Anime/Hunter x Hunter OVA/[Moozzi2] Hunter x Hunter OVA - 03-04 [720p].mkv` — уверенность 0.8500
- `v0-a9-hunter-x-hunter-ova-115` `Anime/Hunter x Hunter OVA/[Moozzi2] Hunter x Hunter OVA - 05-06 [720p].mkv` — уверенность 0.8500
- `v0-a9-hunter-x-hunter-ova-115` `Anime/Hunter x Hunter OVA/[Moozzi2] Hunter x Hunter OVA - 07-08 [720p].mkv` — уверенность 0.8500
- `v0-a9-kidou-senshi-gundam-0080-pocket-no-naka-014` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[SubsPlease] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 02-03 [1080p].mkv` — уверенность 0.5000
- `v0-a9-kidou-senshi-gundam-0080-pocket-no-naka-014` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[SubsPlease] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 04-05 [1080p].mkv` — уверенность 0.5000
- `v0-a9-kino-no-tabi-006` `Anime/Kino no Tabi/[FFF] Kino no Tabi - 03-04 [720p].mkv` — уверенность 0.8500
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 42-43 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 44-45 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 46-47 [1080p].mkv` — уверенность 0.5000
- `v0-a9-steins-gate-063` `Anime/Steins;Gate/[UTW] Steins;Gate - 01-02 (1080p) [752610D1].mkv` — уверенность 0.5000
