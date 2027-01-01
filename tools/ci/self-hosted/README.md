<!-- SPDX-License-Identifier: MPL-2.0 -->
# Собственный раннер GitHub Actions для доверенного CI

Решение и причины — [ADR-0197](../../../docs/adr/0197-self-hosted-runner.md). Здесь — что лежит в каталоге, модель безопасности и как это обслуживать.

## Файлы

| Файл | Что делает |
|---|---|
| `Dockerfile` | Образ раннера: официальный `ghcr.io/actions/actions-runner` (версия и digest закреплены) + системные пакеты сборки из наших workflow, `rustup-init` и Android cmdline-tools (с проверкой sha256), JDK 17. Без `sudo` и Docker CLI; файлы раннера и хук принадлежат root. |
| `job-guard.sh` | **Граница доверия.** Хук `ACTIONS_RUNNER_HOOK_JOB_STARTED`: выполняется до первого шага каждой задачи и роняет её, если событие недоверенное (см. ниже). Лежит в образе, workflow его не меняет и не отключает. |
| `sudo-shim.sh` | `sudo` внутри образа. Прав нет: `apt-get update` — пустая операция, `apt-get install` проходит, только если все пакеты уже в образе, остальное выполняется от `runner`. Так workflow для облачных раннеров работают без правок. |
| `entrypoint.sh` | Запуск одного контейнера: читает одноразовую JIT-конфигурацию из stdin, готовит кэш (переустанавливает `rustup`/`cargo` из образа, удаляет init-скрипты Gradle), выполняет **одну** задачу, проверяет размер кэша. |
| `proxy/` | Squid — единственный выход из сетей раннеров: порты 80/443, только хосты из списка (GitHub и сервисы Actions, Rust, Flutter/Dart, Android/Gradle/Maven, npm, PyPI); частные, loopback, link-local, CGNAT-адреса запрещены. Контейнер только для чтения. |
| `supervisor.sh` | Держит слоты двух уровней доверия, для каждой задачи берёт JIT-конфигурацию, запускает контейнер, ждёт выхода, запускает новый. Сторож диска, ежемесячная пересборка прокси, удаление «мёртвых» регистраций. `build` — собрать образы, `stop` — удалить наши контейнеры. |
| `kinolune-runner.service` | Юнит `systemd --user` для супервизора (`Restart=always`, `Nice=10`). |
| `../check_self_hosted.py` | Линт workflow (в `workflow-lint.yml`): задача, которая может попасть на этот раннер, не использует секреты, окружения и права на запись, не запускается от `pull_request_target`/`workflow_run`/`issue_comment` и выбирает раннер выражением ниже. |

## Модель безопасности

Репозиторий публичный: чужой код не должен попасть на сервер сборки.

1. **Граница — хук в образе, а не `runs-on`.** PR из форка запускает *свою* копию workflow и может написать там любой `runs-on`, в том числе `[self-hosted, kinolune-175-pr]`. Поэтому решает `job-guard.sh`: он читает событие из payload, который раннер получил от GitHub, и имя раннера из его регистрации (не из переменных окружения, которые задаёт workflow — это проверено: подмена `GITHUB_REF`, `KR_TIER` и `ACTIONS_RUNNER_HOOK_JOB_STARTED` в `env:` задачи ничего не меняет) и пропускает только:
   - уровень **main** (метка `kinolune-175-main`): `push`, `workflow_dispatch`, `schedule` на `refs/heads/main`;
   - уровень **pr** (метка `kinolune-175-pr`): `pull_request`, у которого head и base — этот репозиторий, и `push`/`workflow_dispatch` на другие ветки этого репозитория.

   Всё остальное падает до первого шага: форки, `pull_request_target`, `workflow_run`, `issue_comment`, `merge_group`, теги, а также всё, что запустили Dependabot/Renovate (их PR выполняют сторонний код `build.rs`, Gradle-плагинов). Контейнер одноразовый — отклонённая задача ничего не оставляет.
