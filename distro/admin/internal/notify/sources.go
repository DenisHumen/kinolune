// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// FromMdadm turns an event of `mdadm --monitor` (its PROGRAM gets the
// event, the array and maybe a member) into a notice, or a key to resolve.
// ok is false for events that tell nothing to the owner.
func FromMdadm(event, array, member string) (n Notice, resolve string, ok bool) {
	name := filepath.Base(array)
	params := map[string]string{"array": name}
	if member != "" {
		params["disk"] = member
	}
	key := "raid:" + name
	switch event {
	case "Fail", "FailSpare":
		return Notice{Key: key, Code: CodeRAIDFailed, Level: Critical, Params: params}, "", true
	// Not SparesMissing: pools have no spare disks. It comes on every boot when
	// mdadm.conf says spares=1, as it did for arrays recorded during their
	// first sync, and the healthy pool was called degraded for good (BUG-360).
	case "DegradedArray":
		return Notice{Key: key, Code: CodeRAIDDegraded, Level: Critical, Params: params}, "", true
	case "RebuildFinished", "SpareActive":
		return Notice{Key: key + ":rebuilt", Code: CodeRAIDRebuilt, Level: Info, Params: params}, key, true
	}
	return Notice{}, "", false
}

// FromSmartd turns smartd's warning (`-M exec`, its SMARTD_* environment)
// into a notice.
func FromSmartd(env func(string) string) (Notice, bool) {
	dev := env("SMARTD_DEVICE")
	if dev == "" {
		return Notice{}, false
	}
	params := map[string]string{"disk": dev, "message": env("SMARTD_MESSAGE"), "info": env("SMARTD_DEVICEINFO")}
	level := Warning
	switch env("SMARTD_FAILTYPE") {
	case "Health", "FailedHealthCheck", "FailedOpenDevice":
		level = Critical
	case "EmailTest":
		return Notice{}, false
	}
	return Notice{Key: "smart:" + dev + ":" + env("SMARTD_FAILTYPE"), Code: CodeSMART, Level: level, Params: params}, true
}

// Space thresholds: warn at 85 %, critical at 95 % (research 05 §3.3).
const (
	SpaceWarn     = 0.85
	SpaceCritical = 0.95
)

// FromSpace is the notice for a filesystem at path used to fraction
// used, or the key to resolve when it has room again.
func FromSpace(path string, used float64, free uint64) (n Notice, resolve string, ok bool) {
	key := "space:" + path
	params := map[string]string{"path": path, "percent": fmt.Sprintf("%.0f", used*100), "free": humanBytes(free), "free_bytes": strconv.FormatUint(free, 10)}
	switch {
	case used >= SpaceCritical:
		return Notice{Key: key, Code: CodeSpaceFull, Level: Critical, Params: params}, "", true
	case used >= SpaceWarn:
		return Notice{Key: key, Code: CodeSpaceLow, Level: Warning, Params: params}, "", true
	}
	return Notice{}, key, true
}

func humanBytes(n uint64) string {
	const unit = 1000
	if n < unit {
		return fmt.Sprintf("%d B", n)
	}
	div, exp := uint64(unit), 0
	for m := n / unit; m >= unit; m /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %cB", float64(n)/float64(div), "kMGTPE"[exp])
}

var (
	units = strings.NewReplacer(" kB", " КБ", " MB", " МБ", " GB", " ГБ", " TB", " ТБ", " PB", " ПБ", " EB", " ЕБ", " B", " Б", ".", ",")
	whole = regexp.MustCompile(`\.0\b`)
)

// roomIn is a size of humanBytes as people write it in lang: «500 ГБ», «1,5 ТБ».
func roomIn(size, lang string) string {
	size = whole.ReplaceAllString(size, "")
	if lang == "ru" || lang == "uk" {
		return units.Replace(size)
	}
	return size
}

