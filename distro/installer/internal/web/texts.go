// SPDX-License-Identifier: MPL-2.0

package web

import (
	"fmt"

	"github.com/DenisHumen/kinolune/distro/installer/internal/tui"
)

// pageTexts are what only the page says: key -> {uk, en, ru}, in the order of
// tui.Languages. The rest comes from the TUI.
var pageTexts = map[string][3]string{
	"web.heading": {"Встановлення Kinolune OS", "Install Kinolune OS", "Установка Kinolune OS"},
	"web.intro": {
		"Система встане на один диск комп'ютера, з якого відкрито цю сторінку.",
		"The system goes onto one disk of the computer this page comes from.",
		"Система встанет на один диск компьютера, с которого открыта эта страница.",
	},
	"web.pin_label": {"PIN-код", "PIN", "PIN-код"},
	"web.pin_help": {
		"Він на екрані комп'ютера, на який ставите систему, або у файлі kinolune-pin.txt на вашій другій флешці.",
		"It is on the screen of the computer you install to, or in kinolune-pin.txt on your second USB stick.",
		"Он на экране компьютера, на который ставите систему, или в файле kinolune-pin.txt на вашей второй флешке.",
	},
	"web.pin_wrong":   {"Неправильний PIN-код", "Wrong PIN", "Неверный PIN-код"},
	"web.pin_wait":    {"Забагато спроб. Спробуйте за %s с", "Too many attempts. Try again in %s s", "Слишком много попыток. Попробуйте через %s с"},
	"web.enter":       {"Увійти", "Continue", "Войти"},
	"web.next":        {"Далі", "Next", "Далее"},
	"web.back":        {"Назад", "Back", "Назад"},
	"web.refresh":     {"Оновити список", "Refresh the list", "Обновить список"},
	"web.language":    {"Мова", "Language", "Язык"},
	"web.install":     {"Стерти диск і встановити", "Erase the disk and install", "Стереть диск и установить"},
	"web.choose_disk": {"Виберіть диск", "Choose a disk", "Выберите диск"},
	"web.disk_gone": {
		"Цього диска вже немає або він змінився. Виберіть диск ще раз.",
		"This disk is gone or has changed. Choose a disk again.",
		"Этого диска больше нет или он изменился. Выберите диск заново.",
	},
	"web.confirm_wrong": {"Ім'я не збігається, потрібно %s", "The name does not match, %s is needed", "Имя не совпадает, нужно %s"},
	"web.show_pw":       {"Показати пароль", "Show the password", "Показать пароль"},
	"web.offline": {
		"Немає зв'язку з інсталятором. Встановлення на комп'ютері триває, сторінка з'єднається сама.",
		"No connection to the installer. The installation goes on, this page will reconnect by itself.",
		"Нет связи с установщиком. Установка на компьютере продолжается, страница соединится сама.",
	},
	"web.offline_ready": {"Немає зв'язку з інсталятором", "No connection to the installer", "Нет связи с установщиком"},
	"web.sleep": {
		"Телефон можна заблокувати: встановлення йде на самому комп'ютері.",
		"You can lock the phone: the installation runs on the computer itself.",
		"Телефон можно заблокировать: установка идёт на самом компьютере.",
	},
	"web.log": {"Журнал команд", "Command log", "Журнал команд"},
	"web.busy": {
		"Встановлення вже йде на екрані самого комп'ютера.",
		"An installation is already running on the screen of the computer.",
		"Установка уже идёт на экране самого компьютера.",
	},
	"web.retry": {"Спробувати ще раз", "Try again", "Попробовать ещё раз"},
	"web.done1": {
		"Вийміть флешку з інсталятором і натисніть «Перезавантажити».",
		"Remove the USB stick with the installer and press “Reboot”.",
		"Выньте флешку с установщиком и нажмите «Перезагрузить».",
	},
	"web.done2": {
		"За кілька хвилин відкрийте керування сервером:",
		"In a few minutes open the server management:",
		"Через несколько минут откройте управление сервером:",
	},
	"web.done3": {"Користувач %s і пароль, який ви задали.", "User %s and the password you set.", "Пользователь %s и пароль, который вы задали."},
	"web.done_tv": {
		"Kinolune відкриється на весь екран. Вихід на робочий стіл: Win+Shift+T.",
		"Kinolune opens in full screen. To the desktop: Win+Shift+T.",
		"Kinolune откроется на весь экран. Выход на рабочий стол: Win+Shift+T.",
	},
	"web.done_desktop": {
		"Відкриється робочий стіл. До кінорежиму: Win+Shift+T.",
		"The desktop opens. To TV mode: Win+Shift+T.",
		"Откроется рабочий стол. В кинорежим: Win+Shift+T.",
	},
	"web.done_password": {
		"Комп'ютер входить як %s сам. Пароль потрібен, щоб розблокувати екран і змінити налаштування системи.",
		"The computer signs in as %s by itself. The password unlocks the screen and allows to change the system settings.",
		"Компьютер входит как %s сам. Пароль нужен, чтобы разблокировать экран и изменить настройки системы.",
	},
	"web.done_wifi": {
		"Wi-Fi: значок мережі на робочому столі.",
		"Wi-Fi: the network icon on the desktop.",
		"Wi-Fi: значок сети на рабочем столе.",
	},
	"web.save": {"Завантажити файл відповідей", "Download the answer file", "Скачать файл ответов"},
	"web.save_help": {
		"З ним можна повторити таке саме встановлення. Пароль у файлі лише як хеш.",
		"It repeats the same installation. The password is in it only as a hash.",
		"С ним можно повторить такую же установку. Пароль в файле только в виде хеша.",
	},
	"web.key_why": {
		"Збережіть цей ключ не на комп'ютері, який встановлюєте. Він відкриє диск, якщо зламається чип TPM або диск переставлять в інший комп'ютер. Більше ключ не покажемо.",
		"Keep this key somewhere other than the computer you are installing. It opens the disk when the TPM chip fails or the disk goes into another computer. The key is not shown again.",
		"Сохраните этот ключ не на компьютере, который устанавливаете. Он откроет диск, если сломается чип TPM или диск переставят в другой компьютер. Больше ключ не покажем.",
	},
	"web.key_file": {"Зберегти у файл", "Save as a file", "Сохранить в файл"},
	"web.key_qr":   {"QR-код запасного ключа", "QR code of the recovery key", "QR-код запасного ключа"},
	"web.rebooting": {
		"Комп'ютер перезавантажується.",
		"The computer is rebooting.",
		"Компьютер перезагружается.",
	},
	"web.off":      {"Комп'ютер вимикається.", "The computer is powering off.", "Компьютер выключается."},
	"web.sec_left": {"менше хвилини", "less than a minute", "меньше минуты"},
	"web.min_left": {"ще %s хв", "%s min left", "ещё %s мин"},
	"web.erased":   {"На диску зараз:", "On the disk now:", "На диске сейчас:"},
	"web.dry": {
		"Пробний запуск: на диск нічого не записано.",
		"Dry run: nothing was written to the disk.",
		"Пробный запуск: на диск ничего не записано.",
	},
}

func pageText(lang, key string, args ...any) string {
	i := 0
	for n, l := range tui.Languages {
		if l.Code == lang {
			i = n
		}
	}
	if s := pageTexts[key][i]; len(args) > 0 {
		return fmt.Sprintf(s, args...)
	} else {
		return s
	}
}