2. **Второй рубеж — одобрение запусков из форков.** В репозитории `approval_policy: all_external_contributors`: workflow из форка не стартует, пока мейнтейнер не нажмёт «Approve and run». Одобрять только после чтения изменений в `.github/`; агенты запуски из форков не одобряют никогда (`AGENTS.md`).
3. **Выбор раннера в workflow.** Задачи ставятся на раннер выражением, которое отправляет форки и Dependabot на облачный раннер, а выключается переменной репозитория:
   ```yaml
   runs-on: ${{ vars.KINOLUNE_SELF_HOSTED == '1' && github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository && github.event.pull_request.user.login != 'dependabot[bot]' && fromJSON('["self-hosted","kinolune-175-pr"]') || vars.KINOLUNE_SELF_HOSTED == '1' && github.event_name != 'pull_request' && github.ref == 'refs/heads/main' && fromJSON('["self-hosted","kinolune-175-main"]') || 'ubuntu-24.04' }}
   ```
   Проверки на несколько секунд (план, форматирование, итоговые `flutter-green` и `all-green`, с CI-023 ещё DCO, Hygiene, Roadmap) вместо `kinolune-175-pr` ставят `kinolune-175-pr-light` (CI-019): два маленьких слота (2 потока, 3 ГБ), где нет сборок. Уровень доверия, хук и изоляция те же, что у **pr**; тома кэша у них свои. Тяжёлую задачу на эту метку не ставить.
   С CI-023 слот **pr** выполняет одно задание на PR (`pr.yml`: Rust, сервер и Flutter подряд). Его сборки лежат на томе слота в `pr-target` и `pr-hook`; после проверки остаются только библиотеки: готовые тесты занимают до 50 ГБ и больше не нужны. Каталог больше 30 ГБ задание стирает само. Перед сборкой оно ждёт 180 ГБ свободного места: ниже 150 сторож снимает работу.
   Это удобство (форк не ждёт раннер, который его всё равно отклонит), а не защита.
4. **Без секретов и прав на запись.** Подпись релизов, публикация в GHCR/Docker Hub, cosign, ключи Twitch/TMDB и любые другие секреты — только на облачных раннерах; `check_self_hosted.py` в CI это проверяет. Задачам здесь — `GITHUB_TOKEN` на чтение (в репозитории по умолчанию `read`, `can_approve_pull_request_reviews: false`, наши workflow закрепляют действия по SHA, а zizmor это проверяет; настройку `sha_pinning_required` включить нельзя — `subosito/flutter-action` внутри вызывает `actions/cache@v5` по тегу, и все задачи Flutter падают). `progress.yml` (право записи в ветку `progress`) и будущие `workflow_run`/`issue_comment` на этот раннер не ставятся никогда.
5. **Раздельные кэши по уровням.** У каждого слота свой том кэша (`kinolune-runner-cache-main-N`, `…-pr-N`); том PR-уровня никогда не подключается к main-слоту, так что ветка не может подложить отравленный `cargo`/toolchain задачам `main`. В начале каждой задачи `rustup` и его прокси переустанавливаются из образа, init-скрипты Gradle удаляются, `gradle.properties` пишется заново.
6. **Одноразовые контейнеры и JIT-регистрация.** Для каждой задачи супервизор получает через API одноразовую JIT-конфигурацию (`generate-jitconfig`: имя и метки фиксирует GitHub, только одна задача, зарегистрировать другие раннеры ею нельзя) и передаёт её в контейнер через stdin — её нет ни в `docker inspect`, ни в списке процессов. После задачи контейнер удаляется (`--rm`), следующий стартует с чистой файловой системой.
7. **Без прав.** Пользователь `runner` (uid 1001, на хосте такого нет) без `sudo` и групп; `--cap-drop ALL`, `no-new-privileges`; нет сокета Docker, `--privileged`, устройств (USB, adb, GPU), каталогов хоста — только именованный том кэша. `/tmp` — на диске контейнера, как на облачных раннерах (тесты проверяют свободное место), его объём ограничивает сторож диска.
8. **Сеть.** У каждого слота своя `--internal` сеть без адреса шлюза на мосту хоста (`inhibit_ipv4`): нет маршрута ни в LAN, ни к хосту (sshd, adb, другие сервисы), ни в интернет, ни к соседним слотам. Выход — только через прокси (см. `proxy/`).
9. **Ресурсы и диск.** Все раннеры делят 16 потоков (`--cpuset-cpus`, по умолчанию `16-31`) с пониженным весом (`--cpu-shares 512`), память — `KR_MEMORY` на контейнер без swap, `--pids-limit`. Сторож каждые 30 с убивает раннеры, если на диске Docker осталось меньше `KR_DISK_MIN_GB` (150 ГБ) (по одному, начиная с самого большого) или контейнер записал больше `KR_CONTAINER_MAX_GB` (100 ГБ); кэш больше `KR_CACHE_MAX_GB` (80 ГБ) очищается до и после задачи.

### Остаточные риски

