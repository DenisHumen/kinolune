<!-- SPDX-License-Identifier: MPL-2.0 -->

# Медиатека на часах: контракт между частями (EXT-005)

Решение — ADR-NNNN ([`docs/adr/NNNN-watch-library.md`](../../adr/NNNN-watch-library.md)), вид экранов — [`mockups.html`](mockups.html), кадры между устройствами — [sync-protocol §7.7](../../api/sync-protocol.md). Здесь точные слова и подписи, по которым части пишутся независимо. Если код и этот файл расходятся, правится то, что ошибочно, а не «оба понемногу». Сверено с кодом ветки 2026-12-23, до первой сборки.

```text
часы (S5, S7) ─ WatchConnectivity ─ WatchBridge.swift (S4) ─ канал ─ watch_remote.dart, watch_library.dart (S3)
                                                                        │ DeviceSync, RemoteController (S2)
                                                                        └ кадр `remote` ─ RemoteTarget (S2) | pa-ffi (S1) → RemoteLink.swift (S6)
```

## 0. Правила для всех

1. Часы не получают путей, адресов источников, URL и ключей тайтлов. Единственный источник правды — iPhone.
2. В словарях нет `null`: нет значения — нет ключа. Типы — только property list.
3. Незнакомое поле пропускается, незнакомое значение перечисления читается по правилу раздела, приложение не падает.
4. Идентификаторы `m…`, `e…`, `s…` живут только между часами и их iPhone. Другому устройству уходит `key` и `aliases`.
5. «Неизвестно» и «ничего не играет» — разные состояния и разные слова на проводе (`unknown`, `idle`).
6. Поля приватности (`scope`, `keep`, `locked`) не стареют: правило 30 секунд и «идёт запрос» к ним не относятся.
7. Названия, ключи и ответы не пишутся в журнал. Причину (`why`) писать можно.

### Файлы по частям

| Часть | Файлы |
|---|---|
| S1 ядро | `core/crates/pa-catalog/src/sync.rs`, `core/crates/pa-frb/src/api/sync.rs`, `core/crates/pa-ffi/src/family.rs`, `family_tests.rs`, `core/crates/pa-sync/src/lan/service.rs`, `core/crates/pa-sync/tests/service.rs`; привязки FRB — только генератором |
| S2 пульт в Dart | в `clients/flutter/app/lib`: `remote/remote_protocol.dart`, `remote/remote_controller.dart`, `remote/remote_target.dart`, `remote/remote_target_host.dart`, `remote/remote_island.dart` (одна строка: у `open` нет клавиши), `screens/playback.dart`, `sync/device_sync.dart`, `sync/handoff.dart`, `sync/handoff_ui.dart`, `fakes/fake_device_sync.dart`; `clients/flutter/app/macos/Runner/MainFlutterWindow.swift`; `test/remote_control_test.dart` |
| S3 медиатека для часов | `remote/watch_library.dart` (новый), `remote/watch_remote.dart`, `services/app_services.dart`, `services/preferences.dart`, `profiles/profile_controller.dart`; `test/watch_library_test.dart` (новый), `test/watch_remote_test.dart` |
| S4 iPhone | `clients/flutter/app/ios/Runner/WatchBridge.swift`, `WatchArt.swift` (новый), `Runner.xcodeproj/project.pbxproj`; `clients/flutter/app/ios/RunnerTests/WatchArtTests.swift` (новый) |
| S5 логика часов | всё в `clients/apple/WatchApp/WatchRemoteKit/`; `clients/apple/WatchApp/Sources/WatchLink.swift` |
| S6 Apple TV | в `clients/apple/TVApp`: `Sources/Player/RemoteLink.swift`, `Sources/Player/PlayerModel.swift`, `Sources/TopShelf/TopShelfSync.swift`, `Sources/Setup/LibrarySetup.swift`, `Sources/Setup/SetupModel.swift` и их тесты |
| S7 экраны часов | в `clients/apple/WatchApp`: `Sources` (кроме `WatchLink.swift`), `Tests`, `Resources` (с `PrivacyInfo.xcprivacy`), `README.md`, `project.yml` |
| S8 документы | этот файл, `docs/tasks/EXT/EXT-005.md`, `docs/checks/ios/EXT-005.md`, `docs/qa/test-catalog.md`, `docs/legal/privacy-policy.md` §3, `store-privacy.md`, `clients/apple/AGENTS.md`, `packaging/app/ios/README.md` |

Файл принадлежит одной части. `WatchWire.swift` и `WatchLibraryWire.swift` пишет S5, в Runner их подключает S4.

## 1. Часы ↔ iPhone

`WatchWire.version = 2`. Все изменения добавляющие: старые часы работают с новым iPhone как пульт.

### 1.1. Запрос

`{v:2, do:<имя>, …}`

| `do` | Поля | Границы |
|---|---|---|
| `refresh`, `key`, `select` | как в EXT-002 | |
| `home` | — | |
| `list` | `of`, `offset` | `of` ∈ `movies`, `shows`, `recent`, `favorites`; `offset` ≥ 0 |
| `title` | `id` | фильм, сериал или серия |
| `episodes` | `id` (сериал), `season`, `offset` | `season` 0 — спецвыпуски |
| `search` | `q` | 1–80 знаков после обрезки пробелов |
| `art` | `items:[{id, key}]`, `shape`, `max` | 1–4 пары; `shape` ∈ `poster`, `wide`; `max` 8000–45000 байт |
| `devices` | — | |
| `start` | `id` (фильм или серия), `device`, `try` | `try` — UUID нажатия, 1–64 знака; у каждого нажатия свой |

### 1.2. Ответ

`{v:2, ok:Bool, no:String?, why:String?, page:{…}?, state:{…}?}`

- `no` есть при `ok:false`, кроме `refresh`, `key` и `select` (там `ok:false` значит «не сработало», как раньше) и незнакомого запроса.
- `why` есть только при `no:"refused"`.
- `page` есть только при `ok:true` у запросов страниц.
- `state` есть у `refresh`, `key`, `select`, если iPhone что-то знает, и у успешного `start`, если известен плеер именно запрошенного устройства. У остальных ответов и у `no:"starting"` поля `state` нет никогда.

