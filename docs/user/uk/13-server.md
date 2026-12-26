<!-- SPDX-License-Identifier: MPL-2.0 -->

# Власний сервер Kinolune однією командою

Сервер Kinolune — програма для комп'ютера, міні-ПК або NAS, який завжди увімкнений. Він зберігає медіатеку й віддає її застосункам Kinolune у вашій домашній мережі. Працює у вас удома, без хмари й без реєстрації. Власний сервер у домашній мережі безкоштовний.

Сервер не обов'язковий: Kinolune вміє читати файли просто з папок і з NAS (див. «Джерела»). Сервер потрібен, щоб медіатека була одна на всі пристрої й не сканувалася на кожному наново.

## Встановлення однією командою

Підходить для Linux (Debian 12+, Ubuntu 22.04+, Fedora, Arch і споріднені) і для Mac із [Docker Desktop](https://www.docker.com/products/docker-desktop/). Відкрийте термінал на комп'ютері, де лежать фільми, і вставте:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

Без Docker, системною службою Linux:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Не знаєте, що вибрати, — беріть першу. Якщо Docker не встановлено, вона встановить і його: з офіційного репозиторію Docker, за вашою згодою.

1. Скрипт напише, що зробить, і запитає. Натисніть Enter.
2. Він надрукує адресу, QR-код і код налаштування. Відкрийте `http://localhost:8487` на цьому ж комп'ютері або другу адресу на іншому пристрої. На іншому пристрої браузер один раз покаже попередження, сторінка підкаже, що натиснути.
3. На сторінці придумайте ім'я та пароль, виберіть теки з фільмами, наведіть телефон на QR-код.
4. На телевізорі або комп'ютері відкрийте Kinolune: він знайде сервер сам. Увійдіть з тим самим ім'ям і паролем.

Сервер лише читає ваші фільми, і під'єднатися до нього можна тільки з домашньої мережі (про Mac із Docker Desktop — [нижче](#windows-і-macos)). Якщо в комп'ютера адреса в інтернеті, як в орендованого сервера, скрипт підкаже, як відкрити сторінку.

Запускаєте команду зі скрипта, де нема кому відповісти? Допишіть у кінець ` --yes`, інакше перше встановлення зупиниться на запитанні.

| Що зробити | Команда або місце |
|---|---|
| змінити теки, додати людину | знову відкрийте сторінку сервера |
| показати серверу лише одну теку | допишіть у кінець команди ` --media /шлях/до/фільмів` |
| оновити | та сама команда ще раз; якщо нова версія не запуститься, повернеться попередня разом із даними |
| видалити, залишивши медіатеку | та сама команда, і в кінці ` --uninstall` |
| видалити все | та сама команда, і в кінці ` --uninstall --purge` |

Якщо щось не так, скрипт скаже, що саме: Docker не запущено, порт зайнятий, теки немає. Якщо серверу не можна читати теку, сторінка покаже команду, яка це дозволить.

Далі — подробиці для тих, кому вони потрібні.

## Docker

- **Docker, який встановив скрипт,** запускається разом із комп'ютером і працює через `sudo`. Скрипт не додає вас до групи `docker`: вона дає всі права root. Якщо хочете працювати без `sudo`: `sudo usermod -aG docker $USER` і увійдіть у систему знову. Коли видаляєте сервер, Docker лишається.
- **Де не вийде:** у WSL (Linux усередині Windows), у rootless Docker і в Docker зі snap. На Synology, QNAP та Unraid спершу ввімкніть Docker у самій системі. Скрипт сам скаже, що робити.

## Linux: системна служба

Для Debian, Ubuntu, Fedora, Arch і споріднених систем із systemd, процесори x86_64 та ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Скрипт сам установить усе потрібне, створить системного користувача `kinolune-server`, папку даних `/var/lib/kinolune-server` і службу, яка запускається під час увімкнення комп'ютера. Наприкінці він напише адресу сервера, код налаштування і «Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам».

- **Код налаштування.** Поки сервер не має власника, скрипт друкує одноразовий код вигляду `ABCD-EFGH-JKLM-NPQR`. Застосунок спитає його, коли ви додасте сервер; перший обліковий запис стане власником. Показати код знову: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Доступ до фільмів.** Серверу потрібне право читати ваші папки з медіа, наприклад: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Лише домашня мережа.** Сервер приймає підключення тільки з домашньої мережі (адреси на кшталт 192.168.x.x, 10.x.x.x). Якщо увімкнено firewalld або ufw, скрипт відкриє порт 8487 і mDNS лише для домашньої мережі. З інтернету сервер недоступний.
- **Оновити** — запустіть ту саму команду ще раз. Медіатека й налаштування збережуться. Якщо під час оновлення зникло світло, повторіть команду: те, що сервер зберіг після цього, лишиться.
- **Після невдалого оновлення** файли версії, яка не запустилася, лишаються в теці даних, у `.failed-update-<дата>`: останні дві-три. Їх можна видалити.
- **Видалити** — та сама команда, і в кінці ` --uninstall`. Медіатека й налаштування лишаться в `/var/lib/kinolune-server` і `/etc/kinolune-server`. Якщо ви встановите сервер знову, вони повернуться. Щоб видалити й їх, закінчіть команду на ` --uninstall --purge`. Якщо всередині цих тек під'єднано диск або іншу теку, скрипт нічого не видалить і назве її.
- **Відео на відеокарті:** [окремий розділ](#прискорення-відео-відеокартою).
- **Журнал:** `journalctl -u kinolune-server -f`. **Налаштування:** `/etc/kinolune-server/env`, після зміни виконайте `sudo systemctl restart kinolune-server`.
- **Ключ секретів.** Ключі сервера (підпис входу, ключі родини пристроїв) зашифровані ключем `/etc/kinolune-server/secrets.key`, його читає лише root і сама служба сервера. Він лежить окремо від даних: копія `/var/lib/kinolune-server` без нього нічого не відкриває. Зберігайте копію ключа окремо від резервної копії даних: без ключа пристрої доведеться підключати до сервера заново.

Перевірка справжності: скрипт звіряє архів із `SHA256SUMS` випуску. Якщо встановлено [cosign](https://docs.sigstore.dev/), скрипт перевіряє й підпис `SHA256SUMS`, а без нього нічого не встановлює. Без cosign скрипт прямо пише, що підпис не перевірено.

## Docker Compose

Для будь-якого Linux із Docker, зокрема для NAS (Synology, QNAP, Unraid, TrueNAS) з Container Manager або Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/шлях/до/медіа docker compose up -d
```

Ключ, яким зашифровано ключі сервера (підпис входу, ключі родини пристроїв), сервер під час першого запуску створює сам в окремому томі `kinolune-keys`, а не в томі даних: вкрадена чи скопійована резервна копія тому даних нічого не відкриває. Збережіть копію ключа окремо від резервних копій даних:

```bash
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
```

Якщо ключ втрачено, пристрої доведеться під'єднувати до сервера заново. Якщо ваша резервна копія забирає всі томи Docker разом, тримайте ключ окремим файлом (Docker secret) — див. `packaging/server/README.md`.

- Папку з медіа можна вказати й у файлі `.env` поруч із `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- Сервер працює в мережі хоста (`network_mode: host`), щоб застосунки знаходили його самі.
- **Оновити:** `docker compose pull && docker compose up -d`. **Журнал:** `docker compose logs -f`.
- **Код налаштування.** Під час першого запуску сервер пише в журнал (`docker compose logs kinolune-server`), що код лежить у `/var/lib/kinolune-server/setup-code.txt`. Показати код: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. Застосунок спитає його, коли ви додасте сервер.
- Відеокарта в Docker поки що не використовується: в образі немає драйверів. Потрібна — ставте сервер [службою](#прискорення-відео-відеокартою).
- **Сервер установлено раніше, без ключа?** Завантажте новий `compose.yaml` і виконайте `docker compose up -d`. Сервер сам створить ключ, перешифрує ним секрети й видалить старий ключ із тому даних.

## Файл налаштувань

Більшості вистачає сторінки сервера. Файл потрібен для розділів нижче.

- **Служба Linux:** створіть `/etc/kinolune-server/server.toml` і один раз підключіть його:

  ```bash
  echo 'ALPHA_MEDIA_CONFIG=/etc/kinolune-server/server.toml' | sudo tee -a /etc/kinolune-server/env
  sudo systemctl restart kinolune-server
  ```

- **Docker Compose:** покладіть `server.toml` поруч із `compose.yaml`, додайте до `environment` рядок `ALPHA_MEDIA_CONFIG: /etc/kinolune/server.toml`, до `volumes` — рядок `- ./server.toml:/etc/kinolune/server.toml:ro` і виконайте `docker compose up -d`.

Після кожної зміни сервер треба перезапустити: `sudo systemctl restart kinolune-server` або `docker compose restart`. Якщо у файлі помилка, сервер не запуститься й напише в журнал, що не так.

## Прискорення відео відеокартою

Зазвичай сервер віддає фільм як є, і відеокарта йому не потрібна. Вона допомагає, коли фільм доводиться перекодовувати на ходу: пристрій не вміє його відтворити, ви дивитеся поза домом або готуєте меншу копію для завантаження. Без відеокарти все це теж працює, але 4K завантажить процесор повністю.

Під час запуску сервер сам пробує всі способи й бере перший, що спрацював. Який вибрано, видно в журналі:

```bash
journalctl -u kinolune-server | grep -E 'hardware test run|transcoding ready' | tail     # служба
docker compose logs kinolune-server | grep -E 'hardware test run|transcoding ready'       # Docker
```

`encoder="h264_vaapi"`, `h264_qsv` або `h264_nvenc` — працює відеокарта; `libopenh264` або `libx264` — процесор.

| Відеокарта | Служба Linux | Docker |
|---|---|---|
| **Intel** (вбудована, з 2014 року) та **AMD** | підтримується: кроки нижче | поки що ні: в образі немає драйверів. Сервер перекодовує процесором |
| **NVIDIA** | підтримується з FFmpeg із системи та фірмовим драйвером: кроки нижче | поки що ні: в образі FFmpeg без NVENC |
| **Raspberry Pi та інші ARM** | визначається само, якщо FFmpeg системи це вміє; перевірено мало | поки що ні |

На справжніх відеокартах це поки що майже не перевірено. Після перезапуску сервера подивіться командою вище, який `encoder` він вибрав. Якщо там процесор, фільми все одно підуть, лише навантаження буде більшим.

**Intel та AMD.** Установіть драйвери й FFmpeg своєї системи: лише він уміє ними користуватися.

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service --with-vaapi
sudo apt install ffmpeg        # Fedora: sudo dnf install ffmpeg-free, Arch: sudo pacman -S ffmpeg
sudo systemctl restart kinolune-server
```

У Fedora `ffmpeg-free` і стандартні драйвери AMD не кодують H.264: потрібні пакунки з RPM Fusion.

**NVIDIA.** Установіть фірмовий драйвер (команда `nvidia-smi` має показати карту) та `ffmpeg` із системи й перезапустіть сервер.

Вибрати спосіб самому або вимкнути відеокарту — у [файлі налаштувань](#файл-налаштувань):

```toml
[transcode]
hwaccel = "vaapi"        # auto, none, nvenc, qsv, vaapi, amf, rkmpp, v4l2m2m
max_transcodes = 2       # скільки фільмів перекодовувати одночасно
```

## Доступ поза домом

Типово сервер видно лише в домашній мережі. Є три способи дивитися його з іншого місця; усі безкоштовні. **Не відкривайте порт 8487 в інтернет.**

**1. Tailscale — найпростіше.** [Tailscale](https://tailscale.com/) з’єднує ваші пристрої в закриту мережу. Потрібен його обліковий запис.

1. Установіть Tailscale на комп’ютер із сервером і на телефон, увійдіть в один і той самий обліковий запис.
2. На комп’ютері із сервером один раз виконайте команду: сам сервер адреси Tailscale (100.x.y.z) не пускає, а вона передає йому підключення лише з вашої закритої мережі.

   ```bash
   sudo tailscale serve --bg --tcp 8487 tcp://localhost:8487
   ```

3. У Kinolune додайте адресу: «Налаштування → Сервер → ваш сервер → Віддалений доступ → Адреса сервера поза домом»: `https://<ім’я або адреса з Tailscale>:8487`.

**2. Вбудоване з’єднання Kinolune.** Застосунок і сервер знаходять одне одного напряму, без чужих серверів посередині.

1. Увімкніть його у [файлі налаштувань](#файл-налаштувань):

   ```toml
   [remote]
   enabled = true
   port = 41641             # будь-який вільний порт UDP
   ```

2. На роутері перенаправте цей порт UDP на комп’ютер із сервером. Сам сервер порти на роутері не відкриває.
3. **Удома**, в одній мережі із сервером, відкрийте в застосунку «Налаштування → Сервер → ваш сервер → Віддалений доступ» і ввімкніть його: застосунок запам’ятає, як знайти сервер ззовні. Там само вкажіть домашню адресу в інтернеті або ім’я DDNS.
4. «Перевірити» покаже, яким шляхом іде з’єднання.

**3. Власний ретранслятор — якщо пряме з’єднання неможливе.** Так буває, коли провайдер не дає окремої адреси (CGNAT) або ви в закритій мережі. Ретранслятор передає вже зашифровані дані й не може їх прочитати. Якість через нього — до 4 Мбіт/с.

- **Вбудований у сервер.** Треба перенаправити один порт TCP:

  ```toml
  [remote]
  enabled = true
  relay = "builtin"

  [remote.relay_server]
  listen = "0.0.0.0:3340"
  url = "http://my-home.example.net:3340"     # так його видно з інтернету
  ```

  У застосунку виберіть «Relay сервера (вбудований)».
- **На орендованому сервері** — для CGNAT, коли вдома порт перенаправити не можна. Підійде будь-який [iroh-relay](https://github.com/n0-computer/iroh): `relay = "https://relay.example.net"`, у застосунку — «Свій relay» і та сама адреса.

## Резервна копія

Копіювати треба дві речі та **зберігати їх окремо одна від одної**: дані (медіатека, переглянуте, люди, налаштування) і ключ, яким зашифровано паролі. Самі фільми сюди не входять.

**Служба Linux.** Сервер на хвилину зупиняється, щоб база в копії була цілою:

```bash
sudo systemctl stop kinolune-server
sudo tar -czf kinolune-data-$(date +%F).tar.gz --exclude=./cache -C /var/lib/kinolune-server .
sudo cp /etc/kinolune-server/secrets.key kinolune-secrets.key
sudo cp /etc/kinolune-server/env kinolune-env
sudo systemctl start kinolune-server
```

Якщо ви створили `server.toml`, скопіюйте і його. Віднесіть копії на інший диск, а ключ — в інше місце.

**Повернути** — на цей самий або на новий комп’ютер. Спершу встановіть сервер звичайною командою, тієї самої версії, що була, або новішої. Потім:

```bash
sudo systemctl stop kinolune-server
sudo find /var/lib/kinolune-server -mindepth 1 -delete
sudo tar -xzf kinolune-data-<дата>.tar.gz -C /var/lib/kinolune-server
sudo cp kinolune-env /etc/kinolune-server/env
sudo install -o root -g kinolune-server -m 0640 kinolune-secrets.key /etc/kinolune-server/secrets.key
sudo chown -R kinolune-server:kinolune-server /var/lib/kinolune-server
sudo systemctl start kinolune-server
```

Пристрої підключаться самі: для них це той самий сервер.

**Docker Compose** (у теці з `compose.yaml`):

```bash
docker compose stop
docker compose cp kinolune-server:/var/lib/kinolune-server ./kinolune-data
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
docker compose start
```

Повернути:

```bash
docker compose down --volumes        # видаляє нинішні дані сервера
docker compose create
docker compose cp ./kinolune-data/. kinolune-server:/var/lib/kinolune-server
docker compose cp ./kinolune-secrets.key kinolune-server:/var/lib/kinolune-keys/secrets.key
docker compose run --rm --user 0 --cap-add CHOWN --cap-add DAC_OVERRIDE --entrypoint chown kinolune-server \
  -R 10001:10001 /var/lib/kinolune-server /var/lib/kinolune-keys
docker compose start
```

Раз на кілька місяців перевіряйте, що копія повертається, — наприклад, на іншому комп’ютері.

## Якщо ключі могли витекти

Якщо копія даних сервера потрапила в чужі руки, видайте серверу новий ключ підпису входу. Усі пристрої вийдуть, і ввійти доведеться знову.

- Linux:

  ```bash
  sudo systemctl stop kinolune-server
  sudo -u kinolune-server env ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key alpha-media rotate-token-key
  sudo systemctl start kinolune-server
  ```

- Docker: `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start`.

## Windows і macOS

На Mac використовуйте команду вище з Docker Desktop. Застосунки не знаходять такий сервер самі: відскануйте QR-код або введіть адресу зі сторінки сервера. Не прокидайте порт сервера на роутері: у Docker Desktop сервер не відрізняє домашню мережу від інтернету.

На Windows сервер встановлюється вручну як служба, див. [інструкцію](../../packaging/server/README.md).
