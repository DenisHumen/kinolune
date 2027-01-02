const Q=new URLSearchParams(location.search);
const L={
ru:{day:'суббота',date:'2 января',time:'20:47',tv:'Кинорежим',more:n=>`Ещё ${n}`,left:m=>`осталось ${m} мин`,lay:'РУ'},
uk:{day:'субота',date:'2 січня',time:'20:47',tv:'Кінорежим',more:n=>`Ще ${n}`,left:m=>`залишилося ${m} хв`,lay:'УК'},
en:{day:'Saturday',date:'2 January',time:'20:47',tv:'TV mode',more:n=>`${n} more`,left:m=>`${m} min left`,lay:'EN'}};
let lang=Q.get('lang')||'ru';const T=()=>L[lang];
/* line sign; stroke in screen px: 16→1.5, 20→1.6, 24→1.75 */
const sym=(n,s=20,w)=>`<svg class=sym width=${s} height=${s} viewBox="0 0 24 24" stroke-width="${(w||(s<=16?1.5:s<=20?1.6:1.75))*24/s}">${SYM[n]}</svg>`;
const fill=(n,s=20)=>`<svg class=sym width=${s} height=${s} viewBox="0 0 24 24" stroke-width="1.500"><g fill="currentColor">${SYM[n]}</g></svg>`;
let uid=0,lt=false;/* lt: the light icon theme */
/* system program: one plate, one filled sign. dark theme: graphite plate, silver sign; light: silver plate, graphite sign */
const FIN={dark:{a:'#5A5A62',b:'#2C2C31',e:['#fff',.42,.14,.10],g:['#FFFFFF','#C2C2CB'],c:'#34343A'},
 light:{a:'#FFFFFF',b:'#D3D3DA',e:['#1A1A1B',.14,.17,.30],g:['#45454B','#19191C'],c:'#EDEDF1'},
 silver:{a:'#E9E9EC',b:'#A6A6AF',e:['#fff',.85,.12,.16],g:['#19191C','#19191C'],c:'#CBCBD1'}};
let forceFin=Q.get('fin');
function sys(n,s=34){const i='s'+uid++,f=FIN[forceFin||(lt?'light':'dark')];
return `<svg width=${s} height=${s} viewBox="0 0 1024 1024"><defs><linearGradient id=${i} x1=0 y1=0 x2=0 y2=1><stop stop-color="${f.a}"/><stop offset=1 stop-color="${f.b}"/></linearGradient><linearGradient id=${i}e x1=0 y1=0 x2=0 y2=1><stop stop-color="${f.e[0]}" stop-opacity="${f.e[1]}"/><stop offset=.5 stop-color="${f.e[0]}" stop-opacity="${f.e[2]}"/><stop offset=1 stop-color="${f.e[0]}" stop-opacity="${f.e[3]}"/></linearGradient><linearGradient id=${i}g gradientUnits=userSpaceOnUse x1=0 y1=3 x2=0 y2=21><stop stop-color="${f.g[0]}"/><stop offset=1 stop-color="${f.g[1]}"/></linearGradient></defs><path d="${TILE}" fill="url(#${i})"/><path d="${TILE}" transform="translate(13 13) scale(.9746)" fill=none stroke="url(#${i}e)" stroke-width=26 /><g transform="translate(92 92) scale(35)">${GLY[n].replaceAll('"G"',`"url(#${i}g)"`).replaceAll('"C"',`"${f.c}"`)}</g></svg>`}
const IMG={kinolune:'kinolune-l.png',firefox:'firefox.png',writer:'writer.png',telegram:'telegram.png',qbit:'qbit.png'};
const icon=(n,s=34)=>n=='kinolune'&&s<=48?`<span class=kl><img src="assets/kinolune-24.svg" width=${s} height=${s} style="display:block"></span>`:IMG[n]?`<img src="assets/${IMG[n]}" width=${s} height=${s} style="display:block">`:sys(n,s);
/* windows: number of windows, active: index of the one in use */
function task(n,o={}){const m=o.win?`<div class=marks>${Array.from({length:Math.min(o.win,3)},(_,i)=>`<i class="${o.active===i?'on':''}"></i>`).join('')}</div>`:'';
return `<div class="cell task ${o.active!=null?'active':''} ${o.cls||''}"><div class=ic>${icon(n)}</div>${o.progress!=null?`<div class=bar><b style="width:${o.progress}%"></b></div>`:m}${o.badge?`<div class=badge>${o.badge}</div>`:''}</div>`}
const thumb=(f,c='')=>`<div class="thumb ${c}" style="background-image:url(assets/${f}.jpg)"></div>`;
/* the play button of the app: a thin ring that is also the progress */
function ring(pc,sign,s=36,g=18){const r=s/2-1.5,l=2*Math.PI*r;return `<div class=ring style="width:${s}px;height:${s}px"><svg width=${s} height=${s} style="position:absolute;inset:0"><circle cx=${s/2} cy=${s/2} r=${r} fill=none stroke="rgba(var(--ink),.26)" stroke-width=2.5 /><circle cx=${s/2} cy=${s/2} r=${r} fill=none stroke="var(--acc)" stroke-width=2.5 stroke-linecap=round stroke-dasharray="${l*pc/100} ${l}" transform="rotate(-90 ${s/2} ${s/2})"/></svg>${fill(sign,g)}</div>`}
function film(o,cls=''){if(!o)return'';
 if(o.lib)return `<div class="well film ${cls}"><div class=libi>${sym(o.lib,20)}</div><div class=tx style="width:168px"><div class="w6 cut">${o.title}</div><div class="sec cut">${o.sub}</div></div></div>`;
 const tx=`<div class="tx"><div class="w6 cut">${o.title}</div><div class="sec cut">${o.sub}</div></div>`;
 const c=o.playing!=null?`<div class=ctl><div class="rb sk">${o.music?fill('previous'):sym('back10',24)}</div>${ring(o.p,o.playing?'pause':'play')}<div class="rb sk">${o.music?fill('next'):sym('fwd10',24)}</div></div>`:ring(o.p,'play');
 return `<div class="well film ${cls}">${thumb(o.art,o.music?'sq':'')}${tx}${c}</div>`}