| `no` | Когда | Что делают часы |
|---|---|---|
| `locked` | закрыт замок приватности iPhone (§3.3) | стирают всё, «Откройте Kinolune на iPhone» |
| `starting` | Dart не поднялся, медиатека не загружена, семья ещё не готова | повторяют сами |
| `gone` | такого нет или в этом режиме не показывается | закрывают страницу и перечитывают список |
| `opening` | `start`: вопрос отправлен, окончательного ответа нет | повторяют `start` с тем же `try` |
| `refused` | `start`: окончательный отказ, причина в `why` | один из пяти текстов (§1.7) |

Замок iPhone (`no:"locked"`) и замок телевизора (`no:"refused", why:"locked"`) — разные ответы.

Ответ с `v` < 2 или без `v` и с `ok:false` на новый запрос значит старое приложение iPhone.

### 1.3. Карточка

`{id, kind, title, year?, name?, season?, episode?, pct?, leftMs?, durMs?, seen?, art?, wide?}`

- `kind` ∈ `movie`, `show`, `episode`. `title` серии — название сериала, `name` — имя серии. Оба не длиннее 80 знаков (по `characters`, лишнее заменяет `…`).
- `pct` (1–99) и `leftMs` — только у начатого и недосмотренного. Серия «дальше» с позицией 0 приходит без них. `seen` бывает только `true`.
- `pct`, `leftMs`, `seen` заполняются в `home`, `title` и `episodes`. В `list` и `search` их нет: чтение прогресса каждой карточки дорого.
- `art`, `wide` — ключ картинки, 16 строчных hex: FNV-1a 64 от UTF-8 строки `1|<shape>|<адрес>`. Для loopback-картинки вместо адреса `<libraryId>/<id тайтла с картинкой>`: в адресе токен процесса, а номер строки без `libraryId` повторится после пересборки базы. `art` серии — постер сериала; `wide` — `backdropUrl` серии, иначе сериала.

### 1.4. Страницы

| Запрос | `page` |
|---|---|
| `home` | `{scope:String, keep:Bool, sections:[String], search:Bool, continue:[Card]}`; `continue` ≤ 6; `sections` — непустые из четырёх `of` в их порядке |
| `list` | `{items:[Card], offset:Int, total:Int}`; ≤ 20; `recent` — фильмы и сериалы вместе по дате, всего ≤ 20 |
| `title` | `{card:Card, play:Card?, seasons:[{n:Int, count:Int}]?}` |
| `episodes` | `{items:[Card], offset, total}`; ≤ 30 |
| `search` | `{items:[Card], offset:0, total}`; ≤ 20, только фильмы и сериалы |
| `art` | `{art:{<key>:Data}, none:[key], stale:[key]}` |
| `devices` | `{devices:[Device], chosen:String?}` |
| `start` | нет |

- `title.play` — что включит кнопка: сам фильм, сама серия или серия сериала по `showContinueTarget`. Нет только у сериала без серий; тогда нет и кнопки. Непроигрываемый файл `play` имеет: `start` сразу отвечает `refused/unplayable`. Отдельного «не распознано» нет: `start` на другое устройство отвечает `refused/no_key`.
- `title` серии — страница её сериала: `card` — сериал, `play` — сама серия, `seasons` — сезоны сериала. В режиме «просто смотреть» и у серии без сериала `card` и `play` — сама серия, `seasons` нет.
- `seasons[].n` 0 — спецвыпуски.
- Устройств в `title` нет: страница не ждёт сеть, часы спрашивают `devices` отдельно и параллельно.
- `Device`: `{id, name, kind, plays, away?}`. `away` в EXT-005 iPhone не шлёт; часы читают, нет поля — дома.
- Порядок: играющие, затем телевизоры, компьютеры, планшеты, этот iPhone. Чужих телефонов и серверов нет.
- `chosen`: 1) первое играющее; 2) последнее успешное (`watch_last_device`), если есть в списке; 3) первое в списке; пусто — ключа нет.
- Картинка `none` — нет вовсе или iPhone не смог её получить (нет сети, ошибка чтения): до конца сессии плитка с названием. `stale` — ключ у тайтла уже другой: перечитать страницу карточки один раз. Ключ ни в одном списке — не поместился, спросить снова.
- Пустая медиатека: `sections:[]` и `continue:[]`.

### 1.5. Состояние (`state`, сообщение и application context)

`{v:2, at:Double, …}` и ровно одно из трёх:

- плеер: поля EXT-002 (`device`, `name`, `title`, …);
- `idle:true` — известно, что ничего не играет;
- `unknown:true` — плееры ещё не известны; экран пульта не меняется.

Всегда, когда медиатека загружена: `keep:Bool`, `locked:Bool` и `scope:String` (его нет без активного профиля, например в демо). Нет `scope` — нет новости о профиле, это не другой профиль; в `home` `scope` есть всегда. `devices` есть у плеера и у `idle`. Старые часы `unknown` не разбирают и пропускают.

`scope` = FNV-1a 64 (16 hex) от `<libraryId>|<id профиля>|<syncId>`. Имени профиля нет.

**Порядок обработки на часах.** Сначала приватность, без проверки возраста и без оглядки на идущие запросы: применяется, если `at` не старше последней применённой приватности. `locked:true` или `keep:false` стирает файлы; `locked:true` или другой `scope` стирает файлы, память и открытые страницы. Только потом — правила EXT-002 для плеера. `keep:false` при открытом замке оставляет данные в памяти.

### 1.6. Сроки

