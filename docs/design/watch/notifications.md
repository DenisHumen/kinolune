<!-- SPDX-License-Identifier: MPL-2.0 -->

# Apple Watch: уведомления и «сейчас играет» (EXT-003)

Проект; код написан 2026-12-23 и ещё не собирался, отличия — §11. Основа — [контракт часов](contract.md) (EXT-005): запуск фильма, выбор устройства, замок и тексты отказов берём оттуда. Серверов проекта здесь нет.

Пометка «проверить» — в документации и заголовках SDK это написано или следует из них, но на устройстве не проверено. Полный список — §9.

## 1. Что получит пользователь

- Скачалось или вышла следующая серия сериала, который он смотрит, — уведомление на часах с кнопками «На телевизоре» и «Через час».
- Канал в эфире — уведомление на часах с кнопкой «Не уведомлять о канале».
- Не получилось включить — второе короткое уведомление с причиной. Получилось — тишина: фильм на экране.
- На циферблате и в стопке виджетов — что играет; касание открывает пульт.

## 2. Как это устроено у Apple

| Факт | Следствие |
|---|---|
| Уведомление приходит на одно устройство: iPhone разблокирован и включён — на него; иначе на часы, если они на руке и разблокированы | Отдельного кода «показать на часах» нет. Пока человек смотрит в iPhone, часы молчат |
| Кнопка `foreground` выполняется там, где её нажали. Кнопка без `foreground` — на устройстве, для которого было уведомление | Кнопки без `foreground`: их выполнит iPhone, часам ничего не нужно |
| Категории с кнопками задаёт приложение iPhone | Приложение часов ничего не регистрирует |
| Кнопку можно нажать при заблокированном iPhone. Система запускает приложение в фоне и вызывает `userNotificationCenter(_:didReceive:withCompletionHandler:)` | Данные приложения и Keychain после первой разблокировки доступны. `authenticationRequired` не ставим: с часов iPhone не разблокировать |
| Время в фоне конечно, точного числа Apple не обещает | Свой предел 24 с, `beginBackgroundTask` и его обработчик конца |
| Двойное касание пальцами жмёт первую неразрушающую кнопку | Первой стоит «На телевизоре» |
| Остановленное системой приложение ничего не проверяет | Ограничение ADR-0057 остаётся, и настройки говорят о нём (§6) |

Отсюда честный вывод: iPhone в кармане с остановленным Kinolune не узнает ни об эфире, ни о серии. Уведомление дойдёт до часов, пока приложение живо с погашенным экраном: идёт загрузка (NET-022), играет музыка или приложение разбудили часы.

## 3. Уведомления

### 3.1. Что есть и чего нет

| Событие | Сегодня на iPhone | Станет |
|---|---|---|
| Канал в эфире (TWI-009) | системное и баннер | системное с кнопкой, кадром и тихими часами |
| Запись эфира готова (TWI-035) | системное и баннер | без изменений, без кнопок |
| Загрузка фильма или серии готова | только баннер | системное, если приложение не на экране |
| Новая серия | только баннер | системное, если приложение не на экране (§3.3) |
| Новый фильм, пачка файлов, трек | баннер | без изменений |

**Находка в текущем коде.** `AppDelegate` не назначает себя `UNUserNotificationCenter.delegate`. Плагин `flutter_local_notifications` 23.0.2 требует этого в README и сам не делает; в движке Flutter класс `UNUserNotificationCenter` не упоминается вовсе (таблица импортов `Flutter.framework`). Значит, `willPresent` и `didReceive`, в том числе из SUB-013, на iOS, скорее всего, не вызываются, и касание уведомления только открывает приложение. Исправляется первым шагом: без этого не работает ни одна кнопка.

### 3.2. Кнопки

| Категория | Кнопки по порядку | Когда |
|---|---|---|
| `title.tv` | `tv`, `later` | один фильм или серия, в семье есть телевизор |
| `title` | `later` | то же, телевизора в семье нет |
| `live` | `mute` | один канал в эфире |
| нет | — | группа каналов, несколько загрузок, запись эфира, нейтральный текст |

**Почему у эфира нет «На телевизоре».** Команда `open` принимает ключи тайтла, а `item_keys` для Twitch ничего не возвращает. Кадр `link` (ADR-0251) телевизор не слушает, на телефоне и компьютере он только показывает карточку. Кнопка была бы обманом. Нужна отдельная задача: команда «открыть канал» с ответом, как у `open`.

**Почему у эфира нет «Через час».** Через час надпись «в эфире» может быть неправдой, а проверить некому.

**Почему «Через час», а не «Позже».** Кнопка говорит, что будет.

