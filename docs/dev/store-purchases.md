<!-- SPDX-License-Identifier: MPL-2.0 -->

# Покупки Kinolune+ в store-сборках (SUB-016)

Kinolune+ — подписка на функции нашего бэкенда (ADR-0136, решение владельца 2026-12-01). В store-сборках (App Store, Google Play) она покупается только через биллинг стора (ADR-0208); объединитель прав — RevenueCat (`purchases_flutter`, MIT). Решение и раскладка пакетов — [ADR-0220](../adr/0220-store-purchases-revenuecat.md).

**Когда видно и в каком режиме** (SUB-035, ADR-0233): Kinolune+ продаётся, только если у сборки есть адрес бэкенда для её режима (`KINOLUNE_ACCOUNT_URL`, `KINOLUNE_PLUS_MODE=sandbox|live`, по умолчанию `sandbox`) и удалённый конфиг включил `plus.enabled` (`clients/flutter/app/lib/plus/plus_availability.dart`). Живая сборка с ключом Test Store RevenueCat (`test_…`) Kinolune+ не показывает. Ключей RevenueCat в репозитории нет. Чек-лист включения — [kinolune-plus-go-live.md](kinolune-plus-go-live.md). Данные продавца, банк и налоги владелец вводит только в кабинетах App Store Connect, Google Play Console и RevenueCat.

**С 2026-12-31 в App Store — напрямую через StoreKit 2** ([ADR-NNNN](../adr/NNNN-app-store-straight.md)): пакет `pa_store_billing_native`, ключей не нужно. Подключить к сборке: `tools/release/store_billing.sh native`, затем `flutter pub get`; убрать — `… none`. `testflight.yml` делает это сам и проверяет, что биллинг попал в сборку. Режим сборки — `live`: покупки App Review и TestFlight идут в песочнице Apple, и живой бэкенд их принимает (`APPLE_ACCEPT_SANDBOX`). Всё ниже про RevenueCat относится к Google Play.

## Как устроено

| Часть | Где | Что делает |
|---|---|---|
| API | `clients/flutter/packages/pa_purchases` | Чистый Dart: `PurchaseBackend` (планы, покупка, «Восстановить покупки», изменения статуса, доказательство покупки для бэкенда), `EntitlementTokenExchange` (обмен на токен прав SUB-024), подделки `FakePurchaseBackend` и `FakeTokenExchange` |
| Биллинг по умолчанию | `clients/flutter/packages/pa_store_billing` | `createStoreBilling()` возвращает `null`: full-сборки, тесты и отладочные сборки не содержат SDK стора |
| Биллинг стора | `clients/flutter/packages/pa_store_billing_revenuecat` | То же имя пакета `pa_store_billing`; RevenueCat: StoreKit 2 на iOS/macOS, Play Billing на Android. Подключается только в store-релизе |
| Экран | `clients/flutter/app/lib/plus/` | `PlusPaywall` (планы с ценой из стора и пробным месяцем, покупка, восстановление, условия и конфиденциальность, тексты о продлении), `PlusPurchaseController`, `PlusEntitlements` |
| Вход | `KinolunePlusAccountSlot` в «Настройках» и «О программе», `PlusStoreButton` (`app/lib/plus/plus_store_button.dart`) | После запуска (M13) и только если `StorePayments.plusPurchase` разрешает биллинг стора — кнопка «Оформить подписку» рядом со значком Kinolune+. `openPlusPaywall()` — для экрана аккаунта (SUB-010) |

Результат покупки идёт в `PlusEntitlements` (сторона приложения для `Entitlements`, SUB-002; ядро получит его через FRB вместе с аккаунтами, SUB-010). После запуска `startPlusStoreSync()` (из `main.dart`) с самого старта приложения переносит в `PlusEntitlements` статус стора и всё, что стор сообщает сам: продление, истечение, возврат, одобрение Ask to Buy. До запуска SDK стора не вызывается вовсе. Если есть аккаунт Kinolune, покупка обменивается на подписанный токен нашего бэкенда (`EntitlementTokenExchange`, SUB-024); токен важнее ответа стора, потому что знает покупки со всех платформ.

## Товары

| Товар | ID продукта | Период | Пробный период | Цена |
|---|---|---|---|---|
| Kinolune+ на месяц | `app.kinolune.plus.monthly` | 1 месяц | 1 месяц бесплатно | $1.99 (ADR-0233) |
| Kinolune+ на год | `app.kinolune.plus.annual` | 1 год | 1 месяц бесплатно | $19.99 (ADR-0233) |

Оба в одной группе подписок «Kinolune+». В RevenueCat: entitlement `plus`, offering `default` с пакетами `$rc_monthly` и `$rc_annual`. Цена в приложении всегда берётся из стора.

## Store-релиз: подключить RevenueCat

Store-сборка подменяет пакет биллинга файлом `clients/flutter/app/pubspec_overrides.yaml` (в git его нет; раздел `dependency_overrides` из `pubspec.yaml` pub при этом не читает, поэтому его строки — `gamepads_android`, `media_kit_*` — скопируйте туда же):