| Срок | Значение |
|---|---|
| Часы ждут `refresh`, `key`, `select`, `start` | 25 с |
| Часы ждут страницу или картинки | 12 с, если iPhone отвечал за последние 30 с, иначе 25 с |
| iPhone обязан ответить | 22 с с прихода сообщения |
| Ожидание Dart (`ready`) внутри этих 22 с | 8 с для `refresh`, `key`, `select`; 15 с для новых запросов |
| `art`: Dart ищет файлы / Swift читает и кодирует | 4 с / 5 с на весь ответ |
| Повтор `start` часами после `opening`, `starting`, тайм-аута или ошибки связи | через 1 с |
| Весь запуск на часах | 60 с с нажатия |
| Адресат обязан дать окончательный ответ | 45 с с `opening` |
| После успеха без `state`: часы спрашивают `refresh` | каждые 2 с, до 10 с |

Размеры: текстовый ответ держим ниже 20 КБ; `poster` — 180 px, до 14 КБ; `wide` — 400 px, до 30 КБ; весь ответ `art` — не больше `max`.

Бюджет картинок ведут часы: iPhone об ошибке доставки ответа не узнаёт. При ошибке, пока iPhone доступен, часы делят `max` пополам и просят одну картинку; ниже 8000 — плитка до конца сессии. Через 5 минут после последней ошибки `max` снова полный. Одновременно идёт один запрос `art`, клавиша ждёт не больше одного такого запроса.

### 1.7. Тексты

Пять отказов запуска (`%@` — имя устройства). Другие причины пользователю не показываются.

| `WatchRefusal` | `why` | en | ru | uk |
|---|---|---|---|---|
| `noFile` | `not_found`, `no_key` | %@ does not have this file | На «%@» нет этого файла | На «%@» немає цього файлу |
| `cannotOpen` | `source_off`, `password`, `unplayable`, `failed`, незнакомое | %@ cannot open the file | «%@» не открывает файл | «%@» не відкриває файл |
| `openThere` | `background`, `locked`, `picker`, `profile`, `not_ready` | Open Kinolune on %@ and choose your profile | Откройте Kinolune на «%@» и выберите профиль | Відкрийте Kinolune на «%@» і виберіть профіль |
| `disabled` | `disabled` | Control is turned off on %@ | На «%@» выключено управление | На «%@» вимкнено керування |
| `silent` | `offline`, `silent` | %@ does not answer | «%@» не отвечает | «%@» не відповідає |

Остальные экраны:

| Случай | en | ru | uk |
|---|---|---|---|
| iPhone далеко | iPhone is not nearby | iPhone не рядом | iPhone не поруч |
| замок, iPhone не отвечает | Open Kinolune on iPhone | Откройте Kinolune на iPhone | Відкрийте Kinolune на iPhone |
| старое приложение | Update Kinolune on iPhone | Обновите Kinolune на iPhone | Оновіть Kinolune на iPhone |
| пустая медиатека | Add films in Kinolune on iPhone | Добавьте фильмы в Kinolune на iPhone | Додайте фільми в Kinolune на iPhone |
| нет устройств (макет `none`) | Open Kinolune on the TV | Откройте Kinolune на телевизоре | Відкрийте Kinolune на телевізорі |
| запуск, всё ожидание | Turning on | Включаю | Вмикаю |

Экран замка — «Откройте Kinolune на iPhone» с мелкой строкой «Медиатека под замком» (The library is locked). «Громче» и «Тише» на пульте произносит только VoiceOver. Все строки — в `clients/apple/WatchApp/Resources/*.lproj`.

## 2. iPhone: Swift ↔ Dart (S4 ↔ S3)

Канал `app.kinolune/watch_remote`.

**Dart → Swift.** `ready {fallback:String}` (EXT-003: строка «Откройте Kinolune на iPhone» для уведомления, если Dart не ответит) — один раз, сразу после `_loaded = true`, до семьи. `show` — словарь состояния §1.5 без `v` и `at` (их ставит Swift).

**Swift → Dart.** Имя метода — `request.name`, аргументы — `request.arguments` плюс `leftMs:Int`: сколько осталось до 22 с в момент вызова. Dart всегда отвечает раньше `leftMs`.

| Методы | Ответ Dart |
|---|---|
| `refresh`, `key`, `select` | `bool`, как раньше |
| остальные | `{ok:bool, no?, why?, page?}` по §1.2 |

У `art` страница Dart другая: `{files:{<key>:<источник>}, none:[key], stale:[key]}`. Источник — путь к файлу, `http://127.0.0.1…` (или `localhost`) либо `asset:<путь ассета>`. Swift заменяет `files` на `art`; источник наружу не выходит. Не прочиталось или не декодируется — в `none`; не хватило `max` или времени — ни в одном списке.

**Кнопки уведомлений (EXT-003).** Часы их не присылают: iOS отдаёт нажатие iPhone, `NoticeActions.swift` спрашивает Dart тем же каналом.

| `notice` | Ответ Dart |
|---|---|
| `{do:"tv", id, scope, try, leftMs}` | `{ok:true}` или `{ok:false, no, why?, say, bare?}` |
| `{do:"mute", login, leftMs}` | `{ok:true}` или `{ok:false, no:"starting"}` |

`say` — готовая строка для уведомления. `bare:true` — без названия, кнопок и ссылки. `no` и `why` — слова §1.2.

**Обязанности WatchBridge:**

1. Момент прихода берётся в `didReceiveMessage`. `leftMs = max(0, 22000 − прошло)`.
2. `replyHandler` вызывается ровно один раз: ответом Dart, таймером на 23-й секунде или `expirationHandler` фоновой задачи. В двух последних случаях — `{ok:false, no:"opening"}` для `start`, уже переданного в Dart, иначе `no:"starting"`. Фоновая задача закрывается после ответа.
3. Незнакомый запрос: `{v:2, ok:false}`.
4. Словарь Dart превращается в `WatchPage(_:for:)` и обратно в `message`: так отсеиваются `NSNull` и лишнее. Не разобралось — `ok:false, no:"starting"`.
5. `state` добавляется по `request.carriesState`. У `start` — только при `ok:true` и `last?.player?.device == device`.
6. `show` с `unknown:true` сохраняется в `last` и уходит в контекст и сообщением, как любое другое.
7. Чтение и сжатие картинок — не на главном потоке. Готовый ответ `art` измеряется целиком (`PropertyListSerialization`, binary) и остаётся не больше `max`.

