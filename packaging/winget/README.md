<!-- SPDX-License-Identifier: MPL-2.0 -->
# Kinolune в winget (PKG-006)

winget ставит тот же установщик, что лежит в GitHub Releases. Манифесты пишет `tools/release/winget.py` из подписанного `releases.json`: версию, адрес и SHA-256 он берёт только после проверки подписи ключом релиза.

| Выпуск | Имя в winget | Команда |
|---|---|---|
| стабильный `1.2.3` | `Kinolune.Kinolune` | `winget install kinolune` |
| альфа, бета, rc | `Kinolune.Kinolune.Beta` | `winget install Kinolune.Kinolune.Beta` |

Предварительные выпуски идут под отдельным именем, чтобы обычная команда никогда не поставила альфу. Установщик у обоих имён один: они занимают одно место, вместе их не поставить.

## Файлы

- `texts.json` — описания на английском, русском и украинском.
- `submit.sh <папка>` — отправка. Без выключателя только показывает, что отправил бы.

## Что делает CI

`release-app.yml`, задача `winget` после публикации релиза: манифесты, `winget validate`, артефакт `winget-<версия>`. Она ничего не отправляет, и релиз её не ждёт.

## Проверить у себя

```bash
gh release download app-v<версия> -p 'releases.json*' -D signature
python tools/release/winget.py --releases signature/releases.json --out winget
```

## Отправка (владелец)

Отправка — это pull request в публичный `microsoft/winget-pkgs` от вашего аккаунта GitHub.

1. Один раз: `winget install Microsoft.WingetCreate`.
2. Скачать готовые манифесты: `gh run download <номер запуска релиза> -n winget-<версия> -D winget`.
3. Посмотреть, что уйдёт: `packaging/winget/submit.sh winget/manifests/k/Kinolune/Kinolune/<версия>` (у альфы — `…/Kinolune/Beta/<версия>`).
4. Отправить: та же команда с `KINOLUNE_WINGET_SUBMIT=on` в начале. wingetcreate сам попросит войти в GitHub.
5. Бот Microsoft проверит установку, потом pull request посмотрит человек. При первом пакете Microsoft просит подписать соглашение CLA: бот напишет об этом в pull request.

Установщик пока без подписи (PKG-005). Сам winget этого не требует, но проверка Microsoft может остановиться на предупреждении SmartScreen; тогда отправку повторяют после подписи.
