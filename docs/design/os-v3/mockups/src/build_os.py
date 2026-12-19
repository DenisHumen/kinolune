from lib import *
from build_tv import bootframe, pad
OUT = []

# ================= INSTALLER (graphical, couch density, k = 1.0) =================
def irow(t, d='', v='', foc=False, sel=False, icon=None, sw=None):
    dd = f'<div class="c s2">{d}</div>' if d else ''
    cls = 'foc ringtv' if foc else ''
    st = '' if foc else ('background:var(--sel);' if sel else 'background:none;')
    chk = ic('check',32) if sel else ''
    swh = ''
    if sw is not None:
        swh = f'<div style="width:72px;height:40px;border-radius:20px;background:{"var(--inv)" if sw else "var(--ctl)"};position:relative"><div style="position:absolute;top:4px;{"right" if sw else "left"}:4px;width:32px;height:32px;border-radius:16px;background:{"var(--on-inv)" if sw else "var(--t1)"}"></div></div>'
    i = ic(icon,48) if icon else ''
    return f'<div class="trow {cls}" style="border-radius:0;{st}">{i}<div><div class="t3">{t}</div>{dd}</div><div class="val" style="display:flex;align-items:center;gap:24px">{v}{chk}{swh}</div></div>'
def panel(rows, mt=32):
    return f'<div style="margin-top:{mt}px;background:var(--el);border-radius:24px;overflow:hidden">' + '<div style="height:1px;background:var(--bd);margin:0 32px"></div>'.join(rows) + '</div>'
def panel_foc(rows, mt=32):  # focused row must not be clipped
    sep = '<div style="height:1px;background:var(--bd);margin:0 32px -1px;position:relative;z-index:0"></div>'
    return f'<div style="margin-top:{mt}px;background:var(--el);border-radius:24px">' + sep.join(r.replace('border-radius:0;','border-radius:24px;position:relative;z-index:1;') for r in rows) + '</div>'
def actions(btns):
    b = ''.join(f'<div class="pill {c}" style="min-width:200px">{t}</div>' for t,c in btns)
    return f'<div class="abs g-chrome row" style="right:440px;bottom:80px;padding:8px;border-radius:41px;gap:8px">{b}</div>'
def inst(step, title, intro, content, btns, extra=''):
    st = f'<span class="c s2 tn">{step} из 4</span>' if step else ''
    return f'''<div class="abs" style="left:440px;top:60px;width:1040px">
 <div class="row" style="justify-content:space-between;height:48px">{mark(48)}{st}</div>
 <div class="d2" style="margin-top:40px">{title}</div><div class="p s2" style="margin-top:12px">{intro}</div>{content}</div>{actions(btns)}{extra}'''

lang = panel_foc([irow('Русский',foc=True,sel=True), irow('English'), irow('Українська')]) + panel_foc([irow('Размер текста','Клавиши + и − меняют размер','100 %')],16) + '''
<div class="c s2" style="margin-top:24px">Нажмите ОК или Enter, чтобы включить озвучивание экрана<br>Press OK or Enter to turn on the screen reader<br>Натисніть OK або Enter, щоб увімкнути озвучування екрана</div>'''
OUT.append(page('inst-01-language',1920,1080,inst(1,'Язык','Kinolune OS, установка',lang,[('Дальше','pri')]),'tv','Установщик — язык'))

disk = panel_foc([irow('nvme0n1','Samsung SSD 980','250 ГБ',sel=True,icon='hard-drive'), irow('sda','WDC WD40EFRX','4,0 ТБ',icon='hard-drive'), irow('sdb','WDC WD40EFRX','4,0 ТБ',icon='hard-drive')]) + panel_foc([irow('Оставить место под медиатеку','64 ГБ системе, остальное — хранилищу media',sw=True)],16)
dbody = inst(2,'Диск','Куда установить систему. Всё на выбранном диске будет стёрто',disk,[('Назад',''),('Дальше','pri ringtv')])
OUT.append(page('inst-02-disk',1920,1080,dbody,'tv','Установщик — диск'))
dlg = f'''<div class="scrim"></div><div class="abs g-dense" style="left:520px;top:356px;width:880px;border-radius:32px;padding:32px">
 <div class="t2">Стереть диск nvme0n1?</div><div class="p" style="margin-top:16px;color:var(--t2g)">Все файлы на нём будут удалены. Вернуть их не получится</div>
 <div class="row" style="margin-top:32px;gap:16px;justify-content:flex-end"><div class="pill danger">Стереть и установить</div><div class="pill foc ringtv">Отмена</div></div></div>'''