- **Учётные данные супервизора.** Для JIT-конфигураций нужна учётная запись с правом администрирования репозитория. Сейчас это `gh`-вход сопровождающего в отдельном `GH_CONFIG_DIR` (`0700`). Задачи раннера до него не дотягиваются, но любой процесс этого же пользователя на общем сервере может его прочитать. **Нужно владельцу:** fine-grained токен только на `DenisHumen/kinolune` с `Administration: read and write` (и `Metadata: read`), со сроком действия, затем `GH_CONFIG_DIR=~/.config/kinolune-runner/gh gh auth login --with-token --insecure-storage` и перезапуск сервиса. Выпустить такой токен через API нельзя.
- **Секреты — на уровне репозитория.** Подписи и ключи публикации лежат в секретах репозитория, а не в окружении `release` с правилами. На этом раннере их нет (хук + линт + ревью), но перенос в окружение с политикой веток (`main`, `v*`) требует значений секретов — это может сделать только владелец.
- **Общий том PR-уровня (CI-014).** Задачи PR разных веток этого репозитория по очереди пишут в один том слота: исходники crates в `CARGO_HOME`, pub-кэш (пакеты с хуками сборки), Gradle home и SDK Flutter в `RUNNER_TOOL_CACHE`. С CI-014 SDK Flutter на self-hosted больше не перезаписывается архивом из кэша GitHub, поэтому живёт на томе между задачами. В начале задачи `entrypoint.sh` выбрасывает SDK, у которого отслеживаемые git файлы отличаются от коммита (`bin/flutter`, `flutter_tools` и т. п.), но `bin/cache` (Dart SDK, игнорируется git) и сам `.git` не проверяются. Значит, PR этого репозитория может подложить исполняемый код следующей PR-задаче того же слота — тот же риск, что уже есть у pub-кэша и исходников crates. На `main` это не переходит (п. 5). Писать в этот репозиторий могут только сопровождающие; если это изменится — сбрасывать том PR-уровня после каждой задачи или вернуть `cache: true` у `flutter-action`.
- **Прокси.** Squid стоит в обычной сети с выходом наружу; от LAN раннеры отделяет только его ACL. Полное решение — правило `DOCKER-USER`, запрещающее подсети прокси ходить в RFC1918, — требует root на сервере (задача владельцу). Смягчение: список разрешённых хостов, контейнер только для чтения, малые лимиты, ежемесячная пересборка.
- **Учётные данные раннера внутри задачи.** Раннер и шаги задачи работают от одного uid, шаг может прочитать `.credentials` своего раннера. С JIT они годятся только для этой одной задачи.
- **Доверенный код.** Задача из ветки этого репозитория может отравить кэш своего PR-слота для следующих PR-задач; слоты `main` от этого изолированы. Образ доверяет закреплённым digest и sha256.

## Установка и обслуживание (на сервере сборки)

```sh
rsync -a tools/ci/self-hosted/ <server>:kinolune-runner/
ssh <server>
mkdir -p ~/.config/kinolune-runner/gh && chmod 700 ~/.config/kinolune-runner ~/.config/kinolune-runner/gh
# fine-grained токен (см. «Остаточные риски»); --insecure-storage — файл в 0700, не общий keyring
GH_CONFIG_DIR=~/.config/kinolune-runner/gh gh auth login -h github.com --with-token --insecure-storage < token-file
printf 'KR_MAIN_SLOTS=1\nKR_PR_SLOTS=3\nKR_LIGHT_SLOTS=2\nKR_CPUSET=16-31\nKR_MEMORY=12g\n' > ~/.config/kinolune-runner/env
cd ~/kinolune-runner && nice -n 10 ./supervisor.sh build
cp kinolune-runner.service ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now kinolune-runner
journalctl --user -u kinolune-runner -f
gh variable set KINOLUNE_SELF_HOSTED --body 1 -R DenisHumen/kinolune   # включить метки в workflow
```

Не делать `gh auth logout` с `GH_CONFIG_DIR`, если вход сохранён в keyring: keyring общий для всех каталогов `gh`, и выход удалит основной вход пользователя.

Проверка: `gh api repos/DenisHumen/kinolune/actions/runners` — раннеры `kinolune-runner-{main,pr}-<слот>-<rand>` в статусе `online`.

- **Выключить.** `gh variable set KINOLUNE_SELF_HOSTED --body 0 -R DenisHumen/kinolune` — новые задачи сразу идут на облачные раннеры (уже стоящие в очереди — перезапустить); на сервере `systemctl --user disable --now kinolune-runner` — контейнеры удаляются, регистрации исчезают.
- **Обновление раннера.** `--disableupdate`: версию поднимаем сами — новый тег и digest в `RUNNER_IMAGE` (`docker buildx imagetools inspect ghcr.io/actions/actions-runner:<версия>`), `supervisor.sh build`, `systemctl --user restart kinolune-runner`. GitHub перестаёт выдавать задачи слишком старым раннерам — обновлять хотя бы раз в месяц.
- **Не хватает пакета.** Ошибка `packages not in the image: …` в логе задачи — добавить пакет в `Dockerfile` и пересобрать. **Не пускает прокси** (`TCP_DENIED` в `docker logs kinolune-runner-proxy`) — добавить хост в `proxy/squid.conf`, если он действительно нужен сборке.
- Наши имена в Docker: `kinolune-runner-*`; чужие контейнеры, тома и сети не трогаем, `prune` не делаем.
- **Сбросить кэш слота.** Остановить сервис, `docker volume rm kinolune-runner-cache-<уровень>-<n>`, запустить.