| Строка | en | ru | uk |
|---|---|---|---|
| `noticeActionTv` | On the TV | На телевизоре | На телевізорі |
| `noticeActionLater` | In an hour | Через час | Через годину |
| `twitchLiveNotificationMute` (есть) | Mute channel | Не уведомлять о канале | Не сповіщати про канал |

### 3.3. Тексты и условия

| Событие | Заголовок | Текст |
|---|---|---|
| загрузка, одна | название | `noticeDownloadOffline` (есть) |
| загрузка, несколько | `noticeDownloadsOffline(n)` (есть) | `noticeDownloadOffline` |
| загрузка, названия скрыты (§5) | `noticeDownloadOffline` | — |
| новая серия | название сериала | `noticeNewEpisode` (есть) |

Общие условия системного уведомления о тайтле: iOS, первая настройка пройдена, `AppLifecycleState` не `resumed`, разрешение уже дано.

**Загрузка.** Там же, где баннер: `NoticeFeeds._downloaded`, с его проверкой `off.isVisible(d)` и счётом `_ready`. Один постоянный номер уведомления: вторая загрузка заменяет первую. Дорожки (`t…`) считаются, кнопок не получают. На другие устройства не уходит: файл лежит только на этом iPhone, поэтому отправитель — `services.localNotifier`, а не `notifier` с `PushRelay`.

**Новая серия.** Приложение узнаёт о ней само и локально: `recentlyAdded` после сканирования или наблюдения за папкой. Уведомляем только о серии, которую человек ждёт:

1. у сериала есть прогресс хотя бы по одной серии;
2. `showContinueTarget(эпизоды)` — серия из этой пачки, то есть всё до неё досмотрено;
3. об этой серии ещё не говорили; за одну пачку не больше трёх сериалов, новые первыми.

Так импорт целой папки не засыпает часы, а кнопка включает ровно названную серию. Профиль с ограничениями таких уведомлений не получает — правило `NoticeFeeds._onRecent`.

**Звук.** Тихие часы (`kLiveQuietHoursKey`) действуют и здесь: `presentSound: false`, `InterruptionLevel.passive`.

**Разрешение.** Спрашиваем один раз, когда человек при открытом приложении поставил первую загрузку. Из фона и ради серий не спрашиваем. `PluginLiveNotifier._ready == false` сегодня держится до перезапуска; на iOS перед показом перечитываем `checkPermissions()`, иначе разрешение, данное позже в настройках, не заметим.

### 3.4. Что лежит в уведомлении

`payload` — ссылка, которую приложение уже понимает (`AppLink.parse` не смотрит на лишние параметры):

```text
kinolune://item/e40?s=<scope>      тайтл; s — чья медиатека (contract §3)
kinolune://twitch/live/<login>     эфир, как сейчас
kinolune://downloads               нейтральное или несколько загрузок
```

Номер — `liveNoticeId('download')` и `liveNoticeId('episode-<showId>')`. Плагин хранит строку в `userInfo["payload"]`, номер — в `request.identifier`.

Касание без кнопки: на iPhone — страница тайтла или загрузки, на часах — §3.7.

### 3.5. «На телевизоре» по шагам

Отвечает Swift, а не плагин: на кнопку без `foreground` плагин поднимает второй `FlutterEngine` и сразу говорит системе «готово». Второй движок открыл бы ту же базу и очередь загрузок (ADR-0261: один движок, одна очередь).

```text
часы: «На телевизоре»
 └ iOS → AppDelegate.didReceive → NoticeActions.take            0 с
     ├ beginBackgroundTask, предел 24 с
     ├ Dart слушает? иначе startEngineIfNeeded                  до 15 с
     └ канал watch_remote: notice {do:tv, id, scope, try, leftMs}   leftMs ≤ 22 с
         ├ gate, scope, startable                               замок и профиль
         ├ _wake: соединения семьи                              до 3 с
         ├ телевизор: последний → свободный → первый
         └ _start с тем же try → _ask                           до leftMs − 2,5 с
     ├ {ok:true}        → тишина
     ├ {ok:false, say}  → уведомление с тем же номером
     └ нет ответа       → запасная строка
     completionHandler, endBackgroundTask                       не позже 24 с
```

**Какой телевизор.** Из `_devices(_players, start: true)` берём только `kind == 'tv'`:

1. последний, на котором запускали (`lastDevice()`), если он в сети;
2. тот, где ничего не играет;
3. первый по списку.

Это не порядок `_whereTo` («сначала тот, где играет»). Там человек видит устройство на экране и может сменить его, здесь подтверждения нет, поэтому чужой фильм прерываем в последнюю очередь. Компьютер, планшет и этот iPhone не выбираем: на кнопке написано «телевизор».

