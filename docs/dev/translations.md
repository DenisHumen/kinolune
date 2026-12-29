<!-- SPDX-License-Identifier: MPL-2.0 -->

# Переводы силами сообщества (COMM-006)

> Решение — [ADR-0213](../adr/0213-community-translations-weblate.md). Строки приложения и их
> правила для разработчиков — `clients/flutter/app/l10n.yaml` (UI-020) и
> [shared-files.md](shared-files.md).

Kinolune переводится на **Hosted Weblate** (бесплатный план Libre для свободных проектов).
Переводчик работает в браузере, Weblate сам открывает pull request в `DenisHumen/kinolune`, CI
проверяет его, мейнтейнер сливает. Аккаунт на GitHub переводчику не нужен, DCO и подпись коммитов
Weblate делает сам.

Языки, которые проект поддерживает сам: английский (исходный), русский и украинский. Их держат
полными разработчики: каждый новый ключ приходит сразу на трёх языках. Остальные языки — работа
сообщества.

## Что переводится

| Компонент Weblate | Файлы | Формат | Статус |
|---|---|---|---|
| `app` — строки приложения | `clients/flutter/app/lib/l10n/app_<locale>.arb`, шаблон `app_en.arb` | ARB (монолингвальный) | подключается первым |
| `user-docs` — руководство пользователя | `docs/user/<lang>/NN-slug.md` | Markdown | позже: сейчас тексты пишутся на трёх языках вручную, перевод по абзацам нужен для новых языков |
| `tvos` — строки Apple TV и часов | `clients/apple/TVApp/Resources/<lang>.lproj/Localizable.strings` и такие же файлы `TopShelf` и `WatchApp` | Apple `.strings` / `.stringsdict` | позже: строки есть на трёх языках, компоненты подключаются после `app` |

Не переводятся через Weblate:

- `app_en_XA.arb` — псевдолокаль, генерируется (`dart run tool/pseudo_l10n.dart`);
- строки плеера `pa_player` (`pa_player_strings.dart`) — их немного, они в коде; перенос в ARB —
  отдельная задача, когда появится первый язык сообщества;
- сайт (`docs/site/src/i18n/strings.mjs`) — JS-модуль, не формат Weblate.

## Переводчику

1. Откройте проект Kinolune на hosted.weblate.org (ссылка — в README после подключения) и
   войдите (GitHub, GitLab или e-mail).
2. Выберите язык. Нет вашего языка — нажмите «Start new translation»: запрос придёт мейнтейнерам
   (новый язык попадает в приложение не сразу, см. ниже).
3. Переводите. Подсказки Weblate (глоссарий, машинный перевод, похожие строки) можно брать как
   черновик, но каждую строку надо прочитать и поправить как носитель языка.

### Правила строк

- **Аргументы в фигурных скобках не переводятся и не теряются:** `Привет, {name}!` — `{name}`
  остаётся как есть. Нельзя добавлять новые аргументы.
- **Множественное число** — ICU: `{count, plural, one{…} few{…} many{…} other{…}}`. Ветку
  `other` нужна всегда; формы языка — по CLDR (русский, украинский, польский: `one`, `few`,
  `many`; английский, немецкий: `one`). Не пишите одновременно `=1` и `one`: одна из веток
  молча пропадёт. Внутри ветки число пишется аргументом: `one{{count} файл}`.
- **`select`** (`{kind, select, movie{…} other{…}}`) — ключи веток (`movie`, `other`) не
  переводятся.
- **Пустой перевод хуже отсутствующего.** Если не знаете, как перевести, оставьте строку
  непереведённой — приложение покажет английский текст.
- **Не переводятся:** Kinolune, Kinolune+, названия сервисов (Plex, Jellyfin, Emby, Twitch,
  TMDB, TheTVDB, Trakt, AniList, OpenSubtitles), форматы и кодеки (HDR10, Dolby Vision, FLAC),
  `SMB`, `NFS`, `WebDAV`. Эти слова стоят в глоссарии Weblate как «не переводить».
- **Длина.** Кнопки и пункты меню на телефоне узкие: держите перевод не длиннее английского
  больше чем примерно на 40 % (на это рассчитана псевдолокаль, которой проверяется вёрстка).
- **Стиль** — как в уже переведённых строках языка: короткие глаголы на кнопках, без точки в
  конце заголовков и кнопок, обращение к пользователю единообразное во всём языке.
- Ошибку в английском тексте исправляют не в Weblate, а в issue или PR к `app_en.arb`: в Weblate
  исходные строки только для чтения.

## Ревью переводов

- В проекте Weblate включены ревью: у каждого языка есть ревьюеры — опытные переводчики,
  которых назначает мейнтейнер по их вкладу. Ревьюер подтверждает строки («Approved»),
  исправляет и отвечает на комментарии.
- Для русского и украинского ревьюер — мейнтейнер: эти языки поддерживает проект.
- Машинный перевод без правки носителем языка не подтверждается. Массовые правки
  (сотни строк от нового участника за раз) ревьюер просматривает выборочно до подтверждения.
- Weblate коммитит переводы раз в сутки (или по кнопке «Commit») и держит один открытый PR
  «Translations update from Hosted Weblate». Мейнтейнер сливает его, когда CI зелёный:
  - `DCO sign-off` — у каждого коммита есть `Signed-off-by` (шаблон коммита Weblate, см. ниже);
  - шаг `Weblate PR scope` (задача `DCO sign-off, PR title, task`, скрипт
    `tools/l10n/weblate_scope.py`) — PR меняет только `app_<locale>.arb`, кроме `app_en.arb` и
    `app_en_XA.arb`;
  - `Hygiene` — `tools/l10n/check_arb.py`: ключи из шаблона,
    аргументы и формы множественного числа, ICU-синтаксис; `sort-shared-files --check` —
    порядок ключей;
  - `flutter.yml` — `test/l10n_test.dart`, gen-l10n и тесты вёрстки с длинными строками.
