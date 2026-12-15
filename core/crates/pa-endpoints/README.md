<!-- SPDX-License-Identifier: MPL-2.0 -->

# pa-endpoints

Адреса собственных сервисов проекта в одном месте ([ADR-0226](../../../docs/adr/0226-domain-kinolune-com-subdomains.md), SUB-034): поддомены `kinolune.com`, discovery-документ `api.kinolune.com` и статический хостинг на GitHub Pages, который работает сейчас. Это единственный модуль ядра, где может встречаться `kinolune.com` (проверка `tools/ci/check_domain.py`). Что включается после настройки DNS — [`docs/dev/endpoints.md`](../../../docs/dev/endpoints.md).