**Один `try` на нажатие** — UUID из Swift. Повторов со стороны Swift нет: `_ask` сам переспрашивает устройство до конца срока, телевизор узнаёт повтор по `try` и не открывает фильм дважды.

**Фильм включился** — `_open` сам запоминает устройство (`startedOn`) и рассказывает часам о плеере.

### 3.6. Неудача

Уведомление с тем же `identifier` и теми же кнопками, заголовок — название, текст — одна строка. Кнопка «На телевизоре» на нём работает как «ещё раз». Приходит туда же: iPhone заблокирован — на часы.

| Ответ | en | ru | uk |
|---|---|---|---|
| телевизора нет в сети | Open Kinolune on the TV | Откройте Kinolune на телевизоре | Відкрийте Kinolune на телевізорі |
| `refused` + `why` | пять текстов contract §1.7 | | |
| `opening`: время вышло, ответа нет | %@ is taking long to start | «%@» долго включает | «%@» довго вмикає |
| `gone`: файла нет или медиатека другая | Not in the library any more | Этого уже нет в медиатеке | Цього вже немає в медіатеці |
| `locked`, `starting`, молчание Dart | Open Kinolune on iPhone | Откройте Kinolune на iPhone | Відкрийте Kinolune на iPhone |

«Долго включает» — единственный честный текст: команда ушла, и фильм ещё может включиться. Писать «не вышло» нельзя.

Запасную строку («Откройте Kinolune на iPhone») Swift не переводит. Dart отдаёт её в `ready`, Swift хранит в файле `notice-fallback.txt` в Application Support, без `UserDefaults`. При `locked` и смене профиля в заголовке не название, а «Kinolune», и нет ни кнопок, ни ссылки на тайтл (§5).

### 3.7. «Через час», «Не уведомлять» и касание

- **«Через час»** — только Swift, Dart не нужен. То же содержимое с тем же `identifier`, `UNTimeIntervalNotificationTrigger(timeInterval: 3600, repeats: false)`. Вложения убираем: файл доставленного уведомления принадлежит системе. `completionHandler` — после ответа `add`. Ошибка `add` — запасная строка.
- **«Не уведомлять»** — через Dart: `liveNotifications.muteChannel(login)`. Удалось — тишина. Нет — запасная строка: иначе человек уверен, что канал замолчал.
- **Касание на часах.** Если приложение часов установлено, оно открывается и получает `UNNotificationDefaultActionIdentifier`. Для `kinolune://item/…` открываем страницу тайтла: `Route.title(WatchCard(id:kind:title:))`, вид — по первой букве (`m`, `e`), остальное дочитает `TitleModel`. Для прочего — обычный старт.

## 4. «Сейчас играет» на циферблате

Расширение WidgetKit в приложении часов. Данные даёт само приложение часов через App Group; сети у виджета нет.

### 4.1. Виды

`accessoryRectangular` — циферблат и стопка виджетов. Обложек нет: они не нужны, чтобы узнать фильм, и раздувают то, что лежит на часах.

```text
           играет              на паузе            нейтральный
rectangular
         ┌──────────────────┐ ┌──────────────────┐ ┌──────────────────┐
         │ Огни гавани      │ │ Огни гавани      │ │ (K) Пульт        │
         │ ▶ Гостиная       │ │ ⏸ Гостиная       │ │                  │
         │ ━━━━━━━───────── │ │ ━━━━━━━───────── │ │                  │
         └──────────────────┘ └──────────────────┘ └──────────────────┘

circular      ╭━━━╮                ╭━━━╮                ╭───╮
              ┃ ▶ │                ┃ ⏸ │                │ K │
              ╰───╯                ╰───╯                ╰───╯
           кольцо — прогресс    кольцо стоит           без кольца

corner         ▶                    ⏸                    K
             ╱ ━━━━───            ╱ Огни гавани        ╱ Пульт
           дуга — прогресс      дуга — название       дуга — слово

inline    ▶ Огни гавани         ⏸ Огни гавани         K Пульт
```

Четвёртый вид — «давно не слышали»: как «играет», но без значка и прогресса, только название и устройство (`circular` и `corner` — нейтральные).

### 4.2. Что показывать

| Состояние | Вид |
|---|---|
| играет, слышали не больше 15 мин назад | играет, прогресс идёт сам |
| играет, слышали давно, фильм ещё не должен кончиться | название и устройство |
| пауза, до 2 ч | пауза |
| ничего не играет | нейтральный |
| скрыто: замок, PIN, `keep:false`, другой профиль | нейтральный |
| неизвестно, данные устарели, файла нет | нейтральный |

