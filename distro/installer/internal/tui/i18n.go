// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"fmt"

	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
)

// Languages of the installer, Ukrainian first (the product is Ukrainian).
var Languages = []struct{ Code, Name string }{
	{"uk", "Українська"},
	{"en", "English"},
	{"ru", "Русский"},
}

func langIndex(code string) int {
	for i, l := range Languages {
		if l.Code == code {
			return i
		}
	}
	return 0
}

// texts: key -> {uk, en, ru}. Only characters of Terminus, the font of the
// live console (distro/console/kit/fonts_test.go checks the screens).
var texts = map[string][3]string{
	"app":  {"Встановлення", "Installer", "Установка"},
	"step": {"Крок %d з %d", "Step %d of %d", "Шаг %d из %d"},

	"lang.title": {"Мова / Language / Язык", "Мова / Language / Язык", "Мова / Language / Язык"},
	"lang.intro": {
		"Цей майстер встановить Kinolune OS на один диск цього комп'ютера.",
		"This wizard installs Kinolune OS onto one disk of this computer.",
		"Этот мастер установит Kinolune OS на один диск этого компьютера.",
	},

	// DIST-021: the same from a phone.
	"web.title": {"Або з телефона чи ноутбука в тій самій мережі:", "Or from a phone or a laptop on the same network:", "Или с телефона либо ноутбука в той же сети:"},
	"web.pin":   {"PIN-код: %s", "PIN: %s", "PIN-код: %s"},
	"web.warn": {
		"Браузер попередить про сертифікат: його створив сам інсталятор, продовжуйте.",
		"The browser warns about the certificate: the installer made it itself, go on.",
		"Браузер предупредит о сертификате: его создал сам установщик, продолжайте.",
	},
	"web.nonet": {
		"Щоб встановити з телефона, підключіть мережевий кабель.",
		"To install from a phone, plug in a network cable.",
		"Чтобы установить с телефона, подключите сетевой кабель.",
	},
	"web.installing": {
		"Йде встановлення з телефона чи ноутбука. Не вимикайте комп'ютер.",
		"The system is being installed from a phone or a laptop. Do not power off.",
		"Идёт установка с телефона или ноутбука. Не выключайте компьютер.",
	},
	"web.done": {
		"Систему встановлено з телефона чи ноутбука: вийміть флешку й перезавантажте.",
		"Installed from a phone or a laptop: remove the USB stick and reboot.",
		"Система установлена с телефона или ноутбука: выньте флешку и перезагрузите.",
	},

	// BUG-426: the computer was started without UEFI.
	"bios.title": {
		"Комп'ютер запущено в старому режимі BIOS",
		"This computer was started in the old BIOS mode",
		"Компьютер запущен в старом режиме BIOS",
	},
	"bios.why": {
		"Kinolune OS працює лише з UEFI. Встановлення не почнеться, диски не змінено.",
		"Kinolune OS works only with UEFI. It will not be installed, the disks are untouched.",
		"Kinolune OS работает только с UEFI. Установка не начнётся, диски не тронуты.",
	},
	"bios.do": {
		"Вимкніть комп'ютер, увімкніть UEFI і запустіть інсталятор ще раз:",
		"Power off, turn UEFI on and start the installer again:",
		"Выключите компьютер, включите UEFI и запустите установщик ещё раз:",
	},
	"bios.pc": {
		"Комп'ютер: у налаштуваннях BIOS (Del або F2) вимкніть CSM (Legacy), у меню завантаження виберіть флешку з позначкою UEFI.",
		"Computer: turn off CSM (Legacy) in the BIOS settings (Del or F2), then choose the USB stick marked UEFI in the boot menu.",
		"Компьютер: в настройках BIOS (Del или F2) выключите CSM (Legacy), в меню загрузки выберите флешку с пометкой UEFI.",
	},
	"bios.proxmox": {
		"Proxmox: Hardware, BIOS: OVMF (UEFI), потім Add, EFI Disk.",
		"Proxmox: Hardware, BIOS: OVMF (UEFI), then Add, EFI Disk.",
		"Proxmox: Hardware, BIOS: OVMF (UEFI), затем Add, EFI Disk.",
	},
	"bios.virtualbox": {
		"VirtualBox: Settings, System, Enable EFI.",
		"VirtualBox: Settings, System, Enable EFI.",
		"VirtualBox: Settings, System, Enable EFI.",
	},
	"keys.bios": {"↑↓ мова · Enter вимкнути або перезавантажити", "↑↓ language · Enter power off or reboot", "↑↓ язык · Enter выключить или перезагрузить"},

	"keys.list":        {"↑↓ вибір · Enter далі · Ctrl+C вихід", "↑↓ select · Enter next · Ctrl+C exit", "↑↓ выбор · Enter далее · Ctrl+C выход"},
	"keys.disk":        {"↑↓ диск · Enter вибрати · R оновити · Esc назад · Ctrl+C вихід", "↑↓ disk · Enter choose · R rescan · Esc back · Ctrl+C exit", "↑↓ диск · Enter выбрать · R обновить · Esc назад · Ctrl+C выход"},
	"keys.form_text":   {"Tab поле · Enter далі · Esc назад · Ctrl+C вихід", "Tab field · Enter next · Esc back · Ctrl+C exit", "Tab поле · Enter дальше · Esc назад · Ctrl+C выход"},
	"keys.form_toggle": {"Tab поле · Пробіл позначити · Enter далі · Esc назад · Ctrl+C вихід", "Tab field · Space mark · Enter next · Esc back · Ctrl+C exit", "Tab поле · Пробел отметить · Enter дальше · Esc назад · Ctrl+C выход"},
	"keys.form_choice": {"Tab поле · ←→ змінити · Enter далі · Esc назад · Ctrl+C вихід", "Tab field · ←→ change · Enter next · Esc back · Ctrl+C exit", "Tab поле · ←→ изменить · Enter дальше · Esc назад · Ctrl+C выход"},
	"keys.confirm":     {"Введіть ім'я диска й натисніть Enter · Esc назад · Ctrl+C вихід", "Type the disk name and press Enter · Esc back · Ctrl+C exit", "Введите имя диска и нажмите Enter · Esc назад · Ctrl+C выход"},
	"keys.wait":        {"Зачекайте, не вимикайте комп'ютер", "Please wait, do not power off the computer", "Подождите, не выключайте компьютер"},
	"keys.menu":        {"↑↓ вибір · Enter виконати", "↑↓ select · Enter run", "↑↓ выбор · Enter выполнить"},
	"keys.quit":        {"↑↓ вибір · Enter виконати · Esc назад", "↑↓ select · Enter run · Esc back", "↑↓ выбор · Enter выполнить · Esc назад"},

	"disk.title": {"Диск для системи", "System disk", "Диск для системы"},
	"disk.intro": {
		"Виберіть диск. Усе, що на ньому є, буде стерто. Інші диски не змінюються.",
		"Choose a disk. Everything on it will be erased. Other disks are not touched.",
		"Выберите диск. Всё, что на нём есть, будет стёрто. Другие диски не меняются.",
	},
	"disk.none": {
		"Немає диска, на який можна встановити систему (потрібно щонайменше %s).",
		"There is no disk the system can be installed to (at least %s is needed).",
		"Нет диска, на который можно установить систему (нужно не меньше %s).",
	},
	"disk.empty":    {"Диск порожній", "The disk looks empty", "Диск пустой"},
	"disk.erase":    {"Буде стерто:", "Will be erased:", "Будет стёрто:"},
	"disk.more":     {"і ще %d", "and %d more", "и ещё %d"},
	"disk.excluded": {"Не пропонуються:", "Not offered:", "Не предлагаются:"},
	"disk.virtual":  {"віртуальні пристрої (loop, zram): %d", "virtual devices (loop, zram): %d", "виртуальные устройства (loop, zram): %d"},
	"disk.error":    {"Не вдалося прочитати диски: %s", "Cannot read the disks: %s", "Не удалось прочитать диски: %s"},

	"excl.boot-media":     {"з нього завантажено інсталятор", "the installer boots from it", "с него загружен установщик"},
	"excl.virtual-device": {"віртуальний пристрій", "virtual device", "виртуальное устройство"},
	"excl.optical":        {"оптичний привід", "optical drive", "оптический привод"},
	"excl.no-media":       {"немає носія", "no medium", "нет носителя"},
	"excl.read-only":      {"лише для читання", "read-only", "только для чтения"},
	"excl.too-small":      {"замалий (потрібно %s)", "too small (%s needed)", "слишком мал (нужно %s)"},
	"excl.hardware-area":  {"службова область eMMC", "eMMC hardware area", "служебная область eMMC"},
	"excl.not-a-disk":     {"не диск", "not a disk", "не диск"},
	"excl.mounted":        {"%s змонтовано в %s", "%s is mounted at %s", "%s смонтирован в %s"},

	"find.partition-table": {"таблиця розділів %s, розділів: %d", "%s partition table, %d partition(s)", "таблица разделов %s, разделов: %d"},
	"find.filesystem":      {"%s%s на %s", "%s%s on %s", "%s%s на %s"},
	"find.raid-member":     {"учасник RAID%s на %s", "RAID member%s on %s", "участник RAID%s на %s"},
	"find.lvm-member":      {"том LVM на %s", "LVM volume on %s", "том LVM на %s"},
	"find.luks":            {"зашифрований том LUKS на %s", "LUKS encrypted volume on %s", "зашифрованный том LUKS на %s"},
	"find.zfs-member":      {"пул ZFS%s на %s", "ZFS pool%s on %s", "пул ZFS%s на %s"},
	"find.swap":            {"swap на %s", "swap on %s", "swap на %s"},
	"find.os-kinolune": {
		"Тут уже стоїть Kinolune OS з вашими файлами. Якщо встановити її знову, усі вони зітруться. Забули пароль? Не встановлюйте знову: на комп'ютері з флешкою натисніть Ctrl+C, відкрийте текстове меню й виберіть 0, новий пароль.",
		"Kinolune OS is already here, with your files. Installing it again erases them all. Forgot the password? Do not install again: press Ctrl+C on the computer with the USB stick, open the text menu and choose 0, a new password.",
		"Здесь уже стоит Kinolune OS с вашими файлами. Если установить её заново, все они сотрутся. Забыли пароль? Не ставьте заново: на компьютере с флешкой нажмите Ctrl+C, откройте текстовое меню и выберите 0, новый пароль.",
	},
	"find.os-windows":   {"встановлена Windows (%s)", "Windows is installed (%s)", "установлена Windows (%s)"},
	"find.os-efi":       {"завантажувальний розділ іншої ОС (%s)", "boot partition of another OS (%s)", "загрузочный раздел другой ОС (%s)"},
	"find.mounted":      {"%s змонтовано в %s", "%s is mounted at %s", "%s смонтирован в %s"},
	"find.smart-failed": {"SMART: диск несправний, не ставте на нього систему", "SMART: the disk is failing, do not install onto it", "SMART: диск неисправен, не ставьте на него систему"},

	"layout.title": {"Розмітка диска", "Disk layout", "Разметка диска"},
	"layout.intro": {
		"Частину диска займе система, решта стане сховищем: фільми, спільні папки, застосунки. Якщо для файлів є інші диски, це можна вимкнути.",
		"The system takes a part of the disk, the rest becomes a pool for your files: films, shared folders, apps. Turn it off when other disks are there for files.",
		"Часть диска займёт система, остальное станет хранилищем: фильмы, общие папки, приложения. Если для файлов есть другие диски, это можно выключить.",
	},
	"layout.data":  {"Зберігати файли на цьому ж диску", "Keep files on this disk too", "Хранить файлы на этом же диске"},
	"layout.root":  {"Розмір системи, ГіБ", "System size, GiB", "Размер системы, ГиБ"},
	"layout.pool":  {"Назва сховища", "Pool name", "Имя хранилища"},
	"layout.whole": {"Система: увесь диск (%s)", "System: the whole disk (%s)", "Система: весь диск (%s)"},
	"layout.split": {"Система: %d ГіБ, для файлів: %s, сховище «%s»", "System: %d GiB, for files: %s, pool “%s”", "Система: %d ГиБ, для файлов: %s, хранилище «%s»"},
	"layout.crypt": {"Зашифрувати диск", "Encrypt the disk", "Зашифровать диск"},
	"layout.crypt_help": {
		"Зашифрований диск відкриває чип TPM цього комп'ютера, пароль під час запуску не потрібен. Вийнятий диск ніхто не прочитає. Запасний ключ покажемо в кінці.",
		"The TPM chip of this computer opens an encrypted disk, no password at the start. Nobody can read the disk when it is taken out. You get a recovery key at the end.",
		"Зашифрованный диск открывает чип TPM этого компьютера, пароль при запуске не нужен. Вынутый диск никто не прочитает. Запасной ключ покажем в конце.",
	},
	"layout.notpm": {
		"Зашифрувати диск не можна: у комп'ютері немає чипа TPM 2.0, або його вимкнено в налаштуваннях UEFI.",
		"The disk cannot be encrypted: the computer has no TPM 2.0 chip, or it is off in the UEFI settings.",
		"Зашифровать диск нельзя: в компьютере нет чипа TPM 2.0, или он выключен в настройках UEFI.",
	},
	"key.title": {"Запасний ключ диска", "Recovery key of the disk", "Запасной ключ диска"},
	"key.why": {
		"%s Він відкриє диск, якщо зламається чип TPM або диск переставлять в інший комп'ютер. Більше ключ не покажемо.",
		"%s It opens the disk when the TPM chip fails or the disk goes into another computer. The key is not shown again.",
		"%s Он откроет диск, если сломается чип TPM или диск переставят в другой компьютер. Больше ключ не покажем.",
	},
	"key.write":       {"Запишіть ключ.", "Write the key down.", "Запишите ключ."},
	"key.write_qr":    {"Запишіть ключ або зніміть QR-код телефоном.", "Write the key down, or take a picture of the QR code.", "Запишите ключ или снимите QR-код телефоном."},
	"key.ask":         {"Введіть останні 8 літер ключа:", "Type the last 8 letters of the key:", "Введите последние 8 букв ключа:"},
	"key.wrong":       {"Не збігається. Потрібні 8 літер після останнього дефіса.", "They do not match. Type the 8 letters after the last dash.", "Не совпадает. Нужны 8 букв после последнего дефиса."},
	"err.root_size":   {"Розмір системи: ціле число ГіБ, щонайменше %d.", "System size: a whole number of GiB, at least %d.", "Размер системы: целое число ГиБ, не меньше %d."},
	"err.data_pool":   {"Назва сховища: малі латинські літери й цифри, до 16, перша - літера.", "Pool name: lower-case letters and digits, up to 16, a letter first.", "Имя хранилища: строчные латинские буквы и цифры, до 16, первая - буква."},
	"err.layout":      {"Не вміщається на диск: %s", "Does not fit the disk: %s", "Не помещается на диск: %s"},
	"host.title":      {"Ім'я комп'ютера", "Computer name", "Имя компьютера"},
	"host.intro":      {"Під цим ім'ям сервер видно в мережі: https://<ім'я>.local", "The server is seen on the network under this name: https://<name>.local", "Под этим именем сервер виден в сети: https://<имя>.local"},
	"host.name":       {"Ім'я хоста", "Host name", "Имя хоста"},
	"err.hostname":    {"Ім'я хоста: малі латинські літери, цифри та -, не довше 63 символів.", "Host name: lower-case letters, digits and -, up to 63 characters.", "Имя хоста: строчные латинские буквы, цифры и -, не длиннее 63 символов."},
	"user.title":      {"Адміністратор", "Administrator", "Администратор"},
	"user.intro":      {"З цим ім'ям і паролем ви входите в керування сервером: на його екрані та в браузері.", "You sign in to the server management with this name and password: on its screen and in a browser.", "С этим именем и паролем вы входите в управление сервером: на его экране и в браузере."},
	"user.name":       {"Ім'я користувача", "User name", "Имя пользователя"},
	"user.full":       {"Повне ім'я (необов'язково)", "Full name (optional)", "Полное имя (необязательно)"},
	"user.pw":         {"Пароль", "Password", "Пароль"},
	"user.pw2":        {"Пароль ще раз", "Password again", "Пароль ещё раз"},
	"user.keep":       {"Порожній пароль: залишиться пароль із файлу відповідей.", "Empty password: the one from the answer file is kept.", "Пустой пароль: останется пароль из файла ответов."},
	"user.rules":      {"Ім'я - малими латинськими літерами. Пароль - щонайменше %d символів.", "The name is in lower-case letters. The password has at least %d characters.", "Имя - строчными латинскими буквами. Пароль - не меньше %d символов."},
	"user.layout":     {"Розкладка клавіатури - англійська (US).", "The keyboard layout is English (US).", "Раскладка клавиатуры - английская (US)."},
	"err.user":        {"Ім'я користувача: малі латинські літери, цифри, - і _, перша - літера.", "User name: lower-case letters, digits, - and _, a letter first.", "Имя пользователя: строчные латинские буквы, цифры, - и _, первая - буква."},
	"err.user_taken":  {"Це ім'я зайняте системою. Виберіть інше, наприклад admin.", "The system uses this name. Choose another one, for example admin.", "Это имя занято системой. Выберите другое, например admin."},
	"err.full":        {"Повне ім'я не може містити ':'.", "The full name must not contain ':'.", "Полное имя не может содержать ':'."},
	"err.pw_short":    {"Пароль: щонайменше %d символів.", "Password: at least %d characters.", "Пароль: не меньше %d символов."},
	"err.pw_mismatch": {"Паролі не збігаються.", "The passwords do not match.", "Пароли не совпадают."},

	"net.title":           {"Мережа", "Network", "Сеть"},
	"net.intro":           {"Зазвичай адресу видає роутер (DHCP). Статична адреса - для досвідчених.", "Usually the router gives the address (DHCP). A static address is for experts.", "Обычно адрес выдаёт роутер (DHCP). Статический адрес - для опытных."},
	"net.mode":            {"Налаштування", "Configuration", "Настройка"},
	"net.dhcp":            {"Автоматично (DHCP)", "Automatic (DHCP)", "Автоматически (DHCP)"},
	"net.static":          {"Статична адреса", "Static address", "Статический адрес"},
	"net.iface":           {"Мережевий порт", "Network port", "Сетевой порт"},
	"net.any":             {"будь-який дротовий порт", "any wired port", "любой проводной порт"},
	"net.cable":           {"кабель підключено", "cable connected", "кабель подключён"},
	"net.nocable":         {"без кабелю", "no cable", "без кабеля"},
	"net.cable_help":      {"Під'єднайте сервер до роутера кабелем. Wi-Fi можна ввімкнути після встановлення.", "Connect the server to the router with a cable. Wi-Fi can be turned on after the installation.", "Подключите сервер к роутеру кабелем. Wi-Fi можно включить после установки."},
	"net.address":         {"Адреса/префікс", "Address/prefix", "Адрес/префикс"},
	"net.gateway":         {"Шлюз", "Gateway", "Шлюз"},
	"net.dns":             {"DNS (через кому)", "DNS (comma-separated)", "DNS (через запятую)"},
	"err.address":         {"Адреса: IPv4 із префіксом, наприклад 192.168.1.20/24.", "Address: IPv4 with a prefix, e.g. 192.168.1.20/24.", "Адрес: IPv4 с префиксом, например 192.168.1.20/24."},
	"err.gateway":         {"Шлюз: IPv4-адреса в тій самій мережі, наприклад 192.168.1.1.", "Gateway: an IPv4 address in the same network, e.g. 192.168.1.1.", "Шлюз: IPv4-адрес в той же сети, например 192.168.1.1."},
	"err.dns":             {"DNS: щонайменше одна IP-адреса.", "DNS: at least one IP address.", "DNS: хотя бы один IP-адрес."},
	"err.network":         {"Мережа: %s", "Network: %s", "Сеть: %s"},
	"sum.title":           {"Перевірте й підтвердьте", "Check and confirm", "Проверьте и подтвердите"},
	"sum.disk":            {"Диск", "Disk", "Диск"},
	"sum.layout":          {"Розмітка", "Layout", "Разметка"},
	"sum.crypt":           {"Шифрування", "Encryption", "Шифрование"},
	"sum.crypt_notpm":     {"немає: у комп'ютері немає чипа TPM 2.0 або його вимкнено", "off: the computer has no TPM 2.0 chip, or it is turned off", "нет: в компьютере нет чипа TPM 2.0 или он выключен"},
	"sum.start":           {"Під час запуску", "At the start", "При запуске"},
	"sum.user@desktop":    {"Користувач", "User", "Пользователь"},
	"sum.crypt_on":        {"увімкнено, диск відкриває чип TPM", "on, the TPM chip opens the disk", "включено, диск открывает чип TPM"},
	"sum.host":            {"Ім'я", "Name", "Имя"},
	"sum.user":            {"Адміністратор", "Administrator", "Администратор"},
	"sum.net":             {"Мережа", "Network", "Сеть"},
	"sum.updates":         {"Оновлення", "Updates", "Обновления"},
	"sum.channel":         {"канал %s, з %s", "channel %s, from %s", "канал %s, из %s"},
	"sum.channel_default": {"канал %s", "%s channel", "канал %s"},
	"sum.channel_stable":  {"канал стабільний", "stable channel", "канал стабильный"},
	"sum.lang":            {"Мова", "Language", "Язык"},
	"sum.static":          {"%s, шлюз %s, DNS %s", "%s, gateway %s, DNS %s", "%s, шлюз %s, DNS %s"},
	"sum.on":              {"порт %s", "port %s", "порт %s"},
	"sum.wipe":            {"Усі дані на %s буде знищено без можливості відновлення.", "All data on %s will be destroyed and cannot be recovered.", "Все данные на %s будут уничтожены без возможности восстановления."},
	"sum.confirm":         {"Щоб почати, введіть ім'я диска %s:", "To start, type the disk name %s:", "Чтобы начать, введите имя диска %s:"},
	"sum.dryrun":          {"Пробний запуск: на диск нічого не записується.", "Dry run: nothing is written to the disk.", "Пробный запуск: на диск ничего не записывается."},
	"err.confirm":         {"Ім'я не збігається. Введіть %s або натисніть Esc.", "The name does not match. Type %s or press Esc.", "Имя не совпадает. Введите %s или нажмите Esc."},
	"err.invalid":         {"Відповіді не пройшли перевірку: %s", "The answers are not valid: %s", "Ответы не прошли проверку: %s"},
	"prog.title":          {"Встановлення Kinolune OS", "Installing Kinolune OS", "Установка Kinolune OS"},
	"prog.dry":            {"Пробний запуск: план встановлення", "Dry run: installation plan", "Пробный запуск: план установки"},
	"prog.elapsed":        {"Минуло %s", "Elapsed %s", "Прошло %s"},
	"prog.log":            {"Журнал: %s", "Log: %s", "Журнал: %s"},
	"prog.busy":           {"Йде встановлення, вихід недоступний.", "The installation is running, exit is not available.", "Идёт установка, выход недоступен."},
	"prog.total":          {"Усього", "Total", "Всего"},
	"prog.left":           {"лишилось ~%s", "~%s left", "осталось ~%s"},
	"prog.copy":           {"%s з %s, %s/с, ще %s", "%s of %s, %s/s, %s left", "%s из %s, %s/с, ещё %s"},
	"prog.written":        {"записано %s, %s/с", "%s written, %s/s", "записано %s, %s/с"},
	"keys.tasks":          {"L журнал команд · Зачекайте, не вимикайте комп'ютер", "L command log · Please wait, do not power off the computer", "L журнал команд · Подождите, не выключайте компьютер"},
	"keys.log":            {"L кроки встановлення · Зачекайте, не вимикайте комп'ютер", "L installation steps · Please wait, do not power off the computer", "L шаги установки · Подождите, не выключайте компьютер"},
	"fail.task":           {"Не вдався крок: %s", "Failed step: %s", "Не удался шаг: %s"},

	"task.partition":  {"Розмітка диска", "Partitioning the disk", "Разметка диска"},
	"task.format":     {"Файлові системи", "Creating file systems", "Файловые системы"},
	"task.copy":       {"Копіювання образу системи", "Copying the system image", "Копирование образа системы"},
	"task.bootloader": {"Завантажувач", "Installing the bootloader", "Загрузчик"},
	"task.configure":  {"Користувач і мережа", "User and network", "Пользователь и сеть"},
	"task.finalize":   {"Завершення", "Finishing", "Завершение"},
	"done.title":      {"Kinolune OS встановлено", "Kinolune OS is installed", "Kinolune OS установлена"},
	"done.dry":        {"Пробний запуск завершено", "Dry run finished", "Пробный запуск завершён"},
	"done.dry1":       {"Файл відповідей правильний, диск не змінювався.", "The answers are valid, the disk was not changed.", "Ответы правильные, диск не менялся."},
	"done.next":       {"Що далі:", "Next steps:", "Что дальше:"},
	"done.n1":         {"1. Виберіть «Перезавантажити» й вийміть флешку, коли екран згасне.", "1. Choose «Reboot» and remove the USB stick when the screen goes dark.", "1. Выберите «Перезагрузить» и выньте флешку, когда экран погаснет."},
	"done.n2":         {"2. Після перезавантаження на екрані сервера з'явиться «Керування сервером». Те саме в браузері в тій самій мережі: %s", "2. After the reboot the server's screen shows “Server management”. The same in a browser on the same network: %s", "2. После перезагрузки на экране сервера появится «Управление сервером». То же в браузере в той же сети: %s"},
	"done.n2b":        {"Якщо адреса .local не відкривається, введіть IP-адресу з верхнього рядка на екрані сервера.", "If the .local address does not open, use the IP address from the top line of the server's screen.", "Если адрес .local не открывается, введите IP-адрес из верхней строки на экране сервера."},
	"done.n3":         {"3. Вхід і там, і там: користувач %s і пароль, який ви задали.", "3. In both places sign in as %s with the password you set.", "3. Вход и там, и там: пользователь %s и пароль, который вы задали."},
	"fail.title":      {"Встановлення не вдалося", "The installation failed", "Установка не удалась"},
	"fail.advice":     {"Можна спробувати ще раз: диск буде стерто й записано заново. Якщо знову не вийде, виберіть інший диск або запишіть флешку заново.", "You can try again: the disk is erased and written from the start. If it fails again, choose another disk or write the USB stick anew.", "Можно попробовать ещё раз: диск будет стёрт и записан заново. Если снова не выйдет, выберите другой диск или запишите флешку заново."},
	"fail.partial":    {"Диск міг бути записаний частково. Інші диски не змінювалися.", "The disk may be partly written. Other disks were not touched.", "Диск мог быть записан частично. Другие диски не менялись."},
	"act.reboot":      {"Перезавантажити", "Reboot", "Перезагрузить"},
	"act.poweroff":    {"Вимкнути", "Power off", "Выключить"},
	"act.save":        {"Зберегти файл відповідей для повторних встановлень", "Save an answer file for repeat installs", "Сохранить файл ответов для повторных установок"},
	"act.menu":        {"Текстове меню й командний рядок", "Text menu and command line", "Текстовое меню и командная строка"},
	"act.back":        {"Спробувати ще раз", "Try again", "Попробовать ещё раз"},
	"act.continue":    {"Продовжити встановлення", "Continue the installation", "Продолжить установку"},
	"quit.title":      {"Вийти з інсталятора?", "Leave the installer?", "Выйти из установщика?"},
	"save.title":      {"Зберегти файл відповідей", "Save an answer file", "Сохранить файл ответов"},
	"save.intro": {
		"Файл kinolune-answers.json дозволяє повторити встановлення: текстове меню знайде його на флешці.",
		"kinolune-answers.json repeats this installation: the text menu finds it on a USB stick.",
		"Файл kinolune-answers.json позволяет повторить установку: текстовое меню найдёт его на флешке.",
	},
	"save.hash":   {"Пароль зберігається лише як хеш yescrypt.", "The password is stored only as a yescrypt hash.", "Пароль хранится только как хеш yescrypt."},
	"save.plain":  {"Пароль буде у файлі відкритим текстом. Видаліть файл після використання.", "The password is stored in clear text. Delete the file after use.", "Пароль будет в файле открытым текстом. Удалите файл после использования."},
	"save.local":  {"У live-системі: %s (зникне після перезавантаження)", "In the live system: %s (gone after reboot)", "В live-системе: %s (пропадёт после перезагрузки)"},
	"save.none":   {"Підключіть флешку з FAT, exFAT або ext4 і натисніть R.", "Plug in a USB stick with FAT, exFAT or ext4 and press R.", "Подключите флешку с FAT, exFAT или ext4 и нажмите R."},
	"save.ok":     {"Збережено: %s", "Saved: %s", "Сохранено: %s"},
	"save.failed": {"Не вдалося зберегти: %s", "Cannot save: %s", "Не удалось сохранить: %s"},
	"keys.key":    {"Enter далі", "Enter next", "Enter далее"},
	"keys.save":   {"↑↓ куди · Enter зберегти · R оновити · Esc назад", "↑↓ where · Enter save · R rescan · Esc back", "↑↓ куда · Enter сохранить · R обновить · Esc назад"},
}