OUT.append(page('inst-03-erase',1920,1080,inst(4,'Проверка','Так будет установлена система',panel_foc([irow('Язык','','Русский'),irow('Диск','Samsung SSD 980','nvme0n1, 250 ГБ'),irow('Медиатека','','186 ГБ'),irow('Имя сервера','','gostinaya'),irow('Сеть','Настроить адрес вручную','По кабелю, автоматически')]),[('Назад',''),('Установить','pri')])+dlg,'tv','Установщик — подтверждение стирания'))
prog = bootframe('Установка…','Осталось около 6 минут. Не выключайте питание',bar=58)
OUT.append(page('inst-04-progress',1920,1080,prog,'tv','Установщик — ход установки (кадр «знак и линия» на #08080A)'))

# ---- first run
fr = panel_foc([irow('Пульт телевизора','Работает сразу, по HDMI','Подключён',icon='remote'), irow('Геймпад','Найден рядом','Подключить',foc=True,icon='gamepad'), irow('Клавиатура','Найдена рядом','Подключить',icon='keyboard')]) + f'''
<div class="row" style="margin-top:32px;gap:40px"><div class="grow"><div class="t3">Телефон вместо пульта</div><div class="c s2" style="margin-top:4px">Откройте kinolune.local на телефоне и введите код</div></div><div class="d2 tn" style="letter-spacing:.08em">472 916</div></div>'''
OUT.append(page('first-01-remote',1920,1080,inst(0,'Пульт или геймпад','Включите устройство и переведите его в режим сопряжения',fr,[('Пропустить','')]),'tv','Первый запуск — пульт или геймпад'))
ts = panel_foc([irow('100 %'), irow('115 %','Подобран для этого экрана',foc=True,sel=True), irow('130 %'), irow('150 %')]) + panel_foc([irow('Озвучивание экрана','','Выкл')],16)
OUT.append(page('first-02-text-size',1920,1080,inst(0,'Размер текста','Выберите размер, который удобно читать с дивана',ts,[('Назад',''),('Дальше','pri')]),'tv','Первый запуск — размер текста'))

# ================= KDE DESKTOP =================
def wall():
    return '''<svg class="abs" style="inset:0" width="1920" height="1080" viewBox="0 0 1920 1080"><defs>
<linearGradient id="cr" x1="0.2" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#96969C"/><stop offset="1" stop-color="#141417"/></linearGradient></defs>
<rect width="1920" height="1080" fill="#0A0A0C"/><circle cx="1500" cy="1520" r="900" fill="url(#cr)"/><circle cx="1510" cy="1536" r="900" fill="#111113"/></svg>'''
def appicon(name, kinolune=False, run=0):
    inner = mark(22,'#F4F4F5') if kinolune else ic(name,16,'color:#C7C7CC')
    ind = {0:'',1:'<i style="position:absolute;bottom:-1px;left:20px;width:4px;height:3px;border-radius:1.5px;background:var(--t1)"></i>',2:'<i style="position:absolute;bottom:-1px;left:15px;width:14px;height:3px;border-radius:1.5px;background:var(--t1)"></i>'}[run]
    plate = 'background:var(--hover);' if run==2 else ''
    return f'<div style="width:44px;height:44px;border-radius:12px;display:grid;place-items:center;position:relative;{plate}"><div style="width:32px;height:32px;border-radius:10px;background:#141416;border:1px solid rgba(244,244,245,.16);display:grid;place-items:center">{inner}</div>{ind}</div>'
def kpanel(tvfocus=False):
    apps = appicon('',True,1)+appicon('folder',run=2)+appicon('globe')+appicon('terminal',run=1)+appicon('server')+appicon('sliders')
    tray = ''.join(f'<div style="width:32px;height:32px;display:grid;place-items:center">{ic(n,16)}</div>' for n in ['keyboard','bluetooth','wifi','volume'])
    return f'''<div class="abs g-chrome row" style="left:8px;right:8px;bottom:8px;height:52px;border-radius:16px;padding:4px">
 <div style="width:44px;height:44px;border-radius:12px;display:grid;place-items:center">{ic('grid',22)}</div>
 <div class="row abs" style="left:50%;transform:translateX(-50%);gap:8px">{apps}</div>
 <div class="row" style="margin-left:auto;gap:4px">{tray}<div class="ctl tn" style="padding:0 12px;text-align:right;line-height:16px"><div>13:42</div><div class="hint" style="color:var(--t2g)">сб, 19 дек</div></div>
 <div class="row ctl" style="height:36px;border-radius:18px;padding:0 14px;gap:8px;background:var(--hover);margin-right:4px">{ic('television',16)}Режим ТВ</div></div></div>'''
def wbtn(n, hov=False):
    return f'<div style="width:28px;height:28px;display:grid;place-items:center"><div style="width:24px;height:24px;border-radius:12px;display:grid;place-items:center;{"background:var(--sel)" if hov else ""}">{ic(n,12)}</div></div>'