Нейтральный вид один и тот же нарочно: по циферблату нельзя понять, что у человека включён замок. «Ничего не играет» не пишем: часы этого не знают наверняка, а слово «Пульт» правдиво всегда.

Названия помечены `privacySensitive()`: на заблокированных часах система их закрывает.

### 4.3. Как старое исчезает

У записи два времени:

- `at` — когда iPhone узнал состояние. По нему порядок и часы прогресса;
- `seen` — когда состояние подтвердили в последний раз. Пришло само — `at`; пришло удачным ответом на вопрос часов — «сейчас». Без `seen` фильм, который час играет без перемен, выглядел бы устаревшим: iPhone не повторяет то же состояние.

Все смены вида рассчитаны заранее, приложение для них не будят:

```text
играет:  [сейчас: играет] → [seen + 15 мин: название] → [конец фильма: нейтральный]
пауза:   [сейчас: пауза]  → [seen + 2 ч: нейтральный]
```

Конец — `at + (durationMs − positionMs) / rate`, не дальше `seen + 4 ч`; длина неизвестна — `seen + 2 ч`. Если конец раньше 15 минут, среднего шага нет. Прогресс рисует `ProgressView(timerInterval:countsDown:)` от `at − positionMs / rate` до конца, поэтому записи на каждую минуту не нужны. `at` из будущего считаем текущим временем.

### 4.4. Как новое приходит

| Путь | Когда |
|---|---|
| ответ iPhone | приложение часов на экране; обновления виджета в это время не тратят лимит |
| `updateApplicationContext` | как сейчас; система доставит, когда сочтёт нужным |
| `transferCurrentComplicationUserInfo` | виджет стоит на циферблате (`isComplicationEnabled`); будит приложение часов |

Лимит третьего пути маленький, поэтому только для видимых перемен: другой тайтл, другое устройство, играет или пауза, начало или конец, скрыть. Громкость, перемотка и список устройств не в счёт. Последние пять передач держим для «скрыть». Когда `remainingComplicationUserInfoTransfers == 0`, не вызываем: система положила бы сообщение в обычную очередь.

Стопка виджетов `isComplicationEnabled` не включает: там виджет обновляют первые два пути.

**Предел.** iPhone узнаёт о плеере, только пока его приложение не спит. Включили фильм пультом телевизора, iPhone в кармане — на циферблате останется «Пульт». Касание откроет пульт, а он спросит iPhone и покажет, что играет. В стопке то же самое точнее показывает Live Activity (UI-050), если она запущена.

### 4.5. Касание

`widgetURL(kinolune://remote)` → `onOpenURL` → `Router.openRemote()`. Пульт сам умеет «iPhone не рядом» и «Ничего не играет». Тот же путь для Live Activity: ключ `WKSupportsLiveActivityLaunchAttributeTypes` со значением `RemoteActivityAttributes` открывает по касанию приложение часов, а не «Открыть на iPhone».

## 5. Замок, PIN и детский профиль

Правило EXT-005: названия покидают приложение, только если `gate == null && mayLeaveApp`. `mayLeaveApp` ложно при включённом App Lock и у профиля со своим PIN.

| | Можно | Нельзя (`mayLeaveApp == false` или `gate`) |
|---|---|---|
| загрузка | название и кнопки | «Загружено: доступно без сети», без кнопок |
| новая серия | название и кнопки | не показываем |
| виджет | название | нейтральный, в файле только «скрыто» и время |
| эфир | как сейчас | как сейчас: имя канала (вопрос владельцу, §10) |

- **Личное за паролем.** Перед показом и перед запуском — `WatchLibrary.startable(id)`: закрытый тайтл `library.item` не отдаёт. Вернулось `null` — нейтральный текст или ничего.
- **Детский профиль.** Без новых серий; о загрузках — только то, что профиль видит. «На телевизоре» проходит тот же `startable`, а на телевизоре действуют правила его профиля.
- **Сменился профиль или закрылся замок.** Уже показанные и отложенные уведомления о тайтлах удаляются. Делает Swift в `WatchBridge.show`: там и так первыми видны `scope`, `keep`, `locked`. Удаляем всё с `kinolune://item/`, если `keep == false`, `locked` или `s` не совпал. То же при старте, поэтому след прошлого процесса не остаётся.
- **Нажали на старое уведомление.** `scope` сверяет и Dart: не совпал — `gone`, заголовок «Kinolune».
- **Виджет.** Запись «скрыто» хранит `at`, и опоздавшее старое «играет» её не перезапишет.

## 6. Настройки

Новых экранов нет. Под существующим переключателем «в эфире» на iOS одна строка вместо `settingsTwitchLiveIos`:

