from lib import *
OUT = []

def pad(pos, size=28):
    # diamond of four dots, one filled: face button by position
    pts = {'n':(12,5),'e':(19,12),'s':(12,19),'w':(5,12)}
    dots = ''.join(f'<circle cx="{x}" cy="{y}" r="3.2" fill="{"currentColor" if k==pos else "none"}" stroke="currentColor" stroke-width="1.6"/>' for k,(x,y) in pts.items())
    return f'<svg width="{size}" height="{size}" viewBox="0 0 24 24" style="display:block;flex:none">{dots}</svg>'

def tvtop(sel='Главная', glass='g-thin', dim=False, foc=None, alert=False):
    tabs = ''.join(f'<div class="tab {"sel" if t==sel else ""} {"foc" if t==foc else ""}">{t}</div>' for t in ['Главная','Фильмы','Сериалы','Twitch','Музыка'])
    net = ic('wifi',36)
    al = lamp('err','g l12') if alert else ''
    return f'''<div class="tvtop">
  <div class="avatar">А</div>
  <div class="tabs {glass}">{tabs}</div>
  <div class="rcap {glass}"><div class="hit">{ic('search',36)}</div><div class="hit">{ic('settings',36)}</div><div class="sep"></div>
    <div class="net">{al}{net}<span class="c tn" style="color:var(--t1)">21:40</span></div></div>
</div>'''

def shelf(top, title, start=0, focus=None, labels=None):
    labels = labels or []
    cards = ''
    for i in range(5):
        t, s, p = labels[i] if i < len(labels) else ('', '', 0)
        f = (i == focus)
        tr = 'transform:scale(1.08);box-shadow:0 20px 50px rgba(0,0,0,.55);' if f else ''
        ring = 'ringtv' if f else ''
        hl = '<div class="abs" style="inset:0;background:linear-gradient(135deg,rgba(255,255,255,.12),rgba(255,255,255,0) 40%)"></div>' if f else ''
        cards += f'''<div style="width:410px;flex:none"><div class="card169 {ring}" style="{tr}">{art(start+i)}{hl}<div class="prog"><i style="width:{p}%"></i></div></div>
  <div class="b" style="margin-top:{36 if f else 20}px">{t}</div><div class="c s2">{s}</div></div>'''
    return f'''<div class="abs t3" style="left:80px;top:{top}px">{title}</div>
<div class="abs row" style="left:80px;top:{top+66}px;gap:40px;align-items:flex-start">{cards}</div>'''

LAB = [('Северный ветер','2 сезон, 4 серия · осталось 31 мин',38),('Дом у маяка','Осталось 1 ч 12 мин',46),('Тихая гавань','1 сезон, 7 серия · осталось 12 мин',74),('Ночная смена','Осталось 54 мин',21),('Письма с юга','Осталось 20 мин',60)]

def home_body(focus=0, note=True, dim=''):
    posters = ''.join(f'<div class="poster">{art(i+3,260,390)}</div>' for i in range(7))
    n = f'''<div class="abs g-regular" style="right:80px;top:148px;width:520px;padding:24px;border-radius:32px">
  <div class="b">Обновление скачано</div><div class="c" style="color:var(--t1);font-weight:400;margin-top:4px">Установится ночью, в 3:00, когда никто не смотрит</div></div>''' if note else ''
    return f'''<div class="abs" style="left:0;top:0;width:1920px;height:700px">{art(0,1920,700,mpos=(0.56,0.30,0.16))}</div>
<div class="abs" style="left:0;top:0;width:1920px;height:700px;background:linear-gradient(180deg,rgba(8,8,10,.35) 0,rgba(8,8,10,.25) 40%,#08080A 100%)"></div>
{tvtop()}
<div class="abs" style="left:80px;top:226px;width:900px">
  <div class="d2">Северный ветер</div>
  <div class="c" style="margin-top:8px;color:var(--t1)">Сериал · 2 сезон, 4 серия · осталось 31 мин</div>
  <div class="p" style="margin-top:16px;max-width:640px">Метеоролог возвращается на станцию, где двадцать лет назад пропала экспедиция её отца</div>
</div>
{shelf(520,'Продолжить просмотр',0,focus,LAB)}
<div class="abs t3" style="left:80px;top:956px">Недавно добавлено</div>
<div class="abs row" style="left:80px;top:1014px;gap:40px">{posters}</div>{n}'''