```swift
// WatchArt.swift (S4), Runner
enum WatchArt {
    /// JPEG quality steps 0.5, 0.4, 0.3; then the width shrinks. Nil: no such picture.
    static func jpeg(from source: String, shape: WatchShape, limit: Int, deadline: Date) -> Data?
}
```

Номера в `project.pbxproj`: `WatchLibraryWire.swift` — `E80200000000000000000005/06`, `WatchArt.swift` — `E80200000000000000000007/08`, `WatchArtTests.swift` — `E80200000000000000000009/0A`.

## 3. iPhone: Dart (S3)

### 3.1. Порядок запуска

`_loaded = true` → `watchRemote.start()` (обработчик, `ready`, слушатели) → `startSync()`: `sync.start()` → `remote.connected()` → `watchRemote.familyStarted()` (и при ошибке `sync.start()`).

- Запросы медиатеки семью не ждут.
- `refresh`, `key`, `select`, `devices`, `start` ждут `familyStarted()` в пределах `leftMs`; не дождались — `false` либо `no:"starting"`.
- `show` с плеером можно послать всегда. `idle` — только когда семья готова и после этого прошёл один законченный `refresh` или 6 с с приложением на экране. До того — `unknown`, и только ради приватности.

```dart
class WatchRemote {
  WatchRemote(RemoteController remote, {MethodChannel channel, bool Function()? asleep, bool? supported});
  RemoteTarget? phone;           // unchanged: set by RemoteTargetHost (S2)
  bool get supported;            // unchanged: read by RemoteTargetHost (S2)
  WatchLibrary? library;         // set by AppServices before start()
  void start();
  void familyStarted();
  void dispose();
}

class WatchLibrary {
  WatchLibrary(AppServices services);
  /// Null: not a library call (refresh, key, select, devices, start).
  Future<Map<String, Object?>?> answer(String method, Map<Object?, Object?> args);
  /// The film or episode [id] when this mode lets the watch start it.
  Future<LibraryItem?> startable(String id);
  String? get gate;              // null, 'starting' or 'locked'
  Future<Map<String, Object?>> privacy(); // scope?, keep, locked
}
```

### 3.2. Что отдаётся

- Источник — `services.library` и `LibraryQueries.forLibrary(services.library)`, не `services.queries`: карточек `family:` нет.
- Нет треков, Twitch и личных видео. `continue` — `HomeFeed.continueRow(extra: const [])` со скрытыми записями пользователя.
- Режим «просто смотреть»: `sections` — только `favorites`, `search:false`, `seasons` нет, `episodes`, `search` и другие `list` — `gone`. `title`, `art`, `start` принимают только то, что сейчас в «Продолжить», «Дальше» или избранном, и серию, выбранную для избранного сериала.
- Search Lock закрыт (`searchLocked`): `search:false`, запрос `search` — `gone`.

### 3.3. Замок

Проверяется для каждого запроса, кроме `refresh`, `key`, `select`, и ещё раз прямо перед `askToOpen` или `openHere`. Первое совпадение:

1. `!services.loaded` → `starting`;
2. `onboardingPending`, `profileControl.locked`, `available && active == null`, `pickerPending && asksOwnPin(active)` → `locked`.

Один выбор профиля без PIN не закрывает. Повтор `start` тоже проверяется: отказ `locked` не отменяет уже открывающийся фильм.

```dart
// ProfileController (S3): one rule for the watch and the UI-040 widget.
/// Titles of the active profile may be stored outside the app: App Lock is
/// off or has no PIN to ask, and the profile has no own PIN ([asksOwnPin]).
bool get mayLeaveApp; // !(appLock && _canLock) && !(active != null && asksOwnPin(active!))
```

`keep = gate == null && mayLeaveApp`; `locked = gate == 'locked'`. Без профилей (демо) `mayLeaveApp` — `true`. `WatchRemote` слушает `profileControl` и `services`; `scope`, `keep`, `locked` входят в сравниваемое состояние, в том числе для `idle`, и уходят сразу, даже когда семья неизвестна.

### 3.4. Запуск

`start` по шагам:

1. Замок. Проверка полей. `startable(id)`: нет — `gone`; `unplayable != null` — `refused/unplayable`.
2. Тот же `try` ещё в работе — присоединиться к нему. Другой `try` — прежний запрос часов получает `refused/failed`, его повторы вопроса прекращаются.
3. `device` — этот iPhone: снова замок, `phone.openHere(id, id: try, limit: …)`.
4. Иначе: ждать семью; если приложение спит — `remote.wakeFamily()`; `sync.itemKeys(id)`: нет ключа — `refused/no_key`; снова замок; `remote.askToOpen(device, keys, id: try, limit: …)`.
5. `limit` = остаток минус 2,5 с. `null` → `_picked = device`, запись `watch_last_device` (не ждать её: ошибка записи или чтения на запуск и на `devices` не влияет), ждать плеер этого устройства до 2 с, вызвать `show`, ответить `ok:true`. `RemoteNo.opening` и `starting` → одноимённый `no`; прочее → `refused` с `why = no.wire`.

Устройства не из семьи — `refused/offline`. `devices` перед ответом зовёт `wakeFamily()`, если приложение спит. Этот iPhone в списке, если играет или `!asleep()`.

Уточнения:

- Повтор `start` с текущим `try` проверяет замок, но не `startable`: только что открытый фильм мог уйти из списков режима «просто смотреть».
- Запрос с негодными полями получает `gone`.
- `devices` и `start` в спящем приложении ждут первое устройство в сети не дольше 3 с в сумме: сразу после `connected()` `wakeFamily()` ничего не делает.
- Без своего `RemoteTarget` этого iPhone в списке `devices` нет.
- В `devices` состояния (§1.5) может быть чужой телефон, который играет, как в EXT-002. На странице `devices` его нет никогда.

`Preferences.watchLastDevice = 'watch_last_device'`.

## 4. Dart: пульт (S2)