| en | ru | uk |
|---|---|---|
| Arrive while Kinolune runs; iOS may stop it | Приходят, пока Kinolune работает; iOS может его остановить | Надходять, поки Kinolune працює; iOS може його зупинити |

Нынешняя строка («только пока Kinolune открыт…») неточна: с погашенным экраном во время музыки или загрузки уведомления приходят. Общий выключатель загрузок и серий — системный, в настройках iOS. На часах — приложение Watch, «Уведомления», там же, где у всех.

## 7. Подписи

### 7.1. Канал `app.kinolune/watch_remote`

```text
Dart → Swift  ready  {fallback: String}                     было без аргументов
Swift → Dart  notice {do:'tv', id, scope, try, leftMs}   → {ok:true} | {ok:false, no, why?, say, bare?}
Swift → Dart  notice {do:'mute', login, leftMs}          → {ok:true} | {ok:false, no:'starting'}
```

`say` — готовая строка из §3.6. `bare: true` — в заголовке «Kinolune» вместо названия. Слова между часами и iPhone (`WatchWire.version`) не меняются.

### 7.2. Dart (`clients/flutter/app`)

```dart
// lib/notices/notifier.dart
@immutable
class TitleNotice {
  const TitleNotice({
    required this.id,
    required this.title,
    this.body,
    required this.payload,
    this.buttons = TitleButtons.none,
    this.quiet = false,
  });
  final int id;
  final String title;
  final String? body;
  final String payload;
  final TitleButtons buttons;
  final bool quiet;
}

enum TitleButtons { none, later, tvAndLater }

/// A platform that shows [TitleNotice]s (iOS).
abstract interface class TitleNotifier {
  Future<bool> mayShow(); // never asks
  Future<void> showTitle(TitleNotice notice);
}
// SystemNotice: + final TitleNotice? item;
// LocalNotifier.show: item != null && platform is TitleNotifier → showTitle

// lib/notices/title_notices.dart
class TitleNotices {
  TitleNotices(this.services, {bool? supported, bool Function()? away});
  /// The item ids of the card, as `NoticeFeeds._ready`.
  Future<void> downloaded(Set<String> itemIds, String title);
  Future<void> episodes(List<LibraryItem> batch);
  /// The first download, with the app in front.
  Future<void> askOnce();
  void profileChanged();
}
String titleNoticePayload(String itemId, String scope);
/// The episode of [batch] the user waits for; null: none.
ShowEpisode? awaitedEpisode(List<ShowEpisode> show, Set<String> batch);

// lib/remote/watch_remote.dart
//   _onCall: case 'notice' => _notice(args, time)
Future<Map<String, Object?>> _notice(Map args, _Deadline time);
@visibleForTesting
static String? noticeTv(
  List<Map<String, Object?>> devices, {String? last});
@visibleForTesting
static String refusalText(AppLocalizations l, String? why, String device);

// lib/remote/watch_library.dart
AppLocalizations get l10n;
Future<void> muteChannel(String login);

// lib/twitch/live_notifications_platform.dart
const kTitleTvCategory = 'title.tv', kTitleCategory = 'title', kLiveCategory = 'live';
const kNoticeActionTv = 'tv', kNoticeActionLater = 'later';
List<DarwinNotificationCategory> noticeCategories(AppLocalizations l);
//   PluginLiveNotifier implements RichLiveNotifier, TitleNotifier
//   liveNotificationDetails: + iOS: DarwinNotificationDetails(
//     categoryIdentifier: single ? kLiveCategory : null, threadIdentifier: 'live',
//     presentBanner: false, presentList: true, …)
```

`presentBanner: false` относится только к открытому приложению: после §3.1 iOS начнёт показывать уведомление и там, а рядом уже есть свой баннер. То же `iOS:` получает простой `show` (запись эфира): у неё баннер тоже есть. `showAppNotice` и ввод с телефона остаются видимыми. Кнопки — `DarwinNotificationAction.plain` без опций. `iOS:` получает свои `DarwinInitializationSettings` с `notificationCategories`; macOS остаётся на `_quietStart`. Второй вызов `initialize` из `remote_input_platform.dart` категорий не передаёт, а пустой список плагин не применяет.

### 7.3. Swift, iPhone (`ios/Runner`)