- Сливать **squash merge**: история Weblate мелкая, а все `Signed-off-by` авторов попадают в
  сообщение squash-коммита.

## Новый язык в приложении

Файл `app_<locale>.arb` в репозитории сразу добавляет язык в настройки приложения
(`AppLocalizations.supportedLocales`), а непереведённые строки показываются по-английски.
Поэтому новый язык открывает только мейнтейнер:

1. Запрос на язык приходит через «Start new translation» в Weblate («Contact maintainers») или
   через Discussions. Мейнтейнер открывает язык, когда есть хотя бы один переводчик, готовый
   довести его до конца.
2. Пока язык переведён меньше чем на **90 %**, он виден в приложении с английскими строками
   вперемешку. Это временно: скрывать недоведённые языки в приложении — отдельная доработка
   (предложена в ROADMAP, COMM-006). Покрытие: `python3 -I tools/l10n/check_arb.py --locale
   <locale>` печатает процент.
3. Вместе с первым PR нового языка (или сразу после него) мейнтейнер добавляет:
   - строку форм множественного числа в `PLURAL_FORMS` в `tools/l10n/check_arb.py`, если языка
     там нет (без строки проверяется только ветка `other`);
   - язык метаданных TMDB в `metadataLanguageFor` (`clients/flutter/app/lib/l10n/l10n.dart`), если
     у TMDB есть этот язык;
   - язык в раздел «Переводы» README.

## Локально, без Weblate

Можно прислать перевод и обычным PR (правила — `.github/CONTRIBUTING.md`):

```bash
# правка clients/flutter/app/lib/l10n/app_<locale>.arb, затем:
python3 -I tools/l10n/check_arb.py              # ключи, аргументы, plural, ICU
tools/dev/sort-shared-files --fix               # ключи по алфавиту
```

Новый ключ (не перевод) добавляет разработчик в `app_en.arb`, `app_ru.arb` и `app_uk.arb`
одновременно, затем `dart run tool/pseudo_l10n.dart` — так требует UI-020.

## Мейнтейнеру: подключение Hosted Weblate (один раз)

Делает владелец: это аккаунты и настройки репозитория, агентам они не доступны.

1. **Заявка на Libre-план** на hosted.weblate.org (Create project → Libre). Условия плана:
   свободная лицензия (MPL-2.0 подходит), публичный репозиторий, проект активно
   разрабатывается. Weblate отвечает в течение нескольких дней.
2. **Проект** `kinolune`: включить «Reviews» (ревью переводов) и «Source string reviews» выключить;
   в «Access» — открытый для переводчиков, ревьюеры назначаются по языкам.
3. **Компонент `app`:**

   | Поле | Значение |
   |---|---|
   | Version control system | GitHub pull request |
   | Source code repository | `https://github.com/DenisHumen/kinolune.git` |
   | Repository branch | `main` |
   | Push branch | пусто (Weblate пушит в свой форк и открывает PR) |
   | File format | ARB file |
   | File mask | `clients/flutter/app/lib/l10n/app_*.arb` |
   | Monolingual base language file | `clients/flutter/app/lib/l10n/app_en.arb` |
   | Edit base file | выключено |
   | Template for new translations | `clients/flutter/app/lib/l10n/app_en.arb` |
   | Language filter | `^(?!en_XA$).+$` (псевдолокаль не переводится) |
   | Source language | English |
   | Adding new translation | Contact maintainers |
   | Manage strings | выключено |
   | Commit, add-on и merge messages | в конце каждого шаблона строка `Signed-off-by: {{ author }}` |
   | Commit changes after | 24 часа |
   | Push on commit | включено |
   | Merge style | Rebase |
   | License | MPL-2.0; contributor agreement — пусто (у проекта DCO) |

4. **Add-ons компонента:** «Customize JSON output» — отступ 2 пробела, **без** сортировки ключей
   (Weblate пишет ключи в порядке шаблона, а шаблон уже отсортирован; сортировка по алфавиту
   поставила бы все `@метаданные` в начало, и `sort-shared-files --check` упал бы);
   «Cleanup translation files» — убирает ключи, удалённые из шаблона. Не включать
   «Squash Git commits»: подписи авторов нужны в каждом коммите.
5. **Глоссарий** проекта: слова из «Не переводятся» с флагом read-only («не переводить»).
6. **Уведомления о push в `main`:** установить Weblate GitHub App на репозиторий или добавить
   webhook `https://hosted.weblate.org/hooks/github/` (событие push). Иначе Weblate узнаёт о
   новых ключах только по расписанию.
7. **Проверка цепочки** (критерий COMM-006): перевести одну строку в Weblate → «Commit» и
   «Push» в разделе Repository maintenance → PR от `weblate` проходит DCO, `Weblate PR scope`,
   hygiene и `flutter.yml`. Если `sort-shared-files --check` или `check_arb.py` падает на
   форматировании, поправить add-on «Customize JSON output», а не проверку.
8. Ссылку на проект и бейдж Weblate добавить в README (раздел «Переводы»).

Логин бота `weblate` зашит в `.github/workflows/dco.yml` (исключение для заголовка PR и шаг
`Weblate PR scope`). Если Weblate будет открывать PR от другого аккаунта (свой сервер Weblate), логин
меняется там же.