def window(x,y,w,h,title,body,active=True):
    sh = '0 24px 64px rgba(0,0,0,.55)' if active else '0 12px 32px rgba(0,0,0,.45)'
    return f'''<div class="abs" style="left:{x}px;top:{y}px;width:{w}px;height:{h}px;border-radius:12px;background:#08080A;box-shadow:0 0 0 1px rgba(244,244,245,.12),{sh};overflow:hidden">
 <div class="row" style="height:36px;background:#141416;padding:0 4px;position:relative"><div class="abs" style="left:0;right:0;text-align:center;font-weight:600;color:{"var(--t1)" if active else "var(--t2)"}">{title}</div><div class="row" style="margin-left:auto;position:relative">{wbtn('min')}{wbtn('max')}{wbtn('close',True) if active else wbtn('close')}</div></div>{body}</div>'''
def place(icon,t,sel=False):
    return f'<div class="row" style="height:32px;border-radius:8px;padding:0 8px;gap:8px;{"background:#66666C" if sel else ""}">{ic(icon,16)}{t}</div>'
def fitem(icon,t,sel=False):
    return f'<div style="width:112px;padding:12px 4px;border-radius:8px;text-align:center;{"background:var(--sel)" if sel else ""}"><div style="width:56px;height:44px;margin:0 auto 8px;border-radius:8px;background:#1F1F21;border:1px solid var(--bd);display:grid;place-items:center;color:#C7C7CC">{ic(icon,20)}</div>{t}</div>'
dolphin = f'''<div class="row" style="height:44px;padding:0 12px;gap:8px;background:#141416;border-bottom:1px solid var(--seam)">{ic('chevron-left',16)}{ic('chevron-right',16,'color:var(--ctl)')}<span class="s2" style="margin-left:8px">Хранилище</span>{ic('chevron-right',12,'color:var(--t2)')}<span class="ctl">Медиатека</span>
 <div class="field" style="margin-left:auto;width:220px;gap:8px;color:var(--t2)">{ic('search',16)}Поиск</div></div>
<div class="row" style="align-items:stretch;height:calc(100% - 80px - 28px)"><div style="width:240px;background:#141416;padding:8px;border-right:1px solid var(--seam)">
 <div class="grp" style="padding:4px 8px">Места</div>{place('home','Домашняя папка')}{place('library','Медиатека',True)}{place('download','Загрузки')}
 <div class="grp" style="padding:16px 8px 4px">Сеть</div>{place('server','Сервер gostinaya')}
 <div class="grp" style="padding:16px 8px 4px">Устройства</div><div style="padding:6px 8px"><div class="row" style="gap:8px">{ic('hard-drive',16)}media</div><div class="meter" style="margin:6px 0 0 24px;width:176px"><i style="width:80%"></i></div></div></div>
 <div class="row" style="flex:1;padding:16px;gap:8px;align-items:flex-start;flex-wrap:wrap;align-content:flex-start">{fitem('movie','Фильмы',True)}{fitem('tv-show','Сериалы')}{fitem('music','Музыка')}{fitem('folder','Фото')}{fitem('folder','Домашнее видео')}{fitem('download','Новое')}</div></div>
<div class="row hint" style="height:28px;padding:0 12px;border-top:1px solid var(--seam);justify-content:space-between"><span>Выбрана папка «Фильмы», 214 объектов</span><span class="tn">Свободно 392 ГБ из 3,6 ТБ</span></div>'''
konsole = '''<div class="mono" style="padding:12px;font-size:14px;line-height:20px;color:#C7C7CC;white-space:pre"><span style="color:#7FBF8E">anna@gostinaya</span>:<span style="color:#7FA6D9">~</span>$ systemctl status alpha-media
<span style="color:#7FBF8E">●</span> alpha-media.service — Kinolune media server
     Loaded: loaded (<span style="color:#78BDBD">/usr/lib/systemd/system/alpha-media.service</span>)
     Active: <span style="color:#7FBF8E">active (running)</span> since Sat 2026-12-19 09:14:02
   Main PID: 1042
      Tasks: 18
     Memory: 212.4M
<span style="color:#7FBF8E">anna@gostinaya</span>:<span style="color:#7FA6D9">~</span>$ <span style="background:#F4F4F5;color:#08080A"> </span></div>'''
popup = f'''<div class="abs g-dense" style="right:8px;bottom:68px;width:340px;border-radius:16px;padding:16px">
 <div class="h3">Звук</div><div class="row" style="gap:12px;margin-top:12px">{ic('volume',16)}<div class="meter" style="flex:1;background:var(--bd)"><i style="width:64%;background:var(--t1)"></i></div><span class="tn ctl">64</span></div>
 <div class="grp" style="margin-top:16px;color:var(--t2g)">Куда выводить</div>
 <div class="row" style="height:44px;border-radius:8px;padding:0 8px;gap:8px;background:var(--sel);margin-top:4px">{ic('television',16)}<div><div class="ctl">Телевизор</div><div class="hint" style="color:var(--t2g)">HDMI, 5.1</div></div><span style="margin-left:auto">{ic('check',16)}</span></div>
 <div class="row" style="height:44px;border-radius:8px;padding:0 8px;gap:8px">{ic('bluetooth',16)}<div><div class="ctl">Наушники</div><div class="hint" style="color:var(--t2g)">Bluetooth, не подключены</div></div></div></div>'''