// The texts of Desktop (DIST-042). "key@desktop" replaces key there.
func init() {
	for k, v := range map[string][3]string{
		"layout.title@desktop": {"Шифрування диска", "Disk encryption", "Шифрование диска"},
		"layout.intro@desktop": {
			"Система, програми й ваші файли займуть увесь диск.",
			"The system, the programs and your files take the whole disk.",
			"Система, программы и ваши файлы займут весь диск.",
		},
		"host.intro@desktop": {
			"Під цим ім'ям комп'ютер видно в домашній мережі.",
			"The computer is seen on the home network under this name.",
			"Под этим именем компьютер виден в домашней сети.",
		},
		"user.title@desktop": {"Ваш обліковий запис", "Your account", "Ваша учётная запись"},
		"user.intro@desktop": {
			"Комп'ютер входить під цим ім'ям сам. Пароль потрібен, щоб розблокувати екран і змінити налаштування системи.",
			"The computer signs in under this name by itself. The password unlocks the screen and allows to change the system settings.",
			"Компьютер входит под этим именем сам. Пароль нужен, чтобы разблокировать экран и изменить настройки системы.",
		},
		"net.cable_help@desktop": {
			"Для встановлення мережа не потрібна. До Wi-Fi підключитеся після нього, значком мережі на робочому столі.",
			"The installation needs no network. Connect to Wi-Fi after it, with the network icon on the desktop.",
			"Для установки сеть не нужна. К Wi-Fi подключитесь после неё, значком сети на рабочем столе.",
		},

		"desk.title": {"Запуск, клавіатура й час", "Start, keyboard and time", "Запуск, клавиатура и время"},
		"desk.intro": {
			"Кінорежим - Kinolune на весь екран, для телевізора й пульта. З нього є перехід на робочий стіл і назад. Усе це можна змінити пізніше.",
			"TV mode is Kinolune in full screen, for a TV and a remote. You can go from it to the desktop and back. All of this can be changed later.",
			"Кинорежим - Kinolune на весь экран, для телевизора и пульта. Из него есть переход на рабочий стол и обратно. Всё это можно изменить позже.",
		},
		"desk.start":    {"Під час запуску відкрити", "Open at the start", "При запуске открыть"},
		"desk.tv":       {"Кінорежим", "TV mode", "Кинорежим"},
		"desk.desktop":  {"Робочий стіл", "Desktop", "Рабочий стол"},
		"desk.keyboard": {"Розкладки клавіатури", "Keyboard layouts", "Раскладки клавиатуры"},
		"desk.zone":     {"Часовий пояс", "Time zone", "Часовой пояс"},
		"desk.switch":   {"Розкладки перемикає Alt+Shift.", "Alt+Shift switches the layouts.", "Раскладки переключает Alt+Shift."},

		"kbd.us": {"English (US)", "English (US)", "English (US)"},
		"kbd.ua": {"Українська", "Українська", "Українська"},
		"kbd.ru": {"Русский", "Русский", "Русский"},
		"kbd.de": {"Deutsch", "Deutsch", "Deutsch"},
		"kbd.pl": {"Polski", "Polski", "Polski"},
		"kbd.fr": {"Français", "Français", "Français"},
		"kbd.es": {"Español", "Español", "Español"},
		"kbd.it": {"Italiano", "Italiano", "Italiano"},

		"err.keyboard": {"Такої розкладки немає", "There is no such keyboard layout", "Такой раскладки нет"},
		"err.timezone": {"Такого часового поясу немає", "There is no such time zone", "Такого часового пояса нет"},

		"done.start_tv": {
			"2. Після перезавантаження Kinolune відкриється на весь екран. Вихід на робочий стіл: Win+Shift+T.",
			"2. After the reboot Kinolune opens in full screen. To the desktop: Win+Shift+T.",
			"2. После перезагрузки Kinolune откроется на весь экран. Выход на рабочий стол: Win+Shift+T.",
		},
		"done.start_desktop": {
			"2. Після перезавантаження відкриється робочий стіл. До кінорежиму: Win+Shift+T.",
			"2. After the reboot the desktop opens. To TV mode: Win+Shift+T.",
			"2. После перезагрузки откроется рабочий стол. В кинорежим: Win+Shift+T.",
		},
		"done.password": {
			"3. Комп'ютер входить як %s сам. Пароль потрібен, щоб розблокувати екран і змінити налаштування системи.",
			"3. The computer signs in as %s by itself. The password unlocks the screen and allows to change the system settings.",
			"3. Компьютер входит как %s сам. Пароль нужен, чтобы разблокировать экран и изменить настройки системы.",
		},
		"done.wifi": {
			"4. Wi-Fi: значок мережі на робочому столі.",
			"4. Wi-Fi: the network icon on the desktop.",
			"4. Wi-Fi: значок сети на рабочем столе.",
		},
	} {
		texts[k] = v
	}
}