```dart
// sync/device_sync.dart: DeviceSync, NoDeviceSync, CoreDeviceSync, FakeDeviceSync
typedef ItemKeys = ({String key, List<String> aliases});
Future<ItemKeys?> itemKeys(String itemId);                         // No: null
Future<String?> itemByKeys(String key, List<String> aliases);      // No: null
Future<String> libraryId();                                        // No: ''

// remote/remote_protocol.dart
enum RemoteNo {
  notFound('not_found'), sourceOff('source_off'), password('password'),
  unplayable('unplayable'), failed('failed'), locked('locked'), picker('picker'),
  profile('profile'), disabled('disabled'), background('background'), notReady('not_ready'),
  // Only on the asking side, never in a frame:
  offline('offline'), silent('silent'), noKey('no_key'),
  opening('opening'), starting('starting');
  const RemoteNo(this.wire);
  final String wire;
  static RemoteNo fromWire(Object? why); // unknown or asking-side only: failed
}
enum RemoteAnswerAt { opening, playing, no }
class RemoteAnswer {
  const RemoteAnswer(this.re, this.at, {this.why});
  final String re;
  final RemoteAnswerAt at;
  final RemoteNo? why;
  String encode({required String id});
  static RemoteAnswer? decode(String raw);
}
// RemoteButton.open; RemoteCommand(…, {String? key, List<String> aliases = const []})

// remote/remote_controller.dart
void connected();                                                  // sync has just (re)started
Future<void> wakeFamily({Duration limit = const Duration(seconds: 3)});
/// Null: it plays. [RemoteNo.opening], [RemoteNo.starting]: not final, ask again with the same [id].
Future<RemoteNo?> askToOpen(String to, ItemKeys title, {required String id, required Duration limit});

// remote/remote_target.dart
typedef OpenTitle = Future<RemoteNo?> Function(
  String itemId, {int? positionMs, required bool Function() wanted});
RemoteTarget({…, required OpenTitle open, RemoteNo? Function()? gate, bool announce = true, …});
Future<RemoteNo?> openHere(String itemId, {required String id, required Duration limit});
```

`gate` по умолчанию ничего не закрывает. `open` возвращает `null`, когда плеер запрошен; `positionMs: null` — с самого нового места; `wanted()` стал `false` — бросить и вернуть `failed`.

**`wakeFamily`.** Ничего не делает, если за последние 7,5 с был кадр или `connected()`. Иначе один `reconnect()`, общий для параллельных вызовов, и ожидание первого кадра или `devicesChanged`, всего до `limit`. Зовёт его только тот, кто знает, что приложение спало.

**`askToOpen`.** Вопрос уходит сразу и каждые 1,5 с с тем же `id`. Ответ принимается от `to` с `re == id`; `state` и `ended` ответом не считаются. Запись по `id` живёт 60 с после последнего вызова, поздний ответ в неё попадает и между вызовами. Второй вызов с тем же `id` продолжает первый; время ожидания складывается.

| Что известно | Результат |
|---|---|
| `playing` / `no` | `null` / причина, сразу |
| было `opening` | `opening` по истечении `limit` |
| устройство ни разу не было `online` 8 с | `offline`, сразу |
| было `online`, 12 с ни одного ответа | `silent`, сразу |
| `limit` кончился раньше | `starting`, если ничего не отправлено, иначе `opening` |

`sendSurely` считает подтверждением только `state` и `ended`. Кадры обрабатываются по одному, в порядке прихода: `playing` и `ended` не обгоняют `state`, который ждёт имени профиля.

**Адресат: порядок проверок.** Вопрос без `id` или `key` пропускается.

1. `id` знаком: последний ответ ещё раз; ответа ещё нет — молчать.
2. Выключатель → `disabled`.
3. `gate()`: `notReady` (не загружено, онбординг) → `picker` → `background` → `locked`. Выбор профиля раньше сравнения профилей.
4. Профиль команды не активный → `profile`.
5. `itemByKeys` → `not_found` (нет, файл пропал, скрыт — одно слово).
6. `opening`. До этого места источник не читается, ответ уходит за доли секунды.
7. Сохранённый `unplayable` → `unplayable`; диск: чтение до 20 с, защищённый → `unplayable`, не прочитан → `source_off`.
8. Окно вперёд на Mac, закрытие старого плеера, новый плеер. Диск, который оказался защищённым только здесь, — сразу `unplayable`, без окна на экране адресата.

- Фон — `paused`, `hidden`, `detached`; `inactive` и неизвестное считаются «на экране». Mac на шаге 3 фон не проверяет: на шаге 8 зовёт `front` канала `app.kinolune/window` и, если окно скрыто ещё 1 с, отвечает `background`.
- Тот же тайтл уже играет или открывается: не открывать заново, снять с паузы, новый `id` получает тот же исход.
- Одна очередь на `open` и `take`: побеждает новейший, вытесненный `open` получает `no/failed`, `take` — `ended`. Старый плеер не закрылся за 2 с → `failed`, второй не открывается.
- До шага 8 играющее не трогается. Отказ на шагах 1–7 оставляет старый фильм на экране.
- Успех: движок создан для этого запроса, ошибки нет, и длительность больше нуля либо позиция пошла вперёд без буферизации. Ошибка движка раньше → `failed`. Плеер не создан вовсе → `failed` сразу. 45 с → `failed`.
- Порядок кадров: `state` нового тайтла, затем `playing`. Названия ждать до 1 с, потом ответить и без него.
- Удалённый запуск играет стандартным движком и при выбранном Media3 (`askVersion: false`).
- `HandoffController.end` и поздний `report` закрытого плеера не трогают сессию нового.
- `source_off` отвечают только диски: их читают до закрытия старого плеера. Молчащий источник обычного файла — ошибка движка, `failed`; текст на часах тот же.
- `take` проходит те же `gate` и очередь: приложение не на экране или файл не открылся → `ended`. `take` уже играющего тайтла перематывает его на место другого устройства.
- Стрим Twitch и файл, открытый мимо медиатеки, сессии не имеют и под новым плеером остаются, как у `take` в EXT-002.
- `openHere` идёт той же очередью и с теми же шагами 1, 3, 7 и 8, без кадров.