OUT.append(page('tv-01-home',1920,1080,home_body(),'tv','Режим ТВ — главная'))

# ---- quick menu
def tile(icon, label, val):
    return f'''<div style="width:240px;height:136px;border-radius:24px;background:rgba(244,244,245,.08);padding:20px 24px;display:flex;flex-direction:column;justify-content:space-between">
  <div class="row" style="justify-content:space-between">{ic(icon,36)}<span class="c" style="color:var(--t2g)">{val}</span></div><div class="b">{label}</div></div>'''
qm = f'''<div class="scrim"></div>
<div class="abs g-thick" style="right:80px;top:60px;width:560px;height:960px;border-radius:32px;padding:32px;display:flex;flex-direction:column;gap:16px">
  <div style="height:98px"><div class="d2 tn">21:40</div><div class="c" style="color:var(--t2g)">суббота, 19 декабря</div></div>
  <div class="row" style="height:88px;border-radius:24px;background:rgba(244,244,245,.08);padding:0 24px;gap:16px">{lamp('ok','l12')}<span class="b">Смотрят 2 устройства</span></div>
  <div class="row" style="height:88px;border-radius:24px;background:rgba(244,244,245,.08);padding:0 24px;gap:16px;position:relative;overflow:hidden">
    <div class="abs" style="left:0;top:0;bottom:0;width:40%;background:rgba(244,244,245,.16)"></div>
    <div style="position:relative">{ic('volume',36)}</div><span class="b" style="position:relative">Громкость</span><span class="b tn" style="margin-left:auto;position:relative">40</span></div>
  <div style="display:grid;grid-template-columns:240px 240px;gap:16px;height:288px">
    {tile('wifi','Сеть','Дом 5G')}{tile('volume','Звук','Телевизор')}{tile('remote','Пульты','Геймпад')}{tile('notification','Уведомления','2 новых')}</div>
  <div class="row ringtv" style="height:96px;border-radius:24px;background:var(--inv);color:var(--on-inv);padding:0 24px;gap:20px">{ic('sleep',36)}<div><div class="b">Сон</div><div class="c" style="color:var(--on-inv2)">Гаснет только экран</div></div></div>
  <div class="row" style="gap:16px"><div class="pill grow" style="padding:0 16px">Перезагрузить</div><div class="pill grow" style="padding:0 16px">Выключить</div></div>
  <div class="pill">Открыть рабочий стол</div>
</div>'''
def solid_top():
    return tvtop().replace('g-thin','g-solid')
qmbody = home_body(focus=None, note=False).replace(tvtop(), solid_top()) + qm
OUT.append(page('tv-02-quick-menu',1920,1080,qmbody,'tv','Режим ТВ — быстрое меню'))

# ---- settings
def srow(icon, t, d='', v='', foc=False):
    dd = f'<div class="c s2">{d}</div>' if d else ''
    return f'<div class="trow {"foc ringtv" if foc else ""}" style="{"transform:scale(1.02);" if foc else ""}">{ic(icon,48)}<div><div class="t3">{t}</div>{dd}</div><div class="val">{v}</div></div>'
def settings(icon, title, desc, rows, name, ttl):
    b = f'''{tvtop(sel=None, glass='matte')}
<div class="abs" style="left:80px;top:300px;width:640px">{ic(icon,160)}<div class="t1" style="margin-top:40px">{title}</div><div class="p s2" style="margin-top:16px">{desc}</div></div>
<div class="abs col" style="left:880px;top:164px;width:960px;gap:8px">{rows}</div>'''
    OUT.append(page(name,1920,1080,b,'tv',ttl))
rows = (srow('wifi','Сеть','Дом 5G, сервер доступен','',True)+srow('television','Экран','','4K, 60 Гц')+srow('volume','Звук','','Телевизор')
  +srow('remote','Пульты и геймпады','','2 устройства')+srow('download','Обновления','Скачано, установится в 3:00','0.1.2')
  +srow('hard-drive','Хранилище','','Свободно 392 ГБ')+srow('power','Питание и запуск')+srow('access','Специальные возможности')+srow('profiles','Профили и учётная запись'))
settings('wifi','Сеть','Подключение по кабелю и Wi‑Fi, адрес сервера в домашней сети',rows,'tv-03-settings','Режим ТВ — настройки')
rows = (srow('television','Что открывать первым','При включении','Режим ТВ')+srow('sleep','Сон при простое','Экран гаснет, сервер работает','30 минут',True)
  +srow('power','Кнопка питания','Удержание 3 секунды открывает меню питания','Сон')+srow('clock','Настоящая приостановка','Сервер недоступен, пока спит','Выкл')
  +srow('refresh','Перезагрузить')+srow('power','Выключить'))