desk = wall() + window(1230,96,620,360,'anna@gostinaya: ~ — Терминал',konsole,False) + window(140,150,1040,640,'Медиатека — Файлы',dolphin) + popup + kpanel()
OUT.append(page('kde-01-desktop',1920,1080,desk,'op','Рабочий стол KDE'))

# login
def cap44(icon,t): return f'<div class="row ctl" style="height:44px;border-radius:22px;padding:0 16px;gap:8px;background:rgba(31,31,33,.9);border:1px solid var(--bd)">{ic(icon,16)}{t}</div>'
login = wall() + f'''<div class="abs" style="left:776px;top:290px;width:368px;border-radius:24px;padding:32px 24px 24px;background:rgba(8,8,10,.46);backdrop-filter:blur(30px) saturate(1.6) brightness(.6);border:1px solid var(--bd);border-top-color:rgba(244,244,245,.26);box-shadow:0 20px 50px rgba(0,0,0,.55);text-align:center">
 <div style="width:96px;height:96px;border-radius:48px;background:#1F1F21;border:1px solid var(--bd);margin:0 auto;display:grid;place-items:center;font-size:36px;font-weight:600">А</div>
 <div class="h1" style="margin-top:16px">Анна</div>
 <div class="ring2 row" style="width:280px;height:36px;border-radius:18px;border:1px solid var(--ctl);background:rgba(8,8,10,.6);margin:20px auto 0;padding:0 14px;color:var(--t2g)">Пароль<span style="margin-left:auto;color:var(--t1)">{ic('chevron-right',16)}</span></div>
 <div class="seg" style="margin-top:20px;background:rgba(8,8,10,.5)"><span class="on">Режим ТВ</span><span style="color:var(--t2g)">Рабочий стол</span></div></div>
<div class="abs row" style="left:0;right:0;top:612px;justify-content:center;gap:12px">{cap44('sleep','Сон')}{cap44('refresh','Перезагрузить')}{cap44('power','Выключить')}</div>'''
OUT.append(page('kde-02-login',1920,1080,login,'op','Вход'))
lock = wall() + f'''<div class="abs" style="left:0;right:0;top:170px;text-align:center"><div class="tn" style="font-size:76px;line-height:84px;font-weight:600;letter-spacing:-.02em">13:42</div><div style="font-size:22px;line-height:28px;font-weight:500;color:#C7C7CC">суббота, 19 декабря</div></div>
<div class="abs row" style="left:740px;top:330px;width:440px;height:72px;border-radius:16px;background:rgba(31,31,33,.9);border:1px solid var(--bd);padding:0 12px;gap:12px"><div style="width:48px;height:48px;border-radius:8px;overflow:hidden">{art(2,48,48)}</div><div><div class="ctl">Тихая гавань</div><div class="hint" style="color:var(--t2g)">Телевизор в спальне · 1 сезон, 7 серия</div></div><span style="margin-left:auto">{ic('pause',20)}</span></div>
<div class="abs ring2 row" style="left:820px;top:440px;width:280px;height:36px;border-radius:18px;border:1px solid var(--ctl);background:rgba(8,8,10,.6);padding:0 14px;color:var(--t2g)">Пароль<span style="margin-left:auto;color:var(--t1)">{ic('chevron-right',16)}</span></div>'''
OUT.append(page('kde-03-lock',1920,1080,lock,'op','Блокировка'))
def ltile(icon,t,foc=False): return f'<div class="{"ring2" if foc else ""}" style="width:176px;height:136px;border-radius:24px;background:{"#38383A" if foc else "#1F1F21"};border:1px solid var(--bd);display:flex;flex-direction:column;align-items:center;justify-content:center;gap:16px;font-size:15px;line-height:20px;font-weight:500">{ic(icon,32)}{t}</div>'
leave = wall() + window(140,150,1040,640,'Медиатека — Файлы',dolphin) + kpanel() + f'''<div class="scrim"></div>
<div class="abs" style="left:0;right:0;top:404px;text-align:center;font-size:15px;line-height:20px;font-weight:500">Вернуться в режим ТВ. Открытые программы закроются</div>
<div class="abs row" style="left:0;right:0;top:448px;justify-content:center;gap:16px">{ltile('television','Режим ТВ',True)}{ltile('sleep','Сон')}{ltile('refresh','Перезагрузить')}{ltile('power','Выключить')}{ltile('sign-out','Выйти')}</div>
<div class="abs row" style="left:0;right:0;top:616px;justify-content:center"><div class="row ctl" style="height:44px;border-radius:22px;padding:0 24px;background:#1F1F21;border:1px solid var(--bd)">Отмена</div></div>'''
OUT.append(page('kde-04-leave',1920,1080,leave,'op','Экран завершения'))
OUT.append(page('kde-05-session-switch',1920,1080,bootframe('Запуск режима ТВ…',indet=True),'tv bootf','Смена сеанса: рабочий стол → режим ТВ'))