```swift
// NoticeActions.swift
/// What a button means, without the system: tested as it is.
enum NoticePlan: Equatable {
  case tv(id: String, scope: String), later, mute(login: String)
  /// Nil: not ours, the plugin takes it.
  init?(action: String, payload: String?)
}

final class NoticeActions {
  static let shared = NoticeActions()
  static let limit: TimeInterval = 24
  static let laterAfter: TimeInterval = 3600
  /// From Dart, in its language; kept for a start without Dart.
  var fallback: String { get set }
  /// True: it calls `done` itself.
  func take(_ response: UNNotificationResponse, done: @escaping () -> Void) -> Bool
  /// Takes back the notices of titles these rules do not allow.
  func apply(_ rules: WatchPrivacy)
  static func stale(_ payload: String?, _ rules: WatchPrivacy) -> Bool
}

// WatchBridge.swift
/// Asks Dart for something the watch did not send; nil: no answer in time.
/// Holds the process until then. `done` is called once, on the main thread.
func ask(
  _ method: String, _ arguments: [String: Any], limit: TimeInterval,
  _ done: @escaping ([String: Any]?) -> Void)

// AppDelegate.swift
//   didFinishLaunching, before super: UNUserNotificationCenter.current().delegate = self
//   didReceive: if NoticeActions.shared.take(response, done: completionHandler) { return }
```

`WatchBridge.show` зовёт `NoticeActions.apply` до проверки «часы сопряжены»: правило нужно и без часов.

### 7.4. Swift, общее и часы

```swift
// WatchRemoteKit/WatchWire.swift — compiled into the iPhone app too
extension WatchState {
  /// Worth a wake-up of the watch: what a complication shows has changed.
  /// `left`: transfers left today; the last `reserve` are for hiding.
  public func wakes(after old: WatchState?, left: Int, reserve: Int = 5) -> Bool
}

// WatchRemoteKit/WatchNow.swift
public struct WatchNow: Codable, Equatable, Sendable {
  public var title: String
  public var device: String
  public var playing: Bool
  public var rate: Double
  public var positionMs: Int
  public var durationMs: Int
}

public struct WatchNowRecord: Codable, Equatable, Sendable {
  public static let version = 1
  public var v: Int
  public var at: Date
  public var seen: Date
  /// Nil: nothing plays, or it is hidden. The two are not told apart.
  public var now: WatchNow?
  /// Whose it is: `WatchPrivacy.scope`.
  public var scope: String?
  /// Nil: an unknown state of the same profile changes nothing. Hidden when
  /// the state is locked, may not be kept, has no privacy (an old iPhone
  /// app) or is unknown and of another profile.
  public init?(_ state: WatchState, seen: Date, after old: WatchNowRecord?)
}

public enum WatchNowFace: Equatable, Sendable {
  case playing(WatchNow, ClosedRange<Date>?), paused(WatchNow), title(WatchNow), remote
}

extension WatchNowRecord {
  public func faces(from date: Date) -> [(date: Date, face: WatchNowFace)]
}

@MainActor
public final class WatchNowStore {
  public static let group = "group.app.kinolune.watch"
  public static let file = "now.json"
  /// Nil without the App Group: the widget stays neutral.
  public static func shared() -> WatchNowStore?
  public init(directory: URL, changed: @escaping @MainActor () -> Void = {})
  /// Older than what is kept: dropped. `confirmed`: an answer just now.
  public func take(_ state: WatchState, confirmed: Bool, now: Date)
  public nonisolated static func read(_ directory: URL) -> WatchNowRecord?
}

// WatchLibrary: init(link:remote:cache:face:now:), face: WatchNowStore? = nil
//   activated, received → take(confirmed: false)
//   heard(reply)        → take(confirmed: reply.ok)

// WatchApp/Sources/WatchLink.swift
//   session(_:didReceiveUserInfo:) → receive
func drained(within limit: TimeInterval = 5) async   // WCSession.hasContentPending

// WatchApp/Sources/NoticeTaps.swift
final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
  nonisolated static func card(payload: String?, title: String) -> WatchCard?
}

// WatchApp/Widget/NowWidget.swift
struct NowWidget: Widget            // StaticConfiguration, kind "now"
struct NowProvider: TimelineProvider // policy: .never
```

`take` пишет файл и зовёт `WidgetCenter.shared.reloadTimelines(ofKind: "now")` (замыкание `changed`), только если изменились `at`-порядок и видимое: `now` без учёта хода времени. Одно подтверждение того же фильма перезаписывает `seen` не чаще раза в 5 минут. Файл — с защитой `completeUntilFirstUserAuthentication`: виджет рисуется и на заблокированных часах.

`TimelineEntryRelevance`: играет — 1, остальное — 0. Название в галерее виджетов — то же слово «Пульт» (Remote).

`KinoluneWatchApp` добавляет `.backgroundTask(.watchConnectivity) { await link.drained() }`, `.onOpenURL` и делегата уведомлений в `init`.

## 8. Файлы и шаги

Каждый шаг полезен сам по себе и проверяется отдельно.

