<!-- SPDX-License-Identifier: MPL-2.0 -->
# Сборка для Microsoft Store

Пакет MSIX варианта `store`: без загрузок Twitch, без донат-ссылок и без своих обновлений (PKG-007, [flavors.md](flavors.md)). Подписывает его сам Microsoft Store, сертификат покупать не нужно. Почему пакет устроен так — [ADR NNNN](../adr/NNNN-microsoft-store-package.md). Версия для `winget` — отдельно: [packaging/winget](../../packaging/winget/README.md).

## Собрать

```bash
gh workflow run microsoft-store.yml --ref app-v<версия>
gh run download <номер запуска> -n microsoft-store-<версия> -D store
```

Внутри — один файл `kinolune-<версия>-windows-x64-store.msix`. Если в его имени есть `NOT-FOR-STORE`, имя и издатель ещё не заданы (шаг 3 ниже): такой пакет годится только для проверки, магазин его не примет.

На своём компьютере с Windows SDK: собрать приложение и zip, как в [packaging/app/windows](../../packaging/app/windows/README.md), но с `CARGO_KINOLUNE_FLAVOR=store` и `--dart-define=KINOLUNE_FLAVOR=store`, потом

```bash
python tools/release/msix.py --zip dist/kinolune-<версия>-windows-x64.zip --version <версия> --out store
```

Скрипт ничего не ставит, не подписывает и не регистрирует.

## Что делает владелец

1. **Аккаунт.** Открыть <https://storedeveloper.microsoft.com>, «Get started for free», «Individual developer». Бесплатно. Понадобятся личная учётная запись Microsoft, документ и снимок лица с телефона. Заходить именно с этого адреса: другие страницы ведут в старую регистрацию. Частный аккаунт нельзя потом превратить в аккаунт компании, а Microsoft просит выбирать «Company», если приложение — часть вашего дела.
2. **Имя.** Partner Center → «Apps and games» → «New product» → «MSIX or PWA app» → зарезервировать `Kinolune`. Если имя занято, сказать об этом до сборки: имя в пакете должно совпадать.
3. **Имя и издатель пакета.** Partner Center → приложение → «Product management» → «Product identity». Скопировать четыре значения в GitHub → «Settings» → «Secrets and variables» → «Actions» → вкладка «Variables». Это не секреты.

   | Переменная GitHub | Откуда в «Product identity» |
   |---|---|
   | `KINOLUNE_MSIX_NAME` | Package/Identity/Name |
   | `KINOLUNE_MSIX_PUBLISHER` | Package/Identity/Publisher, целиком, с `CN=` |
   | `KINOLUNE_MSIX_PUBLISHER_NAME` | Package/Properties/PublisherDisplayName |
   | `KINOLUNE_MS_STORE_ID` | Store ID: по нему «О программе» откроет страницу магазина |

4. **Собрать** пакет (команда выше) и загрузить его в Partner Center → «Start your submission» → «Packages». Устройства — только «Windows 10/11 Desktop».
5. **Ограниченное право `runFullTrust`.** Partner Center попросит объяснение на странице «Submission options». Текст — ниже.
6. **Карточка.** Тексты на трёх языках — [docs/store/microsoft-store.md](../store/microsoft-store.md). Нужен хотя бы один снимок окна, лучше четыре, от 1366 × 768, PNG.
7. **Возрастная анкета, свойства, приватность** — ответы ниже.
8. **Цена:** Free. Страны: все, кроме тех, где владелец решит иначе.
9. **Отправить.** Проверка обычно занимает до трёх рабочих дней.

До отправки пройти на настоящем Windows [проверку](../checks/windows/PKG-007.md). Альфу как обычное приложение лучше не отправлять: Partner Center умеет закрытую аудиторию («Private audience») и «Package flights».

### Объяснение для `runFullTrust`

```text
Kinolune is a desktop (Win32) media player and media library. It needs runFullTrust to run its desktop process: it loads its own native libraries (libmpv, FFmpeg, a Rust library) and plays and indexes media files from folders, drives and network shares that the user chooses. It runs with the rights of the current user, asks for no administrator rights, installs no services or drivers and changes no system settings.
```

### Заметка для проверяющего («Notes for certification»)

```text
No account is needed. On the first screen choose "Try the demo library": it has a short open film (Creative Commons) to play, so no media files are required.
To check with your own files: Settings > Sources > Add source > Folder on this device.
Nothing is sold in this version. An optional Kinolune account can be created in Settings; everything else works without it.
The Windows Firewall question appears because Kinolune finds media servers and other devices of the user in the home network.
```

## Права пакета

| Право | Зачем |
|---|---|
| `internetClient` | постеры и описания, медиасерверы вне дома |
| `privateNetworkClientServer` | сетевые папки, медиасерверы и другие устройства дома; они же подключаются к этому компьютеру |
| `runFullTrust` | обычная программа Windows: libmpv, ядро на Rust, любые папки, которые выбрал человек |

Других прав нет, и `msix.py` не соберёт пакет, в котором они появились. Ссылки `kinolune://` и «Открыть с помощью» для видео и музыки описаны в манифесте. Автозапуска нет, как и у установщика.

## Возрастная анкета (IARC)

Если оценка IARC уже получена в Google Play, выберите «I already have a rating ID» и введите её номер. Иначе:

| Вопрос | Ответ |
|---|---|
| Категория | не игра, не социальная сеть; «Entertainment» или «All other app types» |
| Насилие, страх, секс, грубые слова, наркотики, азартные игры в самом приложении | нет: своих фильмов в нём нет, только открытый ролик |
| Показывает ли приложение чужое содержимое | да: файлы человека и официальный плеер Twitch |
| Могут ли люди общаться через приложение | да: чат Twitch после входа в свой аккаунт Twitch |
| Передаёт ли точное местоположение другим | нет |
| Цифровые покупки | нет: в этой сборке ничего не продаётся |
| Свободный доступ в интернет (браузер) | нет |
| Родительский контроль | да: детский профиль и PIN |

Ответы те же, что в App Store ([карточка](../store/app-store.md)); там получилось 13+. Появятся покупки — анкету надо пройти заново.

## Приватность и свойства

- «Does this product access, collect, or transmit personal information?» — **Yes**: аккаунт Kinolune по желанию и счётчик установок. Что именно — [store-privacy.md](../legal/store-privacy.md).
- Privacy policy URL — `https://kinolune.com/en/privacy/`.
- Категория — Entertainment. «Pen and ink», «accessibility tested» и прочие отметки не ставить, пока это не проверено.
- «Customers can use this product to install other products» — не отмечать.

## Версия

Магазин берёт только номера вида `a.b.c.0`, первый не ноль, и всегда раздаёт самый большой. Поэтому номер пакета считается сам:

| Kinolune | Пакет |
|---|---|
| `0.1.0-alpha.34` | `1.1.34.0` |
| `0.1.0-beta.1` | `1.1.301.0` |
| `0.1.0` | `1.1.999.0` |
| `0.1.1` | `1.1.1999.0` |

В самом приложении видна настоящая версия.

## Данные

Пакет хранит медиатеку в `%LOCALAPPDATA%\Packages\<имя пакета>\LocalState\Kinolune`, кэш — рядом, в `LocalCache`. При первом запуске он один раз копирует туда медиатеку обычной версии, если она есть; скачанные фильмы остаются на старом месте. После этого две версии живут отдельно, поэтому обычную лучше удалить. **Удаление приложения из магазина стирает и его медиатеку** — так Windows поступает со всеми пакетами.
