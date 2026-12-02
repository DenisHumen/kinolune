<!-- SPDX-License-Identifier: MPL-2.0 -->
# Собственный раннер GitHub Actions для доверенного CI

Решение и причины — [ADR-NNNN](../../../docs/adr/NNNN-self-hosted-runner.md). Здесь — что лежит в каталоге, модель безопасности и как это обслуживать.

## Файлы

| Файл | Что делает |
|---|---|
| `Dockerfile` | Образ раннера: официальный `ghcr.io/actions/actions-runner` (версия и digest закреплены) + системные пакеты сборки из наших workflow, `rustup-init` и Android cmdline-tools (с проверкой sha256), JDK 17. Без `sudo` и Docker CLI. |
| `sudo-shim.sh` | `sudo` внутри образа. Прав нет: `apt-get update` — пустая операция, `apt-get install` проходит, только если все пакеты уже в образе, остальное выполняется от `runner`. Так workflow для GitHub-hosted раннеров работают без правок. |
| `entrypoint.sh` | Запуск одного контейнера: готовит кэш, регистрирует раннер `--ephemeral` и выполняет **одну** задачу. Токен регистрации удаляется из окружения до старта задачи. |
| `proxy/` | Squid — единственный выход из сети раннеров: только порты 80/443 в публичный интернет; частные, loopback, link-local, CGNAT-адреса запрещены. |
| `supervisor.sh` | Держит `KR_SLOTS` раннеров: для каждого слота берёт свежий токен регистрации, запускает контейнер, ждёт выхода, запускает новый; удаляет «мёртвые» регистрации. `build` — собрать образы, `stop` — удалить наши контейнеры. |
| `kinolune-runner.service` | Юнит `systemd --user` для супервизора (`Restart=always`, `Nice=10`). |

## Модель безопасности

Репозиторий публичный: чужой код не должен попасть на сервер сборки.

1. **Только доверенные события.** Метку `kinolune-175` используют лишь задачи от `push` в `main`, `workflow_dispatch`, `schedule` и `pull_request` из веток этого же репозитория. В workflow — условие на уровне задачи, PR из форков идут на GitHub-hosted раннеры:
   ```yaml
   runs-on: ${{ (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && fromJSON('["self-hosted","kinolune-175"]') || 'ubuntu-24.04' }}
   ```
   Никаких `pull_request_target` на этом раннере. В настройках репозитория workflow из форков требуют одобрения для всех внешних участников (`approval_policy: all_external_contributors`).
2. **Без секретов.** Задачи с подписью релизов, публикацией в GHCR/Docker Hub, cosign, ключами Twitch и любыми другими секретами остаются на GitHub-hosted раннерах. Здесь только `GITHUB_TOKEN` с `permissions: contents: read` (по умолчанию в репозитории — `read`).
3. **Одноразовые контейнеры.** `--ephemeral`: одна задача — один контейнер, затем `docker run --rm` его удаляет, супервизор создаёт новый с чистой файловой системой. Между задачами переживает только том кэша своего слота (cargo/rustup, pub, Gradle, tool cache, npm, Android SDK); при превышении `KR_CACHE_MAX_GB` он очищается.
4. **Без прав.** Пользователь `runner` (uid 1001) без `sudo` и групп `sudo`/`docker`; `--cap-drop ALL`, `--security-opt no-new-privileges`; нет сокета Docker, нет `--privileged`, нет USB/adb-устройств, нет монтирования каталогов хоста — только именованный том кэша.
5. **Сеть.** Контейнеры в `--internal` сети без адреса шлюза на мосту хоста (`com.docker.network.bridge.inhibit_ipv4`): нет маршрута ни в LAN, ни к самому хосту (его sshd, adb, другие сервисы), ни в интернет. Выход — только через прокси (`http(s)_proxy`, для Gradle — `systemProp.*` в `gradle.properties`), который запрещает частные диапазоны `10/8`, `172.16/12`, `192.168/16`, `127/8`, `169.254/16`, `100.64/10` и IPv6 ULA/link-local. Правила iptables на хосте не нужны (их ставит только root).
6. **Ресурсы.** Все раннеры делят 16 потоков (`--cpuset-cpus`, по умолчанию `16-31`) с пониженным весом (`--cpu-shares 512`), память — `KR_MEMORY` на контейнер (по умолчанию 16g, на сервере 12g) без swap, `--pids-limit`.
7. **Токен регистрации** супервизор каждый раз получает через API (`POST …/actions/runners/registration-token`, живёт час) и передаёт контейнеру только через окружение при старте. Он не пишется в файлы, логи и репозиторий. Учётная запись `gh` для этого — в отдельном `GH_CONFIG_DIR` (права `0700`) на сервере, вне репозитория; лучше заменить её fine-grained токеном только на этот репозиторий с правом Administration: read & write.

Остаточные риски: доверенная задача может «отравить» кэш своего слота для следующих задач (кэш не используется задачами с секретами и релизами); образ, собранный из публичных реестров, доверяет закреплённым digest и sha256.

## Установка и обслуживание (на сервере сборки)

```sh
rsync -a tools/ci/self-hosted/ <server>:kinolune-runner/
ssh <server>
mkdir -p ~/.config/kinolune-runner/gh && chmod 700 ~/.config/kinolune-runner ~/.config/kinolune-runner/gh
GH_CONFIG_DIR=~/.config/kinolune-runner/gh gh auth login        # или --with-token
printf 'KR_SLOTS=3\nKR_CPUSET=16-31\nKR_MEMORY=12g\n' > ~/.config/kinolune-runner/env
cd ~/kinolune-runner && nice -n 10 ./supervisor.sh build
cp kinolune-runner.service ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now kinolune-runner
journalctl --user -u kinolune-runner -f
```

Проверка: `gh api repos/DenisHumen/kinolune/actions/runners` — раннеры `kinolune-runner-<слот>-<rand>` в статусе `online`.

- **Обновление раннера.** `--disableupdate`: версию поднимаем сами — новый тег и digest в `RUNNER_IMAGE` (`docker buildx imagetools inspect ghcr.io/actions/actions-runner:<версия>`), `supervisor.sh build`, `systemctl --user restart kinolune-runner`. GitHub перестаёт выдавать задачи слишком старым раннерам — обновлять хотя бы раз в месяц.
- **Не хватает пакета.** Ошибка `packages not in the image: …` в логе задачи — добавить пакет в `Dockerfile` и пересобрать.
- **Остановить всё.** `systemctl --user stop kinolune-runner` (контейнеры удаляются, регистрации исчезают при следующем запуске). Наши имена в Docker: `kinolune-runner-*`; чужие контейнеры, тома и сети не трогаем, `prune` не делаем.
- **Сбросить кэш слота.** Остановить сервис, `docker volume rm kinolune-runner-cache-<n>`, запустить.