## 5. Устройство ↔ устройство

Слова — [sync-protocol §7.7](../../api/sync-protocol.md). Тело не длиннее 4096 байт UTF-8: лишние псевдонимы отбрасываются с конца. `aliases` не больше 16, пустой список не пишется.

```json
{"v":1,"profile":"default","id":"<try>","do":"open","key":"tmdb:movie:1","aliases":["file:…"]}
{"v":1,"id":"<новый>","do":"answer","re":"<try>","at":"no","why":"not_found"}
```

## 6. Ядро (S1)

```rust
// pa-catalog, impl Catalog
/// A film or an episode the active profile sees and whose file is present; else `None`.
pub fn title_for_keys(&self, key: &MediaKey, aliases: &[String]) -> Result<Option<ItemRef>, Error>;
/// Changes when the library file is made anew: hex of `created_at_ms` of the profile with the smallest id.
pub fn library_id(&self) -> Result<String, Error>;

// pa-frb, impl CoreSync (Dart: itemKeys(itemId:), itemByKeys(key:, aliases:), libraryId())
pub struct CoreItemKeys { pub key: String, pub aliases: Vec<String> }
pub fn item_keys(&self, item_id: String) -> SyncResult<Option<CoreItemKeys>>;
pub fn item_by_keys(&self, key: String, aliases: Vec<String>) -> SyncResult<Option<String>>;
pub fn library_id(&self) -> SyncResult<String>;

// pa-ffi
#[derive(uniffi::Record)] pub struct FamilyAsk { pub device: String, pub id: String }
#[derive(uniffi::Enum)]   pub enum FamilyOpenAnswer { Opening, Playing, No { why: String } }
FamilyRemoteCommand::Open { ask: FamilyAsk, profile_ok: bool, item_id: Option<String> }
impl FamilySync { pub fn answer(&self, ask: FamilyAsk, answer: FamilyOpenAnswer) -> Result<()>; }
```

- `item_keys` и `item_by_keys`: только фильмы и серии. Сериал, трек, Twitch, негодный ключ → `None`, не ошибка.
- `listen()` сам не отказывает: разбирает `open`, сравнивает профиль (`profile_ok`), ищет `title_for_keys` (при чужом профиле не ищет, `item_id: None`) и отдаёт команду. Повтор `id`: есть сохранённый ответ — послать его ещё раз, нет — пропустить. `open` без `id` или `key` пропускается.
- `answer` сохраняет ответ по паре устройство и `id` (32 последних) и шлёт `command` только `ask.device`.
- `SyncService::stop()` очищает `visible`: после сна устройство не остаётся «в сети» по старой записи.

## 7. Apple TV (S6)

Swift-имена из UniFFI: `.open(ask:profileOk:itemId:)`, `.opening`, `.playing`, `.no(why:)`, `answer(ask:answer:)`.

```swift
// LibrarySetup
func answer(_ ask: FamilyAsk, _ answer: FamilyOpenAnswer)
// RemoteLink
var answer: ((FamilyAsk, FamilyOpenAnswer) -> Void)?
/// not_ready, picker, background or locked; nil: a title may open.
var gate: (@MainActor () -> String?)?
var openTitle: (@MainActor (_ itemID: String, _ ask: FamilyAsk) -> Void)?
func loaded(itemID: String)
func failed(itemID: String, why: String)
```

- Порядок: выключатель → `gate` → `profileOk` → `itemId == nil` → `not_found` → `opening` → открытие. Экран выбора профиля — `picker`, PIN и App Lock — `locked`.
- `answer` идёт той же последовательной очередью, что `tellPlaying`: `state` раньше `playing`.
- `openPending` ищет тайтл до `playing = nil` и `resetAll()`: отказ не закрывает играющий фильм. Вопрос хранится вместе с `pending`; вытесненный получает `no/failed`; новый замок в ожидании — его причину.
- Тот же тайтл уже открыт: снять с паузы, не открывать заново.
- `PlayCheck`: `passwordNeeded` → `password`, `unreachable` → `source_off`, `notFound` → `not_found`, `failed` → `failed`. Успех — `.loaded`, и без длительности: тогда `state` с `dur: 0` тоже шлётся. Срок 45 с. Ошибка сообщается один раз; запасной движок ошибкой не считается.
- `startAt` — `nil`: с сохранённого места.
- Источник спрашивают дважды: до закрытия старого фильма (до 20 с, молчит → `source_off`) и самим плеером. На `password` окно пароля само не открывается.
- `take` без тайтла отвечает `ended` и ничего не закрывает. `take`, вытесненный другим `take`, молчит: его `ended` прочёл бы и новый.
- Запуск видео закрывает полноэкранную музыку и плеер Twitch. Экран, который остался поверх вкладок дольше 2 с, — `failed`; старый плеер к этому времени уже закрыт.

## 8. Часы: пакет WatchRemoteKit (S5) для S4 и S7