settings('power','Питание и запуск','Что открывается при включении и когда гаснет экран',rows,'tv-04-settings-power','Режим ТВ — питание и запуск')

# ---- power menu and confirmation
def hint(items):
    return '<div class="row c" style="gap:32px;color:var(--t2g);justify-content:center;margin-top:24px">' + ''.join(f'<span class="row" style="gap:12px">{pad(p)}{t}</span>' for p,t in items) + '</div>'
def drow(icon,t,d='',foc=False):
    dd = f'<div class="c" style="color:{"var(--on-inv2)" if foc else "var(--t2g)"}">{d}</div>' if d else ''
    st = 'background:var(--inv);color:var(--on-inv)' if foc else 'background:rgba(244,244,245,.08)'
    return f'<div class="row {"ringtv" if foc else ""}" style="height:{104 if d else 88}px;border-radius:24px;padding:0 32px;gap:24px;{st}">{ic(icon,48)}<div><div class="t3">{t}</div>{dd}</div></div>'
pm = f'''<div class="scrim"></div><div class="abs g-thick" style="left:560px;top:238px;width:800px;border-radius:32px;padding:32px">
  <div class="t2" style="margin-bottom:24px">Питание</div>
  <div class="col" style="gap:8px">{drow('sleep','Сон','Гаснет только экран, сервер работает',True)}{drow('refresh','Перезагрузить')}{drow('power','Выключить')}</div>
  <div class="row" style="margin-top:24px;justify-content:flex-end"><div class="pill">Отмена</div></div>
  {hint([('s','Выбрать'),('e','Назад')])}
</div>'''
OUT.append(page('tv-05-power-menu',1920,1080,home_body(None,False).replace(tvtop(), solid_top())+pm,'tv','Режим ТВ — меню питания'))
cf = f'''<div class="scrim"></div><div class="abs g-thick" style="left:520px;top:332px;width:880px;border-radius:32px;padding:32px">
  <div class="t2">Выключить сервер?</div>
  <div class="p" style="margin-top:16px;color:var(--t2g)">Сейчас смотрят 2 устройства: телевизор в спальне и телефон Анны. Просмотр на них прервётся</div>
  <div class="row" style="margin-top:32px;gap:16px;justify-content:flex-end"><div class="pill danger">Выключить</div><div class="pill foc ringtv" style="transform:scale(1.05)">Отмена</div></div>
  {hint([('s','Выбрать'),('e','Назад')])}
</div>'''
OUT.append(page('tv-06-power-confirm',1920,1080,home_body(None,False).replace(tvtop(), solid_top())+cf,'tv','Режим ТВ — подтверждение выключения'))

# ---- desktop switch frame, shared with boot
def bootframe(l1='', l2='', bar=None, esc='', indet=False, markop=1):
    barh = ''
    if bar is not None: barh = f'<div class="bar"><i style="width:{bar}%"></i></div>'
    if indet: barh = '<div class="bar"><i style="width:48px;margin-left:96px"></i></div>'
    return f'''<div class="mark" style="top:436px;opacity:{markop}">{mark(128)}</div>{barh}
<div class="bl1">{l1}</div><div class="bl2">{l2}</div><div class="besc">{esc}</div>'''
OUT.append(page('tv-07-desktop-switch',1920,1080,bootframe('Запуск рабочего стола…',indet=True),'tv bootf','Смена сеанса: режим ТВ → рабочий стол'))