# ================= WEB ADMIN =================
def nrow(icon,t,r='',cur=False,lampk=None,word=None):
    lead = lamp(lampk) if lampk else ic(icon,16)
    if lampk: lead = f'<span style="width:16px;display:grid;place-items:center">{lead}</span>'
    rr = f'<span class="r" style="color:var(--{word[1]})">{word[0]}</span>' if word else (f'<span class="r">{r}</span>' if r else '')
    return f'<div class="nrow {"cur" if cur else ""}">{lead}{t}{rr}</div>'
def side(cur, glass=False):
    def c(n): return cur==n
    cls = 'side g-dense' if glass else 'side'
    return f'''<div class="{cls}" style="{"border-radius:0;" if glass else ""}">
 <div class="row" style="height:32px;padding:0 8px;gap:8px">{mark(20,'currentColor')}<span class="h3">Kinolune <span style="font-weight:400;color:var(--t2)">OS</span></span></div>
 <div class="row {"" if not c("server") else ""}" style="height:52px;border-radius:8px;padding:0 8px;gap:8px;margin-top:8px;{"background:var(--sel)" if c("server") else ""}">{ic('server',16)}<div><div class="ctl">gostinaya</div><div class="row hint" style="gap:6px;color:var(--{"t2g" if c("server") else "t2"})">{lamp('warn')}Требует внимания: 2</div></div></div>
 <div class="ngrp">Хранилище</div>
 {nrow('','media',cur=c('media'),lampk='warn',word=('Требует внимания','warn'))}{nrow('','system','238 ГБ',lampk='ok')}{nrow('folder','Общие папки','3',c('shares'))}
 <div class="ngrp">Система</div>
 {nrow('sliders','Службы',cur=c('services'),word=('1 не работает','err') if not c('services') else ('1 не работает','err-sel'))}{nrow('globe','Сеть',cur=c('net'))}{nrow('download','Обновления','0.1.2',c('upd'))}{nrow('users','Пользователи','4',c('users'))}{nrow('lock','Доступ',cur=c('access'))}{nrow('tasks','Задачи','1',c('tasks'))}
</div>'''
def top(left='', task='', btns='', search=True, x=264):
    s = f'<div class="row" style="width:220px;height:28px;padding:0 8px;gap:8px;color:var(--t2g)">{ic("search",16)}Поиск<span class="kbd" style="margin-left:auto;color:var(--t2g)">/</span></div><div class="sp"></div>' if search else ''
    t = f'{task}<div class="sp"></div>' if task else ''
    return f'''<div class="abs row" style="left:{x}px;right:0;top:0;height:52px;padding:0 24px;justify-content:space-between;z-index:5">
 <div class="cap g-chrome"><div class="ib">{ic('panel',16)}</div>{left}</div>
 <div class="cap g-chrome">{s}{t}{btns}<div class="ib">{ic('more',16)}</div><div class="ib" style="background:var(--sel);font-weight:600;font-size:12px">А</div></div></div>'''
def head(lampk,title,facts,seg=None):
    sg = ''
    if seg: sg = '<div class="seg" style="margin-top:16px">' + ''.join(f'<span class="{"on" if i==seg[1] else ""}">{t}</span>' for i,t in enumerate(seg[0])) + '</div>'
    return f'<div class="row" style="gap:10px;margin-top:8px">{lamp(lampk)}<div class="h1">{title}</div></div><div class="s2 tn" style="margin-top:4px">{facts}</div>{sg}'
def grp(t, first=False, right=''): return f'<div class="row grp" style="margin:{16 if first else 24}px 0 8px;justify-content:space-between">{t}<span style="font-weight:400">{right}</span></div>'
def gr(k,v,extra=''): return f'<div class="gr"><span class="k">{k}</span><span class="tn">{v}</span>{extra}</div>'
def arow(lk,t,d): return f'<div class="gr" style="min-height:52px">{lamp(lk)}<div><div class="ctl">{t}</div><div class="hint">{d}</div></div><span style="margin-left:auto;color:var(--t2)">{ic("chevron-right",16)}</span></div>'
def meter(p,w=160,warn=False): return f'<div class="meter" style="width:{w}px"><i style="width:{p}%;{"background:var(--warn)" if warn else ""}"></i></div>'
def content(html, x=288, w=1128): return f'<div class="abs" style="left:{x}px;top:52px;width:{w}px">{html}</div>'
def grid(main, col): return f'<div style="display:grid;grid-template-columns:minmax(0,1fr) 320px;gap:16px;align-items:start">{"<div>"+main+"</div>"}{"<div>"+col+"</div>"}</div>'
def st(lk, word, color=None):
    c = f'color:var(--{color})' if color else ''
    return f'<span class="row" style="gap:8px;{c}">{lamp(lk)}{word}</span>'
