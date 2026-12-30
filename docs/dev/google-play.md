<!-- SPDX-License-Identifier: MPL-2.0 -->
# Сборка для Google Play

Одна команда собирает бандл (AAB) варианта `store` с нашим видеодвижком, SMB, оплатой через Google Play и роликом демо, потом сама его проверяет (PKG-027).

```bash
clients/flutter/app/tool/native_libs.sh fetch
python3 tools/demo/clips.py fetch
packaging/app/android/play-bundle.sh <версия> <номер сборки> <папка>
```

Номер сборки каждый раз больше прежнего: Google не примет тот же ещё раз.

Чтобы попробовать сборку без магазина, укажите `BUNDLETOOL=<путь к bundletool-all.jar>` ([выпуски](https://github.com/google/bundletool/releases)). Рядом появится APK из этого же бандла, его ставит `adb install`.

## Что передать через окружение

Всё необязательно: без переменной сборка скажет `no <имя>` и продолжит.

| Переменная | Что без неё |
|---|---|
| `KINOLUNE_REVENUECAT_GOOGLE_KEY` | подписку не купить: экран её не предлагает |
| `KINOLUNE_ACCOUNT_URL`, `KINOLUNE_PLUS_MODE`, `KINOLUNE_PLUS_TOKEN_KEYS` | нет аккаунтов Kinolune и Kinolune+ |
| `KINOLUNE_FCM_API_KEY`, `…_APP_ID`, `…_PROJECT_ID`, `…_SENDER_ID` | нет мгновенных уведомлений через Google |
| `CARGO_PA_TMDB_API_KEY` | полный бандл не собирается: без ключа в приложении не было бы постеров |
| `KINOLUNE_TWITCH_CLIENT_ID`, остальные `CARGO_PA_*` | человек вводит свои ключи Twitch и других служб |
| `PLAY_KEYSTORE_FILE`, `PLAY_KEY_ALIAS`, `PLAY_KEYSTORE_PASSWORD` | подпись отладочная, Google такую сборку не примет |

Где лежат ключи и как их хранить — [secrets.md](secrets.md).

## Что проверяется само

`check-play-bundle.sh`: ядро, видеодвижок и SMB есть для каждой архитектуры; 64-битные библиотеки выровнены под страницы 16 КБ; в бандле нет кода варианта `full` и установки обновлений в обход магазина; оплата и ролик демо на месте. С `BUNDLETOOL` ещё лицензии библиотек (`check-native-licences.sh`).

## Что делает владелец

1. Аккаунт разработчика Google Play (25 $ один раз), подтверждение личности.
2. Play Console → создать приложение `app.kinolune`, включить Play App Signing. Ключ загрузки создать самому и хранить у себя: его потерю Google исправляет долго.
3. Подписки `app.kinolune.plus.monthly` и `app.kinolune.plus.annual` — [store-purchases.md](store-purchases.md#google-play-внутренний-тест).
4. «Контент приложения» → доступ к фото и видео. Приложение просит `READ_MEDIA_VIDEO`: оно показывает фильмы с самого устройства, это его основная работа. Google спрашивает об этом отдельной формой.
5. Там же — фоновая работа `dataSync`: загрузка фильмов для просмотра без сети. Google просит короткое видео, где видно, как человек начинает загрузку.
6. Закрытый тест: 12 человек 14 дней подряд, до этого Google не открывает выпуск новому личному аккаунту.