# ---- player bar (liquid glass, clear)
pl = f'''<div class="abs" style="inset:0">{art(2,1920,1080)}</div>
<div class="abs" style="left:0;right:0;bottom:0;height:420px;background:linear-gradient(180deg,rgba(0,0,0,0),rgba(0,0,0,.62))"></div>
<div class="abs" style="left:80px;bottom:176px"><div class="t2">Тихая гавань</div><div class="c" style="color:var(--t1)">1 сезон, 7 серия · «Отлив»</div></div>
<div class="abs g-clear row" style="left:80px;right:80px;bottom:60px;height:88px;border-radius:44px;padding:0 20px;gap:20px">
  <div class="row ringtv" style="width:56px;height:56px;border-radius:28px;background:var(--inv);color:var(--on-inv);justify-content:center">{ic('pause',32)}</div>
  {ic('seek-back',36)}{ic('seek-forward',36)}
  <span class="m">31:08</span>
  <div class="grow" style="height:6px;border-radius:3px;background:rgba(244,244,245,.28)"><div style="width:72%;height:6px;border-radius:3px;background:var(--t1)"></div></div>
  <span class="m">−12:04</span>
  {ic('subtitles',36)}{ic('audio-track',36)}{ic('chapters',36)}<div style="width:1px;height:32px;background:rgba(244,244,245,.16)"></div>{ic('sliders',36)}
</div>'''
OUT.append(page('tv-08-player',1920,1080,pl,'tv','Режим ТВ — панель плеера (жидкое стекло)'))

# ---- on-screen keyboard
def key(ch, w=120, foc=False, icon=None):
    st = 'background:var(--inv);color:var(--on-inv);transform:scale(1.06)' if foc else 'background:#1F1F21'
    inner = ic(icon,36) if icon else ch
    return f'<div class="{"ringtv" if foc else ""}" style="width:{w}px;height:72px;border-radius:16px;display:grid;place-items:center;font-size:31px;line-height:38px;font-weight:500;{st}">{inner}</div>'
krows = ['1234567890-=','qwertyuiop[]',"asdfghjkl;'",'zxcvbnm,./']
kb = ''
for r in krows:
    kb += '<div class="row" style="gap:8px;justify-content:center">' + ''.join(key(c, foc=(c=='k')) for c in r) + '</div>'
kb += f'<div class="row" style="gap:8px;justify-content:center">{key("",184,icon="shift")}{key("",184,icon="language")}{key("Пробел",632)}{key("",184,icon="backspace")}<div style="width:312px;height:72px;border-radius:16px;display:grid;place-items:center;font-size:31px;font-weight:500;background:rgba(244,244,245,.16)">Готово</div></div>'
kbd = f'''<div class="abs" style="left:440px;top:96px;width:1040px"><div class="t1">Пароль сети «Дом 5G»</div>
 <div class="row" style="margin-top:24px;height:96px;border-radius:24px;background:var(--el);border:1px solid var(--ctl);padding:0 32px;font-size:38px;letter-spacing:.12em">••••••••••<span style="letter-spacing:0">k</span><span style="width:3px;height:44px;background:var(--t1);margin-left:4px"></span></div></div>
<div class="abs col" style="left:160px;top:400px;width:1600px;padding:36px;border-radius:32px;background:var(--el);gap:8px">{kb}</div>
<div class="abs row c" style="left:0;right:0;top:920px;justify-content:center;gap:40px;color:var(--t2)">
 <span class="row" style="gap:12px">{pad('w')}Стереть</span><span class="row" style="gap:12px">{pad('n')}Пробел</span><span class="row" style="gap:12px">{pad('e')}Отмена</span><span class="row" style="gap:12px">{ic('menu',28)}Готово</span></div>'''
OUT.append(page('tv-09-keyboard',1920,1080,kbd,'tv','Режим ТВ — экранная клавиатура'))

# ================= BOOT =================
OUT.append(page('boot-01-boot',1920,1080,bootframe(bar=42),'tv bootf','Загрузка'))
OUT.append(page('boot-02-update',1920,1080,bootframe('Установка обновления 0.1.2…','Осталось около 4 минут. Не выключайте питание',bar=36,esc='Esc — журнал'),'tv bootf','Установка обновления'))
OUT.append(page('boot-03-rollback',1920,1080,bootframe('Возврат к прошлой версии…','Файлы и настройки на месте',indet=True,esc='Esc — журнал'),'tv bootf','Откат'))
def grow(t, sel=False):
    st = 'background:#F4F4F5;color:#08080A' if sel else 'color:#96969C'
    return f'<div class="mono" style="height:56px;border-radius:12px;padding:0 24px;display:flex;align-items:center;font-size:24px;font-weight:700;{st}">{t}</div>'
grub = f'''<div class="mark" style="top:236px">{mark(64)}</div>
<div class="abs col" style="left:560px;top:380px;width:800px;gap:4px">{grow('Kinolune OS 0.1.2 (2026-12-18)',True)}{grow('Kinolune OS 0.1.1 (2026-12-01) (ostree:1)')}{grow('UEFI Firmware Settings')}</div>
<div class="abs" style="left:584px;top:592px;font-size:23px;line-height:30px;font-weight:500;color:#96969C">Вторая строка — прошлая версия</div>
<div class="abs" style="left:0;right:0;bottom:60px;text-align:center;font-size:23px;line-height:30px;font-weight:500;color:#8F8F95">↑ ↓ выбор · Enter запуск</div>'''
OUT.append(page('boot-04-grub',1920,1080,grub,'bootf','GRUB'))

