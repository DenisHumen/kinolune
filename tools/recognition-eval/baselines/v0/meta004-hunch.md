# Отчёт распознавания: `hunch+search`

Корпус: dev.jsonl, test.jsonl, train.jsonl · кейсов 2035 · файлов 5631 · порог авто 0.5

## Итог

| Группа | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| всё | 5138 | 4784 | 90.54 % | 82.63 % | 74.81 % | 7.82 % (374) | 0.0911 | 0.00 % | 17.37 % |

## По категориям

| Категория | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 580 | 580 | 94.66 % | 100.00 % | 94.66 % | 5.34 % (31) | 0.1181 | 0.00 % | 0.00 % |
| A2 | 979 | 979 | 98.97 % | 98.98 % | 97.96 % | 1.02 % (10) | 0.1877 | 0.00 % | 1.02 % |
| A3 | 417 | 417 | 97.60 % | 100.00 % | 97.60 % | 2.40 % (10) | 0.1378 | 0.00 % | 0.00 % |
| A4 | 541 | 532 | 73.78 % | 73.12 % | 53.95 % | 19.17 % (102) | 0.0738 | 0.00 % | 26.88 % |
| A5 | 335 | 320 | 95.93 % | 69.06 % | 66.25 % | 2.81 % (9) | 0.1507 | 0.00 % | 30.94 % |
| A6 | 3139 | 2870 | 91.06 % | 84.56 % | 77.00 % | 7.56 % (217) | 0.1006 | 0.00 % | 15.44 % |
| A7 | 942 | 787 | 93.44 % | 71.66 % | 66.96 % | 4.70 % (37) | 0.0880 | 0.00 % | 28.34 % |
| A8 | 221 | 221 | 62.68 % | 94.57 % | 59.28 % | 35.29 % (78) | 0.2007 | 0.00 % | 5.43 % |
| A9 | 262 | 262 | 93.39 % | 98.09 % | 91.60 % | 6.49 % (17) | 0.1329 | 0.00 % | 1.91 % |
| A10 | 751 | 679 | 82.14 % | 57.73 % | 47.42 % | 10.31 % (70) | 0.0532 | 0.00 % | 42.27 % |
| A11 | 302 | 302 | 100.00 % | 90.07 % | 90.07 % | 0.00 % (0) | 0.1500 | 0.00 % | 9.93 % |
| A12 | 115 | 115 | 91.18 % | 29.57 % | 26.96 % | 2.61 % (3) | 0.0603 | 0.00 % | 70.43 % |
| A13 | 269 | 232 | 63.16 % | 49.14 % | 31.03 % | 18.10 % (42) | 0.2211 | 0.00 % | 50.86 % |
| A14 | 1166 | 1010 | 98.38 % | 85.64 % | 84.26 % | 1.39 % (14) | 0.1759 | 0.00 % | 14.36 % |
| A15 | 720 | 532 | 93.35 % | 93.23 % | 87.03 % | 6.20 % (33) | 0.0748 | 0.00 % | 6.77 % |
| A16 | 780 | 779 | 100.00 % | 97.56 % | 97.56 % | 0.00 % (0) | 0.1979 | 0.00 % | 2.44 % |
| A17 | 669 | 577 | 95.42 % | 83.19 % | 79.38 % | 3.81 % (22) | 0.1260 | 0.00 % | 16.81 % |

## По типам

| Тип | Элементов | Оценено | Precision@auto | Coverage | Recall | Тихие ошибки | ECE | Проверка | Вручную |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| anime | 2854 | 2854 | 90.23 % | 88.96 % | 80.27 % | 8.69 % (248) | 0.1123 | 0.00 % | 11.04 % |
| movie | 1143 | 1143 | 86.96 % | 65.09 % | 56.61 % | 8.49 % (97) | 0.1222 | 0.00 % | 34.91 % |
| show | 787 | 787 | 95.67 % | 85.13 % | 81.45 % | 3.68 % (29) | 0.1149 | 0.00 % | 14.87 % |