| Шаг | Файлы |
|---|---|
| **1. Делегат и кнопка эфира** | `ios/Runner/AppDelegate.swift`, `NoticeActions.swift` (новый), `WatchBridge.swift`, `project.pbxproj`; `live_notifications_platform.dart`, `watch_remote.dart`, `watch_library.dart`; строка настроек в `app_{en,ru,uk,en_XA}.arb` |
| **2. Загрузка и серия** | `notifier.dart`, `title_notices.dart` (новый), `notice_feeds.dart`, `app.dart` (касания `kinolune://item/…` и `kinolune://downloads`: сейчас `_onNotificationTap` их не знает), `live_notifications_platform.dart`, arb |
| **3. «На телевизоре», «Через час»** | `watch_remote.dart`, `NoticeActions.swift`, arb |
| **4. Виджет** | `WatchRemoteKit/WatchNow.swift` (новый), `WatchWire.swift`, `WatchLibrary.swift`; `WatchApp/Widget/*` (новые), `project.yml` (цель `WatchNow`, `app.kinolune.watchkitapp.now`, App Group у обеих целей), `Sources/KinoluneWatchApp.swift`, `WatchLink.swift`, `NoticeTaps.swift` (новый), строка «Remote» в трёх `.lproj`; `WatchBridge.swift` (`transferCurrentComplicationUserInfo`) |
| **5. Сборка и документы** | `packaging/app/ios/embed-watch.sh`: версии и в `WatchApp.app/PlugIns/*.appex`; подпись `appex` → `WatchApp.app` → `Runner.app`; `packaging/app/ios/README.md`, `WatchApp/README.md`, ADR, `docs/checks/ios/EXT-003.md` |

`PrivacyInfo.xcprivacy` нужен и расширению; `UserDefaults` и дат файлов не читаем.

### Тесты

| Где | Что |
|---|---|
| `test/title_notices_test.dart` | на экране — ничего; вторая загрузка заменяет первую и теряет кнопки; трек без кнопок; `mayLeaveApp == false` — без названия и кнопок, серии нет; детский профиль; закрытое личное; серия не из ожидаемых; импорт 40 серий — одно; тихие часы; без разрешения не спрашивает; нет телевизора — категория `title` |
| `test/watch_remote_test.dart` | `noticeTv`: последний, свободный, первый, никогда не компьютер; `notice` при `gate`, чужом `scope`, пустой семье; тот же `try` доходит до `askToOpen`; каждый `RemoteNo` даёт непустую строку; срок вышел — `opening`; `mute` |
| `test/notifier_test.dart` | категории: ни у одной кнопки нет опций; порядок; уведомление о загрузке не уходит в `PushRelay` |
| `RunnerTests/NoticeActionsTests.swift` | `NoticePlan` для каждой пары кнопки и ссылки, мусор — `nil`; `stale`: замок, `keep:false`, другой `scope`, эфир не трогаем |
| `WatchNowTests.swift` | три вида и их сроки; `rate` 1,5; длина 0; конец раньше 15 мин; `at` из будущего; опоздавшее «играет» после «скрыто»; `unknown` не стирает, но с `keep:false` или другим `scope` стирает; без `privacy` — скрыто; `seen` после ответа; битый файл; повтор не дёргает `changed` |
| `WatchWireTests.swift` | `wakes`: громкость и перемотка — нет; пауза — да; резерв только для «скрыть»; 0 — никогда |
| `WatchAppTests` | `NoticeTaps.card`; `kinolune://remote` открывает пульт из любой страницы; строки трёх языков |

## 9. Проверка проекта вторым взглядом

Второй проход: что было неверно в первом варианте и что изменилось.

| Нашлось | Исправлено |
|---|---|
| Кнопки через плагин поднимают второй движок | Ответ разбирает Swift до `super` |
| Без делегата центра уведомлений кнопки не вызовутся | Шаг 1 |
| С делегатом iOS покажет эфир поверх открытого приложения, рядом с нашим баннером | `presentBanner: false` |
| `_whereTo` берёт сначала играющий экран: кнопка на руке прервала бы чужой фильм или включила рабочий компьютер | Свой порядок и только телевизоры |
| Телевизор ещё включает, а время вышло: «не получилось» было бы ложью, тишина — тоже | «Долго включает» |
| Телефон скачал файл, которого у телевизора нет | Отказ `noFile` уже говорит об этом; кнопка на уведомлении остаётся |
| Уведомление лежит, а профиль сменили | `scope` в ссылке, удаление при смене и проверка при нажатии |
| Отложенное на час придёт после включения замка | Удаляются и ожидающие запросы |
| Приложение убито, правила сменить некому | Правила меняются только в приложении, значит оно в этот момент живо; при старте `apply` повторяется |
| `at` не растёт, пока фильм идёт без перемен: живой виджет устаревал бы | Второе время `seen` |
| Старое «играет» из очереди приходит после «скрыто» | Запись «скрыто» хранит `at` |
| «Ничего не играет» и «под замком» выдают лишнее | Один нейтральный вид |
| Виджет стоит в стопке, `isComplicationEnabled == false` | Не обещаем мгновенного обновления; §4.4 |
| Передачи кончились за вечер, а нужно скрыть название | Резерв пять и `updateApplicationContext` |
| `isComplicationEnabled` и остаток верны только у активной сессии | Проверка после `activationState == .activated`, как в `show` |
| Массовый импорт засыпает часы | `awaitedEpisode` |
| `add` с вложением доставленного уведомления падает | Вложения не переносим |

