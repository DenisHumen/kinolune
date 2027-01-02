// SPDX-License-Identifier: MPL-2.0

//! The words of every notice: code, title, what to do. `alpha-admin` has the
//! same ones (`internal/notify/sources.go`) for its pages; a test compares them.

pub type Words = (&'static str, &'static str, &'static str);

#[rustfmt::skip]
pub const RU: &[Words] = &[
    ("archive_degraded", "В архиве {pool} не стало диска", "Недоступны только файлы, которые лежали на нём; остальные открываются как обычно. Поставьте новый диск и выберите «Заменить диск»: файлы вернутся. Пока диска нет, не удаляйте файлы из архива."),
    ("archive_failed", "Защита архива {pool} не обновилась", "Файлы на месте, но новые пока не защищены от отказа диска. Причина: {error}"),
    ("archive_held", "Из архива {pool} пропало много файлов: {files}", "Защита архива остановилась, чтобы их ещё можно было вернуть. Если вы удалили их сами, подтвердите это на странице архива."),
    ("archive_lost", "Архив {pool}: вернулись не все файлы", "Не удалось вернуть частей файлов: {files}. Обычно это файлы, которые добавили или изменили после последней ночной защиты."),
    ("backup_check_failed", "Проверка копии «{name}» нашла ошибки", "Не рассчитывайте на эту копию, сделайте новую в другом месте. Подробности: {error}"),
    ("backup_disk_done", "Диск «{name}» можно вынуть", "Копия сделана и проверена, диск отключён."),
    ("backup_failed", "Резервная копия «{name}» не сделана", "Прежние копии целы. Причина: {error}"),
    ("backup_key_waits", "Ключ восстановления копии «{name}» не подтверждён", "Введите конец ключа на странице копии или выпустите новый ключ."),
    ("backup_stale", "Давно нет резервной копии «{name}»", "Последняя удачная копия: {last}."),
    ("clock_wrong", "Часы сервера, похоже, врут: {now}", "Прошлый запуск был {last}, а с точным временем в сети сервер не сверился. Копии по расписанию и удаление старых версий ждут. Проверьте часы. Если дата верна, сохраните версию или сделайте копию вручную."),
    ("crashed", "Сервер завис и перезапустился сам", "Он снова работает. Если это повторится, скачайте файл для поддержки в разделе «Система» и пришлите его нам. Причина: {reason}"),
    ("disk_check_failed", "Диск {disk} не прошёл проверку", "Он может сломаться в любой день. Сделайте копию важного и замените диск: в веб-управлении сказано как."),
    ("disk_smart", "Диск {disk} сообщает о проблеме", "{message}"),
    ("mass_change", "Необычно много изменений в пуле {pool}", "За сутки переписано или удалено {percent} % данных, файлов: {files}. Если это не вы, отключите компьютеры от сети: так выглядит работа шифровальщика. Старые версии сохранены, их автоудаление остановлено."),
    ("no_reserve", "Хранилище {pool} слишком заполнено: сломанный диск не заменить", "Файлы целы. Для замены диска нужен запас места, а его нет. Удалите лишние файлы и их старые версии, хотя бы 5 ГБ: запас вернётся сам в течение часа."),
    ("pool_change", "Изменение хранилища {pool} остановилось", "Файлы целы и доступны. Откройте хранилище в веб-управлении: там сказано, что мешает, и можно продолжить или вернуть как было."),
    ("pool_full_of_files", "Пул {pool} заполнен на {percent} % самими файлами", "Старые версии почти не занимают места, поэтому сохранены. Удалите лишние файлы или добавьте диск. Когда места почти не останется, версии всё же начнут удаляться."),
    ("raid_degraded", "Пул {array} без запаса", "В массиве {array} не хватает диска. Файлы целы, но следующий отказ их погубит: замените диск."),
    ("raid_disk_failed", "Отказал диск пула {array}", "Диск {disk} выбыл из массива {array}. Файлы целы, но запаса больше нет: замените диск."),
    ("raid_rebuilt", "Пул {array} восстановлен", "Массив {array} снова с полным запасом."),
    ("restore_done", "Файлы восстановлены из копии «{name}»", "Файлов: {files}. Они лежат в {where}."),
    ("restore_failed", "Восстановление из копии «{name}» не удалось", "Копия цела. Причина: {error}"),
    ("scrub_errors", "Проверка пула {pool} нашла ошибки", "Ошибок: {errors}. Подробности — в журнале alpha-scrub."),
    ("snapshot_failed", "Снимок пула {pool} не сделан", "Новой версии файлов нет, прежние целы. Причина: {error}"),
    ("snapshots_floor", "Пул {pool} заполнен на {percent} %, автоматически освободить нечего", "Остались только защищённые версии файлов. Когда место кончится, запись остановится. Удалите лишние файлы или снимки вручную."),
    ("snapshots_pruned", "Пул {pool}: старые версии удалены", "Места мало, удалено снимков: {count}. Последние дни защищены и остались."),
    ("space_full", "Места почти нет: {path}", "Занято {percent} %, свободно {free}. Запись скоро остановится."),
    ("space_low", "Место заканчивается: {path}", "Занято {percent} %, свободно {free}."),
    ("spare_failed", "Запасной диск не встал на место сломанного в хранилище {pool}", "Файлы целы, но защиты от поломки сейчас нет. Откройте хранилище в веб-управлении и замените диск."),
    ("spare_used", "Сломался диск в хранилище {pool}, запасной встал на его место", "Файлы целы и доступны. Они переписываются на диск {disk}, это займёт несколько часов. Сломанный диск можно вынуть, когда хранилище снова станет целым."),
    ("stopped_hard", "Сервер выключился, не закрыв файлы", "Обычно это пропавший свет или кнопка, которую держали долго. Система запустилась сама, хранилища на месте. Файл, который записывался в ту минуту, скопируйте ещё раз."),
    ("test", "Проверочное уведомление", "Сервер {server} может сообщать сюда о важном. Делать ничего не нужно."),
    ("ups_battery_old", "Пора менять батарею источника питания", "Она износилась: когда пропадёт свет, её может не хватить, чтобы закрыть файлы."),
    ("ups_lost", "Источник питания не отвечает", "Проверьте кабель USB между ним и сервером. Пока связи нет, сервер не узнает, что свет пропал."),
    ("ups_on_battery", "Пропал свет, сервер работает от батареи", "Заряд: {charge} %. Когда его станет мало, сервер сам закроет файлы и выключится."),
    ("ups_power_back", "Свет вернулся", "Сервер работал от батареи, минут: {minutes}."),
    ("ups_shutdown", "Сервер выключался: не было света", "Батарея садилась, поэтому сервер закрыл файлы и выключился сам. Файлы целы."),
];

#[rustfmt::skip]
pub const UK: &[Words] = &[
    ("archive_degraded", "В архіві {pool} не стало диска", "Недоступні лише файли, що лежали на ньому; решта відкривається як завжди. Поставте новий диск і виберіть «Замінити диск»: файли повернуться. Поки диска немає, не видаляйте файли з архіву."),
    ("archive_failed", "Захист архіву {pool} не оновився", "Файли на місці, але нові поки не захищені від відмови диска. Причина: {error}"),
    ("archive_held", "З архіву {pool} зникло багато файлів: {files}", "Захист архіву зупинився, щоб їх іще можна було повернути. Якщо ви видалили їх самі, підтвердьте це на сторінці архіву."),
    ("archive_lost", "Архів {pool}: повернулися не всі файли", "Не вдалося повернути частин файлів: {files}. Зазвичай це файли, які додали або змінили після останнього нічного захисту."),
    ("backup_check_failed", "Перевірка копії «{name}» знайшла помилки", "Не розраховуйте на цю копію, зробіть нову в іншому місці. Подробиці: {error}"),
    ("backup_disk_done", "Диск «{name}» можна вийняти", "Копію зроблено й перевірено, диск від'єднано."),
    ("backup_failed", "Резервну копію «{name}» не зроблено", "Попередні копії цілі. Причина: {error}"),
    ("backup_key_waits", "Ключ відновлення копії «{name}» не підтверджено", "Введіть кінець ключа на сторінці копії або випустіть новий ключ."),
    ("backup_stale", "Давно немає резервної копії «{name}»", "Остання вдала копія: {last}."),
    ("clock_wrong", "Годинник сервера, схоже, помиляється: {now}", "Минулий запуск був {last}, а з точним часом у мережі сервер не звірився. Копії за розкладом і видалення старих версій чекають. Перевірте годинник. Якщо дата правильна, збережіть версію або зробіть копію вручну."),
    ("crashed", "Сервер завис і перезапустився сам", "Він знову працює. Якщо це повториться, завантажте файл для підтримки в розділі «Система» і надішліть його нам. Причина: {reason}"),
    ("disk_check_failed", "Диск {disk} не пройшов перевірку", "Він може зламатися будь-якого дня. Зробіть копію важливого й замініть диск: у вебкеруванні сказано як."),
    ("disk_smart", "Диск {disk} повідомляє про проблему", "{message}"),
    ("mass_change", "Незвично багато змін у пулі {pool}", "За добу переписано або видалено {percent} % даних, файлів: {files}. Якщо це не ви, від'єднайте комп'ютери від мережі: так виглядає робота шифрувальника. Старі версії збережено, їх автовидалення зупинено."),
    ("no_reserve", "Сховище {pool} надто заповнене: зламаний диск не замінити", "Файли цілі. Для заміни диска потрібен запас місця, а його немає. Видаліть зайві файли та їхні старі версії, хоча б 5 ГБ: запас повернеться сам протягом години."),
    ("pool_change", "Зміна сховища {pool} зупинилася", "Файли цілі й доступні. Відкрийте сховище у вебкеруванні: там сказано, що заважає, і можна продовжити або повернути як було."),
    ("pool_full_of_files", "Пул {pool} заповнено на {percent} % самими файлами", "Старі версії майже не займають місця, тому збережені. Видаліть зайві файли або додайте диск. Коли місця майже не залишиться, версії все ж почнуть видалятися."),
    ("raid_degraded", "Пул {array} без запасу", "У масиві {array} бракує диска. Файли цілі, але наступна відмова їх згубить: замініть диск."),
    ("raid_disk_failed", "Відмовив диск пулу {array}", "Диск {disk} вибув із масиву {array}. Файли цілі, але запасу більше немає: замініть диск."),
    ("raid_rebuilt", "Пул {array} відновлено", "Масив {array} знову з повним запасом."),
    ("restore_done", "Файли відновлено з копії «{name}»", "Файлів: {files}. Вони лежать у {where}."),
    ("restore_failed", "Відновлення з копії «{name}» не вдалося", "Копія ціла. Причина: {error}"),
    ("scrub_errors", "Перевірка пулу {pool} знайшла помилки", "Помилок: {errors}. Подробиці — в журналі alpha-scrub."),
    ("snapshot_failed", "Знімок пулу {pool} не зроблено", "Нової версії файлів немає, попередні цілі. Причина: {error}"),
    ("snapshots_floor", "Пул {pool} заповнено на {percent} %, автоматично звільнити нічого", "Залишилися тільки захищені версії файлів. Коли місце скінчиться, запис зупиниться. Видаліть зайві файли або знімки вручну."),
    ("snapshots_pruned", "Пул {pool}: старі версії видалено", "Місця мало, видалено знімків: {count}. Останні дні захищені й залишилися."),
    ("space_full", "Місця майже немає: {path}", "Зайнято {percent} %, вільно {free}. Запис скоро зупиниться."),
    ("space_low", "Місце закінчується: {path}", "Зайнято {percent} %, вільно {free}."),
    ("spare_failed", "Запасний диск не став на місце зламаного у сховищі {pool}", "Файли цілі, але захисту від поломки зараз немає. Відкрийте сховище у вебкеруванні й замініть диск."),
    ("spare_used", "Зламався диск у сховищі {pool}, запасний став на його місце", "Файли цілі й доступні. Вони переписуються на диск {disk}, це займе кілька годин. Зламаний диск можна вийняти, коли сховище знову стане цілим."),
    ("stopped_hard", "Сервер вимкнувся, не закривши файли", "Зазвичай це зникле світло або кнопка, яку тримали довго. Система запустилася сама, сховища на місці. Файл, який записувався тієї хвилини, скопіюйте ще раз."),
    ("test", "Перевірне сповіщення", "Сервер {server} може повідомляти сюди про важливе. Робити нічого не потрібно."),
    ("ups_battery_old", "Час міняти батарею джерела живлення", "Вона зносилася: коли зникне світло, її може не вистачити, щоб закрити файли."),
    ("ups_lost", "Джерело живлення не відповідає", "Перевірте кабель USB між ним і сервером. Поки зв’язку немає, сервер не дізнається, що світло зникло."),
    ("ups_on_battery", "Зникло світло, сервер працює від батареї", "Заряд: {charge} %. Коли його стане мало, сервер сам закриє файли й вимкнеться."),
    ("ups_power_back", "Світло повернулося", "Сервер працював від батареї, хвилин: {minutes}."),
    ("ups_shutdown", "Сервер вимикався: не було світла", "Батарея сідала, тому сервер закрив файли й вимкнувся сам. Файли цілі."),
];

#[rustfmt::skip]
pub const EN: &[Words] = &[
    ("archive_degraded", "Archive {pool} has lost a disk", "Only the files that were on it are away, the others open as usual. Put in a new disk and choose “Replace disk”: the files come back. Until then, delete nothing from the archive."),
    ("archive_failed", "The protection of archive {pool} was not renewed", "The files are there, but new ones are not protected against the loss of a disk yet. Reason: {error}"),
    ("archive_held", "Many files are gone from archive {pool}: {files}", "The protection of the archive has stopped, so that they can still be brought back. If you deleted them yourself, say so on the page of the archive."),
    ("archive_lost", "Archive {pool}: not every file came back", "Parts of files that could not be brought back: {files}. Usually these are files that were added or changed after the last nightly protection."),
    ("backup_check_failed", "The check of backup “{name}” found errors", "Do not rely on this copy, make a new one elsewhere. Details: {error}"),
    ("backup_disk_done", "Disk “{name}” can be unplugged", "The backup is made and checked, the disk is disconnected."),
    ("backup_failed", "Backup “{name}” failed", "The earlier copies are safe. Reason: {error}"),
    ("backup_key_waits", "The recovery key of backup “{name}” is not confirmed", "Type the end of the key on the page of the backup, or issue a new key."),
    ("backup_stale", "No backup “{name}” for a long time", "The last good copy: {last}."),
    ("clock_wrong", "The clock of the server looks wrong: {now}", "The last run was on {last}, and the server has not checked the time over the network. Scheduled backups and the deletion of old versions wait. Check the clock. If the date is right, save a version or make a backup by hand."),
    ("crashed", "The server froze and restarted by itself", "It is working again. If it happens once more, download the support file in “System” and send it to us. Reason: {reason}"),
    ("disk_check_failed", "Disk {disk} failed its check", "It may break any day. Make a copy of what matters and replace the disk: the web admin says how."),
    ("disk_smart", "Disk {disk} reports a problem", "{message}"),
    ("mass_change", "Unusually many changes in pool {pool}", "{percent} % of the data was rewritten or deleted within a day, files: {files}. If this was not you, disconnect the computers from the network: ransomware looks like this. The old versions are kept and are no longer deleted automatically."),
    ("no_reserve", "Pool {pool} is too full to replace a broken disk", "Files are safe. Replacing a disk needs spare room, and there is none. Delete files you do not need and their old versions, at least 5 GB: the room comes back by itself within an hour."),
    ("pool_change", "The change of pool {pool} has stopped", "Files are safe and can be used. Open the pool in the web admin: it says what is in the way, and you can go on or take the change back."),
    ("pool_full_of_files", "Pool {pool} is {percent} % full of files", "Old versions take almost no space, so they are kept. Delete files you do not need or add a disk. When almost no space is left, versions will be deleted after all."),
    ("raid_degraded", "Pool {array} has no spare", "Array {array} is missing a disk. Files are safe, but the next failure loses them: replace the disk."),
    ("raid_disk_failed", "A disk of pool {array} failed", "Disk {disk} dropped out of array {array}. Files are safe, but there is no spare left: replace the disk."),
    ("raid_rebuilt", "Pool {array} is whole again", "Array {array} has its full redundancy again."),
    ("restore_done", "Files restored from backup “{name}”", "Files: {files}. They are in {where}."),
    ("restore_failed", "Restoring from backup “{name}” failed", "The backup is safe. Reason: {error}"),
    ("scrub_errors", "The check of pool {pool} found errors", "Errors: {errors}. Details in the alpha-scrub log."),
    ("snapshot_failed", "No snapshot of pool {pool}", "There is no new version of the files; the earlier ones are safe. Reason: {error}"),
    ("snapshots_floor", "Pool {pool} is {percent} % full, nothing left to free automatically", "Only protected versions of files are left. When the space runs out, writing will stop. Delete files or snapshots you do not need."),
    ("snapshots_pruned", "Pool {pool}: old versions deleted", "Space is short, snapshots deleted: {count}. The last days are protected and stayed."),
    ("space_full", "Almost no space: {path}", "{percent} % used, {free} free. Writing will stop soon."),
    ("space_low", "Running out of space: {path}", "{percent} % used, {free} free."),
    ("spare_failed", "The spare disk did not take the place of the broken one in pool {pool}", "Files are safe, but nothing protects them from another failure now. Open the pool in the web admin and replace the disk."),
    ("spare_used", "A disk of pool {pool} broke, the spare one took its place", "Files are safe and can be used. They are being written to disk {disk}, this takes several hours. Take the broken disk out when the pool is whole again."),
    ("stopped_hard", "The server went off without closing its files", "Usually the power was out, or somebody held the button. The system started by itself and the storage is there. Copy the file that was being written at that minute again."),
    ("test", "Test notice", "Server {server} can tell you here about what matters. There is nothing to do."),
    ("ups_battery_old", "The battery of the power supply needs replacing", "It is worn: in a power cut it may not last until all files are closed."),
    ("ups_lost", "The power supply does not answer", "Check the USB cable between it and the server. Without it the server will not know that the power is out."),
    ("ups_on_battery", "The power is out, the server runs on battery", "Charge: {charge} %. When little is left, the server closes its files and turns off by itself."),
    ("ups_power_back", "The power is back", "The server ran on battery, minutes: {minutes}."),
    ("ups_shutdown", "The server was turned off: the power was out", "The battery was running low, so the server closed its files and turned itself off. The files are safe."),
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_as_alpha_admin() {
        let go = include_str!("../../../admin/internal/notify/sources.go");
        let quote = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
        for list in [RU, UK, EN] {
            assert_eq!(list.len(), EN.len());
            for (code, title, body) in list {
                let words = format!("{{\"{}\", \"{}\"}},", quote(title), quote(body));
                assert!(go.contains(&words), "{code} changed in Go: {words}");
            }
        }
        // Every pair of the Go tables is here.
        let pairs = go
            .lines()
            .filter(|l| l.starts_with("\t\tCode") && l.contains(": "))
            .count();
        assert_eq!(pairs, 3 * EN.len());
    }
}
