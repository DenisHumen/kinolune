# Кандидаты из локального индекса названий (META-007)

Корпус: train.jsonl, dev.jsonl. Парсер 0.4.2. Индекс: 38724 записей, 220155 названий. Без внешних запросов.

## Итог

| Срез | Элементов | R@1 | R@3 | R@5 | R@10 | MRR |
|---|---:|---:|---:|---:|---:|---:|
| **все** | 3857 | 77.55 % | 94.76 % | 96.60 % | 99.48 % | 0.8633 |
| split `dev` | 796 | 78.64 % | 97.86 % | 98.12 % | 99.75 % | 0.8791 |
| split `train` | 3061 | 77.26 % | 93.96 % | 96.21 % | 99.41 % | 0.8592 |
| kind `anime` | 2278 | 67.21 % | 91.48 % | 94.25 % | 99.12 % | 0.7962 |
| kind `movie` | 952 | 92.96 % | 99.16 % | 100.00 % | 100.00 % | 0.9614 |
| kind `show` | 627 | 91.71 % | 100.00 % | 100.00 % | 100.00 % | 0.9585 |
| role `extra` | 279 | 86.02 % | 93.55 % | 96.06 % | 96.06 % | 0.9022 |
| role `main` | 3377 | 75.57 % | 94.55 % | 96.45 % | 99.73 % | 0.8523 |
| role `part` | 169 | 98.82 % | 100.00 % | 100.00 % | 100.00 % | 0.9941 |
| role `sample` | 32 | 100.00 % | 100.00 % | 100.00 % | 100.00 % | 1.0000 |

## По категориям

| Категория | Элементов | R@1 | R@3 | R@5 | R@10 | MRR |
|---|---:|---:|---:|---:|---:|---:|
| A1 | 450 | 36.89 % | 74.00 % | 83.78 % | 100.00 % | 0.5757 |
| A2 | 810 | 21.98 % | 78.89 % | 86.42 % | 98.89 % | 0.5097 |
| A3 | 335 | 0.90 % | 63.28 % | 76.72 % | 100.00 % | 0.3430 |
| A4 | 405 | 84.94 % | 97.53 % | 97.53 % | 100.00 % | 0.9159 |
| A5 | 247 | 95.55 % | 100.00 % | 100.00 % | 100.00 % | 0.9777 |
| A6 | 2358 | 76.12 % | 92.83 % | 95.50 % | 99.49 % | 0.8506 |
| A7 | 656 | 93.60 % | 99.54 % | 99.54 % | 99.54 % | 0.9654 |
| A8 | 205 | 68.29 % | 98.54 % | 100.00 % | 100.00 % | 0.8343 |
| A9 | 216 | 92.59 % | 100.00 % | 100.00 % | 100.00 % | 0.9630 |
| A10 | 513 | 91.23 % | 96.49 % | 97.86 % | 97.86 % | 0.9410 |
| A11 | 236 | 92.80 % | 100.00 % | 100.00 % | 100.00 % | 0.9640 |
| A12 | 86 | 95.35 % | 100.00 % | 100.00 % | 100.00 % | 0.9767 |
| A13 | 169 | 98.82 % | 100.00 % | 100.00 % | 100.00 % | 0.9941 |
| A14 | 851 | 89.19 % | 99.65 % | 99.65 % | 99.65 % | 0.9391 |
| A15 | 501 | 94.21 % | 98.40 % | 99.00 % | 100.00 % | 0.9646 |
| A16 | 572 | 25.35 % | 85.49 % | 92.66 % | 100.00 % | 0.5491 |
| A17 | 476 | 96.64 % | 97.69 % | 97.69 % | 97.69 % | 0.9716 |

## Промахи (нет в топ-10): 20

| Кейс | Ожидается | Запрос | Топ-1 | Ранг |
|---|---|---|---|---:|
| `v0-a10-bleach-memories-of-nobody-061` | Bleach Movie 1: Memories of Nobody | Trailer 2 | Uchuu | — |
| `v0-a10-evangelion-2-0-you-can-not-advance-004` | Evangelion Movie 2: Ha | Trailer 3 | Uchuu | — |
| `v0-a10-hotaru-no-haka-108` | Hotaru no Haka | Trailer 3 | Uchuu | — |
| `v0-a10-kaze-tachinu-071` | Kaze Tachinu | Trailer 1 | Uchuu | — |
| `v0-a10-perfect-blue-050` | Perfect Blue | Trailer 1 | Uchuu | — |
| `v0-a10-sennen-joyuu-042` | Sennen Joyuu | Trailer 3 | Uchuu | — |
| `v0-a14-byousoku-5-centimeter-011` | Byousoku 5 Centimeter | Trailer 3 | Uchuu | — |
| `v0-a14-evangelion-3-0-1-0-thrice-upon-a-time-002` | Shin Evangelion Movie:|| | Trailer 3 | Uchuu | — |
| `v0-a17-tonari-no-totoro-110` | Tonari no Totoro | Trailer 3 | Uchuu | — |
| `v0-a2-kimetsu-no-yaiba-hashira-geiko-hen-035` | Kimetsu no Yaiba: Hashira Geiko-hen | Kimetsu no Yaiba | Kimetsu no Yaiba | 12 |
| `v0-a2-kimetsu-no-yaiba-hashira-geiko-hen-035` | Kimetsu no Yaiba: Hashira Geiko-hen | Kimetsu no Yaiba | Kimetsu no Yaiba | 12 |
| `v0-a2-kimetsu-no-yaiba-hashira-geiko-hen-035` | Kimetsu no Yaiba: Hashira Geiko-hen | Kimetsu no Yaiba | Kimetsu no Yaiba | 12 |
| `v0-a2-kimetsu-no-yaiba-hashira-geiko-hen-083` | Kimetsu no Yaiba: Hashira Geiko-hen | Kimetsu no Yaiba | Kimetsu no Yaiba | 12 |
| `v0-a2-kimetsu-no-yaiba-hashira-geiko-hen-083` | Kimetsu no Yaiba: Hashira Geiko-hen | Kimetsu no Yaiba | Kimetsu no Yaiba | 12 |
| `v0-a2-kimetsu-no-yaiba-katanakaji-no-sato-hen-018` | Kimetsu no Yaiba: Katanakaji no Sato-hen | Demon Slayer | Onigiri | 13 |
| `v0-a2-kimetsu-no-yaiba-katanakaji-no-sato-hen-070` | Kimetsu no Yaiba: Katanakaji no Sato-hen | Demon Slayer | Onigiri | 13 |
| `v0-a2-kimetsu-no-yaiba-katanakaji-no-sato-hen-070` | Kimetsu no Yaiba: Katanakaji no Sato-hen | Demon Slayer | Onigiri | 13 |
| `v0-a2-kimetsu-no-yaiba-katanakaji-no-sato-hen-070` | Kimetsu no Yaiba: Katanakaji no Sato-hen | Demon Slayer | Onigiri | 13 |
| `v0-a10-sen-to-chihiro-no-kamikakushi-089` | Sen to Chihiro no Kamikakushi | Trailer 3 | Uchuu | — |
| `v0-a17-sen-to-chihiro-no-kamikakushi-033` | Sen to Chihiro no Kamikakushi | Trailer 2 | Uchuu | — |