```swift
// WatchWire.swift
public enum WatchNo: String, Sendable { case locked, starting, gone, opening, refused }
public struct WatchPrivacy: Equatable, Sendable { public var scope: String?; public var keep: Bool; public var locked: Bool }
public struct WatchDevice { /* + */ public var away: Bool }            // init(…, away: Bool = false)
public struct WatchState {
    public var player: WatchPlayer?      // nil: idle, or unknown when !known
    public var known: Bool
    public var devices: [WatchDevice]
    public var privacy: WatchPrivacy?
    public var at: Date
    public init(player: WatchPlayer?, devices: [WatchDevice] = [], known: Bool = true, privacy: WatchPrivacy? = nil, at: Date)
}
public enum WatchRequest: Equatable, Sendable {
    case refresh, key(WatchKey, device: String, times: Int), select(device: String)
    case home, list(WatchList, offset: Int), title(id: String)
    case episodes(id: String, season: Int, offset: Int), search(String)
    case art([WatchArtAsk], shape: WatchShape, max: Int)
    case devices, start(id: String, device: String, attempt: String)   // `attempt` is `try` on the wire
    public var name: String { get }
    public var arguments: [String: Any] { get }
    public var message: [String: Any] { get }
    public init?(message: [String: Any])
    /// refresh, key, select, start.
    public var carriesState: Bool { get }
    /// refresh, key, select: 8 s for Dart; the others: 15 s.
    public var dartStart: TimeInterval { get }
}
public struct WatchReply: Equatable, Sendable {
    public var version: Int; public var ok: Bool; public var no: WatchNo?; public var why: String?
    public var page: WatchPage?; public var state: WatchState?
    public init(ok: Bool, no: WatchNo? = nil, why: String? = nil, page: WatchPage? = nil, state: WatchState? = nil)
    public init(message: [String: Any], to request: WatchRequest = .refresh)
    public var message: [String: Any] { get }
}

// WatchLibraryWire.swift
public enum WatchList: String, CaseIterable, Sendable { case movies, shows, recent, favorites }
public enum WatchShape: String, Sendable { case poster, wide }          // var width: Int (180, 400); var limit: Int (14000, 30000)
public struct WatchArtAsk: Hashable, Sendable { public var id: String; public var key: String }
public struct WatchCard: Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case movie, show, episode }
    public var id: String; public var kind: Kind; public var title: String
    public var year: Int?; public var name: String?; public var season: Int?; public var episode: Int?
    public var percent: Int?; public var leftMs: Int?; public var durationMs: Int?; public var seen: Bool
    public var art: String?; public var wide: String?
}
public struct WatchHome: Equatable, Sendable { public var scope: String; public var keep: Bool; public var sections: [WatchList]; public var search: Bool; public var continuing: [WatchCard] }
public struct WatchItems: Equatable, Sendable { public var items: [WatchCard]; public var offset: Int; public var total: Int }
public struct WatchSeason: Equatable, Identifiable, Sendable { public var number: Int; public var count: Int; public var id: Int { number } }
public struct WatchTitle: Equatable, Sendable { public var card: WatchCard; public var play: WatchCard?; public var seasons: [WatchSeason] }
public struct WatchArtPage: Equatable, Sendable { public var art: [String: Data]; public var none: [String]; public var stale: [String] }
public struct WatchDevices: Equatable, Sendable { public var devices: [WatchDevice]; public var chosen: String? }
public enum WatchPage: Equatable, Sendable {
    case home(WatchHome), items(WatchItems), title(WatchTitle), art(WatchArtPage), devices(WatchDevices)
    public init?(_ message: [String: Any], for request: WatchRequest)
    public var message: [String: Any] { get }
}
```

У всех структур есть публичный почленный `init` с полями в этом порядке; необязательные поля по умолчанию `nil`, `seen` — `false`, массивы `none`, `stale`, `seasons` — пустые. В Runner занято имя `WatchArt`: в пакете такого типа нет. Файлы провода импортируют только Foundation.

```swift
// WatchRemote.swift
public enum PhoneAnswer: Equatable, Sendable { case reply(WatchReply), timedOut, unreachable, failed(Int) } // WCError code
@MainActor public protocol PhoneLink: AnyObject {
    var reachable: Bool { get }
    func ask(_ request: WatchRequest, limit: TimeInterval) async -> PhoneAnswer
}
extension WatchRemote {                                                 // rest of its API is unchanged
    public func started(_ state: WatchState?)
    /// True: the iPhone has just said what plays, or that nothing does.
    @discardableResult public func refresh() async -> Bool
}

// WatchLibrary.swift
public enum WatchTrouble: Equatable, Sendable { case phoneAway, openPhone, updatePhone, locked }
public enum WatchPhase: Equatable, Sendable { case connecting, ready, trouble(WatchTrouble) }
public enum WatchAnswer<Page: Equatable & Sendable>: Equatable, Sendable { case page(Page), gone, trouble(WatchTrouble) }
public enum WatchRefusal: Equatable, Sendable { case noFile, cannotOpen, openThere, disabled, silent; public init(why: String?) }
public enum WatchStart: Equatable, Sendable {
    case idle, turningOn(WatchDevice), started(WatchDevice), refused(WatchRefusal, WatchDevice), trouble(WatchTrouble)
}
@MainActor public final class WatchLibrary: ObservableObject {
    @Published public private(set) var phase: WatchPhase
    @Published public private(set) var home: WatchHome?
    @Published public private(set) var start: WatchStart
    /// Grows when everything is wiped: open pages go back to Home.
    @Published public private(set) var epoch: Int
    /// Keys whose title has another picture by now: a page that shows one reads itself again, once.
    @Published public private(set) var staleArt: Set<String>
    public init(link: PhoneLink, remote: WatchRemote, cache: WatchCache, now: @escaping () -> Date = Date.init)

    // From WatchLink
    public func activated(_ context: WatchState?)     // privacy, then the cache, then the player
    public func received(_ state: WatchState)         // privacy, then remote.received
    public func reachabilityChanged() async

    // From the screens
    public func refreshHome() async
    public func list(_ of: WatchList, offset: Int) async -> WatchAnswer<WatchItems>
    public func title(_ id: String) async -> WatchAnswer<WatchTitle>
    public func episodes(_ show: String, season: Int, offset: Int) async -> WatchAnswer<WatchItems>
    public func search(_ text: String) async -> WatchAnswer<WatchItems>
    public func devices() async -> WatchAnswer<WatchDevices>
    public func art(_ card: WatchCard, _ shape: WatchShape) async -> Data?
    public func play(_ card: WatchCard, on device: WatchDevice) async
    public func closeStart()
}
// WatchCache.swift
@MainActor public final class WatchCache { public init(directory: URL? = nil) } // nil: Library/Caches/watch
```