const BAT=v=>`<svg class=sym width=22 height=20 viewBox="0 0 26 24" stroke-width=1.9><rect x=2 y=6 width=19 height=12 rx=3.500 /><path d="M24 10.500v3"/><rect x=5 y=9 width="${13*v/100}" height=6 rx=1.200 fill=currentColor stroke=none /></svg>`;
function stat(o={}){return `<div class="stat ${o.cls||''}">${o.lay===0?'':`<span class=lay>${T().lay}</span>`}${o.cast?`<span class=cst>${sym('cast')}<b>${o.cast}</b></span>`:''}${sym(o.vol||'volume')}${sym(o.net||'wired')}${(o.more||[]).map(x=>sym(x)).join('')}${o.bat?`<span class=bat>${BAT(o.bat)}<span>${o.bat}\u00a0%</span></span>`:''}</div>`}
function clock(o={}){return `<div class="clock ${o.cls||''}">${o.cnt?`<span class=cnt>${o.cnt}</span>`:''}${o.dnd?sym('dnd',18):''}<div class=d><div>${T().day}</div><div>${T().date}</div></div><div class=h>${T().time}</div></div>`}
const tv=(cls='')=>`<div class="well tv ${cls}">${sym('television',22)}<span>${T().tv}</span></div>`;
const launch=(cls='')=>`<div class="cell ${cls}">${sym('launcher',24)}</div>`;
function panel(o={}){return `<div class="glass panel ${o.cls||''}" ${o.style?`style="${o.style}"`:''}><div class=left>${launch(o.menu)}${film(o.film,o.filmCls)}</div><div class=mid>${o.tasks.map(t=>task(...t)).join('')}</div><div class=right>${stat(o.stat)}${clock(o.clock)}${tv(o.tv)}</div></div>`}
/* not enough length: things leave in one fixed order */
const STEPS=['no-date','no-seek','no-word','no-film-text'];
function fit(pn,gap=16){const w=e=>[...e.children].reduce((s,c)=>s+(c.offsetParent?c.offsetWidth:0)+parseFloat(getComputedStyle(c).marginLeft),0)+4*([...e.children].filter(c=>c.offsetParent).length-1);
 const cs=getComputedStyle(pn),room=()=>pn.clientWidth-parseFloat(cs.paddingLeft)-parseFloat(cs.paddingRight);
 const need=()=>w(pn.querySelector('.left'))+w(pn.querySelector('.mid'))+w(pn.querySelector('.right'))+2*gap;
 for(const s of STEPS){if(need()<=room())break;pn.classList.add(s)}
 const mid=pn.querySelector('.mid');let cut=0;
 while(need()>room()&&mid.children.length>2){const l=mid.querySelectorAll('.task');l[l.length-1].remove();cut++;let m=mid.querySelector('.ovf');if(!m){m=document.createElement('div');m.className='cell ovf';mid.append(m);l[l.length-2].remove();cut++}m.textContent='+'+cut}
 pn.dataset.fit=STEPS.filter(s=>pn.classList.contains(s)).join(' ')+(cut?' +'+cut:'')}
