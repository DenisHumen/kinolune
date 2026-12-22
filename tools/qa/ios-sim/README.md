<!-- SPDX-License-Identifier: MPL-2.0 -->

# Живые тесты на iPhone и iPad в симуляторе (QA-019)

`ksim.py` управляет настоящим Kinolune в симуляторе: читает экран, касается, печатает, снимает и следит за сбоями и журналом. План проверки — в [README для Windows](../windows/README.md).

Нужны Xcode, XcodeGen (`brew install xcodegen`) и сборка приложения для симулятора:

```bash
cd clients/flutter/app && flutter build ios --simulator --debug --config-only --dart-define=KINOLUNE_FLAVOR=full
```

```bash
cd clients/flutter/app/ios && xcodebuild build -workspace Runner.xcworkspace -scheme Runner -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO BUILD_DIR="$PWD/../build/ios"
```

Простой `flutter build ios --simulator` собирает ещё и x86_64, а наши libmpv и libsmb2 для симулятора — только arm64. Без подписи `-` в приложении не работает Связка ключей.

До неё в `media_kit_libs_ios_video/ios/Frameworks` кладутся наши libmpv и libsmb2 — шаги задачи `ios` в [`flutter.yml`](../../../.github/workflows/flutter.yml). Беззвучная медиатека:

```bash
python3 tools/qa/media/library.py --out ~/Library/Caches/kinolune-qa/media/library --seconds 120 --unique --silent --clean
```

```bash
tools/qa/ios-sim/ksim.py start --app clients/flutter/app/build/ios/Debug-iphonesimulator/Runner.app --media ~/Library/Caches/kinolune-qa/media/library
```

## Как устроено

- **Свой симулятор** «Kinolune QA …»: первый `start` создаёт его (первая загрузка — до пяти минут), следующие ставят приложение заново. `stop` выключает, `stop --delete` удаляет. Другие симуляторы не затрагиваются. Работает один за раз: если какой-то включён, `start` откажется.
- **Экран** — дерево доступности, то же, что слышит VoiceOver. Нет подписи в дереве — её нет и у VoiceOver.
- **Касания** — `Runner/`: маленький тест XCUITest принимает команды на `127.0.0.1:8127` (`KSIM_PORT`). Курсор и окна Mac не нужны, окно симулятора не открывается.
- **Вопросы системы** (доступ к сети, уведомления) закрывают приложение: `tree` показывает их вместо него.
- **Медиатека** `--media` копируется в папку Kinolune приложения «Файлы».

## Команды

| Команда | Что делает |
|---|---|
| `start --app … [--device iphone\|ipad] [--model имя] [--media папка] [--language ru]` | новый прогон |
| `stop`, `restart`, `erase` | закрыть и написать `report.md`; перезапустить приложение; поставить его заново |
| `tree [--all]`, `texts`, `find <текст>` | экран: `#номер тип * "подпись" ="значение" {состояния} @x,y ширина×высота`, `*` — нажимается |
| `tap <текст> [--index n] [--kind button]`, `tapxy x y`, `hold <текст>` | касание, долгое касание |
| `type <текст>` (`\n` — ввод), `swipe up\|down\|left\|right [n] [--at текст]`, `back` | ввод, прокрутка, жест «назад» от края |
| `rotate portrait\|left\|right`, `home`, `open <ссылка>` | поворот, на экран «Домой», `kinolune://…` |
| `wait <текст> [--timeout с] [--gone]` | ждать; не дождались — `FAIL` и снимок |
| `shot [имя]`, `note P1 <заголовок> --details …`, `logs [--tail n]` | снимок, находка, журнал приложения |

После каждой команды проверяется здоровье: новый отчёт о сбое — `CRASH`, ошибка в журнале — `LOGERR`. Прогон лежит в `~/Library/Caches/kinolune-qa/ios/runs/` и в репозиторий не кладётся.

Пароли инструмент и агент не вводят.