running = f'<div class="row ctl" style="height:28px;padding:0 8px;gap:8px">{lamp("run","l12")}Проверка media<span class="tn">42 %</span></div>'

G1 = 'grid-template-columns:minmax(0,1.3fr) 1.2fr 1fr 96px 16px'
ov_main = (grp('Требует внимания',True) + '<div class="grows">' + arow('warn','В хранилище media нет резерва','Один из двух дисков не отвечает. Замените диск, пока второй исправен') + arow('err','Служба «Общие папки» остановлена','Папки недоступны с других устройств с 10:31') + '</div>'
 + grp('Хранилище') + f'''<div class="tbl"><div class="th" style="{G1}"><span>Имя</span><span>Состояние</span><span>Занято</span><span class="num">Свободно</span><span></span></div>
 <div class="tr" style="{G1}"><a class="ctl">media<span class="tag">Зеркало</span></a>{st('warn','Требует внимания','warn')}<span class="row" style="gap:12px">{meter(80,120)}<span class="tn">80 %</span></span><span class="num">392 ГБ</span><span class="s2">{ic('chevron-right',16)}</span></div>
 <div class="tr" style="{G1}"><a class="ctl">system</a>{st('ok','В порядке')}<span class="row" style="gap:12px">{meter(12,120)}<span class="tn">12 %</span></span><span class="num">209 ГБ</span><span class="s2">{ic('chevron-right',16)}</span></div></div>'''
 + grp('Нагрузка') + '<div class="grows">' + gr('Процессор','25 % · 4 ядра','<span style="margin-left:auto">'+meter(25)+'</span>') + gr('Память','4,1 из 16 ГБ','<span style="margin-left:auto">'+meter(26)+'</span>') + gr('Сеть','↓ 102 КБ/с · ↑ 2,4 МБ/с') + gr('Смотрят сейчас','2 устройства') + '</div>')
ov_col = (grp('Система',True) + '<div class="grows">' + gr('Версия','0.1.2') + gr('Канал','Стабильный') + gr('Адрес','192.168.1.40') + '<div class="gr"><span class="k">Ядро</span><span class="id">6.17.0-200.x86_64</span></div>' + f'<div class="gr"><span class="k">Отпечаток TLS</span><span class="id">AB:CD:19…E2:04</span><span style="margin-left:auto;color:var(--t2)">{ic("copy",16)}</span></div>' + '</div>'
 + grp('Последние задачи') + '<div class="grows">' + f'<div class="gr" style="min-height:52px">{lamp("run","l12")}<div><div class="ctl">Проверка media</div><div class="hint tn">42 % · anna · 13:40</div></div></div><div class="gr" style="min-height:52px">{lamp("ok")}<div><div class="ctl">Перезапуск: медиасервер</div><div class="hint tn">Готово за 4 с · anna · 13:12</div></div></div>' + '</div>')
def overview(cls=''):
    return side('server') + top(task=running) + content(head('warn','gostinaya','Kinolune OS 0.1.2 · работает 6 дней 4 часа · 192.168.1.40') + grid(ov_main, ov_col))
OUT.append(page('web-01-overview',1440,900,overview(),'op','Веб-управление — обзор сервера'))
OUT.append(page('web-07-overview-light',1440,900,overview(),'op light','Веб-управление — светлый вид (после ворот В3)'))

G2 = 'grid-template-columns:minmax(0,1.1fr) 1.2fr 80px 96px 1fr 28px'
def drow(dev,model,lk,word,color,size,temp,hours,sel=False):
    return f'<div class="tr {"sel" if sel else ""}" style="{G2}"><a class="ctl">{model}</a>{st(lk,word,color)}<span class="num">{size}</span><span class="num">{temp}</span><span class="id" style="color:var(--{"t2g" if sel else "t2"})">{dev}</span><span class="s2">{ic("more",16)}</span></div>'
pool_main = (grp('Диски',True) + f'''<div class="tbl"><div class="th" style="{G2}"><span>Диск</span><span>Состояние</span><span class="num">Размер</span><span class="num">Температура</span><span>Устройство</span><span></span></div>
 {drow('/dev/sda','WDC WD40EFRX','ok','В порядке',None,'4,0 ТБ','35 °C','')}{drow('/dev/sdb','WDC WD40EFRX','err','Не работает','err-sel','4,0 ТБ','—','',True)}</div>'''
 + grp('Отсеки') + '<div class="grows" style="padding:16px"><div class="row" style="gap:8px">' + ''.join(f'<div style="width:64px;height:88px;border-radius:4px;border:1px solid var(--{"ctl" if s else "bd"});padding:8px;display:flex;flex-direction:column;justify-content:space-between"><span class="hint tn">{i+1}</span>{lamp(s) if s else ""}</div>' for i,s in enumerate(['ok','err',None,None])) + '</div></div>'
 + grp('Проверка') + '<div class="grows">' + gr('Последняя','12 декабря, ошибок нет') + gr('Следующая','По расписанию, 26 декабря') + '</div>')