// tr translates key into lang (index into Languages), formatting args.
func tr(lang int, key string, args ...any) string {
	t, ok := texts[key]
	if !ok {
		return key
	}
	s := t[lang]
	if s == "" {
		s = t[1]
	}
	if len(args) > 0 {
		return fmt.Sprintf(s, args...)
	}
	return s
}

// findingText localises a disk finding (disks.Finding.String is the English fallback).
func findingText(lang int, f disks.Finding) string {
	label := ""
	if f.Label != "" {
		label = fmt.Sprintf(" %q", f.Label)
	}
	switch f.Kind {
	case disks.FindingPartitionTable:
		return tr(lang, "find.partition-table", upper(f.Detail), f.Count)
	case disks.FindingFilesystem:
		return tr(lang, "find.filesystem", f.FSType, label, f.Device)
	case disks.FindingRAIDMember, disks.FindingZFSMember:
		return tr(lang, "find."+string(f.Kind), label, f.Device)
	case disks.FindingLVMMember, disks.FindingLUKS, disks.FindingSwap, disks.FindingWindows, disks.FindingEFISystem:
		return tr(lang, "find."+string(f.Kind), f.Device)
	case disks.FindingMounted:
		return tr(lang, "find.mounted", f.Device, f.Detail)
	case disks.FindingKinolune, disks.FindingSmartFailed:
		return tr(lang, "find."+string(f.Kind))
	}
	return f.String()
}

// excludeText localises why a disk is not offered.
func excludeText(lang int, d disks.Disk) string {
	if d.ExcludeReason == disks.ExcludeTooSmall {
		return tr(lang, "excl.too-small", units(lang, disks.FormatDecimal(disks.DefaultMinSize)))
	}
	if _, ok := texts["excl."+string(d.ExcludeReason)]; ok {
		return tr(lang, "excl."+string(d.ExcludeReason))
	}
	return string(d.ExcludeReason)
}

func upper(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'a' && c <= 'z' {
			b[i] = c - 32
		}
	}
	return string(b)
}
