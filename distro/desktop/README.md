<!-- SPDX-License-Identifier: MPL-2.0 -->
# Издание Desktop (DIST-042)

Компьютер у телевизора включается сразу в Kinolune на весь экран; из него без перезагрузки открывается рабочий стол KDE Plasma и обратно. База, агент обновлений, подпись, проверки здоровья и имя системы — общие с Server. Решение и причины — [ADR «Издание Desktop»](../../docs/adr/NNNN-kinolune-os-desktop-edition.md), измерения — [docs/checks/linux/DIST-042.md](../../docs/checks/linux/DIST-042.md).

## Сборка и проверка

```bash
distro/scripts/build-image.sh --desktop                  # localhost/alpha-os-desktop:dev, приложение — новейшее из DNF-репозитория (beta)
KINOLUNE_VERSION='0.1.0~alpha.30' distro/scripts/build-image.sh --desktop   # заданная версия (в репозитории лежат только последние)
APP_RPM=dist/kinolune.rpm distro/scripts/build-image.sh --desktop           # приложение из локального пакета
distro/desktop/tests/session-test.sh                     # правила сеанса, несколько секунд, без VM
distro/tests/branding.sh localhost/alpha-os-desktop:dev  # нет бренда Fedora, один сеанс, приложение на месте
distro/tests/vm-desktop.sh                               # ~40 мин в QEMU: всё ниже, со снимками (SHOTS=каталог)
```

## Файлы

| Путь | Что |
|---|---|
| `packages.txt` | пакеты поверх базы, без слабых зависимостей |
| `shared-files.txt` | какие файлы `distro/rootfs` общие с Server; пропавший файл останавливает сборку |
| `settings/` | пакет без файлов вместо `kde-settings-plasma` и `plasma-lookandfeel-fedora` (тема и обои Fedora) |
| `theme/generate.py` | схема цвета и обои из токенов «Оникс»; `--check` — не устарели ли |
| `rootfs/` | сеанс, службы, настройки по умолчанию |
| `tests/` | правила сеанса; пульт по CEC (запускает `vm-desktop.sh`) |

## Как устроен сеанс

- Менеджер входа (Plasma Login Manager) знает один сеанс — `kinolune.desktop` — и входит в него сам, снова и снова (`Relogin=true`). Программа `kinolune-session` открывает режим ТВ или Plasma.
- `kinolune-session-select tv|desktop|toggle` — переключить до перезагрузки; `--boot tv|desktop` — что открывать после неё (по умолчанию режим ТВ); `--status` — что сейчас. Root не нужен.
- С рабочего стола — значок «Режим ТВ» на панели. Из режима ТВ — `Super+Shift+T` или закрыть приложение. Кнопка в самом приложении — отдельная правка приложения (шаг 8 ADR); ему передаётся `KINOLUNE_OS_SESSION=tv`.
- Приложение упало — запускается снова в том же сеансе. Три падения за минуту — запасной композитор cage, ещё три — рабочий стол. Просьба открыть режим ТВ начинает счёт заново.
- Состояние — `~/.local/state/kinolune-session/`, журнал — `journalctl -t kinolune-session`.

## Пользователь

`kinolune-session-user` при загрузке берёт первого пользователя из группы `kinolune`. Если такого нет, создаёт `viewer`: пароль закрыт, прав администратора нет, поэтому блокировка экрана выключена — её нечем было бы открыть. Экран входа вместо автовхода: `KINOLUNE_AUTOLOGIN=no` в `/etc/kinolune/session.conf`.

Пароли сетевых источников лежат в KWallet. Его открывает служба пользователя `kinolune-keyring` ключом из файла `~/.local/share/kinolune-session/keyring.key` (права 0600): вопроса на экране нет, но и защиты от того, кто вынул диск, тоже нет.

## Чего здесь нет

Темы и экрана входа (DSN-023), загрузочного экрана (DIST-037), HDR, частоты кадра и сна по пульту (DIST-029), NVIDIA (DIST-020), установщика с выбором издания и публикации образа (шаг 9 ADR), источника программ Flatpak по умолчанию (решение владельца).
