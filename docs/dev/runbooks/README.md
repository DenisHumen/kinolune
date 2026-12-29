<!-- SPDX-License-Identifier: MPL-2.0 -->

# Инструкции на случай (runbooks, DOC-009)

Что делать по шагам, когда действие редкое или срочное. Всё, что требует ключей и настроек GitHub, делает владелец.

| Случай | Инструкция | Прогон «на сухую» |
|---|---|---|
| Выпуск приложения | [release.md](../release.md) | ночной `release-app.yml` на `main`: собирает всё, ничего не публикует |
| Замена или потеря ключа подписи | [keys.md](keys.md) | 2026-12-26: `tools/release/key-drill.sh`, все части зелёные |
| Twitch сломал воспроизведение | [twitch-broken.md](twitch-broken.md) | 2026-12-26: `tools/release/key-drill.sh twitch` — от отчёта канарейки до подписанного конфига (одноразовый ключ) |
| Переход на новую Fedora | [fedora-major.md](fedora-major.md) | частично, 2026-12-26: проверены только пакеты в rawhide; сборка образа и виртуальная машина — нет |

Прогон с одноразовыми ключами повторять, когда меняются скрипты подписи (`tools/release/pages_manifests.sh`, `packaging/linux/import-key.sh`, `packaging/app/android/sign.sh`), и перед настоящей заменой ключа. Нужен только Docker, настоящие ключи не участвуют:

```bash
tools/release/key-drill.sh                    # всё, около 5 минут
tools/release/key-drill.sh release android    # отдельные части
```
