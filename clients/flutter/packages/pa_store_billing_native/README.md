<!-- SPDX-License-Identifier: MPL-2.0 -->
# pa_store_billing (native)

Kinolune+ в App Store напрямую через StoreKit 2, без посредника (SUB-016, [ADR-0220](../../../../docs/adr/)). Имя пакета намеренно то же, что у `../pa_store_billing`: сборка для магазина подменяет его файлом `pubspec_overrides.yaml` ([как](../../../../docs/dev/store-purchases.md)).

- Товары — `PlusProducts`: `app.kinolune.plus.monthly` и `app.kinolune.plus.annual`.
- Покупка несёт метку аккаунта (`appAccountToken`), бэкенд получает транзакцию, подписанную Apple, и проверяет её сам.
- Ключи не нужны. Проверка без аккаунта Apple — `StoreKitBackend` поверх поддельного `StoreKit` в тестах, а на Mac — файл `KinolunePlus.storekit`.
- Лист Apple для управления подпиской и «продлится ли она» — своя часть на Swift (`ios/`, SUB-049): в плагине Flutter этого нет.