**Осталось как есть, осознанно.** Холодный старт: до 15 с на Dart, и на телевизор остаётся около 5 с. Тогда человек увидит «долго включает», хотя фильм, скорее всего, включится. Случайное двойное касание включит телевизор: это обычное поведение системы. Язык кнопок меняется со следующим запуском приложения.

### Проверить на устройстве

1. Делегат: до исправления касание на iOS не доходит до Dart, после — доходит.
2. Кнопка с часов при заблокированном iPhone и выгруженном приложении; сколько секунд даёт система.
3. Уведомление о неудаче приходит на часы, а не остаётся на iPhone.
4. Касание уведомления открывает приложение часов и вызывает делегата.
5. Кольцо `ProgressView(timerInterval:)` в `accessoryCircular` и дуга в `accessoryCorner` идут сами. Если нет — `Gauge` с записями раз в 5 минут.
6. Доставка `updateApplicationContext` при закрытом приложении часов.
7. Каким видом (`kind`) сообщает о себе Linux-приставка: «компьютер» кнопка не предложит.

**Симулятор** показывает вид уведомления, категории, все виды виджета и его старение. `transferCurrentComplicationUserInfo` и `BackgroundTasks` в нём не работают. App Group требует подписи хотя бы `-`: со сборкой `CODE_SIGNING_ALLOWED=NO` (`just apple watch-build`) хранилище, вероятно, будет `nil`, и виджет останется нейтральным. Условие «готово, когда» из задачи проверяется на паре симуляторов, выбор «iPhone или часы» — только на настоящих.

## 10. Решения владельца

1. **Свой выключатель** для загрузок и новых серий? Предложение: нет, хватает системного.
2. **Эфир при App Lock.** Имя канала сейчас видно на экране блокировки. Скрывать, как названия фильмов? Предложение: да, «Канал в эфире».
3. **Фоновая проверка эфира.** `BGAppRefreshTask` разрешён ADR-0057 и мог бы изредка будить выгруженное приложение. Срок выбирает iOS, гарантий нет. Предложение: отдельная задача после EXT-003.
4. **Эфир на телевизоре** — отдельная задача на команду с ответом, см. §3.2.
5. **App Group** `group.app.kinolune.watch` и идентификатор `app.kinolune.watchkitapp.now` нужно завести в аккаунте Apple Developer.

## 11. Чем код отличается от проекта

- Плагин уведомлений настраивается при каждом запуске на iOS без вопроса о разрешении (`setUp`), иначе касание, которое запустило приложение, потерялось бы.
- Касание пуша Kinolune+ (SUB-013) завершается сразу: плагин на чужое уведомление системе не отвечает.
- У уведомления только для списка (`presentBanner: false`) при открытом приложении убирается и звук.
- `TitleNotices.downloaded` принимает один тайтл и считает сам: счёт баннера сбрасывается по таймеру и в фоне.
- `kinolune://downloads` — обычная ссылка приложения и ждёт замок, как остальные.
- `gone` всегда приходит с `bare:true`.
- Фоновую задачу держит `NoticeActions` на всё нажатие, 24 с; `WatchBridge.ask` её не открывает.
- Нейтральный знак виджета — системный символ пульта `av.remote`, а не буква K: одноцветного знака Kinolune для часов пока нет.
- `WatchNowStore.shared` — папка App Group (`URL?`), её читает и виджет; хранилище создаёт приложение. Есть `hide(now:)` для ответа «под замком» без состояния.
- Перемотка больше 10 с перерисовывает виджет, когда приложение часов о ней узнало, но часы ради неё не будятся.
- Нажали «На телевизоре» на другом уведомлении, пока первое ещё включает: первое молчит, последнее слово за новым.
- Запись виджета, ушедшая вперёд больше чем на 5 минут (часы перевели назад), новые состояния не задерживает.
- Уведомление поверх открытого приложения часов показывается: причину отказа человек ждёт.