- `WatchLink` ставит `library` слабой ссылкой и передаёт всё ей; `remote.received` он сам не зовёт. Приватность из ответов с `state` доходит до `WatchLibrary` внутри пакета. Кэш не показывается до `activated`.
- Кэш: `home.json` (последняя `home`, даты и порядок картинок) и файлы JPEG. Пишется только при `keep:true`; картинки живут 30 дней, вместе не больше 20 МБ. Даты файлов не читаются.
- Файлы кэша на часах закрыты полной защитой (`complete`): пока часы заблокированы, они не читаются.
- До первого живого `home` `art` отдаёт только сохранённое, а за остальным ждёт этого ответа или возвращения iPhone. Ждущий запрос снимает отмена задачи (`.task(id:)` ячейки). Начать фильм можно только со страницы, полученной живьём: `play` берёт карточку из `title` или `episodes`.
- Беды: `unreachable` → `phoneAway`; старая версия → `updatePhone`; `locked` → `locked`; `starting`, `timedOut`, `failed` → один повтор, затем `openPhone`. С кэшем `phase` остаётся `ready`.
- `play`: у каждого нажатия свой `try`; повторяется он только внутри одного запуска, пока открыт его экран. Закрытый экран запуска вопрос прекращает, и следующее нажатие — новый `try`, даже на тот же тайтл: ответ на старый мог бы говорить о плеере, которого уже нет. Второй раз фильм не откроется: адресат присоединяет новый `id` к тому же тайтлу (§4). Нажатие во время того же запуска ничего не делает. `opening`, `starting`, `timedOut`, `failed` → повтор с тем же `try`, `refresh` вместо него не нужен. `unreachable` дольше 5 с → `trouble(.phoneAway)`. 60 с без исхода → `cannotOpen`, если было `opening`, иначе `silent`. `locked` → `trouble(.locked)`, стирание и один `remote.refresh()`: фильм мог открыться. `gone` → `refused(.noFile, …)`.
- `started` ставится, когда `remote.player` — этого устройства, либо через 10 с после `ok:true` без него.

**Экраны (S7).** Корень — медиатека. Пульт открывается сам: один раз при появлении приложения, если что-то играет и открыт корень (вывод «ничего не играет» делается только из ответа на `refresh`: контекст мог остаться с прошлого раза), и на `started` с непустым `remote.player`; строка «Сейчас играет» ведёт к нему с главного экрана. Пульт закрывается в медиатеку, только если уже показал плеер и плеер исчез. `started` без плеера возвращает на страницу тайтла. Экран запуска можно закрыть (`closeStart()`): фильм при этом может включиться. На `epoch` навигация сбрасывается к корню, но открытый пульт остаётся: он показывает плеер, а не медиатеку. Название рисуется поверх широкого кадра (на нём надписи нет) и на пустой плитке, поверх постера — нет; VoiceOver читает его всегда. Заголовок «Не дома» — только при `away:true`.

Опрос: `refreshHome()` и `remote.refresh()` при выходе на экран, дальше `remote.refresh()` каждые 10 с. Пока показано «Откройте Kinolune на iPhone» из-за молчания, так же повторяется и `refreshHome()`. Возврат к корню перечитывает его.

Список, который перечитывают (`staleArt`, пропавший тайтл, возврат к сериям), остаётся на экране, пока не придёт столько же строк, сколько в нём было: длина и место не меняются.

### Циферблат (EXT-003)

- `show`, который меняет видимое на циферблате (`WatchState.wakes`), iPhone шлёт и через `transferCurrentComplicationUserInfo`: тот же словарь §1.5. Последние пять передач дня — только чтобы скрыть название.
- Приложение часов пишет `WatchNowRecord` в `now.json` в App Group `group.app.kinolune.watch`; виджет `now` только читает. Порядок — по `at`, свежесть — по `seen`.
- `keep:false`, `locked:true`, состояние без приватности и `unknown` другого `scope` пишут запись без названия. Нет `scope` — нет новости о профиле.
- `kinolune://remote` открывает пульт.

## 9. Проверки на стыках

Каждая часть пишет свои тесты; эти обязательны, потому что ловят расхождение частей.

| Часть | Тест |
|---|---|
| S1 | ключ фильма находит его в другой базе с другими номерами; скрытый от профиля — `None`; повтор `id` получает сохранённый ответ; ответ слышит только спросивший; `stop()` очищает `visible` |
| S2 | `ended` старого плеера — не ответ; два `id` на один тайтл — один плеер; два спросивших — один плеер и два окончательных ответа; диск, который не отвечает, не задерживает `opening`; движок с длительностью 0 — успех; `state` раньше `playing`; `answer` не подтверждает клавишу; диск, защищённый при открытии, — сразу `unplayable` без окна |
| S3 | в ответах нет `null`, путей, `127.0.0.1` и `://`, кроме `files` у `art`; холодный старт с запросом медиатеки не шлёт `idle`; `sync.start()`, который не заканчивается, не мешает медиатеке, а `start` отвечает `starting` в срок; включённый App Lock без плеера шлёт `keep:false, locked:true`; замок между `title` и `start`; детский профиль; `watch_last_device` не пишется — фильм всё равно `ok` |
| S4 | ответ `art` целиком не больше `max`; нечитаемая картинка — в `none` |
| S5 | провод проходит через настоящий property list; контекст часовой давности с `keep:false` стирает файлы до первого кадра; потерянный ответ `start` повторяется с тем же `try`; `playing` раньше `state` не закрывает пульт; закрытый и повторный запуск — разные `try`; бюджет картинок восстанавливается |
| S6 | отказ не закрывает играющий фильм; `loaded` и ошибка сообщаются один раз; порядок причин |
| S7 | строки трёх языков совпадают по ключам и значениям; стирание закрывает медиатеку и оставляет пульт; старый `idle` не мешает пульту открыться; перечитанный список не короче прежнего; каждый ответ выдуманного iPhone проходит через провод |

У `WatchBridge.swift` своих тестов нет: один ответ, таймер 23 с и фоновая задача проверяются только на паре.

Настоящая пара нужна для скорости, диктовки, размера ответа и сна NAS: `docs/checks/ios/EXT-005.md`.