## Эпизоды по схемам нумерации

| Схема | Размечено | Авто | Верно | Точность | Полнота |
|---|---:|---:|---:|---:|---:|
| anidb | 2341 | 2226 | 684 | 30.73 % | 29.22 % |
| tmdb | 2032 | 1897 | 808 | 42.59 % | 39.76 % |
| tvdb_absolute | 1877 | 1812 | 1002 | 55.30 % | 53.38 % |

## Парсинг имён по полям

| Поле | Размечено | Верно | Точность |
|---|---:|---:|---:|
| absolute | 580 | 580 | 100.00 % |
| crc32 | 1299 | 1299 | 100.00 % |
| episodes | 2246 | 867 | 38.60 % |
| number | 2826 | 2579 | 91.26 % |
| part | 232 | 52 | 22.41 % |
| release_group | 2557 | 2463 | 96.32 % |
| season | 893 | 832 | 93.17 % |
| title | 4482 | 3676 | 82.02 % |
| version | 23 | 23 | 100.00 % |
| year | 1092 | 680 | 62.27 % |

## Парсинг имён по категориям

| Категория | строго | номер без схемы | absolute | crc32 | episodes | number | part | release_group | season | title | version | year |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A1 | 99.44 % | 99.44 % | 100.00 % | 100.00 % | — | 100.00 % | — | 100.00 % | — | 98.10 % | — | — |
| A2 | 92.11 % | 96.71 % | 100.00 % | 100.00 % | 74.48 % | 100.00 % | — | 99.39 % | 100.00 % | 88.87 % | — | — |
| A3 | 97.54 % | 98.59 % | 100.00 % | 100.00 % | 73.68 % | 100.00 % | — | 99.69 % | 100.00 % | 95.44 % | — | — |
| A4 | 67.95 % | 89.38 % | — | 100.00 % | 0.00 % | 93.75 % | — | 96.03 % | — | 72.25 % | 100.00 % | — |
| A5 | 65.99 % | 84.92 % | — | 100.00 % | 6.17 % | 79.74 % | — | 100.00 % | 50.00 % | 78.12 % | — | 96.77 % |
| A6 | 79.91 % | 90.05 % | 100.00 % | 100.00 % | 26.19 % | 93.74 % | 3.33 % | 96.32 % | 100.00 % | 83.53 % | 100.00 % | 69.67 % |
| A7 | 72.33 % | 81.31 % | — | 100.00 % | 24.28 % | 71.28 % | — | 99.16 % | 62.35 % | 77.69 % | — | 91.93 % |
| A8 | 75.43 % | 95.87 % | — | — | 16.81 % | 100.00 % | — | 100.00 % | 100.00 % | 91.40 % | — | 100.00 % |
| A9 | 69.91 % | 69.91 % | — | 100.00 % | 47.71 % | 47.71 % | — | 48.78 % | 100.00 % | 81.68 % | — | — |
| A10 | 74.17 % | 88.20 % | — | 100.00 % | 0.00 % | 100.00 % | — | 99.37 % | — | 80.90 % | — | 33.33 % |
| A11 | 99.72 % | 99.72 % | — | — | — | — | — | 98.28 % | — | 100.00 % | — | — |
| A12 | 28.10 % | 28.10 % | — | — | — | — | — | — | — | 28.70 % | — | 27.37 % |
| A13 | 32.97 % | 32.97 % | — | — | — | — | 22.41 % | 100.00 % | — | 41.81 % | — | 0.00 % |
| A14 | 80.75 % | 86.65 % | 100.00 % | 100.00 % | 55.99 % | 90.94 % | 26.67 % | 97.03 % | 96.73 % | 77.26 % | 100.00 % | 81.35 % |
| A15 | 86.16 % | 94.46 % | 100.00 % | 100.00 % | 20.95 % | 100.00 % | — | 99.38 % | 100.00 % | 85.90 % | — | 99.71 % |
| A16 | 92.32 % | 94.58 % | 100.00 % | 100.00 % | 83.17 % | 96.99 % | — | 97.99 % | 100.00 % | 85.37 % | 100.00 % | — |
| A17 | 80.24 % | 88.62 % | — | 100.00 % | 9.30 % | 100.00 % | — | 99.36 % | 100.00 % | 76.81 % | — | 91.18 % |