pool_col = (grp('Свойства',True) + '<div class="grows">' + gr('Тип','Зеркало из 2 дисков') + gr('Размер','3,6 ТБ') + gr('Занято','80 %','<span style="margin-left:auto">'+meter(80,96,True)+'</span>') + gr('Свободно','392 ГБ') + gr('Снимки','14') + '</div>'
 + grp('Общие папки') + '<div class="grows">' + gr('Фильмы','SMB') + gr('Сериалы','SMB') + gr('Музыка','SMB') + '</div>')
pbtns = '<div class="btn ghost">Проверить</div><div class="btn pri">Заменить диск</div>'
def poolpage(extra=''):
    return side('media') + top(task='', btns=pbtns) + content(head('warn','media','Зеркало из 2 дисков · 3,6 ТБ · занято 80 % · без резерва: 1 диск вышел из строя',(['Обзор','Диски','Снимки','Общие папки'],1)) + grid(pool_main,pool_col)) + extra
OUT.append(page('web-02-pool',1440,900,poolpage(),'op','Веб-управление — хранилище'))
def radio(t,d,on=False): return f'<div class="gr" style="min-height:52px;background:{"var(--sel)" if on else "none"}"><span style="width:16px;height:16px;border-radius:8px;border:1.5px solid var(--{"t1" if on else "ctl-sel"});display:grid;place-items:center">{"<i style=\"width:8px;height:8px;border-radius:4px;background:var(--t1)\"></i>" if on else ""}</span><div><div class="ctl">{t}</div><div class="hint" style="color:var(--t2g)">{d}</div></div></div>'
sheet = f'''<div class="scrim" style="z-index:8"></div><div class="abs g-dense sheet" style="left:480px;top:210px;width:480px;z-index:9">
 <div class="h3">Заменить диск /dev/sdb</div><div style="margin-top:8px;color:var(--t2g)">Данные скопируются с исправного диска на новый. Хранилище остаётся доступным</div>
 <div class="grp" style="margin:20px 0 8px;color:var(--t2g)">Новый диск</div>
 <div class="grows" style="background:rgba(244,244,245,.06)">{radio('WDC WD40EFRX, 4,0 ТБ','/dev/sdc · отсек 3 · пустой',True)}{radio('Samsung SSD 870, 1,0 ТБ','/dev/sdd · отсек 4 · меньше, чем нужно')}</div>
 <div class="hint" style="margin-top:12px;color:var(--t2g)">Всё на новом диске будет стёрто. Копирование займёт около 6 часов</div>
 <div class="row" style="margin-top:24px;gap:8px;justify-content:flex-end"><div class="btn">Отмена</div><div class="btn pri ring2">Заменить</div></div></div>'''
OUT.append(page('web-03-replace-sheet',1440,900,poolpage(sheet),'op','Веб-управление — лист «Заменить диск»'))

G3 = 'grid-template-columns:minmax(0,1.4fr) 1.2fr 1fr 96px 28px'
def svc(n,u,lk,word,color,auto,mem): return f'<div class="tr" style="{G3}"><a class="ctl">{n}</a>{st(lk,word,color)}<span class="id s2">{u}</span><span class="num">{mem}</span><span class="s2">{ic("more",16)}</span></div>'
svc_main = grp('Службы',True) + f'''<div class="tbl"><div class="th" style="{G3}"><span>Имя</span><span>Состояние</span><span>Юнит</span><span class="num">Память</span><span></span></div>
{svc('Медиасервер','alpha-media.service','ok','В порядке',None,'','212 МБ')}{svc('Общие папки (SMB)','smb.service','err','Не работает','err','','—')}{svc('Обновления','alpha-updated.service','ok','В порядке',None,'','18 МБ')}{svc('Уведомления','alpha-notify.service','ok','В порядке',None,'','9 МБ')}{svc('Проверка хранилищ','alpha-scrub.timer','run','Выполняется',None,'','31 МБ')}{svc('Доступ по SSH','sshd.service','off','Выключено',None,'','—')}</div>'''
svc_col = grp('Журнал: smb.service',True) + '<div class="grows mono" style="padding:12px 16px;font-size:12px;line-height:18px;color:var(--t2);white-space:pre-wrap">10:31:02 smbd: <span style="color:var(--err)">failed to bind 0.0.0.0:445</span>\n10:31:02 systemd: smb.service: Main process exited, status=1\n10:31:03 systemd: smb.service: Failed with result exit-code</div>' + '<div style="margin-top:12px"><div class="btn">Открыть журнал</div></div>'
failed = f'<div class="row ctl" style="height:28px;padding:0 8px;gap:8px;border-radius:14px;background:var(--hover)">{lamp("err","g")}Не удалось: запуск SMB</div>'
def trow(lk,t,d,tm): return f'<div class="mi" style="height:48px;align-items:flex-start;padding-top:6px"><span style="margin-top:6px">{lamp(lk)}</span><div class="grow"><div class="ctl">{t}</div><div class="hint" style="color:var(--t2g)">{d}</div></div><span class="hint tn" style="color:var(--t2g)">{tm}</span></div>'
pop = f'''<div class="abs g-dense menu" style="right:96px;top:48px;width:368px;z-index:9;padding:12px"><div class="h3" style="padding:4px 8px 8px">Задачи</div>
{trow('err','Запуск: Общие папки (SMB)','Не удалось: порт 445 занят · anna','13:44')}{trow('run','Проверка media','42 % · осталось около 2 часов','13:40')}<div class="meter" style="margin:0 8px 8px 24px"><i style="width:42%;background:var(--t1)"></i></div>{trow('ok','Перезапуск: медиасервер','Готово за 4 с · anna','13:12')}{trow('ok','Новый пользователь: maria','Готово · anna','12:58')}
<div style="height:1px;background:var(--seam);margin:4px 8px"></div><div class="mi ctl">Все задачи<span style="margin-left:auto">{ic('chevron-right',16)}</span></div></div>'''
OUT.append(page('web-04-services-tasks',1440,900,side('services') + top(task=failed, btns='') + content(head('err','Службы','6 служб · 1 не работает') + grid(svc_main,svc_col)) + pop,'op','Веб-управление — службы и поповер задач'))

