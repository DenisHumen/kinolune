# Заметки для App Review (PKG-013)

> Черновик · 2026-12-31. Английский текст владелец вставляет в App Store Connect → App Review Information → Notes. Перед отправкой пройти каждый путь на той же сборке.

## Для Apple: iPhone, iPad и Mac

```text
Kinolune is a player and a library for the user's own video and music files.
It ships no catalogue and sells no content. The source code is public:
https://github.com/DenisHumen/kinolune

HOW TO TEST WITHOUT A MEDIA SERVER
No account and no media source are needed.
1. Open the app. The first screen is the setup.
2. Press "Try the demo library".
3. Open the film and press Play. The clip is inside the app and plays offline.
4. "Leave the demo" at the top returns to the setup.
The clip is the Sintel trailer, (c) Blender Foundation, durian.blender.org,
Creative Commons Attribution 3.0, re-encoded at a lower resolution. The
attribution is in the film's description ("More") and in the licences.

KINOLUNE+ (AUTO-RENEWABLE SUBSCRIPTION, IN-APP PURCHASE)
Everything on the user's own devices is free. The subscription is for what our
servers do: reaching the user's own home library when away, encrypted sync
between devices, and notifications.
1. Leave the demo, press "Skip", then open Settings > Get Kinolune+.
2. The page shows both plans with the App Store's prices, the terms, the
   privacy policy and "Restore purchases".
3. No account is needed to buy. After the purchase the page offers to sign in,
   so that the subscription works on the user's other devices.
Reaching a library away from home needs the user's own Kinolune server, which
is free, on a computer or NAS.

ACCOUNT (OPTIONAL)
Settings > Kinolune account. Sign in with Apple or Google; any Apple Account
will do, no test account is needed. "Delete account" is on the same page,
under the data export.

LOCAL NETWORK
The permission is used to find the user's own media servers and shared folders.
The demo does not need it.

TWITCH ("Streams")
The section is off by default. To see it: leave the demo, press "Skip", then
Settings > Twitch streams > Show Twitch.
Streams play in the official Twitch embedded player with its ads. The app does
not download or record Twitch video and does not remove ads.

FFmpeg and mpv are used as dynamic libraries under LGPL-2.1.
```

## Для Apple: Apple TV

```text
Kinolune is a player and a library for the user's own video and music files.
It ships no catalogue and sells no content. The source code is public:
https://github.com/DenisHumen/kinolune

HOW TO TEST WITHOUT A MEDIA SERVER
No account and no media source are needed.
1. Open the app. The library is empty.
2. On Home choose "Try the demo".
3. Open the film and press Play. The clip is inside the app and plays offline.
4. "Leave the demo" at the bottom of Home returns to the empty library.
The clip is the Sintel trailer, (c) Blender Foundation, durian.blender.org,
Creative Commons Attribution 3.0, re-encoded at a lower resolution. The
attribution is in the film's description ("More").

ACCOUNT AND KINOLUNE+ (OPTIONAL)
The app plays the user's own library without an account.
- Sign-in: Settings > Kinolune+ > Account, or the buttons on an empty Home,
  with Apple or Google. The TV shows a QR code and a short code; the sign-in
  is finished on a phone. Any Apple Account will do, no test account is needed.
- What it is for: with a Kinolune+ subscription the library and the watch
  progress of the user's other devices come to the TV by themselves, and the
  user's own home server opens away from home.
- Nothing is sold on Apple TV: no prices and no links to a purchase. The
  subscription is an In-App Purchase in the Kinolune app for iPhone and iPad.
- "Delete account" is on the same page, after signing in.

PRIVACY POLICY AND LICENCES
Settings > About > Privacy Policy and Settings > About > Licences.

TWITCH
tvOS has no web view, so the official Twitch embedded player cannot be used.
The app therefore plays live streams and past broadcasts itself, with AVPlayer.
- The stream is played as Twitch delivers it, with its ads. Ads are not
  blocked or skipped.
- The app does not download or record Twitch video.
- This works the same for reviewers and for users. No remote switch hides it.
To see it: the Twitch tab, then any live channel. Signing in is optional.

FFmpeg and mpv are used as dynamic libraries under LGPL-2.1.
```

## Для владельца

- **Клип.** Перед сборкой для стора: `python3 tools/demo/clips.py fetch`, затем `check --require`. Без клипа на iPhone, iPad и Mac откроется демо из одних картинок (видео не играет), а на Apple TV кнопки демо не будет. Тогда текст выше неверен.
- **Twitch на Apple TV.** Заметка намеренно прямая ([ADR-0246](../adr/0246-tvos-store-native-twitch.md)): отказ вероятен, пробуем один раз. Если отклонят — `PA_TVOS_TWITCH=off` и новая сборка; раздел Twitch в заметке тогда заменить на «The app shows a QR code of the channel and plays no Twitch video».
- **Mac App Store.** Сейчас песочница выключена ([ADR-0089](../adr/0089-macos-app-packaging.md)), такую сборку магазин не примет. Раздел для Mac пригодится после решения о песочнице.
- **Kinolune+.** Раздел о подписке и аккаунте верен, только когда продажа включена подписанным конфигом (`plus.enabled` для iOS), на сервере стоит ключ входа через Apple, а сборка сделана с `KINOLUNE_PLUS_MODE=live`. Проверяющий покупает в песочнице Apple, сервер её принимает. Обе подписки отправляются на проверку вместе с первой версией приложения.
- **Kinolune+ на Apple TV.** Раздел об аккаунте верен для сборки с адресом сервера аккаунтов; без него строки «Account» нет, и раздел надо убрать. Решить до отправки: одна общая запись с iPhone (Universal Purchase, подписка одна на все платформы) или своя покупка на Apple TV. Правило 3.1.3(b) разрешает подписку, купленную в другом месте, если её можно купить и внутри приложения; примет ли Apple отдельную запись без покупки, по коду не узнать.
- **Анкеты:** [приватность](store-privacy.md), [шифрование](export-compliance.md).