function win(t,x,y,w,h,body,cls='act'){return `<div class="win ${cls}" style="left:${x}px;top:${y}px;width:${w}px;height:${h}px"><div class=tb><span style="${cls.includes('act')?'':'color:var(--t3);font-weight:500'}">${t}</span><div class=wc><span>${sym('min',16)}</span><span>${sym('max',16)}</span><span>${sym('close',16)}</span></div></div>${body}</div>`}
const appWin=(n,x,y,w,cls)=>win('Kinolune',x,y,w,36+w*.625,`<img src="assets/app-${n}-${lang=='en'?'uk':lang}.png" style="width:100%;display:block">`,cls);
function dolphin(x,y,w,h){
 const S=({uk:['Домашня тека','Відео','Завантаження','Музика','Зображення','Смітник','Мережа','Сервер у вітальні','Диск «Фільми»','Місця','6 файлів · 41,8 ГБ','Пристрої'],ru:['Домашняя папка','Видео','Загрузки','Музыка','Изображения','Корзина','Сеть','Сервер в гостиной','Диск «Фильмы»','Места','6 файлов · 41,8 ГБ','Устройства']})[lang]||[];
 const side=[['home',0],['movie',1,1],['download',2],['music',3],['picture',4],['delete',5]];
 const li=(i,t,on)=>`<div class=row style="gap:10px;height:32px;padding:0 10px;border-radius:8px;${on?'background:rgba(var(--ink),.14);font-weight:500':''}">${sym(i,16)}<span class=cut>${t}</span></div>`;
 const f=[['sintel-backdrop','Sintel (2010).mkv','8,4 ГБ'],['tears-of-steel-backdrop','Tears of Steel (2012).mkv','6,1 ГБ'],['spring-backdrop','Spring (2019).mkv','7,9 ГБ'],['cosmos-laundromat-backdrop','Cosmos Laundromat (2015).mkv','9,2 ГБ'],['big-buck-bunny-backdrop','Big Buck Bunny (2008).mkv','5,8 ГБ'],['coffee-run-backdrop','Coffee Run (2020).mkv','4,4 ГБ']];
 return win(S[1]+' — Dolphin',x,y,w,h,`<div style="display:grid;grid-template-columns:208px 1fr;height:${h-36}px"><div style="background:var(--el);padding:8px;border-right:1px solid var(--edge)"><div class=sec style="padding:8px 10px 6px;color:var(--t3)">${S[9]}</div>${side.map(s=>li(s[0],S[s[1]],s[2])).join('')}<div class=sec style="padding:16px 10px 6px;color:var(--t3)">${S[6]}</div>${li('server',S[7])}<div style="padding:16px 10px 6px;color:var(--t3)" class=sec>${S[11]}</div>${li('hard-drive',S[8])}<div style="margin:2px 10px 0 36px;height:3px;border-radius:2px;background:rgba(var(--ink),.18)"><div style="width:68%;height:3px;border-radius:2px;background:var(--t2)"></div></div></div>
 <div style="display:flex;flex-direction:column"><div class=row style="height:48px;gap:12px;padding:0 16px;border-bottom:1px solid var(--edge);background:var(--el)">${sym('chevron-left')}<span style="color:var(--t3)">${sym('chevron-right')}</span><div class="grow row" style="height:32px;border-radius:8px;border:1px solid var(--edge);background:var(--base);padding:0 12px;gap:6px"><span style="color:var(--t3)">${S[0]}</span>${sym('chevron-right',12)}<span class=w5>${S[1]}</span></div>${sym('grid',18)}${sym('search',18)}${sym('menu',18)}</div>
 <div class=grow style="display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:20px;padding:20px;align-content:start">${f.map((a,i)=>`<div style="padding:8px;border-radius:12px;${i==0?'background:rgba(var(--ink),.12)':''}"><div style="aspect-ratio:16/9;border-radius:6px;background:url(assets/${a[0]}.jpg) center/cover"></div><div class="w5 cut" style="margin-top:8px">${a[1]}</div><div class=sec style="color:var(--t3)">${a[2]}</div></div>`).join('')}</div><div class=sec style="padding:0 20px 12px;color:var(--t3)">${S[10]}</div></div></div>`)}

/* a popup stands centred over its button, at least 8 px from the sides of the screen */
function place(){for(const [pop,btn] of [['.p-stat','.stat'],['.p-clock','.clock'],['.p-film','.film'],['.p-tv','.tv']]){const a=document.querySelector(pop),b=document.querySelector('.desk>.panel '+btn);if(!a)continue;const r=b.getBoundingClientRect(),W=document.querySelector('#screen').clientWidth;a.style.right='auto';a.style.left=Math.round(Math.max(8,Math.min(W-8-a.offsetWidth,r.left+r.width/2-a.offsetWidth/2)))+'px'}}