# tablet: overlay sidebar
tab_main = head('warn','media','Зеркало из 2 дисков · 3,6 ТБ · занято 80 %',(['Обзор','Диски','Снимки','Общие папки'],1)) + pool_main
tablet = top(btns='<div class="btn pri">Заменить диск</div>', search=False, x=0).replace('width:220px','') + content(tab_main,24,720) + '<div class="scrim" style="z-index:8"></div><div style="position:absolute;left:0;top:0;bottom:0;width:264px;z-index:9">' + side('media',True) + '</div>'
OUT.append(page('web-05-tablet',768,1024,tablet,'op','Веб-управление — планшет, накладная панель'))
def prow(icon,t,r='',lk=None,word=None):
    lead = f'<span style="width:20px;display:grid;place-items:center">{lamp(lk)}</span>' if lk else ic(icon,20)
    rr = f'<span style="margin-left:auto;color:var(--{word[1]})">{word[0]}</span>' if word else f'<span class="s2 tn" style="margin-left:auto">{r}</span>'
    return f'<div class="gr" style="min-height:48px;font-size:15px">{lead}<span class="ctl">{t}</span>{rr}<span class="s2">{ic("chevron-right",16)}</span></div>'
phone = f'''<div class="abs row" style="left:0;right:0;top:0;height:60px;padding:0 16px;justify-content:space-between;z-index:5">
 <div class="row" style="gap:8px">{mark(20,'currentColor')}<span class="h3">Kinolune <span style="font-weight:400;color:var(--t2)">OS</span></span></div>
 <div class="g-chrome row" style="height:44px;border-radius:22px"><div style="width:44px;height:44px;display:grid;place-items:center">{ic('more',20)}</div><div style="width:44px;height:44px;display:grid;place-items:center"><span style="width:28px;height:28px;border-radius:14px;background:var(--sel);display:grid;place-items:center;font-size:12px;font-weight:600">А</span></div></div></div>
<div class="abs" style="left:16px;right:16px;top:60px">{head('warn','gostinaya','Kinolune OS 0.1.2 · 192.168.1.40')}
 {grp('Требует внимания',True)}<div class="grows">{arow('warn','В хранилище media нет резерва','Замените диск, пока второй исправен')}{arow('err','Служба «Общие папки» остановлена','Недоступны с 10:31')}</div>
 {grp('Хранилище')}<div class="grows">{prow('','media',lk='warn',word=('Требует внимания','warn'))}{prow('','system','238 ГБ',lk='ok')}{prow('folder','Общие папки','3')}</div>
 {grp('Система')}<div class="grows">{prow('sliders','Службы',word=('1 не работает','err'))}{prow('globe','Сеть')}{prow('download','Обновления','0.1.2')}{prow('users','Пользователи','4')}{prow('lock','Доступ')}{prow('tasks','Задачи','1')}</div></div>
<div class="abs row ctl" style="left:16px;right:16px;bottom:24px;height:52px;border-radius:26px;background:#1F1F21;border:1px solid var(--bds);padding:0 16px;gap:10px;box-shadow:0 8px 24px rgba(0,0,0,.45)">{lamp('run','l12')}Проверка media<span class="tn" style="margin-left:auto">42 %</span></div>'''
OUT.append(page('web-06-phone',390,900,phone,'op','Веб-управление — телефон'))

if __name__ == '__main__':
    import json; json.dump(OUT, open(f'{ROOT}/src/os.json','w'))