var texts = map[string]map[string][2]string{
	"ru": {
		CodeRAIDFailed:        {"Отказал диск пула {array}", "Диск {disk} выбыл из массива {array}. Файлы целы, но запаса больше нет: замените диск."},
		CodeRAIDDegraded:      {"Пул {array} без запаса", "В массиве {array} не хватает диска. Файлы целы, но следующий отказ их погубит: замените диск."},
		CodeRAIDRebuilt:       {"Пул {array} восстановлен", "Массив {array} снова с полным запасом."},
		CodeUPSBattery:        {"Пропал свет, сервер работает от батареи", "Заряд: {charge} %. Когда его станет мало, сервер сам закроет файлы и выключится."},
		CodeUPSBack:           {"Свет вернулся", "Сервер работал от батареи, минут: {minutes}."},
		CodeUPSShutdown:       {"Сервер выключался: не было света", "Батарея садилась, поэтому сервер закрыл файлы и выключился сам. Файлы целы."},
		CodeUPSOld:            {"Пора менять батарею источника питания", "Она износилась: когда пропадёт свет, её может не хватить, чтобы закрыть файлы."},
		CodeUPSLost:           {"Источник питания не отвечает", "Проверьте кабель USB между ним и сервером. Пока связи нет, сервер не узнает, что свет пропал."},
		CodeStoppedHard:       {"Сервер выключился, не закрыв файлы", "Обычно это пропавший свет или кнопка, которую держали долго. Система запустилась сама, хранилища на месте. Файл, который записывался в ту минуту, скопируйте ещё раз."},
		CodeCrashed:           {"Сервер завис и перезапустился сам", "Он снова работает. Если это повторится, скачайте файл для поддержки в разделе «Система» и пришлите его нам. Причина: {reason}"},
		CodeDiskCheck:         {"Диск {disk} не прошёл проверку", "Он может сломаться в любой день. Сделайте копию важного и замените диск: в веб-управлении сказано как."},
		CodeSpareUsed:         {"Сломался диск в хранилище {pool}, запасной встал на его место", "Файлы целы и доступны. Они переписываются на диск {disk}, это займёт несколько часов. Сломанный диск можно вынуть, когда хранилище снова станет целым."},
		CodeSpareFailed:       {"Запасной диск не встал на место сломанного в хранилище {pool}", "Файлы целы, но защиты от поломки сейчас нет. Откройте хранилище в веб-управлении и замените диск."},
		CodeTest:              {"Проверочное уведомление", "Сервер {server} может сообщать сюда о важном. Делать ничего не нужно."},
		CodePoolChange:        {"Изменение хранилища {pool} остановилось", "Файлы целы и доступны. Откройте хранилище в веб-управлении: там сказано, что мешает, и можно продолжить или вернуть как было."},
		CodeArchiveDegraded:   {"В архиве {pool} не стало диска", "Недоступны только файлы, которые лежали на нём; остальные открываются как обычно. Поставьте новый диск и выберите «Заменить диск»: файлы вернутся. Пока диска нет, не удаляйте файлы из архива."},
		CodeArchiveHeld:       {"Из архива {pool} пропало много файлов: {files}", "Защита архива остановилась, чтобы их ещё можно было вернуть. Если вы удалили их сами, подтвердите это на странице архива."},
		CodeArchiveFailed:     {"Защита архива {pool} не обновилась", "Файлы на месте, но новые пока не защищены от отказа диска. Причина: {why}."},
		CodeArchiveLost:       {"Архив {pool}: вернулись не все файлы", "Не удалось вернуть частей файлов: {files}. Обычно это файлы, которые добавили или изменили после последней ночной защиты."},
		CodeNoReserve:         {"Хранилище {pool} слишком заполнено: сломанный диск не заменить", "Файлы целы. Для замены диска нужен запас места, а его нет. Удалите лишние файлы и их старые версии, хотя бы 5 ГБ: запас вернётся сам в течение часа."},
		CodeSMART:             {"Диск {disk} сообщает о проблеме", "Скопируйте важные файлы и запланируйте замену диска."},
		CodeSpaceLow:          {"Место заканчивается: {path}", "Занято {percent} %, свободно {free}."},
		CodeSpaceFull:         {"Места почти нет: {path}", "Занято {percent} %, свободно {free}. Запись скоро остановится."},
		CodeScrubErrors:       {"Проверка пула {pool} нашла ошибки", "Ошибок: {errors}. Подробности — в журнале alpha-scrub."},
		CodeSnapshotFailed:    {"Снимок пула {pool} не сделан", "Новой версии файлов нет, прежние целы. Причина: {why}."},
		CodeSnapshotsPruned:   {"Пул {pool}: старые версии удалены", "Места мало, удалено снимков: {count}. Последние дни защищены и остались."},
		CodeSnapshotsFloor:    {"Пул {pool} заполнен на {percent} %, автоматически освободить нечего", "Остались только защищённые версии файлов. Когда место кончится, запись остановится. Удалите лишние файлы или снимки вручную."},
		CodeMassChange:        {"Необычно много изменений в пуле {pool}", "За сутки переписано или удалено {percent} % данных, файлов: {files}. Если это не вы, отключите компьютеры от сети: так выглядит работа шифровальщика. Старые версии сохранены, их автоудаление остановлено."},
		CodePoolFullOfFiles:   {"Пул {pool} заполнен на {percent} % самими файлами", "Старые версии почти не занимают места, поэтому сохранены. Удалите лишние файлы или добавьте диск. Когда места почти не останется, версии всё же начнут удаляться."},
		CodeClockWrong:        {"Часы сервера, похоже, врут: {now}", "Прошлый запуск был {last}, а с точным временем в сети сервер не сверился. Копии по расписанию и удаление старых версий ждут. Проверьте часы. Если дата верна, сохраните версию или сделайте копию вручную."},
		CodeBackupKeyWaits:    {"Ключ восстановления копии «{name}» не подтверждён", "Введите конец ключа на странице копии или выпустите новый ключ."},
		CodeBackupFailed:      {"Резервная копия «{name}» не сделана", "Прежние копии целы. Причина: {why}."},
		CodeBackupStale:       {"Давно нет резервной копии «{name}»", "Последняя удачная копия: {last}."},
		CodeBackupCheckFailed: {"Проверка копии «{name}» нашла ошибки", "Не рассчитывайте на эту копию, сделайте новую в другом месте. Причина: {why}."},
		CodeBackupDiskDone:    {"Диск «{name}» можно вынуть", "Копия сделана и проверена, диск отключён."},
		CodeRestoreDone:       {"Файлы восстановлены из копии «{name}»", "Файлов: {files}. Они лежат в {where}."},
		CodeRestoreFailed:     {"Восстановление из копии «{name}» не удалось", "Копия цела. Причина: {why}."},
	},
	"uk": {
		CodeRAIDFailed:        {"Відмовив диск пулу {array}", "Диск {disk} вибув із масиву {array}. Файли цілі, але запасу більше немає: замініть диск."},
		CodeRAIDDegraded:      {"Пул {array} без запасу", "У масиві {array} бракує диска. Файли цілі, але наступна відмова їх згубить: замініть диск."},
		CodeRAIDRebuilt:       {"Пул {array} відновлено", "Масив {array} знову з повним запасом."},
		CodeUPSBattery:        {"Зникло світло, сервер працює від батареї", "Заряд: {charge} %. Коли його стане мало, сервер сам закриє файли й вимкнеться."},
		CodeUPSBack:           {"Світло повернулося", "Сервер працював від батареї, хвилин: {minutes}."},
		CodeUPSShutdown:       {"Сервер вимикався: не було світла", "Батарея сідала, тому сервер закрив файли й вимкнувся сам. Файли цілі."},
		CodeUPSOld:            {"Час міняти батарею джерела живлення", "Вона зносилася: коли зникне світло, її може не вистачити, щоб закрити файли."},
		CodeUPSLost:           {"Джерело живлення не відповідає", "Перевірте кабель USB між ним і сервером. Поки зв’язку немає, сервер не дізнається, що світло зникло."},
		CodeStoppedHard:       {"Сервер вимкнувся, не закривши файли", "Зазвичай це зникле світло або кнопка, яку тримали довго. Система запустилася сама, сховища на місці. Файл, який записувався тієї хвилини, скопіюйте ще раз."},
		CodeCrashed:           {"Сервер завис і перезапустився сам", "Він знову працює. Якщо це повториться, завантажте файл для підтримки в розділі «Система» і надішліть його нам. Причина: {reason}"},
		CodeDiskCheck:         {"Диск {disk} не пройшов перевірку", "Він може зламатися будь-якого дня. Зробіть копію важливого й замініть диск: у вебкеруванні сказано як."},
		CodeSpareUsed:         {"Зламався диск у сховищі {pool}, запасний став на його місце", "Файли цілі й доступні. Вони переписуються на диск {disk}, це займе кілька годин. Зламаний диск можна вийняти, коли сховище знову стане цілим."},
		CodeSpareFailed:       {"Запасний диск не став на місце зламаного у сховищі {pool}", "Файли цілі, але захисту від поломки зараз немає. Відкрийте сховище у вебкеруванні й замініть диск."},
		CodeTest:              {"Перевірне сповіщення", "Сервер {server} може повідомляти сюди про важливе. Робити нічого не потрібно."},
		CodePoolChange:        {"Зміна сховища {pool} зупинилася", "Файли цілі й доступні. Відкрийте сховище у вебкеруванні: там сказано, що заважає, і можна продовжити або повернути як було."},
		CodeArchiveDegraded:   {"В архіві {pool} не стало диска", "Недоступні лише файли, що лежали на ньому; решта відкривається як завжди. Поставте новий диск і виберіть «Замінити диск»: файли повернуться. Поки диска немає, не видаляйте файли з архіву."},
		CodeArchiveHeld:       {"З архіву {pool} зникло багато файлів: {files}", "Захист архіву зупинився, щоб їх іще можна було повернути. Якщо ви видалили їх самі, підтвердьте це на сторінці архіву."},
		CodeArchiveFailed:     {"Захист архіву {pool} не оновився", "Файли на місці, але нові поки не захищені від відмови диска. Причина: {why}."},
		CodeArchiveLost:       {"Архів {pool}: повернулися не всі файли", "Не вдалося повернути частин файлів: {files}. Зазвичай це файли, які додали або змінили після останнього нічного захисту."},
		CodeNoReserve:         {"Сховище {pool} надто заповнене: зламаний диск не замінити", "Файли цілі. Для заміни диска потрібен запас місця, а його немає. Видаліть зайві файли та їхні старі версії, хоча б 5 ГБ: запас повернеться сам протягом години."},
		CodeSMART:             {"Диск {disk} повідомляє про проблему", "Скопіюйте важливі файли та заплануйте заміну диска."},
		CodeSpaceLow:          {"Місце закінчується: {path}", "Зайнято {percent} %, вільно {free}."},
		CodeSpaceFull:         {"Місця майже немає: {path}", "Зайнято {percent} %, вільно {free}. Запис скоро зупиниться."},
		CodeScrubErrors:       {"Перевірка пулу {pool} знайшла помилки", "Помилок: {errors}. Подробиці — в журналі alpha-scrub."},
		CodeSnapshotFailed:    {"Знімок пулу {pool} не зроблено", "Нової версії файлів немає, попередні цілі. Причина: {why}."},
		CodeSnapshotsPruned:   {"Пул {pool}: старі версії видалено", "Місця мало, видалено знімків: {count}. Останні дні захищені й залишилися."},
		CodeSnapshotsFloor:    {"Пул {pool} заповнено на {percent} %, автоматично звільнити нічого", "Залишилися тільки захищені версії файлів. Коли місце скінчиться, запис зупиниться. Видаліть зайві файли або знімки вручну."},
		CodeMassChange:        {"Незвично багато змін у пулі {pool}", "За добу переписано або видалено {percent} % даних, файлів: {files}. Якщо це не ви, від'єднайте комп'ютери від мережі: так виглядає робота шифрувальника. Старі версії збережено, їх автовидалення зупинено."},
		CodePoolFullOfFiles:   {"Пул {pool} заповнено на {percent} % самими файлами", "Старі версії майже не займають місця, тому збережені. Видаліть зайві файли або додайте диск. Коли місця майже не залишиться, версії все ж почнуть видалятися."},
		CodeClockWrong:        {"Годинник сервера, схоже, помиляється: {now}", "Минулий запуск був {last}, а з точним часом у мережі сервер не звірився. Копії за розкладом і видалення старих версій чекають. Перевірте годинник. Якщо дата правильна, збережіть версію або зробіть копію вручну."},
		CodeBackupKeyWaits:    {"Ключ відновлення копії «{name}» не підтверджено", "Введіть кінець ключа на сторінці копії або випустіть новий ключ."},
		CodeBackupFailed:      {"Резервну копію «{name}» не зроблено", "Попередні копії цілі. Причина: {why}."},
		CodeBackupStale:       {"Давно немає резервної копії «{name}»", "Остання вдала копія: {last}."},
		CodeBackupCheckFailed: {"Перевірка копії «{name}» знайшла помилки", "Не розраховуйте на цю копію, зробіть нову в іншому місці. Причина: {why}."},
		CodeBackupDiskDone:    {"Диск «{name}» можна вийняти", "Копію зроблено й перевірено, диск від'єднано."},
		CodeRestoreDone:       {"Файли відновлено з копії «{name}»", "Файлів: {files}. Вони лежать у {where}."},
		CodeRestoreFailed:     {"Відновлення з копії «{name}» не вдалося", "Копія ціла. Причина: {why}."},
	},
	"en": {
		CodeRAIDFailed:        {"A disk of pool {array} failed", "Disk {disk} dropped out of array {array}. Files are safe, but there is no spare left: replace the disk."},
		CodeRAIDDegraded:      {"Pool {array} has no spare", "Array {array} is missing a disk. Files are safe, but the next failure loses them: replace the disk."},
		CodeRAIDRebuilt:       {"Pool {array} is whole again", "Array {array} has its full redundancy again."},
		CodeUPSBattery:        {"The power is out, the server runs on battery", "Charge: {charge} %. When little is left, the server closes its files and turns off by itself."},
		CodeUPSBack:           {"The power is back", "The server ran on battery, minutes: {minutes}."},
		CodeUPSShutdown:       {"The server was turned off: the power was out", "The battery was running low, so the server closed its files and turned itself off. The files are safe."},
		CodeUPSOld:            {"The battery of the power supply needs replacing", "It is worn: in a power cut it may not last until all files are closed."},
		CodeUPSLost:           {"The power supply does not answer", "Check the USB cable between it and the server. Without it the server will not know that the power is out."},
		CodeStoppedHard:       {"The server went off without closing its files", "Usually the power was out, or somebody held the button. The system started by itself and the storage is there. Copy the file that was being written at that minute again."},
		CodeCrashed:           {"The server froze and restarted by itself", "It is working again. If it happens once more, download the support file in “System” and send it to us. Reason: {reason}"},
		CodeDiskCheck:         {"Disk {disk} failed its check", "It may break any day. Make a copy of what matters and replace the disk: the web admin says how."},
		CodeSpareUsed:         {"A disk of pool {pool} broke, the spare one took its place", "Files are safe and can be used. They are being written to disk {disk}, this takes several hours. Take the broken disk out when the pool is whole again."},
		CodeSpareFailed:       {"The spare disk did not take the place of the broken one in pool {pool}", "Files are safe, but nothing protects them from another failure now. Open the pool in the web admin and replace the disk."},
		CodeTest:              {"Test notice", "Server {server} can tell you here about what matters. There is nothing to do."},
		CodePoolChange:        {"The change of pool {pool} has stopped", "Files are safe and can be used. Open the pool in the web admin: it says what is in the way, and you can go on or take the change back."},
		CodeArchiveDegraded:   {"Archive {pool} has lost a disk", "Only the files that were on it are away, the others open as usual. Put in a new disk and choose “Replace disk”: the files come back. Until then, delete nothing from the archive."},
		CodeArchiveHeld:       {"Many files are gone from archive {pool}: {files}", "The protection of the archive has stopped, so that they can still be brought back. If you deleted them yourself, say so on the page of the archive."},
		CodeArchiveFailed:     {"The protection of archive {pool} was not renewed", "The files are there, but new ones are not protected against the loss of a disk yet. Reason: {why}."},
		CodeArchiveLost:       {"Archive {pool}: not every file came back", "Parts of files that could not be brought back: {files}. Usually these are files that were added or changed after the last nightly protection."},
		CodeNoReserve:         {"Pool {pool} is too full to replace a broken disk", "Files are safe. Replacing a disk needs spare room, and there is none. Delete files you do not need and their old versions, at least 5 GB: the room comes back by itself within an hour."},
		CodeSMART:             {"Disk {disk} reports a problem", "Copy important files and plan to replace the disk."},
		CodeSpaceLow:          {"Running out of space: {path}", "{percent} % used, {free} free."},
		CodeSpaceFull:         {"Almost no space: {path}", "{percent} % used, {free} free. Writing will stop soon."},
		CodeScrubErrors:       {"The check of pool {pool} found errors", "Errors: {errors}. Details in the alpha-scrub log."},
		CodeSnapshotFailed:    {"No snapshot of pool {pool}", "There is no new version of the files; the earlier ones are safe. Reason: {why}."},
		CodeSnapshotsPruned:   {"Pool {pool}: old versions deleted", "Space is short, snapshots deleted: {count}. The last days are protected and stayed."},
		CodeSnapshotsFloor:    {"Pool {pool} is {percent} % full, nothing left to free automatically", "Only protected versions of files are left. When the space runs out, writing will stop. Delete files or snapshots you do not need."},
		CodeMassChange:        {"Unusually many changes in pool {pool}", "{percent} % of the data was rewritten or deleted within a day, files: {files}. If this was not you, disconnect the computers from the network: ransomware looks like this. The old versions are kept and are no longer deleted automatically."},
		CodePoolFullOfFiles:   {"Pool {pool} is {percent} % full of files", "Old versions take almost no space, so they are kept. Delete files you do not need or add a disk. When almost no space is left, versions will be deleted after all."},
		CodeClockWrong:        {"The clock of the server looks wrong: {now}", "The last run was on {last}, and the server has not checked the time over the network. Scheduled backups and the deletion of old versions wait. Check the clock. If the date is right, save a version or make a backup by hand."},
		CodeBackupKeyWaits:    {"The recovery key of backup “{name}” is not confirmed", "Type the end of the key on the page of the backup, or issue a new key."},
		CodeBackupFailed:      {"Backup “{name}” failed", "The earlier copies are safe. Reason: {why}."},
		CodeBackupStale:       {"No backup “{name}” for a long time", "The last good copy: {last}."},
		CodeBackupCheckFailed: {"The check of backup “{name}” found errors", "Do not rely on this copy, make a new one elsewhere. Reason: {why}."},
		CodeBackupDiskDone:    {"Disk “{name}” can be unplugged", "The backup is made and checked, the disk is disconnected."},
		CodeRestoreDone:       {"Files restored from backup “{name}”", "Files: {files}. They are in {where}."},
		CodeRestoreFailed:     {"Restoring from backup “{name}” failed", "The backup is safe. Reason: {why}."},
	},
}