def term(name, lines, ttl):
    W = 80
    out = []
    for ln in lines:
        out.append(ln)
    body = '<div class="abs term" style="left:384px;top:108px;width:1152px;height:864px">' + '\n'.join(out) + '</div>'
    OUT.append(page(name,1920,1080,body,'',ttl))
def invline(s): return '<span class="inv">' + s.ljust(80) + '</span>'
term('boot-05-recovery', [
 '<b>Kinolune OS</b> — восстановление','',
 '<b>Система не запустилась</b>','',
 'Не удалось подключить раздел с данными. Файлы на диске не тронуты.','',
 invline('> Загрузить прошлую версию 0.1.1                            через 30 с'),
 '  Проверить диск','  Выключить','',
 '<span class="dim">Любая клавиша останавливает отсчёт</span>','','','',
 '<span class="dim">Код   boot.var-mount-failed</span>',
 '<span class="dim">Помощь kinolune.com/help/boot.var-mount-failed</span>','','','','','','',
 '<span class="dim">' + '─'*80 + '</span>',
 '↑↓ выбор · Enter открыть · L журнал · T терминал'], 'Сбой, уровень Б: TUI восстановления')
term('tui-01-manage', [
 '<b>Kinolune OS</b> 0.1.2  <span class="dim">gostinaya · 192.168.1.40</span>','',
 '  Обзор                 <span class="dim">│</span> <b>Хранилище</b>',
 '<span class="inv">> Хранилище             </span><span class="dim">│</span>',
 '  Общие папки           <span class="dim">│</span> <span class="wa">▲</span> media    <span class="wa">Требует внимания</span>   3,6 ТБ, занято 80 %',
 '  Службы                <span class="dim">│</span>   <span class="dim">без резерва: 1 диск вышел из строя</span>',
 '  Сеть                  <span class="dim">│</span> <span class="ok">●</span> system   В порядке          238 ГБ, занято 12 %',
 '  Обновления            <span class="dim">│</span>',
 '  Пользователи          <span class="dim">│</span> <b>Диски</b>',
 '  Журнал                <span class="dim">│</span> <span class="ok">●</span> sda      4,0 ТБ   35 °C   В порядке',
 '  Питание               <span class="dim">│</span> <span class="er">■</span> sdb      4,0 ТБ   —       <span class="er">Не работает</span>',
 '                        <span class="dim">│</span> <span class="ok">●</span> nvme0n1  250 ГБ   38 °C   В порядке',
 '                        <span class="dim">│</span>',
 '                        <span class="dim">│</span> Замена диска sdb                      ' ,
 '                        <span class="dim">│</span> <span class="dim">ожидает новый диск</span>',
 '                        <span class="dim">│</span>','                        <span class="dim">│</span>','                        <span class="dim">│</span>',
 '                        <span class="dim">│</span>','                        <span class="dim">│</span>','                        <span class="dim">│</span>','                        <span class="dim">│</span>',
 '<span class="dim">' + '─'*80 + '</span>',
 '↑↓ выбор · Enter открыть · Esc назад · ? справка'], 'TUI управления')
term('tui-02-install', [
 '<b>Kinolune OS</b> — установка' + ' '*49 + '<span class="dim">2 из 4</span>','',
 '<b>Куда установить</b>','',
 '  ( ) sda       4,0 ТБ   WDC WD40EFRX',
 invline('> (•) nvme0n1   250 ГБ   Samsung SSD 980'),
 '  ( ) sdb       4,0 ТБ   WDC WD40EFRX','',
 '  [x] Оставить место под медиатеку',
 '      <span class="dim">64 ГБ системе, остальное — хранилищу media</span>','',
 'Всё на выбранном диске будет стёрто.','','','','','','','','','','',
 '<span class="dim">' + '─'*80 + '</span>',
 '↑↓ выбор · Пробел отметить · Enter дальше · Esc назад'], 'TUI установщика')

if __name__ == '__main__':
    import json; json.dump(OUT, open(f'{ROOT}/src/tv.json','w'))