## Калибровка (reliability)

ECE: 0.0911

| Уверенность | Элементов | Средняя уверенность | Доля верных |
|---|---:|---:|---:|
| 0.5–0.6 | 565 | 0.5000 | 0.7257 |
| 0.8–0.9 | 2821 | 0.8500 | 0.9224 |
| 0.9–1.0 | 567 | 0.9500 | 1.0000 |

## Производительность

- запросов к провайдерам: 5631
- на 1 000 файлов: 1000.0000
- промахов кассеты (replay): 0

## Тихие ошибки (374)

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
- `v0-a10-a-star-is-born-054` `Movies/A Star Is Born (1976)/A Star Is Born (1976)-trailer.mkv` — уверенность 0.8500
- `v0-a10-a-star-is-born-054` `Movies/A Star Is Born (1976)/A Star Is Born (1976).mkv` — уверенность 0.8500
- `v0-a10-a-star-is-born-093` `Movies/A Star Is Born (1954)/A Star Is Born (1954).mkv` — уверенность 0.8500
- `v0-a10-carrie-070` `Movies/Carrie (1976)/Carrie (1976)-teaser.mp4` — уверенность 0.8500
- `v0-a10-carrie-070` `Movies/Carrie (1976)/Carrie (1976).mkv` — уверенность 0.8500
- `v0-a10-dragon-ball-super-064` `Anime/[VCB-Studio] Dragon Ball Super [BD 1080p]/Bonus/[VCB-Studio] Dragon Ball Super - NCED03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-super-082` `Anime/[Beatrice-Raws] Dragon Ball Super [BD 1080p]/Bonus/[Beatrice-Raws] Dragon Ball Super - NCED02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-dragon-ball-z-111` `Anime/[HorribleSubs] Dragon Ball Z [BD 1080p]/SPs/[HorribleSubs] Dragon Ball Z - NCOP01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-evangelion-2-0-you-can-not-advance-004` `Movies/Anime/Evangelion 2.0 You Can (Not) Advance [1080p].mkv` — уверенность 0.5000
- `v0-a10-fantastic-four-119` `Movies/Fantastic Four (2005)/Fantastic Four (2005)-trailer.mkv` — уверенность 0.8500
- `v0-a10-fantastic-four-119` `Movies/Fantastic Four (2005)/Fantastic Four (2005).mkv` — уверенность 0.8500
- `v0-a10-godzilla-046` `Movies/Godzilla (1954)/Godzilla (1954)-interview.mkv` — уверенность 0.8500
- `v0-a10-godzilla-046` `Movies/Godzilla (1954)/Godzilla (1954)-teaser.mp4` — уверенность 0.8500
- `v0-a10-godzilla-046` `Movies/Godzilla (1954)/Godzilla (1954)-trailer.mkv` — уверенность 0.8500
- `v0-a10-godzilla-046` `Movies/Godzilla (1954)/Godzilla (1954).mkv` — уверенность 0.8500
- `v0-a10-kill-bill-volume-1-030` `Movies/Kill Bill - Volume 1 (2003)/Kill Bill - Volume 1 (2003)-teaser.mp4` — уверенность 0.5000
- `v0-a10-kill-bill-volume-1-030` `Movies/Kill Bill - Volume 1 (2003)/Kill Bill - Volume 1 (2003)-trailer.mkv` — уверенность 0.5000
- `v0-a10-kill-bill-volume-1-030` `Movies/Kill Bill - Volume 1 (2003)/Kill Bill - Volume 1 (2003).mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - NCED03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-026` `Anime/[neoDESU] One Piece [BD 1080p]/Extras/[neoDESU] One Piece - NCOP01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-one-piece-092` `Anime/[ANE] One Piece [BD 1080p]/Extras/[ANE] One Piece - NCED02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Bonus/[SubsPlease] Steins;Gate - Menu02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - CM02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/Extras/[SubsPlease] Steins;Gate - NCOP03 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-007` `Anime/[SubsPlease] Steins;Gate [BD 1080p]/[SubsPlease] Steins;Gate - 23 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/Bonus/[Erai-raws] Steins;Gate - NCOP02 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/SPs/[Erai-raws] Steins;Gate - PV01 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 11 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 12 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-steins-gate-098` `Anime/[Erai-raws] Steins;Gate [BD 1080p]/[Erai-raws] Steins;Gate - 13 [BD 1080p].mkv` — уверенность 0.5000
- `v0-a10-the-fly-008` `Movies/The Fly (1958)/The Fly (1958)-interview.mkv` — уверенность 0.8500
- `v0-a10-the-fly-008` `Movies/The Fly (1958)/The Fly (1958).mkv` — уверенность 0.8500
- `v0-a10-the-lord-of-the-rings-the-two-towers-002` `Movies/The Lord of the Rings - The Two Towers (2002)/The Lord of the Rings - The Two Towers (2002)-teaser.mp4` — уверенность 0.5000
- `v0-a10-the-lord-of-the-rings-the-two-towers-002` `Movies/The Lord of the Rings - The Two Towers (2002)/The Lord of the Rings - The Two Towers (2002)-trailer.mkv` — уверенность 0.5000
- `v0-a10-the-lord-of-the-rings-the-two-towers-002` `Movies/The Lord of the Rings - The Two Towers (2002)/The Lord of the Rings - The Two Towers (2002).mkv` — уверенность 0.5000
- `v0-a10-total-recall-096` `Movies/Total Recall (1990)/Total Recall (1990)-interview.mkv` — уверенность 0.8500
- `v0-a10-total-recall-096` `Movies/Total Recall (1990)/Total Recall (1990).mkv` — уверенность 0.8500
- `v0-a10-toy-story-3-006` `Movies/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA-interview.mkv` — уверенность 0.5000
- `v0-a10-toy-story-3-006` `Movies/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA-trailer.mkv` — уверенность 0.5000
- `v0-a10-toy-story-3-006` `Movies/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA/Toy.Story.3.2010.720p.WEB-DL.AVC-SiGMA.mkv` — уверенность 0.5000
- `v0-a12-beauty-and-the-beast-109` `Images/BEAUTY_AND_THE_BEAST.iso` — уверенность 0.8500
- `v0-a12-carrie-066` `Images/CARRIE.iso` — уверенность 0.8500
- `v0-a12-the-lord-of-the-rings-the-fellowship-of-049` `Images/THE_LORD_OF_THE_RINGS_-_THE_FELLOWSHIP_OF_THE_RING.iso` — уверенность 0.5000
- `v0-a13-a-star-is-born-027` `Movies/A Star Is Born (1954)/A Star Is Born (1954) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-a-star-is-born-027` `Movies/A Star Is Born (1954)/A Star Is Born (1954) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-back-to-the-future-002` `Movies/Back to the Future (1985)/Back to the Future (1985) - part1.mkv` — уверенность 0.5000
- `v0-a13-back-to-the-future-002` `Movies/Back to the Future (1985)/Back to the Future (1985) - part2.mkv` — уверенность 0.5000
- `v0-a13-beauty-and-the-beast-062` `Movies/Beauty and the Beast (1991)/Beauty and the Beast (1991) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-beauty-and-the-beast-062` `Movies/Beauty and the Beast (1991)/Beauty and the Beast (1991) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-beauty-and-the-beast-078` `Movies/Beauty and the Beast (1991)/Beauty and the Beast (1991) - part1.mkv` — уверенность 0.8500
- `v0-a13-beauty-and-the-beast-078` `Movies/Beauty and the Beast (1991)/Beauty and the Beast (1991) - part2.mkv` — уверенность 0.8500
- `v0-a13-dawn-of-the-dead-092` `Movies/Dawn of the Dead (1978)/Dawn of the Dead (1978) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-dawn-of-the-dead-092` `Movies/Dawn of the Dead (1978)/Dawn of the Dead (1978) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-dawn-of-the-dead-092` `Movies/Dawn of the Dead (1978)/Dawn of the Dead (1978) Disc 3.mkv` — уверенность 0.8500
- `v0-a13-godzilla-079` `Movies/Godzilla (1954)/Godzilla (1954) - part1.mkv` — уверенность 0.8500
- `v0-a13-godzilla-079` `Movies/Godzilla (1954)/Godzilla (1954) - part2.mkv` — уверенность 0.8500
- `v0-a13-halloween-057` `Movies/Halloween (1978)/Halloween (1978) - part1.mkv` — уверенность 0.8500
- `v0-a13-halloween-057` `Movies/Halloween (1978)/Halloween (1978) - part2.mkv` — уверенность 0.8500
- `v0-a13-kill-bill-volume-1-063` `Movies/Kill Bill - Volume 1 (2003)/Kill Bill - Volume 1 (2003) - part1.mkv` — уверенность 0.5000
- `v0-a13-kill-bill-volume-1-063` `Movies/Kill Bill - Volume 1 (2003)/Kill Bill - Volume 1 (2003) - part2.mkv` — уверенность 0.5000
- `v0-a13-ocean-s-eleven-084` `Movies/Ocean's Eleven (1960)/Ocean's Eleven (1960) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-ocean-s-eleven-084` `Movies/Ocean's Eleven (1960)/Ocean's Eleven (1960) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-solaris-082` `Movies/Solaris (1972)/Solaris (1972) - part1.mkv` — уверенность 0.8500
- `v0-a13-solaris-082` `Movies/Solaris (1972)/Solaris (1972) - part2.mkv` — уверенность 0.8500
- `v0-a13-the-fly-081` `Movies/The Fly (1958)/The Fly (1958) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-the-fly-081` `Movies/The Fly (1958)/The Fly (1958) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-the-irony-of-fate-055` `Movies/The Irony of Fate (1975)/The Irony of Fate (1975) Disc 1.mkv` — уверенность 0.5000
- `v0-a13-the-irony-of-fate-055` `Movies/The Irony of Fate (1975)/The Irony of Fate (1975) Disc 2.mkv` — уверенность 0.5000
- `v0-a13-the-irony-of-fate-055` `Movies/The Irony of Fate (1975)/The Irony of Fate (1975) Disc 3.mkv` — уверенность 0.5000
- `v0-a13-the-italian-job-003` `Movies/The Italian Job (1969)/The Italian Job (1969) - part1.mkv` — уверенность 0.8500
- `v0-a13-the-italian-job-003` `Movies/The Italian Job (1969)/The Italian Job (1969) - part2.mkv` — уверенность 0.8500
- `v0-a13-the-magnificent-seven-052` `Movies/The Magnificent Seven (1960)/The Magnificent Seven (1960) - part1.mkv` — уверенность 0.8500
- `v0-a13-the-magnificent-seven-052` `Movies/The Magnificent Seven (1960)/The Magnificent Seven (1960) - part2.mkv` — уверенность 0.8500
- `v0-a13-the-magnificent-seven-083` `Movies/The Magnificent Seven (1960)/The Magnificent Seven (1960) Disc 1.mkv` — уверенность 0.8500
- `v0-a13-the-magnificent-seven-083` `Movies/The Magnificent Seven (1960)/The Magnificent Seven (1960) Disc 2.mkv` — уверенность 0.8500
- `v0-a13-the-magnificent-seven-083` `Movies/The Magnificent Seven (1960)/The Magnificent Seven (1960) Disc 3.mkv` — уверенность 0.8500
- `v0-a13-the-mummy-105` `Movies/The Mummy (1999)/The Mummy (1999) - part1.mkv` — уверенность 0.8500
- `v0-a13-the-mummy-105` `Movies/The Mummy (1999)/The Mummy (1999) - part2.mkv` — уверенность 0.8500
- `v0-a13-the-mummy-105` `Movies/The Mummy (1999)/The Mummy (1999) - part3.mkv` — уверенность 0.8500
- `v0-a13-the-mummy-109` `Movies/The Mummy (1999)/The Mummy (1999) - part1.mkv` — уверенность 0.8500
- `v0-a13-the-mummy-109` `Movies/The Mummy (1999)/The Mummy (1999) - part2.mkv` — уверенность 0.8500
- `v0-a13-total-recall-080` `Movies/Total Recall (1990)/Total Recall (1990) - part1.mkv` — уверенность 0.8500
- `v0-a13-total-recall-080` `Movies/Total Recall (1990)/Total Recall (1990) - part2.mkv` — уверенность 0.8500
- `v0-a13-true-grit-093` `Movies/True Grit (1969)/True Grit (1969) - part1.mkv` — уверенность 0.8500
- `v0-a13-true-grit-093` `Movies/True Grit (1969)/True Grit (1969) - part2.mkv` — уверенность 0.8500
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
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCED (BD 1080p) [2128205B].mkv` — уверенность 0.5000
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCOP (BD 1080p) [C59111BA].mkv` — уверенность 0.5000
- `v0-a4-bleach-037` `Anime/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan (BD 1080p)/Extras/[Kaleido-subs] Bleach - Sennen Kessen-hen - Ketsubetsu-tan - NCOP2 (BD 1080p) [619989F8].mkv` — уверенность 0.5000
- `v0-a4-dragon-ball-super-054` `Anime/[GJM] Dragon Ball Super (BD 1080p)/Extras/[GJM] Dragon Ball Super - NCOP (BD 1080p) [751B02DC].mkv` — уверенность 0.5000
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
- `v0-a4-fruits-basket-102` `Anime/[Moozzi2] Fruits Basket (BD 1080p)/[Moozzi2] Fruits Basket - 03 (BD 1080p) [628D4A23].mkv` — уверенность 0.8500
- `v0-a4-gintama-060` `Anime/[EMBER] Gintama. (2017) (BD 1080p)/[EMBER] Gintama. (2017) - NCED (BD 1080p) [28D4D8C8].mkv` — уверенность 0.5000
- `v0-a4-hagane-no-renkinjutsushi-059` `Anime/[Underwater] Hagane no Renkinjutsushi (BD 1080p)/[Underwater] Hagane no Renkinjutsushi - 50 (BD 1080p) [247BE295].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 09 (BD 1080p) [2749C0FD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 10 (BD 1080p) [DCECDBFD].mkv` — уверенность 0.5000
- `v0-a4-hellsing-084` `Anime/[neoDESU] Hellsing (BD 1080p)/[neoDESU] Hellsing - 11 (BD 1080p) [D3DD92EA].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 04 (BD 1080p) [084534B8].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 05 (BD 1080p) [CCA57952].mkv` — уверенность 0.5000
- `v0-a4-hellsing-111` `Anime/[Doki] Hellsing (BD 1080p)/[Doki] Hellsing - 06 (BD 1080p) [5E895AED].mkv` — уверенность 0.5000
- `v0-a4-hunter-x-hunter-ova-038` `Anime/Hunter x Hunter OVA/[neoDESU] Hunter x Hunter OVA - 04 [WEB 1080p HEVC 10bit AAC][70CE5133].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-047` `Anime/Hunter x Hunter OVA/Hunter x Hunter OVA - 08 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-051` `Anime/Hunter x Hunter OVA/[GJM] Hunter x Hunter OVA - 04 [WEB 720p HEVC 10bit AAC][5B100EFD].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-051` `Anime/Hunter x Hunter OVA/[GJM] Hunter x Hunter OVA - 05 [WEB 720p HEVC 10bit AAC][0A7E13A5].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 01 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 02 [1080p].mkv` — уверенность 0.8500
- `v0-a4-hunter-x-hunter-ova-072` `Anime/Hunter x Hunter OVA/[Kametsu] Hunter x Hunter OVA - 03 [1080p].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 05 (BD 1080p) [4E74D339].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 06 (BD 1080p) [8F926680].mkv` — уверенность 0.8500
- `v0-a4-kino-no-tabi-063` `Anime/[ASW] Kino no Tabi (BD 1080p)/[ASW] Kino no Tabi - 07 (BD 1080p) [2AED7335].mkv` — уверенность 0.8500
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
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 05 [720p].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 06 [720p].mkv` — уверенность 0.8500
- `v0-a4-tengen-toppa-gurren-lagann-parallel-work-046` `Anime/Tengen Toppa Gurren Lagann - Parallel Works/Tengen Toppa Gurren Lagann - Parallel Works - 07 [720p].mkv` — уверенность 0.8500
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 03 (BD 1080p) [691F2C95].mkv` — уверенность 0.5000
- `v0-a4-trigun-008` `Anime/[UTW] Trigun (BD 1080p)/[UTW] Trigun - 04 (BD 1080p) [B6AFF580].mkv` — уверенность 0.5000
- `v0-a4-violet-evergarden-019` `Anime/[Reinforce] Violet Evergarden (BD 1080p)/Extras/[Reinforce] Violet Evergarden - NCOP (BD 1080p) [54DF875D].mkv` — уверенность 0.5000
- `v0-a4-violet-evergarden-019` `Anime/[Reinforce] Violet Evergarden (BD 1080p)/[Reinforce] Violet Evergarden - NCOP2 (BD 1080p) [957F6602].mkv` — уверенность 0.5000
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
- `v0-a7-the-lion-king-043` `Фильмы/Король Лев (1994)/The Lion King (Король Лев) 1994 480p.mkv` — уверенность 0.8500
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
- `v0-a9-hunter-x-hunter-greed-island-047` `Anime/Hunter x Hunter - Greed Island/[HorribleSubs] Hunter x Hunter - Greed Island - 03-04 [1080p][Multiple Subtitle][E4137DEF].mkv` — уверенность 0.8500
- `v0-a9-kidou-senshi-gundam-0080-pocket-no-naka-014` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[SubsPlease] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 02-03 [1080p].mkv` — уверенность 0.5000
- `v0-a9-kidou-senshi-gundam-0080-pocket-no-naka-014` `Anime/Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou/[SubsPlease] Kidou Senshi Gundam 0080 - Pocket no Naka no Sensou - 04-05 [1080p].mkv` — уверенность 0.5000
- `v0-a9-kino-no-tabi-006` `Anime/Kino no Tabi/[FFF] Kino no Tabi - 03-04 [720p].mkv` — уверенность 0.8500
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 42-43 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 44-45 [1080p].mkv` — уверенность 0.5000
- `v0-a9-naruto-091` `Anime/Naruto/[Reinforce] Naruto - 46-47 [1080p].mkv` — уверенность 0.5000
- `v0-a9-steins-gate-063` `Anime/Steins;Gate/[UTW] Steins;Gate - 01-02 (1080p) [752610D1].mkv` — уверенность 0.5000