// whys are the reasons of failed copies, snapshots and archives (the codes of
// backup.ErrorCode) as the end of a sentence. What restic, ssh or btrfs said is
// English and for the page with the details only (BUG-970).
var whys = map[string]map[string]string{
	"ru": {
		"full": "закончилось место", "auth": "отказано в доступе, проверьте имя, пароль или ключ", "network": "нет связи с местом, где лежат копии",
		"disk": "диск не подключён или не читается", "key": "ключ не подходит к этим копиям", "missing": "в этом месте нет копий",
		"host_key": "по этому адресу отвечает другая машина", "partial": "не все файлы удалось прочитать", "stopped": "работа прервалась, сервер выключился или перезагрузился",
		"damaged": "данные в копии повреждены", "mismatch": "пробное восстановление вернуло другие данные", "other": "неизвестна, подробности в веб-управлении сервера",
	},
	"uk": {
		"full": "скінчилося місце", "auth": "відмовлено в доступі, перевірте ім’я, пароль або ключ", "network": "немає зв’язку з місцем, де лежать копії",
		"disk": "диск не під’єднано або він не читається", "key": "ключ не підходить до цих копій", "missing": "у цьому місці немає копій",
		"host_key": "за цією адресою відповідає інша машина", "partial": "не всі файли вдалося прочитати", "stopped": "роботу перервано, сервер вимкнувся або перезавантажився",
		"damaged": "дані в копії пошкоджено", "mismatch": "пробне відновлення повернуло інші дані", "other": "невідома, подробиці у вебкеруванні сервера",
	},
	"en": {
		"full": "there is no room left", "auth": "access refused, check the name, the password or the key", "network": "no connection to the place of the copies",
		"disk": "the disk is not connected or cannot be read", "key": "the key does not fit these copies", "missing": "there are no copies in this place",
		"host_key": "another machine answers at this address", "partial": "some files could not be read", "stopped": "the work was cut off, the server was turned off or restarted",
		"damaged": "the data in the copy is damaged", "mismatch": "a trial restore returned different data", "other": "unknown, the web admin of the server has the details",
	},
}

// why is the code of the reason: the one that came with the notice, or what
// the error tells by itself. Snapshots, archives and older notices have none.
func why(params map[string]string) string {
	if code := params["reason"]; whys["en"][code] != "" {
		return code
	}
	said := strings.ToLower(params["error"])
	for _, x := range [][2]string{{"no space left", "full"}, {"read-only file system", "disk"}, {"input/output error", "disk"}, {"signal: ", "stopped"}} {
		if strings.Contains(said, x[0]) {
			return x[1]
		}
	}
	return "other"
}

// Text is the title and body of n in lang (ru, uk, en; en otherwise).
func Text(n Notice, lang string) (title, body string) {
	t, ok := texts[lang]
	if !ok {
		t, lang = texts["en"], "en"
	}
	pair, ok := t[n.Code]
	if !ok {
		return n.Code, ""
	}
	fill := func(s string) string {
		s = strings.ReplaceAll(s, "{why}", whys[lang][why(n.Params)])
		for k, v := range n.Params {
			if k == "free" {
				v = roomIn(v, lang)
			}
			s = strings.ReplaceAll(s, "{"+k+"}", v)
		}
		return s
	}
	return fill(pair[0]), fill(pair[1])
}