```yaml
dependency_overrides:
  pa_store_billing:
    path: ../packages/pa_store_billing_revenuecat
```

и передаёт публичные SDK-ключи RevenueCat (сначала — ключи sandbox/Test Store):

```bash
cd clients/flutter/app
flutter pub get
flutter build ipa --dart-define=KINOLUNE_FLAVOR=store \
  --dart-define=KINOLUNE_REVENUECAT_APPLE_KEY="$KINOLUNE_REVENUECAT_APPLE_KEY"
flutter build appbundle --dart-define=KINOLUNE_FLAVOR=store \
  --dart-define=KINOLUNE_REVENUECAT_GOOGLE_KEY="$KINOLUNE_REVENUECAT_GOOGLE_KEY"
```

Ключи — только из секретов CI или локального `.env.local` (политика — [secrets.md](secrets.md)). Без ключа `createStoreBilling` возвращает `null`, и покупка не предлагается. Full-сборки (GitHub Releases, F-Droid, Flathub) override не делают никогда: в них нет ни Play Billing, ни StoreKit-обвязки.

## Локальная проверка в Xcode (StoreKit configuration)

Файл `clients/flutter/app/macos/StoreKit/KinolunePlus.storekit` описывает оба товара с пробным месяцем; аккаунт Apple Developer и App Store Connect не нужны.

1. Сделать override из раздела выше и `flutter pub get`.
2. Открыть `clients/flutter/app/macos/Runner.xcworkspace` (для iOS — `ios/Runner.xcworkspace`, когда появится раннер iOS, PLAY-APL-004; файл можно скопировать туда же).
3. Product → Scheme → Edit Scheme → Run → Options → **StoreKit Configuration** → `KinolunePlus.storekit`.
4. RevenueCat в этом режиме: включить в кабинете проекта «StoreKit testing» / Test Store и собрать с его ключом, либо проверять только StoreKit-часть (Debug → StoreKit → Manage Transactions).
5. Проверить: покупка месяца и года с пробным периодом, отмена, «Ask to Buy» (Pending), «Восстановить покупки» после удаления транзакций, ускоренное продление и истечение (Editor → Subscription Renewal Rate).

## Google Play: внутренний тест

1. В Play Console (личный аккаунт разработчика) создать подписку `app.kinolune.plus.monthly` и `app.kinolune.plus.annual`, у каждой базовый план и предложение «Free trial» на 1 месяц для новых подписчиков.
2. Загрузить store-AAB (с override и ключом Google) в **Internal testing**, добавить тестировщиков (их Google-аккаунты — в License testing, чтобы покупки были тестовыми и бесплатными).
3. Связать приложение с RevenueCat (сервисный аккаунт Play с доступом к финансовым данным; ключ — только в кабинете RevenueCat).
4. Тестировщик ставит сборку по ссылке внутреннего теста и проверяет: покупка с пробным периодом, отмена, восстановление на втором устройстве, продление (в тестовом режиме месяц длится 5 минут).
5. Новый личный аккаунт: перед продакшеном Google требует закрытый тест с 12 тестировщиками 14 дней подряд — заложить в план запуска.

## Тесты

- `clients/flutter/packages/pa_purchases/test/` — подделки.
- `clients/flutter/packages/pa_store_billing*/test/` — одинаковая сигнатура `createStoreBilling`, перевод моделей и ошибок RevenueCat.
- `clients/flutter/app/test/plus_paywall_test.dart` — экран с поддельными бэкендами в обоих флейворах; строки каталога PLUS-01…PLUS-10 (`docs/qa/test-catalog.md`).

## Привязка покупки к аккаунту

После покупки приложение отправляет бэкенду `claim` с номером транзакции App Store. purchases_flutter не отдаёт подписанную транзакцию StoreKit (`jwsRepresentation`), поэтому покупку без `appAccountToken` бэкенд сразу не привязывает (`refused: signed transaction required`) — её привязывает вебхук RevenueCat, приложение спрашивает статус ещё раз через 20 секунд. Google Play привязывается только вебхуком RevenueCat. Подробно — ADR-0222 §8.

## Не сделано (нужен владелец или другие задачи)

- Товары в App Store Connect и Play Console, проект RevenueCat, ключи в секретах CI — владелец.
- Подключение override в конвейере store-релиза — вместе с первой store-сборкой (PKG).
- Покупка и восстановление в sandbox обоих сторов (критерий готовности SUB-016) — после этого.
- Обмен на токен: HTTP-клиент — вместе с клиентским API бэкенда (SUB-024); аккаунты — SUB-010; вывод `EntitlementService` ядра в FRB — SUB-010.
- Проверка подписи токена на устройстве — крейтом `pa-plus-token`, когда он появится и будет выведен в FRB; до этого приложение хранит токен как непрозрачную строку и не принимает по нему решений о доступе к нашим сервисам (их проверяют сами сервисы).
- Условия подписки — черновик `docs/legal/kinolune-plus-terms.md`, окончательные — SUB-017.
- Десктоп и веб (Paddle, sandbox) — отдельная задача; в store-сборках Paddle не используется.
